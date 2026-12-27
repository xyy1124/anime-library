// 真实 Windows 桌面集成测试（Phase 5）：使用真实 media_kit/libmpv、真实窗口插件和
// 由环境变量 ANIME_LIBRARY_HOME 指定的临时数据目录；不会触碰真实数据根目录。
//
// 临时 home 需准备（手动验收夹具）：
// - library.json 含一部「测试番剧」，两集 EP01.mkv / EP02.mkv（15 秒测试视频）；
// - EP01 含 1 条音轨与 2 条 SRT 字幕轨（简体：1-5s「简体字幕测试」、6-10s「第二句字幕」；
//   日本語：1-5s「日本語字幕テスト」、6-10s「二番目の字幕」）；
// - data/danmaku/ 预置两集弹幕缓存（番名 测试番剧，集名 EP01.mkv / EP02.mkv）；
// - ui-prefs.json 设 playerMode=embedded、anime4kMode=off、danmakuEnabled=true。
//
// 运行示例（PowerShell，工程路径含中文需在 subst W: 后的 W:\flutter 下运行）：
//   $env:ANIME_LIBRARY_HOME = 'C:\path\to\temp-home'
//   flutter test integration_test/phase5_real_test.dart -d windows
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:anime_library/app.dart';
import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/services/window_service.dart';
import 'package:anime_library/state/embedded_player_provider.dart';
import 'package:anime_library/state/library_providers.dart';
import 'package:anime_library/state/startup.dart';
import 'package:anime_library/state/ui_prefs_provider.dart';
import 'package:anime_library/ui/pages/player_page.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart' as danmaku;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

final GlobalKey _shotKey = GlobalKey();
late ProviderContainer _container;
late WindowService _windowService;

String get _shotsDir =>
    Platform.environment['ANIME_P5_SHOTS'] ??
    p.join(Directory.systemTemp.path, 'anime_p5_it');

Future<void> _saveShot(String name) async {
  final boundary =
      _shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await boundary.toImage(pixelRatio: 1.25);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  if (data == null) return;
  final dir = Directory(_shotsDir)..createSync(recursive: true);
  File(
    p.join(dir.path, '$name.png'),
  ).writeAsBytesSync(data.buffer.asUint8List(), flush: true);
  // ignore: avoid_print
  print('[it] shot $name');
}

Future<void> _bootstrap() async {
  AppEnv.paths = AppPaths.resolve();
  MediaKit.ensureInitialized();
  _windowService = WindowService();
  _container = ProviderContainer(
    overrides: [
      windowServiceProvider.overrideWithValue(_windowService),
      playerProgressIntervalProvider.overrideWithValue(
        const Duration(milliseconds: 700),
      ),
    ],
  );
  final prefs = _container.read(uiPrefsProvider);
  await _windowService.init(
    prefs: prefs,
    onSaveGeometry: (bounds, maximized) => _container
        .read(uiPrefsProvider.notifier)
        .setWindowGeometry(bounds, maximized: maximized),
    closeToTray: () => _container.read(uiPrefsProvider).closeToTray,
  );
  _windowService.setBeforeExit(() {
    _container.read(embeddedPlayerProvider.notifier).flushForExit();
  });
  unawaited(_container.read(libraryRepositoryProvider).startWatching());
  runApp(
    UncontrolledProviderScope(
      container: _container,
      child: RepaintBoundary(key: _shotKey, child: const AnimeLibraryApp()),
    ),
  );
  runStartupTasks(_container);
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() condition, {
  required String label,
  Duration timeout = const Duration(seconds: 25),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 60));
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 80));
  }
  fail('TIMEOUT waiting for $label');
}

Future<void> _waitForAsync(
  WidgetTester tester,
  Future<bool> Function() condition, {
  required String label,
  Duration timeout = const Duration(seconds: 15),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 60));
    if (await condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 90));
  }
  fail('TIMEOUT waiting for $label');
}

Future<void> _settle(WidgetTester tester, [int ms = 350]) async {
  await tester.pump();
  await Future<void>.delayed(Duration(milliseconds: ms));
  await tester.pump();
}

Future<void> _hoverPlayer(WidgetTester tester) async {
  final gesture = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
  await gesture.addPointer(location: const Offset(620, 300));
  await tester.pump();
  await gesture.moveTo(const Offset(632, 310));
  await tester.pump();
  await Future<void>.delayed(const Duration(milliseconds: 120));
  await tester.pump();
  await gesture.removePointer();
  await tester.pump();
  await Future<void>.delayed(const Duration(milliseconds: 120));
  await tester.pump();
}

Future<void> _tapTooltip(WidgetTester tester, String tooltip) async {
  await _hoverPlayer(tester);
  final finder = find.byTooltip(tooltip).hitTestable();
  await _waitFor(
    tester,
    () => finder.evaluate().isNotEmpty,
    label: 'tooltip $tooltip hittable',
    timeout: const Duration(seconds: 6),
  );
  await tester.tap(finder.first);
  await _settle(tester, 180);
}

Future<void> _closeDialog(WidgetTester tester) async {
  final done = find.text('完成');
  if (done.evaluate().isNotEmpty) {
    await tester.tap(done.last);
    await _settle(tester, 300);
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Phase 5 real embedded player end-to-end', (tester) async {
    await _bootstrap();
    await _waitFor(
      tester,
      () => find.text('测试番剧').evaluate().isNotEmpty,
      label: 'library loaded',
    );
    await _settle(tester, 500);
    await _saveShot('01_home');

    await tester.tap(find.text('测试番剧').first);
    await _waitFor(
      tester,
      () => find.text('开始观看 第 1 集').evaluate().isNotEmpty,
      label: 'detail page',
    );
    await _settle(tester, 500);
    await _saveShot('02_detail');

    await tester.tap(find.text('开始观看 第 1 集'));
    await _waitFor(
      tester,
      () => find.byType(PlayerPage).evaluate().isNotEmpty,
      label: 'player route pushed',
      timeout: const Duration(seconds: 30),
    );
    final state0 = _container.read(embeddedPlayerProvider);
    // ignore: avoid_print
    print(
      '[it] after push active=${state0.active} loading=${state0.loading} '
      'file=${state0.file} err=${state0.error}',
    );
    await _waitFor(
      tester,
      () {
        final s = _container.read(embeddedPlayerProvider);
        return s.active && !s.loading && s.duration.inSeconds >= 10;
      },
      label: 'real playback started',
    );
    // ignore: avoid_print
    print(
      '[it] playing state: playing=${_container.read(embeddedPlayerProvider).playing} '
      'dur=${_container.read(embeddedPlayerProvider).duration} '
      'pos=${_container.read(embeddedPlayerProvider).position}',
    );
    await _waitFor(
      tester,
      () => _container.read(embeddedPlayerProvider).position.inMilliseconds > 500,
      label: 'position advancing',
    );
    await _saveShot('03_player_controls');
    await _waitFor(
      tester,
      () => _container.read(embeddedPlayerProvider).subtitleTracks.length >= 4,
      label: 'real subtitle tracks',
    );
    final s = _container.read(embeddedPlayerProvider);
    // ignore: avoid_print
    print(
      '[it] audio=${s.audioTracks.map((t) => '${t.id}:${t.displayName}').toList()} '
      'subs=${s.subtitleTracks.map((t) => '${t.id}:${t.displayName}').toList()} '
      'currentAudio=${s.currentAudioId} currentSub=${s.currentSubtitleId} '
      'danmakuStatus=${s.danmakuStatus} danmakuCount=${s.danmaku.length}',
    );
    await _waitFor(
      tester,
      () => _container.read(embeddedPlayerProvider).danmakuStatus == 'ready',
      label: 'danmaku loaded from cache',
    );
    // ignore: avoid_print
    print(
      '[it] danmaku ready count=${_container.read(embeddedPlayerProvider).danmaku.length}',
    );
    // Jump into the first subtitle window and verify libmpv native libass
    // renders the real ASS subtitles (effects preserved, mpv-lazy-aligned style).
    final engine = _container.read(playerEngineProvider);
    await _container
        .read(embeddedPlayerProvider.notifier)
        .seek(const Duration(milliseconds: 2000));
    await _waitFor(
      tester,
      () {
        final pos = _container.read(embeddedPlayerProvider).position;
        return pos.inMilliseconds >= 1900 && pos.inMilliseconds < 5500;
      },
      label: 'subtitle window (2s)',
    );
    await _settle(tester, 500);
    final propSubAss = await engine.getProperty('sub-ass');
    final propSubVis = await engine.getProperty('sub-visibility');
    final propFont = await engine.getProperty('sub-font');
    final propFontSize = await engine.getProperty('sub-font-size');
    final propColor = await engine.getProperty('sub-color');
    final propOutline = await engine.getProperty('sub-outline-size');
    final propBlur = await engine.getProperty('sub-blur');
    final propMarginY = await engine.getProperty('sub-margin-y');
    final propOverride = await engine.getProperty('sub-ass-override');
    final propAuto = await engine.getProperty('sub-auto');
    final propFontsDir = await engine.getProperty('sub-fonts-dir');
    // ignore: avoid_print
    print(
      '[it] libass props: sub-ass=$propSubAss sub-vis=$propSubVis '
      'font=$propFont size=$propFontSize color=$propColor outline=$propOutline '
      'blur=$propBlur marginY=$propMarginY override=$propOverride auto=$propAuto '
      'fontsDir=$propFontsDir',
    );
    expect(propSubAss, 'yes');
    expect(propSubVis, 'yes');
    expect(propFont, 'LXGW WenKai Mono');
    expect(propFontSize ?? '', startsWith('55'));
    expect((propColor ?? '').toUpperCase(), contains('FFD766'));
    expect(propOutline ?? '', startsWith('4'));
    expect(propBlur ?? '', startsWith('1'));
    expect(propMarginY, '8');
    expect(propOverride, 'no');
    expect(propAuto, 'fuzzy');
    expect(propFontsDir ?? '', contains('fonts'));
    expect(
      File(
        p.join(AppEnv.paths.dataDir, 'fonts', 'LXGWWenKaiMono-Regular.ttf'),
      ).existsSync(),
      isTrue,
      reason: 'bundled subtitle font should be registered for libass',
    );
    // Flutter 的纯文本 SubtitleView 已隐藏，不再覆盖 ASS 特效字幕。
    expect(find.textContaining('简体字幕测试'), findsNothing);
    expect(find.textContaining('AA特效'), findsNothing);
    // mpv 原生解析到的事件带完整 ASS 标签（位置/颜色/卡拉OK）。
    final subText = await engine.getProperty('sub-text') ?? '';
    final subTextAss = await engine.getProperty('sub-text-ass') ?? '';
    // ignore: avoid_print
    print('[it] sub-text=$subText');
    expect(subText, contains('简体字幕测试'));
    expect(subText, contains('AA特效'));
    expect(subTextAss, contains(r'\pos(90,70)'));
    expect(subTextAss, contains(r'\k25'));
    await _saveShot('04_player_danmaku');

    // Real mpv screenshot through the UI button.
    await _tapTooltip(tester, '截图');
    await _waitFor(
      tester,
      () =>
          Directory(AppEnv.paths.screenshotsDir).existsSync() &&
          Directory(
            AppEnv.paths.screenshotsDir,
          ).listSync().whereType<File>().isNotEmpty,
      label: 'png screenshot saved',
      timeout: const Duration(seconds: 12),
    );
    final shot = Directory(
      AppEnv.paths.screenshotsDir,
    ).listSync().whereType<File>().first;
    final shotBytes = shot.readAsBytesSync();
    // ignore: avoid_print
    print('[it] mpv screenshot: ${shot.path} (${shotBytes.length} bytes)');
    expect(shotBytes.length, greaterThan(30000));
    // 解码 mpv 截图，确认绿色 ASS 特效字幕「AA特效」已烧录进原生画面。
    final codec = await ui.instantiateImageCodec(shotBytes);
    final frame = await codec.getNextFrame();
    final image = frame.image;
    final raw = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    expect(raw, isNotNull);
    final rgba = raw!.buffer.asUint8List();
    final imgW = image.width;
    final imgH = image.height;
    var greenPixels = 0;
    for (var y = (imgH * 0.04).round(); y < (imgH * 0.16).round(); y++) {
      for (var x = (imgW * 0.02).round(); x < (imgW * 0.155).round(); x++) {
        final i = (y * imgW + x) * 4;
        final r = rgba[i];
        final g = rgba[i + 1];
        final b = rgba[i + 2];
        if (g > 140 && r < 130 && b < 140) greenPixels++;
      }
    }
    image.dispose();
    // ignore: avoid_print
    print('[it] screenshot ${imgW}x$imgH green ASS effect pixels=$greenPixels');
    expect(
      greenPixels,
      greaterThan(30),
      reason: 'ASS 绿色特效字幕应渲染进 mpv 原生截图',
    );

    // 字幕设置弹窗：即时应用到 libmpv，恢复 mpv 默认后还原。
    await _tapTooltip(tester, '字幕设置');
    await _waitFor(
      tester,
      () => find.text('字幕样式与特效').evaluate().isNotEmpty,
      label: 'subtitle settings dialog',
    );
    await _settle(tester, 250);
    await _saveShot('04b_subtitle_dialog');
    await tester.tap(find.text('微软雅黑'));
    await _waitForAsync(
      tester,
      () async => (await engine.getProperty('sub-font')) == 'Microsoft YaHei',
      label: 'subtitle font applied to mpv',
    );
    final whiteSwatch = find.byKey(const ValueKey('subtitle-color-FFFFFF'));
    await tester.ensureVisible(whiteSwatch);
    await _settle(tester, 200);
    await tester.tap(whiteSwatch);
    await _waitForAsync(
      tester,
      () async =>
          ((await engine.getProperty('sub-color')) ?? '')
              .toUpperCase()
              .contains('FFFFFF'),
      label: 'subtitle color applied to mpv',
    );
    final overrideSwitch = find.byKey(
      const ValueKey('subtitle-ass-override-switch'),
    );
    await tester.ensureVisible(overrideSwitch);
    await _settle(tester, 200);
    await tester.tap(overrideSwitch);
    await _waitForAsync(
      tester,
      () async => (await engine.getProperty('sub-ass-override')) == 'force',
      label: 'ASS style override enabled',
    );
    await tester.tap(overrideSwitch);
    await _waitForAsync(
      tester,
      () async => (await engine.getProperty('sub-ass-override')) == 'no',
      label: 'ASS style override disabled',
    );
    await tester.tap(find.text('恢复 mpv 默认'));
    await _waitForAsync(
      tester,
      () async => (await engine.getProperty('sub-font')) == 'LXGW WenKai Mono',
      label: 'subtitle defaults restored',
    );
    await _closeDialog(tester);
    // ignore: avoid_print
    print('[it] subtitle settings dialog verified');

    // 弹幕设置弹窗：扩展设置保存到 ui-prefs.json 并即时反映到渲染层。
    await _tapTooltip(tester, '弹幕设置');
    await _waitFor(
      tester,
      () => find.text('弹幕设置').evaluate().isNotEmpty,
      label: 'danmaku settings dialog',
    );
    await _settle(tester, 200);
    await _saveShot('04c_danmaku_dialog');
    await tester.tap(find.text('特殊特效'));
    await _settle(tester, 150);
    final massiveSwitch = find.byKey(const ValueKey('danmaku-massive-switch'));
    await tester.ensureVisible(massiveSwitch);
    await _settle(tester, 200);
    await tester.tap(massiveSwitch);
    await _settle(tester, 150);
    await tester.tap(find.text('保存'));
    await _waitFor(
      tester,
      () => find.text('弹幕设置').evaluate().isEmpty,
      label: 'danmaku dialog closed',
    );
    final prefsAfterDanmaku = _container.read(uiPrefsProvider);
    expect(prefsAfterDanmaku.danmakuSpecial, isFalse);
    expect(prefsAfterDanmaku.danmakuMassive, isTrue);
    final rawPrefs =
        jsonDecode(File(AppEnv.paths.uiPrefsFile).readAsStringSync())
            as Map<String, dynamic>;
    expect(rawPrefs['danmakuSpecial'], false);
    expect(rawPrefs['danmakuMassive'], true);
    final dmScreen = tester.widget<danmaku.DanmakuScreen<dynamic>>(
      find.byType(danmaku.DanmakuScreen<dynamic>),
    );
    expect(dmScreen.option.hideSpecial, isTrue);
    expect(dmScreen.option.massiveMode, isTrue);
    // ignore: avoid_print
    print('[it] danmaku settings dialog verified');

    // Shader preset via UI: open quality dialog and choose efficiency.
    await _tapTooltip(tester, '画质与超分');
    await _waitFor(
      tester,
      () => find.text('效率档').evaluate().isNotEmpty,
      label: 'quality dialog',
    );
    await _settle(tester, 250);
    await _saveShot('05_quality_dialog');
    await tester.tap(find.text('效率档').last);
    await _waitFor(
      tester,
      () => _container.read(uiPrefsProvider).anime4kMode.id == 'efficiency',
      label: 'efficiency preset selected',
    );
    await _waitFor(
      tester,
      () =>
          Directory(AppEnv.paths.shadersDir).existsSync() &&
          Directory(AppEnv.paths.shadersDir).listSync().length >= 3,
      label: 'shader assets prepared',
    );
    // ignore: avoid_print
    print(
      '[it] shader files: ${Directory(AppEnv.paths.shadersDir).listSync().map((e) => p.basename(e.path)).toList()}',
    );
    await _settle(tester, 500);
    await _saveShot('06_quality_dialog_selected');
    await _waitForAsync(
      tester,
      () async {
        final chain = await engine.getProperty('glsl-shaders') ?? '';
        return chain.contains('Anime4K_Restore_CNN_M.glsl') &&
            chain.contains('Anime4K_Restore_CNN_S.glsl');
      },
      label: 'efficiency shader chain applied to mpv',
    );
    await _closeDialog(tester);
    await _settle(tester, 700);
    // ignore: avoid_print
    print(
      '[it] state after preset: mode=${_container.read(uiPrefsProvider).anime4kMode.id} '
      'err=${_container.read(embeddedPlayerProvider).error} '
      'playing=${_container.read(embeddedPlayerProvider).playing}',
    );
    await _saveShot('07_quality_applied');
    // 回到开头再等待着色器编译/预热，避免采样期间播完触发自动连播。
    await _container
        .read(embeddedPlayerProvider.notifier)
        .seek(const Duration(seconds: 1));
    await _settle(tester, 300);
    // 独显下 Anime4K 效率档应接近 0 掉帧。
    await _settle(tester, 2200);
    expect(
      _container.read(embeddedPlayerProvider).file,
      endsWith('EP01.mkv'),
      reason: 'perf sample should stay on episode 1',
    );
    final engine2 = _container.read(playerEngineProvider);
    final dropStart =
        int.tryParse(await engine2.getProperty('frame-drop-count') ?? '') ?? 0;
    final posStart = _container.read(embeddedPlayerProvider).position;
    for (var i = 0; i < 25; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    }
    final dropEnd =
        int.tryParse(await engine2.getProperty('frame-drop-count') ?? '') ?? 0;
    final posEnd = _container.read(embeddedPlayerProvider).position;
    // ignore: avoid_print
    print(
      '[it] shader perf: drops=${dropEnd - dropStart} '
      'pos=${posStart.inMilliseconds}->${posEnd.inMilliseconds} '
      'hwdec=${await engine2.getProperty('hwdec-current')}',
    );
    expect(
      dropEnd - dropStart,
      lessThanOrEqualTo(10),
      reason: 'Anime4K 效率档播放不应明显掉帧',
    );
    expect(
      (posEnd - posStart).inMilliseconds,
      greaterThan(1500),
      reason: '开启着色器后播放应保持实时推进',
    );

    // Pause/resume via UI button.
    await _tapTooltip(tester, '暂停');
    await _waitFor(
      tester,
      () => !_container.read(embeddedPlayerProvider).playing,
      label: 'paused via UI',
    );
    final posPaused = _container.read(embeddedPlayerProvider).position;
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await tester.pump();
    final posPaused2 = _container.read(embeddedPlayerProvider).position;
    expect(
      (posPaused2 - posPaused).inMilliseconds.abs() < 250,
      isTrue,
      reason: 'paused position should stay still',
    );
    // ignore: avoid_print
    print('[it] paused at $posPaused (later $posPaused2)');
    await _saveShot('08_paused');
    await _tapTooltip(tester, '播放');
    await _waitFor(
      tester,
      () => _container.read(embeddedPlayerProvider).playing,
      label: 'resumed via UI',
    );

    // Tracks dialog: switch subtitle to the second real track, +0.1s delay.
    await _tapTooltip(tester, '音轨与字幕');
    await _waitFor(
      tester,
      () => find.text('字幕延迟').evaluate().isNotEmpty,
      label: 'tracks dialog',
    );
    await _settle(tester, 250);
    await _saveShot('09_tracks_dialog');
    await tester.tap(find.textContaining('日本語').last);
    await _waitFor(
      tester,
      () => _container.read(embeddedPlayerProvider).currentSubtitleId == '2',
      label: 'subtitle track 2 selected',
    );
    await tester.tap(find.text('+0.1s').first);
    await _waitFor(
      tester,
      () =>
          _container
              .read(embeddedPlayerProvider)
              .subtitleDelay
              .inMilliseconds ==
          100,
      label: 'subtitle delay +0.1s',
    );
    // ignore: avoid_print
    print(
      '[it] tracks switched: sub=${_container.read(embeddedPlayerProvider).currentSubtitleId} '
      'delay=${_container.read(embeddedPlayerProvider).subtitleDelay}',
    );
    await _closeDialog(tester);
    // Seek back into the subtitle window: second (Japanese) track must render
    // through libass (with its own position/colour effect), not Flutter text.
    await _container
        .read(embeddedPlayerProvider.notifier)
        .seek(const Duration(milliseconds: 2000));
    await _waitForAsync(
      tester,
      () async {
        final text = await engine.getProperty('sub-text') ?? '';
        return text.contains('日本語字幕テスト') && text.contains('JP EFFECT');
      },
      label: 'switched Japanese subtitle rendered via libass',
      timeout: const Duration(seconds: 10),
    );
    await _settle(tester, 250);
    expect(find.textContaining('日本語字幕テスト'), findsNothing);
    final jaAss = await engine.getProperty('sub-text-ass') ?? '';
    expect(jaAss, contains('JP EFFECT'));
    // ignore: avoid_print
    print('[it] switched subtitle rendered via libass: 日本語字幕テスト (ASS tags intact)');

    // Drawer: open, screenshot, choose EP02.
    await _tapTooltip(tester, '选集');
    await _waitFor(
      tester,
      () => find.text('停止播放').evaluate().isNotEmpty,
      label: 'episode drawer',
    );
    await _settle(tester, 250);
    await _saveShot('10_drawer');
    await tester.tap(find.text('EP02.mkv').last);
    await _waitFor(
      tester,
      () {
        final st = _container.read(embeddedPlayerProvider);
        return st.active &&
            !st.loading &&
            (st.file ?? '').toLowerCase().endsWith('ep02.mkv') &&
            st.duration.inSeconds >= 10;
      },
      label: 'episode 2 opened from drawer',
    );
    await _waitFor(
      tester,
      () => _container.read(embeddedPlayerProvider).position.inMilliseconds > 900,
      label: 'episode 2 playing',
    );
    await _waitFor(
      tester,
      () =>
          _container.read(embeddedPlayerProvider).danmakuStatus == 'ready' &&
          _container.read(embeddedPlayerProvider).danmaku.length == 3,
      label: 'episode 2 danmaku loaded',
    );
    await _saveShot('11_ep02');
    // ignore: avoid_print
    print(
      '[it] ep2 file=${_container.read(embeddedPlayerProvider).file} '
      'danmaku=${_container.read(embeddedPlayerProvider).danmakuStatus}/'
      '${_container.read(embeddedPlayerProvider).danmaku.length} '
      'progress=${File(p.join(AppEnv.paths.dataDir, 'progress.json')).readAsStringSync()}',
    );

    // Previous episode from UI, then seek near the end to test auto-next.
    await _tapTooltip(tester, '上一集');
    await _waitFor(
      tester,
      () {
        final st = _container.read(embeddedPlayerProvider);
        return st.active &&
            !st.loading &&
            (st.file ?? '').toLowerCase().endsWith('ep01.mkv') &&
            st.duration.inSeconds >= 10;
      },
      label: 'episode 1 reopened via previous',
    );
    // Wait for resume position (from periodic progress) or playback to settle.
    await _waitFor(
      tester,
      () => _container.read(embeddedPlayerProvider).position.inMilliseconds > 500,
      label: 'episode 1 playing again',
    );
    await _container
        .read(embeddedPlayerProvider.notifier)
        .seek(const Duration(milliseconds: 13700));
    await _waitFor(
      tester,
      () {
        final st = _container.read(embeddedPlayerProvider);
        return st.active &&
            !st.loading &&
            (st.file ?? '').toLowerCase().endsWith('ep02.mkv') &&
            st.duration.inSeconds >= 10;
      },
      label: 'auto-next to episode 2 after completion',
      timeout: const Duration(seconds: 15),
    );
    await _waitFor(
      tester,
      () => _container.read(embeddedPlayerProvider).position.inMilliseconds > 400,
      label: 'auto-next episode 2 playing',
    );
    final afterAuto = _container.read(embeddedPlayerProvider);
    // ignore: avoid_print
    print(
      '[it] auto-next ok: file=${afterAuto.file} idx=${afterAuto.queueIndex} '
      'epNum=${afterAuto.episodeNum} queue=${afterAuto.queue.length}',
    );
    expect(afterAuto.episodeNum, 2);
    await _settle(tester, 300);
    await _saveShot('12_auto_next');

    // Fullscreen via UI button.
    await _tapTooltip(tester, '全屏');
    await _waitFor(
      tester,
      () => _windowService.isFullScreen,
      label: 'fullscreen entered',
      timeout: const Duration(seconds: 8),
    );
    // ignore: avoid_print
    print('[it] fullscreen=${_windowService.isFullScreen}');
    await _settle(tester, 500);
    await _saveShot('13_fullscreen');
    await _tapTooltip(tester, '退出全屏');
    await _waitFor(
      tester,
      () => !_windowService.isFullScreen,
      label: 'fullscreen exited',
      timeout: const Duration(seconds: 8),
    );

    // Back to detail page, then home -> mini player dock.
    await _tapTooltip(tester, '收起播放器');
    await _waitFor(
      tester,
      () => find.byTooltip('返回列表 (Esc)').evaluate().isNotEmpty,
      label: 'back on detail page',
    );
    await _settle(tester, 250);
    await tester.tap(find.byTooltip('返回列表 (Esc)').first);
    await _waitFor(
      tester,
      () => find.byTooltip('展开播放器').evaluate().isNotEmpty,
      label: 'mini player dock on home',
    );
    await _settle(tester, 400);
    await _saveShot('14_mini_dock');
    final beforeDock = _container.read(embeddedPlayerProvider).position;
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await tester.pump();
    expect(
      _container.read(embeddedPlayerProvider).position > beforeDock,
      isTrue,
      reason: 'playback keeps running behind mini dock',
    );
    // ignore: avoid_print
    print(
      '[it] dock active=${_container.read(embeddedPlayerProvider).active} '
      'pos before=$beforeDock after=${_container.read(embeddedPlayerProvider).position}',
    );
    await tester.tap(find.byTooltip('暂停').first);
    await _waitFor(
      tester,
      () => !_container.read(embeddedPlayerProvider).playing,
      label: 'paused from dock',
    );
    await tester.tap(find.byTooltip('继续播放').first);
    await _waitFor(
      tester,
      () => _container.read(embeddedPlayerProvider).playing,
      label: 'resumed from dock',
    );
    await tester.tap(find.byTooltip('上一集').first);
    await _waitFor(
      tester,
      () {
        final st = _container.read(embeddedPlayerProvider);
        return (st.file ?? '').toLowerCase().endsWith('ep01.mkv') &&
            !st.loading &&
            st.duration.inSeconds >= 10;
      },
      label: 'previous episode from dock',
    );
    await _waitFor(
      tester,
      () => _container.read(embeddedPlayerProvider).position.inMilliseconds > 300,
      label: 'episode 1 progressing behind dock',
      timeout: const Duration(seconds: 10),
    );
    await tester.tap(find.byTooltip('下一集').first);
    await _waitFor(
      tester,
      () {
        final st = _container.read(embeddedPlayerProvider);
        return (st.file ?? '').toLowerCase().endsWith('ep02.mkv') &&
            !st.loading &&
            st.duration.inSeconds >= 10;
      },
      label: 'next episode from dock',
    );
    // Expand back from dock.
    await tester.tap(find.byTooltip('展开播放器').first);
    await _waitFor(
      tester,
      () => find.byType(PlayerPage).evaluate().isNotEmpty,
      label: 'player expanded again',
    );
    await _settle(tester, 350);
    await _saveShot('15_expanded');

    // Flush progress on exit and verify progress.json contents.
    _container.read(embeddedPlayerProvider.notifier).flushForExit();
    await _settle(tester, 300);
    final progress =
        jsonDecode(
              File(
                p.join(AppEnv.paths.dataDir, 'progress.json'),
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    // ignore: avoid_print
    print('[it] final progress keys=${progress.keys.toList()}');
    final ep1Key = progress.keys.firstWhere(
      (k) => k.toLowerCase().endsWith('ep01.mkv'),
      orElse: () => '',
    );
    final ep2Key = progress.keys.firstWhere(
      (k) => k.toLowerCase().endsWith('ep02.mkv'),
      orElse: () => '',
    );
    expect(ep1Key.isNotEmpty, isTrue, reason: 'ep1 progress persisted');
    expect(ep2Key.isNotEmpty, isTrue, reason: 'ep2 progress persisted');
    final ep1 = progress[ep1Key] as Map;
    final ep2 = progress[ep2Key] as Map;
    expect((ep1['d'] as num) > 10, isTrue);
    expect((ep1['p'] as num) > 0, isTrue);
    expect((ep2['d'] as num) > 10, isTrue);
    expect((ep2['p'] as num) > 0, isTrue);
    // ignore: avoid_print
    print('[it] progress ep1=$ep1 ep2=$ep2');
    await _saveShot('16_final');
  }, timeout: const Timeout(Duration(minutes: 6)));
}
