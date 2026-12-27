import 'dart:convert';
import 'dart:io';

import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/data/api/backend.dart';
import 'package:anime_library/data/json_store.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/app_harness.dart' show epJson;
import 'helpers/fake_transport.dart';

/// 单部番剧的 AI 歧义分类（详情页「更多 → AI 修正歧义分类」后端逻辑）。
void main() {
  late Directory base;
  late String home;
  late String showDir;

  setUp(() {
    base = Directory.systemTemp.createTempSync('anime_ai_classify_test_');
    home = w(base.path, 'home');
    showDir = w(home, 'media', '测试番');
    Directory(w(home, 'data')).createSync(recursive: true);
    putJson(w(home, 'data', 'settings.json'), {
      'roots': [
        {'id': 'r1', 'name': '正追', 'path': w(home, 'media'), 'tag': '新番'},
      ],
      'mpv': '',
      'proxy': '',
      'bangumiToken': '',
      'autoSync': false,
    });
    final eps = [
      epJson(showDir, 'EP01.mkv', num: 1),
      epJson(showDir, 'Movie 01 特典.mkv'),
      epJson(showDir, 'NCOP1.mkv'),
    ];
    putJson(w(home, 'data', 'library.json'), {
      'generated': 1,
      'missingRoots': <dynamic>[],
      'stats': {'shows': 1, 'episodes': 3, 'watching': 0},
      'shows': [
        {
          'id': 'rawshow00001',
          'title': '测试番',
          'dir': showDir,
          'tag': '新番',
          'root': '正追',
          'epCount': eps.length,
          'watchedCount': 0,
          'finishedCount': 0,
          'lastAt': 0,
          'current': null,
          'episodes': eps,
        },
      ],
    });
  });

  tearDown(() {
    try {
      base.deleteSync(recursive: true);
    } catch (_) {}
  });

  Backend makeBackend(
    FakeTransport tx, {
    bool enableAi = true,
    List<String>? changes,
  }) {
    if (enableAi) {
      putJson(w(home, 'data', 'ai-config.json'), {
        'apiKey': 'test-ai-key',
        'baseUrl': 'https://ai.test',
        'enabled': true,
      });
    } else {
      putJson(w(home, 'data', 'ai-config.json'), {
        'apiKey': '',
        'enabled': false,
      });
    }
    final settings = SettingsService(
      home,
      environment: const {
        'BANGUMI_TOKEN': '',
        'ANIME_LIBRARY_PORT': '',
        'ANIME_LIBRARY_HOME': '',
        'AI_ENABLED': '',
        'DEEPSEEK_API_KEY': '',
      },
    );
    return Backend.create(
      paths: AppPaths(home),
      settings: settings,
      transport: tx,
      environment: const {'BANGUMI_TOKEN': ''},
      delay: (_) async {},
      log: (_) {},
      onLibraryChanged: () => changes?.add('changed'),
    );
  }

  FakeTransport classifyTransport({
    List<Map<String, dynamic>> Function()? items,
    void Function(Map<String, dynamic> request)? onChat,
  }) => FakeTransport((req) async {
    if (req.url.endsWith('/chat/completions')) {
      final body = jsonDecode(req.body ?? '{}') as Map<String, dynamic>;
      onChat?.call(body);
      final list =
          items?.call() ??
          [
            {'i': 1, 'kind': 'ova', 'confidence': 0.92, 'reason': '特典短片，应为 OVA/SP'},
          ];
      return jsonResponse(200, {
        'choices': [
          {
            'message': {
              'content': jsonEncode({'items': list}),
            },
          },
        ],
      });
    }
    return networkError(req);
  });

  test('classifyShowPreview / aiClassifyShow：只处理歧义文件、写缓存并富化为新分组', () async {
    final changes = <String>[];
    var calls = 0;
    final bodies = <String>[];
    final rawBodies = <Map<String, dynamic>>[];
    final tx = classifyTransport(
      onChat: (body) {
        calls++;
        rawBodies.add(body);
        bodies.add(jsonEncode(body['messages']));
      },
    );
    final backend = makeBackend(tx, changes: changes);

    // 拆分条目 id 也能定位到原始目录条目
    final preview = backend.aiClassifyShowPreview('rawshow00001#S1');
    expect(preview['ok'], true);
    expect(preview['episodes'], 3);
    expect(preview['pending'], 1);

    final r = await backend.aiClassifyShow('rawshow00001#S1');
    expect(r.ok, true);
    expect(r.body['ok'], true);
    expect(r.body['total'], 3);
    expect(r.body['pending'], 1);
    expect(r.body['checked'], 1);
    expect(r.body['changed'], 1);
    expect(r.body['failed'], false);
    final results = (r.body['results'] as List).cast<Map>();
    expect(results.single['name'], 'Movie 01 特典.mkv');
    expect(results.single['current'], 'movie');
    expect(results.single['kind'], 'ova');
    expect(results.single['applied'], true);
    expect(results.single['reason'], '特典短片，应为 OVA/SP');
    expect(calls, 1);
    // 只把歧义文件发给 AI，不带普通正片与 NCOP
    expect(bodies.single.contains('Movie 01 特典.mkv'), true);
    expect(bodies.single.contains('EP01.mkv'), false);
    expect(bodies.single.contains('NCOP1.mkv'), false);
    // 分类请求声明内置联网搜索工具（免费，仅按 token 计费），不带 response_format
    expect(rawBodies.single['tools'], [
      {'type': 'deepseek_web_search'},
    ]);
    expect(rawBodies.single.containsKey('response_format'), isFalse);
    expect(bodies.single.contains('联网'), true);
    expect(changes, ['changed']);

    // ai-cache.json 写入并立即 flush；AI 分类优先级高于规则
    final cache = readJsonMap(w(home, 'data', 'ai-cache.json'));
    final classify = cache['classify'] as Map;
    final key = 'c:${sha1Hex('Movie 01 特典.mkv|$showDir').substring(0, 20)}';
    expect((classify[key] as Map)['kind'], 'ova');
    expect(backend.ai.classifyCached('Movie 01 特典.mkv', showDir), 'ova');

    // 富化后的剧集分组随缓存变化
    final enriched = backend.store.loadEnriched();
    final show = enriched!.shows.single;
    final ep = show.episodes.firstWhere((e) => e.name == 'Movie 01 特典.mkv');
    expect(ep.kind, 'ova');

    // 已有缓存后再次预览/分类：不再有待处理项，也不调用 AI
    expect(backend.aiClassifyShowPreview('rawshow00001')['pending'], 0);
    final r2 = await backend.aiClassifyShow('rawshow00001');
    expect(r2.body['ok'], true);
    expect(r2.body['pending'], 0);
    expect(r2.body['changed'], 0);
    expect((r2.body['results'] as List), isEmpty);
    expect(calls, 1);
  });

  test('aiClassifyShow：force 重判全部剧集；未启用 / 条目不存在 / 无效 showId', () async {
    final tx = classifyTransport(
      items: () => [
        {'i': 1, 'kind': 'main', 'confidence': 0.95, 'reason': '正片'},
        {'i': 2, 'kind': 'ova', 'confidence': 0.9, 'reason': '特典'},
        {'i': 3, 'kind': 'oped', 'confidence': 0.98, 'reason': 'NCOP'},
      ],
    );
    final backend = makeBackend(tx);
    final r = await backend.aiClassifyShow('rawshow00001', force: true);
    expect(r.body['pending'], 3);
    expect(r.body['checked'], 3);
    expect(r.body['changed'], 1);
    final results = (r.body['results'] as List).cast<Map>();
    expect(results.map((e) => e['name']).toSet(), {
      'EP01.mkv',
      'Movie 01 特典.mkv',
      'NCOP1.mkv',
    });

    final missing = await backend.aiClassifyShow('missing');
    expect(missing.body, {'ok': false, 'error': '找不到该条目（可能已重新扫描，请刷新页面）'});
    final emptyId = await backend.aiClassifyShow('');
    expect(emptyId.status, 400);
    expect(emptyId.body['ok'], false);

    final disabled = makeBackend(FakeTransport(networkError), enableAi: false);
    final off = await disabled.aiClassifyShow('rawshow00001');
    expect(off.body['ok'], false);
    expect('${off.body['error']}', contains('AI 未启用'));
  });

  test('aiClassifyShow：AI 请求全部失败时标记 failed 且不写缓存、不通知刷新', () async {
    final changes = <String>[];
    final backend = makeBackend(
      FakeTransport(networkError),
      changes: changes,
    );
    final r = await backend.aiClassifyShow('rawshow00001');
    expect(r.body['ok'], true);
    expect(r.body['failed'], true);
    expect(r.body['pending'], 1);
    expect(r.body['checked'], 0);
    expect(r.body['changed'], 0);
    expect('${r.body['error']}', isNotEmpty);
    expect(changes, isEmpty);
    expect(File(w(home, 'data', 'ai-cache.json')).existsSync(), false);
  });
}
