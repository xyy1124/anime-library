import 'dart:convert';
import 'dart:io';

import 'package:anime_library/data/models.dart';
import 'package:anime_library/data/repository/library_repository.dart';
import 'package:anime_library/state/app_paths_provider.dart';
import 'package:anime_library/state/batch_provider.dart';
import 'package:anime_library/state/library_filter.dart';
import 'package:anime_library/state/library_providers.dart';
import 'package:anime_library/state/ui_prefs_provider.dart';
import 'package:anime_library/ui/shell/side_nav.dart';
import 'package:anime_library/ui/widgets/archive_chip.dart';
import 'package:anime_library/ui/widgets/archive_controls.dart';
import 'package:anime_library/ui/widgets/archive_dialog.dart';
import 'package:anime_library/ui/widgets/scan_dialog.dart';
import 'package:anime_library/ui/widgets/toast_host.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/app_harness.dart';

class FlakyRepository extends LibraryRepository {
  FlakyRepository({required super.paths, required super.settings})
    : super(
        useIsolate: false,
        offline: true,
        ensureProgressFile: false,
        aiEnabled: () => false,
      );

  int calls = 0;

  @override
  Future<LibraryData> load({bool force = false}) async {
    calls++;
    if (calls == 1) throw StateError('磁盘读取失败');
    return super.load(force: force);
  }
}

Finder navText(String label) =>
    find.descendant(of: find.byType(SideNav), matching: find.text(label));

List<String> cardOrder(WidgetTester tester, List<String> ids) {
  Offset pos(String id) =>
      tester.getTopLeft(find.byKey(ValueKey('card-$id')));
  final sorted = [...ids]
    ..sort((a, b) {
      final pa = pos(a);
      final pb = pos(b);
      if ((pa.dy - pb.dy).abs() > 1) return pa.dy.compareTo(pb.dy);
      return pa.dx.compareTo(pb.dx);
    });
  return sorted;
}

void main() {
  late TestHome home;

  setUp(() {
    home = TestHome.create();
    home.seedStandard();
  });

  tearDown(() async {
    await home.dispose();
  });

  testWidgets('搜索框：关键词筛选、无匹配空态与清除筛选', (tester) async {
    await pumpTestApp(tester, home);
    final search = find.byType(TextField);
    expect(search, findsOneWidget);

    await tester.enterText(search, '巨人');
    await tester.pumpAndSettle();
    expect(find.text('筛选出 1 / 4 部'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-attack')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-frieren')), findsNothing);
    // 清除按钮出现，默认的 '/' 提示隐藏
    expect(find.text('/'), findsNothing);

    await tester.enterText(search, '不存在的关键词');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的番剧'), findsOneWidget);
    expect(find.text('试试更换关键词，或清除当前的筛选条件。'), findsOneWidget);

    await tester.tap(find.widgetWithText(ArchiveButton, '清除筛选').last);
    await tester.pumpAndSettle();
    expect(find.text('共 4 部'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-frieren')), findsOneWidget);
    // 搜索框内容同步清空
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);

    await disposeApp(tester);
  });

  testWidgets('分类与状态筛选：计数、匹配与无结果', (tester) async {
    final app = await pumpTestApp(tester, home);
    final notifier = app.container.read(libraryFilterProvider.notifier);

    // 分类：旧番
    await tester.tap(find.widgetWithText(ArchiveChip, '旧番'));
    await tester.pumpAndSettle();
    expect(find.text('筛选出 2 / 4 部'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-attack')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-unknown')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-frieren')), findsNothing);

    // 叠加状态「看完的」→ 旧番里没有已看完的
    await tester.tap(find.widgetWithText(ArchiveChip, '看完的'));
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的番剧'), findsOneWidget);

    // 清除筛选后单测状态
    await tester.tap(find.widgetWithText(ArchiveButton, '清除筛选').last);
    await tester.pumpAndSettle();
    expect(find.text('共 4 部'), findsOneWidget);

    // 没有已看完的番（frieren 只看完 8/12）
    await tester.tap(find.widgetWithText(ArchiveChip, '看完的'));
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的番剧'), findsOneWidget);
    await tester.tap(find.widgetWithText(ArchiveButton, '清除筛选').last);
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(ArchiveChip, '在看的'));
    await tester.pumpAndSettle();
    expect(find.text('筛选出 2 / 4 部'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-frieren')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-attack')), findsOneWidget);

    await tester.tap(find.widgetWithText(ArchiveChip, '没看过的'));
    await tester.pumpAndSettle();
    expect(find.text('筛选出 2 / 4 部'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-newshow')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-unknown')), findsOneWidget);

    await tester.tap(find.widgetWithText(ArchiveChip, '未匹配'));
    await tester.pumpAndSettle();
    expect(find.text('筛选出 1 / 4 部'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-unknown')), findsOneWidget);

    notifier.reset();
    await tester.pumpAndSettle();
    expect(find.text('共 4 部'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('更多筛选：追番 / 题材 / 年份 / 季度 / 月份与摘要', (tester) async {
    final app = await pumpTestApp(tester, home);

    await tester.tap(find.text('更多筛选'));
    await tester.pumpAndSettle();
    expect(find.text('追番'), findsOneWidget);
    expect(find.text('题材'), findsOneWidget);
    expect(find.text('季度'), findsOneWidget);
    expect(find.text('年份'), findsOneWidget);
    expect(find.text('月份'), findsOneWidget);
    expect(find.text('收起筛选'), findsOneWidget);

    // 追番：在看 → 仅 frieren
    await tester.tap(find.widgetWithText(ArchiveChip, '在看'));
    await tester.pumpAndSettle();
    expect(find.text('筛选出 1 / 4 部'), findsOneWidget);
    expect(find.text('已选 追番：在看'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-frieren')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-attack')), findsNothing);

    // 叠加年份 2023 → 仍只有 frieren
    await tester.tap(find.widgetWithText(ArchiveChip, '2023'));
    await tester.pumpAndSettle();
    expect(find.text('已选 追番：在看 · 2023 年'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-frieren')), findsOneWidget);

    // 清除
    await tester.tap(find.widgetWithText(ArchiveButton, '清除筛选'));
    await tester.pumpAndSettle();
    expect(app.container.read(libraryFilterProvider).isDefault, isTrue);
    expect(find.text('共 4 部'), findsOneWidget);

    // 年份 2025 → 仅 newshow；月份 1 月
    await tester.tap(find.widgetWithText(ArchiveChip, '2025'));
    await tester.pumpAndSettle();
    expect(find.text('筛选出 1 / 4 部'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-newshow')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-frieren')), findsNothing);
    expect(find.text('已选 2025 年'), findsOneWidget);

    await tester.tap(find.widgetWithText(ArchiveChip, '1月'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2025 年 · 1 月'), findsOneWidget);

    // 季度：选择 2025 Q1（切换季度会清空月份）
    await tester.tap(find.widgetWithText(ArchiveChip, '2025 Q1'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2025 年 · 季度：2025 Q1'), findsOneWidget);
    expect(app.container.read(libraryFilterProvider).month, '');

    // 再选月份，季度保留
    await tester.tap(find.widgetWithText(ArchiveChip, '1月'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2025 年 · 季度：2025 Q1 · 1 月'), findsOneWidget);

    // 切换年份会清空季度与月份
    await tester.tap(find.widgetWithText(ArchiveChip, '2021'));
    await tester.pumpAndSettle();
    expect(find.text('筛选出 1 / 4 部'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-attack')), findsOneWidget);
    expect(find.text('已选 2021 年'), findsOneWidget);
    final state = app.container.read(libraryFilterProvider);
    expect(state.quarter, '');
    expect(state.month, '');

    await disposeApp(tester);
  });

  testWidgets('排序：首播新→旧 / 旧→新 / 名称', (tester) async {
    final app = await pumpTestApp(tester, home);
    const ids = ['frieren', 'attack', 'unknown', 'newshow'];
    expect(cardOrder(tester, ids), ['frieren', 'attack', 'unknown', 'newshow']);

    await tester.tap(find.text('最近观看'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('首播：新 → 旧').last);
    await tester.pumpAndSettle();
    expect(app.container.read(libraryFilterProvider).sort, ShowSort.dateDesc);
    expect(cardOrder(tester, ids), ['newshow', 'frieren', 'attack', 'unknown']);
    expect(find.text('首播：新 → 旧'), findsOneWidget);

    await tester.tap(find.text('首播：新 → 旧'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('首播：旧 → 新').last);
    await tester.pumpAndSettle();
    expect(cardOrder(tester, ids), ['attack', 'frieren', 'newshow', 'unknown']);

    await tester.tap(find.text('首播：旧 → 新'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('按名称').last);
    await tester.pumpAndSettle();
    expect(app.container.read(libraryFilterProvider).sort, ShowSort.title);
    expect(find.text('按名称'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('批量修改：选择模式、勾选、目标状态菜单与退出', (tester) async {
    final app = await pumpTestApp(tester, home);
    final notifier = app.container.read(batchProvider.notifier);

    await tester.tap(find.text('批量修改'));
    await tester.pumpAndSettle();
    expect(app.container.read(batchProvider).mode, isTrue);
    expect(find.text('选择中…'), findsOneWidget);
    expect(find.text('已选 0 部'), findsOneWidget);
    expect(find.text('设为 看过'), findsOneWidget);
    final apply0 = tester.widget<ArchiveButton>(
      find.widgetWithText(ArchiveButton, '应用'),
    );
    expect(apply0.onPressed, isNull);

    // 点击卡片进入勾选（不跳转详情）
    await tester.tap(find.byKey(const ValueKey('card-frieren')));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 部'), findsOneWidget);
    expect(app.container.read(batchProvider).selected, {'frieren'});

    // 接着看卡片同样可勾选
    await tester.tap(find.byKey(const ValueKey('continue-attack')));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 部'), findsOneWidget);
    expect(app.container.read(batchProvider).selected, {'frieren', 'attack'});

    // 再次点击取消勾选
    await tester.tap(find.byKey(const ValueKey('card-frieren')));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 部'), findsOneWidget);

    // 切换目标状态
    await tester.tap(find.text('设为 看过'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('想看').last);
    await tester.pumpAndSettle();
    expect(app.container.read(batchProvider).type, 1);
    expect(find.text('设为 想看'), findsOneWidget);
    expect(
      tester
          .widget<ArchiveButton>(find.widgetWithText(ArchiveButton, '应用'))
          .onPressed,
      isNotNull,
    );

    // 应用按钮存在且已启用；退出模式
    await tester.tap(find.widgetWithText(ArchiveButton, '退出'));
    await tester.pumpAndSettle();
    expect(app.container.read(batchProvider).mode, isFalse);
    expect(find.text('批量修改'), findsOneWidget);
    expect(find.textContaining('已选 '), findsNothing);

    // 跨筛选保持选择（重新进入并选中，切换筛选后选中仍在）
    await tester.tap(find.text('批量修改'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('card-newshow')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ArchiveChip, '旧番'));
    await tester.pumpAndSettle();
    expect(app.container.read(batchProvider).selected, {'newshow'});
    expect(find.text('已选 1 部'), findsOneWidget);
    notifier.exitMode();
    await tester.pumpAndSettle();

    await disposeApp(tester);
  });

  testWidgets('空库状态：还没有番剧与去设置入口', (tester) async {
    home.writeJsonFile(home.paths.libraryFile, {
      'generated': 1700000000000,
      'missingRoots': <String>[],
      'stats': {'shows': 0, 'episodes': 0, 'watching': 0},
      'shows': <dynamic>[],
    });
    await pumpTestApp(tester, home);

    expect(find.text('还没有番剧'), findsOneWidget);
    expect(find.text('0 部 · 0 集 · 在追 0'), findsOneWidget);
    expect(find.text('去设置媒体目录'), findsOneWidget);
    expect(find.text('接着看'), findsNothing);

    await tester.tap(find.text('去设置媒体目录'));
    await tester.pumpAndSettle();
    expect(find.text('偏好设置'), findsOneWidget);
    // 空 mpv 导致 setupNeeded，默认落在媒体目录分区
    expect(find.text('番剧目录'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('缺失目录横幅与去设置按钮', (tester) async {
    home.writeJsonFile(home.paths.libraryFile, {
      'generated': 1700000000000,
      'missingRoots': ['Z:\\Gone'],
      'stats': {'shows': 4, 'episodes': 31, 'watching': 2},
      'shows': <dynamic>[],
    });
    await pumpTestApp(tester, home);

    expect(
      find.text('有 1 个目录当前找不到：Z:\\Gone。缓存仍保留，请检查盘符或挂载。'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(ArchiveButton, '去设置'));
    await tester.pumpAndSettle();
    expect(find.text('偏好设置'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('读取失败错误态与重试恢复', (tester) async {
    FlakyRepository? repo;
    await pumpTestApp(
      tester,
      home,
      repositoryFactory: (ref) {
        repo = FlakyRepository(
          paths: ref.watch(appPathsProvider),
          settings: ref.watch(settingsServiceProvider),
        );
        return repo!;
      },
    );

    expect(find.text('读取文库失败'), findsOneWidget);
    expect(find.textContaining('磁盘读取失败'), findsOneWidget);
    expect(find.widgetWithText(ArchiveButton, '重试'), findsOneWidget);
    expect(repo!.calls, 1);

    await tester.tap(find.widgetWithText(ArchiveButton, '重试'));
    await tester.pumpAndSettle();
    expect(find.text('读取文库失败'), findsNothing);
    expect(find.text('4 部 · 31 集 · 在追 2'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-frieren')), findsOneWidget);
    expect(repo!.calls, greaterThanOrEqualTo(2));

    await disposeApp(tester);
  });

  testWidgets('切换配色循环弹出 Toast，并在超时后消失', (tester) async {
    final app = await pumpTestApp(tester, home);
    expect(find.text('配色：紫罗兰'), findsNothing);

    await tester.tap(find.byTooltip('切换配色（当前：朱砂）'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('配色：紫罗兰'), findsOneWidget);
    // Toast 在 Material 之外，文字不能继承 MaterialApp 兜底样式的黄色双下划线。
    final toastRich = tester.widget<RichText>(
      find.descendant(
        of: find.byType(ToastHost),
        matching: find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText() == '配色：紫罗兰',
        ),
      ),
    );
    expect(toastRich.text.style?.decoration, isNot(TextDecoration.underline));
    expect(app.container.read(uiPrefsProvider).themeId, 'violet');

    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('配色：紫罗兰'), findsNothing);

    await disposeApp(tester);
  });

  testWidgets('扫描设置对话框：模式、展开子目录、父子勾选与启动扫描记忆偏好', (tester) async {
    Directory(p.join(home.rootA, '.hidden')).createSync(recursive: true);
    final app = await pumpTestApp(tester, home);

    await tester.tap(find.byTooltip('扫描选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('扫描设置…'));
    await tester.pumpAndSettle();

    final dialog = find.byType(ScanDialog);
    expect(dialog, findsOneWidget);
    expect(find.text('已选 2 个根目录、0 个番剧目录'), findsOneWidget);
    expect(find.widgetWithText(ArchiveChip, '快速检查'), findsOneWidget);

    await tester.tap(find.widgetWithText(ArchiveChip, '智能增量'));
    await tester.pumpAndSettle();

    // 展开第一个根目录（新番）
    await tester.tap(find.widgetWithText(ArchiveButton, '展开').first);
    await tester.pumpAndSettle();
    final frierenInDialog = find.descendant(
      of: dialog,
      matching: find.text('葬送的芙莉莲'),
    );
    expect(frierenInDialog, findsOneWidget);
    expect(
      find.descendant(of: dialog, matching: find.text('新番示例 第二季')),
      findsOneWidget,
    );
    expect(find.descendant(of: dialog, matching: find.text('.hidden')), findsNothing);

    // 取消勾选一个子目录：根目录变为部分选择，其余子目录选中
    await tester.tap(frierenInDialog);
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个根目录、1 个番剧目录'), findsOneWidget);

    // 再勾选回来
    await tester.tap(frierenInDialog);
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个根目录、2 个番剧目录'), findsOneWidget);

    // 取消第二个根目录
    await tester.tap(find.byType(ArchiveCheck).last);
    await tester.pumpAndSettle();
    expect(find.text('已选 0 个根目录、2 个番剧目录'), findsOneWidget);

    await tester.tap(find.widgetWithText(ArchiveButton, '开始扫描'));
    await tester.pumpAndSettle();

    expect(find.byType(ScanDialog), findsNothing);
    expect(find.text('已开始智能增量，后台进行'), findsOneWidget);

    final saved = jsonDecode(
      File(home.paths.uiPrefsFile).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(saved['lastScanMode'], 'smart');
    expect(saved['scanRoots'], isEmpty);
    expect((saved['scanDirs'] as List).length, 2);
    expect((saved['scanDirs'] as List), contains(p.windows.join(home.rootA, '葬送的芙莉莲')));

    expect(app.container, isNotNull);
    await disposeApp(tester);
  });

  testWidgets('扫描设置对话框：展开大量子目录时内容可滚动、不溢出底栏', (tester) async {
    for (var i = 1; i <= 40; i++) {
      Directory(p.join(home.rootA, '作品 ${i.toString().padLeft(2, '0')}'))
          .createSync(recursive: true);
    }
    await pumpTestApp(tester, home);
    await tester.tap(find.byTooltip('扫描选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('扫描设置…'));
    await tester.pumpAndSettle();

    final dialog = find.byType(ScanDialog);
    await tester.tap(find.widgetWithText(ArchiveButton, '展开').first);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('已选 2 个根目录、0 个番剧目录'), findsOneWidget);
    final footerStart = tester.getRect(find.widgetWithText(ArchiveButton, '开始扫描'));
    final listView = tester.getRect(
      find.descendant(of: dialog, matching: find.byType(SingleChildScrollView)),
    );
    expect(listView.bottom, lessThanOrEqualTo(footerStart.top));

    await tester.scrollUntilVisible(
      find.descendant(of: dialog, matching: find.text('作品 40')),
      240,
      scrollable: find.descendant(of: dialog, matching: find.byType(Scrollable)),
    );
    expect(find.descendant(of: dialog, matching: find.text('作品 40')), findsOneWidget);
    expect(find.text('已选 2 个根目录、0 个番剧目录'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('清理失效条目：检测缺失目录、确认后从文库移除且不删磁盘文件', (tester) async {
    Directory(home.unknownDir).deleteSync(recursive: true);
    await pumpTestApp(tester, home);
    expect(find.byKey(const ValueKey('card-unknown')), findsOneWidget);

    await tester.tap(find.byTooltip('扫描选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清理失效条目…'));
    await tester.pump();
    expect(find.text('正在检查各番剧的文件夹…'), findsOneWidget);
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      if (find.textContaining('文件夹已不存在').evaluate().isNotEmpty) break;
    }
    await tester.pumpAndSettle();

    expect(find.textContaining('文件夹已不存在'), findsOneWidget);
    expect(find.textContaining('共 1 个目录'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ArchiveDialog),
        matching: find.text('未识别的日常番'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(ArchiveButton, '移除 1 项'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('card-unknown')), findsNothing);
    expect(find.byKey(const ValueKey('card-frieren')), findsOneWidget);
    expect(find.text('已清理 1 个失效条目'), findsOneWidget);
    final lib =
        jsonDecode(File(home.paths.libraryFile).readAsStringSync())
            as Map<String, dynamic>;
    expect(
      (lib['shows'] as List).any((s) => (s as Map)['id'] == 'unknown'),
      isFalse,
    );
    final meta =
        jsonDecode(File(home.paths.metaFile).readAsStringSync())
            as Map<String, dynamic>;
    expect(meta.containsKey('unknown'), isFalse);
    expect(meta.containsKey('frieren'), isTrue);

    await disposeApp(tester);
  });

  testWidgets('扫描设置对话框：全部取消时禁止开始并可取消关闭', (tester) async {
    await pumpTestApp(tester, home);
    await tester.tap(find.byTooltip('扫描选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('扫描设置…'));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(ArchiveCheck).at(0));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ArchiveCheck).at(1));
    await tester.pumpAndSettle();
    expect(find.text('已选 0 个根目录、0 个番剧目录'), findsOneWidget);
    final start = tester.widget<ArchiveButton>(
      find.widgetWithText(ArchiveButton, '开始扫描'),
    );
    expect(start.onPressed, isNull);

    await tester.tap(find.widgetWithText(ArchiveButton, '取消'));
    await tester.pumpAndSettle();
    expect(find.byType(ScanDialog), findsNothing);

    await disposeApp(tester);
  });

  testWidgets('迷你播放条：连接后显示标题/进度并可暂停、切集、显示窗口', (tester) async {
    final fakeMpv = FakeMpv(
      props: {
        'path': p.windows.join(home.frierenDir, 'EP09.mp4'),
        'pause': false,
        'time-pos': 65.0,
        'duration': 1440.0,
        'media-title': 'EP09',
        'idle-active': false,
        'pid': 4242,
      },
    );
    await pumpTestApp(tester, home, mpv: fakeMpv);

    expect(find.text('EP09'), findsOneWidget);
    expect(find.text('正在播放 · 1:05 / 24:00'), findsOneWidget);
    expect(find.byTooltip('未在播放'), findsNothing);

    fakeMpv.commands.clear();
    await tester.tap(find.byTooltip('暂停'));
    await tester.pumpAndSettle();
    expect(fakeMpv.commands.any((c) => c.length >= 2 && c[0] == 'cycle' && c[1] == 'pause'), isTrue);

    await tester.tap(find.byTooltip('下一集'));
    await tester.pumpAndSettle();
    expect(fakeMpv.commands.any((c) => c[0] == 'playlist-next'), isTrue);

    await tester.tap(find.byTooltip('上一集'));
    await tester.pumpAndSettle();
    expect(fakeMpv.commands.any((c) => c[0] == 'playlist-prev'), isTrue);

    await tester.tap(find.byTooltip('显示 MPV 窗口'));
    await tester.pumpAndSettle();
    expect(fakeMpv.commands.any((c) => c[0] == 'set_property' && c[1] == 'force-window'), isTrue);

    await disposeApp(tester);
  });

  testWidgets('快捷键：Ctrl+K 聚焦搜索框，? 打开快捷键帮助', (tester) async {
    await pumpTestApp(tester, home);

    // 先导航到设置页
    await tester.tap(navText('设置'));
    await tester.pumpAndSettle();
    expect(find.text('偏好设置'), findsOneWidget);

    // Ctrl+K：回到首页并聚焦搜索框
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(find.text('偏好设置'), findsNothing);
    final search = find.byType(TextField);
    expect(search, findsOneWidget);
    expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);

    // 快捷键帮助按钮（?）
    await tester.tap(find.byTooltip('快捷键 (?)'));
    await tester.pumpAndSettle();
    expect(find.text('快捷键'), findsOneWidget);
    expect(find.text('Ctrl + K'), findsOneWidget);
    expect(find.text('聚焦首页搜索框'), findsOneWidget);

    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text('Ctrl + K'), findsNothing);

    await disposeApp(tester);
  });
}
