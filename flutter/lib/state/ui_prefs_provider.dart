import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/app_paths.dart';
import '../core/ui_prefs.dart';

final uiPrefsStoreProvider = Provider<UiPrefsStore>(
  (ref) => UiPrefsStore(AppEnv.paths.uiPrefsFile),
);

final uiPrefsProvider = NotifierProvider<UiPrefsNotifier, UiPrefs>(
  UiPrefsNotifier.new,
);

class UiPrefsNotifier extends Notifier<UiPrefs> {
  @override
  UiPrefs build() => ref.read(uiPrefsStoreProvider).load();

  void setTheme(String themeId) {
    if (state.themeId == themeId) return;
    state = state.copyWith(themeId: themeId);
    _persist();
  }

  void setCloseToTray(bool value) {
    if (state.closeToTray == value) return;
    state = state.copyWith(closeToTray: value);
    _persist();
  }

  void setWindowGeometry(WindowBounds bounds, {required bool maximized}) {
    if (state.windowMaximized == maximized && state.windowBounds == bounds) {
      return;
    }
    state = state.copyWith(windowBounds: bounds, windowMaximized: maximized);
    _persist();
  }

  void setLastScanMode(String mode) {
    if (state.lastScanMode == mode) return;
    state = state.copyWith(lastScanMode: mode);
    _persist();
  }

  void setScanPrefs({
    required String mode,
    List<String>? roots,
    required List<String> dirs,
  }) {
    final json = state.toJson();
    json['lastScanMode'] = mode;
    if (roots == null) {
      json.remove('scanRoots');
    } else {
      json['scanRoots'] = List<String>.unmodifiable(roots);
    }
    json['scanDirs'] = List<String>.unmodifiable(dirs);
    state = UiPrefs.fromJson(json);
    _persist();
  }

  void setPlayerMode(PlayerMode mode) {
    if (state.playerMode == mode) return;
    state = state.copyWith(playerMode: mode);
    _persist();
  }

  void setAnime4k({Anime4kMode? mode, Anime4kShaderKind? shader}) {
    final next = state.copyWith(anime4kMode: mode, anime4kShader: shader);
    if (next.anime4kMode == state.anime4kMode &&
        next.anime4kShader == state.anime4kShader) {
      return;
    }
    state = next;
    _persist();
  }

  void setDanmakuEnabled(bool enabled) {
    if (state.danmakuEnabled == enabled) return;
    state = state.copyWith(danmakuEnabled: enabled);
    _persist();
  }

  void setOpSkipSeconds(int seconds) {
    final value = seconds.clamp(5, 600);
    if (state.opSkipSeconds == value) return;
    state = state.copyWith(opSkipSeconds: value);
    _persist();
  }

  void setPlayerVolume(double volume) {
    if (!volume.isFinite) return;
    final value = (volume.clamp(0.0, 100.0) * 10).round() / 10;
    if ((state.playerVolume - value).abs() < 0.05) return;
    state = state.copyWith(playerVolume: value);
    _persist();
  }

  void setPlayerGestures({
    int? doubleTapSeekSeconds,
    int? doubleTapAreaPercent,
    double? holdSpeedRate,
    int? gestureSeekSwipeSeconds,
    bool? gestureDoubleTapSeek,
    bool? gestureDoubleTapPlay,
    bool? gesturePinchZoom,
    bool? gestureBrightness,
    bool? gestureVolume,
    bool? gestureSwapVolumeBrightness,
    bool? gestureSwipeSeek,
    bool? gestureLongPressSpeed,
    bool? showGestureFeedback,
  }) {
    final next = state.copyWith(
      doubleTapSeekSeconds: doubleTapSeekSeconds?.clamp(5, 30).toInt(),
      doubleTapAreaPercent: doubleTapAreaPercent?.clamp(20, 40).toInt(),
      holdSpeedRate: holdSpeedRate?.clamp(2.0, 4.0).toDouble(),
      gestureSeekSwipeSeconds: gestureSeekSwipeSeconds?.clamp(60, 600).toInt(),
      gestureDoubleTapSeek: gestureDoubleTapSeek,
      gestureDoubleTapPlay: gestureDoubleTapPlay,
      gesturePinchZoom: gesturePinchZoom,
      gestureBrightness: gestureBrightness,
      gestureVolume: gestureVolume,
      gestureSwapVolumeBrightness: gestureSwapVolumeBrightness,
      gestureSwipeSeek: gestureSwipeSeek,
      gestureLongPressSpeed: gestureLongPressSpeed,
      showGestureFeedback: showGestureFeedback,
    );
    if (next.doubleTapSeekSeconds == state.doubleTapSeekSeconds &&
        next.doubleTapAreaPercent == state.doubleTapAreaPercent &&
        next.holdSpeedRate == state.holdSpeedRate &&
        next.gestureSeekSwipeSeconds == state.gestureSeekSwipeSeconds &&
        next.gestureDoubleTapSeek == state.gestureDoubleTapSeek &&
        next.gestureDoubleTapPlay == state.gestureDoubleTapPlay &&
        next.gesturePinchZoom == state.gesturePinchZoom &&
        next.gestureBrightness == state.gestureBrightness &&
        next.gestureVolume == state.gestureVolume &&
        next.gestureSwapVolumeBrightness == state.gestureSwapVolumeBrightness &&
        next.gestureSwipeSeek == state.gestureSwipeSeek &&
        next.gestureLongPressSpeed == state.gestureLongPressSpeed &&
        next.showGestureFeedback == state.showGestureFeedback) {
      return;
    }
    state = next;
    _persist();
  }

  void setPlayerOrientation(PlayerOrientationMode mode) {
    if (state.playerOrientation == mode) return;
    state = state.copyWith(playerOrientation: mode);
    _persist();
  }

  void setPlayerAspect(PlayerVideoAspect aspect) {
    if (state.playerAspect == aspect) return;
    state = state.copyWith(playerAspect: aspect);
    _persist();
  }

  void setPlayerRepeatMode(PlayerRepeatMode mode) {
    if (state.playerRepeatMode == mode) return;
    state = state.copyWith(playerRepeatMode: mode);
    _persist();
  }

  void setPlayerShuffle(bool enabled) {
    if (state.playerShuffle == enabled) return;
    state = state.copyWith(playerShuffle: enabled);
    _persist();
  }

  void setMobilePlayerButton(String id, bool enabled) {
    final current = state.mobilePlayerButtons.toSet();
    if (id == MobilePlayerButton.more.id) return;
    if (enabled) {
      current.add(id);
    } else {
      current.remove(id);
    }
    final next = normalizeMobilePlayerButtons(current);
    if (next.length == state.mobilePlayerButtons.length &&
        next.every(state.mobilePlayerButtons.contains)) {
      return;
    }
    state = state.copyWith(mobilePlayerButtons: next);
    _persist();
  }

  void resetMobilePlayerButtons() {
    if (state.mobilePlayerButtons.length ==
            kDefaultMobilePlayerButtons.length &&
        state.mobilePlayerButtons.every(kDefaultMobilePlayerButtons.contains)) {
      return;
    }
    state = state.copyWith(mobilePlayerButtons: kDefaultMobilePlayerButtons);
    _persist();
  }

  void setDanmakuStyle({
    bool? enabled,
    double? opacity,
    double? fontSize,
    double? area,
    double? speed,
    List<String>? blockWords,
    List<String>? blockRegex,
    bool? scroll,
    bool? top,
    bool? bottom,
    bool? special,
    bool? stroke,
    double? strokeWidth,
    int? fontWeight,
    double? lineHeight,
    double? staticDuration,
    bool? followSpeed,
    bool? massive,
    bool? safeArea,
    double? timeOffset,
    double? marginTop,
    double? marginBottom,
  }) {
    state = state.copyWith(
      danmakuEnabled: enabled,
      danmakuOpacity: opacity?.clamp(0.1, 1.0).toDouble(),
      danmakuFontSize: fontSize?.clamp(10.0, 48.0).toDouble(),
      danmakuArea: area?.clamp(0.1, 1.0).toDouble(),
      danmakuSpeed: speed?.clamp(3.0, 30.0).toDouble(),
      danmakuBlockWords: blockWords == null
          ? null
          : List<String>.unmodifiable([
              for (final w in blockWords)
                if (w.trim().isNotEmpty) w.trim(),
            ]),
      danmakuBlockRegex: blockRegex == null
          ? null
          : List<String>.unmodifiable([
              for (final w in blockRegex)
                if (w.trim().isNotEmpty) w.trim(),
            ]),
      danmakuScroll: scroll,
      danmakuTop: top,
      danmakuBottom: bottom,
      danmakuSpecial: special,
      danmakuStroke: stroke,
      danmakuStrokeWidth: strokeWidth?.clamp(0.0, 8.0).toDouble(),
      danmakuFontWeight: fontWeight?.clamp(0, 8),
      danmakuLineHeight: lineHeight?.clamp(1.0, 3.0).toDouble(),
      danmakuStaticDuration: staticDuration?.clamp(1.0, 30.0).toDouble(),
      danmakuFollowSpeed: followSpeed,
      danmakuMassive: massive,
      danmakuSafeArea: safeArea,
      danmakuTimeOffset: timeOffset?.clamp(-60.0, 60.0).toDouble(),
      danmakuMarginTop: marginTop?.clamp(0.0, 300.0).toDouble(),
      danmakuMarginBottom: marginBottom?.clamp(0.0, 300.0).toDouble(),
    );
    _persist();
  }

  void setSubtitleStyle({
    String? font,
    double? fontSize,
    double? scale,
    String? color,
    double? outlineSize,
    String? outlineColor,
    double? blur,
    int? marginY,
    bool? overrideAss,
    String? autoLoad,
  }) {
    String? normHex(String? value) {
      if (value == null) return null;
      final v = value.replaceFirst('#', '').trim().toUpperCase();
      return RegExp(r'^[0-9A-F]{6}$').hasMatch(v) ? v : null;
    }

    final nextFont = font?.trim().isEmpty == false ? font!.trim() : null;
    final next = state.copyWith(
      subtitleFont: nextFont,
      subtitleFontSize: fontSize?.clamp(10.0, 200.0).toDouble(),
      subtitleScale: scale?.clamp(0.25, 4.0).toDouble(),
      subtitleColor: normHex(color),
      subtitleOutlineSize: outlineSize?.clamp(0.0, 20.0).toDouble(),
      subtitleOutlineColor: normHex(outlineColor),
      subtitleBlur: blur?.clamp(0.0, 20.0).toDouble(),
      subtitleMarginY: marginY?.clamp(0, 400),
      subtitleOverrideAss: overrideAss,
      subtitleAutoLoad:
          autoLoad != null && UiPrefs.subtitleAutoLoadModes.contains(autoLoad)
          ? autoLoad
          : null,
    );
    if (next.subtitleFont == state.subtitleFont &&
        next.subtitleFontSize == state.subtitleFontSize &&
        next.subtitleScale == state.subtitleScale &&
        next.subtitleColor == state.subtitleColor &&
        next.subtitleOutlineSize == state.subtitleOutlineSize &&
        next.subtitleOutlineColor == state.subtitleOutlineColor &&
        next.subtitleBlur == state.subtitleBlur &&
        next.subtitleMarginY == state.subtitleMarginY &&
        next.subtitleOverrideAss == state.subtitleOverrideAss &&
        next.subtitleAutoLoad == state.subtitleAutoLoad) {
      return;
    }
    state = next;
    _persist();
  }

  void _persist() {
    try {
      ref.read(uiPrefsStoreProvider).saveSync(state);
    } catch (_) {
      // 偏好写入失败不影响正在进行的操作。
    }
  }
}
