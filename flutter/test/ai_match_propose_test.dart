import 'dart:convert';
import 'dart:io';

import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/data/api/backend.dart';
import 'package:anime_library/data/models.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/app_harness.dart' show epJson;
import 'helpers/fake_transport.dart';

/// AI 智能匹配候选生成（全部走 FakeTransport，不产生真实 AI 请求与费用）。
void main() {
  late Directory base;
  late String home;

  setUp(() {
    base = Directory.systemTemp.createTempSync('anime_ai_propose_test_');
    home = w(base.path, 'home');
    Directory(w(home, 'data')).createSync(recursive: true);
    putJson(w(home, 'data', 'settings.json'), {
      'roots': <dynamic>[],
      'mpv': '',
      'proxy': 'http://p:1',
      'bangumiToken': '',
      'autoSync': false,
    });
  });

  tearDown(() {
    try {
      base.deleteSync(recursive: true);
    } catch (_) {}
  });

  Backend makeBackend(FakeTransport tx, {bool enableAi = true}) {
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
    );
  }

  test('aiProposeMatches：AI 分析 + Bangumi 搜索生成候选（含备选），不写 meta；无结果记入 skipped', () async {
    var chatCalls = 0;
    final tx = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url == 'https://ai.test/chat/completions') {
        chatCalls++;
        final body = jsonDecode(req.body ?? '{}') as Map<String, dynamic>;
        final messages = body['messages'] as List? ?? const [];
        final user = messages.isEmpty
            ? ''
            : '${(messages.last as Map)['content']}';
        if (user.contains('冷门番')) {
          return jsonResponse(500, {'error': {'message': 'mock ai error'}});
        }
        return jsonResponse(200, {
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'series_title': '未识别的日常番',
                  'specific_title': '',
                  'title_cn': '未识别的日常番',
                  'title_jp': 'Nichijou',
                  'media_type': 'tv',
                  'season_no': 1,
                  'movie_no': 0,
                  'year': 2024,
                  'search_queries': ['未识别的日常番'],
                  'confidence': 0.93,
                  'reason': '片名清晰',
                }),
              },
            },
          ],
          'usage': {'prompt_tokens': 100, 'completion_tokens': 40},
        });
      }
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        final url = Uri.decodeComponent(req.url);
        if (url.contains('未识别的日常番')) {
          return jsonResponse(200, {
            'list': [
              {
                'id': 900,
                'name': 'Nichijou',
                'name_cn': '未识别的日常番',
                'air_date': '2024-04-01',
                'rating': {'score': 8.2},
              },
              {
                'id': 901,
                'name': 'Nichijou 2',
                'name_cn': '未识别的日常番 第二季',
                'air_date': '2025-01-01',
                'rating': {'score': 7.8},
              },
              {
                'id': 902,
                'name': '完全无关的作品',
                'name_cn': '完全无关的作品',
                'air_date': '2020-01-01',
                'rating': {'score': 5.0},
              },
            ],
          });
        }
        return jsonResponse(200, {'list': <dynamic>[]});
      }
      return networkError(req);
    });
    final backend = makeBackend(tx);
    expect(backend.ai.enabled, isTrue);

    final shows = [
      Show(id: 's1', title: '未识别的日常番', dir: w(home, 'media', '未识别的日常番')),
      Show(id: 's2', title: '冷门番', dir: w(home, 'media', '冷门番')),
    ];
    final progress = <String>[];
    final res = await backend.aiPasses.aiProposeMatches(
      shows,
      onProgress: (done, total, current) => progress.add('$done/$total:$current'),
    );
    expect(res['ok'], isTrue);
    expect(res['total'], 2);
    expect(res['analyzed'], 2);
    final proposals = (res['proposals'] as List).cast<Map>();
    expect(proposals.length, 1);
    final p = proposals.single;
    expect(p['showId'], 's1');
    expect(p['title'], '未识别的日常番');
    final cands = (p['candidates'] as List).cast<Map>();
    expect(cands.map((c) => c['bgmId']).toList(), [900, 901]);
    expect(cands[0]['title'], '未识别的日常番');
    expect(cands[0]['score'], 1.0);
    expect(cands[1]['title'], '未识别的日常番 第二季');
    expect((cands[1]['score'] as num).toDouble(), closeTo(0.82, 0.03));
    expect((p['ai'] as Map)['reason'], '片名清晰');
    final skipped = (res['skipped'] as List).cast<Map>();
    expect(skipped.single['showId'], 's2');
    expect(skipped.single['reason'], '没有找到合适的 Bangumi 候选');
    // 只生成候选，不写 meta
    expect(File(w(home, 'data', 'meta.json')).existsSync(), isFalse);
    // 进度回调：开始 + 结束
    expect(progress.first, '0/2:未识别的日常番');
    expect(progress.last, '2/2:');
    // 有候选的那部只用一个高置信度查询，不触发联网搜索；冷门番的对话失败重试了一次
    expect(chatCalls, 3);
  });

  test('aiProposeMatches：AI 未启用时返回错误', () async {
    final tx = FakeTransport((req) async => networkError(req));
    final backend = makeBackend(tx, enableAi: false);
    expect(backend.ai.enabled, isFalse);
    final res = await backend.aiPasses.aiProposeMatches([
      Show(id: 's1', title: '某番', dir: ''),
    ]);
    expect(res['ok'], isFalse);
    expect('${res['error']}', contains('AI 未启用'));
    expect(tx.requests, isEmpty);
  });

  test('aiProposeMatches：可中途取消，返回已分析的部分', () async {
    final tx = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url == 'https://ai.test/chat/completions') {
        return jsonResponse(200, {
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'search_queries': ['某番'],
                  'confidence': 0.9,
                  'reason': 'ok',
                }),
              },
            },
          ],
        });
      }
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {
          'list': [
            {'id': 1, 'name': '某番', 'name_cn': '某番'},
          ],
        });
      }
      return networkError(req);
    });
    final backend = makeBackend(tx);
    var cancelled = false;
    final res = await backend.aiPasses.aiProposeMatches(
      [
        Show(id: 'a', title: '某番', dir: ''),
        Show(id: 'b', title: '某番', dir: ''),
      ],
      onProgress: (done, total, current) {
        if (done == 1) cancelled = true;
      },
      cancelled: () => cancelled,
    );
    expect(res['ok'], isTrue);
    expect(res['analyzed'], 1);
    expect(res['cancelled'], isTrue);
    expect((res['proposals'] as List).length, 1);
  });

  test('aiProposeMatches：本地代理不可用时走直连镜像搜索，仍能给出候选', () async {
    final tx = FakeTransport((req) async {
      if (req.url.contains('generate_204')) return networkError(req);
      if (req.url == 'https://ai.test/chat/completions') {
        return jsonResponse(200, {
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'series_title': '未识别的日常番',
                  'search_queries': ['未识别的日常番'],
                  'confidence': 0.93,
                  'reason': '片名清晰',
                }),
              },
            },
          ],
        });
      }
      if (req.url.startsWith('https://api.bgmapi.com/search/subject/')) {
        expect(req.proxy, isNull);
        return jsonResponse(200, {
          'list': [
            {
              'id': 18864,
              'name': 'Nichijou',
              'name_cn': '未识别的日常番',
              'air_date': '2024-04-01',
              'rating': {'score': 8.2},
            },
          ],
        });
      }
      return networkError(req);
    });
    final backend = makeBackend(tx);
    expect(backend.ai.enabled, isTrue);
    final res = await backend.aiPasses.aiProposeMatches([
      Show(id: 's1', title: '未识别的日常番', dir: w(home, 'media', '未识别的日常番')),
    ]);
    expect(res['ok'], isTrue);
    final proposals = (res['proposals'] as List).cast<Map>();
    expect(proposals.length, 1);
    final cands = (proposals.single['candidates'] as List).cast<Map>();
    expect(cands.single['bgmId'], 18864);
    expect(cands.single['title'], '未识别的日常番');
    expect(res['skipped'], isEmpty);
  });

  test('aiProposeMatches：低把握时用内置 deepseek_web_search 联网核实，不调用独立搜索接口', () async {
    final chatBodies = <Map<String, dynamic>>[];
    final tx = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url == 'https://ai.test/chat/completions') {
        final body = jsonDecode(req.body ?? '{}') as Map<String, dynamic>;
        chatBodies.add(body);
        final hasWeb = body['tools'] is List;
        return jsonResponse(200, {
          'choices': [
            {
              'message': {
                'content': jsonEncode(
                  hasWeb
                      ? {
                          'title_cn': '正式番名',
                          'title_jp': '正式番名 JP',
                          'series_title': '正式番名',
                          'media_type': 'tv',
                          'search_queries': ['正式番名'],
                          'confidence': 0.95,
                          'reason': '联网核实为正式番名',
                        }
                      : {
                          'title_cn': '乱码番',
                          'search_queries': ['乱码番'],
                          'confidence': 0.9,
                          'reason': '仅凭本地标题',
                        },
                ),
              },
            },
          ],
          'usage': {
            'prompt_tokens': 120,
            'completion_tokens': 30,
            if (hasWeb)
              'server_tool_use': {'tool_search': 1, 'tool_fetch': 0},
          },
        });
      }
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        final url = Uri.decodeComponent(req.url);
        if (url.contains('正式番名')) {
          return jsonResponse(200, {
            'list': [
              {'id': 555, 'name': '正式番名 JP', 'name_cn': '正式番名'},
            ],
          });
        }
        return jsonResponse(200, {'list': <dynamic>[]});
      }
      return networkError(req);
    });
    final backend = makeBackend(tx);
    final res = await backend.aiPasses.aiProposeMatches([
      Show(id: 's1', title: '乱码番', dir: w(home, 'media', '乱码番')),
    ]);
    expect(res['ok'], isTrue);
    final proposals = (res['proposals'] as List).cast<Map>();
    expect(proposals.length, 1);
    final cands = (proposals.single['candidates'] as List).cast<Map>();
    expect(cands.single['bgmId'], 555);
    expect(cands.single['query'], 'ai-web:正式番名');

    // 首次普通 JSON 分析；低把握时第二次对话携带内置联网工具且不带 response_format
    expect(chatBodies.length, 2);
    expect(chatBodies.first.containsKey('tools'), isFalse);
    expect((chatBodies.first['response_format'] as Map)['type'], 'json_object');
    final webBody = chatBodies[1];
    expect(webBody.containsKey('response_format'), isFalse);
    expect(webBody['tools'], [
      {'type': 'deepseek_web_search'},
    ]);
    expect((webBody['thinking'] as Map)['type'], 'disabled');
    // 不调用收费的独立搜索接口
    expect(tx.urls.where((u) => u.contains('/v1/tools/search')), isEmpty);

    final stats = backend.ai.stats();
    expect(stats['webSearchCalls'], 1);
    expect(stats['searchCalls'], 0);
    expect((stats['estimatedCostCny'] as num).toDouble(), lessThan(0.005));
  });

  test('aiProposeMatches：Bangumi 搜索全部线路不可用时跳过原因指明网络问题', () async {
    final tx = FakeTransport((req) async {
      if (req.url == 'https://ai.test/chat/completions') {
        return jsonResponse(200, {
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'series_title': '某番',
                  'search_queries': ['某番'],
                  'confidence': 0.9,
                  'reason': 'ok',
                }),
              },
            },
          ],
        });
      }
      return networkError(req);
    });
    final backend = makeBackend(tx);
    final res = await backend.aiPasses.aiProposeMatches([
      Show(id: 's1', title: '某番', dir: w(home, 'media', '某番')),
    ]);
    expect(res['ok'], isTrue);
    expect(res['proposals'], isEmpty);
    final skipped = (res['skipped'] as List).cast<Map>();
    expect(skipped.single['reason'], contains('Bangumi 搜索网络不可用'));
    // 直连镜像也尝试过了（并且没有携带代理）
    final direct = tx.requests
        .where((r) => r.url.startsWith('https://api.bgmapi.com/search/subject/'))
        .toList();
    expect(direct, isNotEmpty);
    expect(direct.every((r) => r.proxy == null), isTrue);
  });

  test('aiSearchShow（修正匹配 AI 联网搜索）：首轮即使用内置联网工具，返回候选与 AI 提示', () async {
    final showDir = w(home, 'media', '乱码番名');
    putJson(w(home, 'data', 'library.json'), {
      'generated': 1,
      'missingRoots': <dynamic>[],
      'stats': {'shows': 1, 'episodes': 1, 'watching': 0},
      'shows': [
        {
          'id': 's1',
          'title': '乱码番名',
          'dir': showDir,
          'tag': '新番',
          'root': '正追',
          'epCount': 1,
          'watchedCount': 0,
          'finishedCount': 0,
          'lastAt': 0,
          'current': null,
          'episodes': [epJson(showDir, 'EP01.mkv', num: 1)],
        },
      ],
    });
    final chatBodies = <Map<String, dynamic>>[];
    final tx = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url == 'https://ai.test/chat/completions') {
        final body = jsonDecode(req.body ?? '{}') as Map<String, dynamic>;
        chatBodies.add(body);
        return jsonResponse(200, {
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'series_title': '云端之番',
                  'title_cn': '云端之番',
                  'title_jp': 'Cloud Show',
                  'media_type': 'tv',
                  'search_queries': ['云端之番'],
                  'confidence': 0.96,
                  'reason': '联网核实为《云端之番》',
                }),
              },
            },
          ],
          'usage': {
            'prompt_tokens': 150,
            'completion_tokens': 40,
            'server_tool_use': {'tool_search': 1},
          },
        });
      }
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        final url = Uri.decodeComponent(req.url);
        if (url.contains('云端之番')) {
          return jsonResponse(200, {
            'list': [
              {
                'id': 888,
                'name': 'Cloud Show',
                'name_cn': '云端之番',
                'air_date': '2022-10-01',
                'rating': {'score': 8.6},
              },
            ],
          });
        }
        return jsonResponse(200, {'list': <dynamic>[]});
      }
      return networkError(req);
    });
    final backend = makeBackend(tx);
    final res = await backend.aiSearchMatch('s1');
    expect(res.body['ok'], isTrue);
    final cands = (res.body['candidates'] as List).cast<Map>();
    expect(cands.single['bgmId'], 888);
    expect(cands.single['title'], '云端之番');
    final ai = res.body['ai'] as Map;
    expect(ai['reason'], '联网核实为《云端之番》');
    expect(ai['searchQueries'], ['云端之番']);
    expect(ai['confidence'], 0.96);
    expect(chatBodies.length, 1);
    expect(chatBodies.single['tools'], [
      {'type': 'deepseek_web_search'},
    ]);
    expect(chatBodies.single.containsKey('response_format'), isFalse);
    expect(backend.ai.stats()['webSearchCalls'], 1);

    // 未启用 AI / 缺少或找不到条目
    final off = makeBackend(tx, enableAi: false);
    final offRes = await off.aiSearchMatch('s1');
    expect(offRes.body['ok'], isFalse);
    expect('${offRes.body['error']}', contains('AI 未启用'));
    final active = makeBackend(tx);
    final empty = await active.aiSearchMatch('');
    expect(empty.status, 400);
    expect('${empty.body['error']}', contains('缺少条目 ID'));
    final missing = await active.aiSearchMatch('missing-show');
    expect(missing.body['ok'], isFalse);
    expect('${missing.body['error']}', contains('找不到该条目'));
  });

  test('aiAssignShow（AI 扫描补全）：写入 meta 时一并拉取 Bangumi 剧集列表', () async {
    final tx = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/1') {
        return jsonResponse(200, {'id': 1, 'name': 'probe'});
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/900') {
        return jsonResponse(200, {
          'id': 900,
          'name': 'Nichijou',
          'name_cn': '未识别的日常番',
          'platform': 'TV',
          'date': '2024-04-01',
          'rating': {'score': 8.2},
        });
      }
      if (req.url.startsWith('https://api.bgm.tv/v0/episodes?subject_id=900')) {
        return jsonResponse(200, {
          'total': 2,
          'limit': 200,
          'offset': 0,
          'data': [
            {'type': 0, 'sort': 1, 'ep': 1, 'name': 'Original 1', 'name_cn': '第一话'},
            {'type': 0, 'sort': 2, 'ep': 2, 'name': 'Original 2', 'name_cn': ''},
          ],
        });
      }
      return networkError(req);
    });
    final backend = makeBackend(tx);
    final showDir = w(home, 'media', '未识别的日常番');
    final show = Show(
      id: 's1',
      title: '未识别的日常番',
      dir: showDir,
      episodes: [
        Episode(
          path: w(showDir, 'EP01.mkv'),
          file: 'EP01.mkv',
          name: 'EP01.mkv',
          num: 1,
          kind: 'main',
        ),
        Episode(
          path: w(showDir, 'EP02.mkv'),
          file: 'EP02.mkv',
          name: 'EP02.mkv',
          num: 2,
          kind: 'main',
        ),
      ],
    );
    final meta = <String, dynamic>{};
    final ok = await backend.aiPasses.aiAssignShow(
      show,
      meta,
      {'id': 900, 'name': 'Nichijou', 'name_cn': '未识别的日常番'},
      0.93,
      'ai:未识别的日常番',
      const {'confidence': 0.93, 'reason': '片名清晰'},
    );
    expect(ok, true);
    final entry = meta['s1'] as Map;
    expect(entry['bgmId'], 900);
    expect(entry['episodes'], [
      {'type': 0, 'sort': 1, 'ep': 1, 'name': '第一话'},
      {'type': 0, 'sort': 2, 'ep': 2, 'name': 'Original 2'},
    ]);
  });
}
