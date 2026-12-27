import 'dart:io';

import 'package:anime_library/state/ui_prefs_provider.dart';
import 'package:anime_library/ui/shell/side_nav.dart';
import 'package:anime_library/ui/widgets/archive_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/app_harness.dart';

Finder navText(String label) =>
    find.descendant(of: find.byType(SideNav), matching: find.text(label));

void main() {
  late TestHome home;

  setUp(() {
    home = TestHome.create();
    home.seedStandard();
  });

  tearDown(() async {
    await home.dispose();
  });

  testWidgets('首页显示品牌、导航、统计、接着看与卡片', (tester) async {
    final app = await pumpTestApp(tester, home);

    expect(find.text('MIDNIGHT ARCHIVE'), findsWidgets);
    expect(find.text('番剧库'), findsWidgets);
    expect(find.text('4 部 · 31 集 · 在追 2'), findsOneWidget);
    expect(find.text('接着看'), findsOneWidget);
    expect(find.text('全部收藏'), findsOneWidget);
    expect(find.text('共 4 部'), findsOneWidget);
    expect(find.text('Bangumi · tester · 收藏 3'), findsOneWidget);
    expect(find.text('未在播放'), findsOneWidget);

    // 接着看（2 部在追）
    expect(find.byKey(const ValueKey('continue-frieren')), findsOneWidget);
    expect(find.byKey(const ValueKey('continue-attack')), findsOneWidget);
    expect(find.text('看到第 9 集 · 42% · 10:00'), findsOneWidget);

    // 全部收藏卡片
    expect(find.byKey(const ValueKey('card-frieren')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-attack')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-newshow')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-unknown')), findsOneWidget);
    expect(find.text('葬送的芙莉莲'), findsWidgets);
    expect(find.text('名字待确认'), findsWidgets);

    // 侧栏导航项（「番剧库」既是品牌名也是导航项）
    expect(navText('番剧库'), findsNWidgets(2));
    expect(navText('AI 扫描'), findsOneWidget);
    expect(navText('设置'), findsOneWidget);

    // 筛选与排序区域
    expect(find.text('分类'), findsOneWidget);
    expect(find.text('状态'), findsOneWidget);
    expect(find.text('更多筛选'), findsOneWidget);
    expect(find.text('最近观看'), findsOneWidget);

    expect(app.container, isNotNull);
    await disposeApp(tester);
  });

  testWidgets('导航到设置页并切换主题（落盘 ui-prefs）', (tester) async {
    final app = await pumpTestApp(tester, home);
    expect(app.container.read(uiPrefsProvider).themeId, 'vermilion');

    await tester.tap(navText('设置'));
    await tester.pumpAndSettle();

    expect(find.text('偏好设置'), findsOneWidget);
    expect(find.text('播放与画质'), findsOneWidget);

    await tester.tap(find.text('外观'));
    await tester.pumpAndSettle();

    expect(find.text('主题色'), findsOneWidget);
    expect(find.text('朱砂'), findsOneWidget);
    expect(find.text('青碧'), findsOneWidget);

    await tester.tap(find.text('青碧'));
    await tester.pumpAndSettle();

    expect(app.container.read(uiPrefsProvider).themeId, 'ocean');
    final theme = tester.widget<MaterialApp>(find.byType(MaterialApp)).theme!;
    expect(theme.colorScheme.primary, const Color(0xFF3DD6D0));

    final prefsFile = File(home.paths.uiPrefsFile);
    expect(prefsFile.existsSync(), isTrue);
    expect(prefsFile.readAsStringSync(), contains('"ocean"'));

    await disposeApp(tester);
  });

  testWidgets('侧栏切换：页面保活保留状态，隐藏页不参与查找', (tester) async {
    final app = await pumpTestApp(tester, home);

    await tester.tap(navText('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('外观'));
    await tester.pumpAndSettle();
    expect(find.text('主题色'), findsOneWidget);

    // 切回首页：设置页隐藏，首页正常显示
    await tester.tap(navText('番剧库').last);
    await tester.pumpAndSettle();
    expect(find.text('全部收藏'), findsOneWidget);
    expect(find.text('偏好设置'), findsNothing);
    expect(find.text('主题色'), findsNothing);

    // 首次进入 AI 页后切回设置：设置页仍停留在「外观」分区
    await tester.tap(navText('AI 扫描'));
    await tester.pumpAndSettle();
    expect(find.text('手动扫描'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-frieren')), findsNothing);

    await tester.tap(navText('设置'));
    await tester.pumpAndSettle();
    expect(find.text('主题色'), findsOneWidget);
    expect(find.text('手动扫描'), findsNothing);
    expect(app.container, isNotNull);
    expect(tester.takeException(), isNull);

    await disposeApp(tester);
  });

  testWidgets('设置页：窗口行为开关写回偏好', (tester) async {
    final app = await pumpTestApp(tester, home);
    await tester.tap(navText('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('窗口行为'));
    await tester.pumpAndSettle();

    expect(app.container.read(uiPrefsProvider).closeToTray, isFalse);
    expect(find.text('关闭窗口时最小化到托盘'), findsOneWidget);
    final windowSwitch = find.byType(ArchiveSwitch);
    expect(windowSwitch, findsOneWidget);
    await tester.tap(windowSwitch);
    await tester.pumpAndSettle();
    expect(app.container.read(uiPrefsProvider).closeToTray, isTrue);

    await disposeApp(tester);
  });

  testWidgets('设置页：播放器开关、目录与令牌（留空保留）保存', (tester) async {
    final mpvFile = File('${home.paths.root}${Platform.pathSeparator}mpv.exe')
      ..writeAsStringSync('fake');
    home.seedStandard(
      mpvPath: mpvFile.path,
      settingsExtra: {'bangumiToken': 'secret-token-value'},
    );
    await pumpTestApp(tester, home);

    await tester.tap(navText('设置'));
    await tester.pumpAndSettle();

    // 播放与画质（默认分区）
    expect(find.text('播放器'), findsOneWidget);
    expect(find.text('已就绪'), findsOneWidget);
    expect(find.text('复用已打开的 MPV'), findsOneWidget);
    expect(find.text('自动连播同版本正片'), findsOneWidget);
    expect(find.text('打开详情时预取弹幕'), findsOneWidget);

    // 切换「复用已打开的 MPV」开关（第 1 个开关）
    await tester.tap(find.byType(ArchiveSwitch).at(0));
    await tester.pumpAndSettle();

    // Bangumi 与网络分区
    await tester.tap(find.text('Bangumi 与网络'));
    await tester.pumpAndSettle();
    expect(find.text('令牌已保存'), findsOneWidget);
    expect(find.text('已保存令牌，留空不修改'), findsOneWidget);
    final tokenField = tester
        .widgetList<TextField>(find.byType(TextField))
        .first;
    expect(tokenField.obscureText, isTrue);
    expect(tokenField.controller!.text, isEmpty);

    // 媒体目录分区：两行目录
    await tester.tap(find.text('媒体目录'));
    await tester.pumpAndSettle();
    expect(find.text('番剧目录'), findsOneWidget);
    expect(find.text('目录可访问'), findsNWidgets(2));

    // 保存
    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();

    expect(find.textContaining('已保存'), findsWidgets);
    final saved = File(home.paths.settingsFile).readAsStringSync();
    expect(saved, contains('secret-token-value'));
    expect(saved, contains('"reusePlayer": false'));
    expect(saved, contains('"rA"'));
    // 顶部 toast
    expect(find.text('设置已保存'), findsOneWidget);
    // 令牌不回显明文
    expect(find.textContaining('secret-token-value'), findsNothing);

    await disposeApp(tester);
  });

  testWidgets('设置页：添加空目录校验失败、移除令牌后保存', (tester) async {
    home.seedStandard(settingsExtra: {'bangumiToken': 'secret-token-value'});
    await pumpTestApp(tester, home);
    await tester.tap(navText('设置'));
    await tester.pumpAndSettle();

    // 添加一个空目录行直接保存 → 校验失败提示
    await tester.tap(find.text('媒体目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('＋ 添加'));
    await tester.pumpAndSettle();
    expect(find.text('新目录：填写后保存'), findsOneWidget);
    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();
    expect(find.text('每个目录都需要名称和有效路径'), findsOneWidget);
    expect(find.text('设置已保存'), findsNothing);

    // 移除新增的空目录行
    await tester.tap(find.text('移除').last);
    await tester.pumpAndSettle();
    expect(find.text('每个目录都需要名称和有效路径'), findsOneWidget);

    // 清除已保存令牌（Bangumi 分区的第 1 个开关）
    await tester.tap(find.text('Bangumi 与网络'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ArchiveSwitch).at(0));
    await tester.pumpAndSettle();
    expect(find.text('开启后保存设置将删除文件里保存的令牌。'), findsOneWidget);
    await tester.tap(find.text('保存设置'));
    await tester.pumpAndSettle();
    final saved = File(home.paths.settingsFile).readAsStringSync();
    expect(saved, isNot(contains('secret-token-value')));
    expect(find.text('未配置'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('AI 页：未启用状态、提示、配置保存后生效', (tester) async {
    await pumpTestApp(tester, home);
    await tester.tap(navText('AI 扫描'));
    await tester.pumpAndSettle();

    expect(find.text('AI 扫描'), findsWidgets);
    expect(find.text('未启用'), findsWidgets);
    expect(
      find.text('现有规则扫描仍可使用。配置并启用 AI 后，可在这里运行辅助扫描。'),
      findsOneWidget,
    );
    expect(find.text('先在下方 AI 配置中填写密钥。'), findsOneWidget);
    expect(find.text('手动扫描'), findsOneWidget);
    expect(find.text('修正歧义分类'), findsOneWidget);
    expect(find.text('补全未匹配番剧'), findsOneWidget);
    expect(find.text('AI 配置'), findsOneWidget);
    expect(find.text('API 密钥'), findsOneWidget);
    expect(find.text('尚未配置密钥'), findsOneWidget);
    expect(find.text('保存 AI 配置'), findsOneWidget);

    // 开始按钮在未启用时禁用
    final startButton = tester.widget<ArchiveButton>(
      find.widgetWithText(ArchiveButton, '开始 AI 扫描'),
    );
    expect(startButton.onPressed, isNull);

    // 保存配置：写入启用 + 假密钥（不发起任何网络请求）
    await tester.enterText(
      find.widgetWithText(TextField, '填写你的 AI 服务 API 密钥'),
      'sk-test-fake-key',
    );
    await tester.tap(find.text('保存 AI 配置'));
    await tester.pumpAndSettle();

    expect(find.text('已保存，立即生效'), findsOneWidget);
    final saved = File(home.paths.aiConfigFile).readAsStringSync();
    expect(saved, contains('sk-test-fake-key'));
    expect(saved, contains('"enabled": true'));
    // 密钥不回显
    expect(find.text('密钥已保存'), findsOneWidget);
    expect(find.textContaining('sk-test-fake-key'), findsNothing);
    // 启用后开始按钮可用
    final enabledButton = tester.widget<ArchiveButton>(
      find.widgetWithText(ArchiveButton, '开始 AI 扫描'),
    );
    expect(enabledButton.onPressed, isNotNull);

    await disposeApp(tester);
  });
}
