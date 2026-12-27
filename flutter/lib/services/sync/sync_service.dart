import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/app_paths.dart';
import '../../core/sync_config.dart';
import 's3_client.dart';

enum SyncRole { pc, mobile }

class SyncResult {
  const SyncResult({
    required this.role,
    this.uploadedJson = 0,
    this.downloadedJson = 0,
    this.coversUploaded = 0,
    this.coversDownloaded = 0,
    this.progressMerged = 0,
    this.progressUploaded = false,
    this.coversFailed = 0,
    this.durationMs = 0,
  });

  final SyncRole role;
  final int uploadedJson;
  final int downloadedJson;
  final int coversUploaded;
  final int coversDownloaded;
  final int progressMerged;
  final bool progressUploaded;
  final int coversFailed;
  final int durationMs;

  String get summary {
    final parts = <String>[];
    if (uploadedJson > 0) parts.add('上传 $uploadedJson 个数据文件');
    if (downloadedJson > 0) parts.add('下载 $downloadedJson 个数据文件');
    if (coversUploaded > 0) parts.add('上传 $coversUploaded 张封面');
    if (coversDownloaded > 0) parts.add('下载 $coversDownloaded 张封面');
    if (progressMerged > 0) parts.add('合并 $progressMerged 条进度');
    if (coversFailed > 0) parts.add('$coversFailed 张封面失败');
    if (parts.isEmpty) return '已是最新';
    return parts.join(' · ');
  }
}

class SyncException implements Exception {
  SyncException(this.message);

  final String message;

  @override
  String toString() => message;
}

num _numOf(Object? v, [num fallback = 0]) =>
    v is num && v.isFinite ? v : fallback;

int _intOf(Object? v, [int fallback = 0]) =>
    v is num && v.isFinite ? v.toInt() : fallback;

/// 合并两端观看进度：同一路径取较新 `t` 的记录，`done` 保持粘滞，`plays` 取较大值。
Map<String, dynamic> mergeProgressMaps(
  Map<String, dynamic> local,
  Map<String, dynamic> remote,
) {
  final keys = <String>{...local.keys, ...remote.keys}.toList()..sort();
  final out = <String, dynamic>{};
  for (final key in keys) {
    final a = local[key];
    final b = remote[key];
    if (a == null) {
      out[key] = b;
      continue;
    }
    if (b == null) {
      out[key] = a;
      continue;
    }
    if (a is! Map && b is! Map) {
      out[key] = a;
      continue;
    }
    if (a is! Map) {
      out[key] = b;
      continue;
    }
    if (b is! Map) {
      out[key] = a;
      continue;
    }
    final ma = Map<String, dynamic>.from(a);
    final mb = Map<String, dynamic>.from(b);
    final ta = _numOf(ma['t']);
    final tb = _numOf(mb['t']);
    final pa = _numOf(ma['p']);
    final pb = _numOf(mb['p']);
    Map<String, dynamic> newer;
    Map<String, dynamic> older;
    if (tb > ta || (tb == ta && pb > pa)) {
      newer = mb;
      older = ma;
    } else {
      newer = ma;
      older = mb;
    }
    final merged = Map<String, dynamic>.from(newer);
    final dNew = _numOf(newer['d']);
    if (dNew <= 0) {
      final dOld = _numOf(older['d']);
      if (dOld > 0) merged['d'] = dOld;
    }
    merged['t'] = ta > tb ? ta : tb;
    merged['done'] = ma['done'] == true || mb['done'] == true;
    final playsA = _intOf(ma['plays']);
    final playsB = _intOf(mb['plays']);
    if (playsA > 0 || playsB > 0) {
      merged['plays'] = playsA > playsB ? playsA : playsB;
    }
    out[key] = merged;
  }
  return out;
}

/// 合并时长表：同一路径取较大值。
Map<String, dynamic> mergeDurationMaps(
  Map<String, dynamic> local,
  Map<String, dynamic> remote,
) {
  final keys = <String>{...local.keys, ...remote.keys}.toList()..sort();
  final out = <String, dynamic>{};
  for (final key in keys) {
    final a = local[key];
    final b = remote[key];
    if (a is num && b is num) {
      out[key] = a >= b ? a : b;
    } else if (a != null) {
      out[key] = a;
    } else {
      out[key] = b;
    }
  }
  return out;
}

Map<String, dynamic> _readJsonMap(String file) {
  try {
    final raw = jsonDecode(File(file).readAsStringSync());
    if (raw is Map) return Map<String, dynamic>.from(raw);
  } catch (_) {}
  return <String, dynamic>{};
}

void _writeJsonAtomic(String file, Object data) {
  final target = File(file);
  target.parent.createSync(recursive: true);
  final tmp = File('$file.sync-$pid.tmp');
  tmp.writeAsStringSync(
    const JsonEncoder.withIndent(' ').convert(data),
    flush: true,
  );
  if (target.existsSync()) {
    try {
      target.deleteSync();
    } catch (_) {}
  }
  tmp.renameSync(file);
}

void _writeBytesAtomic(String file, List<int> bytes) {
  final target = File(file);
  target.parent.createSync(recursive: true);
  final tmp = File('$file.sync-$pid.tmp');
  tmp.writeAsBytesSync(bytes, flush: true);
  if (target.existsSync()) {
    try {
      target.deleteSync();
    } catch (_) {}
  }
  tmp.renameSync(file);
}

Future<void> _runPool<T>(
  List<T> items,
  int concurrency,
  Future<void> Function(T item) worker,
) async {
  if (items.isEmpty) return;
  var next = 0;
  Future<void> run() async {
    while (true) {
      final index = next++;
      if (index >= items.length) return;
      await worker(items[index]);
    }
  }

  final n = concurrency.clamp(1, 32);
  await Future.wait([for (var i = 0; i < n && i < items.length; i++) run()]);
}

const List<String> kSharedJsonFiles = [
  'library.json',
  'meta.json',
  'groups.json',
  'bangumi-collections.json',
];

/// 封面清单对象（位于同步前缀根目录，不在 covers/ 下，避免被旧客户端的 LIST 当成封面）。
const String kCoverManifestFile = 'covers-manifest.json';

/// 封面清单：文件名 → 字节数。手机端与电脑端通过它的 ETag 判断是否需要刷新封面列表，
/// 避免每 90 秒 LIST 数百个封面对象。
class _RemoteCoverManifest {
  const _RemoteCoverManifest(this.files, this.etag);

  final Map<String, int> files;
  final String etag;
}

/// 多端同步：PC 上传文库/元数据/封面，Android 拉取；两端都用时间戳合并进度与时长。
class DataSyncService {
  DataSyncService({
    required this.paths,
    required this.configStore,
    required this.role,
    S3Api Function(SyncConfig config)? clientFactory,
    DateTime Function()? clock,
    this.log,
    this.coverSync = true,
  }) : _clientFactory = clientFactory ?? ((c) => S3Client(config: c)),
       _clock = clock ?? DateTime.now;

  final AppPaths paths;
  final SyncConfigStore configStore;
  final SyncRole role;
  final S3Api Function(SyncConfig config) _clientFactory;
  final DateTime Function() _clock;
  final void Function(String message)? log;
  final bool coverSync;

  // 同一服务实例内缓存封面清单与 ETag，后续 90 秒周期只做 HEAD 比对。
  Map<String, int>? _coverManifest;
  String? _coverManifestEtag;

  void _log(String msg) => log?.call(msg);

  Future<_RemoteCoverManifest?> _readRemoteCoverManifest(
    S3Api client,
    SyncConfig config,
  ) async {
    final key = config.objectKey(kCoverManifestFile);
    final rawEtag = await client.headEtag(key);
    if (rawEtag == null) {
      _coverManifest = null;
      _coverManifestEtag = null;
      return null;
    }
    final etag = rawEtag.toLowerCase();
    final cached = _coverManifest;
    if (cached != null && _coverManifestEtag == etag) {
      return _RemoteCoverManifest(cached, etag);
    }
    final bytes = await client.getObject(key);
    final parsed = _parseCoverManifest(bytes);
    if (parsed == null) return null;
    _coverManifest = parsed;
    _coverManifestEtag = etag;
    return _RemoteCoverManifest(parsed, etag);
  }

  Future<void> _writeCoverManifest(
    S3Api client,
    SyncConfig config,
    Map<String, int> files,
  ) async {
    final keys = files.keys.toList()..sort();
    final bytes = utf8.encode(
      jsonEncode({
        'version': 1,
        'files': {for (final k in keys) k: files[k]},
      }),
    );
    await client.putObject(
      config.objectKey(kCoverManifestFile),
      bytes,
      contentType: 'application/json; charset=utf-8',
    );
    _coverManifest = Map<String, int>.from(files);
    _coverManifestEtag = md5.convert(bytes).toString();
  }

  static Map<String, int>? _parseCoverManifest(List<int>? bytes) {
    if (bytes == null || bytes.isEmpty) return null;
    try {
      final raw = jsonDecode(utf8.decode(bytes));
      if (raw is! Map) return null;
      final files = raw['files'];
      if (files is! Map) return null;
      final out = <String, int>{};
      for (final e in files.entries) {
        final value = e.value;
        if (value is num && value.isFinite && value >= 0) {
          out['${e.key}'] = value.toInt();
        }
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  static bool _sameCoverSizes(Map<String, int> a, Map<String, int> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  Future<SyncResult> syncNow() async {
    final started = _clock().millisecondsSinceEpoch;
    final config = configStore.load();
    if (!config.isConfigured) {
      throw SyncException(
        '尚未配置 S3 同步（Endpoint / Bucket / Access Key / Secret Key）',
      );
    }
    final client = _clientFactory(config);
    try {
      final result = _MutableResult(role);
      await _syncProgress(client, config, result);
      await _syncDurations(client, config, result);
      if (role == SyncRole.pc) {
        await _pushMetadata(client, config, result);
        if (coverSync) await _pushCovers(client, config, result);
      } else {
        await _pullMetadata(client, config, result);
        if (coverSync) await _pullCovers(client, config, result);
      }
      return result.build(_clock().millisecondsSinceEpoch - started);
    } finally {
      try {
        client.close();
      } catch (_) {}
    }
  }

  Future<void> _syncProgress(
    S3Api client,
    SyncConfig config,
    _MutableResult result,
  ) async {
    final key = config.objectKey('progress.json');
    final local = _readJsonMap(paths.progressFile);
    final remoteBytes = await client.getObject(key);
    Map<String, dynamic> remote = <String, dynamic>{};
    if (remoteBytes != null && remoteBytes.isNotEmpty) {
      try {
        final raw = jsonDecode(utf8.decode(remoteBytes));
        if (raw is Map) remote = Map<String, dynamic>.from(raw);
      } catch (_) {
        remote = <String, dynamic>{};
      }
    }
    final merged = mergeProgressMaps(local, remote);
    final localEncoded = jsonEncode(local);
    final mergedEncoded = jsonEncode(merged);
    if (mergedEncoded != localEncoded) {
      final beforeKeys = local.keys.toSet();
      final mergedKeys = merged.keys;
      var mergedCount = 0;
      for (final k in mergedKeys) {
        final a = local[k];
        final b = merged[k];
        if (!beforeKeys.contains(k) || jsonEncode(a) != jsonEncode(b)) {
          mergedCount++;
        }
      }
      if (mergedCount > 0) result.progressMerged = mergedCount;
      _writeJsonAtomic(paths.progressFile, merged);
      _log('进度已合并：$mergedCount 条变化');
    }
    final remoteEncoded = remoteBytes == null ? null : jsonEncode(remote);
    if (merged.isNotEmpty &&
        (remoteEncoded == null || remoteEncoded != mergedEncoded)) {
      await client.putObject(
        key,
        utf8.encode(mergedEncoded),
        contentType: 'application/json; charset=utf-8',
      );
      result.progressUploaded = true;
      _log('已上传 progress.json');
    } else if (remoteBytes == null && merged.isEmpty) {
      // 两端都没有进度时不创建空对象。
    }
  }

  Future<void> _syncDurations(
    S3Api client,
    SyncConfig config,
    _MutableResult result,
  ) async {
    final key = config.objectKey('durations.json');
    final local = _readJsonMap(paths.durationsFile);
    final remoteBytes = await client.getObject(key);
    Map<String, dynamic> remote = <String, dynamic>{};
    if (remoteBytes != null && remoteBytes.isNotEmpty) {
      try {
        final raw = jsonDecode(utf8.decode(remoteBytes));
        if (raw is Map) remote = Map<String, dynamic>.from(raw);
      } catch (_) {
        remote = <String, dynamic>{};
      }
    }
    final merged = mergeDurationMaps(local, remote);
    final mergedEncoded = jsonEncode(merged);
    if (mergedEncoded != jsonEncode(local)) {
      _writeJsonAtomic(paths.durationsFile, merged);
    }
    final remoteEncoded = remoteBytes == null ? null : jsonEncode(remote);
    if (merged.isNotEmpty &&
        (remoteEncoded == null || remoteEncoded != mergedEncoded)) {
      await client.putObject(
        key,
        utf8.encode(mergedEncoded),
        contentType: 'application/json; charset=utf-8',
      );
    }
  }

  Future<void> _pushMetadata(
    S3Api client,
    SyncConfig config,
    _MutableResult result,
  ) async {
    for (final name in kSharedJsonFiles) {
      final file = File(p.join(paths.dataDir, name));
      if (!file.existsSync()) continue;
      final bytes = file.readAsBytesSync();
      final key = config.objectKey(name);
      final remoteEtag = await client.headEtag(key);
      final localMd5 = md5.convert(bytes).toString();
      if (remoteEtag != null && remoteEtag.toLowerCase() == localMd5) {
        continue;
      }
      await client.putObject(
        key,
        bytes,
        contentType: 'application/json; charset=utf-8',
      );
      result.uploadedJson++;
      _log('已上传 $name');
    }
  }

  String get _stateFile => p.join(paths.dataDir, 'sync-state.json');

  Map<String, dynamic> _readSyncState() {
    try {
      final raw = jsonDecode(File(_stateFile).readAsStringSync());
      if (raw is Map && raw['files'] is Map) {
        return Map<String, dynamic>.from(raw['files'] as Map);
      }
    } catch (_) {}
    return <String, dynamic>{};
  }

  void _writeSyncState(Map<String, dynamic> files) {
    try {
      final target = File(_stateFile);
      target.parent.createSync(recursive: true);
      final tmp = File('$_stateFile.sync-$pid.tmp');
      tmp.writeAsStringSync(
        jsonEncode({'version': 1, 'files': files}),
        flush: true,
      );
      if (target.existsSync()) {
        try {
          target.deleteSync();
        } catch (_) {}
      }
      tmp.renameSync(_stateFile);
    } catch (_) {}
  }

  Future<void> _pullMetadata(
    S3Api client,
    SyncConfig config,
    _MutableResult result,
  ) async {
    final state = _readSyncState();
    var stateDirty = false;
    for (final name in kSharedJsonFiles) {
      final key = config.objectKey(name);
      final localFile = File(p.join(paths.dataDir, name));
      // 先 HEAD 比对 ETag 与本地 MD5：两边一致时直接跳过。
      final remoteEtag = await client.headEtag(key);
      if (remoteEtag == null) continue;
      final remoteMd5 = remoteEtag.toLowerCase();
      List<int>? localBytes;
      String? localMd5;
      if (localFile.existsSync()) {
        try {
          localBytes = localFile.readAsBytesSync();
          localMd5 = md5.convert(localBytes).toString();
        } catch (_) {
          localBytes = null;
          localMd5 = null;
        }
      }
      final prev = state[name];
      final baseRemote = prev is Map && prev['remote'] is String
          ? (prev['remote'] as String).toLowerCase()
          : null;
      final baseLocal = prev is Map && prev['local'] is String
          ? (prev['local'] as String).toLowerCase()
          : null;
      var baselineChanged = false;
      void setBaseline(String local) {
        if (baseRemote == remoteMd5 && baseLocal == local) return;
        state[name] = {'remote': remoteMd5, 'local': local};
        baselineChanged = true;
      }

      if (localMd5 != null && remoteMd5 == localMd5) {
        setBaseline(localMd5);
        if (baselineChanged) stateDirty = true;
        continue;
      }
      if (localMd5 != null && baseRemote != null && remoteMd5 == baseRemote) {
        // 远端自上次同步后未变化：本地是手机端扫描/修改的结果，保留到电脑端更新远端为止。
        setBaseline(localMd5);
        if (baselineChanged) stateDirty = true;
        _log('保留本地修改的 $name（远端未变化）');
        continue;
      }
      final remote = await client.getObject(key);
      if (remote == null || remote.isEmpty) continue;
      if (localBytes != null && _bytesEqual(localBytes, remote)) {
        final sameMd5 = md5.convert(remote).toString();
        setBaseline(sameMd5);
        if (baselineChanged) stateDirty = true;
        if (localMd5 != sameMd5) {
          // 仅 ETag 表达方式不同、内容一致时也刷新基线。
          state[name] = {'remote': remoteMd5, 'local': sameMd5};
          stateDirty = true;
        }
        continue;
      }
      _writeBytesAtomic(localFile.path, remote);
      result.downloadedJson++;
      state[name] = {'remote': remoteMd5, 'local': md5.convert(remote).toString()};
      stateDirty = true;
      _log('已下载 $name');
    }
    if (stateDirty) _writeSyncState(state);
  }

  Future<void> _pushCovers(
    S3Api client,
    SyncConfig config,
    _MutableResult result,
  ) async {
    final dir = Directory(paths.coversDir);
    if (!dir.existsSync()) return;
    final localFiles = <File>[];
    for (final e in dir.listSync(followLinks: false)) {
      if (e is File && !p.basename(e.path).startsWith('.')) {
        localFiles.add(e);
      }
    }
    if (localFiles.isEmpty) return;
    var manifestMissing = false;
    var remoteSizes = <String, int>{};
    final manifest = await _readRemoteCoverManifest(client, config);
    if (manifest != null) {
      remoteSizes = Map<String, int>.from(manifest.files);
    } else {
      // 兼容旧版电脑端/首次启用：远端还没有清单，回退一次 LIST 并建立清单。
      manifestMissing = true;
      final prefix = config.objectKey('covers/');
      final remote = await client.listObjects(prefix);
      remoteSizes = <String, int>{
        for (final o in remote)
          if (o.key.length > prefix.length)
            o.key.substring(prefix.length): o.size,
      };
    }
    final pending = <File>[];
    for (final f in localFiles) {
      final name = p.basename(f.path);
      final remoteSize = remoteSizes[name];
      final localSize = f.lengthSync();
      if (remoteSize != localSize) pending.add(f);
    }
    await _runPool(pending, config.concurrency, (file) async {
      final name = p.basename(file.path);
      final key = config.objectKey('covers/$name');
      await client.putObject(
        key,
        file.readAsBytesSync(),
        contentType: _contentTypeFor(name),
      );
      result.coversUploaded++;
    });
    final updated = Map<String, int>.from(remoteSizes);
    for (final f in localFiles) {
      updated[p.basename(f.path)] = f.lengthSync();
    }
    if (manifestMissing ||
        pending.isNotEmpty ||
        !_sameCoverSizes(updated, remoteSizes)) {
      await _writeCoverManifest(client, config, updated);
    }
  }

  Future<void> _pullCovers(
    S3Api client,
    SyncConfig config,
    _MutableResult result,
  ) async {
    final dir = p.join(paths.coversDir);
    final manifest = await _readRemoteCoverManifest(client, config);
    if (manifest != null) {
      final pending = <String>[];
      for (final e in manifest.files.entries) {
        final name = e.key;
        if (name.isEmpty || name.contains('/')) continue;
        final local = File(p.join(dir, name));
        if (local.existsSync() && local.lengthSync() == e.value) continue;
        pending.add(name);
      }
      if (pending.isEmpty) return;
      await Directory(dir).create(recursive: true);
      await _runPool(pending, config.concurrency, (name) async {
        try {
          final bytes = await client.getObject(
            config.objectKey('covers/$name'),
          );
          if (bytes == null) return;
          _writeBytesAtomic(p.join(dir, name), bytes);
          result.coversDownloaded++;
        } catch (e) {
          result.coversFailed++;
          _log('下载封面失败 $name：$e');
        }
      });
      return;
    }
    // 旧版电脑端尚未生成清单：保留原来的 LIST 拉取流程。
    final prefix = config.objectKey('covers/');
    final remote = await client.listObjects(prefix);
    if (remote.isEmpty) return;
    final pending = <S3Object>[];
    for (final o in remote) {
      if (o.key.length <= prefix.length || o.key.endsWith('/')) continue;
      final name = o.key.substring(prefix.length);
      if (name.contains('/')) continue;
      final local = File(p.join(dir, name));
      if (local.existsSync() && local.lengthSync() == o.size) continue;
      pending.add(o);
    }
    if (pending.isEmpty) return;
    await Directory(dir).create(recursive: true);
    await _runPool(pending, config.concurrency, (obj) async {
      final name = obj.key.substring(prefix.length);
      try {
        final bytes = await client.getObject(obj.key);
        if (bytes == null) return;
        _writeBytesAtomic(p.join(dir, name), bytes);
        result.coversDownloaded++;
      } catch (e) {
        result.coversFailed++;
        _log('下载封面失败 $name：$e');
      }
    });
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static String _contentTypeFor(String name) {
    final ext = p.extension(name).toLowerCase();
    if (ext == '.png') return 'image/png';
    if (ext == '.webp') return 'image/webp';
    if (ext == '.gif') return 'image/gif';
    return 'image/jpeg';
  }
}

class _MutableResult {
  _MutableResult(this.role);

  final SyncRole role;
  int uploadedJson = 0;
  int downloadedJson = 0;
  int coversUploaded = 0;
  int coversDownloaded = 0;
  int progressMerged = 0;
  bool progressUploaded = false;
  int coversFailed = 0;

  SyncResult build(int durationMs) => SyncResult(
    role: role,
    uploadedJson: uploadedJson,
    downloadedJson: downloadedJson,
    coversUploaded: coversUploaded,
    coversDownloaded: coversDownloaded,
    progressMerged: progressMerged,
    progressUploaded: progressUploaded,
    coversFailed: coversFailed,
    durationMs: durationMs,
  );
}
