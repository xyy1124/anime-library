import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anime_library/data/network/http_transport.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart' as danmaku;
import 'package:anime_library/services/player/player_engine.dart';
import 'package:anime_library/services/player/shader_assets.dart';
import 'package:anime_library/state/embedded_player_provider.dart';
import 'package:anime_library/state/ui_prefs_provider.dart';
import 'package:anime_library/ui/pages/player_page.dart';
import 'package:anime_library/ui/widgets/archive_controls.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/app_harness.dart';
import 'helpers/fake_player_engine.dart';
import 'helpers/fake_transport.dart';

ShaderAssets _fakeShaderAssets(String dir) => ShaderAssets(
  dir: dir,
  loadAsset: (key) async {
    final bytes = Uint8List.fromList(utf8.encode('// $key'));
    return ByteData.sublistView(bytes);
  },
);

Future<HttpResponse> _danmakuHandler(HttpRequestSpec req) async {
  final url = req.url;
  if (url.contains('/api/v2/search/anime')) {
    return jsonResponse(200, {
      'animes': [
        {'animeId': 1, 'bangumiId': 77, 'animeTitle': '葬送的芙莉莲'},
      ],
    });
  }
  if (url.endsWith('/api/v2/bangumi/77')) {
    return jsonResponse(200, {
      'bangumi': {
        'episodes': [
          {'episodeId': 901, 'episodeNumber': '9', 'episodeTitle': '第9话'},
          {'episodeId': 910, 'episodeNumber': '10', 'episodeTitle': '第10话'},
        ],
      },
    });
  }
  if (url.contains('/api/v2/comment/901')) {
    return jsonResponse(200, {
      'comments': [
        {'p': '1,1,16777215,abc', 'm': '第一条'},
        {'p': '2,5,16711680,abc', 'm': '第二条'},
      ],
    });
  }
  if (url.contains('/api/v2/comment/910')) {
    return jsonResponse(200, {
      'comments': [
        {'p': '1,1,16777215,abc', 'm': '第 10 集弹幕'},
      ],
    });
  }
  return jsonResponse(404, {});
}

TestPointer? _hoverPointer;

Future<void> _hoverVideo(WidgetTester tester) async {
  final pointer = _hoverPointer ??= TestPointer(7, PointerDeviceKind.mouse);
  await tester.sendEventToBinding(pointer.hover(const Offset(800, 500)));
  await tester.pump();
  await tester.sendEventToBinding(pointer.hover(const Offset(812, 506)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 40));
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

  List<Override> playerOverrides() => [
    playerEngineProvider.overrideWithValue(engine),
    shaderAssetsProvider.overrideWithValue(
      _fakeShaderAssets(p.join(home.paths.dataDir, 'shaders')),
    ),
    playerProgressIntervalProvider.overrideWithValue(
      const Duration(minutes: 10),
    ),
  ];

  Future<AppHarness> openFrierenDetail(WidgetTester tester) async {
    final app = await pumpTestApp(tester, home, overrides: playerOverrides());
    await tester.tap(find.byKey(const ValueKey('card-frieren')));
    await tester.pumpAndSettle();
    return app;
  }

  testWidgets('内嵌播放页：续播、控制按钮、倍速/音轨/画质弹窗、截图、全屏与选集抽屉', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final app = await openFrierenDetail(tester);
    final ep09 = p.windows.join(home.frierenDir, 'EP09.mp4');
    final ep10 = p.windows.join(home.frierenDir, 'EP10.mp4');

    await tester.tap(find.widgetWithText(ArchiveButton, '继续观看 第 9 集'));
    await tester.pumpAndSettle();

    // 播放页与续播起点
    expect(find.byKey(const ValueKey('fake-video-surface')), findsOneWidget);
    expect(find.text('画质 · 关闭'), findsOneWidget);
    expect(engine.opened.single, ep09);
    expect(engine.openStarts.single, const Duration(minutes: 10));
    expect(app.container.read(embeddedPlayerProvider).episodeNum, 9);
    expect(app.container.read(embeddedPlayerProvider).queue, hasLength(12));
    // 打开时会把 mpv-lazy 对齐的字幕参数应用到引擎。
    expect(engine.lastSubtitleConfig?.font, 'LXGW WenKai Mono');
    expect(engine.lastSubtitleConfig?.fontSize, 55);
    expect(engine.lastSubtitleConfig?.overrideAssStyle, isFalse);

    // 暂停 / 继续
    await tester.tap(find.byTooltip('暂停'));
    await tester.pumpAndSettle();
    expect(engine.calls, contains('pause'));
    expect(app.container.read(embeddedPlayerProvider).playing, isFalse);
    await tester.tap(find.byTooltip('播放'));
    await tester.pumpAndSettle();
    expect(engine.calls, contains('play'));
    expect(app.container.read(embeddedPlayerProvider).playing, isTrue);

    // 下一集
    await tester.tap(find.byTooltip('下一集'));
    await tester.pumpAndSettle();
    expect(engine.opened.last, ep10);
    expect(app.container.read(embeddedPlayerProvider).episodeNum, 10);
    expect(find.text('第 10 集'), findsOneWidget);

    // 倍速
    await tester.tap(find.byTooltip('播放倍速'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1.5×'));
    await tester.pumpAndSettle();
    expect(app.container.read(embeddedPlayerProvider).rate, 1.5);
    expect(engine.rates.last, 1.5);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    // 音轨 / 字幕 / 字幕延迟
    await tester.tap(find.byTooltip('音轨与字幕'));
    await tester.pumpAndSettle();
    expect(find.textContaining('日语'), findsOneWidget);
    expect(find.textContaining('简体中文'), findsOneWidget);
    expect(find.text('字幕样式与特效…'), findsOneWidget);
    await tester.tap(find.textContaining('日语'));
    await tester.pumpAndSettle();
    expect(app.container.read(embeddedPlayerProvider).currentAudioId, '1');
    expect(engine.selectedAudio, ['1']);
    await tester.tap(find.textContaining('简体中文'));
    await tester.pumpAndSettle();
    expect(app.container.read(embeddedPlayerProvider).currentSubtitleId, '1');
    expect(engine.selectedSubtitles, ['1']);
    await tester.tap(find.text('+0.1s'));
    await tester.pumpAndSettle();
    expect(
      app.container.read(embeddedPlayerProvider).subtitleDelay,
      const Duration(milliseconds: 100),
    );
    expect(engine.subtitleDelays.last, const Duration(milliseconds: 100));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    // 画质档与着色器
    await tester.tap(find.byTooltip('画质与超分'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('效率档'));
    await tester.pumpAndSettle();
    expect(app.container.read(uiPrefsProvider).anime4kMode.id, 'efficiency');
    expect(engine.lastShaders.map(p.basename).toList(), [
      'Anime4K_Clamp_Highlights.glsl',
      'Anime4K_Restore_CNN_M.glsl',
      'Anime4K_Restore_CNN_S.glsl',
    ]);
    await tester.tap(find.text('计算着色器'));
    await tester.pumpAndSettle();
    expect(engine.lastShaders.map(p.basename).toList(), [
      'Anime4K_Clamp_Highlights.glsl',
      'Anime4K_Restore_CNN_M_Compute.glsl',
      'Anime4K_Restore_CNN_S_Compute.glsl',
    ]);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('画质 · 效率档'), findsOneWidget);

    // 截图（先移动鼠标唤出可能已自动隐藏的控制层）
    await _hoverVideo(tester);
    await tester.tap(find.byTooltip('截图'));
    await tester.pumpAndSettle();
    expect(find.textContaining('截图已保存'), findsOneWidget);
    final shots = Directory(home.paths.screenshotsDir)
        .listSync()
        .whereType<File>();
    expect(shots.length, 1);
    expect(shots.single.readAsBytesSync(), [1, 2, 3, 4]);

    // 全屏切换（无真实窗口时只验证页面状态与按钮）
    await _hoverVideo(tester);
    await tester.tap(find.byTooltip('全屏'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('退出全屏'), findsOneWidget);
    await tester.tap(find.byTooltip('退出全屏'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('全屏'), findsOneWidget);

    // 选集抽屉
    await _hoverVideo(tester);
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    expect(find.text('选集'), findsOneWidget);
    expect(find.text('EP11.mp4'), findsOneWidget);
    await tester.tap(find.text('EP11.mp4'));
    await tester.pumpAndSettle();
    expect(find.text('选集'), findsNothing);
    expect(engine.opened.last, p.windows.join(home.frierenDir, 'EP11.mp4'));
    expect(app.container.read(embeddedPlayerProvider).episodeNum, 11);

    // 收起后保持播放
    await tester.tap(find.byTooltip('收起播放器'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fake-video-surface')), findsNothing);
    expect(app.container.read(embeddedPlayerProvider).active, isTrue);
    expect(app.container.read(embeddedPlayerProvider).playing, isTrue);

    await disposeApp(tester);
  });

  testWidgets('迷你播放条：返回首页后显示内嵌进度，可暂停/切集/展开', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final app = await pumpTestApp(tester, home, overrides: playerOverrides());

    await tester.tap(find.byTooltip('继续观看').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fake-video-surface')), findsOneWidget);
    engine.emitDuration(const Duration(seconds: 1440));
    engine.emitPosition(const Duration(seconds: 620));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('收起播放器'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fake-video-surface')), findsNothing);
    expect(find.byTooltip('展开播放器'), findsOneWidget);
    expect(find.text('正在播放 · 10:20 / 24:00'), findsOneWidget);
    expect(find.text('第 9 集'), findsWidgets);

    // 暂停 / 继续
    await tester.tap(find.byTooltip('暂停'));
    await tester.pumpAndSettle();
    expect(engine.calls, contains('pause'));
    expect(find.text('已暂停 · 10:20 / 24:00'), findsOneWidget);
    await tester.tap(find.byTooltip('继续播放'));
    await tester.pumpAndSettle();
    expect(engine.calls, contains('play'));

    // 下一集 / 上一集
    final ep10 = p.windows.join(home.frierenDir, 'EP10.mp4');
    await tester.tap(find.byTooltip('下一集'));
    await tester.pumpAndSettle();
    expect(engine.opened.last, ep10);
    expect(app.container.read(embeddedPlayerProvider).episodeNum, 10);
    await tester.tap(find.byTooltip('上一集'));
    await tester.pumpAndSettle();
    expect(engine.opened.last, p.windows.join(home.frierenDir, 'EP09.mp4'));
    expect(app.container.read(embeddedPlayerProvider).episodeNum, 9);

    // 展开回播放页
    await tester.tap(find.byTooltip('展开播放器'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fake-video-surface')), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('播放页手势：画面任意处双击暂停/继续，滚轮调节音量并显示 OSD', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final app = await pumpTestApp(tester, home, overrides: playerOverrides());
    await tester.tap(find.byTooltip('继续观看').first);
    await tester.pumpAndSettle();
    expect(app.container.read(embeddedPlayerProvider).playing, isTrue);
    final volumeCallsBefore = engine.volumes.length;

    // 等待控制层自动隐藏，双击画面空白处（无需点在暂停键上）暂停。
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 200));
    const spot = Offset(220, 220);
    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 350));
    expect(app.container.read(embeddedPlayerProvider).playing, isFalse);
    expect(engine.calls, contains('pause'));
    // 桌面端统一使用控制层中央播放键：隐藏时双击会短暂唤出控制层，而不是叠加独立 OSD。
    expect(find.byKey(const ValueKey('player-play-osd')), findsNothing);
    expect(
      find.byKey(const ValueKey('player-center-play-button')).hitTestable(),
      findsOneWidget,
    );
    expect(find.byTooltip('播放').hitTestable(), findsOneWidget);

    // 再次双击恢复播放。
    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 350));
    expect(app.container.read(embeddedPlayerProvider).playing, isTrue);

    // 鼠标滚轮：向下减 5、向上加 5，并弹出音量 OSD。
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(const Offset(300, 300)));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
    await tester.pump();
    expect(app.container.read(embeddedPlayerProvider).volume, 95);
    expect(engine.volumes.length, volumeCallsBefore + 1);
    expect(engine.volumes.last, 95);
    final osd = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('player-action-osd')),
    );
    expect(osd.opacity, 1.0);
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -240)));
    await tester.pump();
    expect(app.container.read(embeddedPlayerProvider).volume, 100);
    expect(engine.volumes.last, 100);
    await tester.pump(const Duration(milliseconds: 1400));
    await tester.pump();
    final hidden = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('player-action-osd')),
    );
    expect(hidden.opacity, 0.0);

    // 控制层：鼠标移入显示，停留约 1.3 秒后自动隐藏，移出画面立即隐藏。
    await tester.sendEventToBinding(pointer.hover(const Offset(600, 300)));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byTooltip('暂停').hitTestable(), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1400));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byTooltip('暂停').hitTestable(), findsNothing);
    await tester.sendEventToBinding(pointer.hover(const Offset(640, 320)));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byTooltip('暂停').hitTestable(), findsOneWidget);
    await tester.sendEventToBinding(pointer.hover(const Offset(1650, 1150)));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byTooltip('暂停').hitTestable(), findsNothing);

    // 控制层可见时双击画面暂停：只切换中心键图标，不再叠加中央 OSD。
    await tester.sendEventToBinding(pointer.hover(const Offset(600, 300)));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byTooltip('暂停').hitTestable(), findsOneWidget);
    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(spot);
    await tester.pump(const Duration(milliseconds: 350));
    expect(app.container.read(embeddedPlayerProvider).playing, isFalse);
    expect(find.byKey(const ValueKey('player-play-osd')), findsNothing);
    expect(find.byTooltip('播放').hitTestable(), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('音量记忆：启动恢复上次音量，调节后持久化并在重启后保持', (tester) async {
    home.writeUiPrefs({
      'playerMode': 'embedded',
      'danmakuEnabled': false,
      'playerVolume': 35,
    });
    final app = await pumpTestApp(tester, home, overrides: playerOverrides());
    await tester.tap(find.byTooltip('继续观看').first);
    await tester.pumpAndSettle();
    expect(app.container.read(embeddedPlayerProvider).volume, 35);
    expect(engine.volumes.last, 35);

    // 滚轮向上调到 40%，防抖后写入 ui-prefs.json。
    final pointer = TestPointer(2, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(const Offset(300, 300)));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -120)));
    await tester.pump();
    expect(app.container.read(embeddedPlayerProvider).volume, 40);
    await tester.pump(const Duration(milliseconds: 320));
    expect(app.container.read(uiPrefsProvider).playerVolume, 40);
    final saved =
        jsonDecode(File(home.paths.uiPrefsFile).readAsStringSync()) as Map;
    expect(saved['playerVolume'], 40);
    await disposeApp(tester);

    // 重新启动应用后仍恢复 40%。
    final restarted = await pumpTestApp(
      tester,
      home,
      overrides: playerOverrides(),
    );
    await tester.tap(find.byTooltip('继续观看').first);
    await tester.pumpAndSettle();
    expect(restarted.container.read(embeddedPlayerProvider).volume, 40);
    expect(engine.volumes.last, 40);
    await disposeApp(tester);
  });

  testWidgets('快捷键：空格暂停、上下键音量、短按左右跳秒、长按右键临时 3× 变速', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final app = await pumpTestApp(tester, home, overrides: playerOverrides());
    await tester.tap(find.byTooltip('继续观看').first);
    await tester.pumpAndSettle();
    EmbeddedPlayerState state() => app.container.read(embeddedPlayerProvider);
    final notifier = app.container.read(embeddedPlayerProvider.notifier);
    expect(state().playing, isTrue);

    // 空格：暂停/继续
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(state().playing, isFalse);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(state().playing, isTrue);

    // 上下方向键：音量 ±5，并显示音量 OSD
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(state().volume, 95);
    expect(engine.volumes.last, 95);
    expect(find.text('95%'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(state().volume, 100);

    // 短按右方向键 +5 秒
    final beforeRight = state().position;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(engine.seeks.last, beforeRight + const Duration(seconds: 5));
    expect(find.text('前进 5 秒'), findsOneWidget);

    // 短按左方向键 -5 秒
    final beforeLeft = state().position;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(engine.seeks.last, beforeLeft - const Duration(seconds: 5));
    expect(find.text('后退 5 秒'), findsOneWidget);

    // 长按右方向键：临时 3× 变速，松开恢复且不触发跳转
    final seeksBeforeHold = engine.seeks.length;
    final baseRate = state().rate;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 420));
    expect(state().rate, closeTo(3.0, 0.001));
    expect(engine.rates.last, closeTo(3.0, 0.001));
    expect(find.text('3.0× 快进中'), findsOneWidget);
    expect(engine.seeks.length, seeksBeforeHold);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(state().rate, closeTo(baseRate, 0.001));
    expect(engine.rates.last, closeTo(baseRate, 0.001));
    expect(engine.seeks.length, seeksBeforeHold);

    await notifier.pause();
    await disposeApp(tester);
  });

  testWidgets('跳 OP 自定义秒数、章节分段与精准跳转、缓冲进度显示', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final app = await pumpTestApp(tester, home, overrides: playerOverrides());
    await tester.tap(find.byTooltip('继续观看').first);
    await tester.pumpAndSettle();

    // 模拟时长、缓冲与章节信息
    engine.emitDuration(const Duration(minutes: 10));
    engine.emitPosition(const Duration(seconds: 10));
    engine.emitBuffer(const Duration(seconds: 45));
    engine.emitChapters(const [
      EngineChapter(start: Duration.zero, title: 'OP'),
      EngineChapter(start: Duration(minutes: 1, seconds: 30), title: 'A Part'),
      EngineChapter(start: Duration(minutes: 5), title: 'B Part'),
    ]);
    await tester.pumpAndSettle();
    expect(app.container.read(embeddedPlayerProvider).chapters, hasLength(3));
    expect(
      app.container.read(embeddedPlayerProvider).buffered,
      const Duration(seconds: 45),
    );
    final painter =
        tester
                .widget<CustomPaint>(
                  find.byKey(const ValueKey('player-progress-track')),
                )
                .painter!
            as PlayerProgressPainter;
    expect(painter.chapters, hasLength(3));
    expect(painter.maxMs, 600000);
    expect(painter.bufferedMs, 45000);
    expect(painter.valueMs, 10000);
    expect(find.text('OP'), findsOneWidget);

    // 章节列表：显示标题与时间，点击精准跳到章节起始位置
    await _hoverVideo(tester);
    await tester.tap(find.byTooltip('章节'));
    await tester.pumpAndSettle();
    expect(find.text('章节'), findsOneWidget);
    expect(find.text('A Part'), findsOneWidget);
    expect(find.text('B Part'), findsOneWidget);
    expect(find.text('1:30'), findsWidgets);
    await tester.tap(find.text('B Part'));
    await tester.pumpAndSettle();
    expect(engine.seeks.last, const Duration(minutes: 5));
    expect(
      app.container.read(embeddedPlayerProvider).position,
      const Duration(minutes: 5),
    );
    expect(find.text('B Part'), findsOneWidget);

    // 跳 OP：从当前位置（B Part 的 05:00）向后跳过默认 90 秒
    await _hoverVideo(tester);
    await tester.tap(find.byKey(const ValueKey('player-op-skip')));
    await tester.pumpAndSettle();
    expect(engine.seeks.last, const Duration(seconds: 390));
    expect(find.text('跳过 OP · +90 秒'), findsOneWidget);

    // 右键打开跳过 OP 设置，自定义为 150 秒并持久化
    await _hoverVideo(tester);
    await tester.tap(
      find.byKey(const ValueKey('player-op-skip')),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('跳过 OP 设置'), findsOneWidget);
    expect(find.text('跳过时长'), findsOneWidget);
    final slider = find.byKey(const ValueKey('op-skip-slider'));
    tester.widget<Slider>(slider).onChanged!(150);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(app.container.read(uiPrefsProvider).opSkipSeconds, 150);
    expect(find.text('+2:30'), findsOneWidget);
    await _hoverVideo(tester);
    await tester.tap(find.byKey(const ValueKey('player-op-skip')));
    await tester.pumpAndSettle();
    expect(engine.seeks.last, const Duration(seconds: 540));
    expect(find.text('跳过 OP · +150 秒'), findsOneWidget);

    await disposeApp(tester);
  });

  testWidgets('弹幕：自动加载叠加、开关即时生效、设置保存屏蔽词', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': true});
    final app = await pumpTestApp(
      tester,
      home,
      transport: FakeTransport(_danmakuHandler),
      overrides: playerOverrides(),
    );

    await tester.tap(find.byTooltip('继续观看').first);
    await tester.pumpAndSettle();
    expect(find.text('弹幕 2'), findsOneWidget);

    // 关闭/开启弹幕
    await tester.tap(find.byTooltip('弹幕开关'));
    await tester.pumpAndSettle();
    expect(app.container.read(uiPrefsProvider).danmakuEnabled, isFalse);
    expect(find.text('弹幕 2'), findsNothing);
    await tester.tap(find.byTooltip('弹幕开关'));
    await tester.pumpAndSettle();
    expect(app.container.read(uiPrefsProvider).danmakuEnabled, isTrue);
    expect(find.text('弹幕 2'), findsOneWidget);

    // 弹幕设置：类型开关/描边/海量模式/屏蔽词/正则
    await tester.tap(find.byTooltip('弹幕设置'));
    await tester.pumpAndSettle();
    expect(find.text('弹幕设置'), findsOneWidget);
    expect(find.text('本集已加载 2 条弹幕'), findsOneWidget);
    await tester.tap(find.text('特殊特效'));
    await tester.pumpAndSettle();
    final strokeSwitch = find.byKey(const ValueKey('danmaku-stroke-switch'));
    await tester.ensureVisible(strokeSwitch);
    await tester.pumpAndSettle();
    await tester.tap(strokeSwitch);
    final massiveSwitch = find.byKey(const ValueKey('danmaku-massive-switch'));
    await tester.ensureVisible(massiveSwitch);
    await tester.pumpAndSettle();
    await tester.tap(massiveSwitch);
    final wordsField = find.byKey(const ValueKey('danmaku-block-words'));
    await tester.ensureVisible(wordsField);
    await tester.pumpAndSettle();
    await tester.enterText(wordsField, '第二条\n广告');
    final regexField = find.byKey(const ValueKey('danmaku-block-regex'));
    await tester.ensureVisible(regexField);
    await tester.pumpAndSettle();
    await tester.enterText(regexField, r'^\[.*\]$');
    final marginTop = find.byKey(const ValueKey('danmaku-margin-top'));
    await tester.ensureVisible(marginTop);
    await tester.pumpAndSettle();
    tester.widget<Slider>(marginTop).onChanged!(60);
    await tester.pumpAndSettle();
    final lineHeight = find.byKey(const ValueKey('danmaku-line-height'));
    await tester.ensureVisible(lineHeight);
    await tester.pumpAndSettle();
    expect(find.text('每行间距'), findsOneWidget);
    tester.widget<Slider>(lineHeight).onChanged!(2.0);
    await tester.pumpAndSettle();
    final marginBottom = find.byKey(const ValueKey('danmaku-margin-bottom'));
    await tester.ensureVisible(marginBottom);
    await tester.pumpAndSettle();
    tester.widget<Slider>(marginBottom).onChanged!(90);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final prefs = app.container.read(uiPrefsProvider);
    expect(prefs.danmakuBlockWords, ['第二条', '广告']);
    expect(prefs.danmakuBlockRegex, [r'^\[.*\]$']);
    expect(prefs.danmakuSpecial, isFalse);
    expect(prefs.danmakuStroke, isFalse);
    expect(prefs.danmakuMassive, isTrue);
    expect(prefs.danmakuMarginTop, 60);
    expect(prefs.danmakuMarginBottom, 90);
    expect(prefs.danmakuLineHeight, 2.0);
    expect(find.text('弹幕设置'), findsNothing);
    final screen = tester.widget<danmaku.DanmakuScreen<dynamic>>(
      find.byType(danmaku.DanmakuScreen<dynamic>),
    );
    expect(screen.option.hideSpecial, isTrue);
    expect(screen.option.strokeWidth, 0);
    expect(screen.option.massiveMode, isTrue);
    expect(screen.option.lineHeight, 2.0);
    expect(screen.option.duration, 10);
    expect(screen.option.staticDuration, 5);
    final marginPadding = tester.widget<Padding>(
      find.byKey(const ValueKey('player-danmaku-padding')),
    );
    final insets = marginPadding.padding as EdgeInsets;
    expect(insets.top, prefs.danmakuMarginTop);
    expect(insets.bottom, prefs.danmakuMarginBottom);

    // 跟随倍速：2 倍速时滚动/停留时长同步减半。
    await app.container.read(embeddedPlayerProvider.notifier).setRate(2.0);
    await tester.pumpAndSettle();
    final fastScreen = tester.widget<danmaku.DanmakuScreen<dynamic>>(
      find.byType(danmaku.DanmakuScreen<dynamic>),
    );
    expect(fastScreen.option.duration, 5.0);
    expect(fastScreen.option.staticDuration, 2.5);

    await disposeApp(tester);
  });

  testWidgets('字幕设置：默认对齐 mpv-lazy，字体/颜色/ASS 覆盖即时应用并持久化', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': false});
    final app = await pumpTestApp(tester, home, overrides: playerOverrides());
    await tester.tap(find.byTooltip('继续观看').first);
    await tester.pumpAndSettle();
    final initial = engine.lastSubtitleConfig;
    expect(initial, isNotNull);
    expect(initial!.font, 'LXGW WenKai Mono');
    expect(initial.fontSize, 55);
    expect(initial.scale, 1.0);
    expect(initial.color, 'FFD766');
    expect(initial.outlineSize, 4);
    expect(initial.outlineColor, '000000');
    expect(initial.blur, 1);
    expect(initial.marginY, 8);
    expect(initial.overrideAssStyle, isFalse);
    expect(initial.autoLoad, 'fuzzy');

    await tester.tap(find.byTooltip('字幕设置'));
    await tester.pumpAndSettle();
    expect(find.text('字幕样式与特效'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('subtitle-ass-override-switch')),
      findsOneWidget,
    );

    await tester.tap(find.text('微软雅黑'));
    await tester.pumpAndSettle();
    expect(app.container.read(uiPrefsProvider).subtitleFont, 'Microsoft YaHei');
    expect(engine.lastSubtitleConfig!.font, 'Microsoft YaHei');

    final white = find.byKey(const ValueKey('subtitle-color-FFFFFF'));
    await tester.ensureVisible(white);
    await tester.pumpAndSettle();
    await tester.tap(white);
    await tester.pumpAndSettle();
    expect(app.container.read(uiPrefsProvider).subtitleColor, 'FFFFFF');
    expect(engine.lastSubtitleConfig!.color, 'FFFFFF');

    final overrideSwitch = find.byKey(
      const ValueKey('subtitle-ass-override-switch'),
    );
    await tester.ensureVisible(overrideSwitch);
    await tester.pumpAndSettle();
    await tester.tap(overrideSwitch);
    await tester.pumpAndSettle();
    expect(app.container.read(uiPrefsProvider).subtitleOverrideAss, isTrue);
    expect(engine.lastSubtitleConfig!.overrideAssStyle, isTrue);

    final autoNo = find.text('关闭');
    await tester.ensureVisible(autoNo.first);
    await tester.pumpAndSettle();
    await tester.tap(autoNo.first);
    await tester.pumpAndSettle();
    expect(app.container.read(uiPrefsProvider).subtitleAutoLoad, 'no');
    expect(engine.lastSubtitleConfig!.autoLoad, 'no');

    await tester.tap(find.text('恢复 mpv 默认'));
    await tester.pumpAndSettle();
    final prefs = app.container.read(uiPrefsProvider);
    expect(prefs.subtitleFont, 'LXGW WenKai Mono');
    expect(prefs.subtitleColor, 'FFD766');
    expect(prefs.subtitleOverrideAss, isFalse);
    expect(prefs.subtitleAutoLoad, 'fuzzy');
    expect(engine.lastSubtitleConfig!.font, 'LXGW WenKai Mono');
    expect(engine.lastSubtitleConfig!.overrideAssStyle, isFalse);

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('字幕样式与特效'), findsNothing);
    final raw = jsonDecode(
      File(home.paths.uiPrefsFile).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(raw['subtitleFont'], 'LXGW WenKai Mono');
    expect(raw['subtitleOverrideAss'], false);
    expect(raw['subtitleAutoLoad'], 'fuzzy');

    await disposeApp(tester);
  });

  testWidgets('打开详情时预取弹幕并写入缓存（内嵌模式）', (tester) async {
    home.writeUiPrefs({'playerMode': 'embedded', 'danmakuEnabled': true});
    await pumpTestApp(
      tester,
      home,
      transport: FakeTransport(_danmakuHandler),
      overrides: playerOverrides(),
    );
    await tester.tap(find.byKey(const ValueKey('card-frieren')));
    await tester.pumpAndSettle();
    await pumpFrames(tester, 30, const Duration(milliseconds: 60));
    expect(find.text('第 9 集弹幕已缓存'), findsOneWidget);
    final cacheDir = Directory(home.paths.danmakuDir);
    expect(cacheDir.existsSync(), isTrue);
    expect(cacheDir.listSync().whereType<File>(), hasLength(1));
    await disposeApp(tester);
  });
}
