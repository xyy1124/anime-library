import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/data/api/backend.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_transport.dart';

/// 复现旧版 tests/ai-panel.cjs 的完整场景（真实本地 mock HTTP 服务，零外部请求）：
/// 环境变量密钥 → 界面保存热更新 → 空白密钥保留 → 校验 400 → 冲突 409 →
/// 缓存复用 → 禁用拒绝 → 显式清除密钥不回退环境变量。
void main() {
  late Directory base;
  late String home;
  late HttpServer server;
  late int mockPort;

  var requests = 0;
  var receivedKey = '';
  var requestStarted = false;
  void Function()? releaseRequest;

  setUp(() async {
    base = Directory.systemTemp.createTempSync('anime_ai_panel_test_');
    home = w(base.path, 'home');
    Directory(w(home, 'data')).createSync(recursive: true);
    putJson(w(home, 'data', 'settings.json'), {
      'roots': <dynamic>[],
      'mpv': '',
      'proxy': '',
      'bangumiToken': 'test-bangumi-secret',
      'autoSync': false,
    });
    putJson(w(home, 'data', 'library.json'), {
      'generated': 1700000000000,
      'stats': {'shows': 1},
      'shows': [
        {
          'id': 'test-show',
          'dir': w(home, 'fixture'),
          'title': 'AI 面板测试条目',
          'episodes': <dynamic>[],
        },
      ],
    });
    putJson(w(home, 'data', 'meta.json'), <String, dynamic>{});
    requests = 0;
    receivedKey = '';
    requestStarted = false;
    releaseRequest = null;

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    mockPort = server.port;
    server.listen((req) async {
      requests++;
      receivedKey = req.headers.value('authorization') ?? '';
      // 消费请求体，避免客户端上传阻塞
      await req.drain<void>();
      requestStarted = true;
      final gate = Completer<void>();
      releaseRequest = () {
        if (!gate.isCompleted) gate.complete();
      };
      await gate.future;
      req.response.headers.contentType = ContentType.json;
      // 故意低置信度：后续不会触发外部元数据查询
      req.response.write(
        jsonEncode({
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'confidence': 0,
                  'search_queries': <dynamic>[],
                  'media_type': 'unknown',
                  'reason': 'test',
                }),
              },
            },
          ],
          'usage': {'prompt_tokens': 10, 'completion_tokens': 10},
        }),
      );
      await req.response.close();
    });
  });

  tearDown(() async {
    releaseRequest?.call();
    await server.close(force: true);
    try {
      base.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> until(FutureOr<bool> Function() fn) async {
    final end = DateTime.now().add(const Duration(seconds: 8));
    while (DateTime.now().isBefore(end)) {
      if (await fn()) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    throw StateError('Timed out');
  }

  test('AI 面板：配置热更新、密钥不泄露、冲突 409、缓存复用、禁用拒绝', () async {
    final env = <String, String>{
      'ANIME_LIBRARY_HOME': home,
      'ANIME_LIBRARY_OFFLINE': '1',
      'AI_ENABLED': '1',
      'DEEPSEEK_API_KEY': 'test-environment-ai-secret',
    };
    final settings = SettingsService(home, environment: env);
    final logs = <String>[];
    final api = Backend.create(
      paths: AppPaths(home),
      settings: settings,
      environment: env,
      log: logs.add,
      delay: (d) async {},
      aiSaveDebounce: const Duration(milliseconds: 5),
    );
    addTearDown(api.dispose);
    final paths = AppPaths(home);

    // ---- 1. 环境变量里的 AI 配置生效，状态脱敏 ----
    var status = api.aiStatus();
    expect(status['enabled'], true);
    expect(status['keyConfigured'], true);
    expect(status['keySource'], 'environment');
    expect(jsonEncode(status).contains('test-environment-ai-secret'), false);
    expect(settings.view()['tokenConfigured'], true);
    expect(jsonEncode(settings.view()).contains('test-bangumi-secret'), false);

    // ---- 2. 界面保存 → 热更新；空白密钥保留原值；校验 400 ----
    final endpoint = 'http://127.0.0.1:$mockPort';
    final saved = api.saveAiSettings({
      'apiKey': 'test-local-ai-secret',
      'baseUrl': endpoint,
      'model': 'test-model',
      'enabled': true,
    });
    expect(saved.status, 200);
    expect(saved.body['ok'], true);
    expect((saved.body['settings'] as Map)['keySource'], 'file');
    expect(jsonEncode(saved.body).contains('test-local-ai-secret'), false);

    final blankKey = api.saveAiSettings({
      'apiKey': '',
      'model': 'test-model',
    });
    expect(blankKey.ok, true);
    expect(readJsonMap(paths.aiConfigFile)['apiKey'], 'test-local-ai-secret');

    expect(api.saveAiSettings({'baseUrl': 'file:///bad'}).status, 400);
    expect(api.saveAiSettings({'baseUrl': 'not a url'}).status, 400);
    expect(api.saveAiSettings({'model': '   '}).status, 400);
    expect(api.saveAiSettings({'apiKey': 'a\nb'}).status, 400);
    // 说明：旧版 HTTP 服务的跨源 Origin 403 检查随 HTTP 服务退役（进程内直接调用，无端口）。
    expect(api.saveAiSettings({'model': 'test-model'}).status, 200);

    // ---- 3. 手动 AI 扫描：参数校验、运行中状态、互斥 409 ----
    expect(api.requestAiScan({'actions': <dynamic>[]}).status, 400);
    final started = api.requestAiScan({'actions': ['classify', 'resolve']});
    expect(started.status, 200);
    expect(started.body['started'], true);

    await until(() => requestStarted);
    status = api.aiStatus();
    expect(status['running'], true);
    expect((status['task'] as Map)['phase'], 'resolve');
    expect(api.requestAiScan(<String, dynamic>{}).status, 409);
    expect(api.saveAiSettings({'enabled': false}).status, 409);
    expect((await api.requestScan(<String, dynamic>{})).status, 409);
    expect(receivedKey, 'Bearer test-local-ai-secret');

    releaseRequest!();
    await until(() => (api.aiStatus()['task'] as Map)['phase'] == 'done');
    status = api.aiStatus();
    final result = (status['task'] as Map)['result'] as Map;
    expect((result['resolve'] as Map)['analyzed'], 1);
    expect((result['resolve'] as Map)['matched'], 0);
    expect((result['classify'] as Map)['checked'], 0);
    expect(requests, 1);
    expect(status['promptTokens'], 10);
    expect(status['completionTokens'], 10);
    expect(((status['cache'] as Map)['titles']), 1);

    // ---- 4. 缓存复用：再跑一次 resolve 不再发请求 ----
    requestStarted = false;
    expect(api.requestAiScan({'actions': ['resolve']}).body['started'], true);
    await until(() => (api.aiStatus()['task'] as Map)['phase'] == 'done');
    expect(requests, 1);

    // ---- 5. 禁用后拒绝；显式清除密钥不回退环境变量 ----
    expect(api.saveAiSettings({'enabled': false}).ok, true);
    expect(api.requestAiScan(<String, dynamic>{}).status, 400);
    expect(api.requestAiResolve(<String, dynamic>{}).status, 400);
    expect(api.saveAiSettings({'enabled': true, 'clearKey': true}).ok, true);
    status = api.aiStatus();
    expect(status['keyConfigured'], false);
    expect(status['enabled'], false);
    expect(status['keySource'], 'none');

    // 日志与配置文件都不应泄露密钥
    final allLogs = logs.join('\n');
    expect(allLogs.contains('test-local-ai-secret'), false);
    expect(allLogs.contains('test-environment-ai-secret'), false);
    expect(allLogs.contains('test-bangumi-secret'), false);

    // 落盘：ai-config.json 可被解析、无临时文件残留
    final savedConfig = readJsonMap(paths.aiConfigFile);
    expect(savedConfig['apiKey'], '');
    expect(savedConfig['baseUrl'], endpoint);
    expect(savedConfig['model'], 'test-model');
    expect(savedConfig['enabled'], true);
  });
}
