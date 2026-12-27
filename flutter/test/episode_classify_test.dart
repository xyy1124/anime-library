import 'dart:convert';
import 'dart:io';

import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/data/api/backend.dart';
import 'package:anime_library/data/json_store.dart';
import 'package:anime_library/data/repository/library_repository.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/app_harness.dart' show epJson;
import 'helpers/fake_transport.dart';

/// 单集分类：手动指定 / 恢复自动判断 / 让 AI 单独重新判断。
void main() {
  late Directory base;
  late String home;
  late String showDir;

  setUp(() {
    base = Directory.systemTemp.createTempSync('anime_episode_classify_test_');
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
      epJson(showDir, 'EP02.mkv', num: 2),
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

  SettingsService makeSettings() => SettingsService(
    home,
    environment: const {
      'BANGUMI_TOKEN': '',
      'ANIME_LIBRARY_PORT': '',
      'ANIME_LIBRARY_HOME': '',
      'AI_ENABLED': '',
      'DEEPSEEK_API_KEY': '',
    },
  );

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
    return Backend.create(
      paths: AppPaths(home),
      settings: makeSettings(),
      transport: tx,
      environment: const {'BANGUMI_TOKEN': ''},
      delay: (_) async {},
      log: (_) {},
      onLibraryChanged: () => changes?.add('changed'),
    );
  }

  Future<String?> loadKindOf(String file, {required bool aiOn}) async {
    final repo = LibraryRepository(
      paths: AppPaths(home),
      settings: makeSettings(),
      offline: true,
      useIsolate: false,
      ensureProgressFile: false,
      aiEnabled: () => aiOn,
    );
    final data = await repo.load(force: true);
    await repo.dispose();
    for (final s in data.shows) {
      for (final e in s.episodes) {
        if (e.file == file) return e.kind;
      }
    }
    return null;
  }

  FakeTransport classifyTransport(
    List<Map<String, dynamic>> Function() items, {
    void Function(Map<String, dynamic> body)? onChat,
  }) => FakeTransport((req) async {
    if (req.url == 'https://ai.test/chat/completions') {
      final body = jsonDecode(req.body ?? '{}') as Map<String, dynamic>;
      onChat?.call(body);
      return jsonResponse(200, {
        'choices': [
          {
            'message': {
              'content': jsonEncode({'items': items()}),
            },
          },
        ],
      });
    }
    return networkError(req);
  });

  test('setEpisodeKind：无需启用 AI 即生效；force 批量 AI 分类保留手动分类；可恢复自动判断', () async {
    final changes = <String>[];
    final disabled = makeBackend(
      FakeTransport(networkError),
      enableAi: false,
      changes: changes,
    );
    final ep1 = w(showDir, 'EP01.mkv');
    final r = disabled.setEpisodeKind({
      'showId': 'rawshow00001#S1',
      'path': ep1,
      'kind': 'ova',
    });
    expect(r.status, 200);
    expect(r.body['ok'], true);
    expect(r.body['kind'], 'ova');
    expect(r.body['name'], 'EP01.mkv');
    expect(r.body['manual'], true);
    expect(changes, ['changed']);

    // 缓存落盘为手动分类，未启用 AI 也能读取
    final cache = readJsonMap(w(home, 'data', 'ai-cache.json'));
    final key = 'c:${sha1Hex('EP01.mkv|$showDir').substring(0, 20)}';
    final entry = (cache['classify'] as Map)[key] as Map;
    expect(entry['kind'], 'ova');
    expect(entry['manual'], true);
    expect(entry['confidence'], 1);
    expect(disabled.ai.classifyCached('EP01.mkv', showDir), 'ova');

    // 仓库 Isolate 构建路径：AI 关闭时手动分类依然生效
    expect(await loadKindOf('EP01.mkv', aiOn: false), 'ova');

    // 无效分类 / 找不到剧集 / 找不到条目
    final badKind = disabled.setEpisodeKind({
      'showId': 'rawshow00001',
      'path': ep1,
      'kind': 'unknown',
    });
    expect(badKind.status, 400);
    expect(badKind.body['ok'], false);
    final badEp = disabled.setEpisodeKind({
      'showId': 'rawshow00001',
      'path': w(showDir, '不存在.mkv'),
      'kind': 'ova',
    });
    expect(badEp.body['ok'], false);
    final badShow = disabled.setEpisodeKind({
      'showId': 'missing',
      'path': ep1,
      'kind': 'ova',
    });
    expect(badShow.body['ok'], false);

    // AI 启用后 force 全剧重判：手动指定的 EP01 被跳过（不发给 AI、不被覆盖）
    final sent = <String>[];
    var calls = 0;
    final enabled = makeBackend(
      classifyTransport(
        () => [
          {'i': 1, 'kind': 'ova', 'confidence': 0.9, 'reason': '特典'},
          {'i': 2, 'kind': 'main', 'confidence': 0.9, 'reason': '正片'},
        ],
        onChat: (body) {
          calls++;
          sent.add(jsonEncode(body['messages']));
        },
      ),
    );
    final forced = await enabled.aiClassifyShow('rawshow00001', force: true);
    expect(forced.body['ok'], true);
    expect(calls, 1);
    expect(sent.single.contains('EP01.mkv'), false);
    expect(sent.single.contains('NCOP1.mkv'), true);
    expect(
      (enabled.ai.classifyCached('EP01.mkv', showDir)),
      'ova',
    );
    expect(
      (readJsonMap(w(home, 'data', 'ai-cache.json'))['classify'] as Map)[key]['manual'],
      true,
    );

    // 恢复自动判断：删除缓存，回到按文件名规则
    final cleared = disabled.clearEpisodeKind({
      'showId': 'rawshow00001',
      'path': ep1,
    });
    expect(cleared.body['ok'], true);
    expect(cleared.body['cleared'], true);
    expect(
      (readJsonMap(w(home, 'data', 'ai-cache.json'))['classify'] as Map)
          .containsKey(key),
      false,
    );
    expect(await loadKindOf('EP01.mkv', aiOn: false), 'main');
  });

  test('aiReclassifyEpisode：单独调用 AI 并用结果更新分类；低置信度不覆盖', () async {
    var items = [
      {'i': 1, 'kind': 'oped', 'confidence': 0.94, 'reason': '名称含 OP'},
    ];
    final chatBodies = <Map<String, dynamic>>[];
    final tx = classifyTransport(
      () => items,
      onChat: (body) => chatBodies.add(body),
    );
    final backend = makeBackend(tx);
    final ep1 = w(showDir, 'EP01.mkv');
    // 先手动指定为 ova，验证 AI 重新分类可以覆盖手动分类
    backend.setEpisodeKind({
      'showId': 'rawshow00001',
      'path': ep1,
      'kind': 'ova',
    });
    final r = await backend.aiReclassifyEpisode({
      'showId': 'rawshow00001',
      'path': ep1,
    });
    expect(r.status, 200);
    expect(r.body['ok'], true, reason: '${r.body}');
    expect(r.body['name'], 'EP01.mkv');
    expect(r.body['current'], 'ova');
    expect(r.body['kind'], 'oped');
    expect(r.body['confidence'], 0.94);
    expect(r.body['reason'], '名称含 OP');
    expect(r.body['applied'], true);
    expect(r.body['changed'], true);
    expect(chatBodies.length, 1);
    final prompt = jsonEncode(chatBodies.single['messages']);
    expect(prompt.contains('EP01.mkv'), true);
    expect(prompt.contains('测试番'), true);
    expect(chatBodies.single['tools'], [
      {'type': 'deepseek_web_search'},
    ]);

    final cache = readJsonMap(w(home, 'data', 'ai-cache.json'));
    final key = 'c:${sha1Hex('EP01.mkv|$showDir').substring(0, 20)}';
    final entry = (cache['classify'] as Map)[key] as Map;
    expect(entry['kind'], 'oped');
    expect(entry['manual'], isNull);
    expect(entry['reason'], '名称含 OP');
    expect(await loadKindOf('EP01.mkv', aiOn: true), 'oped');

    // 低置信度：不写入缓存、不修改当前分类
    items = [
      {'i': 1, 'kind': 'extra', 'confidence': 0.45, 'reason': '不确定'},
    ];
    final low = await backend.aiReclassifyEpisode({
      'showId': 'rawshow00001',
      'path': ep1,
    });
    expect(low.body['ok'], true);
    expect(low.body['applied'], false);
    expect(low.body['changed'], false);
    expect(
      (readJsonMap(w(home, 'data', 'ai-cache.json'))['classify'] as Map)[key]['kind'],
      'oped',
    );

    // 找不到剧集
    final missing = await backend.aiReclassifyEpisode({
      'showId': 'rawshow00001',
      'path': w(showDir, '不存在.mkv'),
    });
    expect(missing.body['ok'], false);

    // 未启用 AI：直接提示，不发请求
    final disabled = makeBackend(FakeTransport(networkError), enableAi: false);
    final before = chatBodies.length;
    final off = await disabled.aiReclassifyEpisode({
      'showId': 'rawshow00001',
      'path': ep1,
    });
    expect(off.body['ok'], false);
    expect('${off.body['error']}', contains('AI 未启用'));
    expect(chatBodies.length, before);

    // AI 请求失败：返回错误且不修改已有分类
    final failing = makeBackend(FakeTransport(networkError));
    final fail = await failing.aiReclassifyEpisode({
      'showId': 'rawshow00001',
      'path': ep1,
    });
    expect(fail.body['ok'], false);
    expect('${fail.body['error']}', isNotEmpty);
    expect(
      (readJsonMap(w(home, 'data', 'ai-cache.json'))['classify'] as Map)[key]['kind'],
      'oped',
    );
  });
}
