import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anime_library/core/ui_prefs.dart';
import 'package:anime_library/services/device_controls.dart';
import 'package:anime_library/services/media/media_source.dart';
import 'package:anime_library/services/player/shader_assets.dart';
import 'package:anime_library/state/embedded_player_provider.dart';
import 'package:anime_library/state/media_source_provider.dart';
import 'package:anime_library/state/ui_prefs_provider.dart';
import 'package:anime_library/ui/shell/side_nav.dart';
import 'package:anime_library/ui/widgets/archive_controls.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/app_harness.dart';
import 'helpers/fake_player_engine.dart';

ShaderAssets _fakeShaderAssets(String dir) => ShaderAssets(
  dir: dir,
  loadAsset: (key) async {
    final bytes = Uint8List.fromList(utf8.encode('// $key'));
    return ByteData.sublistView(bytes);
  },
);

class _FakeRemoteSource implements MediaSource {
  _FakeRemoteSource({this.missing, this.subtitles = const []});

  final String? missing;
  final List<RemoteSubtitle> subtitles;
  final List<String> resolved = [];

  @override
  bool canOpen(String libraryPath) => missing == null;

  @override
  String? missingReason(String libraryPath) => missing;

  @override
  Future<ResolvedMedia> resolve(String libraryPath) async {
    resolved.add(libraryPath);
    return const ResolvedMedia(
      uri: 'http://dav.local/media/EP09.mp4',
      headers: {'Authorization': 'Basic dGVzdDp0ZXN0'},
      remote: true,
    );
  }

  @override
  Future<List<RemoteSubtitle>> discoverSubtitles(String libraryPath) async =>
      subtitles;
}

void main() {
  late TestHome home;
  late FakePlayerEngine engine;

  setUp(() {
    home = TestHome.create();
    home.seedStandard();
    engine = FakePlayerEngine();
  });

  tearDown(() async {
    await engine.dispose();
    await home.dispose();
  });

  List<Override> mobileOverrides() => [
    mobileUiProvider.overrideWithValue(true),
  ];

  List<Override> playerOverrides(
    MediaSource source, {
    FakeDeviceControls? deviceControls,
  }) => [
    mobileUiProvider.overrideWithValue(true),
    playerEngineProvider.overrideWithValue(engine),
    mediaSourceProvider.overrideWithValue(source),
    shaderAssetsProvider.overrideWithValue(
      _fakeShaderAssets(p.join(home.paths.dataDir, 'shaders')),
    ),
    playerProgressIntervalProvider.overrideWithValue(
      const Duration(minutes: 10),
    ),
    if (deviceControls != null)
      deviceControlsProvider.overrideWithValue(deviceControls),
  ];

  Future<void> openFrierenDetail(WidgetTester tester) async {
    final card = find.byKey(const ValueKey('card-frieren'));
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    await tester.tap(card);
    await tester.pumpAndSettle();
  }

  Future<void> showControlsIfHidden(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      final more = find.byTooltip('更多').last;
      if (more.hitTestable().evaluate().isNotEmpty) return;
      await tester.tapAt(const Offset(195, 300));
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump(const Duration(milliseconds: 220));
    }
  }

  Future<void> doubleTapAt(WidgetTester tester, Offset pos) async {
    await tester.tapAt(pos);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(pos);
    await tester.pump(const Duration(milliseconds: 380));
  }

  testWidgets('手机布局：底栏导航、无侧边栏、文库与详情页窄屏正常显示', (tester) async {
    final app = await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: mobileOverrides(),
    );
    expect(find.byType(SideNav), findsNothing);
    expect(find.text('番剧库'), findsWidgets);
    expect(find.text('AI 扫描'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-frieren')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await openFrierenDetail(tester);
    expect(find.text('番剧详情'), findsOneWidget);
    expect(find.text('葬送的芙莉莲'), findsWidgets);
    expect(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('返回列表'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    // 手机设置页隐藏桌面式大标题，分区标签全部平铺可见。
    expect(find.text('偏好设置'), findsNothing);
    expect(find.text('Preferences'), findsNothing);
    for (final label in [
      '播放与画质',
      'WebDAV 媒体源',
      '多端同步（S3）',
      'Bangumi 与网络',
      '外观',
      '关于与备份',
    ]) {
      final chip = find.text(label);
      expect(chip, findsOneWidget, reason: label);
      final rect = tester.getRect(chip);
      expect(rect.bottom, lessThan(844), reason: '$label 应位于屏幕内');
    }
    // 内容区不再被大标题挤压：首屏即可看到播放器设置卡片与 Anime4K 选项。
    final header = find.text('内嵌播放器与画质');
    expect(header, findsOneWidget);
    expect(tester.getRect(header).top, lessThan(420));
    expect(tester.takeException(), isNull);
    expect(app.container.read(uiPrefsProvider).playerMode.name, isNotEmpty);
    await disposeApp(tester);
  });

  testWidgets('手机设置：保存 WebDAV 配置与 S3 同步配置（窄屏无溢出）', (tester) async {
    final app = await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: mobileOverrides(),
    );
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('WebDAV 媒体源'));
    await tester.pumpAndSettle();
    expect(find.text('还没有保存 WebDAV 连接'), findsOneWidget);
    expect(find.byKey(const ValueKey('webdav-add')), findsOneWidget);

    Future<void> enterField(String key, String value) async {
      final field = find.byKey(ValueKey(key));
      expect(field, findsOneWidget);
      await tester.ensureVisible(field);
      await tester.pump();
      await tester.enterText(field, value);
      await tester.pump();
    }

    Future<void> openAddConnection() async {
      final add = find.byKey(const ValueKey('webdav-add'));
      await tester.ensureVisible(add);
      await tester.pumpAndSettle();
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('webdav-editor')), findsOneWidget);
    }

    Map<String, dynamic> readDav() =>
        jsonDecode(File(home.paths.webDavFile).readAsStringSync())
            as Map<String, dynamic>;

    // 1) 按「编辑连接」表单新增局域网连接：主机/IP、端口、路径、账号分开填写。
    await openAddConnection();
    for (final label in [
      '协议',
      '名称',
      '主机/IP 地址',
      '端口',
      '路径',
      '匿名/访客访问',
      '用户名',
      '密码',
      '使用 HTTPS（安全连接）',
      '测试连接',
      '取消',
      '保存',
    ]) {
      expect(find.text(label), findsOneWidget, reason: '缺少「$label」');
    }
    await enterField('webdav-field-name', 'openlist');
    await enterField('webdav-field-host', '192.168.1.10');
    await enterField('webdav-field-port', '5005');
    await enterField('webdav-field-path', '/dav/');
    await enterField('webdav-field-username', 'davuser');
    await enterField('webdav-field-password', 'davpass');
    // 密码默认隐藏，点眼睛图标显示。
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('webdav-field-password')),
          )
          .obscureText,
      isTrue,
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('webdav-password-eye')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('webdav-password-eye')));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('webdav-field-password')),
          )
          .obscureText,
      isFalse,
    );
    final saveButton = find.byKey(const ValueKey('webdav-save'));
    await tester.ensureVisible(saveButton);
    await tester.pumpAndSettle();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('webdav-editor')), findsNothing);
    var savedDav = readDav();
    expect(savedDav['version'], 2);
    expect(savedDav['baseUrl'], 'http://192.168.1.10:5005/dav/');
    expect(savedDav['username'], 'davuser');
    expect(savedDav['password'], 'davpass');
    expect(savedDav['allowSelfSigned'], isTrue);
    var conns = savedDav['connections'] as List;
    expect(conns, hasLength(1));
    expect((conns.single as Map)['name'], 'openlist');
    expect((conns.single as Map)['host'], '192.168.1.10');
    expect((conns.single as Map)['port'], 5005);
    expect((conns.single as Map)['path'], '/dav/');
    expect(savedDav['activeId'], (conns.single as Map)['id']);
    expect(app.container.read(webDavConfigProvider).isConfigured, isTrue);
    expect(find.text('openlist'), findsOneWidget);
    expect(find.text('当前'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 2) 再添加一条 HTTPS 匿名连接（例如外出网络 / 内网穿透地址）。
    await openAddConnection();
    await enterField('webdav-field-name', '外网');
    await enterField('webdav-field-host', '192.168.1.100');
    await enterField('webdav-field-port', '5244');
    await enterField('webdav-field-path', '/dav/115/');
    final anonSwitch = find.byKey(const ValueKey('webdav-switch-anonymous'));
    await tester.ensureVisible(anonSwitch);
    await tester.pump();
    await tester.tap(anonSwitch);
    await tester.pump();
    expect(find.byKey(const ValueKey('webdav-field-username')), findsNothing);
    expect(find.byKey(const ValueKey('webdav-field-password')), findsNothing);
    final httpsSwitch = find.byKey(const ValueKey('webdav-switch-https'));
    await tester.ensureVisible(httpsSwitch);
    await tester.pump();
    await tester.tap(httpsSwitch);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('webdav-switch-selfsigned')),
      findsOneWidget,
    );
    await tester.ensureVisible(saveButton);
    await tester.pumpAndSettle();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    savedDav = readDav();
    expect(savedDav['baseUrl'], 'https://192.168.1.100:5244/dav/115/');
    expect(savedDav['username'], '');
    expect(savedDav['password'], '');
    conns = savedDav['connections'] as List;
    expect(conns, hasLength(2));
    final secondId = savedDav['activeId'];
    expect(secondId, isNot((conns.first as Map)['id']));
    expect(
      app.container.read(webDavConfigProvider).baseUrl,
      'https://192.168.1.100:5244/dav/115/',
    );

    // 3) 换网：点一下列表里的「openlist」即可切回局域网连接。
    final lanTile = find.text('openlist');
    await tester.ensureVisible(lanTile);
    await tester.pumpAndSettle();
    await tester.tap(lanTile);
    await tester.pumpAndSettle();
    savedDav = readDav();
    expect(savedDav['baseUrl'], 'http://192.168.1.10:5005/dav/');
    expect(savedDav['username'], 'davuser');
    expect(savedDav['password'], 'davpass');
    expect(savedDav['activeId'], (conns.first as Map)['id']);
    expect(
      app.container.read(webDavConfigProvider).baseUrl,
      'http://192.168.1.10:5005/dav/',
    );
    expect(find.textContaining('已切换到「openlist」'), findsWidgets);

    // 4) 编辑当前连接：只改主机/端口/路径即可换到另一台地址。
    final editButton = find.byTooltip('编辑连接').first;
    await tester.ensureVisible(editButton);
    await tester.pumpAndSettle();
    await tester.tap(editButton);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('webdav-editor')), findsOneWidget);
    await enterField('webdav-field-host', '192.168.1.200');
    await enterField('webdav-field-port', '5288');
    await enterField('webdav-field-path', '/dav/115/动漫/');
    await enterField('webdav-field-virtualroot', 'Z:/动漫/');
    await tester.ensureVisible(saveButton);
    await tester.pumpAndSettle();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    savedDav = readDav();
    expect(savedDav['baseUrl'], 'http://192.168.1.200:5288/dav/115/动漫/');
    expect(savedDav['virtualRoot'], r'Z:\动漫');
    expect(
      ((savedDav['connections'] as List).cast<Map>()).firstWhere(
        (c) => c['id'] == savedDav['activeId'],
      )['virtualRoot'],
      r'Z:\动漫',
    );
    expect(app.container.read(webDavConfigProvider).virtualRoot, r'Z:\动漫');
    expect(savedDav['username'], 'davuser');
    expect(savedDav['password'], 'davpass');
    expect((savedDav['connections'] as List), hasLength(2));
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('多端同步（S3）'));
    await tester.pumpAndSettle();
    Future<void> fill(String hint, String value) async {
      final field = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == hint,
      );
      expect(field, findsOneWidget);
      await tester.ensureVisible(field);
      await tester.pump();
      await tester.enterText(field, value);
    }

    await fill('http://oss-cn-shanghai.aliyuncs.com/', 'http://127.0.0.1:9');
    await fill('cn-shanghai', 'cn-shanghai');
    await fill('存储桶名称', 'test-bucket');
    await fill('AccessKey ID', 'TESTKEY');
    await fill('AccessKey Secret', 'TESTSECRET');
    // Secret Key 默认隐藏显示。
    expect(
      find.byWidgetPredicate((w) => w is TextField && w.obscureText),
      findsOneWidget,
    );
    final secretField = find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.hintText == 'AccessKey Secret',
    );
    await tester.ensureVisible(secretField);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: secretField, matching: find.byType(IconButton)),
    );
    await tester.pump();
    expect(
      find.byWidgetPredicate((w) => w is TextField && w.obscureText),
      findsNothing,
    );

    // 关闭「启用 S3 同步」以免测试中触发真实网络定时器。
    final switches = find.byType(ArchiveSwitch);
    expect(switches, findsNWidgets(3));
    // 测试环境未注入 S3 编译期配置：默认未启用同步，避免触发真实网络定时器。
    expect(tester.widget<ArchiveSwitch>(switches.first).value, isFalse);
    await tester.ensureVisible(find.text('保存配置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存配置'));
    await tester.pump();

    final savedSync = jsonDecode(
      File(home.paths.syncFile).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(savedSync['endpoint'], 'http://127.0.0.1:9');
    expect(savedSync['region'], 'cn-shanghai');
    expect(savedSync['bucket'], 'test-bucket');
    expect(savedSync['prefix'], 'anime-library');
    expect(savedSync['accessKey'], 'TESTKEY');
    expect(savedSync['secretKey'], 'TESTSECRET');
    expect(savedSync['addressing'], 'virtual');
    expect(savedSync['tlsVerifySkip'], isTrue);
    expect(savedSync['timeoutSec'], 60);
    expect(savedSync['concurrency'], 8);
    expect(savedSync['enabled'], isFalse);
    expect(find.textContaining('已保存'), findsWidgets);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('手机播放器：竖屏控制栏、手势（双击/拖动/长按 3×）、更多面板与远程媒体', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final source = _FakeRemoteSource(
      subtitles: const [
        RemoteSubtitle(
          url: 'http://dav.local/media/EP09.ass',
          name: 'EP09.ass',
          rank: 0,
        ),
        RemoteSubtitle(
          url: 'http://dav.local/media/EP09.srt',
          name: 'EP09.srt',
          rank: 1,
        ),
      ],
    );
    final app = await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: playerOverrides(source),
    );
    await openFrierenDetail(tester);
    await tester.tap(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'));
    await tester.pumpAndSettle();

    // 远程媒体解析：URL、鉴权头与字幕（反向添加使最优字幕最后选中）。
    expect(source.resolved, isNotEmpty);
    expect(engine.opened.last, 'http://dav.local/media/EP09.mp4');
    expect(engine.openHeaders.last?['Authorization'], isNotNull);
    expect(engine.subtitleUrls, [
      'http://dav.local/media/EP09.srt',
      'http://dav.local/media/EP09.ass',
    ]);
    expect(
      engine.calls,
      contains('sub:EP09.ass:http://dav.local/media/EP09.ass'),
    );

    // 手机版控制栏：顶栏返回/更多，底栏选集/上一集/下一集/弹幕开关等，桌面端快速画质标签不显示。
    expect(find.byKey(const ValueKey('fake-video-surface')), findsOneWidget);
    expect(find.byTooltip('返回'), findsOneWidget);
    expect(find.byTooltip('更多'), findsNWidgets(2));
    expect(find.byTooltip('选集'), findsOneWidget);
    expect(find.byTooltip('上一集'), findsOneWidget);
    expect(find.byTooltip('下一集'), findsOneWidget);
    expect(find.byTooltip('静音'), findsOneWidget);
    expect(find.byTooltip('弹幕开关'), findsOneWidget);
    expect(find.text('画质 · 关闭'), findsNothing);
    expect(find.byKey(const ValueKey('player-op-skip')), findsOneWidget);

    engine.emitDuration(const Duration(minutes: 10));
    engine.emitPosition(const Duration(seconds: 100));
    await tester.pump();

    // 双击右侧 +10 秒、双击左侧 -10 秒。
    await doubleTapAt(tester, const Offset(340, 420));
    expect(engine.seeks.last, const Duration(seconds: 110));
    await doubleTapAt(tester, const Offset(45, 420));
    expect(engine.seeks.last, const Duration(seconds: 100));

    // 双击中间暂停/恢复。
    await doubleTapAt(tester, const Offset(195, 420));
    expect(app.container.read(embeddedPlayerProvider).playing, isFalse);
    await doubleTapAt(tester, const Offset(195, 420));
    expect(app.container.read(embeddedPlayerProvider).playing, isTrue);
    final seekCountBeforePan = engine.seeks.length;

    // 右半屏上/下拖动：音量。
    await tester.dragFrom(const Offset(300, 420), const Offset(0, -120));
    await tester.pump();
    expect(app.container.read(embeddedPlayerProvider).volume, 100);
    await tester.dragFrom(const Offset(300, 420), const Offset(0, 160));
    await tester.pump();
    final vol = app.container.read(embeddedPlayerProvider).volume;
    expect(vol, lessThan(95));
    expect(vol, greaterThan(60));
    expect(engine.volumes.last, vol);

    // 左半屏拖动：亮度 OSD（紧凑单行百分比），松手约 600ms 后自动消失。
    await tester.dragFrom(const Offset(80, 420), const Offset(0, 110));
    await tester.pump();
    var brightnessOsd = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('player-action-osd')),
    );
    expect(brightnessOsd.opacity, 1.0);
    final osdTexts = find.descendant(
      of: find.byKey(const ValueKey('player-action-osd')),
      matching: find.byType(Text),
    );
    expect(osdTexts, findsOneWidget);
    expect(tester.widget<Text>(osdTexts).data, matches(RegExp(r'^\d+%$')));
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    brightnessOsd = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('player-action-osd')),
    );
    expect(brightnessOsd.opacity, 0.0, reason: '拖动结束后提示应及时消失');
    // 拖回顶部恢复亮度。
    await tester.dragFrom(const Offset(80, 300), const Offset(0, -300));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();

    // 横向拖动：松开后才跳转，幅度约为 180 秒 × 屏宽比例。
    final posBefore = app.container.read(embeddedPlayerProvider).position;
    expect(engine.seeks.length, seekCountBeforePan, reason: '音量与亮度拖动不应触发 seek');
    await tester.dragFrom(const Offset(100, 420), const Offset(100, 0));
    await tester.pump();
    expect(engine.seeks.length, seekCountBeforePan + 1);
    final delta = engine.seeks.last.inMilliseconds - posBefore.inMilliseconds;
    expect(delta, greaterThan(33000));
    expect(delta, lessThan(48000));
    final seekOsdText = find.descendant(
      of: find.byKey(const ValueKey('player-action-osd')),
      matching: find.byType(Text),
    );
    expect(
      tester.widget<Text>(seekOsdText).data,
      matches(RegExp(r'^\+\d+ 秒 · \d+:\d{2}$')),
    );
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();

    // 长按：临时 3 倍速，松开恢复。
    final hold = await tester.startGesture(const Offset(120, 300));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 120));
    expect(app.container.read(embeddedPlayerProvider).rate, 3.0);
    expect(engine.rates.last, 3.0);
    await hold.up();
    await tester.pump();
    expect(app.container.read(embeddedPlayerProvider).rate, 1.0);
    expect(engine.rates.last, 1.0);

    // 顶栏跳 OP：从当前播放位置向后跳过默认 90 秒。
    await showControlsIfHidden(tester);
    final posBeforeOpSkip =
        app.container.read(embeddedPlayerProvider).position;
    await tester.tap(find.byKey(const ValueKey('player-op-skip')));
    await tester.pump();
    expect(
      engine.seeks.last,
      posBeforeOpSkip + const Duration(seconds: 90),
    );
    expect(find.text('跳过 OP · +90 秒'), findsOneWidget);

    // 更多面板：打开倍速弹窗并切换 1.5×。
    await showControlsIfHidden(tester);
    await tester.tap(find.byTooltip('更多').last);
    await tester.pumpAndSettle();
    expect(find.text('播放器功能'), findsOneWidget);
    for (final label in [
      '画质与超分',
      '播放倍速',
      '章节',
      '音轨与字幕',
      '字幕样式',
      '弹幕：关',
      '弹幕设置',
      '跳过 OP 设置',
      '截图',
      '选集',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await tester.tap(find.text('播放倍速'));
    await tester.pumpAndSettle();
    expect(find.text('1.5×'), findsOneWidget);
    await tester.tap(find.text('1.5×'));
    await tester.pumpAndSettle();
    expect(app.container.read(embeddedPlayerProvider).rate, 1.5);
    expect(engine.rates.last, 1.5);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 从更多面板切换弹幕开关。
    await showControlsIfHidden(tester);
    await tester.tap(find.byTooltip('更多').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('弹幕：关'));
    await tester.pump();
    expect(app.container.read(uiPrefsProvider).danmakuEnabled, isTrue);
    await showControlsIfHidden(tester);
    if (find.text('播放器功能').evaluate().isNotEmpty) {
      await tester.tapAt(const Offset(195, 80));
      await tester.pumpAndSettle();
    }

    // 横屏尺寸下布局不溢出。
    tester.view.physicalSize = const Size(800, 360);
    await tester.pumpAndSettle();
    expect(find.byTooltip('返回'), findsOneWidget);
    expect(find.byTooltip('下一集'), findsOneWidget);
    expect(find.byTooltip('更多'), findsNWidgets(2));
    expect(tester.takeException(), isNull);

    // 横屏下打开手势设置弹窗：紧凑对话框可滚动，不溢出。
    await showControlsIfHidden(tester);
    await tester.tap(find.byTooltip('更多').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('手势与控制'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('手势与控制'));
    await tester.pumpAndSettle();
    expect(find.text('双击快进秒数'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await disposeApp(tester);
  });

  testWidgets('手机播放：未配置 WebDAV 时提示原因且不调用引擎', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final source = _FakeRemoteSource(
      missing: '尚未配置 WebDAV 媒体源，请在「设置 → WebDAV 媒体源」填写局域网地址',
    );
    await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: playerOverrides(source),
    );
    await openFrierenDetail(tester);
    await tester.tap(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('尚未配置 WebDAV 媒体源'), findsOneWidget);
    expect(engine.opened, isEmpty);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('手机 AI 扫描页：状态卡片窄屏自适应，无溢出', (tester) async {
    final app = await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: mobileOverrides(),
    );
    await tester.tap(find.text('AI 扫描'));
    await tester.pumpAndSettle();
    expect(find.text('手动扫描'), findsOneWidget);
    expect(find.text('今日用量'), findsOneWidget);
    expect(find.textContaining('今日请求 0 次'), findsOneWidget);
    expect(find.byTooltip('刷新 AI 状态'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 滚动到配置区域：服务地址/模型窄屏纵向排列，仍无溢出。
    await tester.dragFrom(const Offset(195, 420), const Offset(0, -650));
    await tester.pumpAndSettle();
    expect(find.text('服务地址'), findsOneWidget);
    await tester.dragFrom(const Offset(195, 420), const Offset(0, -650));
    await tester.pumpAndSettle();
    expect(find.text('保存 AI 配置'), findsOneWidget);
    expect(app.container, isNotNull);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('手机播放器：连点累加快进、长按拖动调速与手势设置', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final source = _FakeRemoteSource();
    final app = await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: playerOverrides(source),
    );
    await openFrierenDetail(tester);
    await tester.tap(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'));
    await tester.pumpAndSettle();
    engine.emitDuration(const Duration(minutes: 10));
    engine.emitPosition(const Duration(seconds: 100));
    await tester.pump();

    // 右侧快速连点 3 下：+10 秒 → 累计 +20 秒，圆标显示累计秒数。
    await tester.tapAt(const Offset(340, 420));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(const Offset(340, 420));
    await tester.pump(const Duration(milliseconds: 50));
    expect(engine.seeks.last, const Duration(seconds: 110));
    expect(find.text('+10'), findsOneWidget);
    await tester.tapAt(const Offset(340, 420));
    await tester.pump();
    expect(engine.seeks.last, const Duration(seconds: 120));
    expect(find.text('+20'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.byKey(const ValueKey('player-seek-ripple')), findsNothing);

    // 长按后上拖：3× → 4×，松手恢复。
    final hold = await tester.startGesture(const Offset(120, 300));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 120));
    expect(app.container.read(embeddedPlayerProvider).rate, 3.0);
    await hold.moveBy(const Offset(0, -80));
    await tester.pump(const Duration(milliseconds: 80));
    expect(app.container.read(embeddedPlayerProvider).rate, 4.0);
    expect(engine.rates.last, 4.0);
    await hold.up();
    await tester.pump();
    expect(app.container.read(embeddedPlayerProvider).rate, 1.0);

    // 手势设置：双击 15 秒、交换音量/亮度、关闭长按变速。
    await showControlsIfHidden(tester);
    await tester.tap(find.byTooltip('更多').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('手势与控制'));
    await tester.pumpAndSettle();
    expect(find.text('双击快进秒数'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('gesture-seek-15')));
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('gesture-switch-swap')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('gesture-switch-swap')));
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('gesture-switch-hold')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('gesture-switch-hold')));
    await tester.pump();
    expect(app.container.read(uiPrefsProvider).doubleTapSeekSeconds, 15);
    expect(
      app.container.read(uiPrefsProvider).gestureSwapVolumeBrightness,
      isTrue,
    );
    expect(app.container.read(uiPrefsProvider).gestureLongPressSpeed, isFalse);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    // 新的双击秒数生效：右侧双击 +15 秒。
    engine.emitPosition(const Duration(seconds: 100));
    await tester.pump(const Duration(milliseconds: 50));
    await doubleTapAt(tester, const Offset(340, 420));
    expect(engine.seeks.last, const Duration(seconds: 115));
    await tester.pump(const Duration(milliseconds: 800));

    // 交换后左半屏变成音量手势。
    final volBefore = app.container.read(embeddedPlayerProvider).volume;
    await tester.dragFrom(const Offset(80, 420), const Offset(0, 120));
    await tester.pump();
    expect(
      app.container.read(embeddedPlayerProvider).volume,
      lessThan(volBefore),
    );

    // 关闭长按变速后长按不再改变倍速。
    final ratesBefore = engine.rates.length;
    final hold2 = await tester.startGesture(const Offset(160, 300));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 120));
    expect(engine.rates.length, ratesBefore);
    await hold2.up();
    await tester.pump();
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('手机播放器：锁定防误触、A-B 循环与定时关闭', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final source = _FakeRemoteSource();
    final app = await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: playerOverrides(source),
    );
    await openFrierenDetail(tester);
    await tester.tap(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'));
    await tester.pumpAndSettle();
    engine.emitDuration(const Duration(minutes: 10));
    engine.emitPosition(const Duration(seconds: 100));
    await tester.pump();

    // 锁定控件：双击/拖动/长按全部失效，只能滑动解锁。
    await showControlsIfHidden(tester);
    await tester.tap(find.byTooltip('锁定控件'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const ValueKey('player-lock-slider')), findsOneWidget);
    expect(find.byTooltip('更多').last.hitTestable(), findsNothing);
    final seeksBefore = engine.seeks.length;
    final volumesBefore = engine.volumes.length;
    await doubleTapAt(tester, const Offset(340, 420));
    await tester.dragFrom(const Offset(300, 420), const Offset(0, 140));
    await tester.pump();
    expect(engine.seeks.length, seeksBefore);
    expect(engine.volumes.length, volumesBefore);
    expect(app.container.read(embeddedPlayerProvider).rate, 1.0);
    final hold = await tester.startGesture(const Offset(160, 300));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 120));
    expect(app.container.read(embeddedPlayerProvider).rate, 1.0);
    await hold.up();
    await tester.pump();

    final knob = find.byKey(const ValueKey('player-lock-knob'));
    await tester.dragFrom(tester.getCenter(knob), const Offset(170, 0));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const ValueKey('player-lock-slider')), findsNothing);
    expect(find.byTooltip('更多').last.hitTestable(), findsOneWidget);

    // A-B 循环：100 秒设 A，130 秒设 B，越过 B 自动回到 A。
    engine.emitPosition(const Duration(seconds: 100));
    await tester.pump(const Duration(milliseconds: 50));
    await showControlsIfHidden(tester);
    await tester.tap(find.byTooltip('更多').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('A-B 循环'));
    await tester.pumpAndSettle();
    engine.emitPosition(const Duration(seconds: 130));
    await tester.pump(const Duration(milliseconds: 50));
    await showControlsIfHidden(tester);
    await tester.tap(find.byTooltip('更多').last);
    await tester.pumpAndSettle();
    expect(find.text('A-B 设 B 点'), findsOneWidget);
    await tester.tap(find.text('A-B 设 B 点'));
    await tester.pumpAndSettle();
    engine.emitPosition(const Duration(seconds: 135));
    await tester.pump(const Duration(milliseconds: 50));
    expect(engine.seeks.last, const Duration(seconds: 100));
    await tester.pump(const Duration(milliseconds: 800));
    await showControlsIfHidden(tester);
    await tester.tap(find.byTooltip('更多').last);
    await tester.pumpAndSettle();
    expect(find.text('A-B 循环中'), findsOneWidget);
    await tester.tap(find.text('A-B 循环中'));
    await tester.pumpAndSettle();
    final seeksAfterLoop = engine.seeks.length;
    engine.emitPosition(const Duration(seconds: 140));
    await tester.pump(const Duration(milliseconds: 50));
    expect(engine.seeks.length, seeksAfterLoop);

    // 定时关闭：15 分钟后自动暂停。
    await showControlsIfHidden(tester);
    await tester.tap(find.byTooltip('更多').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('定时关闭'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sleep-15')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sleep-15')));
    await tester.pumpAndSettle();
    expect(app.container.read(embeddedPlayerProvider).playing, isTrue);
    await tester.pump(const Duration(minutes: 15));
    await tester.pump();
    expect(app.container.read(embeddedPlayerProvider).playing, isFalse);
    expect(engine.calls.contains('pause'), isTrue);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('手机播放器：原生窗口亮度与系统媒体音量', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final controls = FakeDeviceControls(brightness: 0.6, volume: 70);
    final source = _FakeRemoteSource();
    final app = await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: playerOverrides(source, deviceControls: controls),
    );
    await openFrierenDetail(tester);
    await tester.tap(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'));
    await tester.pumpAndSettle();
    engine.emitDuration(const Duration(minutes: 10));
    engine.emitPosition(const Duration(seconds: 100));
    await tester.pump();

    // 打开时读取系统媒体音量：状态同步为系统音量，播放器内核固定满音量。
    expect(app.container.read(embeddedPlayerProvider).volume, 70);
    expect(engine.volumes.last, 100);

    // 右半屏下滑：调用系统媒体音量（显示系统音量条），不叠加自定义 OSD。
    await tester.dragFrom(const Offset(300, 420), const Offset(0, 120));
    await tester.pump();
    expect(controls.volumeSets, isNotEmpty);
    expect(controls.volumeSets.last.percent, closeTo(58, 3));
    expect(controls.volumeSets.last.showUi, isTrue);
    expect(
      app.container.read(embeddedPlayerProvider).volume,
      controls.volumeSets.last.percent,
    );
    expect(engine.volumes.last, 100);
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.byKey(const ValueKey('player-action-osd')),
          )
          .opacity,
      0.0,
      reason: '系统音量条由 Android 显示，不再显示自定义音量提示',
    );

    // 左半屏下滑：写入原生窗口亮度，不使用软件黑色遮罩。
    await tester.dragFrom(const Offset(80, 420), const Offset(0, 120));
    await tester.pump();
    expect(controls.brightnessSets, isNotEmpty);
    expect(controls.brightnessSets.last, closeTo(0.46, 0.04));
    expect(
      find.byKey(const ValueKey('player-software-brightness')),
      findsNothing,
    );
    var osd = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('player-action-osd')),
    );
    expect(osd.opacity, 1.0);
    final osdText = find.descendant(
      of: find.byKey(const ValueKey('player-action-osd')),
      matching: find.byType(Text),
    );
    expect(tester.widget<Text>(osdText).data, matches(RegExp(r'^\d+%$')));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    osd = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('player-action-osd')),
    );
    expect(osd.opacity, 0.0);

    // 继续下滑可以拉到 0%（不再被 15% 下限截断）。
    await tester.dragFrom(const Offset(80, 200), const Offset(0, 500));
    await tester.pump();
    expect(controls.brightnessSets.last, 0.0);
    expect(tester.widget<Text>(osdText).data, '0%');
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // 退出播放页恢复系统亮度。
    await disposeApp(tester);
    expect(controls.resetCalls, greaterThanOrEqualTo(1));
  });

  testWidgets('手机播放器：选集自动定位当前播放集，点空白处关闭', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final source = _FakeRemoteSource();
    final app = await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: playerOverrides(source),
    );
    await openFrierenDetail(tester);
    await tester.tap(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'));
    await tester.pumpAndSettle();
    engine.emitDuration(const Duration(minutes: 24));
    engine.emitPosition(const Duration(seconds: 100));
    await tester.pump();

    tester.view.physicalSize = const Size(800, 360);
    await tester.pumpAndSettle();
    if (find.byTooltip('选集').hitTestable().evaluate().isEmpty) {
      await tester.tapAt(const Offset(400, 60));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 220));
    }
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    expect(find.text('选集'), findsOneWidget);

    final list = find.byKey(const ValueKey('player-drawer-list'));
    expect(list, findsOneWidget);
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: list, matching: find.byType(Scrollable)).first,
    );
    expect(scrollable.position.pixels, greaterThan(0));
    expect(find.text('EP09.mp4').hitTestable(), findsOneWidget);
    expect(find.text('EP01.mp4').hitTestable(), findsNothing);

    await tester.tapAt(const Offset(100, 180));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('player-drawer-barrier')), findsNothing);
    expect(find.text('选集'), findsNothing);
    expect(app.container.read(embeddedPlayerProvider).active, isTrue);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('手机播放器：手势逐项关闭、双指缩放与关闭手势提示', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final controls = FakeDeviceControls(brightness: 0.6, volume: 70);
    final source = _FakeRemoteSource();
    final app = await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: playerOverrides(source, deviceControls: controls),
    );
    await openFrierenDetail(tester);
    await tester.tap(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'));
    await tester.pumpAndSettle();
    engine.emitDuration(const Duration(minutes: 10));
    engine.emitPosition(const Duration(seconds: 100));
    await tester.pump();
    final prefs = app.container.read(uiPrefsProvider.notifier);
    final notifier = app.container.read(embeddedPlayerProvider.notifier);

    // 仅关闭「左右双击跳转」时，双击暂停/继续扩展到整个画面（左右两侧同样生效）。
    prefs.setPlayerGestures(gestureDoubleTapSeek: false);
    await tester.pump();
    final seeksSide = engine.seeks.length;
    final pausesSide = engine.calls.where((c) => c == 'pause').length;
    expect(app.container.read(embeddedPlayerProvider).playing, isTrue);
    await doubleTapAt(tester, const Offset(340, 420));
    expect(app.container.read(embeddedPlayerProvider).playing, isFalse);
    expect(engine.seeks.length, seeksSide);
    expect(engine.calls.where((c) => c == 'pause').length, pausesSide + 1);
    expect(find.byKey(const ValueKey('player-seek-ripple')), findsNothing);
    await doubleTapAt(tester, const Offset(45, 420));
    expect(app.container.read(embeddedPlayerProvider).playing, isTrue);
    expect(engine.seeks.length, seeksSide);
    expect(find.byKey(const ValueKey('player-seek-ripple')), findsNothing);
    expect(tester.takeException(), isNull);

    // 关闭双击快进与双击暂停：双击不再跳转/暂停。
    prefs.setPlayerGestures(
      gestureDoubleTapSeek: false,
      gestureDoubleTapPlay: false,
    );
    await tester.pump();
    final seeksBefore = engine.seeks.length;
    final pausesBefore = engine.calls.where((c) => c == 'pause').length;
    await doubleTapAt(tester, const Offset(340, 420));
    expect(engine.seeks.length, seeksBefore);
    expect(app.container.read(embeddedPlayerProvider).playing, isTrue);
    expect(find.byKey(const ValueKey('player-seek-ripple')), findsNothing);
    await doubleTapAt(tester, const Offset(195, 420));
    expect(app.container.read(embeddedPlayerProvider).playing, isTrue);
    expect(engine.calls.where((c) => c == 'pause').length, pausesBefore);

    // 关闭横滑进度、亮度、音量与双指缩放：对应手势均不触发。
    prefs.setPlayerGestures(
      gestureSwipeSeek: false,
      gestureBrightness: false,
      gestureVolume: false,
      gesturePinchZoom: false,
    );
    await tester.pump();
    final volSets = controls.volumeSets.length;
    final brightSets = controls.brightnessSets.length;
    final engineVols = engine.volumes.length;
    final volumeBefore = app.container.read(embeddedPlayerProvider).volume;
    await tester.dragFrom(const Offset(100, 420), const Offset(120, 0));
    await tester.pump();
    expect(engine.seeks.length, seeksBefore);
    await tester.dragFrom(const Offset(300, 420), const Offset(0, 120));
    await tester.pump();
    expect(controls.volumeSets.length, volSets);
    expect(engine.volumes.length, engineVols);
    await tester.dragFrom(const Offset(80, 420), const Offset(0, 120));
    await tester.pump();
    expect(controls.brightnessSets.length, brightSets);
    expect(
      find.byKey(const ValueKey('player-software-brightness')),
      findsNothing,
    );
    expect(app.container.read(embeddedPlayerProvider).volume, volumeBefore);

    // 双指缩放开/关：开启时放大并以百分比提示，关闭后不再缩放。
    prefs.setPlayerGestures(gesturePinchZoom: true, showGestureFeedback: true);
    await tester.pump();
    final first = await tester.startGesture(
      const Offset(140, 420),
      pointer: 11,
    );
    final second = await tester.startGesture(
      const Offset(240, 420),
      pointer: 12,
    );
    await tester.pump(const Duration(milliseconds: 30));
    await first.moveBy(const Offset(-45, 0));
    await second.moveBy(const Offset(45, 0));
    await tester.pump(const Duration(milliseconds: 30));
    expect(
      app.container.read(embeddedPlayerProvider).videoZoom,
      greaterThan(1.1),
    );
    expect(double.parse(engine.properties['video-zoom']!), greaterThan(0.1));
    final zoomOsd = find.descendant(
      of: find.byKey(const ValueKey('player-action-osd')),
      matching: find.byType(Text),
    );
    expect(tester.widget<Text>(zoomOsd).data, matches(RegExp(r'^\d+%$')));
    await first.up();
    await second.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.byKey(const ValueKey('player-action-osd')),
          )
          .opacity,
      0.0,
    );
    expect(tester.takeException(), isNull);

    await notifier.resetVideoZoom();
    prefs.setPlayerGestures(gesturePinchZoom: false);
    await tester.pump();
    final pinchA = await tester.startGesture(
      const Offset(140, 420),
      pointer: 13,
    );
    final pinchB = await tester.startGesture(
      const Offset(240, 420),
      pointer: 14,
    );
    await tester.pump(const Duration(milliseconds: 30));
    await pinchA.moveBy(const Offset(-45, 0));
    await pinchB.moveBy(const Offset(45, 0));
    await tester.pump(const Duration(milliseconds: 30));
    expect(app.container.read(embeddedPlayerProvider).videoZoom, 1.0);
    expect(engine.properties['video-zoom'], '0.0000');
    await pinchA.up();
    await pinchB.up();
    await tester.pump();

    // 关闭手势提示：跳转与横滑仍生效，但不再显示边缘提示与进度 OSD。
    prefs.setPlayerGestures(
      showGestureFeedback: false,
      gestureDoubleTapSeek: true,
      gestureSwipeSeek: true,
    );
    await tester.pump();
    engine.emitPosition(const Duration(seconds: 100));
    await tester.pump(const Duration(milliseconds: 30));
    final seeksQuiet = engine.seeks.length;
    await doubleTapAt(tester, const Offset(340, 420));
    expect(engine.seeks.last, const Duration(seconds: 110));
    expect(engine.seeks.length, greaterThan(seeksQuiet));
    expect(find.byKey(const ValueKey('player-seek-ripple')), findsNothing);
    await tester.dragFrom(const Offset(100, 420), const Offset(100, 0));
    await tester.pump();
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.byKey(const ValueKey('player-action-osd')),
          )
          .opacity,
      0.0,
    );
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('手机播放器：底栏按钮自定义、画面比例/缩放与循环随机', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final source = _FakeRemoteSource();
    final app = await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: playerOverrides(source),
    );
    await openFrierenDetail(tester);
    await tester.tap(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'));
    await tester.pumpAndSettle();
    engine.emitDuration(const Duration(minutes: 10));
    engine.emitPosition(const Duration(seconds: 100));
    await tester.pump();
    Future<void> openMore() async {
      await showControlsIfHidden(tester);
      await tester.tap(find.byTooltip('更多').last);
      await tester.pumpAndSettle();
    }

    Future<void> tapMoreTile(String label) async {
      final tile = find.text(label);
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }

    Future<void> tapChip(Key key) async {
      final chip = find.byKey(key);
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pumpAndSettle();
    }

    // 更多面板已对齐 NeoPlayer 常用功能。
    await openMore();
    for (final label in ['手势与控制', '画面比例', '画面缩放', '屏幕方向', '循环与随机', '播放器按钮']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await tapMoreTile('播放器按钮');
    expect(
      find.byKey(const ValueKey('player-button-chip-mute')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('player-button-chip-more')),
      findsOneWidget,
    );
    await tapChip(const ValueKey('player-button-chip-mute'));
    await tapChip(const ValueKey('player-button-chip-lock'));
    await tapChip(const ValueKey('player-button-chip-speed'));
    await tapChip(const ValueKey('player-button-chip-aspect'));
    await tapChip(const ValueKey('player-button-chip-repeat'));
    // 「更多」固定保留，点击不会关闭。
    await tapChip(const ValueKey('player-button-chip-more'));
    final custom = app.container.read(uiPrefsProvider);
    expect(custom.mobilePlayerButtons, contains('more'));
    expect(custom.mobilePlayerButtons, contains('speed'));
    expect(custom.mobilePlayerButtons, contains('aspect'));
    expect(custom.mobilePlayerButtons, contains('repeat'));
    expect(custom.mobilePlayerButtons, isNot(contains('mute')));
    expect(custom.mobilePlayerButtons, isNot(contains('lock')));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    // 底栏按自定义显示。
    expect(find.byTooltip('静音'), findsNothing);
    expect(find.byTooltip('锁定控件'), findsNothing);
    expect(find.byTooltip('倍速'), findsOneWidget);
    expect(find.byTooltip('画面比例'), findsOneWidget);
    expect(find.byTooltip('循环模式'), findsOneWidget);
    expect(find.byTooltip('更多'), findsNWidgets(2));

    // 自定义的倍速按钮打开扩展倍速档（0.25–4×）。
    await tester.tap(find.byTooltip('倍速'));
    await tester.pumpAndSettle();
    expect(find.text('2.5×'), findsOneWidget);
    await tester.tap(find.text('2.5×'));
    await tester.pumpAndSettle();
    expect(app.container.read(embeddedPlayerProvider).rate, 2.5);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    // 画面比例按钮循环切换：适应 → 拉伸 → 裁剪填充 → 适应。
    await tester.tap(find.byTooltip('画面比例'));
    await tester.pumpAndSettle();
    expect(
      app.container.read(uiPrefsProvider).playerAspect,
      PlayerVideoAspect.stretch,
    );
    expect(engine.properties['keepaspect'], 'no');
    await tester.tap(find.byTooltip('画面比例'));
    await tester.pumpAndSettle();
    expect(
      app.container.read(uiPrefsProvider).playerAspect,
      PlayerVideoAspect.crop,
    );
    expect(engine.properties['panscan'], '1.0');
    expect(engine.properties['keepaspect'], 'yes');
    await tester.tap(find.byTooltip('画面比例'));
    await tester.pumpAndSettle();
    expect(
      app.container.read(uiPrefsProvider).playerAspect,
      PlayerVideoAspect.fit,
    );
    expect(engine.properties['panscan'], '0');

    // 循环按钮循环切换：不循环 → 列表循环 → 单集循环 → 不循环。
    await tester.tap(find.byTooltip('循环模式'));
    await tester.pumpAndSettle();
    expect(
      app.container.read(uiPrefsProvider).playerRepeatMode,
      PlayerRepeatMode.all,
    );
    await tester.tap(find.byTooltip('循环模式'));
    await tester.pumpAndSettle();
    expect(
      app.container.read(uiPrefsProvider).playerRepeatMode,
      PlayerRepeatMode.one,
    );
    await tester.tap(find.byTooltip('循环模式'));
    await tester.pumpAndSettle();
    expect(
      app.container.read(uiPrefsProvider).playerRepeatMode,
      PlayerRepeatMode.off,
    );

    // 画面比例弹窗：选择 4:3 写入 mpv 属性。
    await openMore();
    await tapMoreTile('画面比例');
    await tapChip(const ValueKey('aspect-4:3'));
    expect(
      app.container.read(uiPrefsProvider).playerAspect,
      PlayerVideoAspect.r4x3,
    );
    expect(engine.properties['video-aspect-override'], '4:3');
    await tapChip(const ValueKey('aspect-fit'));
    expect(engine.properties['video-aspect-override'], '-1');
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    // 画面缩放弹窗与重置。
    await openMore();
    await tapMoreTile('画面缩放');
    await tapChip(const ValueKey('zoom-150'));
    expect(
      app.container.read(embeddedPlayerProvider).videoZoom,
      closeTo(1.5, 0.001),
    );
    expect(engine.properties['video-zoom'], '0.5850');
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    expect(app.container.read(embeddedPlayerProvider).videoZoom, 1.0);
    expect(engine.properties['video-zoom'], '0.0000');
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    // 屏幕方向弹窗。
    await openMore();
    await tapMoreTile('屏幕方向');
    await tapChip(const ValueKey('orientation-portrait'));
    expect(
      app.container.read(uiPrefsProvider).playerOrientation,
      PlayerOrientationMode.portrait,
    );
    await tapChip(const ValueKey('orientation-landscape'));
    expect(
      app.container.read(uiPrefsProvider).playerOrientation,
      PlayerOrientationMode.landscape,
    );
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    // 循环与随机弹窗。
    await openMore();
    await tapMoreTile('循环与随机');
    await tapChip(const ValueKey('repeat-one'));
    expect(
      app.container.read(uiPrefsProvider).playerRepeatMode,
      PlayerRepeatMode.one,
    );
    await tapChip(const ValueKey('repeat-shuffle-switch'));
    expect(app.container.read(uiPrefsProvider).playerShuffle, isTrue);
    await tapChip(const ValueKey('repeat-off'));
    expect(
      app.container.read(uiPrefsProvider).playerRepeatMode,
      PlayerRepeatMode.off,
    );
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('手机横屏设置页：侧栏布局与内容可见、无溢出', (tester) async {
    await pumpTestApp(
      tester,
      home,
      surface: const Size(800, 360),
      overrides: mobileOverrides(),
    );
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('偏好设置'), findsOneWidget);
    expect(find.text('Preferences'), findsNothing);
    final header = find.text('内嵌播放器与画质');
    expect(header, findsOneWidget);
    expect(tester.getRect(header).top, lessThan(360));
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('WebDAV 媒体源'));
    await tester.pumpAndSettle();
    expect(find.text('还没有保存 WebDAV 连接'), findsOneWidget);
    await tester.tap(find.text('播放与画质'));
    await tester.pumpAndSettle();
    expect(find.text('内嵌播放器与画质'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('手机播放器：控制栏/状态栏加深对比度，进度滑块更粗更易操作', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final source = _FakeRemoteSource();
    await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: playerOverrides(source),
    );
    await openFrierenDetail(tester);
    await tester.tap(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'));
    await tester.pumpAndSettle();
    engine.emitDuration(const Duration(minutes: 10));
    engine.emitPosition(const Duration(seconds: 100));
    await tester.pump();

    // 参考 NeoPlayer：控制层显示时上下边缘叠加较深的黑色渐变遮罩。
    final scrim = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('player-control-scrim')),
    );
    final scrimGradient =
        (scrim.decoration as BoxDecoration).gradient! as LinearGradient;
    expect(scrimGradient.colors.first.a, greaterThanOrEqualTo(0.70));
    expect(scrimGradient.colors[1].a, 0.0);
    expect(scrimGradient.colors.last.a, greaterThanOrEqualTo(0.75));

    // 顶栏与底栏自身也保持足够深的底色，白色标题与时间更清晰。
    final topBar = tester.widget<Container>(
      find.byKey(const ValueKey('player-mobile-top-bar')),
    );
    final topGradient =
        (topBar.decoration as BoxDecoration).gradient! as LinearGradient;
    expect(topGradient.colors.first.a, greaterThanOrEqualTo(0.60));
    final bottomBar = tester.widget<Container>(
      find.byKey(const ValueKey('player-mobile-bottom-bar')),
    );
    final bottomGradient =
        (bottomBar.decoration as BoxDecoration).gradient! as LinearGradient;
    expect(bottomGradient.colors.first.a, greaterThanOrEqualTo(0.70));

    // 手机底部进度滑块：更高的触控区域、更粗的轨道与更大的滑块。
    final slider = find.byKey(const ValueKey('player-mobile-progress-slider'));
    expect(tester.getSize(slider).height, greaterThanOrEqualTo(44));
    final sliderTheme = tester
        .widget<SliderTheme>(
          find.ancestor(of: slider, matching: find.byType(SliderTheme)).first,
        )
        .data;
    expect(sliderTheme.trackHeight, greaterThanOrEqualTo(7));
    expect(
      (sliderTheme.thumbShape! as RoundSliderThumbShape).enabledThumbRadius,
      greaterThanOrEqualTo(9),
    );
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('手机弹幕设置：每行间距、预设与加减步进按钮', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final source = _FakeRemoteSource();
    final app = await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: playerOverrides(source),
    );
    await openFrierenDetail(tester);
    await tester.tap(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多').last);
    await tester.pumpAndSettle();
    final tile = find.text('弹幕设置');
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();

    final lineHeight = find.byKey(const ValueKey('danmaku-line-height'));
    await tester.ensureVisible(lineHeight);
    await tester.pumpAndSettle();
    expect(find.text('每行间距'), findsOneWidget);
    final theme = tester
        .widget<SliderTheme>(
          find
              .ancestor(of: lineHeight, matching: find.byType(SliderTheme))
              .first,
        )
        .data;
    expect(theme.trackHeight, greaterThanOrEqualTo(8));
    expect(
      (theme.thumbShape! as RoundSliderThumbShape).enabledThumbRadius,
      greaterThanOrEqualTo(9),
    );
    expect(tester.widget<Slider>(lineHeight).value, closeTo(1.5, 0.001));

    // 手机宽度下每个设置条两侧都有 ± 步进按钮，便于精细调节。
    expect(find.byTooltip('增大每行间距'), findsOneWidget);
    expect(find.byTooltip('减小每行间距'), findsOneWidget);
    await tester.tap(find.byTooltip('增大每行间距'));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(lineHeight).value, closeTo(1.6, 0.001));
    await tester.tap(find.byTooltip('减小每行间距'));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(lineHeight).value, closeTo(1.5, 0.001));

    final preset = find.byKey(const ValueKey('danmaku-line-preset-22'));
    await tester.ensureVisible(preset);
    await tester.pumpAndSettle();
    await tester.tap(preset);
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(lineHeight).value, closeTo(2.2, 0.001));

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(
      app.container.read(uiPrefsProvider).danmakuLineHeight,
      closeTo(2.2, 0.001),
    );
    expect(find.text('弹幕设置'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('手机详情页：窄屏不再挤压标签/按钮，徽章去重且剧集行更宽松', (tester) async {
    await pumpTestApp(
      tester,
      home,
      surface: const Size(390, 844),
      overrides: mobileOverrides(),
    );
    await openFrierenDetail(tester);

    // 手机海报按竖屏窄版展示，Bangumi 状态与月份只出现一次。
    expect(
      tester.getSize(find.byKey(const ValueKey('detail-poster'))).width,
      108,
    );
    expect(find.text('Bangumi：在看'), findsOneWidget);
    expect(find.textContaining('年'), findsNothing);

    // 主操作占满整行，与「更多」并排而不是被挤在封面右侧的窄列里。
    final primary = find.widgetWithText(ArchiveButton, '继续观看 第 9 集');
    final primaryRect = tester.getRect(primary);
    final moreRect = tester.getRect(find.text('更多'));
    expect(primaryRect.width, greaterThan(240));
    expect((primaryRect.center.dy - moreRect.center.dy).abs(), lessThan(4));
    expect(primaryRect.right, lessThan(moreRect.left));

    // 标签整行换行到海报下方，从页面左边距开始。
    final tagRect = tester.getRect(find.text('奇幻'));
    final posterRect = tester.getRect(
      find.byKey(const ValueKey('detail-poster')),
    );
    expect(tagRect.top, greaterThan(posterRect.bottom));
    expect(tagRect.left, lessThan(28));

    // 剧集行：标题与播放按钮同一行；格式/分类/状态位于第二行，标题获得更多宽度。
    final firstTitle = tester.getRect(find.text('EP01.mp4'));
    final firstPlay = tester.getRect(
      find.widgetWithText(ArchiveButton, '播放').first,
    );
    final firstClassify = tester.getRect(
      find.byTooltip('修改分类 / AI 重新判断').first,
    );
    expect((firstTitle.center.dy - firstPlay.center.dy).abs(), lessThan(4));
    expect(firstTitle.width, greaterThan(120));
    expect(firstPlay.left, greaterThan(firstTitle.right));
    expect(firstClassify.center.dy, greaterThan(firstPlay.center.dy + 12));
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('手机横屏详情：保留宽屏头部并适配较矮高度', (tester) async {
    await pumpTestApp(
      tester,
      home,
      surface: const Size(844, 390),
      overrides: mobileOverrides(),
    );
    // 手机横屏仍使用底部导航，文库页头部横向展开。
    expect(find.byType(SideNav), findsNothing);
    expect(find.byType(CustomScrollView), findsOneWidget);
    final libScroll = find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('card-frieren')),
      300,
      scrollable: libScroll,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('card-frieren')));
    await tester.pumpAndSettle();
    expect(find.text('番剧详情'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('detail-poster'))).width,
      136,
    );
    final primary = find.widgetWithText(ArchiveButton, '继续观看 第 9 集');
    final moreRect = tester.getRect(find.text('更多'));
    expect(
      (tester.getRect(primary).center.dy - moreRect.center.dy).abs(),
      lessThan(4),
    );
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('安卓平板横屏：侧边导航、多列封面、两列剧集与双栏设置', (tester) async {
    await pumpTestApp(
      tester,
      home,
      surface: const Size(1280, 800),
      overrides: mobileOverrides(),
    );
    expect(find.byType(SideNav), findsOneWidget);
    expect(find.byKey(const ValueKey('card-frieren')), findsOneWidget);

    // 平板文库使用侧栏后的内容宽度，4 部测试番剧排成一行多列。
    final centers = [
      for (final id in ['frieren', 'attack', 'unknown', 'newshow'])
        tester.getCenter(find.byKey(ValueKey('card-$id'))),
    ];
    expect(centers.map((c) => c.dy).toSet().length, 1);
    expect(centers.map((c) => c.dx).toSet().length, 4);

    // 宽屏详情：平板海报更大，剧集分两列。
    await openFrierenDetail(tester);
    expect(find.text('番剧详情'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('detail-poster'))).width,
      180,
    );
    final ep1 = tester.getCenter(find.text('EP01.mp4'));
    final ep2 = tester.getCenter(find.text('EP02.mp4'));
    expect((ep1.dy - ep2.dy).abs(), lessThan(4));
    expect(ep2.dx, greaterThan(ep1.dx + 200));
    await tester.tap(find.byTooltip('返回列表'));
    await tester.pumpAndSettle();

    // 平板横屏设置页：内容宽度足够，显示设置分区侧栏。
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('偏好设置'), findsOneWidget);
    expect(find.text('播放与画质'), findsOneWidget);
    expect(find.text('WebDAV 媒体源'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('安卓平板竖屏：保留侧栏、3 列文库、单列剧集与顶部分区标签', (tester) async {
    await pumpTestApp(
      tester,
      home,
      surface: const Size(800, 1280),
      overrides: mobileOverrides(),
    );
    expect(find.byType(SideNav), findsOneWidget);
    final centers = [
      for (final id in ['frieren', 'attack', 'unknown', 'newshow'])
        tester.getCenter(find.byKey(ValueKey('card-$id'))),
    ];
    // 竖屏平板文库排 3 列（第 4 部换到下一行）。
    final topRow = centers.where((c) => (c.dy - centers.first.dy).abs() < 4);
    expect(topRow.length, 3);
    expect(topRow.map((c) => c.dx).toSet().length, 3);

    await openFrierenDetail(tester);
    expect(
      tester.getSize(find.byKey(const ValueKey('detail-poster'))).width,
      180,
    );
    expect(find.text('Bangumi：在看'), findsOneWidget);
    // 竖屏宽度不足 900：剧集保持单列。
    final ep1 = tester.getCenter(find.text('EP01.mp4'));
    final ep2 = tester.getCenter(find.text('EP02.mp4'));
    expect(ep2.dy, greaterThan(ep1.dy + 20));
    expect((ep2.dx - ep1.dx).abs(), lessThan(20));
    await tester.tap(find.byTooltip('返回列表'));
    await tester.pumpAndSettle();

    // 侧栏占用 232 后设置页内容宽度不足 760，使用顶部分区标签。
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('偏好设置'), findsNothing);
    expect(find.text('播放与画质'), findsOneWidget);
    expect(find.text('WebDAV 媒体源'), findsOneWidget);
    expect(find.text('内嵌播放器与画质'), findsOneWidget);

    // 平板竖屏 AI 扫描页不溢出。
    await tester.tap(find.text('AI 扫描'));
    await tester.pumpAndSettle();
    expect(find.text('AI 扫描'), findsWidgets);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });
}
