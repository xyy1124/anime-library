import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anime_library/core/dandan_defaults.dart';
import 'package:anime_library/data/network/http_transport.dart';
import 'package:anime_library/data/player/danmaku_service.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:anime_library/state/embedded_player_provider.dart';
import 'package:anime_library/state/media_source_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/app_harness.dart';
import 'helpers/fake_transport.dart';

Map<String, dynamic> _settingsInput({
  String? account,
  String? password,
  bool? clear,
  String proxy = '',
}) {
  final out = <String, dynamic>{
    'roots': const <Object>[],
    'mpv': '',
    'proxy': proxy,
    'autoSync': true,
    'reusePlayer': true,
    'autoNext': true,
    'danmakuPrefetch': true,
  };
  if (account != null) out['dandanAccount'] = account;
  if (password != null) out['dandanPassword'] = password;
  if (clear != null) out['clearDandan'] = clear;
  return out;
}

HttpResponse _redirect(String location) => HttpResponse(
  status: 302,
  bytes: Uint8List(0),
  headers: {'location': location},
);

Map<String, dynamic> _nipaComments(List<(String, String)> items) => {
  'count': items.length,
  'comments': [
    for (final (p, m) in items) {'p': p, 'm': m},
  ],
};

/// 可配置的 NipaPlay 中转假服务；[nativeLocation] 非空时弹幕接口返回 302。
Future<HttpResponse> Function(HttpRequestSpec) _nipaHandler({
  required String keyword,
  required String animeTitle,
  required int bangumiId,
  required String episodeNumber,
  required String episodeTitle,
  required int episodeId,
  String? nativeLocation,
  List<(String, String)>? directComments,
}) {
  final api = 'https://nipa.example/dandanplay/api/v2';
  return (req) async {
    final url = req.url;
    if (url == '$api/login') {
      expect(req.method, 'POST');
      final body = jsonDecode(req.body!) as Map<String, dynamic>;
      expect(body['userName'], 'user@example.com');
      expect(body['password'], 'secret-pass-123');
      return jsonResponse(200, {
        'success': true,
        'errorCode': 0,
        'token': 'tok-1',
      });
    }
    if (url.startsWith('$api/search/anime?keyword=')) {
      expect(
        url,
        '$api/search/anime?keyword=${Uri.encodeQueryComponent(keyword)}',
      );
      expect(req.headers['Authorization'], 'Bearer tok-1');
      return jsonResponse(200, {
        'animes': [
          {
            'animeId': bangumiId,
            'bangumiId': bangumiId,
            'animeTitle': animeTitle,
          },
        ],
      });
    }
    if (url == '$api/bangumi/$bangumiId') {
      expect(req.headers['Authorization'], 'Bearer tok-1');
      return jsonResponse(200, {
        'bangumi': {
          'episodes': [
            {
              'episodeId': episodeId,
              'episodeNumber': episodeNumber,
              'episodeTitle': episodeTitle,
            },
          ],
        },
      });
    }
    if (url.startsWith('$api/comment/$episodeId')) {
      expect(req.headers['Authorization'], 'Bearer tok-1');
      expect(req.followRedirects, isFalse);
      if (nativeLocation != null) return _redirect(nativeLocation);
      return jsonResponse(200, _nipaComments(directComments ?? const []));
    }
    if (nativeLocation != null && url == nativeLocation) {
      expect(req.headers.containsKey('Authorization'), isFalse);
      return jsonResponse(200, _nipaComments(directComments ?? const []));
    }
    return jsonResponse(404, {'error': 'not found'});
  };
}

Future<HttpResponse> _primaryHappyPath(HttpRequestSpec req) async {
  final url = req.url;
  if (url.startsWith('https://primary.example/api/v2/search/anime')) {
    return jsonResponse(200, {
      'animes': [
        {'animeId': 1, 'bangumiId': 77, 'animeTitle': '葬送的芙莉莲'},
      ],
    });
  }
  if (url == 'https://primary.example/api/v2/bangumi/77') {
    return jsonResponse(200, {
      'bangumi': {
        'episodes': [
          {'episodeId': 901, 'episodeNumber': '9', 'episodeTitle': '第9话'},
        ],
      },
    });
  }
  if (url ==
      'https://primary.example/api/v2/comment/901?withRelated=true&chConvert=1') {
    return jsonResponse(200, {
      'count': 1,
      'comments': [
        {'p': '1,1,16777215,abc', 'm': '主源弹幕'},
      ],
    });
  }
  return jsonResponse(404, {'error': 'not found'});
}

void main() {
  group('SettingsService 弹弹play账号', () {
    test('保存账号密码、留空保留、校验失败与清除', () {
      final home = TestHome.create();
      addTearDown(home.dispose);
      home.writeSettings({'roots': <Object>[], 'mpv': '', 'proxy': ''});
      final svc = SettingsService(home.dir.path, environment: const {});

      svc.save(
        _settingsInput(
          account: ' user@example.com ',
          password: ' secret-pass-123 ',
        ),
      );
      var raw = readJsonMap(home.paths.settingsFile);
      expect(raw['dandanAccount'], 'user@example.com');
      expect(raw['dandanPassword'], 'secret-pass-123');

      final view = svc.view();
      expect(view['dandanAccount'], 'user@example.com');
      expect(view['dandanConfigured'], isTrue);
      expect(jsonEncode(view).contains('secret-pass-123'), isFalse);

      // 备份 settings.json 时不保留密码，但实时配置仍保留。
      svc.save(_settingsInput(proxy: 'http://127.0.0.1:7890'));
      final backupDirs =
          Directory(p.join(home.dir.path, 'data', 'backups'))
              .listSync()
              .whereType<Directory>()
              .toList()
            ..sort((a, b) => b.path.compareTo(a.path));
      expect(backupDirs, isNotEmpty);
      final backupSettings = readJsonMap(
        p.join(backupDirs.first.path, 'settings.json'),
      );
      expect(backupSettings['dandanPassword'], '');
      expect(jsonEncode(backupSettings).contains('secret-pass-123'), isFalse);
      raw = readJsonMap(home.paths.settingsFile);
      expect(raw['dandanAccount'], 'user@example.com');
      expect(raw['dandanPassword'], 'secret-pass-123');

      // 留空密码不会抹掉已保存密码。
      svc.save(_settingsInput(account: 'user@example.com', password: ''));
      raw = readJsonMap(home.paths.settingsFile);
      expect(raw['dandanPassword'], 'secret-pass-123');

      // 更换账号但没填密码：拒绝，且不改动文件。
      expect(
        () => svc.save(
          _settingsInput(account: 'other@example.com', password: ''),
        ),
        throwsA(isA<SettingsException>()),
      );
      raw = readJsonMap(home.paths.settingsFile);
      expect(raw['dandanAccount'], 'user@example.com');

      // 只有密码没有账号：拒绝。
      expect(
        () => svc.save(_settingsInput(account: '', password: 'only-pass')),
        throwsA(isA<SettingsException>()),
      );

      // 更换账号并填写新密码。
      svc.save(
        _settingsInput(
          account: 'other@example.com',
          password: 'new-secret-456',
        ),
      );
      raw = readJsonMap(home.paths.settingsFile);
      expect(raw['dandanAccount'], 'other@example.com');
      expect(raw['dandanPassword'], 'new-secret-456');

      // 清除账号后即使重新加载也保持未配置。
      svc.save(_settingsInput(clear: true));
      raw = readJsonMap(home.paths.settingsFile);
      expect(raw['dandanAccount'], '');
      expect(raw['dandanPassword'], '');
      final svc2 = SettingsService(home.dir.path, environment: const {});
      expect(svc2.view()['dandanConfigured'], isFalse);
      expect(svc2.view()['dandanAccount'], '');
      expect(svc2.load().dandanPassword, isEmpty);
    });

    test('个人构建默认账号：首次生效、保存其它设置保留、清除后不再回退', () {
      final home = TestHome.create();
      addTearDown(home.dispose);
      home.writeSettings({'roots': <Object>[], 'mpv': '', 'proxy': ''});
      const defaults = DandanDefaults(
        account: 'default@example.com',
        password: 'default-secret-789',
      );
      final svc = SettingsService(
        home.dir.path,
        environment: const {},
        dandanDefaults: defaults,
      );
      var cfg = svc.load();
      expect(cfg.dandanAccount, 'default@example.com');
      expect(cfg.dandanPassword, 'default-secret-789');
      final view = svc.view();
      expect(view['dandanAccount'], 'default@example.com');
      expect(view['dandanConfigured'], isTrue);
      expect(jsonEncode(view).contains('default-secret-789'), isFalse);

      // 只改代理等其它设置：不改写账号字段，默认账号继续生效。
      svc.save(
        _settingsInput(
          account: 'default@example.com',
          password: '',
          proxy: 'http://127.0.0.1:7890',
        ),
      );
      var raw = readJsonMap(home.paths.settingsFile);
      expect(raw['proxy'], 'http://127.0.0.1:7890');
      expect(raw.containsKey('dandanAccount'), isFalse);
      expect(raw.containsKey('dandanPassword'), isFalse);
      cfg = svc.load();
      expect(cfg.dandanAccount, 'default@example.com');
      expect(cfg.dandanPassword, 'default-secret-789');

      // 只改密码：账号与密码一起显式落盘，避免丢失编译期默认账号。
      svc.save(
        _settingsInput(
          account: 'default@example.com',
          password: 'changed-pass-000',
        ),
      );
      raw = readJsonMap(home.paths.settingsFile);
      expect(raw['dandanAccount'], 'default@example.com');
      expect(raw['dandanPassword'], 'changed-pass-000');
      cfg = svc.load();
      expect(cfg.dandanAccount, 'default@example.com');
      expect(cfg.dandanPassword, 'changed-pass-000');

      // 用户显式移除后，settings.json 里的空值覆盖编译期默认值。
      svc.save(_settingsInput(clear: true));
      final reloaded = SettingsService(
        home.dir.path,
        environment: const {},
        dandanDefaults: defaults,
      );
      expect(reloaded.view()['dandanConfigured'], isFalse);
      expect(reloaded.load().dandanAccount, isEmpty);
      expect(reloaded.load().dandanPassword, isEmpty);
    });

    test('环境变量优先于文件与编译期默认值，且公开构建默认值为空', () {
      expect(DandanDefaults.fromEnvironment.account, isEmpty);
      expect(DandanDefaults.fromEnvironment.password, isEmpty);

      final home = TestHome.create();
      addTearDown(home.dispose);
      home.writeSettings({'roots': <Object>[], 'mpv': '', 'proxy': ''});
      const defaults = DandanDefaults(
        account: 'default@example.com',
        password: 'default-secret-789',
      );
      final svc = SettingsService(
        home.dir.path,
        environment: const {
          'DANDANPLAY_ACCOUNT': 'env@example.com',
          'DANDANPLAY_PASSWORD': 'env-pass',
        },
        dandanDefaults: defaults,
      );
      final cfg = svc.load();
      expect(cfg.dandanAccount, 'env@example.com');
      expect(cfg.dandanPassword, 'env-pass');
    });
  });

  group('DanmakuService 弹弹play账号源（NipaPlay 中转）', () {
    late Directory tempDir;
    late int now;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('anime_dandan_test_');
      now = 1700000000000;
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    DanmakuService makeService(
      HttpTransport transport, {
      String account = 'user@example.com',
      String password = 'secret-pass-123',
      String baseUrl = 'https://primary.example',
    }) => DanmakuService(
      transport: transport,
      cacheDir: p.join(tempDir.path, 'data', 'danmaku'),
      baseUrl: baseUrl,
      nipaplayBaseUrls: const ['https://nipa.example/dandanplay'],
      dandanAccount: account,
      dandanPassword: password,
      proxy: '',
      nowMs: () => now,
    );

    test('配置账号后优先走 NipaPlay：登录、搜索、详情、302 原生弹幕并缓存', () async {
      const title = '上伊那牡丹，酒醉身姿似百合花般';
      const native =
          'https://cas2.dandanplay.net/api/comment/192060001?sign=abc';
      final transport = FakeTransport(
        _nipaHandler(
          keyword: title,
          animeTitle: title,
          bangumiId: 19206,
          episodeNumber: '1',
          episodeTitle: '第1话',
          episodeId: 192060001,
          nativeLocation: native,
          directComments: [
            ('12.5,1,16777215,abc', '弹弹play弹幕一'),
            ('3,5,16711680,abc', '弹弹play弹幕二'),
          ],
        ),
      );
      final service = makeService(transport);
      final result = await service.fetch(
        showTitle: title,
        episodeNumber: 1,
        episodeName: '01.mkv',
      );
      expect(result.ok, isTrue);
      expect(result.fromCache, isFalse);
      expect(result.source, 'dandan');
      expect(result.animeTitle, title);
      expect(result.episodeTitle, '第1话');
      expect(result.comments.map((c) => c.text).toList(), [
        '弹弹play弹幕二',
        '弹弹play弹幕一',
      ]);
      expect(result.comments.map((c) => c.mode).toList(), [5, 1]);
      expect(result.comments.last.color, 16777215);

      final urls = transport.urls;
      expect(urls.first, 'https://nipa.example/dandanplay/api/v2/login');
      expect(urls, contains(native));
      for (final other in [
        'https://primary.example/',
        'https://danmaku-api.152468.xyz/',
        'https://www.5dm.dev/',
        'https://api.animeko.org/',
        'https://api.agm.lat/',
      ]) {
        expect(urls.any((u) => u.startsWith(other)), isFalse, reason: other);
      }
      final cacheDir = Directory(p.join(tempDir.path, 'data', 'danmaku'));
      final cacheFile = cacheDir.listSync().whereType<File>().single;
      final cacheRaw = readJsonMap(cacheFile.path);
      expect(cacheRaw['source'], 'dandan');
      expect(jsonEncode(cacheRaw).contains('secret-pass-123'), isFalse);

      final requestCount = transport.requests.length;
      final cached = await service.fetch(
        showTitle: title,
        episodeNumber: 1,
        episodeName: '01.mkv',
      );
      expect(cached.fromCache, isTrue);
      expect(cached.source, 'dandan');
      expect(cached.comments.map((c) => c.text).toList(), [
        '弹弹play弹幕二',
        '弹弹play弹幕一',
      ]);
      expect(transport.requests.length, requestCount);
    });

    test('NipaPlay 弹幕接口直接返回 200 JSON 时也能解析', () async {
      final transport = FakeTransport(
        _nipaHandler(
          keyword: '葬送的芙莉莲',
          animeTitle: '葬送的芙莉莲',
          bangumiId: 77,
          episodeNumber: '9',
          episodeTitle: '第9话',
          episodeId: 901,
          directComments: [('1,1,16777215,abc', '直接返回弹幕')],
        ),
      );
      final result = await makeService(transport)
          .fetch(showTitle: '葬送的芙莉莲', episodeNumber: 9);
      expect(result.ok, isTrue);
      expect(result.source, 'dandan');
      expect(result.episodeTitle, '第9话');
      expect(result.comments.single.text, '直接返回弹幕');
    });

    test('NipaPlay 令牌 401 时重新登录并重试一次', () async {
      var logins = 0;
      final transport = FakeTransport((req) async {
        final url = req.url;
        if (url == 'https://nipa.example/dandanplay/api/v2/login') {
          logins++;
          return jsonResponse(200, {
            'success': true,
            'errorCode': 0,
            'token': 'tok-$logins',
          });
        }
        if (url.startsWith(
          'https://nipa.example/dandanplay/api/v2/search/anime',
        )) {
          if (req.headers['Authorization'] == 'Bearer tok-1') {
            return jsonResponse(401, {'error': 'expired'});
          }
          expect(req.headers['Authorization'], 'Bearer tok-2');
          return jsonResponse(200, {
            'animes': [
              {'animeId': 1, 'bangumiId': 77, 'animeTitle': '葬送的芙莉莲'},
            ],
          });
        }
        if (url == 'https://nipa.example/dandanplay/api/v2/bangumi/77') {
          expect(req.headers['Authorization'], 'Bearer tok-2');
          return jsonResponse(200, {
            'bangumi': {
              'episodes': [
                {'episodeId': 901, 'episodeNumber': '9', 'episodeTitle': '第9话'},
              ],
            },
          });
        }
        if (url.startsWith(
          'https://nipa.example/dandanplay/api/v2/comment/901',
        )) {
          expect(req.headers['Authorization'], 'Bearer tok-2');
          return jsonResponse(
            200,
            _nipaComments([('1,1,16777215,abc', '重登后弹幕')]),
          );
        }
        return jsonResponse(404, {'error': 'not found'});
      });
      final result = await makeService(transport)
          .fetch(showTitle: '葬送的芙莉莲', episodeNumber: 9);
      expect(result.ok, isTrue);
      expect(result.source, 'dandan');
      expect(result.comments.single.text, '重登后弹幕');
      expect(logins, 2);
      final searchAuth = [
        for (final r in transport.requests)
          if (r.url.startsWith(
            'https://nipa.example/dandanplay/api/v2/search/anime',
          ))
            r.headers['Authorization'],
      ];
      expect(searchAuth, ['Bearer tok-1', 'Bearer tok-2']);
    });

    test('账号登录失败时回退到主接口，不阻断播放', () async {
      final transport = FakeTransport((req) async {
        final url = req.url;
        if (url == 'https://nipa.example/dandanplay/api/v2/login') {
          return jsonResponse(200, {
            'success': false,
            'errorCode': 10,
            'errorMessage': '账号不存在或密码错误',
          });
        }
        return _primaryHappyPath(req);
      });
      final result = await makeService(
        transport,
        account: 'bad@example.com',
        password: 'wrong',
      ).fetch(showTitle: '葬送的芙莉莲', episodeNumber: 9);
      expect(result.ok, isTrue);
      expect(result.source, 'primary');
      expect(result.comments.single.text, '主源弹幕');
      expect(
        transport.urls.where(
          (u) => u == 'https://nipa.example/dandanplay/api/v2/login',
        ),
        hasLength(1),
      );
      expect(
        transport.urls,
        contains(
          'https://primary.example/api/v2/search/anime?keyword=${Uri.encodeQueryComponent('葬送的芙莉莲')}',
        ),
      );
    });

    test('旧兜底源缓存遇到已配置账号时让位，重拉完整弹弹play弹幕并覆盖缓存', () async {
      final primaryTransport = FakeTransport(_primaryHappyPath);
      final primaryService = DanmakuService(
        transport: primaryTransport,
        cacheDir: p.join(tempDir.path, 'data', 'danmaku'),
        baseUrl: 'https://primary.example',
        proxy: '',
        nowMs: () => now,
      );
      final first = await primaryService.fetch(
        showTitle: '葬送的芙莉莲',
        episodeNumber: 9,
      );
      expect(first.source, 'primary');
      expect(first.comments.single.text, '主源弹幕');
      // 未配置账号时旧缓存正常命中。
      final cached = await primaryService.fetch(
        showTitle: '葬送的芙莉莲',
        episodeNumber: 9,
      );
      expect(cached.fromCache, isTrue);

      final nipaTransport = FakeTransport(
        _nipaHandler(
          keyword: '葬送的芙莉莲',
          animeTitle: '葬送的芙莉莲',
          bangumiId: 77,
          episodeNumber: '9',
          episodeTitle: '第9话',
          episodeId: 901,
          directComments: [('1,1,16777215,abc', '弹弹play完整弹幕')],
        ),
      );
      final withAccount = makeService(nipaTransport);
      final upgraded = await withAccount.fetch(
        showTitle: '葬送的芙莉莲',
        episodeNumber: 9,
      );
      expect(upgraded.source, 'dandan');
      expect(upgraded.fromCache, isFalse);
      expect(upgraded.comments.single.text, '弹弹play完整弹幕');
      expect(
        nipaTransport.urls.any((u) => u.startsWith('https://primary.example')),
        isFalse,
      );

      final requestCount = nipaTransport.requests.length;
      final cachedAgain = await withAccount.fetch(
        showTitle: '葬送的芙莉莲',
        episodeNumber: 9,
      );
      expect(cachedAgain.fromCache, isTrue);
      expect(cachedAgain.source, 'dandan');
      expect(cachedAgain.comments.single.text, '弹弹play完整弹幕');
      expect(nipaTransport.requests.length, requestCount);
    });

    test('并发 fetch 共享同一在途请求，不重复登录和下载', () async {
      final gate = Completer<void>();
      final base = _nipaHandler(
        keyword: '葬送的芙莉莲',
        animeTitle: '葬送的芙莉莲',
        bangumiId: 77,
        episodeNumber: '9',
        episodeTitle: '第9话',
        episodeId: 901,
        directComments: [('1,1,16777215,abc', '共享弹幕')],
      );
      final transport = FakeTransport((req) async {
        if (req.url.contains('/api/v2/comment/')) {
          await gate.future;
        }
        return base(req);
      });
      final service = makeService(transport);
      final f1 = service.fetch(showTitle: '葬送的芙莉莲', episodeNumber: 9);
      final f2 = service.fetch(showTitle: '葬送的芙莉莲', episodeNumber: 9);
      for (
        var i = 0;
        i < 100 &&
            transport.requests
                .where((r) => r.url.contains('/api/v2/comment/'))
                .isEmpty;
        i++
      ) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(
        transport.requests.where((r) => r.url.contains('/api/v2/comment/')),
        hasLength(1),
      );
      gate.complete();
      final results = await Future.wait([f1, f2]);
      expect(results[0].comments.single.text, '共享弹幕');
      expect(results[1].comments.single.text, '共享弹幕');
      expect(
        transport.requests.where((r) => r.url.endsWith('/api/v2/login')),
        hasLength(1),
      );
      expect(
        transport.requests.where((r) => r.url.contains('/api/v2/search/anime')),
        hasLength(1),
      );
      expect(
        transport.requests.where((r) => r.url.contains('/api/v2/comment/')),
        hasLength(1),
      );
    });

    test('主源异常且兜底源无结果时回退到过期缓存，而不是返回空成功', () async {
      final warm = DanmakuService(
        transport: FakeTransport(_primaryHappyPath),
        cacheDir: p.join(tempDir.path, 'data', 'danmaku'),
        baseUrl: 'https://primary.example',
        proxy: '',
        nowMs: () => now,
      );
      final first = await warm.fetch(showTitle: '葬送的芙莉莲', episodeNumber: 9);
      expect(first.comments.single.text, '主源弹幕');
      now += const Duration(days: 8).inMilliseconds;

      final failTransport = FakeTransport((req) async {
        final url = req.url;
        if (url.startsWith('https://primary.example/')) {
          throw HttpTransportException('主源不可用');
        }
        if (url.startsWith('https://www.5dm.dev/?')) {
          return textResponse(200, '<html><body>没有结果</body></html>');
        }
        if (url == 'https://api.agm.lat/v0/search/subjects?limit=10&offset=0') {
          return jsonResponse(200, {'data': <Object>[], 'total': 0});
        }
        return jsonResponse(404, {'error': 'not found'});
      });
      final service = DanmakuService(
        transport: failTransport,
        cacheDir: p.join(tempDir.path, 'data', 'danmaku'),
        baseUrl: 'https://primary.example',
        proxy: '',
        nowMs: () => now,
      );
      final result = await service.fetch(showTitle: '葬送的芙莉莲', episodeNumber: 9);
      expect(result.ok, isTrue);
      expect(result.fromCache, isTrue);
      expect(result.comments.single.text, '主源弹幕');
      expect(result.message, '弹幕服务不可用，已使用缓存');
      expect(result.source, 'primary');
    });

    test('账号源失败后短暂冷却，期间直接走主接口不重复等待', () async {
      var logins = 0;
      final transport = FakeTransport((req) async {
        if (req.url == 'https://nipa.example/dandanplay/api/v2/login') {
          logins++;
          return jsonResponse(200, {
            'success': false,
            'errorCode': 10,
            'errorMessage': '账号不存在或密码错误',
          });
        }
        return _primaryHappyPath(req);
      });
      final service = makeService(
        transport,
        account: 'bad@example.com',
        password: 'wrong',
      );
      final r1 = await service.fetch(showTitle: '葬送的芙莉莲', episodeNumber: 9);
      expect(r1.source, 'primary');
      expect(logins, 1);

      now += 1000;
      final r2 = await service.fetch(showTitle: '葬送的芙莉莲', episodeNumber: 10);
      expect(r2.ok, isTrue);
      expect(logins, 1);

      now += 46000;
      await service.fetch(showTitle: '葬送的芙莉莲', episodeNumber: 11);
      expect(logins, 2);
    });

    test('只允许 HTTPS 中转；测试登录不污染播放会话令牌', () async {
      expect(DanmakuService.kDefaultNipaplayBaseUrls, isNotEmpty);
      expect(
        DanmakuService.kDefaultNipaplayBaseUrls.every(
          (u) => u.startsWith('https://'),
        ),
        isTrue,
      );

      // 明文 HTTP 网关不会收到账号密码请求。
      final insecure = FakeTransport(
        (req) async => throw StateError('不应发送请求：${req.url}'),
      );
      final insecureService = DanmakuService(
        transport: insecure,
        cacheDir: p.join(tempDir.path, 'data', 'danmaku'),
        nipaplayBaseUrls: const ['http://insecure.example/dandanplay'],
        dandanAccount: 'user@example.com',
        dandanPassword: 'secret-pass-123',
        proxy: '',
        nowMs: () => now,
      );
      await expectLater(
        insecureService.verifyDandanLogin(
          account: 'user@example.com',
          password: 'secret-pass-123',
        ),
        throwsA(
          isA<HttpTransportException>().having(
            (e) => e.message,
            'message',
            contains('HTTPS'),
          ),
        ),
      );
      expect(insecure.requests, isEmpty);

      // 已保存账号 saved 时，用草稿账号 draft 测试登录，后续 fetch 仍用 saved 登录。
      final savedTransport = FakeTransport((req) async {
        final url = req.url;
        if (url == 'https://nipa.example/dandanplay/api/v2/login') {
          final body = jsonDecode(req.body!) as Map<String, dynamic>;
          return jsonResponse(200, {
            'success': true,
            'errorCode': 0,
            'token': 'tok-${body['userName']}',
          });
        }
        if (url.startsWith(
          'https://nipa.example/dandanplay/api/v2/search/anime',
        )) {
          if (req.headers['Authorization'] != 'Bearer tok-saved@example.com') {
            return jsonResponse(401, {'error': 'wrong account token'});
          }
          return jsonResponse(200, {
            'animes': [
              {'animeId': 1, 'bangumiId': 77, 'animeTitle': '葬送的芙莉莲'},
            ],
          });
        }
        if (url == 'https://nipa.example/dandanplay/api/v2/bangumi/77') {
          expect(req.headers['Authorization'], 'Bearer tok-saved@example.com');
          return jsonResponse(200, {
            'bangumi': {
              'episodes': [
                {'episodeId': 901, 'episodeNumber': '9', 'episodeTitle': '第9话'},
              ],
            },
          });
        }
        if (url.startsWith(
          'https://nipa.example/dandanplay/api/v2/comment/901',
        )) {
          expect(req.headers['Authorization'], 'Bearer tok-saved@example.com');
          return jsonResponse(
            200,
            _nipaComments([('1,1,16777215,abc', '正常弹幕')]),
          );
        }
        return jsonResponse(404, {'error': 'not found'});
      });
      final savedService = makeService(
        savedTransport,
        account: 'saved@example.com',
        password: 'saved-pass',
      );
      await savedService.verifyDandanLogin(
        account: 'draft@example.com',
        password: 'draft-pass',
      );
      final result = await savedService.fetch(
        showTitle: '葬送的芙莉莲',
        episodeNumber: 9,
      );
      expect(result.source, 'dandan');
      expect(result.comments.single.text, '正常弹幕');
      final logins = savedTransport.requests
          .where((r) => r.url.endsWith('/api/v2/login'))
          .toList();
      expect(logins, hasLength(2));
      expect(
        (jsonDecode(logins.first.body!) as Map)['userName'],
        'draft@example.com',
      );
      expect(
        (jsonDecode(logins.last.body!) as Map)['userName'],
        'saved@example.com',
      );
    });

    test('测试登录：成功与失败信息', () async {
      final okTransport = FakeTransport((req) async {
        if (req.url == 'https://nipa.example/dandanplay/api/v2/login') {
          return jsonResponse(200, {
            'success': true,
            'errorCode': 0,
            'token': 'tok-ok',
          });
        }
        return jsonResponse(404, {'error': 'not found'});
      });
      final okService = makeService(okTransport);
      await okService.verifyDandanLogin(
        account: 'user@example.com',
        password: 'secret-pass-123',
      );
      expect(okTransport.requests, hasLength(1));

      final badTransport = FakeTransport((req) async {
        return jsonResponse(200, {
          'success': false,
          'errorCode': 10,
          'errorMessage': '账号不存在或密码错误',
        });
      });
      final badService = makeService(badTransport);
      await expectLater(
        badService.verifyDandanLogin(
          account: 'bad@example.com',
          password: 'wrong',
        ),
        throwsA(
          isA<HttpTransportException>().having(
            (e) => e.message,
            'message',
            '账号不存在或密码错误',
          ),
        ),
      );
    });
  });

  group('设置页弹弹play账号界面', () {
    testWidgets('首页加载即预热接着看首部的弹幕缓存', (tester) async {
      final home = TestHome.create();
      addTearDown(home.dispose);
      home.seedStandard();
      home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': true});
      final transport = FakeTransport((req) async {
        final url = req.url;
        if (url.contains('/api/v2/search/anime')) {
          return jsonResponse(200, {
            'animes': [
              {'animeId': 1, 'bangumiId': 77, 'animeTitle': '葬送的芙莉莲'},
            ],
          });
        }
        if (url.endsWith('/api/v2/bangumi/77')) {
          return jsonResponse(200, {
            'bangumi': {
              'episodes': [
                {'episodeId': 901, 'episodeNumber': '9', 'episodeTitle': '第9话'},
                {
                  'episodeId': 910,
                  'episodeNumber': '10',
                  'episodeTitle': '第10话',
                },
              ],
            },
          });
        }
        if (url.contains('/api/v2/comment/901')) {
          return jsonResponse(200, {
            'comments': [
              {'p': '1,1,16777215,a', 'm': '预热弹幕'},
            ],
          });
        }
        if (url.contains('/api/v2/comment/910')) {
          return jsonResponse(200, {
            'comments': [
              {'p': '1,1,16777215,a', 'm': '下集预热'},
            ],
          });
        }
        return jsonResponse(404, {'error': 'not found'});
      });
      await pumpTestApp(tester, home, transport: transport);
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final cacheDir = Directory(home.paths.danmakuDir);
      expect(cacheDir.existsSync(), isTrue);
      expect(cacheDir.listSync().whereType<File>(), hasLength(1));
      expect(
        transport.urls.any((u) => u.contains('/api/v2/comment/901')),
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    });

    testWidgets('桌面设置页填写并保存弹弹play账号密码，不回显明文', (tester) async {
      final home = TestHome.create();
      addTearDown(home.dispose);
      home.seedStandard();
      final app = await pumpTestApp(tester, home);
      final beforeService = app.container.read(danmakuServiceProvider);
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bangumi 与网络'));
      await tester.pumpAndSettle();

      final accountField = find.byWidgetPredicate(
        (w) =>
            w is TextField && w.decoration?.hintText == '弹弹play 普通账号（邮箱或用户名）',
      );
      final passwordField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '弹弹play 密码',
      );
      expect(accountField, findsOneWidget);
      expect(passwordField, findsOneWidget);
      expect(tester.widget<TextField>(passwordField).obscureText, isTrue);

      await tester.ensureVisible(accountField);
      await tester.enterText(accountField, 'user@example.com');
      await tester.ensureVisible(passwordField);
      await tester.enterText(passwordField, 'secret-pass-123');
      await tester.ensureVisible(find.text('保存设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存设置'));
      await tester.pumpAndSettle();

      final saved = readJsonMap(home.paths.settingsFile);
      expect(saved['dandanAccount'], 'user@example.com');
      expect(saved['dandanPassword'], 'secret-pass-123');
      final afterService = app.container.read(danmakuServiceProvider);
      expect(identical(beforeService, afterService), isFalse);
      expect(afterService.dandanAccount, 'user@example.com');
      expect(afterService.dandanPassword, 'secret-pass-123');
      expect(find.textContaining('secret-pass-123'), findsNothing);
      // 保存后密码输入框清空且提示已保存。
      final savedPasswordHint = find.text('已保存密码，留空不修改');
      await tester.ensureVisible(savedPasswordHint);
      expect(savedPasswordHint, findsOneWidget);
      expect(find.text('账号已保存'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    });

    testWidgets('手机窄屏下可滚动看到弹弹play账号卡片并保存', (tester) async {
      final home = TestHome.create();
      addTearDown(home.dispose);
      home.seedStandard();
      await pumpTestApp(
        tester,
        home,
        surface: const Size(390, 844),
        overrides: [mobileUiProvider.overrideWithValue(true)],
      );
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bangumi 与网络'));
      await tester.pumpAndSettle();

      final cardTitle = find.text('弹弹play 账号（可选）');
      await tester.ensureVisible(cardTitle);
      await tester.pumpAndSettle();
      expect(cardTitle, findsOneWidget);

      final accountField = find.byWidgetPredicate(
        (w) =>
            w is TextField && w.decoration?.hintText == '弹弹play 普通账号（邮箱或用户名）',
      );
      final passwordField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '弹弹play 密码',
      );
      await tester.ensureVisible(accountField);
      await tester.enterText(accountField, 'mobile@example.com');
      await tester.ensureVisible(passwordField);
      await tester.enterText(passwordField, 'mobile-secret-123');
      await tester.ensureVisible(find.text('保存设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存设置'));
      await tester.pumpAndSettle();
      final saved = readJsonMap(home.paths.settingsFile);
      expect(saved['dandanAccount'], 'mobile@example.com');
      expect(saved['dandanPassword'], 'mobile-secret-123');
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    });
  });
}
