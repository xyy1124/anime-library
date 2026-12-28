import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/dandan_defaults.dart';
import '../json_store.dart';
import '../progress/progress.dart';
import '../scanning/scanner.dart' show RootConfig;
import '../text/js.dart';

/// 设置里的根目录（load() 之后的形态：path 已解析为绝对路径）。
class SettingsRoot {
  SettingsRoot({
    required this.id,
    required this.name,
    required this.path,
    required this.rawPath,
    required this.tag,
    this.extra = const {},
  });

  final String id;
  final String name;

  /// 解析后的绝对路径（用于扫描/判断可用性）。
  final String path;

  /// settings.json 里保存的原始路径（界面回显用）。
  final Object? rawPath;
  final String tag;

  /// settings.json 里的其它未知字段（Spread 语义保留）。
  final Map<String, dynamic> extra;

  RootConfig toRootConfig() =>
      RootConfig(id: id, name: name, path: path, tag: tag);
}

/// `SettingsService.load()` 的结果（对应 config.js 的 CFG 相关字段）。
class AppSettings {
  AppSettings({
    required this.port,
    required this.mpv,
    required this.roots,
    required this.watchLater,
    required this.durations,
    required this.progressFile,
    required this.legacyProgressFile,
    required this.legacyDurations,
    required this.watchHistory,
    required this.bangumiToken,
    required this.dandanAccount,
    required this.dandanPassword,
    required this.proxy,
    required this.autoSync,
    required this.reusePlayer,
    required this.autoNext,
    required this.danmakuPrefetch,
  });

  final int port;
  final String mpv;
  final List<SettingsRoot> roots;
  final String watchLater;
  final String durations;
  final String progressFile;
  final String legacyProgressFile;
  final String legacyDurations;
  final String watchHistory;
  final String bangumiToken;
  final String dandanAccount;
  final String dandanPassword;
  final String proxy;
  final bool autoSync;
  final bool reusePlayer;
  final bool autoNext;
  final bool danmakuPrefetch;

  ProgressPaths progressPaths() => ProgressPaths(
    legacyProgressFile: legacyProgressFile,
    progressFile: progressFile,
    legacyDurations: legacyDurations,
    durations: durations,
    watchHistory: watchHistory,
    watchLater: watchLater,
  );
}

class RelocatedFile {
  RelocatedFile({required this.file, required this.before, required this.data});

  final String file;
  final List<int> before;
  final Object? data;
}

class RelocateResult {
  RelocateResult({required this.files, required this.shows});

  final List<RelocatedFile> files;
  final int shows;
}

class SaveSettingsResult {
  SaveSettingsResult({required this.migratedShows, required this.backup});

  final int migratedShows;
  final String? backup;

  Map<String, dynamic> toJson() => {
    'migratedShows': migratedShows,
    'backup': backup,
  };
}

class SettingsException implements Exception {
  SettingsException(this.message);

  final String message;

  @override
  String toString() => message;
}

bool _exists(String path) {
  if (path.isEmpty) return false;
  return FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;
}

String _strTrim(Object? v) {
  if (!jtruthy(v)) return '';
  return jsString(v).trim();
}

/// 设置服务：对应 legacy config.js（load / view / validate / relocate / save）。
///
/// 与旧版一致：令牌只通过 `tokenConfigured` 暴露；保存时先做目录迁移
/// （只改写 library/meta/progress/durations 里的 id 与路径），并把原文件备份到
/// `data/backups/<ISO>`；任何一步失败都会恢复原文件。
class SettingsService {
  SettingsService(
    this.root, {
    this.environment,
    DateTime Function()? clock,
    DandanDefaults? dandanDefaults,
  }) : _clock = clock ?? DateTime.now,
       _dandanDefaults = dandanDefaults ?? DandanDefaults.fromEnvironment {
    _raw = _readRaw();
  }

  final String root;
  final Map<String, String>? environment;
  final DateTime Function() _clock;
  final DandanDefaults _dandanDefaults;

  Map<String, dynamic> _raw = <String, dynamic>{};

  Map<String, String> get _env => environment ?? Platform.environment;

  String get dataDir => p.join(root, 'data');
  String get settingsFile => p.join(dataDir, 'settings.json');
  String get libraryFile => p.join(dataDir, 'library.json');
  String get metaFile => p.join(dataDir, 'meta.json');
  String get progressFile => p.join(dataDir, 'progress.json');
  String get durationsFile => p.join(dataDir, 'durations.json');

  Map<String, dynamic> _readRaw() {
    final value = readJsonFile(settingsFile, null);
    return value is Map
        ? Map<String, dynamic>.from(value)
        : <String, dynamic>{};
  }

  /// settings.json 当前内容（最近一次加载/保存后的内存副本）。
  Map<String, dynamic> get raw => Map<String, dynamic>.from(_raw);

  /// 生效的弹弹play账号：环境变量 > settings.json（存在即视为用户已决定，
  /// 空值代表清除） > 个人配置版编译期默认值。
  ({String account, String password}) _effectiveDandan() {
    final envAccount = _env['DANDANPLAY_ACCOUNT'];
    final envPassword = _env['DANDANPLAY_PASSWORD'];
    if (jtruthy(envAccount) || jtruthy(envPassword)) {
      return (
        account: jtruthy(envAccount) ? envAccount!.trim() : '',
        password: jtruthy(envPassword) ? envPassword! : '',
      );
    }
    if (_raw.containsKey('dandanAccount') ||
        _raw.containsKey('dandanPassword')) {
      return (
        account: _raw['dandanAccount'] is String
            ? (_raw['dandanAccount'] as String).trim()
            : '',
        password: _raw['dandanPassword'] is String
            ? _raw['dandanPassword'] as String
            : '',
      );
    }
    return (
      account: _dandanDefaults.account.trim(),
      password: _dandanDefaults.password,
    );
  }

  String resolvePath(String value) {
    if (value.isEmpty) return '';
    if (p.windows.isAbsolute(value)) return p.windows.normalize(value);
    return p.windows.normalize(p.windows.join(root, value));
  }

  /// 对应 config.js `load()`。
  AppSettings load() {
    final raw = _raw;
    final mpvRaw = raw['mpv'] is String ? raw['mpv'] as String : '';
    final mpv = resolvePath(mpvRaw);
    final mpvConfig = p.join(
      p.dirname(mpv.isNotEmpty ? mpv : root),
      'portable_config',
    );
    final roots = <SettingsRoot>[];
    final rawRoots = raw['roots'];
    if (rawRoots is List) {
      for (final item in rawRoots) {
        if (item is! Map) continue;
        final r = Map<String, dynamic>.from(item);
        final rawPath = r['path'];
        final rawPathStr = rawPath is String ? rawPath : '';
        final idRaw = r['id'];
        final id = jtruthy(idRaw)
            ? jsString(idRaw)
            : sha1Hex(rawPathStr).substring(0, 12);
        final resolved = resolvePath(rawPathStr);
        final extra = <String, dynamic>{};
        for (final e in r.entries) {
          if (!const ['id', 'name', 'path', 'tag'].contains(e.key)) {
            extra[e.key] = e.value;
          }
        }
        roots.add(
          SettingsRoot(
            id: id,
            name: r['name'] is String
                ? r['name'] as String
                : jsString(r['name'] ?? ''),
            path: resolved,
            rawPath: rawPath,
            tag: r['tag'] is String
                ? r['tag'] as String
                : jsString(r['tag'] ?? ''),
            extra: extra,
          ),
        );
      }
    }
    final envPort = _env['ANIME_LIBRARY_PORT'];
    final portRaw = jtruthy(envPort)
        ? envPort
        : (jtruthy(raw['port']) ? raw['port'] : 8788);
    final portNum = portRaw is num
        ? portRaw
        : (int.tryParse('$portRaw'.trim()) ?? 0);
    final proxy = raw.containsKey('proxy')
        ? (raw['proxy'] is String
              ? raw['proxy'] as String
              : jsString(raw['proxy']))
        : 'http://127.0.0.1:7890';
    final envToken = _env['BANGUMI_TOKEN'];
    final tokenRaw = jtruthy(envToken)
        ? envToken!
        : (raw['bangumiToken'] is String ? raw['bangumiToken'] as String : '');
    final dandan = _effectiveDandan();
    return AppSettings(
      port: portNum is int ? portNum : portNum.toInt(),
      mpv: mpv,
      roots: roots,
      watchLater: p.join(mpvConfig, '_cache', 'watch_later'),
      durations: p.join(dataDir, 'durations.json'),
      progressFile: p.join(dataDir, 'progress.json'),
      legacyProgressFile: p.join(
        mpvConfig,
        'script-data',
        'anime_library_progress.json',
      ),
      legacyDurations: p.join(
        mpvConfig,
        'script-data',
        'anime_library_durations.json',
      ),
      watchHistory: p.join(mpvConfig, 'script-data', 'watch_history.jsonl'),
      bangumiToken: tokenRaw,
      dandanAccount: dandan.account,
      dandanPassword: dandan.password,
      proxy: proxy,
      autoSync: raw['autoSync'] != false,
      reusePlayer: raw['reusePlayer'] != false,
      autoNext: raw['autoNext'] != false,
      danmakuPrefetch: raw['danmakuPrefetch'] != false,
    );
  }

  /// 对应 config.js `view()`：令牌只回显是否已配置，绝不下发明文。
  Map<String, dynamic> view() {
    final cfg = load();
    final rawRoots = _raw['roots'] is List ? _raw['roots'] as List : const [];
    final rootsOut = <Map<String, dynamic>>[];
    for (var i = 0; i < cfg.roots.length; i++) {
      final r = cfg.roots[i];
      Object? rawPathValue = r.rawPath;
      if (i < rawRoots.length && rawRoots[i] is Map) {
        final m = rawRoots[i] as Map;
        if (m.containsKey('path')) rawPathValue = m['path'];
      }
      rootsOut.add({
        ...r.extra,
        'id': r.id,
        'name': r.name,
        'tag': r.tag,
        'path': rawPathValue,
        'available': _exists(r.path),
      });
    }
    final rawMpv = _raw['mpv'];
    return {
      'version': '1.0.2-portable',
      'mpv': jtruthy(rawMpv) ? jsString(rawMpv) : '',
      'mpvOk': cfg.mpv.isNotEmpty && _exists(cfg.mpv),
      'roots': rootsOut,
      'proxy': cfg.proxy,
      'tokenConfigured': cfg.bangumiToken.isNotEmpty,
      'dandanAccount': cfg.dandanAccount,
      'dandanConfigured':
          cfg.dandanAccount.isNotEmpty && cfg.dandanPassword.isNotEmpty,
      'autoSync': cfg.autoSync,
      'reusePlayer': cfg.reusePlayer,
      'autoNext': cfg.autoNext,
      'danmakuPrefetch': cfg.danmakuPrefetch,
      'appDir': root,
      'setupNeeded': cfg.mpv.isEmpty || cfg.roots.isEmpty,
    };
  }

  /// 对应 config.js `validate(input)`：返回将要写入 settings.json 的完整对象。
  Map<String, dynamic> validate(Map<String, dynamic>? input) {
    if (input == null || input['roots'] is! List) {
      throw SettingsException('请至少保留目录列表（可以为空）');
    }
    final inputRoots = input['roots'] as List;
    if (inputRoots.length > 50) {
      throw SettingsException('目录数量超过 50');
    }
    final names = <String>{};
    final paths = <String>{};
    final ids = <String>{};
    final rootsOut = <Map<String, dynamic>>[];
    for (final item in inputRoots) {
      final r = item is Map ? item : const <String, dynamic>{};
      final name = _strTrim(r['name']);
      final dir = _strTrim(r['path']);
      if (name.isEmpty ||
          dir.isEmpty ||
          RegExp(r'[\r\n\u0000]').hasMatch('$dir$name')) {
        throw SettingsException('每个目录都需要名称和有效路径');
      }
      final key = resolvePath(dir).toLowerCase();
      if (names.contains(name) || paths.contains(key)) {
        throw SettingsException('目录名称和路径不能重复');
      }
      names.add(name);
      paths.add(key);
      final id = jtruthy(r['id'])
          ? jsString(r['id'])
          : sha1Hex(key).substring(0, 12);
      if (ids.contains(id)) throw SettingsException('目录标识重复');
      ids.add(id);
      final tagText = _strTrim(r['tag']);
      rootsOut.add({
        'id': id,
        'name': name,
        'path': dir,
        'tag': tagText.isEmpty ? '正剧' : tagText,
      });
    }
    final mpv = _strTrim(input['mpv']);
    if (mpv.isNotEmpty) {
      final base = p.windows.basename(mpv);
      if (!RegExp(r'^mpv\.(exe|com)$', caseSensitive: false).hasMatch(base) ||
          RegExp(r'[\r\n\u0000]').hasMatch(mpv)) {
        throw SettingsException('请选择 mpv.exe 或 mpv.com');
      }
    }
    final proxy = _strTrim(input['proxy']);
    if (proxy.isNotEmpty &&
        !RegExp(r'^https?://[^\s]+$', caseSensitive: false).hasMatch(proxy)) {
      throw SettingsException('代理应为 http://127.0.0.1:7890 这样的地址，或留空');
    }
    final next = <String, dynamic>{
      ..._raw,
      'version': 1,
      'roots': rootsOut,
      'mpv': mpv,
      'proxy': proxy,
      'autoSync': jtruthy(input['autoSync']),
      'reusePlayer': jtruthy(input['reusePlayer']),
      'autoNext': jtruthy(input['autoNext']),
      // JS: input.danmakuPrefetch ?? raw.danmakuPrefetch ?? true
      'danmakuPrefetch':
          input['danmakuPrefetch'] ?? _raw['danmakuPrefetch'] ?? true,
    };
    if (jtruthy(input['clearToken'])) {
      next['bangumiToken'] = '';
    } else if (input['bangumiToken'] is String &&
        (input['bangumiToken'] as String).trim().isNotEmpty) {
      next['bangumiToken'] = (input['bangumiToken'] as String).trim();
    }
    if (jtruthy(input['clearDandan'])) {
      next['dandanAccount'] = '';
      next['dandanPassword'] = '';
    } else {
      final existing = _effectiveDandan();
      final savedAccount = existing.account;
      final savedPassword = existing.password.trim();
      final accountInput = input['dandanAccount'] is String
          ? (input['dandanAccount'] as String).trim()
          : '';
      final passwordInput = input['dandanPassword'] is String
          ? (input['dandanPassword'] as String).trim()
          : '';
      if (RegExp(r'[\r\n\u0000]').hasMatch('$accountInput$passwordInput')) {
        throw SettingsException('弹弹play 账号和密码不能包含换行符');
      }
      if (accountInput.isEmpty && passwordInput.isNotEmpty) {
        throw SettingsException('填写弹弹play 密码时也需要填写账号');
      }
      if (accountInput.isNotEmpty) {
        if (accountInput != savedAccount || savedPassword.isEmpty) {
          if (passwordInput.isEmpty) {
            throw SettingsException('首次配置或更换弹弹play 账号时需要填写密码');
          }
          next['dandanAccount'] = accountInput;
          next['dandanPassword'] = passwordInput;
        } else if (passwordInput.isNotEmpty) {
          // 账号来自编译期默认值或环境变量时，改密码也要显式落盘账号，
          // 否则下次读取只会看到 dandanPassword 而丢掉默认账号。
          next['dandanAccount'] = accountInput;
          next['dandanPassword'] = passwordInput;
        }
      }
    }
    return next;
  }

  /// 对应 config.js `relocate(next)`：只计算并返回要改写的数据，不落盘。
  RelocateResult relocate(Map<String, dynamic> next) {
    final oldRoots = _raw['roots'] is List ? _raw['roots'] as List : const [];
    final newRoots = next['roots'] is List ? next['roots'] as List : const [];
    final mappings = <_Mapping>[];
    for (final old in oldRoots) {
      if (old is! Map) continue;
      final oldPathRaw = old['path'] is String ? old['path'] as String : '';
      final oldId = jtruthy(old['id'])
          ? jsString(old['id'])
          : sha1Hex(oldPathRaw).substring(0, 12);
      Map? fresh;
      for (final r in newRoots) {
        if (r is Map && r['id'] == oldId) {
          fresh = r;
          break;
        }
      }
      if (fresh == null) continue;
      final from = resolvePath(oldPathRaw);
      final freshPathRaw = fresh['path'] is String
          ? fresh['path'] as String
          : '';
      final to = resolvePath(freshPathRaw);
      final oldName = old['name'] is String
          ? old['name'] as String
          : jsString(old['name'] ?? '');
      final name = fresh['name'] is String
          ? fresh['name'] as String
          : jsString(fresh['name'] ?? '');
      final tag = fresh['tag'] is String
          ? fresh['tag'] as String
          : jsString(fresh['tag'] ?? '');
      if (from != to || oldName != name) {
        mappings.add(
          _Mapping(from: from, to: to, oldName: oldName, name: name, tag: tag),
        );
      }
    }
    if (mappings.isEmpty) return RelocateResult(files: const [], shows: 0);
    _sortMappings(mappings);

    String mapPath(String value) {
      final lower = value.toLowerCase();
      for (final m in mappings) {
        final oldLower = m.from.toLowerCase();
        if (lower == oldLower ||
            lower.startsWith('$oldLower${p.windows.separator}')) {
          return m.to + value.substring(m.from.length);
        }
      }
      return value;
    }

    final libJson = readJsonFile(libraryFile, <String, dynamic>{
      'shows': <dynamic>[],
    });
    final ids = <String, String>{};
    var shows = 0;
    final libShows = libJson is Map && libJson['shows'] is List
        ? libJson['shows'] as List
        : const [];
    for (final s in libShows) {
      if (s is! Map) continue;
      final dir = s['dir'];
      if (dir is! String || dir.isEmpty) continue;
      final fresh = mapPath(dir);
      if (fresh != dir) {
        ids[sha1Hex(dir).substring(0, 12)] = sha1Hex(fresh).substring(0, 12);
        shows++;
      }
    }

    final idKeyRe = RegExp(r'^([a-f0-9]{12})([\s\S]*)$');
    String mapString(String value) {
      final moved = mapPath(value);
      if (moved != value) return moved;
      final m = idKeyRe.firstMatch(value);
      if (m != null) {
        final nextId = ids[m.group(1)];
        if (nextId != null) return nextId + m.group(2)!;
      }
      return value;
    }

    Object? walk(Object? value) {
      if (value is String) return mapString(value);
      if (value is List) return [for (final x in value) walk(x)];
      if (value is Map) {
        final out = <String, dynamic>{};
        for (final e in value.entries) {
          out[mapString('${e.key}')] = walk(e.value);
        }
        return out;
      }
      return value;
    }

    final files = <RelocatedFile>[];
    for (final name in const [
      'library.json',
      'meta.json',
      'progress.json',
      'durations.json',
    ]) {
      final file = p.join(dataDir, name);
      if (!File(file).existsSync()) continue;
      final before = File(file).readAsBytesSync();
      final parsed = jsonDecode(utf8.decode(before));
      final data = walk(parsed);
      if (name == 'library.json' && data is Map && data['shows'] is List) {
        for (final s in data['shows'] as List) {
          if (s is! Map) continue;
          for (final m in mappings) {
            if (s['root'] == m.oldName) {
              s['root'] = m.name;
              s['tag'] = m.tag;
              break;
            }
          }
        }
      }
      files.add(RelocatedFile(file: file, before: before, data: data));
    }
    return RelocateResult(files: files, shows: shows);
  }

  /// 备份文件不保留弹弹play密码；原文件格式不涉及该字段时保持字节不变。
  List<int> _backupBytes(String file, List<int> bytes) {
    if (file != settingsFile) return bytes;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) return bytes;
      final password = decoded['dandanPassword'];
      if (password is! String || password.isEmpty) return bytes;
      final copy = Map<String, dynamic>.from(decoded);
      copy['dandanPassword'] = '';
      return utf8.encode(const JsonEncoder.withIndent('  ').convert(copy));
    } catch (_) {
      return bytes;
    }
  }

  void _writeJsonAtomic(String file, Object? value) {
    File(file).parent.createSync(recursive: true);
    final temp = '$file.tmp-$pid';
    File(temp)
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(value));
    File(temp).renameSync(file);
  }

  /// 对应 config.js `save(input)`：校验 → 迁移 → 备份 → 写盘（失败回滚）→ 更新内存副本。
  SaveSettingsResult save(Map<String, dynamic>? input) {
    final next = validate(input);
    final changes = relocate(next);
    final now = _clock().toUtc();
    final stamp = now.toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final backup = p.join(dataDir, 'backups', stamp);
    final originals = <({String file, List<int> bytes})>[
      for (final f in changes.files) (file: f.file, bytes: f.before),
      if (File(settingsFile).existsSync())
        (file: settingsFile, bytes: File(settingsFile).readAsBytesSync()),
    ];
    if (originals.isNotEmpty) {
      Directory(backup).createSync(recursive: true);
      for (final o in originals) {
        File(p.join(backup, p.basename(o.file)))
            .writeAsBytesSync(_backupBytes(o.file, o.bytes));
      }
    }
    try {
      for (final f in changes.files) {
        _writeJsonAtomic(f.file, f.data);
      }
      _writeJsonAtomic(settingsFile, next);
      _raw = Map<String, dynamic>.from(next);
    } catch (e) {
      for (final o in originals) {
        try {
          File(o.file).writeAsBytesSync(o.bytes);
        } catch (_) {}
      }
      rethrow;
    }
    return SaveSettingsResult(
      migratedShows: changes.shows,
      backup: originals.isNotEmpty ? p.relative(backup, from: root) : null,
    );
  }
}

class _Mapping {
  _Mapping({
    required this.from,
    required this.to,
    required this.oldName,
    required this.name,
    required this.tag,
  });

  final String from;
  final String to;
  final String oldName;
  final String name;
  final String tag;
}

/// 稳定地按 from 长度降序排列（对应 JS `mappings.sort((a, b) => b.from.length - a.from.length)`）。
void _sortMappings(List<_Mapping> mappings) {
  final order = List<int>.generate(mappings.length, (i) => i);
  order.sort((i, j) {
    final c = mappings[j].from.length.compareTo(mappings[i].from.length);
    return c != 0 ? c : i.compareTo(j);
  });
  final copy = List<_Mapping>.of(mappings);
  for (var i = 0; i < order.length; i++) {
    mappings[i] = copy[order[i]];
  }
}
