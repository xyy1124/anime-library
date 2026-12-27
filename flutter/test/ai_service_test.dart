import 'dart:convert';
import 'dart:io';

import 'package:anime_library/data/ai/ai_service.dart';
import 'package:anime_library/data/ai/ai_settings.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_transport.dart';

/// AiService 内置联网工具（deepseek_web_search）相关行为，全部走 FakeTransport。
void main() {
  late Directory base;
  late String dataDir;
  final created = <AiService>[];

  setUp(() {
    base = Directory.systemTemp.createTempSync('anime_ai_service_test_');
    dataDir = w(base.path, 'data');
    Directory(dataDir).createSync(recursive: true);
    created.clear();
  });

  tearDown(() {
    for (final ai in created) {
      ai.dispose();
    }
    created.clear();
    try {
      base.deleteSync(recursive: true);
    } catch (_) {}
  });

  AiService makeAi(
    FakeTransport tx, {
    Map<String, Object?> config = const {
      'apiKey': 'test-ai-key',
      'baseUrl': 'https://ai.test',
      'enabled': true,
    },
    Map<String, String> env = const {},
  }) {
    putJson(w(dataDir, 'ai-config.json'), config);
    final settings = AiSettingsService(dataDir: dataDir, environment: env);
    final ai = AiService(
      settings: settings,
      transport: tx,
      delay: (_) async {},
    );
    created.add(ai);
    return ai;
  }

  test('chatJSONWeb：声明 deepseek_web_search、去掉 response_format，并统计免费的联网搜索次数', () async {
    Map<String, dynamic>? sent;
    final tx = FakeTransport((req) async {
      expect(req.url, 'https://ai.test/chat/completions');
      sent = jsonDecode(req.body ?? '{}') as Map<String, dynamic>;
      return jsonResponse(200, {
        'choices': [
          {
            'message': {
              'content':
                  '已核实。\n```json\n{"ok":true,"items":[{"i":1,"kind":"ova"}]}\n```',
            },
          },
        ],
        'usage': {
          'prompt_tokens': 200,
          'completion_tokens': 50,
          'server_tool_use': {
            'tool_search': 2,
            'tool_fetch': 1,
            'tool_image_search': 0,
          },
        },
      });
    });
    final ai = makeAi(tx);
    expect(ai.supportsBuiltinWebSearch, isTrue);
    final j = await ai.chatJSONWeb('系统提示', '用户问题', 300);
    expect(j!['ok'], true);
    expect((j['items'] as List).single['kind'], 'ova');

    expect(sent!['tools'], [
      {'type': 'deepseek_web_search'},
    ]);
    expect(sent!.containsKey('response_format'), isFalse);
    expect((sent!['thinking'] as Map)['type'], 'disabled');
    final sys = '${(sent!['messages'] as List).first['content']}';
    expect(sys, contains('联网搜索'));
    expect(sys, contains('JSON'));

    final stats = ai.stats();
    expect(stats['chatCalls'], 1);
    expect(stats['searchCalls'], 0);
    expect(stats['webSearchCalls'], 2);
    expect(stats['webFetchCalls'], 1);
    // 服务端工具不单独计费：只有 token 费用（远低于独立搜索接口的 ¥0.005/次）
    expect((stats['estimatedCostCny'] as num).toDouble(), lessThan(0.005));
  });

  test('非 deepseek-flash 模型：chatJSONWeb 回退普通 JSON 模式，不声明联网工具', () async {
    Map<String, dynamic>? sent;
    final tx = FakeTransport((req) async {
      sent = jsonDecode(req.body ?? '{}') as Map<String, dynamic>;
      return jsonResponse(200, {
        'choices': [
          {
            'message': {
              'content': '{"ok":true}',
            },
          },
        ],
        'usage': <String, dynamic>{},
      });
    });
    final ai = makeAi(
      tx,
      config: const {
        'apiKey': 'test-ai-key',
        'baseUrl': 'https://ai.test',
        'enabled': true,
        'model': 'deepseek-chat',
      },
    );
    expect(ai.supportsBuiltinWebSearch, isFalse);
    final j = await ai.chatJSONWeb('系统提示', '用户问题');
    expect(j!['ok'], true);
    expect(sent!.containsKey('tools'), isFalse);
    expect((sent!['response_format'] as Map)['type'], 'json_object');
    expect('${(sent!['messages'] as List).first['content']}',
        isNot(contains('联网搜索')));
  });

  test('chatJSONWeb：网关不支持内置工具返回 400 时自动回退普通 JSON 模式重试', () async {
    final bodies = <Map<String, dynamic>>[];
    final tx = FakeTransport((req) async {
      final body = jsonDecode(req.body ?? '{}') as Map<String, dynamic>;
      bodies.add(body);
      if (body.containsKey('tools')) {
        return jsonResponse(400, {
          'error': {'message': 'unknown tool: deepseek_web_search'},
        });
      }
      return jsonResponse(200, {
        'choices': [
          {
            'message': {
              'content': '{"ok":true}',
            },
          },
        ],
        'usage': <String, dynamic>{},
      });
    });
    final ai = makeAi(tx);
    final j = await ai.chatJSONWeb('系统提示', '用户问题');
    expect(j!['ok'], true);
    expect(bodies.length, 2);
    expect(bodies[0]['tools'], [
      {'type': 'deepseek_web_search'},
    ]);
    expect(bodies[0].containsKey('response_format'), isFalse);
    expect(bodies[1].containsKey('tools'), isFalse);
    expect((bodies[1]['response_format'] as Map)['type'], 'json_object');
    expect('${(bodies[1]['messages'] as List).first['content']}',
        isNot(contains('联网搜索')));
    // 失败的内置工具请求不写缓存、不影响最终结果
    final stats = ai.stats();
    expect(stats['chatCalls'], 1);
    expect(stats['webSearchCalls'], 0);
  });

  test('normalizeTitle：webSearch 使用独立缓存键；classifyEpisodes 默认启用内置工具', () async {
    final bodies = <Map<String, dynamic>>[];
    final tx = FakeTransport((req) async {
      final body = jsonDecode(req.body ?? '{}') as Map<String, dynamic>;
      bodies.add(body);
      final user = '${(body['messages'] as List).last['content']}';
      if (user.contains('判断下面每个文件')) {
        return jsonResponse(200, {
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'items': [
                    {'i': 1, 'kind': 'ova', 'confidence': 0.91, 'reason': '特典'},
                  ],
                }),
              },
            },
          ],
          'usage': <String, dynamic>{},
        });
      }
      return jsonResponse(200, {
        'choices': [
          {
            'message': {
              'content': jsonEncode({
                'title_cn': '某番',
                'search_queries': ['某番'],
                'confidence': 0.9,
                'reason': 'ok',
              }),
            },
          },
        ],
        'usage': <String, dynamic>{},
      });
    });
    final ai = makeAi(tx);
    final ctx = <String, dynamic>{
      'title': '某番',
      'series_title': '',
      'sub_title': '',
      'episodes': <dynamic>[],
    };

    final webA = await ai.normalizeTitle(ctx, webSearch: true);
    expect(webA!.titleCn, '某番');
    expect(webA.searchQueries, ['某番']);
    expect(bodies.single['tools'], [
      {'type': 'deepseek_web_search'},
    ]);
    expect(bodies.single.containsKey('response_format'), isFalse);
    final webCached = await ai.normalizeTitle(ctx, webSearch: true);
    expect(webCached!.titleCn, '某番');
    expect(bodies.length, 1);

    final plain = await ai.normalizeTitle(ctx);
    expect(plain!.titleCn, '某番');
    expect(bodies.length, 2);
    expect(bodies.last.containsKey('tools'), isFalse);
    expect((bodies.last['response_format'] as Map)['type'], 'json_object');

    final res = await ai.classifyEpisodes([
      {'name': 'Movie 01 特典.mkv', 'dir': r'D:\media\某番', 'promptDir': '某番'},
    ]);
    expect(res.single.kind, 'ova');
    expect(bodies.last['tools'], [
      {'type': 'deepseek_web_search'},
    ]);
    expect(bodies.last.containsKey('response_format'), isFalse);
    final user = '${(bodies.last['messages'] as List).last['content']}';
    expect(user, contains('联网'));

    final resPlain = await ai.classifyEpisodes([
      {'name': 'NCOP1.mkv', 'dir': r'D:\media\某番', 'promptDir': '某番'},
    ], webSearch: false);
    expect(resPlain.single.kind, 'ova');
    expect(bodies.last.containsKey('tools'), isFalse);
    expect((bodies.last['response_format'] as Map)['type'], 'json_object');
  });
}
