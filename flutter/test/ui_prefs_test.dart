import 'dart:convert';
import 'dart:io';

import 'package:anime_library/core/ui_prefs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('anime_lib_prefs_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('偏好文件不存在时返回默认值', () {
    final store = UiPrefsStore(p.join(tempDir.path, 'data', 'ui-prefs.json'));
    final prefs = store.load();
    expect(prefs.themeId, UiPrefs.defaultThemeId);
    expect(prefs.closeToTray, isFalse);
    expect(prefs.windowBounds, isNull);
    expect(prefs.windowMaximized, isFalse);
  });

  test('保存后可完整读回', () async {
    final file = p.join(tempDir.path, 'data', 'ui-prefs.json');
    final store = UiPrefsStore(file);
    const bounds = WindowBounds(x: 102.5, y: 64, width: 1440, height: 900);
    final prefs = const UiPrefs(themeId: 'ocean', closeToTray: true).copyWith(
      windowBounds: bounds,
      windowMaximized: true,
      lastScanMode: 'smart',
    );
    await store.save(prefs);

    final raw =
        jsonDecode(File(file).readAsStringSync()) as Map<String, dynamic>;
    expect(raw['version'], 1);
    expect(raw['themeId'], 'ocean');
    expect(raw['closeToTray'], true);
    expect(raw['windowMaximized'], true);
    expect(raw['lastScanMode'], 'smart');
    expect(raw['windowBounds'], {
      'x': 102.5,
      'y': 64.0,
      'width': 1440.0,
      'height': 900.0,
    });

    final loaded = store.load();
    expect(loaded.themeId, 'ocean');
    expect(loaded.closeToTray, isTrue);
    expect(loaded.windowMaximized, isTrue);
    expect(loaded.windowBounds, bounds);
    expect(loaded.lastScanMode, 'smart');
  });

  test('saveSync 立即落盘且不留临时文件', () {
    final file = p.join(tempDir.path, 'data', 'ui-prefs.json');
    final store = UiPrefsStore(file);
    const bounds = WindowBounds(x: 8, y: 16, width: 1280, height: 720);
    store.saveSync(
      const UiPrefs(themeId: 'forest').copyWith(windowBounds: bounds),
    );

    expect(File(file).existsSync(), isTrue);
    expect(store.load().themeId, 'forest');
    expect(store.load().windowBounds, bounds);
    final leftovers = Directory(p.dirname(file))
        .listSync()
        .where((e) => e.path.contains('.tmp-'));
    expect(leftovers, isEmpty);
  });

  test('文件损坏或字段缺失时容错', () async {
    final file = p.join(tempDir.path, 'data', 'ui-prefs.json');
    File(file)
      ..createSync(recursive: true)
      ..writeAsStringSync('{ not json');
    final store = UiPrefsStore(file);
    expect(store.load().themeId, UiPrefs.defaultThemeId);

    File(file).writeAsStringSync(jsonEncode({'themeId': 'sakura'}));
    final partial = store.load();
    expect(partial.themeId, 'sakura');
    expect(partial.closeToTray, isFalse);
    expect(partial.windowBounds, isNull);

    File(file).writeAsStringSync(
      jsonEncode({
        'windowBounds': {'x': 'bad', 'y': 0, 'width': 0, 'height': 0},
      }),
    );
    expect(store.load().windowBounds, isNull);
  });

  test('播放手势偏好默认值、往返与非法值回退', () {
    final file = p.join(tempDir.path, 'data', 'ui-prefs.json');
    final store = UiPrefsStore(file);
    final defaults = store.load();
    expect(defaults.doubleTapSeekSeconds, 10);
    expect(defaults.doubleTapAreaPercent, 30);
    expect(defaults.holdSpeedRate, 3.0);
    expect(defaults.gestureSeekSwipeSeconds, 180);
    expect(defaults.gestureBrightness, isTrue);
    expect(defaults.gestureVolume, isTrue);
    expect(defaults.gestureSwapVolumeBrightness, isFalse);
    expect(defaults.gestureSwipeSeek, isTrue);
    expect(defaults.gestureLongPressSpeed, isTrue);

    store.saveSync(
      defaults.copyWith(
        doubleTapSeekSeconds: 15,
        doubleTapAreaPercent: 35,
        holdSpeedRate: 2.5,
        gestureSeekSwipeSeconds: 300,
        gestureBrightness: false,
        gestureSwapVolumeBrightness: true,
        gestureSwipeSeek: false,
        gestureLongPressSpeed: false,
      ),
    );
    final loaded = store.load();
    expect(loaded.doubleTapSeekSeconds, 15);
    expect(loaded.doubleTapAreaPercent, 35);
    expect(loaded.holdSpeedRate, 2.5);
    expect(loaded.gestureSeekSwipeSeconds, 300);
    expect(loaded.gestureBrightness, isFalse);
    expect(loaded.gestureVolume, isTrue);
    expect(loaded.gestureSwapVolumeBrightness, isTrue);
    expect(loaded.gestureSwipeSeek, isFalse);
    expect(loaded.gestureLongPressSpeed, isFalse);

    File(file).writeAsStringSync(
      jsonEncode({
        'doubleTapSeekSeconds': 999,
        'doubleTapAreaPercent': 1,
        'holdSpeedRate': 10,
        'gestureSeekSwipeSeconds': -1,
        'gestureBrightness': 'yes',
      }),
    );
    final sanitized = store.load();
    expect(sanitized.doubleTapSeekSeconds, 10);
    expect(sanitized.doubleTapAreaPercent, 30);
    expect(sanitized.holdSpeedRate, 3.0);
    expect(sanitized.gestureSeekSwipeSeconds, 180);
    expect(sanitized.gestureBrightness, isTrue);
  });

  test('手机播放器扩展偏好：默认值、往返、非法回退与按钮归一化', () {
    final file = p.join(tempDir.path, 'data', 'ui-prefs.json');
    final store = UiPrefsStore(file);
    final defaults = store.load();
    expect(defaults.gestureDoubleTapSeek, isTrue);
    expect(defaults.gestureDoubleTapPlay, isTrue);
    expect(defaults.gesturePinchZoom, isTrue);
    expect(defaults.showGestureFeedback, isTrue);
    expect(defaults.playerOrientation, PlayerOrientationMode.landscape);
    expect(defaults.playerAspect, PlayerVideoAspect.fit);
    expect(defaults.playerRepeatMode, PlayerRepeatMode.off);
    expect(defaults.playerShuffle, isFalse);
    expect(defaults.mobilePlayerButtons, kDefaultMobilePlayerButtons);
    expect(defaults.mobilePlayerButtons, contains('more'));

    store.saveSync(
      defaults.copyWith(
        gestureDoubleTapSeek: false,
        gestureDoubleTapPlay: false,
        gesturePinchZoom: false,
        showGestureFeedback: false,
        playerOrientation: PlayerOrientationMode.auto,
        playerAspect: PlayerVideoAspect.r21x9,
        playerRepeatMode: PlayerRepeatMode.one,
        playerShuffle: true,
        mobilePlayerButtons: const [
          'speed',
          'more',
          'mute',
          'speed',
          'not-a-button',
          'aspect',
        ],
      ),
    );
    final loaded = store.load();
    expect(loaded.gestureDoubleTapSeek, isFalse);
    expect(loaded.gestureDoubleTapPlay, isFalse);
    expect(loaded.gesturePinchZoom, isFalse);
    expect(loaded.showGestureFeedback, isFalse);
    expect(loaded.playerOrientation, PlayerOrientationMode.auto);
    expect(loaded.playerAspect, PlayerVideoAspect.r21x9);
    expect(loaded.playerRepeatMode, PlayerRepeatMode.one);
    expect(loaded.playerShuffle, isTrue);
    // 按功能枚举顺序去重排序，未知 id 丢弃，「更多」固定在末尾。
    expect(loaded.mobilePlayerButtons, ['mute', 'speed', 'aspect', 'more']);

    // 缺少「更多」会自动补上；空列表只保留「更多」。
    expect(normalizeMobilePlayerButtons(['lock']), ['lock', 'more']);
    expect(normalizeMobilePlayerButtons([]), ['more']);
    expect(
      normalizeMobilePlayerButtons(kDefaultMobilePlayerButtons),
      kDefaultMobilePlayerButtons,
    );

    // 非法枚举/布尔/按钮列表回退到安全默认值。
    File(file).writeAsStringSync(
      jsonEncode({
        'playerOrientation': 'diagonal',
        'playerAspect': 42,
        'playerRepeatMode': 'bogus',
        'playerShuffle': 'yes',
        'gestureDoubleTapSeek': 'no',
        'gestureDoubleTapPlay': 0,
        'gesturePinchZoom': 1,
        'showGestureFeedback': null,
        'mobilePlayerButtons': ['unknown', 7, 'lock', 'lock'],
      }),
    );
    final sanitized = store.load();
    expect(sanitized.playerOrientation, PlayerOrientationMode.landscape);
    expect(sanitized.playerAspect, PlayerVideoAspect.fit);
    expect(sanitized.playerRepeatMode, PlayerRepeatMode.off);
    expect(sanitized.playerShuffle, isFalse);
    expect(sanitized.gestureDoubleTapSeek, isTrue);
    expect(sanitized.gestureDoubleTapPlay, isTrue);
    expect(sanitized.gesturePinchZoom, isTrue);
    expect(sanitized.showGestureFeedback, isTrue);
    expect(sanitized.mobilePlayerButtons, ['lock', 'more']);
  });
}
