import 'dart:convert';
import 'dart:io';

import 'package:anime_library/data/json_store.dart';
import 'package:anime_library/state/toast_provider.dart';
import 'package:anime_library/ui/widgets/ai_match_dialog.dart';
import 'package:anime_library/ui/widgets/archive_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/app_harness.dart';
import 'helpers/fake_transport.dart';

/// AI 智能匹配面板：工具栏入口 → 分析 → 统一确认/改选 → 应用并迁移元数据与目录。
/// 全部网络请求走 FakeTransport（假 AI 接口与假 Bangumi），不产生真实费用。
void main() {
  late TestHome home;
  late File fakeMpvExe;

  setUp(() {
    home = TestHome.create();
    fakeMpvExe = File(p.join(home.dir.path, 'mpv.exe'))
      ..writeAsStringSync('fake');
  });

  tearDown(() async {
    await home.dispose();
  });

  FakeTransport buildTransport() => FakeTransport((req) async {
    final u = req.url;
    if (u.contains('generate_204')) return jsonResponse(204, null);
    if (u == 'https://ai.test/chat/completions') {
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
      });
    }
    if (u.contains('/search/subject/')) {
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
        ],
      });
    }
    if (u.endsWith('/v0/subjects/1')) {
      return jsonResponse(200, {'id': 1, 'name': 'probe', 'name_cn': '探测'});
    }
    if (u.contains('/v0/subjects/901')) {
      return jsonResponse(200, {
        'id': 901,
        'name': 'Nichijou 2',
        'name_cn': '未识别的日常番 第二季',
        'date': '2025-01-01',
        'rating': {'score': 7.8},
      });
    }
    if (u.startsWith('https://api.bgm.tv/v0/episodes?subject_id=901')) {
      return jsonResponse(200, {
        'total': 2,
        'limit': 200,
        'offset': 0,
        'data': [
          {'type': 0, 'sort': 1, 'ep': 1, 'name': 'Original 1', 'name_cn': '第一话'},
          {'type': 0, 'sort': 2, 'ep': 2, 'name': 'Original 2', 'name_cn': '第二话'},
        ],
      });
    }
    return jsonResponse(404, {'error': 'not found'});
  });

  testWidgets('AI 智能匹配：分析 → 改选备选 → 勾选重命名 → 应用并迁移元数据/进度', (tester) async {
    home.seedStandard(
      mpvPath: fakeMpvExe.path,
      settingsExtra: {'proxy': 'http://127.0.0.1:7890'},
    );
    home.writeAiConfig({
      'apiKey': 'test-ai-key',
      'baseUrl': 'https://ai.test',
      'enabled': true,
    });
    // 未匹配番剧的观看进度（验证改名后路径键一起迁移）
    final progress = readJsonMap(home.paths.progressFile);
    progress[w(home.unknownDir, 'EP01.mp4')] = {
      'd': 1420,
      'p': 700,
      't': 1700000600,
      'plays': 1,
    };
    putJson(home.paths.progressFile, progress);

    final app = await pumpTestApp(tester, home, transport: buildTransport());

    // 工具栏入口显示未匹配数量
    final entry = find.widgetWithText(ArchiveButton, 'AI 匹配 1');
    expect(entry, findsOneWidget);
    await tester.tap(entry);
    await tester.pumpAndSettle();

    final dialog = find.byType(AiMatchDialog);
    expect(dialog, findsOneWidget);
    Finder inDialog(Finder f) => find.descendant(of: dialog, matching: f);
    expect(inDialog(find.textContaining('共有 1 部番剧尚未匹配')), findsOneWidget);

    await tester.tap(
      inDialog(find.widgetWithText(ArchiveButton, '开始 AI 匹配（1 部）')),
    );
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      if (find.textContaining('AI 给出 1 部番剧的候选').evaluate().isNotEmpty) {
        break;
      }
    }
    expect(inDialog(find.textContaining('AI 给出 1 部番剧的候选')), findsOneWidget);
    expect(inDialog(find.text('AI 推荐')), findsOneWidget);
    expect(inDialog(find.text('AI：片名清晰')), findsOneWidget);
    // 两个候选：默认选中首位「未识别的日常番」，备选「未识别的日常番 第二季」
    expect(inDialog(find.text('未识别的日常番')), findsWidgets);
    expect(inDialog(find.text('未识别的日常番 第二季')), findsOneWidget);

    // 改选备选
    await tester.tap(inDialog(find.text('未识别的日常番 第二季')));
    await tester.pump();
    // 勾选「同时把本地文件夹重命名为官方名称」
    await tester.tap(
      inDialog(find.textContaining('同时把本地文件夹重命名为官方名称')),
    );
    await tester.pump();
    await tester.tap(
      inDialog(find.widgetWithText(ArchiveButton, '应用所选（1 部）')),
    );
    await tester.pump();
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      if (find.byType(AiMatchDialog).evaluate().isEmpty) break;
    }
    await tester.pumpAndSettle();
    expect(find.byType(AiMatchDialog), findsNothing);
    expect(app.container.read(toastProvider)?.text, '已应用 1 部匹配');

    // 目录已重命名为官方名，剧集文件随之迁移
    final newDir = p.windows.join(home.rootB, '未识别的日常番 第二季');
    final newId = sha1Hex(newDir).substring(0, 12);
    expect(Directory(home.unknownDir).existsSync(), isFalse);
    expect(Directory(newDir).existsSync(), isTrue);
    expect(File(p.windows.join(newDir, 'EP01.mp4')).existsSync(), isTrue);
    expect(File(p.windows.join(newDir, 'EP02.mp4')).existsSync(), isTrue);

    // library.json：条目的 id/dir/剧集路径都换成新目录的
    final library = readJsonMap(home.paths.libraryFile);
    final shows = (library['shows'] as List).cast<Map>();
    expect(shows.any((s) => s['id'] == 'unknown'), isFalse);
    final migrated = shows.firstWhere((s) => s['id'] == newId);
    expect(migrated['dir'], newDir);
    expect(
      (migrated['episodes'] as List).map((e) => (e as Map)['path']).toList(),
      [
        p.windows.join(newDir, 'EP01.mp4'),
        p.windows.join(newDir, 'EP02.mp4'),
      ],
    );

    // meta.json：旧键已删除，新 id 下是所选备选（901）的元数据
    final meta = readJsonMap(home.paths.metaFile);
    expect(meta.containsKey('unknown'), isFalse);
    final entryMeta = meta[newId] as Map;
    expect(entryMeta['bgmId'], 901);
    expect(entryMeta['title'], '未识别的日常番 第二季');
    expect(entryMeta['needConfirm'], false);
    expect(entryMeta['episodes'], [
      {'type': 0, 'sort': 1, 'ep': 1, 'name': '第一话'},
      {'type': 0, 'sort': 2, 'ep': 2, 'name': '第二话'},
    ]);

    // progress.json：旧目录下的进度键迁到新目录
    final after = readJsonMap(home.paths.progressFile);
    expect(after.containsKey(w(home.unknownDir, 'EP01.mp4')), isFalse);
    expect(after[w(newDir, 'EP01.mp4')], isNotNull);

    // 界面刷新后首页卡片改用新 id
    expect(find.byKey(ValueKey('card-$newId')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-unknown')), findsNothing);

    await disposeApp(tester);
  });

  testWidgets('AI 智能匹配：未启用 AI 时给出提示，开始按钮禁用且不发请求', (tester) async {
    home.seedStandard(
      mpvPath: fakeMpvExe.path,
      settingsExtra: {'proxy': 'http://127.0.0.1:7890'},
    );
    home.writeAiConfig({'apiKey': '', 'enabled': false});
    final tx = buildTransport();
    final app = await pumpTestApp(tester, home, transport: tx);

    await tester.tap(find.widgetWithText(ArchiveButton, 'AI 匹配 1'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AiMatchDialog);
    Finder inDialog(Finder f) => find.descendant(of: dialog, matching: f);
    expect(
      inDialog(find.textContaining('尚未启用 AI')),
      findsOneWidget,
    );
    final start = tester.widget<ArchiveButton>(
      inDialog(find.widgetWithText(ArchiveButton, '开始 AI 匹配（1 部）')),
    );
    expect(start.onPressed, isNull);
    expect(inDialog(find.text('去 AI 扫描页配置')), findsOneWidget);
    expect(tx.requests, isEmpty);

    await disposeApp(tester);
    expect(app.container, isNotNull);
  });
}
