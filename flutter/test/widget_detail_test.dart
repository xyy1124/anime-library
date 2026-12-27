import 'dart:convert';
import 'dart:io';

import 'package:anime_library/app.dart';
import 'package:anime_library/data/player/external_mpv_service.dart';
import 'package:anime_library/data/repository/library_repository.dart';
import 'package:anime_library/state/app_paths_provider.dart';
import 'package:anime_library/state/library_providers.dart';
import 'package:anime_library/state/toast_provider.dart';
import 'package:anime_library/ui/widgets/archive_controls.dart';
import 'package:anime_library/ui/widgets/archive_dialog.dart';
import 'package:anime_library/ui/widgets/fix_match_dialog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/app_harness.dart';
import 'helpers/fake_transport.dart';

void main() {
  late TestHome home;
  late File fakeMpvExe;
  late PlayerConfig playerConfig;

  setUp(() {
    home = TestHome.create();
    fakeMpvExe = File(p.join(home.dir.path, 'mpv.exe'))
      ..writeAsStringSync('fake');
    home.seedStandard(mpvPath: fakeMpvExe.path);
    playerConfig = PlayerConfig(
      mpv: fakeMpvExe.path,
      reusePlayer: true,
      autoNext: true,
    );
  });

  tearDown(() async {
    await home.dispose();
  });

  Future<AppHarness> openFrieren(WidgetTester tester, {FakeMpv? mpv}) async {
    final app = await pumpTestApp(tester, home, mpv: mpv);
    await tester.tap(find.byKey(const ValueKey('card-frieren')));
    await tester.pumpAndSettle();
    return app;
  }

  testWidgets('从卡片打开详情：元数据、剧集分组、展开 OVA 与实时进度', (tester) async {
    final app = await openFrieren(tester);

    // 全屏详情（外壳导航不在当前路由）
    expect(find.text('MIDNIGHT ARCHIVE'), findsNothing);
    expect(find.text('葬送的芙莉莲'), findsOneWidget);
    expect(
      find.text('12 集 + 1 个特典 · 已看 9 集 · 新番 · Bangumi ★9.4'),
      findsOneWidget,
    );
    expect(find.text('Bangumi：在看'), findsOneWidget);
    expect(find.text('2023 Q3'), findsOneWidget);
    expect(find.text('奇幻'), findsOneWidget);
    expect(find.text('冒险'), findsOneWidget);
    expect(find.text('治愈'), findsOneWidget);
    expect(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'), findsOneWidget);
    expect(find.widgetWithText(ArchiveButton, '修正匹配'), findsOneWidget);
    expect(find.text('更多'), findsOneWidget);

    // 剧集分组：正片默认展开
    expect(find.text('正片'), findsOneWidget);
    expect(find.text('12 个'), findsOneWidget);
    expect(find.text('EP09.mp4'), findsOneWidget);
    expect(find.text('第 9 集 · 看到 10:00 / 24:00 · 42%'), findsOneWidget);
    expect(find.text('第 1 集 · 已看完 ✓'), findsOneWidget);

    // OVA 默认折叠，滚动到可见后点击展开
    expect(find.text('OVA · SP · 特典'), findsOneWidget);
    expect(find.text('OVA 01.mkv'), findsNothing);
    await tester.ensureVisible(find.text('OVA · SP · 特典'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OVA · SP · 特典'));
    await tester.pumpAndSettle();
    expect(find.text('OVA 01.mkv'), findsOneWidget);

    // 进度文件更新后详情页就地刷新（当前集变为第 10 集）
    final tracker = jsonDecode(
      File(home.paths.progressFile).readAsStringSync(),
    ) as Map<String, dynamic>;
    tracker[p.windows.join(home.frierenDir, 'EP09.mp4')] = {
      'd': 1440,
      'p': 1440,
      't': 1800000001,
      'done': true,
      'plays': 1,
    };
    tracker[p.windows.join(home.frierenDir, 'EP10.mp4')] = {
      'd': 1440,
      'p': 720,
      't': 1900000000,
      'plays': 1,
    };
    home.writeJsonFile(home.paths.progressFile, tracker);
    await app.container.read(libraryDataProvider.notifier).forceRefresh();
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ArchiveButton, '继续观看 第 10 集'), findsOneWidget);
    expect(find.text('第 9 集 · 已看完 ✓'), findsOneWidget);
    expect(find.text('第 10 集 · 看到 12:00 / 24:00 · 50%'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('详情页：显示 Bangumi 每集标题，原文件名保留在副标题中', (tester) async {
    final meta = readJsonMap(home.paths.metaFile);
    final frieren = Map<String, dynamic>.from(meta['frieren'] as Map);
    frieren['episodes'] = [
      for (var i = 1; i <= 12; i++)
        {'type': 0, 'sort': i, 'ep': i, 'name': '第$i话 标题$i'},
      {'type': 1, 'sort': 1, 'ep': 0, 'name': '特别篇 番外'},
    ];
    meta['frieren'] = frieren;
    home.writeJsonFile(home.paths.metaFile, meta);

    await openFrieren(tester);
    expect(find.text('第9话 标题9'), findsOneWidget);
    expect(
      find.text('第 9 集 · EP09.mp4 · 看到 10:00 / 24:00 · 42%'),
      findsOneWidget,
    );
    expect(find.text('第1话 标题1'), findsOneWidget);
    expect(find.text('第 1 集 · EP01.mp4 · 已看完 ✓'), findsOneWidget);
    expect(find.text('EP09.mp4'), findsNothing);

    await tester.ensureVisible(find.text('OVA · SP · 特典'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OVA · SP · 特典'));
    await tester.pumpAndSettle();
    expect(find.text('特别篇 番外'), findsOneWidget);
    expect(find.text('OVA 01.mkv'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('单集分类：手动修改分类并立即更新剧集分组；未启用 AI 时按钮禁用', (tester) async {
    final app = await openFrieren(tester);
    final classifyButtons = find.byTooltip('修改分类 / AI 重新判断');
    expect(classifyButtons, findsWidgets);
    await tester.tap(classifyButtons.first);
    await tester.pumpAndSettle();

    final dialog = find.byType(ArchiveDialog);
    Finder inDialog(Finder f) => find.descendant(of: dialog, matching: f);
    expect(inDialog(find.text('修改剧集分类')), findsOneWidget);
    expect(inDialog(find.text('EP01.mp4')), findsOneWidget);
    expect(inDialog(find.text('当前分类')), findsOneWidget);
    final aiBtn = tester.widget<ArchiveButton>(
      find.byKey(const ValueKey('episode-classify-ai')),
    );
    expect(aiBtn.onPressed, isNull);
    expect(inDialog(find.textContaining('AI 未启用')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('episode-kind-oped')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('episode-classify-apply')));
    await tester.pumpAndSettle();

    expect(find.byType(ArchiveDialog), findsNothing);
    expect(
      app.container.read(toastProvider)?.text,
      '已将「EP01.mp4」分类为「OP / ED」',
    );
    expect(find.text('11 个'), findsOneWidget);
    expect(find.text('OP / ED'), findsOneWidget);
    expect(find.text('1 个'), findsNWidgets(2));

    // 已写入手动分类缓存（即使 AI 未启用）
    final cache = readJsonMap(home.paths.aiCacheFile);
    final classify = cache['classify'] as Map;
    final entry = classify.values.firstWhere(
      (v) => v is Map && v['kind'] == 'oped',
    ) as Map;
    expect(entry['manual'], true);

    await disposeApp(tester);
  });

  testWidgets('单集分类：让 AI 重新判断这一集并更新剧集分组', (tester) async {
    home.writeAiConfig({
      'apiKey': 'test-ai-key',
      'baseUrl': 'https://ai.test',
      'enabled': true,
    });
    final tx = FakeTransport((req) async {
      if (req.url == 'https://ai.test/chat/completions') {
        return jsonResponse(200, {
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'items': [
                    {
                      'i': 1,
                      'kind': 'oped',
                      'confidence': 0.9,
                      'reason': '片头曲',
                    },
                  ],
                }),
              },
            },
          ],
        });
      }
      return networkError(req);
    });
    final app = await pumpTestApp(
      tester,
      home,
      transport: tx,
      repositoryFactory: (ref) => LibraryRepository(
        paths: ref.watch(appPathsProvider),
        settings: ref.watch(settingsServiceProvider),
        useIsolate: false,
        offline: true,
        ensureProgressFile: false,
        aiEnabled: () => true,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('card-frieren')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('修改分类 / AI 重新判断').first);
    await tester.pumpAndSettle();

    final dialog = find.byType(ArchiveDialog);
    expect(
      find.descendant(of: dialog, matching: find.text('修改剧集分类')),
      findsOneWidget,
    );
    final aiBtn = tester.widget<ArchiveButton>(
      find.byKey(const ValueKey('episode-classify-ai')),
    );
    expect(aiBtn.onPressed, isNotNull);
    await tester.tap(find.byKey(const ValueKey('episode-classify-ai')));
    await tester.pump();
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      if (app.container.read(toastProvider) != null) break;
    }
    await tester.pumpAndSettle();

    expect(
      app.container.read(toastProvider)?.text,
      'AI 已将「EP01.mp4」重新分类为「OP / ED」',
    );
    expect(find.text('11 个'), findsOneWidget);
    expect(find.text('OP / ED'), findsOneWidget);
    expect(find.text('1 个'), findsNWidgets(2));

    await disposeApp(tester);
  });

  testWidgets('继续观看：复用已连接的 MPV、排好后续队列并弹出提示', (tester) async {
    final fakeMpv = FakeMpv(
      config: playerConfig,
      props: {'idle-active': false, 'pid': 4242},
    );
    await openFrieren(tester, mpv: fakeMpv);

    await tester.tap(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    final ep9 = p.windows.join(home.frierenDir, 'EP09.mp4');
    final ep10 = p.windows.join(home.frierenDir, 'EP10.mp4');
    final ep11 = p.windows.join(home.frierenDir, 'EP11.mp4');
    final ep12 = p.windows.join(home.frierenDir, 'EP12.mp4');
    expect(
      fakeMpv.commands.any((c) => c.length >= 3 && c[0] == 'loadfile' && c[1] == ep9 && c[2] == 'replace'),
      isTrue,
    );
    for (final next in [ep10, ep11, ep12]) {
      expect(
        fakeMpv.commands.any((c) => c.length >= 3 && c[0] == 'loadfile' && c[1] == next && c[2] == 'append'),
        isTrue,
      );
    }
    expect(
      fakeMpv.commands.any((c) => c.length >= 3 && c[0] == 'set_property' && c[1] == 'pause' && c[2] == false),
      isTrue,
    );
    expect(fakeMpv.spawns, isEmpty);

    expect(find.text('已切换到 MPV · 已排好后续 3 集 · 进度自动保存'), findsOneWidget);
    // 未离开详情页
    expect(find.text('正片'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('键盘：↑↓ 移动选中、Enter 播放选中集、Esc 返回列表', (tester) async {
    final fakeMpv = FakeMpv(
      config: playerConfig,
      props: {'idle-active': false, 'pid': 4242},
    );
    await openFrieren(tester, mpv: fakeMpv);

    // 初始选中第 9 集；↓ 到第 10 集，Enter 播放
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    final ep10 = p.windows.join(home.frierenDir, 'EP10.mp4');
    expect(
      fakeMpv.commands.any((c) => c.length >= 2 && c[0] == 'loadfile' && c[1] == ep10),
      isTrue,
    );
    final firstLoad = fakeMpv.commands.firstWhere((c) => c[0] == 'loadfile');
    expect(firstLoad[1], ep10);

    // ↑ 回到第 9 集，再 Enter 播放第 9 集
    fakeMpv.commands.clear();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    final ep9 = p.windows.join(home.frierenDir, 'EP09.mp4');
    expect(
      fakeMpv.commands.any((c) => c.length >= 2 && c[0] == 'loadfile' && c[1] == ep9),
      isTrue,
    );

    // Esc 返回首页
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('全部收藏'), findsOneWidget);
    expect(find.text('正片'), findsNothing);

    await disposeApp(tester);
  });

  testWidgets('修正匹配面板：自动搜索、选择结果、应用并迁移元数据后返回首页', (tester) async {
    const coverUrl = 'https://lain.bgm.tv/pic/cover/l/x.jpg';
    final tx = FakeTransport((req) async {
      final u = req.url;
      if (u.contains('generate_204')) return jsonResponse(204, null);
      if (u.contains('/search/subject/')) {
        return jsonResponse(200, {
          'list': [
            {
              'id': 999,
              'name': 'Test Show',
              'name_cn': '测试匹配番',
              'air_date': '2020-01-01',
              'rating': {'score': 8.2},
              'images': {'large': coverUrl},
            },
          ],
        });
      }
      if (u.endsWith('/v0/subjects/1')) {
        return jsonResponse(200, {'id': 1, 'name': 'probe', 'name_cn': '探测'});
      }
      if (u.contains('/v0/subjects/999')) {
        return jsonResponse(200, {
          'id': 999,
          'name': 'Test Show',
          'name_cn': '测试匹配番',
          'date': '2020-01-01',
          'rating': {'score': 8.2},
          'images': {'large': coverUrl},
        });
      }
      if (u.contains('lain.bgm.tv') ||
          u.contains('wsrv.nl') ||
          u.contains('bgmapi') ||
          u.contains('ddplay')) {
        return textResponse(404, '');
      }
      return jsonResponse(404, {'error': 'not found'});
    });
    home.seedStandard(
      mpvPath: fakeMpvExe.path,
      settingsExtra: {'proxy': 'http://127.0.0.1:7890'},
    );
    final app = await pumpTestApp(tester, home, transport: tx);

    // 打开未匹配条目详情
    await tester.tap(find.byKey(const ValueKey('card-unknown')));
    await tester.pumpAndSettle();
    expect(find.text('未匹配到 Bangumi 条目，可点「修正匹配」搜索指定'), findsOneWidget);
    expect(find.text('自动匹配相似度 62%，请确认'), findsOneWidget);

    await tester.tap(find.widgetWithText(ArchiveButton, '修正匹配'));
    await tester.pumpAndSettle();

    final dialog = find.byType(FixMatchDialog);
    expect(dialog, findsOneWidget);
    Finder inDialog(Finder f) => find.descendant(of: dialog, matching: f);
    // 初始搜索词取自 folderTitle
    final queryField = tester.widget<TextField>(inDialog(find.byType(TextField)));
    expect(queryField.controller!.text, '未识别的日常番');
    // 自动搜索结果
    expect(inDialog(find.text('测试匹配番')), findsOneWidget);
    expect(inDialog(find.textContaining('Test Show')), findsOneWidget);
    // 未选中时应用按钮禁用
    expect(
      tester
          .widget<ArchiveButton>(inDialog(find.widgetWithText(ArchiveButton, '应用')))
          .onPressed,
      isNull,
    );

    // 选中结果 → 应用按钮启用
    await tester.tap(inDialog(find.text('测试匹配番')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ArchiveButton>(inDialog(find.widgetWithText(ArchiveButton, '应用')))
          .onPressed,
      isNotNull,
    );

    // 应用
    await tester.tap(inDialog(find.widgetWithText(ArchiveButton, '应用')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    expect(app.container, isNotNull);
    expect(find.text('修正完成 ✓'), findsOneWidget);
    expect(
      find.descendant(of: dialog, matching: find.textContaining('已匹配到「测试匹配番」')),
      findsOneWidget,
    );

    // meta.json 已更新
    final meta = jsonDecode(File(home.paths.metaFile).readAsStringSync())
        as Map<String, dynamic>;
    final entry = meta['unknown'] as Map<String, dynamic>;
    expect(entry['bgmId'], 999);
    expect(entry['title'], '测试匹配番');
    expect(entry['needConfirm'], false);

    // 900ms 后对话框自动关闭；1000ms 后详情页返回首页
    await tester.pump(const Duration(milliseconds: 850));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.byType(FixMatchDialog), findsNothing);
    expect(find.text('全部收藏'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-unknown')), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('修正匹配面板：搜索失败显示错误，取消关闭', (tester) async {
    home.seedStandard(
      mpvPath: fakeMpvExe.path,
      settingsExtra: {'proxy': 'http://127.0.0.1:7890'},
    );
    final tx = FakeTransport((req) async {
      if (req.url.contains('generate_204')) return jsonResponse(204, null);
      if (req.url.contains('/search/subject/')) {
        return textResponse(500, 'server error');
      }
      return networkError(req);
    });
    final app = await pumpTestApp(tester, home, transport: tx);
    await tester.tap(find.byKey(const ValueKey('card-unknown')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ArchiveButton, '修正匹配'));
    await tester.pumpAndSettle();

    final dialog = find.byType(FixMatchDialog);
    expect(dialog, findsOneWidget);
    expect(
      find.descendant(
        of: dialog,
        matching: find.textContaining('Bangumi 搜索失败'),
      ),
      findsOneWidget,
    );

    // 未启用 AI 时点「AI 联网搜索」直接提示，不发 AI 请求
    await tester.tap(
      find.descendant(
        of: dialog,
        matching: find.widgetWithText(ArchiveButton, 'AI 联网搜索'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: dialog, matching: find.textContaining('AI 未启用')),
      findsOneWidget,
    );
    expect(tx.urls.where((u) => u.contains('/chat/completions')), isEmpty);

    await tester.tap(
      find.descendant(of: dialog, matching: find.widgetWithText(ArchiveButton, '取消')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FixMatchDialog), findsNothing);
    expect(find.text('正片'), findsOneWidget);

    expect(app.container, isNotNull);
    await disposeApp(tester);
  });

  testWidgets('修正匹配面板：AI 联网搜索显示说明与候选，可选中', (tester) async {
    const coverUrl = 'https://lain.bgm.tv/pic/cover/l/ai.jpg';
    final chatBodies = <Map<String, dynamic>>[];
    final tx = FakeTransport((req) async {
      final u = req.url;
      if (u.contains('generate_204')) return jsonResponse(204, null);
      if (u == 'https://ai.test/chat/completions') {
        final body = jsonDecode(req.body ?? '{}') as Map<String, dynamic>;
        chatBodies.add(body);
        return jsonResponse(200, {
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'series_title': 'AI 找到的番',
                  'title_cn': 'AI 找到的番',
                  'title_jp': 'AI Found',
                  'media_type': 'tv',
                  'search_queries': ['AI 找到的番'],
                  'confidence': 0.96,
                  'reason': '联网核实为《AI 找到的番》',
                }),
              },
            },
          ],
          'usage': {
            'prompt_tokens': 100,
            'completion_tokens': 30,
            'server_tool_use': {'tool_search': 1},
          },
        });
      }
      if (u.contains('/search/subject/')) {
        final decoded = Uri.decodeComponent(u);
        if (decoded.contains('AI 找到的番')) {
          return jsonResponse(200, {
            'list': [
              {
                'id': 777,
                'name': 'AI Found',
                'name_cn': 'AI 找到的番',
                'air_date': '2022-04-01',
                'rating': {'score': 8.6},
                'images': {'large': coverUrl},
              },
            ],
          });
        }
        return jsonResponse(200, {'list': <dynamic>[]});
      }
      if (u.endsWith('/v0/subjects/1')) {
        return jsonResponse(200, {'id': 1, 'name': 'probe', 'name_cn': '探测'});
      }
      if (u.contains('lain.bgm.tv') ||
          u.contains('wsrv.nl') ||
          u.contains('bgmapi') ||
          u.contains('ddplay')) {
        return textResponse(404, '');
      }
      return jsonResponse(404, {'error': 'not found'});
    });
    home.seedStandard(
      mpvPath: fakeMpvExe.path,
      settingsExtra: {'proxy': 'http://127.0.0.1:7890'},
    );
    home.writeAiConfig({
      'apiKey': 'test-ai-key',
      'baseUrl': 'https://ai.test',
      'enabled': true,
    });
    final app = await pumpTestApp(tester, home, transport: tx);
    await tester.tap(find.byKey(const ValueKey('card-unknown')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ArchiveButton, '修正匹配'));
    await tester.pumpAndSettle();

    final dialog = find.byType(FixMatchDialog);
    expect(dialog, findsOneWidget);
    Finder inDialog(Finder f) => find.descendant(of: dialog, matching: f);
    // 普通搜索没有结果，且不会自动调用 AI
    expect(inDialog(find.textContaining('没有结果')), findsOneWidget);
    expect(chatBodies, isEmpty);

    await tester.tap(inDialog(find.widgetWithText(ArchiveButton, 'AI 联网搜索')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    expect(chatBodies.length, 1);
    expect(chatBodies.single['tools'], [
      {'type': 'deepseek_web_search'},
    ]);
    expect(chatBodies.single.containsKey('response_format'), isFalse);
    expect(inDialog(find.text('AI 找到的番')), findsOneWidget);
    expect(
      inDialog(find.textContaining('AI 分析：联网核实为《AI 找到的番》')),
      findsOneWidget,
    );
    expect(inDialog(find.textContaining('建议关键词：AI 找到的番')), findsOneWidget);
    expect(inDialog(find.textContaining('置信度 96%')), findsOneWidget);

    await tester.tap(inDialog(find.text('AI 找到的番')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ArchiveButton>(inDialog(find.widgetWithText(ArchiveButton, '应用')))
          .onPressed,
      isNotNull,
    );

    await tester.tap(inDialog(find.widgetWithText(ArchiveButton, '取消')));
    await tester.pumpAndSettle();
    expect(find.byType(FixMatchDialog), findsNothing);
    expect(app.container, isNotNull);
    await disposeApp(tester);
  });

  testWidgets('修正匹配面板：按 Esc 关闭对话框并停留在详情页', (tester) async {
    home.seedStandard(
      mpvPath: fakeMpvExe.path,
      settingsExtra: {'proxy': 'http://127.0.0.1:7890'},
    );
    final tx = FakeTransport((req) async {
      if (req.url.contains('generate_204')) return jsonResponse(204, null);
      if (req.url.contains('/search/subject/')) {
        return textResponse(500, 'server error');
      }
      return networkError(req);
    });
    final app = await pumpTestApp(tester, home, transport: tx);
    await tester.tap(find.byKey(const ValueKey('card-unknown')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ArchiveButton, '修正匹配'));
    await tester.pumpAndSettle();
    expect(find.byType(FixMatchDialog), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(FixMatchDialog), findsNothing);
    expect(find.text('正片'), findsOneWidget);
    expect(find.text('全部收藏'), findsNothing);

    expect(app.container, isNotNull);
    await disposeApp(tester);
  });

  testWidgets('更多 → AI 修正歧义分类：确认面板、调用 AI、更新剧集分组并显示结果', (tester) async {
    // 给 frieren 增加一个规则拿不准的文件（Movie 01 特典.mkv）
    final lib = readJsonMap(home.paths.libraryFile);
    final shows = (lib['shows'] as List).cast<Map>();
    final fr = shows.firstWhere((s) => s['id'] == 'frieren');
    final eps = fr['episodes'] as List;
    eps.add(epJson(home.frierenDir, 'Movie 01 特典.mkv'));
    fr['epCount'] = eps.length;
    putJson(home.paths.libraryFile, lib);
    home.touchVideo(home.frierenDir, 'Movie 01 特典.mkv');
    home.writeAiConfig({
      'apiKey': 'test-ai-key',
      'baseUrl': 'https://ai.test',
      'enabled': true,
    });

    final tx = FakeTransport((req) async {
      if (req.url == 'https://ai.test/chat/completions') {
        return jsonResponse(200, {
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'items': [
                    {
                      'i': 1,
                      'kind': 'ova',
                      'confidence': 0.92,
                      'reason': '特典短片，应为 OVA/SP',
                    },
                  ],
                }),
              },
            },
          ],
        });
      }
      return networkError(req);
    });
    final app = await pumpTestApp(
      tester,
      home,
      transport: tx,
      repositoryFactory: (ref) => LibraryRepository(
        paths: ref.watch(appPathsProvider),
        settings: ref.watch(settingsServiceProvider),
        useIsolate: false,
        offline: true,
        ensureProgressFile: false,
        aiEnabled: () => true,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('card-frieren')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI 修正歧义分类…'));
    await tester.pumpAndSettle();

    final confirmDialog = find.byType(ArchiveDialog);
    Finder inConfirm(Finder f) => find.descendant(of: confirmDialog, matching: f);
    expect(inConfirm(find.text('AI 修正歧义分类')), findsOneWidget);
    expect(
      inConfirm(find.text('发现 1 个规则拿不准的文件（全番共 14 集）')),
      findsOneWidget,
    );
    await tester.tap(inConfirm(find.widgetWithText(ArchiveButton, '开始分类')));
    await tester.pump();
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      if (find.text('AI 分类结果').evaluate().isNotEmpty) break;
    }
    final resultDialog = find.byType(ArchiveDialog);
    Finder inResult(Finder f) => find.descendant(of: resultDialog, matching: f);
    expect(inResult(find.text('AI 分类结果')), findsOneWidget);
    expect(
      inResult(find.text('「葬送的芙莉莲」：全番共 14 集，AI 检查 1/1 个歧义文件，修正 1 个。')),
      findsOneWidget,
    );
    expect(inResult(find.text('Movie 01 特典.mkv')), findsOneWidget);
    expect(inResult(find.text('剧场版')), findsOneWidget);
    expect(inResult(find.text('OVA · SP · 特典')), findsOneWidget);
    expect(inResult(find.text('AI：特典短片，应为 OVA/SP')), findsOneWidget);
    expect(inResult(find.text('92%')), findsOneWidget);

    // 缓存已写入，富化数据里该剧集已改为 ova
    final data = app.container.read(libraryDataProvider).value!;
    final frieren = data.shows.firstWhere((s) => s.id == 'frieren');
    expect(
      frieren.episodes.firstWhere((e) => e.name == 'Movie 01 特典.mkv').kind,
      'ova',
    );
    final cache = readJsonMap(home.paths.aiCacheFile);
    final classify = cache['classify'] as Map;
    expect(
      classify.values.any((v) => v is Map && v['kind'] == 'ova'),
      isTrue,
    );

    await tester.tap(inResult(find.widgetWithText(ArchiveButton, '关闭')));
    await tester.pumpAndSettle();
    expect(find.byType(ArchiveDialog), findsNothing);
    // 详情页 OVA 分组已包含新归类的文件
    expect(find.text('OVA · SP · 特典'), findsOneWidget);
    expect(find.text('正片'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('更多 → AI 修正歧义分类：未启用 AI 时提示并可跳转到 AI 扫描页', (tester) async {
    home.writeAiConfig({'apiKey': '', 'enabled': false});
    final app = await pumpTestApp(tester, home);
    await tester.tap(find.byKey(const ValueKey('card-frieren')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI 修正歧义分类…'));
    await tester.pumpAndSettle();
    expect(find.textContaining('尚未启用 AI'), findsOneWidget);
    await tester.tap(find.widgetWithText(ArchiveButton, '去 AI 扫描页配置'));
    await tester.pumpAndSettle();
    expect(find.text('手动扫描'), findsOneWidget);
    expect(app.container, isNotNull);
    await disposeApp(tester);
  });

  testWidgets('更多菜单：同步、Bangumi 状态、打开文件夹与重扫入口', (tester) async {
    await openFrieren(tester);

    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();
    expect(find.text('同步到 Bangumi'), findsOneWidget);
    expect(find.text('Bangumi 状态：在看'), findsOneWidget);
    expect(find.text('Bangumi 状态：看过'), findsOneWidget);
    expect(find.text('取消收藏'), findsOneWidget);
    expect(find.text('在 Bangumi 打开'), findsOneWidget);
    expect(find.text('重扫这一部'), findsOneWidget);
    expect(find.text('打开文件夹'), findsOneWidget);
    expect(find.text('AI 修正歧义分类…'), findsOneWidget);
    expect(find.text('从文库移除…'), findsOneWidget);
    // frieren 不满足按季整理条件
    expect(find.text('按季整理'), findsNothing);

    // 关闭菜单（Esc 由弹窗自行处理，不应触发详情返回）
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('正片'), findsOneWidget);
    expect(find.text('同步到 Bangumi'), findsNothing);

    await disposeApp(tester);
  });

  testWidgets('从文库移除：详情页更多菜单确认后移除索引与元数据并返回首页', (tester) async {
    final app = await openFrieren(tester);

    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从文库移除…'));
    await tester.pumpAndSettle();
    expect(find.text('从文库移除'), findsOneWidget);
    expect(find.textContaining('不会删除磁盘上的任何文件，观看进度也会保留'), findsOneWidget);

    await tester.tap(find.widgetWithText(ArchiveButton, '移除'));
    await tester.pumpAndSettle();

    expect(find.text('全部收藏'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-frieren')), findsNothing);
    expect(find.byKey(const ValueKey('card-attack')), findsOneWidget);
    expect(find.text('已从文库移除'), findsOneWidget);
    // 磁盘目录与文件还在，只改索引与元数据
    expect(Directory(home.frierenDir).existsSync(), isTrue);
    final lib =
        jsonDecode(File(home.paths.libraryFile).readAsStringSync())
            as Map<String, dynamic>;
    expect(
      (lib['shows'] as List).any((s) => (s as Map)['id'] == 'frieren'),
      isFalse,
    );
    final meta =
        jsonDecode(File(home.paths.metaFile).readAsStringSync())
            as Map<String, dynamic>;
    expect(meta.containsKey('frieren'), isFalse);
    expect(meta.containsKey('attack'), isTrue);

    expect(app.container, isNotNull);
    await disposeApp(tester);
  });

  testWidgets('找不到条目：显示提示并可返回列表', (tester) async {
    final app = await pumpTestApp(tester, home);
    app.container.read(appRouterProvider).go('/show/does-not-exist');
    await tester.pumpAndSettle();

    expect(find.text('找不到该条目'), findsOneWidget);
    expect(find.text('它可能已被移除、重命名或重扫后换了条目。'), findsOneWidget);

    await tester.tap(find.widgetWithText(ArchiveButton, '返回列表'));
    await tester.pumpAndSettle();
    expect(find.text('全部收藏'), findsOneWidget);

    await disposeApp(tester);
  });
}
