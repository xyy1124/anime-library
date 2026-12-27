import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/core/sync_config.dart';
import 'package:anime_library/services/sync/s3_client.dart';
import 'package:anime_library/services/sync/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeS3 implements S3Api {
  final Map<String, List<int>> objects = {};
  final List<String> putLog = [];
  final List<String> deleted = [];
  final List<String> getLog = [];
  final List<String> listLog = [];
  final List<String> headLog = [];
  bool closed = false;

  void resetLogs() {
    putLog.clear();
    deleted.clear();
    getLog.clear();
    listLog.clear();
    headLog.clear();
  }

  String _etag(List<int> bytes) {
    // Fake 使用 FNV 风格的短哈希；同步服务仅比较 headEtag 与本地 MD5 是否一致，
    // 因此需要与 DataSyncService 的 md5 保持一致才能真正跳过上传。
    return _md5Hex(bytes);
  }

  @override
  Future<List<S3Object>> listObjects(String prefix) async {
    listLog.add(prefix);
    final out = <S3Object>[];
    for (final e in objects.entries) {
      if (!e.key.startsWith(prefix)) continue;
      out.add(S3Object(key: e.key, size: e.value.length, etag: _etag(e.value)));
    }
    return out;
  }

  @override
  Future<Uint8List?> getObject(String key) async {
    getLog.add(key);
    final v = objects[key];
    return v == null ? null : Uint8List.fromList(v);
  }

  @override
  Future<String?> headEtag(String key) async {
    headLog.add(key);
    final v = objects[key];
    return v == null ? null : _etag(v);
  }

  @override
  Future<void> putObject(
    String key,
    List<int> bytes, {
    String contentType = 'application/octet-stream',
  }) async {
    objects[key] = List<int>.from(bytes);
    putLog.add(key);
  }

  @override
  Future<void> deleteObject(String key) async {
    objects.remove(key);
    deleted.add(key);
  }

  @override
  Future<void> testConnection() async {}

  @override
  void close() {
    closed = true;
  }
}

String _md5Hex(List<int> bytes) => md5.convert(bytes).toString();

void main() {
  test('mergeProgressMaps：较新时间戳优先、done 粘滞、plays 取较大值', () {
    final local = <String, dynamic>{
      'a.mkv': {'d': 1400, 'p': 700, 't': 200, 'done': false, 'plays': 2},
      'b.mkv': {'d': 1400, 'p': 100, 't': 50, 'done': false},
      'c.mkv': {'d': 1400, 'p': 1390, 't': 80, 'done': true, 'plays': 1},
    };
    final remote = <String, dynamic>{
      'a.mkv': {'d': 1400, 'p': 500, 't': 100, 'done': true, 'plays': 5},
      'b.mkv': {'d': 1400, 'p': 300, 't': 90, 'done': false},
      'd.mkv': {'d': 1400, 'p': 10, 't': 60, 'done': false},
    };
    final merged = mergeProgressMaps(local, remote);
    expect(merged.keys.toList(), ['a.mkv', 'b.mkv', 'c.mkv', 'd.mkv']);
    final a = merged['a.mkv'] as Map<String, dynamic>;
    // 本地更新（t=200）：位置取本地 700，但 done 粘滞为 true，plays 取较大值 5。
    expect(a['p'], 700);
    expect(a['t'], 200);
    expect(a['done'], isTrue);
    expect(a['plays'], 5);
    final b = merged['b.mkv'] as Map<String, dynamic>;
    expect(b['p'], 300);
    expect(merged['c.mkv']['done'], isTrue);
    expect(merged['d.mkv']['p'], 10);
    // 不修改入参。
    expect(local['b.mkv']['p'], 100);
    expect(remote['a.mkv']['done'], true);
  });

  test('mergeDurationMaps：同一路径取较大值', () {
    final merged = mergeDurationMaps(
      {'a': 100, 'b': 200},
      {'a': 150, 'c': 300},
    );
    expect(merged, {'a': 150, 'b': 200, 'c': 300});
  });

  test('SyncConfig：默认前缀与对象键、JSON 往返、编译期默认值', () {
    final cfg = SyncConfig.fromJson({
      'endpoint': 'http://oss-cn-shanghai.aliyuncs.com/',
      'region': 'cn-shanghai',
      'bucket': 'demo-bucket',
      'prefix': '/anime-library/',
      'accessKey': 'ak',
      'secretKey': 'sk',
      'addressing': 'virtual',
      'tlsVerifySkip': true,
      'timeoutSec': 60,
      'concurrency': 8,
    });
    expect(cfg.isConfigured, isTrue);
    expect(cfg.normalizedPrefix, 'anime-library');
    expect(cfg.objectKey('progress.json'), 'anime-library/progress.json');
    expect(cfg.objectKey('/covers/a.jpg'), 'anime-library/covers/a.jpg');
    final back = SyncConfig.fromJson(cfg.toJson());
    expect(back.endpoint, cfg.endpoint);
    expect(back.bucket, 'demo-bucket');
    expect(back.prefix, 'anime-library');
    expect(back.usesVirtualHostedStyle, isTrue);
    final envCfg = SyncConfig.fromEnvironment();
    expect(envCfg.isConfigured, isFalse);
  });

  test('S3Signer：URI 编码、查询排序与 Authorization 结构', () {
    expect(S3Signer.uriEncode('a b/c').toString(), 'a%20b%2Fc');
    expect(S3Signer.uriEncode('a b/c', encodeSlash: false), 'a%20b/c');
    expect(S3Signer.uriEncode('魔女'), '%E9%AD%94%E5%A5%B3');
    expect(
      S3Signer.buildCanonicalQuery({'prefix': 'a/b', 'list-type': '2'}),
      'list-type=2&prefix=a%2Fb',
    );
    final auth = S3Signer.buildAuthorization(
      method: 'GET',
      canonicalUri: '/anime-library/progress.json',
      canonicalQuery: '',
      headers: {'host': 'demo-bucket.oss-cn-shanghai.aliyuncs.com'},
      payload: const [],
      accessKey: 'AKID',
      secretKey: 'SECRET',
      region: 'cn-shanghai',
      service: 's3',
      nowUtc: DateTime.utc(2026, 12, 19, 12, 0, 0),
    );
    expect(
      auth,
      startsWith(
        'AWS4-HMAC-SHA256 Credential=AKID/20261219/cn-shanghai/s3/aws4_request, ',
      ),
    );
    expect(
      auth,
      contains('SignedHeaders=host;x-amz-content-sha256;x-amz-date'),
    );
    expect(auth, contains('Signature='));
  });

  test('S3Client：Path-style 本地 HTTP 桩收发与 XML 解析', () async {
    final requests = <Map<String, String>>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((req) async {
      final body = await req.fold<List<int>>([], (a, b) => a..addAll(b));
      requests.add({
        'method': req.method,
        'uri': req.uri.toString(),
        'host': req.headers.value('host') ?? '',
        'auth': req.headers.value('authorization') ?? '',
        'accept-encoding': req.headers.value('accept-encoding') ?? '',
        'body': utf8.decode(body),
      });
      final key = req.uri.path;
      if (req.method == 'GET' && req.uri.queryParameters['list-type'] == '2') {
        req.response.statusCode = 200;
        req.response.write(
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
          '<IsTruncated>false</IsTruncated>'
          '<Contents><Key>anime-library/library.json</Key><Size>12</Size>'
          '<ETag>&quot;abc&quot;</ETag></Contents>'
          '</ListBucketResult>',
        );
      } else if (req.method == 'PUT') {
        req.response.statusCode = 200;
      } else if (req.method == 'GET' && key.endsWith('/missing.json')) {
        req.response.statusCode = 404;
        req.response.write(
          '<Error><Code>NoSuchKey</Code><Message>不存在</Message></Error>',
        );
      } else if (req.method == 'GET') {
        req.response.statusCode = 200;
        req.response.write('hello');
      } else if (req.method == 'HEAD') {
        req.response.statusCode = 200;
        req.response.headers.set('etag', '"ABC123"');
      }
      await req.response.close();
    });

    final cfg = SyncConfig(
      endpoint: 'http://127.0.0.1:${server.port}',
      region: 'cn-shanghai',
      bucket: 'demo',
      prefix: 'anime-library',
      accessKey: 'AKID',
      secretKey: 'SECRET',
      addressing: 'path',
    );
    final client = S3Client(config: cfg);
    addTearDown(client.close);

    final list = await client.listObjects('anime-library/');
    expect(list.single.key, 'anime-library/library.json');
    expect(list.single.size, 12);
    expect(list.single.etag, 'abc');

    await client.putObject('anime-library/progress.json', utf8.encode('{}'));
    expect(await client.getObject('anime-library/missing.json'), isNull);
    expect(await client.headEtag('anime-library/progress.json'), 'abc123');
    final bytes = await client.getObject('anime-library/library.json');
    expect(utf8.decode(bytes!), 'hello');

    final put = requests.firstWhere((r) => r['method'] == 'PUT');
    expect(put['uri'], '/demo/anime-library/progress.json');
    expect(put['host'], '127.0.0.1:${server.port}');
    expect(put['auth'], startsWith('AWS4-HMAC-SHA256 '));
    expect(put['body'], '{}');
    // OSS 在 Accept-Encoding: gzip 时会省略 HEAD 的 ETag，必须固定为 identity。
    expect(requests.every((r) => r['accept-encoding'] == 'identity'), isTrue);
  });

  test('多端同步：PC 推送元数据/封面并合并远端进度；手机拉取并回传进度', () async {
    final tmp = Directory.systemTemp.createTempSync('anime_sync_test_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final paths = AppPaths(tmp.path);
    Directory(paths.dataDir).createSync(recursive: true);
    Directory(paths.coversDir).createSync(recursive: true);
    final cfg = SyncConfig(
      endpoint: 'http://example.invalid',
      region: 'cn-shanghai',
      bucket: 'demo',
      prefix: 'anime-library',
      accessKey: 'ak',
      secretKey: 'sk',
    );
    final store = SyncConfigStore(paths.syncFile);
    store.saveSync(cfg);

    File(p.join(paths.dataDir, 'library.json'))
        .writeAsStringSync(jsonEncode({'generated': 1, 'shows': []}));
    File(p.join(paths.dataDir, 'meta.json')).writeAsStringSync(
      jsonEncode({
        'x': {'title': '测试'},
      }),
    );
    File(paths.progressFile).writeAsStringSync(
      jsonEncode({
        r'Z:\a\01.mkv': {
          'd': 1400,
          'p': 700,
          't': 200,
          'done': false,
          'plays': 2,
        },
      }),
    );
    File(paths.durationsFile)
        .writeAsStringSync(jsonEncode({r'Z:\a\01.mkv': 1400}));
    File(p.join(paths.coversDir, 'a.jpg')).writeAsBytesSync([1, 2, 3]);
    File(p.join(paths.coversDir, 'b.jpg')).writeAsBytesSync([4, 5]);

    final remote = _FakeS3();
    remote.objects['anime-library/progress.json'] = utf8.encode(
      jsonEncode({
        r'Z:\a\01.mkv': {
          'd': 1400,
          'p': 500,
          't': 100,
          'done': false,
          'plays': 5,
        },
        r'Z:\a\02.mkv': {'d': 1400, 'p': 1380, 't': 90, 'done': true},
      }),
    );
    remote.objects['anime-library/durations.json'] = utf8.encode(
      jsonEncode({r'Z:\a\01.mkv': 1440, r'Z:\a\02.mkv': 1400}),
    );
    // 远端已有一张相同大小/内容的封面 a.jpg，应跳过上传。
    remote.objects['anime-library/covers/a.jpg'] = [1, 2, 3];

    final pc = DataSyncService(
      paths: paths,
      configStore: store,
      role: SyncRole.pc,
      clientFactory: (_) => remote,
    );
    final pcResult = await pc.syncNow();
    expect(pcResult.uploadedJson, 2);
    expect(pcResult.progressUploaded, isTrue);
    expect(pcResult.progressMerged, greaterThanOrEqualTo(2));
    expect(pcResult.coversUploaded, 1); // 仅 b.jpg
    expect(remote.closed, isTrue);
    expect(
      (remote.objects.keys.toSet()),
      containsAll([
        'anime-library/library.json',
        'anime-library/meta.json',
        'anime-library/progress.json',
        'anime-library/durations.json',
        'anime-library/covers/a.jpg',
        'anime-library/covers/b.jpg',
      ]),
    );
    final localProgress =
        jsonDecode(File(paths.progressFile).readAsStringSync()) as Map;
    expect(localProgress[r'Z:\a\01.mkv']['p'], 700);
    expect(localProgress[r'Z:\a\01.mkv']['plays'], 5);
    expect(localProgress[r'Z:\a\02.mkv']['done'], isTrue);
    final remoteProgress = jsonDecode(
      utf8.decode(remote.objects['anime-library/progress.json']!),
    ) as Map;
    expect(remoteProgress.keys.toSet(), localProgress.keys.toSet());
    final localDur =
        jsonDecode(File(paths.durationsFile).readAsStringSync()) as Map;
    expect(localDur[r'Z:\a\01.mkv'], 1440);
    expect(localDur[r'Z:\a\02.mkv'], 1400);

    // 第二次同步：无变化，不应重复上传。
    remote.putLog.clear();
    final again = await pc.syncNow();
    expect(again.uploadedJson, 0);
    expect(again.coversUploaded, 0);
    expect(again.progressUploaded, isFalse);
    expect(again.summary, '已是最新');
    expect(remote.putLog, isEmpty);

    // 模拟 Android 端：空数据目录，从远端拉取并上传本地新增进度。
    final phoneDir = Directory.systemTemp.createTempSync('anime_sync_phone_');
    addTearDown(() {
      if (phoneDir.existsSync()) phoneDir.deleteSync(recursive: true);
    });
    final phonePaths = AppPaths(phoneDir.path);
    Directory(phonePaths.dataDir).createSync(recursive: true);
    final phoneStore = SyncConfigStore(phonePaths.syncFile);
    phoneStore.saveSync(cfg);
    File(phonePaths.progressFile).writeAsStringSync(
      jsonEncode({
        r'Z:\a\01.mkv': {
          'd': 1400,
          'p': 900,
          't': 300,
          'done': false,
          'plays': 1,
        },
      }),
    );
    final phoneRemote = _FakeS3()..objects.addAll(remote.objects);
    final phone = DataSyncService(
      paths: phonePaths,
      configStore: phoneStore,
      role: SyncRole.mobile,
      clientFactory: (_) => phoneRemote,
    );
    final phoneResult = await phone.syncNow();
    expect(phoneResult.downloadedJson, 2);
    expect(phoneResult.coversDownloaded, 2);
    expect(phoneResult.uploadedJson, 0);
    expect(phoneResult.progressUploaded, isTrue);
    expect(
      File(p.join(phonePaths.dataDir, 'library.json')).existsSync(),
      isTrue,
    );
    expect(File(p.join(phonePaths.coversDir, 'b.jpg')).readAsBytesSync(), [
      4,
      5,
    ]);
    final mergedPhone =
        jsonDecode(File(phonePaths.progressFile).readAsStringSync()) as Map;
    expect(mergedPhone[r'Z:\a\01.mkv']['p'], 900);
    expect(mergedPhone[r'Z:\a\02.mkv']['done'], isTrue);
    final remoteAfterPhone = jsonDecode(
      utf8.decode(phoneRemote.objects['anime-library/progress.json']!),
    ) as Map;
    expect(remoteAfterPhone[r'Z:\a\01.mkv']['p'], 900);

    // 手机端再次同步：不重复下载。
    phoneRemote.putLog.clear();
    final phoneAgain = await phone.syncNow();
    expect(phoneAgain.downloadedJson, 0);
    expect(phoneAgain.coversDownloaded, 0);
    expect(phoneAgain.progressUploaded, isFalse);
  });

  test('同步流量优化：无变化周期只做 HEAD/清单比对，不下载元数据也不 LIST 封面', () async {
    final tmp = Directory.systemTemp.createTempSync('anime_sync_opt_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final paths = AppPaths(tmp.path);
    Directory(paths.dataDir).createSync(recursive: true);
    Directory(paths.coversDir).createSync(recursive: true);
    final cfg = SyncConfig(
      endpoint: 'http://example.invalid',
      region: 'cn-shanghai',
      bucket: 'demo',
      prefix: 'anime-library',
      accessKey: 'ak',
      secretKey: 'sk',
    );
    final store = SyncConfigStore(paths.syncFile);
    store.saveSync(cfg);
    File(p.join(paths.dataDir, 'library.json'))
        .writeAsStringSync(jsonEncode({'generated': 1, 'shows': [1, 2, 3]}));
    File(p.join(paths.dataDir, 'meta.json'))
        .writeAsStringSync(jsonEncode({'x': {'title': '测试'}}));
    File(paths.progressFile).writeAsStringSync(
      jsonEncode({
        r'Z:\a\01.mkv': {'d': 1400, 'p': 700, 't': 200, 'done': false},
      }),
    );
    File(paths.durationsFile)
        .writeAsStringSync(jsonEncode({r'Z:\a\01.mkv': 1400}));
    File(p.join(paths.coversDir, 'a.jpg')).writeAsBytesSync([1, 2, 3]);
    File(p.join(paths.coversDir, 'b.jpg')).writeAsBytesSync([4, 5]);

    final remote = _FakeS3();
    final pc = DataSyncService(
      paths: paths,
      configStore: store,
      role: SyncRole.pc,
      clientFactory: (_) => remote,
    );
    await pc.syncNow();
    expect(
      remote.objects.containsKey('anime-library/covers-manifest.json'),
      isTrue,
    );

    // 电脑端第二轮：无变化时只 HEAD，不 LIST 封面、不 GET 元数据、不 PUT。
    remote.resetLogs();
    final pcAgain = await pc.syncNow();
    expect(pcAgain.uploadedJson, 0);
    expect(pcAgain.coversUploaded, 0);
    expect(remote.listLog, isEmpty);
    expect(
      remote.headLog,
      containsAll([
        'anime-library/library.json',
        'anime-library/meta.json',
        'anime-library/covers-manifest.json',
      ]),
    );
    expect(
      remote.getLog.where(
        (k) => !k.endsWith('/progress.json') && !k.endsWith('/durations.json'),
      ),
      isEmpty,
    );
    expect(remote.putLog, isEmpty);

    // 手机端首次同步：拉取元数据与封面，并缓存清单 ETag。
    final phoneDir = Directory.systemTemp.createTempSync('anime_sync_opt_phone_');
    addTearDown(() {
      if (phoneDir.existsSync()) phoneDir.deleteSync(recursive: true);
    });
    final phonePaths = AppPaths(phoneDir.path);
    Directory(phonePaths.dataDir).createSync(recursive: true);
    final phoneStore = SyncConfigStore(phonePaths.syncFile);
    phoneStore.saveSync(cfg);
    final phoneRemote = _FakeS3();
    for (final e in remote.objects.entries) {
      phoneRemote.objects[e.key] = List<int>.from(e.value);
    }
    final phone = DataSyncService(
      paths: phonePaths,
      configStore: phoneStore,
      role: SyncRole.mobile,
      clientFactory: (_) => phoneRemote,
    );
    final first = await phone.syncNow();
    expect(first.downloadedJson, 2);
    expect(first.coversDownloaded, 2);

    // 手机端第二轮：只 HEAD 元数据与封面清单，不 GET 正文、不 LIST 封面。
    phoneRemote.resetLogs();
    final second = await phone.syncNow();
    expect(second.downloadedJson, 0);
    expect(second.coversDownloaded, 0);
    expect(phoneRemote.listLog, isEmpty);
    expect(
      phoneRemote.getLog.where(
        (k) => !k.endsWith('/progress.json') && !k.endsWith('/durations.json'),
      ),
      isEmpty,
    );
    expect(
      phoneRemote.headLog,
      containsAll([
        'anime-library/library.json',
        'anime-library/meta.json',
        'anime-library/covers-manifest.json',
      ]),
    );

    // 电脑端修改文库并新增封面：不 LIST，直接按清单差异上传并更新清单。
    File(p.join(paths.dataDir, 'library.json'))
        .writeAsStringSync(jsonEncode({'generated': 2, 'shows': [1, 2, 3, 4]}));
    File(p.join(paths.coversDir, 'c.jpg')).writeAsBytesSync([9, 9]);
    remote.resetLogs();
    final third = await pc.syncNow();
    expect(third.uploadedJson, 1);
    expect(third.coversUploaded, 1);
    expect(remote.listLog, isEmpty);
    expect(
      remote.putLog,
      containsAll([
        'anime-library/library.json',
        'anime-library/covers/c.jpg',
        'anime-library/covers-manifest.json',
      ]),
    );

    // 手机端下一轮：清单 ETag 变化后只下载变化的文库与新增封面。
    for (final key in [
      'anime-library/library.json',
      'anime-library/covers/c.jpg',
      'anime-library/covers-manifest.json',
    ]) {
      phoneRemote.objects[key] = List<int>.from(remote.objects[key]!);
    }
    phoneRemote.resetLogs();
    final fourth = await phone.syncNow();
    expect(fourth.downloadedJson, 1);
    expect(fourth.coversDownloaded, 1);
    expect(phoneRemote.listLog, isEmpty);
    expect(phoneRemote.getLog, contains('anime-library/library.json'));
    expect(phoneRemote.getLog, contains('anime-library/covers/c.jpg'));
    expect(phoneRemote.getLog, isNot(contains('anime-library/meta.json')));
    expect(File(p.join(phonePaths.coversDir, 'c.jpg')).readAsBytesSync(), [
      9,
      9,
    ]);

    // 下载完成后再次同步：恢复纯 HEAD 比对。
    phoneRemote.resetLogs();
    final fifth = await phone.syncNow();
    expect(fifth.downloadedJson, 0);
    expect(fifth.coversDownloaded, 0);
    expect(phoneRemote.listLog, isEmpty);
    expect(
      phoneRemote.getLog.where(
        (k) => !k.endsWith('/progress.json') && !k.endsWith('/durations.json'),
      ),
      isEmpty,
    );
  });

  test('手机端同步：本地扫描结果在远端未变化时保留，远端更新后才覆盖', () async {
    final tmp = Directory.systemTemp.createTempSync('anime_sync_scan_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final paths = AppPaths(tmp.path);
    Directory(paths.dataDir).createSync(recursive: true);
    final cfg = SyncConfig(
      endpoint: 'http://example.invalid',
      region: 'cn-shanghai',
      bucket: 'demo',
      prefix: 'anime-library',
      accessKey: 'ak',
      secretKey: 'sk',
    );
    final store = SyncConfigStore(paths.syncFile);
    store.saveSync(cfg);
    final remote = _FakeS3();
    remote.objects['anime-library/library.json'] = utf8.encode(
      jsonEncode({
        'shows': [
          {'name': 'PC番'},
        ],
      }),
    );
    remote.objects['anime-library/meta.json'] = utf8.encode(
      jsonEncode({
        r'Z:\正追\PC番': {'title': 'PC番'},
      }),
    );
    final phone = DataSyncService(
      paths: paths,
      configStore: store,
      role: SyncRole.mobile,
      clientFactory: (_) => remote,
      coverSync: false,
    );
    final libFile = File(p.join(paths.dataDir, 'library.json'));
    final metaFile = File(p.join(paths.dataDir, 'meta.json'));

    final first = await phone.syncNow();
    expect(first.downloadedJson, 2);
    expect(libFile.readAsStringSync(), contains('PC番'));

    // 手机端 WebDAV 扫描写入新文库/元数据，远端仍是电脑端旧版本。
    final scannedLib = jsonEncode({
      'shows': [
        {'name': '手机扫描番'},
      ],
    });
    final scannedMeta = jsonEncode({
      r'Z:\正追\手机扫描番': {'title': '手机扫描番'},
    });
    libFile.writeAsStringSync(scannedLib);
    metaFile.writeAsStringSync(scannedMeta);

    remote.resetLogs();
    final second = await phone.syncNow();
    expect(second.downloadedJson, 0);
    expect(
      remote.getLog.where(
        (k) => !k.endsWith('/progress.json') && !k.endsWith('/durations.json'),
      ),
      isEmpty,
    );
    expect(libFile.readAsStringSync(), scannedLib);
    expect(metaFile.readAsStringSync(), scannedMeta);

    // 电脑端更新远端后，手机端拉取新版本并更新基线。
    final pcNewLib = jsonEncode({
      'shows': [
        {'name': 'PC新增番'},
      ],
    });
    final pcNewMeta = jsonEncode({
      r'Z:\正追\PC新增番': {'title': 'PC新增番'},
    });
    remote.objects['anime-library/library.json'] = utf8.encode(pcNewLib);
    remote.objects['anime-library/meta.json'] = utf8.encode(pcNewMeta);
    remote.resetLogs();
    final third = await phone.syncNow();
    expect(third.downloadedJson, 2);
    expect(libFile.readAsStringSync(), pcNewLib);
    expect(metaFile.readAsStringSync(), pcNewMeta);

    remote.resetLogs();
    final fourth = await phone.syncNow();
    expect(fourth.downloadedJson, 0);
    expect(
      remote.getLog.where(
        (k) => !k.endsWith('/progress.json') && !k.endsWith('/durations.json'),
      ),
      isEmpty,
    );
  });

  test('同步兼容：远端没有封面清单时手机回退 LIST 拉取封面', () async {
    final tmp = Directory.systemTemp.createTempSync('anime_sync_compat_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final paths = AppPaths(tmp.path);
    Directory(paths.dataDir).createSync(recursive: true);
    final cfg = SyncConfig(
      endpoint: 'http://example.invalid',
      region: 'cn-shanghai',
      bucket: 'demo',
      prefix: 'anime-library',
      accessKey: 'ak',
      secretKey: 'sk',
    );
    final store = SyncConfigStore(paths.syncFile);
    store.saveSync(cfg);
    final remote = _FakeS3();
    remote.objects['anime-library/covers/x.jpg'] = [7, 7, 7];
    final phone = DataSyncService(
      paths: paths,
      configStore: store,
      role: SyncRole.mobile,
      clientFactory: (_) => remote,
    );
    final result = await phone.syncNow();
    expect(remote.listLog, contains('anime-library/covers/'));
    expect(result.coversDownloaded, 1);
    expect(File(p.join(paths.coversDir, 'x.jpg')).readAsBytesSync(), [7, 7, 7]);
  });
}
