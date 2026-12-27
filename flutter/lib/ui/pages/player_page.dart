import 'dart:async';
import 'dart:convert';

import 'package:canvas_danmaku/canvas_danmaku.dart' as danmaku;
import 'package:flutter/gestures.dart'
    show
        PointerDownEvent,
        PointerMoveEvent,
        PointerScrollEvent,
        PointerSignalEvent;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import '../../core/format.dart';
import '../../core/platform.dart';
import '../../core/ui_prefs.dart';
import '../../data/models.dart';
import '../../data/player/danmaku_prefetch.dart';
import '../../data/player/danmaku_service.dart';
import '../../services/device_controls.dart';
import '../../services/player/player_engine.dart';
import '../../services/window_service.dart';
import '../../state/embedded_player_provider.dart';
import '../../state/library_providers.dart';
import '../../state/media_source_provider.dart';
import '../../state/toast_provider.dart';
import '../../state/ui_prefs_provider.dart';
import '../../theme/archive_theme.dart';
import '../widgets/archive_chip.dart';
import '../widgets/archive_controls.dart';
import '../widgets/player_settings_dialogs.dart';

class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({super.key});

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends ConsumerState<PlayerPage> {
  final FocusNode _focus = FocusNode(debugLabel: 'player-page');
  Timer? _hideTimer;
  Timer? _actionOsdTimer;
  Timer? _playOsdTimer;
  Timer? _rightHoldTimer;
  bool _controlsVisible = true;
  bool _fullscreen = false;
  bool _drawerOpen = false;
  bool _actionOsdVisible = false;
  bool _actionOsdGesture = false;
  IconData _actionOsdIcon = Symbols.volume_up_rounded;
  String _actionOsdLabel = '100%';
  double? _actionOsdProgress;
  IconData? _playOsdIcon;
  bool _rightKeyDown = false;
  bool _tempRateActive = false;
  bool _tempRateFromGesture = false;
  double? _tempRateBase;
  double _tempRateTarget = 3.0;
  double _holdStartY = 0;
  bool _holdSpeedAdjusted = false;
  double _brightness = 1.0;
  double _softwareBrightness = 1.0;
  Size _mobileSurfaceSize = Size.zero;
  final Map<int, Offset> _pointers = {};
  bool _pinchActive = false;
  double _pinchStartDistance = 0;
  double _pinchStartZoom = 1.0;
  double _pinchZoom = 1.0;
  Timer? _tapTimer;
  Timer? _tapSequenceTimer;
  Timer? _seekRippleTimer;
  Timer? _loopSeekTimer;
  Timer? _sleepTimer;
  int _tapCount = 0;
  String _tapZone = '';
  Duration? _multiTapTarget;
  int _multiTapTotalSeconds = 0;
  bool _seekRippleVisible = false;
  bool _seekRippleForward = true;
  String _seekRippleLabel = '';
  bool _controlsLocked = false;
  Duration? _loopA;
  Duration? _loopB;
  bool _loopRewinding = false;
  String? _panMode;
  Offset _panAccum = Offset.zero;
  double _panStartX = 0;
  Duration _panStartPos = Duration.zero;
  Duration? _pendingSeekTarget;
  double _panStartVolume = 100;
  double _panStartBrightness = 1.0;
  double _panLastVolume = 100;
  DateTime _lastHoverBump = DateTime.fromMillisecondsSinceEpoch(0);
  WindowService? _windowService;
  DeviceControls? _deviceControls;
  EmbeddedPlayerNotifier? _playerNotifier;
  PlayerEngine? _videoEngine;
  Widget? _videoWidget;

  @override
  void initState() {
    super.initState();
    try {
      _deviceControls = ref.read(deviceControlsProvider);
      _playerNotifier = ref.read(embeddedPlayerProvider.notifier);
    } catch (_) {}
    if (isMobilePlatform) {
      _applyOrientation(ref.read(uiPrefsProvider).playerOrientation);
      unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
      );
    }
    if (_deviceControls?.isSupported == true) {
      unawaited(_loadNativeBrightness());
    }
    try {
      _windowService = ref.read(windowServiceProvider);
    } catch (_) {}
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focus.requestFocus();
      _bumpHideTimer();
    });
  }

  void _applyOrientation(PlayerOrientationMode mode) {
    if (!isMobilePlatform) return;
    final orientations = switch (mode) {
      PlayerOrientationMode.landscape => const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ],
      PlayerOrientationMode.portrait => const [DeviceOrientation.portraitUp],
      PlayerOrientationMode.auto => const <DeviceOrientation>[],
    };
    unawaited(SystemChrome.setPreferredOrientations(orientations));
  }

  Future<void> _loadNativeBrightness() async {
    final controls = _deviceControls;
    if (controls == null || !controls.isSupported) return;
    final value = await controls.getBrightness();
    if (!mounted || value == null) return;
    setState(() {
      _brightness = value;
      _softwareBrightness = 1.0;
    });
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _actionOsdTimer?.cancel();
    _playOsdTimer?.cancel();
    _rightHoldTimer?.cancel();
    _tapTimer?.cancel();
    _tapSequenceTimer?.cancel();
    _seekRippleTimer?.cancel();
    _loopSeekTimer?.cancel();
    _sleepTimer?.cancel();
    if (_tempRateActive) {
      final base = _tempRateBase ?? 1.0;
      _tempRateActive = false;
      _tempRateBase = null;
      unawaited(_playerNotifier?.setRate(base) ?? Future<void>.value());
    }
    _focus.dispose();
    if (_fullscreen) {
      _windowService?.setFullScreen(false);
    }
    if (isMobilePlatform) {
      unawaited(SystemChrome.setPreferredOrientations(const []));
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    if (_deviceControls?.isSupported == true) {
      unawaited(_deviceControls?.resetBrightness());
    }
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // 控制层显隐 / 全屏 / 导航
  // ---------------------------------------------------------------------------

  void _bumpHideTimer() {
    _hideTimer?.cancel();
    final delay = isMobilePlatform
        ? const Duration(milliseconds: 3000)
        : const Duration(milliseconds: 1300);
    _hideTimer = Timer(delay, () {
      if (!mounted || _drawerOpen) return;
      if (_controlsVisible) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _showControls() {
    if (!mounted) return;
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _bumpHideTimer();
  }

  void _toggleControls() {
    if (_controlsVisible) {
      _hideTimer?.cancel();
      setState(() => _controlsVisible = false);
    } else {
      _showControls();
    }
  }

  void _handleHover(PointerHoverEvent event) {
    if (_drawerOpen) return;
    if (!_controlsVisible) {
      _showControls();
      return;
    }
    final now = DateTime.now();
    if (now.difference(_lastHoverBump).inMilliseconds > 300) {
      _lastHoverBump = now;
      _bumpHideTimer();
    }
  }

  void _handleExit(PointerExitEvent event) {
    if (_drawerOpen) return;
    _hideTimer?.cancel();
    if (_controlsVisible) {
      setState(() => _controlsVisible = false);
    }
  }

  void _setFullscreen(bool value) {
    if (_fullscreen == value) return;
    setState(() => _fullscreen = value);
    _windowService?.setFullScreen(value);
  }

  void _toggleFullscreen() {
    _setFullscreen(!_fullscreen);
    _showControls();
  }

  void _flashPlayOsd(IconData icon) {
    _playOsdTimer?.cancel();
    if (mounted) {
      setState(() => _playOsdIcon = icon);
    }
    _playOsdTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) {
        setState(() => _playOsdIcon = null);
      }
    });
  }

  void _togglePlayWithFeedback() {
    final wasPlaying = ref.read(embeddedPlayerProvider).playing;
    final mobile = ref.read(mobileUiProvider);
    final controlsWereVisible = _controlsVisible;
    unawaited(ref.read(embeddedPlayerProvider.notifier).togglePlay());
    if (!mobile) {
      // 桌面端统一用控制层里的中央播放键反馈：隐藏时短暂唤出控制层，不再叠加独立 OSD。
      _showControls();
      return;
    }
    if (controlsWereVisible) {
      _bumpHideTimer();
    } else {
      _flashPlayOsd(
        wasPlaying ? Symbols.pause_rounded : Symbols.play_arrow_rounded,
      );
    }
  }

  static String _formatRate(double rate) {
    if ((rate - rate.roundToDouble()).abs() < 0.001) {
      return rate.toStringAsFixed(1);
    }
    return rate
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  void _showActionOsd({
    required IconData icon,
    required String label,
    double? progress,
    Duration duration = const Duration(milliseconds: 1200),
    bool gesture = false,
  }) {
    _actionOsdTimer?.cancel();
    if (!mounted) return;
    if (gesture && !ref.read(uiPrefsProvider).showGestureFeedback) {
      if (_actionOsdVisible) {
        setState(() {
          _actionOsdVisible = false;
          _actionOsdGesture = false;
        });
      }
      return;
    }
    setState(() {
      _actionOsdIcon = icon;
      _actionOsdLabel = label;
      _actionOsdProgress = progress;
      _actionOsdVisible = true;
      _actionOsdGesture = gesture;
    });
    _actionOsdTimer = Timer(duration, () {
      if (mounted) {
        setState(() {
          _actionOsdVisible = false;
          _actionOsdGesture = false;
        });
      }
    });
  }

  void _dismissActionOsdAfter(Duration delay) {
    _actionOsdTimer?.cancel();
    if (!mounted) return;
    _actionOsdTimer = Timer(delay, () {
      if (mounted) {
        setState(() {
          _actionOsdVisible = false;
          _actionOsdGesture = false;
        });
      }
    });
  }

  void _hideActionOsd() {
    _actionOsdTimer?.cancel();
    _actionOsdTimer = null;
    if (!mounted) return;
    if (_actionOsdVisible || _actionOsdGesture) {
      setState(() {
        _actionOsdVisible = false;
        _actionOsdGesture = false;
      });
    }
  }

  void _showVolumeOsd(double volume) {
    final icon = volume <= 0
        ? Symbols.volume_off_rounded
        : (volume < 50
              ? Symbols.volume_down_rounded
              : Symbols.volume_up_rounded);
    _showActionOsd(
      icon: icon,
      label: '${volume.round()}%',
      progress: (volume / 100).clamp(0.0, 1.0).toDouble(),
      duration: const Duration(milliseconds: 1200),
    );
  }

  void _adjustVolumeBy(double delta) {
    final current = ref.read(embeddedPlayerProvider).volume;
    final next = (current + delta).clamp(0.0, 100.0).toDouble();
    if (next != current) {
      unawaited(ref.read(embeddedPlayerProvider.notifier).setVolume(next));
    }
    if (!ref.read(mobileUiProvider)) _showVolumeOsd(next);
  }

  void _seekWithOsd(int seconds) {
    _showControls();
    unawaited(
      ref
          .read(embeddedPlayerProvider.notifier)
          .seekBy(Duration(seconds: seconds)),
    );
    _showActionOsd(
      icon: seconds < 0
          ? Symbols.fast_rewind_rounded
          : Symbols.fast_forward_rounded,
      label: seconds < 0 ? '后退 ${-seconds} 秒' : '前进 $seconds 秒',
      duration: const Duration(milliseconds: 850),
    );
  }

  void _beginTempSpeed({double boostRate = 3.0, bool gesture = false}) {
    if (_tempRateActive || !mounted) return;
    final base = ref.read(embeddedPlayerProvider).rate;
    // 长按右方向键 / 长按画面：临时切到目标倍速；若当前倍速已经不低于目标则保持原速。
    final boosted = base < boostRate ? boostRate : base;
    final boostLabel = '${_formatRate(boosted)}×${gesture ? '' : ' 快进中'}';
    if (boosted <= base + 0.001) {
      _showActionOsd(
        icon: Symbols.fast_forward_rounded,
        label: boostLabel,
        duration: const Duration(milliseconds: 900),
        gesture: gesture,
      );
      return;
    }
    _tempRateBase = base;
    _tempRateTarget = boosted;
    _tempRateActive = true;
    _tempRateFromGesture = gesture;
    unawaited(ref.read(embeddedPlayerProvider.notifier).setRate(boosted));
    _showActionOsd(
      icon: Symbols.fast_forward_rounded,
      label: boostLabel,
      duration: const Duration(minutes: 5),
      gesture: gesture,
    );
  }

  void _endRightHold({bool seekOnShort = true}) {
    _rightHoldTimer?.cancel();
    _rightHoldTimer = null;
    final wasDown = _rightKeyDown;
    _rightKeyDown = false;
    _holdSpeedAdjusted = false;
    if (_tempRateActive) {
      final base = _tempRateBase ?? 1.0;
      final fromGesture = _tempRateFromGesture;
      _tempRateActive = false;
      _tempRateFromGesture = false;
      _tempRateBase = null;
      unawaited(ref.read(embeddedPlayerProvider.notifier).setRate(base));
      _showActionOsd(
        icon: Symbols.speed_rounded,
        label: '${_formatRate(base)}×',
        duration: const Duration(milliseconds: 900),
        gesture: fromGesture,
      );
      return;
    }
    if (wasDown && seekOnShort) {
      _seekWithOsd(5);
    }
  }

  Future<void> _skipOp(int seconds) async {
    final st = ref.read(embeddedPlayerProvider);
    var target = Duration(seconds: seconds);
    final duration = st.duration;
    if (duration > const Duration(seconds: 1) && target >= duration) {
      target = duration - const Duration(seconds: 1);
    }
    if (target < Duration.zero) target = Duration.zero;
    await ref.read(embeddedPlayerProvider.notifier).seek(target);
    if (!mounted) return;
    _showActionOsd(
      icon: Symbols.fast_forward_rounded,
      label: '跳过 OP · ${fmtTime(target.inSeconds)}',
      duration: const Duration(milliseconds: 1200),
    );
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (_drawerOpen) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;
    _adjustVolumeBy(dy < 0 ? 5 : -5);
  }

  // ---------------------------------------------------------------------------
  // 手机手势：连点多段快进/暂停、横向拖动进度、左右半屏亮度/音量、长按变速、锁定防误触
  // ---------------------------------------------------------------------------

  void _resetTapSequence() {
    _tapTimer?.cancel();
    _tapTimer = null;
    _tapSequenceTimer?.cancel();
    _tapSequenceTimer = null;
    _tapCount = 0;
    _tapZone = '';
    _multiTapTarget = null;
    _multiTapTotalSeconds = 0;
  }

  void _startTapSequenceTimer() {
    _tapSequenceTimer?.cancel();
    _tapSequenceTimer = Timer(const Duration(milliseconds: 650), () {
      _tapSequenceTimer = null;
      _resetTapSequence();
    });
  }

  void _showSeekRipple({required bool forward, required int seconds}) {
    _seekRippleTimer?.cancel();
    if (!mounted) return;
    if (!ref.read(uiPrefsProvider).showGestureFeedback) {
      if (_seekRippleVisible) setState(() => _seekRippleVisible = false);
      return;
    }
    setState(() {
      _seekRippleVisible = true;
      _seekRippleForward = forward;
      _seekRippleLabel = '${forward ? '+' : '-'}$seconds';
    });
    _seekRippleTimer = Timer(const Duration(milliseconds: 750), () {
      if (mounted) setState(() => _seekRippleVisible = false);
    });
  }

  void _scheduleSingleTapToggle(String zone) {
    _resetTapSequence();
    _tapCount = 1;
    _tapZone = zone;
    _tapTimer = Timer(const Duration(milliseconds: 280), () {
      _tapTimer = null;
      if (!mounted || _controlsLocked) return;
      final wasSingle = _tapCount == 1;
      _resetTapSequence();
      if (wasSingle) _toggleControls();
    });
  }

  void _handleMobileTapUp(TapUpDetails details) {
    if (_controlsLocked || _pinchActive || _pointers.length > 1) return;
    final width = _mobileSurfaceSize.width;
    if (width <= 0) return;
    final prefs = ref.read(uiPrefsProvider);
    final area = (prefs.doubleTapAreaPercent / 100.0).clamp(0.20, 0.40);
    final x = details.localPosition.dx;
    final zone = x < width * area
        ? 'left'
        : (x > width * (1 - area) ? 'right' : 'center');
    // 关闭左右双击跳转后，双击暂停/继续扩展到整个画面（含左右判定区）。
    String? effectiveZone;
    if (zone == 'center') {
      if (prefs.gestureDoubleTapPlay) effectiveZone = 'center';
    } else if (prefs.gestureDoubleTapSeek) {
      effectiveZone = zone;
    } else if (prefs.gestureDoubleTapPlay) {
      effectiveZone = 'center';
    }
    if (effectiveZone == null) {
      _scheduleSingleTapToggle(zone);
      return;
    }
    if (_tapCount == 1 && _tapZone == effectiveZone) {
      _tapTimer?.cancel();
      _tapTimer = null;
      _tapCount = 2;
      _onMultiTap(effectiveZone, isStart: true);
      if (effectiveZone != 'center') _startTapSequenceTimer();
      return;
    }
    if (_tapCount >= 2 && _tapZone == effectiveZone) {
      _tapCount++;
      _onMultiTap(effectiveZone, isStart: false);
      if (effectiveZone != 'center') _startTapSequenceTimer();
      return;
    }
    _resetTapSequence();
    _tapCount = 1;
    _tapZone = effectiveZone;
    _tapTimer = Timer(const Duration(milliseconds: 280), () {
      _tapTimer = null;
      if (!mounted || _controlsLocked) return;
      final wasSingle = _tapCount == 1;
      _resetTapSequence();
      if (wasSingle) _toggleControls();
    });
  }

  void _onMultiTap(String zone, {required bool isStart}) {
    if (zone == 'center') {
      if (isStart) _togglePlayWithFeedback();
      _resetTapSequence();
      return;
    }
    final prefs = ref.read(uiPrefsProvider);
    final step = prefs.doubleTapSeekSeconds;
    final forward = zone == 'right';
    final st = ref.read(embeddedPlayerProvider);
    final base = isStart ? st.position : (_multiTapTarget ?? st.position);
    var target = base + Duration(seconds: forward ? step : -step);
    if (target < Duration.zero) target = Duration.zero;
    if (st.duration > Duration.zero && target > st.duration) {
      target = st.duration;
    }
    _multiTapTarget = target;
    _multiTapTotalSeconds = isStart ? step : _multiTapTotalSeconds + step;
    unawaited(ref.read(embeddedPlayerProvider.notifier).seek(target));
    _showSeekRipple(forward: forward, seconds: _multiTapTotalSeconds);
  }

  void _handleMobilePanStart(DragStartDetails details) {
    _panMode = null;
    _panAccum = Offset.zero;
    _pendingSeekTarget = null;
    if (_controlsLocked || _pinchActive || _pointers.length > 1) return;
    final st = ref.read(embeddedPlayerProvider);
    _panStartX = details.localPosition.dx;
    _panStartPos = st.position;
    _panStartVolume = st.volume;
    _panLastVolume = st.volume;
    _panStartBrightness = _brightness;
  }

  void _handleMobilePanUpdate(DragUpdateDetails details) {
    if (_controlsLocked || _pinchActive || _pointers.length > 1) return;
    _panAccum += details.delta;
    final size = _mobileSurfaceSize;
    final width = size.width <= 0 ? 800.0 : size.width;
    final height = size.height <= 0 ? 400.0 : size.height;
    if (_panMode == null) {
      if (_panAccum.dx.abs() < 6 && _panAccum.dy.abs() < 6) return;
      final prefs = ref.read(uiPrefsProvider);
      if (_panAccum.dx.abs() >= _panAccum.dy.abs()) {
        _panMode = prefs.gestureSwipeSeek ? 'seek' : 'none';
      } else {
        final brightnessOn = prefs.gestureBrightness;
        final volumeOn = prefs.gestureVolume;
        if (brightnessOn && volumeOn) {
          final leftIsVolume = prefs.gestureSwapVolumeBrightness;
          final isLeft = _panStartX < width / 2;
          _panMode = (isLeft == leftIsVolume) ? 'volume' : 'brightness';
        } else if (volumeOn) {
          _panMode = 'volume';
        } else if (brightnessOn) {
          _panMode = 'brightness';
        } else {
          _panMode = 'none';
        }
      }
    }
    if (_panMode == 'seek') {
      final st = ref.read(embeddedPlayerProvider);
      final duration = st.duration;
      if (duration <= Duration.zero) return;
      final swipeSeconds = ref.read(uiPrefsProvider).gestureSeekSwipeSeconds;
      var target =
          _panStartPos +
          Duration(
            milliseconds: ((_panAccum.dx / width) * swipeSeconds * 1000)
                .round(),
          );
      if (target < Duration.zero) target = Duration.zero;
      if (target > duration) target = duration;
      _pendingSeekTarget = target;
      final deltaSec =
          ((target.inMilliseconds - _panStartPos.inMilliseconds) / 1000)
              .round();
      final deltaLabel = deltaSec > 0 ? '+$deltaSec 秒' : '$deltaSec 秒';
      _showActionOsd(
        icon: deltaSec < 0
            ? Symbols.fast_rewind_rounded
            : Symbols.fast_forward_rounded,
        label: '$deltaLabel · ${fmtTime(target.inSeconds)}',
        progress: duration.inMilliseconds > 0
            ? (target.inMilliseconds / duration.inMilliseconds)
                  .clamp(0.0, 1.0)
                  .toDouble()
            : null,
        duration: const Duration(minutes: 5),
        gesture: true,
      );
    } else if (_panMode == 'volume') {
      final next = (_panStartVolume - (_panAccum.dy / height) * 100.0)
          .clamp(0.0, 100.0)
          .toDouble();
      if ((next - _panLastVolume).abs() >= 0.5) {
        _panLastVolume = next;
        unawaited(
          ref
              .read(embeddedPlayerProvider.notifier)
              .setVolume(next.roundToDouble()),
        );
      }
    } else if (_panMode == 'brightness') {
      final next = (_panStartBrightness - (_panAccum.dy / height) * 1.1)
          .clamp(0.0, 1.0)
          .toDouble();
      if (mounted) setState(() => _brightness = next);
      final native = _deviceControls;
      if (native != null && native.isSupported) {
        unawaited(
          native.setBrightness(next).then((ok) {
            if (!mounted) return;
            if (!ok) {
              setState(() => _softwareBrightness = next);
            } else if (_softwareBrightness < 0.999) {
              setState(() => _softwareBrightness = 1.0);
            }
          }),
        );
      } else if (mounted) {
        setState(() => _softwareBrightness = next);
      }
      _showActionOsd(
        icon: Symbols.brightness_6_rounded,
        label: '${(next * 100).round()}%',
        progress: next,
        duration: const Duration(minutes: 5),
        gesture: true,
      );
    }
  }

  void _handleMobilePanEnd([DragEndDetails? _]) {
    if (_panMode == 'seek') {
      final target = _pendingSeekTarget;
      if (target != null) {
        unawaited(ref.read(embeddedPlayerProvider.notifier).seek(target));
      }
    }
    final endedMode = _panMode;
    _panMode = null;
    _pendingSeekTarget = null;
    if (endedMode == 'seek' ||
        endedMode == 'brightness' ||
        endedMode == 'volume') {
      if (_actionOsdVisible) {
        _dismissActionOsdAfter(const Duration(milliseconds: 600));
      }
    }
  }

  double _pointerDistance() {
    if (_pointers.length < 2) return 0;
    final pts = _pointers.values.take(2).toList(growable: false);
    return (pts[0] - pts[1]).distance;
  }

  void _handleSurfacePointerDown(PointerDownEvent event) {
    if (_controlsLocked) return;
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 2) {
      final prefs = ref.read(uiPrefsProvider);
      if (!prefs.gesturePinchZoom) return;
      _pinchActive = true;
      _panMode = null;
      _pendingSeekTarget = null;
      _pinchStartDistance = _pointerDistance();
      _pinchStartZoom = ref.read(embeddedPlayerProvider).videoZoom;
      _pinchZoom = _pinchStartZoom;
    }
  }

  void _handleSurfacePointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.localPosition;
    if (!_pinchActive || _pointers.length < 2) return;
    if (_pinchStartDistance <= 8) return;
    final distance = _pointerDistance();
    if (distance <= 0) return;
    final next = (_pinchStartZoom * (distance / _pinchStartDistance))
        .clamp(1.0, 3.0)
        .toDouble();
    if ((next - _pinchZoom).abs() < 0.005) return;
    _pinchZoom = next;
    unawaited(ref.read(embeddedPlayerProvider.notifier).setVideoZoom(next));
    _showActionOsd(
      icon: Symbols.zoom_in_rounded,
      label: '${(next * 100).round()}%',
      progress: ((next - 1.0) / 2.0).clamp(0.0, 1.0).toDouble(),
      duration: const Duration(minutes: 5),
      gesture: true,
    );
  }

  void _handleSurfacePointerEnd(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (_pointers.isNotEmpty) return;
    if (_pinchActive) {
      _pinchActive = false;
      if (_actionOsdVisible) {
        _dismissActionOsdAfter(const Duration(milliseconds: 600));
      }
    }
  }

  void _handleMobileLongPressStart(LongPressStartDetails details) {
    if (_controlsLocked || _pinchActive || _pointers.length > 1) return;
    _holdStartY = details.localPosition.dy;
    _holdSpeedAdjusted = false;
    final prefs = ref.read(uiPrefsProvider);
    if (!prefs.gestureLongPressSpeed) return;
    _beginTempSpeed(boostRate: prefs.holdSpeedRate, gesture: true);
  }

  void _handleMobileLongPressMove(LongPressMoveUpdateDetails details) {
    if (_controlsLocked || !_tempRateActive) return;
    final dy = _holdStartY - details.localPosition.dy;
    if (!_holdSpeedAdjusted && dy.abs() < 16) return;
    _holdSpeedAdjusted = true;
    const presets = <double>[
      0.25,
      0.5,
      0.75,
      1.0,
      1.25,
      1.5,
      1.75,
      2.0,
      2.5,
      3.0,
      4.0,
    ];
    var startIdx = 0;
    for (var i = 0; i < presets.length; i++) {
      if ((presets[i] - _tempRateTarget).abs() <
          (presets[startIdx] - _tempRateTarget).abs()) {
        startIdx = i;
      }
    }
    final steps = (dy / 34).round();
    final idx = (startIdx + steps).clamp(0, presets.length - 1);
    final next = presets[idx];
    if ((ref.read(embeddedPlayerProvider).rate - next).abs() > 0.001) {
      unawaited(ref.read(embeddedPlayerProvider.notifier).setRate(next));
    }
    _showActionOsd(
      icon: Symbols.speed_rounded,
      label: '${_formatRate(next)}×',
      duration: const Duration(minutes: 5),
      gesture: true,
    );
  }

  void _lockControls() {
    if (!mounted) return;
    _hideTimer?.cancel();
    _actionOsdTimer?.cancel();
    _actionOsdTimer = null;
    _resetTapSequence();
    _panMode = null;
    _pendingSeekTarget = null;
    _seekRippleTimer?.cancel();
    _pinchActive = false;
    _pointers.clear();
    if (_tempRateActive) {
      final base = _tempRateBase ?? 1.0;
      _tempRateActive = false;
      _tempRateFromGesture = false;
      _tempRateBase = null;
      _holdSpeedAdjusted = false;
      unawaited(ref.read(embeddedPlayerProvider.notifier).setRate(base));
    }
    setState(() {
      _controlsLocked = true;
      _controlsVisible = false;
      _seekRippleVisible = false;
      _actionOsdVisible = false;
      _actionOsdGesture = false;
    });
  }

  void _unlockControls() {
    if (!mounted) return;
    setState(() => _controlsLocked = false);
    _showControls();
  }

  void _handleAbLoop() {
    final st = ref.read(embeddedPlayerProvider);
    final pos = st.position;
    if (_loopA == null) {
      setState(() {
        _loopA = pos;
        _loopB = null;
        _loopRewinding = false;
      });
      _showActionOsd(
        icon: Symbols.repeat_one_rounded,
        label: 'A ${fmtTime(pos.inSeconds)}',
        duration: const Duration(milliseconds: 1200),
      );
      return;
    }
    if (_loopB == null) {
      final a = _loopA!;
      if (pos <= a + const Duration(milliseconds: 500)) {
        ref.read(toastProvider.notifier).show('B 点需要晚于 A 点');
        return;
      }
      setState(() => _loopB = pos);
      _showActionOsd(
        icon: Symbols.repeat_rounded,
        label: 'A-B ${fmtTime(a.inSeconds)}–${fmtTime(pos.inSeconds)}',
        duration: const Duration(milliseconds: 1400),
      );
      return;
    }
    setState(() {
      _loopA = null;
      _loopB = null;
      _loopRewinding = false;
    });
    _loopSeekTimer?.cancel();
    _showActionOsd(
      icon: Symbols.repeat_rounded,
      label: 'A-B 已关闭',
      duration: const Duration(milliseconds: 1000),
    );
  }

  Future<void> _openSleepTimer() async {
    _showControls();
    final minutes = await showPlayerSleepTimerDialog(context);
    if (!mounted || minutes == null) return;
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (minutes <= 0) {
      setState(() {});
      _showActionOsd(
        icon: Symbols.schedule_rounded,
        label: '已关闭定时关闭',
        duration: const Duration(milliseconds: 1200),
      );
      return;
    }
    _sleepTimer = Timer(Duration(minutes: minutes), () {
      _sleepTimer = null;
      if (!mounted) return;
      unawaited(ref.read(embeddedPlayerProvider.notifier).pause());
      _showActionOsd(
        icon: Symbols.schedule_rounded,
        label: '定时关闭：已暂停播放',
        duration: const Duration(milliseconds: 1800),
      );
    });
    setState(() {});
    _showActionOsd(
      icon: Symbols.schedule_rounded,
      label: '将在 $minutes 分钟后暂停播放',
      duration: const Duration(milliseconds: 1400),
    );
  }

  Future<void> _runMobileDialog(Future<void> Function() show) async {
    _showControls();
    await show();
    if (mounted) _showControls();
  }

  void _cycleRepeatMode() {
    final prefs = ref.read(uiPrefsProvider);
    final next = switch (prefs.playerRepeatMode) {
      PlayerRepeatMode.off => PlayerRepeatMode.all,
      PlayerRepeatMode.all => PlayerRepeatMode.one,
      PlayerRepeatMode.one => PlayerRepeatMode.off,
    };
    ref.read(uiPrefsProvider.notifier).setPlayerRepeatMode(next);
    _showActionOsd(
      icon: next == PlayerRepeatMode.one
          ? Symbols.repeat_one_rounded
          : Symbols.repeat_rounded,
      label: next.label,
      duration: const Duration(milliseconds: 900),
    );
  }

  void _cycleAspect() {
    final prefs = ref.read(uiPrefsProvider);
    final next = switch (prefs.playerAspect) {
      PlayerVideoAspect.fit => PlayerVideoAspect.stretch,
      PlayerVideoAspect.stretch => PlayerVideoAspect.crop,
      _ => PlayerVideoAspect.fit,
    };
    ref.read(uiPrefsProvider.notifier).setPlayerAspect(next);
    _showActionOsd(
      icon: Symbols.aspect_ratio_rounded,
      label: next.label,
      duration: const Duration(milliseconds: 900),
    );
  }

  void _cycleOrientation() {
    final prefs = ref.read(uiPrefsProvider);
    final next = switch (prefs.playerOrientation) {
      PlayerOrientationMode.landscape => PlayerOrientationMode.portrait,
      PlayerOrientationMode.portrait => PlayerOrientationMode.auto,
      PlayerOrientationMode.auto => PlayerOrientationMode.landscape,
    };
    ref.read(uiPrefsProvider.notifier).setPlayerOrientation(next);
    _showActionOsd(
      icon: Symbols.screen_rotation_rounded,
      label: next.label,
      duration: const Duration(milliseconds: 900),
    );
  }

  void _toggleShuffle() {
    final next = !ref.read(uiPrefsProvider).playerShuffle;
    ref.read(uiPrefsProvider.notifier).setPlayerShuffle(next);
    _showActionOsd(
      icon: Symbols.shuffle_rounded,
      label: next ? '随机播放' : '顺序播放',
      duration: const Duration(milliseconds: 900),
    );
  }

  Future<void> _handleMobileCustomButton(MobilePlayerButton button) async {
    switch (button) {
      case MobilePlayerButton.speed:
        await _runMobileDialog(() => showPlayerSpeedDialog(context));
      case MobilePlayerButton.quality:
        await _runMobileDialog(() => showPlayerQualityDialog(context));
      case MobilePlayerButton.chapters:
        await _runMobileDialog(() => showPlayerChaptersDialog(context));
      case MobilePlayerButton.tracks:
        await _runMobileDialog(() => showPlayerTracksDialog(context));
      case MobilePlayerButton.subtitleStyle:
        await _runMobileDialog(() => showPlayerSubtitleSettingsDialog(context));
      case MobilePlayerButton.danmakuSettings:
        await _runMobileDialog(() => showPlayerDanmakuSettingsDialog(context));
      case MobilePlayerButton.abLoop:
        _handleAbLoop();
      case MobilePlayerButton.sleepTimer:
        await _openSleepTimer();
      case MobilePlayerButton.screenshot:
        await _screenshot();
      case MobilePlayerButton.aspect:
        _cycleAspect();
      case MobilePlayerButton.zoom:
        await _runMobileDialog(() => showPlayerZoomDialog(context));
      case MobilePlayerButton.repeat:
        _cycleRepeatMode();
      case MobilePlayerButton.shuffle:
        _toggleShuffle();
      case MobilePlayerButton.orientation:
        _cycleOrientation();
      case MobilePlayerButton.gestureSettings:
        await _runMobileDialog(() => showPlayerGestureSettingsDialog(context));
      default:
        break;
    }
  }

  Future<void> _openMobileMoreSheet() async {
    _showControls();
    final a = _loopA;
    final b = _loopB;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _MobileMoreSheet(
        anchorContext: context,
        onShowControls: _showControls,
        onScreenshot: _screenshot,
        onToggleDrawer: _toggleDrawer,
        abLoopHasA: a != null,
        abLoopActive: a != null && b != null,
        onAbLoop: _handleAbLoop,
        onLock: _lockControls,
        onSleepTimer: () => unawaited(_openSleepTimer()),
        sleepActive: _sleepTimer != null,
        onAspect: () =>
            unawaited(_runMobileDialog(() => showPlayerAspectDialog(context))),
        onZoom: () =>
            unawaited(_runMobileDialog(() => showPlayerZoomDialog(context))),
        onOrientation: () => unawaited(
          _runMobileDialog(() => showPlayerOrientationDialog(context)),
        ),
        onRepeat: () =>
            unawaited(_runMobileDialog(() => showPlayerRepeatDialog(context))),
        onButtons: () =>
            unawaited(_runMobileDialog(() => showPlayerButtonsDialog(context))),
      ),
    );
    _showControls();
  }

  void _goBack() {
    if (_fullscreen) _setFullscreen(false);
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyUpEvent) {
      if (key == LogicalKeyboardKey.arrowRight &&
          (_rightKeyDown || _tempRateActive)) {
        _endRightHold();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    // 按住时的重复事件不重复触发跳转/变速状态切换。
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final notifier = ref.read(embeddedPlayerProvider.notifier);
    if (key == LogicalKeyboardKey.escape) {
      if (_drawerOpen) {
        setState(() => _drawerOpen = false);
        _showControls();
      } else {
        _goBack();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space) {
      _togglePlayWithFeedback();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seekWithOsd(-5);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (_rightKeyDown || _tempRateActive) return KeyEventResult.handled;
      _rightKeyDown = true;
      _rightHoldTimer?.cancel();
      _rightHoldTimer = Timer(const Duration(milliseconds: 380), () {
        if (!mounted || !_rightKeyDown) return;
        _beginTempSpeed();
      });
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _showControls();
      _adjustVolumeBy(5);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _showControls();
      _adjustVolumeBy(-5);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF) {
      _toggleFullscreen();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyN) {
      unawaited(notifier.nextEpisode());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyP) {
      unawaited(notifier.previousEpisode());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      unawaited(notifier.toggleMute());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onFocusChange(bool hasFocus) {
    if (!hasFocus) _endRightHold(seekOnShort: false);
  }

  void _toggleDrawer() {
    setState(() => _drawerOpen = !_drawerOpen);
    if (_drawerOpen) {
      _hideTimer?.cancel();
    } else {
      _showControls();
    }
  }

  Future<void> _screenshot() async {
    _showControls();
    final path = await ref
        .read(embeddedPlayerProvider.notifier)
        .takeScreenshot();
    if (!mounted) return;
    if (path == null) {
      ref.read(toastProvider.notifier).show('截图失败：当前没有可截取的画面');
    } else {
      ref.read(toastProvider.notifier).show('截图已保存：$path');
    }
  }

  Future<void> _stopPlayback() async {
    await ref.read(embeddedPlayerProvider.notifier).stop();
    if (!mounted) return;
    if (_fullscreen) _setFullscreen(false);
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  Future<void> _openFromDrawer(String path, List<Show> shows) async {
    setState(() => _drawerOpen = false);
    _showControls();
    final notifier = ref.read(embeddedPlayerProvider.notifier);
    bool ok;
    if (shows.isEmpty) {
      await notifier.openQueuePath(path);
      ok = ref.read(embeddedPlayerProvider).active;
    } else {
      ok = await notifier.openFile(file: path, shows: shows);
    }
    if (!ok && mounted) {
      final error = ref.read(embeddedPlayerProvider).error;
      ref.read(toastProvider.notifier).show('打开失败：${error ?? '无法播放该文件'}');
    }
  }

  // ---------------------------------------------------------------------------
  // 弹幕叠层
  // ---------------------------------------------------------------------------

  danmaku.DanmakuOption _danmakuOption(UiPrefs prefs, {double rate = 1.0}) {
    final speedScale = prefs.danmakuFollowSpeed && rate > 0.01 ? rate : 1.0;
    return danmaku.DanmakuOption(
      fontSize: prefs.danmakuFontSize,
      fontWeight: prefs.danmakuFontWeight,
      fontFamily: 'Microsoft YaHei UI',
      area: prefs.danmakuArea,
      duration: (prefs.danmakuSpeed / speedScale).clamp(0.5, 60.0).toDouble(),
      staticDuration: (prefs.danmakuStaticDuration / speedScale)
          .clamp(0.5, 60.0)
          .toDouble(),
      opacity: prefs.danmakuOpacity,
      hideTop: !prefs.danmakuTop,
      hideBottom: !prefs.danmakuBottom,
      hideScroll: !prefs.danmakuScroll,
      hideSpecial: !prefs.danmakuSpecial,
      strokeWidth: prefs.danmakuStroke ? prefs.danmakuStrokeWidth : 0,
      massiveMode: prefs.danmakuMassive,
      safeArea: prefs.danmakuSafeArea,
      lineHeight: prefs.danmakuLineHeight,
    );
  }

  // ---------------------------------------------------------------------------
  // 构建
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final active = ref.watch(embeddedPlayerProvider.select((s) => s.active));
    final prefs = ref.watch(uiPrefsProvider);
    final archive = context.archive;
    final mobile = ref.watch(mobileUiProvider);
    ref.listen<EmbeddedPlayerState>(embeddedPlayerProvider, (previous, next) {
      if (previous?.playing != true && next.playing) {
        _bumpHideTimer();
      }
      if (previous?.file != next.file) {
        _rightHoldTimer?.cancel();
        _rightHoldTimer = null;
        _rightKeyDown = false;
        _resetTapSequence();
        _loopA = null;
        _loopB = null;
        _loopRewinding = false;
        _loopSeekTimer?.cancel();
        if (_tempRateActive) {
          final base = _tempRateBase ?? 1.0;
          _tempRateActive = false;
          _tempRateBase = null;
          _holdSpeedAdjusted = false;
          unawaited(ref.read(embeddedPlayerProvider.notifier).setRate(base));
        }
        if (!next.loading) _showControls();
      }
      final a = _loopA;
      final b = _loopB;
      if (a != null && b != null && next.active) {
        if (_loopRewinding) {
          if (next.position < b - const Duration(seconds: 1)) {
            _loopRewinding = false;
          }
        } else if (next.position >= b) {
          _loopRewinding = true;
          unawaited(ref.read(embeddedPlayerProvider.notifier).seek(a));
          _loopSeekTimer?.cancel();
          _loopSeekTimer = Timer(const Duration(milliseconds: 700), () {
            _loopRewinding = false;
          });
          _showActionOsd(
            icon: Symbols.repeat_rounded,
            label: '回到 ${fmtTime(a.inSeconds)}',
            duration: const Duration(milliseconds: 900),
          );
        }
      }
    });
    ref.listen<UiPrefs>(uiPrefsProvider, (previous, next) {
      if (previous?.playerOrientation != next.playerOrientation) {
        _applyOrientation(next.playerOrientation);
      }
      if (!next.showGestureFeedback) {
        if (_actionOsdGesture && _actionOsdVisible) _hideActionOsd();
        if (_seekRippleVisible) {
          _seekRippleTimer?.cancel();
          setState(() => _seekRippleVisible = false);
        }
      }
    });

    if (!active) {
      return _buildInactive(context, archive);
    }
    // 只订阅低频字段：播放位置等高频更新交给底部控制栏/弹幕层各自消费，
    // 避免每次 time-pos 变化都重建整页、视频纹理与弹幕层。
    final file = ref.watch(embeddedPlayerProvider.select((s) => s.file));
    final danmaku = ref.watch(embeddedPlayerProvider.select((s) => s.danmaku));
    final rate = ref.watch(embeddedPlayerProvider.select((s) => s.rate));
    final loading = ref.watch(embeddedPlayerProvider.select((s) => s.loading));
    final buffering = ref.watch(
      embeddedPlayerProvider.select((s) => s.buffering),
    );
    final engine = ref.read(embeddedPlayerProvider.notifier).engine;

    return Material(
      color: Colors.black,
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        onFocusChange: _onFocusChange,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerSignal: _handlePointerSignal,
          child: MouseRegion(
            onHover: _handleHover,
            onExit: _handleExit,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (engine != null)
                  _buildVideo(engine)
                else
                  const ColoredBox(color: Colors.black),
                if (prefs.danmakuEnabled && danmaku.isNotEmpty)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: _DanmakuLayer(
                        key: ValueKey(file ?? 'danmaku'),
                        comments: danmaku,
                        blockWords: prefs.danmakuBlockWords,
                        blockRegex: prefs.danmakuBlockRegex,
                        timeOffset: prefs.danmakuTimeOffset,
                        marginTop: prefs.danmakuMarginTop,
                        marginBottom: prefs.danmakuMarginBottom,
                        option: _danmakuOption(prefs, rate: rate),
                      ),
                    ),
                  ),
                if (mobile && _softwareBrightness < 0.999)
                  Positioned.fill(
                    key: const ValueKey('player-software-brightness'),
                    child: IgnorePointer(
                      child: ColoredBox(
                        color: Colors.black.withValues(
                          alpha: (1 - _softwareBrightness) * 0.78,
                        ),
                      ),
                    ),
                  ),
                Positioned.fill(
                  child: mobile
                      ? LayoutBuilder(
                          builder: (context, constraints) {
                            _mobileSurfaceSize = Size(
                              constraints.maxWidth,
                              constraints.maxHeight,
                            );
                            return Listener(
                              behavior: HitTestBehavior.translucent,
                              onPointerDown: _handleSurfacePointerDown,
                              onPointerMove: _handleSurfacePointerMove,
                              onPointerUp: _handleSurfacePointerEnd,
                              onPointerCancel: _handleSurfacePointerEnd,
                              child: GestureDetector(
                                key: const ValueKey('player-surface-gesture'),
                                behavior: HitTestBehavior.translucent,
                                onTapUp: _handleMobileTapUp,
                                onPanStart: _handleMobilePanStart,
                                onPanUpdate: _handleMobilePanUpdate,
                                onPanEnd: _handleMobilePanEnd,
                                onPanCancel: _handleMobilePanEnd,
                                onLongPressStart: _handleMobileLongPressStart,
                                onLongPressMoveUpdate:
                                    _handleMobileLongPressMove,
                                onLongPressEnd: (_) =>
                                    _endRightHold(seekOnShort: false),
                                onLongPressCancel: () {
                                  if (_tempRateActive) {
                                    _endRightHold(seekOnShort: false);
                                  }
                                },
                                child: const SizedBox.expand(),
                              ),
                            );
                          },
                        )
                      : GestureDetector(
                          key: const ValueKey('player-surface-gesture'),
                          behavior: HitTestBehavior.translucent,
                          onTap: _toggleControls,
                          onDoubleTap: _togglePlayWithFeedback,
                          child: const SizedBox.expand(),
                        ),
                ),
                if (loading || buffering)
                  Center(
                    child: SizedBox(
                      width: 40,
                      height: 40,
                      child: CircularProgressIndicator(
                        strokeWidth: 3,
                        color: archive.accent,
                        backgroundColor: Colors.white.withValues(alpha: 0.14),
                      ),
                    ),
                  ),
                Positioned(
                  top: mobile ? MediaQuery.paddingOf(context).top + 52 : 86,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: AnimatedOpacity(
                        key: const ValueKey('player-action-osd'),
                        opacity:
                            _actionOsdVisible &&
                                (!_actionOsdGesture ||
                                    prefs.showGestureFeedback)
                            ? 1
                            : 0,
                        duration: const Duration(milliseconds: 160),
                        curve: Curves.easeOut,
                        child: _ActionOsd(
                          icon: _actionOsdIcon,
                          label: _actionOsdLabel,
                          progress: _actionOsdProgress,
                          compact: mobile,
                        ),
                      ),
                    ),
                  ),
                ),
                if (mobile && _playOsdIcon != null)
                  Center(
                    child: IgnorePointer(
                      child: _PlayOsd(icon: _playOsdIcon!, compact: mobile),
                    ),
                  ),
                if (mobile && _seekRippleVisible && prefs.showGestureFeedback)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 42),
                        child: Align(
                          alignment: _seekRippleForward
                              ? Alignment.centerRight
                              : Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: (prefs.doubleTapAreaPercent / 100.0)
                                .clamp(0.2, 0.4),
                            heightFactor: 1.0,
                            child: _SeekRipple(
                              forward: _seekRippleForward,
                              label: _seekRippleLabel,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: AnimatedOpacity(
                    opacity: _controlsVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (mobile)
                          const IgnorePointer(
                            child: DecoratedBox(
                              key: ValueKey('player-control-scrim'),
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Color.fromRGBO(0, 0, 0, 0.74),
                                    Color.fromRGBO(0, 0, 0, 0.0),
                                    Color.fromRGBO(0, 0, 0, 0.0),
                                    Color.fromRGBO(0, 0, 0, 0.80),
                                  ],
                                  stops: [0.0, 0.34, 0.64, 1.0],
                                ),
                              ),
                            ),
                          ),
                        Align(
                          alignment: Alignment.topCenter,
                          child: mobile
                              ? _MobilePlayerTopBar(
                                  onBack: _goBack,
                                  onShowControls: _showControls,
                                  onSkipOp: (seconds) {
                                    unawaited(_skipOp(seconds));
                                  },
                                  onOpenMore: () =>
                                      unawaited(_openMobileMoreSheet()),
                                )
                              : _PlayerTopBar(
                                  onBack: _goBack,
                                  fullscreen: _fullscreen,
                                  onShowControls: _showControls,
                                  onSkipOp: (seconds) {
                                    unawaited(_skipOp(seconds));
                                  },
                                ),
                        ),
                        if (!loading)
                          Center(
                            child: _PlayerCenterPlayButton(
                              onTap: _togglePlayWithFeedback,
                            ),
                          ),
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: mobile
                              ? _MobilePlayerBottomBar(
                                  onShowControls: _showControls,
                                  drawerOpen: _drawerOpen,
                                  onToggleDrawer: _toggleDrawer,
                                  onLock: _lockControls,
                                  onOpenMore: () =>
                                      unawaited(_openMobileMoreSheet()),
                                  onAction: (button) => unawaited(
                                    _handleMobileCustomButton(button),
                                  ),
                                )
                              : _PlayerBottomBar(
                                  onShowControls: _showControls,
                                  isFullscreen: _fullscreen,
                                  drawerOpen: _drawerOpen,
                                  onToggleDrawer: _toggleDrawer,
                                  onToggleFullscreen: _toggleFullscreen,
                                  onScreenshot: _screenshot,
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (mobile && _controlsLocked)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 26 + MediaQuery.paddingOf(context).bottom,
                    child: Center(
                      child: _LockSlider(onUnlock: _unlockControls),
                    ),
                  ),
                if (_drawerOpen)
                  _PlayerDrawer(
                    dismissible: mobile,
                    onClose: () {
                      setState(() => _drawerOpen = false);
                      _showControls();
                    },
                    onOpenPath: _openFromDrawer,
                    onStop: () => unawaited(_stopPlayback()),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVideo(PlayerEngine engine) {
    if (_videoEngine != engine || _videoWidget == null) {
      _videoEngine = engine;
      _videoWidget = RepaintBoundary(
        child: engine.buildVideo(fit: BoxFit.contain),
      );
    }
    return _videoWidget!;
  }

  Widget _buildInactive(BuildContext context, ArchivePalette archive) {
    return Material(
      color: ArchiveColors.bg0,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -0.25),
            radius: 0.95,
            colors: [archive.tint(0.12), ArchiveColors.bg0],
          ),
        ),
        child: Center(
          child: Container(
            width: 440,
            padding: const EdgeInsets.fromLTRB(32, 30, 32, 28),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.035),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.4),
                  blurRadius: 32,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [archive.tint(0.28), archive.tint(0.08)],
                    ),
                    border: Border.all(color: archive.tint(0.35)),
                  ),
                  child: Icon(
                    Symbols.movie_rounded,
                    size: 32,
                    color: archive.accent,
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  '没有正在播放的内容',
                  style: TextStyle(
                    fontFamily: ArchiveFonts.serif,
                    fontFamilyFallback: ArchiveFonts.serifFallback,
                    fontSize: 22,
                    color: ArchiveColors.text,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '在番剧库或详情页选择一集即可开始播放。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: ArchiveFonts.sans,
                    fontFamilyFallback: ArchiveFonts.sansFallback,
                    fontSize: 13,
                    color: archive.textDim,
                  ),
                ),
                const SizedBox(height: 22),
                ArchiveButton(
                  label: '返回番剧库',
                  icon: Symbols.arrow_back_rounded,
                  variant: ArchiveButtonVariant.primary,
                  onPressed: () {
                    if (context.canPop()) {
                      context.pop();
                    } else {
                      context.go('/');
                    }
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayerTopBar extends ConsumerWidget {
  const _PlayerTopBar({
    required this.onBack,
    required this.fullscreen,
    required this.onShowControls,
    required this.onSkipOp,
  });

  final VoidCallback onBack;
  final bool fullscreen;
  final VoidCallback onShowControls;
  final ValueChanged<int> onSkipOp;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final chrome = ref.watch(
      uiPrefsProvider.select(
        (p) => (p.danmakuEnabled, p.anime4kMode, p.opSkipSeconds),
      ),
    );
    final chapterTitle = ref.watch(
      embeddedPlayerProvider.select((s) {
        final chapters = s.chapters;
        if (chapters.isEmpty) return null;
        var title = chapters.first.displayTitle;
        for (final chapter in chapters) {
          if (chapter.start <= s.position) {
            title = chapter.displayTitle;
          } else {
            break;
          }
        }
        return title.length > 14 ? '${title.substring(0, 13)}…' : title;
      }),
    );
    final data = ref.watch(
      embeddedPlayerProvider.select(
        (s) => (
          s.displayTitle,
          s.episodeLabel,
          s.error,
          s.danmaku.length,
          s.danmakuStatus,
        ),
      ),
    );
    final title = data.$1;
    final epLabel = data.$2;
    final error = data.$3;
    final danmakuCount = data.$4;
    final danmakuStatus = data.$5;
    final titleBlock = Row(
      children: [
        Container(
          width: 3,
          height: 17,
          decoration: BoxDecoration(
            gradient: archive.gradient,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: ArchiveFonts.sans,
              fontFamilyFallback: ArchiveFonts.sansFallback,
              fontSize: 16.5,
              fontWeight: FontWeight.w600,
              color: Colors.white,
              height: 1.2,
            ),
          ),
        ),
        if (epLabel.isNotEmpty) ...[
          const SizedBox(width: 8),
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: archive.tint(0.16),
                borderRadius: BorderRadius.circular(ArchiveRadii.pill),
                border: Border.all(color: archive.tint(0.36)),
              ),
              child: Text(
                epLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: ArchiveFonts.sans,
                  fontFamilyFallback: ArchiveFonts.sansFallback,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Color.lerp(archive.accent, Colors.white, 0.3),
                  height: 1.15,
                ),
              ),
            ),
          ),
        ],
      ],
    );
    final titleArea = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'NOW PLAYING',
          style: TextStyle(
            fontFamily: ArchiveFonts.sans,
            fontFamilyFallback: ArchiveFonts.sansFallback,
            fontSize: 8.5,
            letterSpacing: 1.8,
            fontWeight: FontWeight.w700,
            color: archive.accent.withValues(alpha: 0.92),
            height: 1.1,
          ),
        ),
        const SizedBox(height: 3),
        titleBlock,
        if (error != null && error.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            '播放提示：$error',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: ArchiveFonts.sans,
              fontFamilyFallback: ArchiveFonts.sansFallback,
              fontSize: 11.5,
              color: archive.warn,
            ),
          ),
        ],
      ],
    );
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: 0.78),
            const Color(0xFF0B0A10).withValues(alpha: 0.62),
          ],
        ),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(18)),
        border: Border(
          bottom: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(10, 10, 14, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          ArchiveIconButton(
            icon: Symbols.arrow_back_rounded,
            tooltip: '收起播放器',
            size: 38,
            iconSize: 21,
            onPressed: onBack,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: fullscreen
                ? titleArea
                : DragToMoveArea(
                    child: SizedBox(width: double.infinity, child: titleArea),
                  ),
          ),
          if (chapterTitle != null && chapterTitle.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Tooltip(
                message: '当前章节',
                child: ArchivePill(
                  chapterTitle,
                  icon: Symbols.bookmarks_rounded,
                  color: archive.accent2,
                ),
              ),
            ),
          if (chrome.$1 && danmakuStatus == 'ready')
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ArchivePill(
                '弹幕 $danmakuCount',
                icon: Symbols.subtitles_rounded,
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _OpSkipButton(
              seconds: chrome.$3,
              onSkip: () {
                onShowControls();
                onSkipOp(chrome.$3);
              },
              onConfigure: () async {
                onShowControls();
                await showPlayerOpSkipDialog(context);
                onShowControls();
              },
            ),
          ),
          Tooltip(
            message: '画质与超分',
            child: ArchiveButton(
              label: '画质 · ${chrome.$2.label}',
              icon: Symbols.hd_rounded,
              dense: true,
              variant: ArchiveButtonVariant.secondary,
              onPressed: () async {
                onShowControls();
                await showPlayerQualityDialog(context);
                onShowControls();
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _OpSkipButton extends StatefulWidget {
  const _OpSkipButton({
    required this.seconds,
    required this.onSkip,
    required this.onConfigure,
    this.onLongPress,
  });

  final int seconds;
  final VoidCallback onSkip;
  final VoidCallback onConfigure;
  final VoidCallback? onLongPress;

  @override
  State<_OpSkipButton> createState() => _OpSkipButtonState();
}

class _OpSkipButtonState extends State<_OpSkipButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final fg = _hover ? archive.accent : Colors.white.withValues(alpha: 0.9);
    return Tooltip(
      message: '跳过 OP 到 ${fmtTime(widget.seconds)}（右键自定义秒数）',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          key: const ValueKey('player-op-skip'),
          behavior: HitTestBehavior.opaque,
          onTap: widget.onSkip,
          onSecondaryTap: widget.onConfigure,
          onLongPress: widget.onLongPress,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: _hover
                  ? archive.tint(0.2)
                  : Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(ArchiveRadii.pill),
              border: Border.all(
                color: _hover
                    ? archive.tint(0.5)
                    : Colors.white.withValues(alpha: 0.10),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Symbols.fast_forward_rounded,
                  size: 16,
                  color: _hover ? archive.accent : fg,
                ),
                const SizedBox(width: 5),
                Text(
                  '跳 OP',
                  style: TextStyle(
                    fontFamily: ArchiveFonts.sans,
                    fontFamilyFallback: ArchiveFonts.sansFallback,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: fg,
                    height: 1.1,
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  fmtTime(widget.seconds),
                  style: archiveMonoStyle(
                    size: 10,
                    color: Colors.white.withValues(alpha: 0.62),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayerCenterPlayButton extends ConsumerStatefulWidget {
  const _PlayerCenterPlayButton({required this.onTap});

  final VoidCallback onTap;

  @override
  ConsumerState<_PlayerCenterPlayButton> createState() =>
      _PlayerCenterPlayButtonState();
}

class _PlayerCenterPlayButtonState
    extends ConsumerState<_PlayerCenterPlayButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final data = ref.watch(
      embeddedPlayerProvider.select((s) => (s.playing, s.completed)),
    );
    final playing = data.$1;
    final completed = data.$2;
    final icon = playing
        ? Symbols.pause_rounded
        : (completed ? Symbols.replay_rounded : Symbols.play_arrow_rounded);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        key: const ValueKey('player-center-play-button'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onDoubleTap: widget.onTap,
        child: AnimatedScale(
          scale: _hover ? 1.06 : 1.0,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            width: 70,
            height: 70,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: _hover ? archive.gradient : null,
              color: _hover ? null : Colors.black.withValues(alpha: 0.46),
              border: Border.all(
                color: _hover
                    ? Colors.white.withValues(alpha: 0.35)
                    : Colors.white.withValues(alpha: 0.22),
              ),
              boxShadow: [
                BoxShadow(
                  color: _hover
                      ? archive.accent.withValues(alpha: 0.42)
                      : Colors.black.withValues(alpha: 0.38),
                  blurRadius: _hover ? 28 : 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Icon(
              icon,
              size: 36,
              color: _hover ? archive.accentInk : Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayerPrimaryButton extends StatefulWidget {
  const _PlayerPrimaryButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  State<_PlayerPrimaryButton> createState() => _PlayerPrimaryButtonState();
}

class _PlayerPrimaryButtonState extends State<_PlayerPrimaryButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedScale(
            scale: _hover ? 1.05 : 1.0,
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOut,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: archive.gradient,
                boxShadow: [
                  BoxShadow(
                    color: archive.accent.withValues(
                      alpha: _hover ? 0.45 : 0.25,
                    ),
                    blurRadius: _hover ? 18 : 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Icon(widget.icon, size: 24, color: archive.accentInk),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayerBarDivider extends StatelessWidget {
  const _PlayerBarDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 20,
      margin: const EdgeInsets.symmetric(horizontal: 7),
      color: Colors.white.withValues(alpha: 0.10),
    );
  }
}

class _PlayerBottomBar extends ConsumerStatefulWidget {
  const _PlayerBottomBar({
    required this.onShowControls,
    required this.isFullscreen,
    required this.drawerOpen,
    required this.onToggleDrawer,
    required this.onToggleFullscreen,
    required this.onScreenshot,
  });

  final VoidCallback onShowControls;
  final bool isFullscreen;
  final bool drawerOpen;
  final VoidCallback onToggleDrawer;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onScreenshot;

  @override
  ConsumerState<_PlayerBottomBar> createState() => _PlayerBottomBarState();
}

class _PlayerBottomBarState extends ConsumerState<_PlayerBottomBar> {
  Duration? _dragPosition;

  static String _formatRate(double rate) {
    if ((rate - rate.roundToDouble()).abs() < 0.001) {
      return rate.toStringAsFixed(1);
    }
    return rate
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  Future<void> _openDialog(Future<void> Function() show) async {
    widget.onShowControls();
    await show();
    if (mounted) widget.onShowControls();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(embeddedPlayerProvider);
    final prefs = ref.watch(uiPrefsProvider);
    final archive = context.archive;
    final notifier = ref.read(embeddedPlayerProvider.notifier);
    final showControls = widget.onShowControls;
    final durationMs = state.duration.inMilliseconds.toDouble();
    final hasDuration = durationMs > 0;
    final maxMs = hasDuration ? durationMs : 1.0;
    final displayPosition = _dragPosition ?? state.position;
    final valueMs = displayPosition.inMilliseconds.toDouble().clamp(0.0, maxMs);
    final bufferedMs = state.buffered.inMilliseconds.toDouble().clamp(
      0.0,
      maxMs,
    );
    final progressTheme = playerSliderTheme(archive).copyWith(
      trackHeight: 6,
      thumbColor: Colors.white,
      activeTrackColor: Colors.transparent,
      inactiveTrackColor: Colors.transparent,
      disabledActiveTrackColor: Colors.transparent,
      disabledInactiveTrackColor: Colors.transparent,
      thumbShape: const RoundSliderThumbShape(
        enabledThumbRadius: 8,
        disabledThumbRadius: 8,
        elevation: 2,
        pressedElevation: 4,
      ),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 20),
      overlayColor: archive.tint(0.18),
    );
    final volumeTheme = playerSliderTheme(archive).copyWith(
      trackHeight: 5,
      thumbColor: Colors.white,
      activeTrackColor: archive.accent,
      inactiveTrackColor: Colors.white.withValues(alpha: 0.22),
      thumbShape: const RoundSliderThumbShape(
        enabledThumbRadius: 6.5,
        disabledThumbRadius: 6.5,
      ),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
    );
    final volumeIcon = state.volume <= 0
        ? Symbols.volume_off_rounded
        : (state.volume < 50
              ? Symbols.volume_down_rounded
              : Symbols.volume_up_rounded);

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            const Color(0xFF0B0A10).withValues(alpha: 0.88),
            const Color(0xFF0B0A10).withValues(alpha: 0.72),
          ],
        ),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(18, 8, 14, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 52,
                child: Text(
                  fmtTime(displayPosition.inSeconds),
                  style: archiveMonoStyle(
                    size: 11.5,
                    color: Colors.white.withValues(alpha: 0.86),
                  ),
                ),
              ),
              Expanded(
                child: SizedBox(
                  height: 32,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            key: const ValueKey('player-progress-track'),
                            painter: PlayerProgressPainter(
                              valueMs: valueMs,
                              bufferedMs: bufferedMs,
                              maxMs: maxMs,
                              chapters: state.chapters,
                              durationMs: durationMs,
                              accent: archive.accent,
                              accent2: archive.accent2,
                              trackInset: 20,
                            ),
                          ),
                        ),
                      ),
                      SliderTheme(
                        data: progressTheme,
                        child: Slider(
                          value: valueMs,
                          max: maxMs,
                          onChanged: hasDuration
                              ? (v) {
                                  showControls();
                                  setState(() {
                                    _dragPosition = Duration(
                                      milliseconds: v.round(),
                                    );
                                  });
                                }
                              : null,
                          onChangeEnd: hasDuration
                              ? (v) {
                                  setState(() => _dragPosition = null);
                                  unawaited(
                                    notifier.seek(
                                      Duration(milliseconds: v.round()),
                                    ),
                                  );
                                  showControls();
                                }
                              : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                width: 52,
                child: Text(
                  fmtTime(state.duration.inSeconds),
                  textAlign: TextAlign.right,
                  style: archiveMonoStyle(
                    size: 11.5,
                    color: Colors.white.withValues(alpha: 0.62),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              _PlayerPrimaryButton(
                icon: state.playing
                    ? Symbols.pause_rounded
                    : (state.completed
                          ? Symbols.replay_rounded
                          : Symbols.play_arrow_rounded),
                tooltip: state.playing ? '暂停' : '播放',
                onPressed: () {
                  showControls();
                  unawaited(notifier.togglePlay());
                },
              ),
              const SizedBox(width: 2),
              ArchiveIconButton(
                icon: Symbols.skip_previous_rounded,
                tooltip: '上一集',
                iconSize: 22,
                onPressed: state.hasPrevious
                    ? () {
                        showControls();
                        unawaited(notifier.previousEpisode());
                      }
                    : null,
              ),
              ArchiveIconButton(
                icon: Symbols.skip_next_rounded,
                tooltip: '下一集',
                iconSize: 22,
                onPressed: state.hasNext
                    ? () {
                        showControls();
                        unawaited(notifier.nextEpisode());
                      }
                    : null,
              ),
              const _PlayerBarDivider(),
              ArchiveIconButton(
                icon: volumeIcon,
                tooltip: state.volume <= 0 ? '取消静音' : '静音',
                iconSize: 21,
                onPressed: () {
                  showControls();
                  unawaited(notifier.toggleMute());
                },
              ),
              SizedBox(
                width: 86,
                child: SliderTheme(
                  data: volumeTheme,
                  child: Slider(
                    value: state.volume.clamp(0.0, 100.0).toDouble(),
                    max: 100,
                    onChanged: (v) {
                      showControls();
                      unawaited(notifier.setVolume(v));
                    },
                  ),
                ),
              ),
              const Spacer(),
              Tooltip(
                message: '播放倍速',
                child: ArchiveButton(
                  label: '${_formatRate(state.rate)}×',
                  icon: Symbols.speed_rounded,
                  dense: true,
                  variant: ArchiveButtonVariant.ghost,
                  onPressed: () {
                    unawaited(
                      _openDialog(() => showPlayerSpeedDialog(context)),
                    );
                  },
                ),
              ),
              const _PlayerBarDivider(),
              ArchiveIconButton(
                icon: Symbols.bookmarks_rounded,
                tooltip: '章节',
                iconSize: 20,
                onPressed: state.chapters.isEmpty
                    ? null
                    : () {
                        unawaited(
                          _openDialog(() => showPlayerChaptersDialog(context)),
                        );
                      },
              ),
              ArchiveIconButton(
                icon: Symbols.closed_caption_rounded,
                tooltip: '音轨与字幕',
                iconSize: 20,
                onPressed: () {
                  unawaited(_openDialog(() => showPlayerTracksDialog(context)));
                },
              ),
              ArchiveIconButton(
                icon: Symbols.subtitles_gear_rounded,
                tooltip: '字幕设置',
                iconSize: 20,
                onPressed: () {
                  unawaited(
                    _openDialog(
                      () => showPlayerSubtitleSettingsDialog(context),
                    ),
                  );
                },
              ),
              ArchiveIconButton(
                icon: Symbols.subtitles_rounded,
                tooltip: '弹幕开关',
                iconSize: 20,
                active: prefs.danmakuEnabled,
                onPressed: () {
                  showControls();
                  ref
                      .read(uiPrefsProvider.notifier)
                      .setDanmakuEnabled(!prefs.danmakuEnabled);
                },
              ),
              ArchiveIconButton(
                icon: Symbols.tune_rounded,
                tooltip: '弹幕设置',
                iconSize: 20,
                onPressed: () {
                  unawaited(
                    _openDialog(() => showPlayerDanmakuSettingsDialog(context)),
                  );
                },
              ),
              const _PlayerBarDivider(),
              ArchiveIconButton(
                icon: Symbols.photo_camera_rounded,
                tooltip: '截图',
                iconSize: 20,
                onPressed: widget.onScreenshot,
              ),
              ArchiveIconButton(
                icon: Symbols.playlist_play_rounded,
                tooltip: '选集',
                iconSize: 20,
                active: widget.drawerOpen,
                onPressed: widget.onToggleDrawer,
              ),
              ArchiveIconButton(
                icon: widget.isFullscreen
                    ? Symbols.fullscreen_exit_rounded
                    : Symbols.fullscreen_rounded,
                tooltip: widget.isFullscreen ? '退出全屏' : '全屏',
                iconSize: 20,
                onPressed: widget.onToggleFullscreen,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 自绘进度轨道：缓冲进度、章节分段线与章节刻度，滑块仍由透明轨道 Slider 提供交互。
class PlayerProgressPainter extends CustomPainter {
  PlayerProgressPainter({
    required this.valueMs,
    required this.bufferedMs,
    required this.maxMs,
    required this.chapters,
    required this.durationMs,
    required this.accent,
    required this.accent2,
    this.trackInset = 24.0,
  });

  final double valueMs;
  final double bufferedMs;
  final double maxMs;
  final List<EngineChapter> chapters;
  final double durationMs;
  final Color accent;
  final Color accent2;
  final double trackInset;

  static const double _trackHeight = 7.0;

  @override
  void paint(Canvas canvas, Size size) {
    final trackLeft = trackInset;
    final trackWidth = size.width - trackInset * 2;
    if (trackWidth <= 0) return;
    final centerY = size.height / 2;
    final trackRect = Rect.fromLTWH(
      trackLeft,
      centerY - _trackHeight / 2,
      trackWidth,
      _trackHeight,
    );
    final rrect = RRect.fromRectAndRadius(
      trackRect,
      const Radius.circular(_trackHeight / 2),
    );

    // 轨道底色
    canvas.drawRRect(
      rrect,
      Paint()..color = Colors.white.withValues(alpha: 0.18),
    );

    final duration = durationMs > 0 ? durationMs : maxMs;
    final boundaries = <double>[];
    if (chapters.isNotEmpty && duration > 0) {
      for (final chapter in chapters) {
        final ms = chapter.start.inMilliseconds.toDouble();
        if (ms > 0 && ms < duration) boundaries.add(ms);
      }
      if (boundaries.isNotEmpty) {
        // 章节分段：交替轻微底色
        canvas.save();
        canvas.clipRRect(rrect);
        var prev = 0.0;
        for (var i = 0; i <= boundaries.length; i++) {
          final end = i < boundaries.length ? boundaries[i] : duration;
          final x1 = trackLeft + trackWidth * (prev / duration).clamp(0.0, 1.0);
          final x2 = trackLeft + trackWidth * (end / duration).clamp(0.0, 1.0);
          if (i.isEven && x2 > x1) {
            canvas.drawRect(
              Rect.fromLTRB(x1, trackRect.top, x2, trackRect.bottom),
              Paint()..color = Colors.white.withValues(alpha: 0.10),
            );
          }
          prev = end;
        }
        canvas.restore();
      }
    }

    // 已缓冲进度
    final bufferFraction = maxMs > 0
        ? (bufferedMs / maxMs).clamp(0.0, 1.0)
        : 0.0;
    if (bufferFraction > 0) {
      canvas.save();
      canvas.clipRRect(rrect);
      canvas.drawRect(
        Rect.fromLTWH(
          trackLeft,
          trackRect.top,
          trackWidth * bufferFraction,
          _trackHeight,
        ),
        Paint()..color = Colors.white.withValues(alpha: 0.36),
      );
      canvas.restore();
    }

    // 已播放进度
    final valueFraction = maxMs > 0 ? (valueMs / maxMs).clamp(0.0, 1.0) : 0.0;
    if (valueFraction > 0) {
      canvas.save();
      canvas.clipRRect(rrect);
      canvas.drawRect(
        Rect.fromLTWH(
          trackLeft,
          trackRect.top,
          trackWidth * valueFraction,
          _trackHeight,
        ),
        Paint()
          ..shader = LinearGradient(colors: [accent, accent2]).createShader(
            Rect.fromLTWH(trackLeft, trackRect.top, trackWidth, _trackHeight),
          ),
      );
      canvas.restore();
    }

    // 章节分界刻度
    if (boundaries.isNotEmpty) {
      final tickPaint = Paint()..color = Colors.white.withValues(alpha: 0.62);
      const tickHeight = 14.0;
      for (final ms in boundaries) {
        final x = trackLeft + trackWidth * (ms / duration).clamp(0.0, 1.0);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x - 0.75, centerY - tickHeight / 2, 1.5, tickHeight),
            const Radius.circular(1),
          ),
          tickPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant PlayerProgressPainter oldDelegate) =>
      oldDelegate.valueMs != valueMs ||
      oldDelegate.bufferedMs != bufferedMs ||
      oldDelegate.maxMs != maxMs ||
      oldDelegate.durationMs != durationMs ||
      oldDelegate.accent != accent ||
      oldDelegate.accent2 != accent2 ||
      !identical(oldDelegate.chapters, chapters);
}

class _ActionOsd extends StatelessWidget {
  const _ActionOsd({
    required this.icon,
    required this.label,
    this.progress,
    this.compact = false,
  });

  final IconData icon;
  final String label;
  final double? progress;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final hasBar = progress != null;
    if (compact) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.64),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.28),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: Colors.white.withValues(alpha: 0.86)),
            if (hasBar) ...[
              const SizedBox(width: 8),
              SizedBox(
                width: 76,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: progress!.clamp(0.0, 1.0).toDouble(),
                    minHeight: 4,
                    backgroundColor: Colors.white.withValues(alpha: 0.16),
                    valueColor: AlwaysStoppedAnimation<Color>(archive.accent),
                  ),
                ),
              ),
            ],
            if (label.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: const TextStyle(
                  fontFamily: ArchiveFonts.sans,
                  fontFamilyFallback: ArchiveFonts.sansFallback,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                  height: 1.1,
                ),
              ),
            ],
          ],
        ),
      );
    }
    return Container(
      width: hasBar ? 226 : null,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF0B0A10).withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.42),
            blurRadius: 22,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: hasBar ? MainAxisSize.max : MainAxisSize.min,
        children: [
          Icon(icon, size: 20, color: Colors.white.withValues(alpha: 0.9)),
          const SizedBox(width: 10),
          if (hasBar) ...[
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: progress!.clamp(0.0, 1.0).toDouble(),
                  minHeight: 5,
                  backgroundColor: Colors.white.withValues(alpha: 0.14),
                  valueColor: AlwaysStoppedAnimation<Color>(archive.accent),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              textAlign: TextAlign.right,
              style: archiveMonoStyle(size: 11.5, color: Colors.white),
            ),
          ] else
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: const TextStyle(
                fontFamily: ArchiveFonts.sans,
                fontFamilyFallback: ArchiveFonts.sansFallback,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Colors.white,
                height: 1.2,
              ),
            ),
        ],
      ),
    );
  }
}

class _PlayOsd extends StatelessWidget {
  const _PlayOsd({required this.icon, this.compact = false});

  final IconData icon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final size = compact ? 76.0 : 88.0;
    return Container(
      key: const ValueKey('player-play-osd'),
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.black.withValues(alpha: compact ? 0.46 : 0.54),
        border: Border.all(
          color: Colors.white.withValues(alpha: compact ? 0.12 : 0.16),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: compact ? 0.18 : 0.42),
            blurRadius: compact ? 16 : 26,
            offset: Offset(0, compact ? 4 : 8),
          ),
        ],
      ),
      child: Icon(icon, size: compact ? 38 : 44, color: Colors.white),
    );
  }
}

class _PlayerDrawer extends ConsumerWidget {
  const _PlayerDrawer({
    required this.dismissible,
    required this.onClose,
    required this.onOpenPath,
    required this.onStop,
  });

  final bool dismissible;
  final VoidCallback onClose;
  final Future<void> Function(String path, List<Show> shows) onOpenPath;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final shows = ref.watch(libraryDataProvider).value?.shows ?? const <Show>[];
    final data = ref.watch(
      embeddedPlayerProvider.select(
        (s) => (s.showId, s.file, s.displayTitle, s.queue),
      ),
    );
    final showId = data.$1;
    final file = data.$2;
    final displayTitle = data.$3;
    final queue = data.$4;
    Show? show;
    if (showId != null) {
      for (final s in shows) {
        if (s.id == showId) {
          show = s;
          break;
        }
      }
    }
    final currentNorm = p.windows.normalize(file ?? '').toLowerCase();
    final rows = <_DrawerRow>[];
    if (show != null) {
      for (var i = 0; i < show.episodes.length; i++) {
        final ep = show.episodes[i];
        final path = episodePath(show, ep);
        final rawTitle = (ep.bangumiTitle ?? '').trim().isNotEmpty
            ? ep.bangumiTitle!.trim()
            : (ep.name.trim().isNotEmpty ? ep.name.trim() : ep.file);
        String prefix;
        if (ep.num != null) {
          final n = ep.num!;
          prefix = n == n.roundToDouble() ? '第 ${n.toInt()} 集' : '第 $n 集';
        } else {
          prefix = ep.kind == 'main' ? '${i + 1}' : '';
        }
        rows.add(
          _DrawerRow(
            path: path,
            title: rawTitle,
            label: prefix,
            kind: ep.kind,
            finished: ep.finished,
          ),
        );
      }
    } else {
      for (var i = 0; i < queue.length; i++) {
        final path = queue[i];
        rows.add(
          _DrawerRow(
            path: path,
            title: p.windows.basename(path),
            label: '${i + 1}',
            kind: 'main',
            finished: false,
          ),
        );
      }
    }

    final panel = Container(
      width: 388,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xF715121D), Color(0xFA0C0A11)],
        ),
        border: Border(left: BorderSide(color: archive.tint(0.22))),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.55),
            blurRadius: 40,
            offset: const Offset(-16, 0),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 20, 12, 14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Text(
                            '选集',
                            style: TextStyle(
                              fontFamily: ArchiveFonts.serif,
                              fontFamilyFallback: ArchiveFonts.serifFallback,
                              fontSize: 22,
                              fontWeight: FontWeight.w600,
                              color: archive.text,
                            ),
                          ),
                          const SizedBox(width: 9),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: archive.tint(0.14),
                              borderRadius: BorderRadius.circular(
                                ArchiveRadii.pill,
                              ),
                              border: Border.all(color: archive.tint(0.3)),
                            ),
                            child: Text(
                              '共 ${rows.length} 集',
                              style: TextStyle(
                                fontFamily: ArchiveFonts.sans,
                                fontFamilyFallback: ArchiveFonts.sansFallback,
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: archive.accent,
                                height: 1.25,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: ArchiveFonts.sans,
                          fontFamilyFallback: ArchiveFonts.sansFallback,
                          fontSize: 12,
                          color: archive.textDim,
                        ),
                      ),
                    ],
                  ),
                ),
                ArchiveIconButton(
                  icon: Symbols.close_rounded,
                  tooltip: '关闭选集',
                  onPressed: onClose,
                ),
              ],
            ),
          ),
          Divider(height: 1, color: archive.line),
          Expanded(
            child: rows.isEmpty
                ? Center(
                    child: Text(
                      '暂无可选剧集',
                      style: TextStyle(
                        fontFamily: ArchiveFonts.sans,
                        fontFamilyFallback: ArchiveFonts.sansFallback,
                        fontSize: 13,
                        color: archive.textDim,
                      ),
                    ),
                  )
                : _DrawerEpisodeList(
                    rows: rows,
                    currentNorm: currentNorm,
                    shows: shows,
                    onOpenPath: onOpenPath,
                  ),
          ),
          Container(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: archive.line)),
            ),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
            child: ArchiveButton(
              label: '停止播放',
              icon: Symbols.stop_rounded,
              dense: true,
              variant: ArchiveButtonVariant.danger,
              onPressed: onStop,
            ),
          ),
        ],
      ),
    );
    final panelLayer = Positioned(
      top: 0,
      bottom: 0,
      right: 0,
      child: TweenAnimationBuilder<double>(
        key: const ValueKey('player-drawer-panel'),
        tween: Tween(begin: 1.0, end: 0.0),
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        builder: (context, t, child) =>
            Transform.translate(offset: Offset(388 * t, 0), child: child),
        child: panel,
      ),
    );
    if (!dismissible) return panelLayer;
    return Positioned.fill(
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            key: const ValueKey('player-drawer-barrier'),
            behavior: HitTestBehavior.opaque,
            onTap: onClose,
            child: const ColoredBox(color: Color.fromRGBO(0, 0, 0, 0.36)),
          ),
          panelLayer,
        ],
      ),
    );
  }
}

class _DrawerEpisodeList extends StatefulWidget {
  const _DrawerEpisodeList({
    required this.rows,
    required this.currentNorm,
    required this.shows,
    required this.onOpenPath,
  });

  final List<_DrawerRow> rows;
  final String currentNorm;
  final List<Show> shows;
  final Future<void> Function(String path, List<Show> shows) onOpenPath;

  @override
  State<_DrawerEpisodeList> createState() => _DrawerEpisodeListState();
}

class _DrawerEpisodeListState extends State<_DrawerEpisodeList> {
  static const double _tileExtent = 50;
  final ScrollController _controller = ScrollController();
  final GlobalKey _currentKey = GlobalKey();

  int get _currentIndex => widget.rows.indexWhere(
    (r) => p.windows.normalize(r.path).toLowerCase() == widget.currentNorm,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _jumpTowardCurrent());
  }

  @override
  void didUpdateWidget(covariant _DrawerEpisodeList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentNorm != widget.currentNorm ||
        oldWidget.rows.length != widget.rows.length) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _jumpTowardCurrent(),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _jumpTowardCurrent() {
    if (!mounted || !_controller.hasClients) return;
    final index = _currentIndex;
    if (index >= 2) {
      final target = (10 + (index - 2) * _tileExtent)
          .clamp(0.0, _controller.position.maxScrollExtent)
          .toDouble();
      if (target > _controller.offset) _controller.jumpTo(target);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealCurrent());
  }

  void _revealCurrent() {
    if (!mounted) return;
    final ctx = _currentKey.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(ctx, alignment: 0.38, duration: Duration.zero);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      key: const ValueKey('player-drawer-list'),
      controller: _controller,
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      itemCount: widget.rows.length,
      itemBuilder: (context, index) {
        final row = widget.rows[index];
        final current =
            p.windows.normalize(row.path).toLowerCase() == widget.currentNorm;
        return _DrawerEpisodeTile(
          key: current ? _currentKey : null,
          row: row,
          current: current,
          onTap: () => unawaited(widget.onOpenPath(row.path, widget.shows)),
        );
      },
    );
  }
}

class _DrawerRow {
  const _DrawerRow({
    required this.path,
    required this.title,
    required this.label,
    required this.kind,
    required this.finished,
  });

  final String path;
  final String title;
  final String label;
  final String kind;
  final bool finished;
}

class _DrawerEpisodeTile extends StatefulWidget {
  const _DrawerEpisodeTile({
    super.key,
    required this.row,
    required this.current,
    required this.onTap,
  });

  final _DrawerRow row;
  final bool current;
  final VoidCallback onTap;

  @override
  State<_DrawerEpisodeTile> createState() => _DrawerEpisodeTileState();
}

class _DrawerEpisodeTileState extends State<_DrawerEpisodeTile> {
  bool _hover = false;

  static const Map<String, String> _kindLabels = {
    'movie': '剧场',
    'ova': 'SP',
    'oped': 'OP',
    'pv': 'PV',
    'extra': '菜单',
  };

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final row = widget.row;
    final current = widget.current;
    final kindLabel = _kindLabels[row.kind];
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
          padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
          decoration: BoxDecoration(
            gradient: current
                ? LinearGradient(
                    colors: [archive.tint(0.22), archive.tint(0.05)],
                  )
                : null,
            color: current
                ? null
                : (_hover
                      ? Colors.white.withValues(alpha: 0.06)
                      : Colors.transparent),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: current
                  ? archive.tint(0.4)
                  : (_hover
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.transparent),
            ),
          ),
          child: Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                width: current ? 3 : 0,
                height: 24,
                margin: EdgeInsets.only(right: current ? 9 : 0),
                decoration: BoxDecoration(
                  gradient: archive.gradient,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              SizedBox(
                width: 58,
                child: Text(
                  row.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: archiveMonoStyle(
                    size: 11.5,
                    color: current ? archive.accent : archive.textFaint,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  row.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: ArchiveFonts.sans,
                    fontFamilyFallback: ArchiveFonts.sansFallback,
                    fontSize: 13.5,
                    fontWeight: current ? FontWeight.w600 : FontWeight.w500,
                    color: current ? archive.text : archive.textDim,
                  ),
                ),
              ),
              if (kindLabel != null) ...[
                const SizedBox(width: 6),
                ArchivePill(kindLabel, color: archive.textDim),
              ],
              if (row.finished) ...[
                const SizedBox(width: 6),
                Icon(Symbols.check_circle_rounded, size: 15, color: archive.ok),
              ],
              if (current) ...[
                const SizedBox(width: 6),
                Icon(
                  Symbols.graphic_eq_rounded,
                  size: 16,
                  color: archive.accent,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 弹幕渲染层：按播放位置推进时间线，暂停/跳转时同步状态；屏蔽词/正则/时间校准在本地处理。
class _DanmakuLayer extends ConsumerStatefulWidget {
  const _DanmakuLayer({
    super.key,
    required this.comments,
    required this.blockWords,
    required this.blockRegex,
    required this.timeOffset,
    required this.marginTop,
    required this.marginBottom,
    required this.option,
  });

  final List<DanmakuComment> comments;
  final List<String> blockWords;
  final List<String> blockRegex;
  final double timeOffset;
  final double marginTop;
  final double marginBottom;
  final danmaku.DanmakuOption option;

  @override
  ConsumerState<_DanmakuLayer> createState() => _DanmakuLayerState();
}

class _DanmakuLayerState extends ConsumerState<_DanmakuLayer> {
  danmaku.DanmakuController<dynamic>? _controller;
  Timer? _timer;
  List<DanmakuComment> _filtered = const [];
  double _cursor = -1;
  int _nextIndex = 0;
  bool _paused = false;

  @override
  void initState() {
    super.initState();
    _syncFiltered();
    _timer = Timer.periodic(const Duration(milliseconds: 80), (_) => _tick());
  }

  @override
  void didUpdateWidget(covariant _DanmakuLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final commentsChanged =
        !identical(widget.comments, oldWidget.comments) ||
        !_sameList(widget.blockWords, oldWidget.blockWords) ||
        !_sameList(widget.blockRegex, oldWidget.blockRegex);
    if (commentsChanged) {
      _syncFiltered();
      _resetTimeline();
    } else if (widget.timeOffset != oldWidget.timeOffset) {
      _resetTimeline();
    }
    if (_controller != null && !_sameOption(widget.option, oldWidget.option)) {
      _controller!.updateOption(widget.option);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  static bool _sameList(List<String> a, List<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _sameOption(danmaku.DanmakuOption a, danmaku.DanmakuOption b) =>
      a.fontSize == b.fontSize &&
      a.fontWeight == b.fontWeight &&
      a.fontFamily == b.fontFamily &&
      a.area == b.area &&
      a.duration == b.duration &&
      a.staticDuration == b.staticDuration &&
      a.opacity == b.opacity &&
      a.hideTop == b.hideTop &&
      a.hideBottom == b.hideBottom &&
      a.hideScroll == b.hideScroll &&
      a.hideSpecial == b.hideSpecial &&
      a.strokeWidth == b.strokeWidth &&
      a.massiveMode == b.massiveMode &&
      a.safeArea == b.safeArea &&
      a.lineHeight == b.lineHeight;

  void _syncFiltered() {
    _filtered = filterDanmakuComments(
      widget.comments,
      widget.blockWords,
      blockRegex: widget.blockRegex,
    );
  }

  void _resetTimeline() {
    _controller?.clear();
    _cursor = -1;
    _nextIndex = 0;
  }

  int _lowerBound(double pos) {
    var lo = 0;
    var hi = _filtered.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_filtered[mid].time < pos) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  danmaku.DanmakuContentItem<dynamic>? _parseSpecial(String raw, Color color) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List || decoded.length < 14) return null;
      final item = danmaku.SpecialDanmakuContentItem<dynamic>.fromList(
        color,
        (widget.option.fontSize * 1.25).clamp(12.0, 120.0).toDouble(),
        decoded,
        videoX: 1920,
        videoY: 1080,
      );
      if (item.text.trim().isEmpty || item.duration <= 0) return null;
      return item;
    } catch (_) {
      return null;
    }
  }

  void _emit(DanmakuComment c) {
    final controller = _controller;
    if (controller == null) return;
    final color = Color(0xFF000000 | (c.color & 0xFFFFFF));
    if (c.mode == 7) {
      final item = _parseSpecial(c.text, color);
      if (item != null) controller.addDanmaku(item);
      return;
    }
    if (c.mode >= 8) return;
    final type = switch (c.mode) {
      4 => danmaku.DanmakuItemType.bottom,
      5 => danmaku.DanmakuItemType.top,
      _ => danmaku.DanmakuItemType.scroll,
    };
    controller.addDanmaku(
      danmaku.DanmakuContentItem<dynamic>(c.text, color: color, type: type),
    );
  }

  void _tick() {
    if (!mounted) return;
    final controller = _controller;
    if (controller == null) return;
    final state = ref.read(embeddedPlayerProvider);
    if (state.file == null || !state.active) return;
    if (!state.playing) {
      if (!_paused) {
        _paused = true;
        controller.pause();
      }
      return;
    }
    if (_paused) {
      _paused = false;
      controller.resume();
    }
    if (_filtered.isEmpty || state.loading) return;
    final pos = state.position.inMilliseconds / 1000.0 - widget.timeOffset;
    if (_cursor < 0 || pos < _cursor - 0.5 || pos > _cursor + 1.5) {
      controller.clear();
      _cursor = pos;
      _nextIndex = _lowerBound(pos);
      return;
    }
    while (_nextIndex < _filtered.length && _filtered[_nextIndex].time <= pos) {
      _emit(_filtered[_nextIndex]);
      _nextIndex++;
    }
    _cursor = pos;
  }

  @override
  Widget build(BuildContext context) {
    final screen = danmaku.DanmakuScreen<dynamic>(
      key: const ValueKey('player-danmaku-screen'),
      createdController: (controller) {
        _controller = controller;
        if (_paused) controller.pause();
      },
      option: widget.option,
    );
    if (widget.marginTop <= 0 && widget.marginBottom <= 0) return screen;
    return LayoutBuilder(
      builder: (context, constraints) {
        var top = widget.marginTop;
        var bottom = widget.marginBottom;
        final total = top + bottom;
        if (total > constraints.maxHeight && total > 0) {
          final scale = constraints.maxHeight / total;
          top *= scale;
          bottom *= scale;
        }
        return Padding(
          key: const ValueKey('player-danmaku-padding'),
          padding: EdgeInsets.only(top: top, bottom: bottom),
          child: screen,
        );
      },
    );
  }
}

class _MobilePlayerTopBar extends ConsumerWidget {
  const _MobilePlayerTopBar({
    required this.onBack,
    required this.onShowControls,
    required this.onSkipOp,
    required this.onOpenMore,
  });

  final VoidCallback onBack;
  final VoidCallback onShowControls;
  final ValueChanged<int> onSkipOp;
  final VoidCallback onOpenMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final opSeconds = ref.watch(uiPrefsProvider.select((p) => p.opSkipSeconds));
    final data = ref.watch(
      embeddedPlayerProvider.select((s) {
        String? chapter;
        if (s.chapters.isNotEmpty) {
          chapter = s.chapters.first.displayTitle;
          for (final c in s.chapters) {
            if (c.start <= s.position) {
              chapter = c.displayTitle;
            } else {
              break;
            }
          }
          final current = chapter;
          if (current != null && current.length > 10) {
            chapter = '${current.substring(0, 9)}…';
          }
        }
        return (s.displayTitle, s.episodeLabel, s.error, chapter);
      }),
    );
    final title = data.$1;
    final epLabel = data.$2;
    final error = data.$3;
    final chapter = data.$4;
    final subParts = <String>[
      if (epLabel.isNotEmpty) epLabel,
      if (chapter != null && chapter.isNotEmpty) chapter,
      if (error != null && error.isNotEmpty) '播放提示：$error',
    ];
    return Container(
      key: const ValueKey('player-mobile-top-bar'),
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: 0.64),
            const Color(0xFF0B0A10).withValues(alpha: 0.24),
          ],
        ),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(16)),
        border: Border(
          bottom: BorderSide(color: Colors.white.withValues(alpha: 0.09)),
        ),
      ),
      padding: EdgeInsets.fromLTRB(
        4,
        MediaQuery.paddingOf(context).top + 4,
        8,
        8,
      ),
      child: Row(
        children: [
          ArchiveIconButton(
            icon: Symbols.arrow_back_rounded,
            tooltip: '返回',
            size: 38,
            iconSize: 22,
            onPressed: onBack,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: ArchiveFonts.sans,
                    fontFamilyFallback: ArchiveFonts.sansFallback,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                    height: 1.2,
                  ),
                ),
                if (subParts.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subParts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: ArchiveFonts.sans,
                      fontFamilyFallback: ArchiveFonts.sansFallback,
                      fontSize: 11,
                      color: error != null && error.isNotEmpty
                          ? archive.warn
                          : Colors.white.withValues(alpha: 0.82),
                      height: 1.2,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 6),
          _OpSkipButton(
            seconds: opSeconds,
            onSkip: () {
              onShowControls();
              onSkipOp(opSeconds);
            },
            onConfigure: () => unawaited(_configureOpSkipFromMobile(context)),
            onLongPress: () => unawaited(_configureOpSkipFromMobile(context)),
          ),
          const SizedBox(width: 4),
          ArchiveIconButton(
            icon: Symbols.more_horiz_rounded,
            tooltip: '更多',
            size: 38,
            iconSize: 22,
            onPressed: onOpenMore,
          ),
        ],
      ),
    );
  }

  Future<void> _configureOpSkipFromMobile(BuildContext context) async {
    onShowControls();
    await showPlayerOpSkipDialog(context);
    onShowControls();
  }
}

class _MobilePlayerBottomBar extends ConsumerStatefulWidget {
  const _MobilePlayerBottomBar({
    required this.onShowControls,
    required this.drawerOpen,
    required this.onToggleDrawer,
    required this.onLock,
    required this.onOpenMore,
    required this.onAction,
  });

  final VoidCallback onShowControls;
  final bool drawerOpen;
  final VoidCallback onToggleDrawer;
  final VoidCallback onLock;
  final VoidCallback onOpenMore;
  final ValueChanged<MobilePlayerButton> onAction;

  @override
  ConsumerState<_MobilePlayerBottomBar> createState() =>
      _MobilePlayerBottomBarState();
}

class _MobilePlayerBottomBarState
    extends ConsumerState<_MobilePlayerBottomBar> {
  Duration? _dragPosition;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(embeddedPlayerProvider);
    final prefs = ref.watch(uiPrefsProvider);
    final archive = context.archive;
    final notifier = ref.read(embeddedPlayerProvider.notifier);
    final showControls = widget.onShowControls;
    final durationMs = state.duration.inMilliseconds.toDouble();
    final hasDuration = durationMs > 0;
    final maxMs = hasDuration ? durationMs : 1.0;
    final displayPosition = _dragPosition ?? state.position;
    final valueMs = displayPosition.inMilliseconds.toDouble().clamp(0.0, maxMs);
    final bufferedMs = state.buffered.inMilliseconds.toDouble().clamp(
      0.0,
      maxMs,
    );
    final progressTheme = playerSliderTheme(archive).copyWith(
      trackHeight: 7,
      thumbColor: Colors.white,
      activeTrackColor: Colors.transparent,
      inactiveTrackColor: Colors.transparent,
      disabledActiveTrackColor: Colors.transparent,
      disabledInactiveTrackColor: Colors.transparent,
      thumbShape: const RoundSliderThumbShape(
        enabledThumbRadius: 9.5,
        disabledThumbRadius: 9.5,
        elevation: 2,
        pressedElevation: 5,
      ),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 24),
      overlayColor: archive.tint(0.16),
    );
    final volumeIcon = state.volume <= 0
        ? Symbols.volume_off_rounded
        : (state.volume < 50
              ? Symbols.volume_down_rounded
              : Symbols.volume_up_rounded);
    final bottomInset = MediaQuery.paddingOf(context).bottom.clamp(0.0, 24.0);
    final buttons = <MobilePlayerButton>[
      for (final button in MobilePlayerButton.values)
        if (button == MobilePlayerButton.more ||
            prefs.mobilePlayerButtons.contains(button.id))
          button,
    ];
    Widget actionButton(
      MobilePlayerButton button,
      IconData icon,
      String tooltip, {
      bool active = false,
      double iconSize = 20,
    }) => ArchiveIconButton(
      icon: icon,
      tooltip: tooltip,
      size: 36,
      iconSize: iconSize,
      active: active,
      onPressed: () {
        showControls();
        widget.onAction(button);
      },
    );
    Widget buildButton(MobilePlayerButton button) {
      switch (button) {
        case MobilePlayerButton.playPause:
          return _PlayerPrimaryButton(
            icon: state.playing
                ? Symbols.pause_rounded
                : (state.completed
                      ? Symbols.replay_rounded
                      : Symbols.play_arrow_rounded),
            tooltip: state.playing ? '暂停' : '播放',
            onPressed: () {
              showControls();
              unawaited(notifier.togglePlay());
            },
          );
        case MobilePlayerButton.previous:
          return ArchiveIconButton(
            icon: Symbols.skip_previous_rounded,
            tooltip: '上一集',
            size: 36,
            iconSize: 22,
            onPressed: state.hasPrevious
                ? () {
                    showControls();
                    unawaited(notifier.previousEpisode());
                  }
                : null,
          );
        case MobilePlayerButton.next:
          return ArchiveIconButton(
            icon: Symbols.skip_next_rounded,
            tooltip: '下一集',
            size: 36,
            iconSize: 22,
            onPressed: state.hasNext
                ? () {
                    showControls();
                    unawaited(notifier.nextEpisode());
                  }
                : null,
          );
        case MobilePlayerButton.mute:
          return ArchiveIconButton(
            icon: volumeIcon,
            tooltip: state.volume <= 0 ? '取消静音' : '静音',
            size: 36,
            iconSize: 20,
            onPressed: () {
              showControls();
              unawaited(notifier.toggleMute());
            },
          );
        case MobilePlayerButton.danmaku:
          return ArchiveIconButton(
            icon: Symbols.subtitles_rounded,
            tooltip: '弹幕开关',
            size: 36,
            iconSize: 20,
            active: prefs.danmakuEnabled,
            onPressed: () {
              showControls();
              ref
                  .read(uiPrefsProvider.notifier)
                  .setDanmakuEnabled(!prefs.danmakuEnabled);
            },
          );
        case MobilePlayerButton.episodes:
          return ArchiveIconButton(
            icon: Symbols.playlist_play_rounded,
            tooltip: '选集',
            size: 36,
            iconSize: 21,
            active: widget.drawerOpen,
            onPressed: widget.onToggleDrawer,
          );
        case MobilePlayerButton.lock:
          return ArchiveIconButton(
            icon: Symbols.lock_open_rounded,
            tooltip: '锁定控件',
            size: 36,
            iconSize: 19,
            onPressed: () {
              showControls();
              widget.onLock();
            },
          );
        case MobilePlayerButton.more:
          return ArchiveIconButton(
            icon: Symbols.more_horiz_rounded,
            tooltip: '更多',
            size: 36,
            iconSize: 22,
            onPressed: widget.onOpenMore,
          );
        case MobilePlayerButton.speed:
          return actionButton(
            button,
            Symbols.speed_rounded,
            '倍速',
            active: (state.rate - 1.0).abs() > 0.001,
          );
        case MobilePlayerButton.quality:
          return actionButton(
            button,
            Symbols.hd_rounded,
            '画质与超分',
            active: prefs.anime4kMode != Anime4kMode.off,
          );
        case MobilePlayerButton.chapters:
          return actionButton(button, Symbols.bookmarks_rounded, '章节');
        case MobilePlayerButton.tracks:
          return actionButton(button, Symbols.closed_caption_rounded, '音轨与字幕');
        case MobilePlayerButton.subtitleStyle:
          return actionButton(button, Symbols.subtitles_gear_rounded, '字幕样式');
        case MobilePlayerButton.danmakuSettings:
          return actionButton(button, Symbols.tune_rounded, '弹幕设置');
        case MobilePlayerButton.abLoop:
          return actionButton(button, Symbols.autorenew_rounded, 'A-B 循环');
        case MobilePlayerButton.sleepTimer:
          return actionButton(button, Symbols.schedule_rounded, '定时关闭');
        case MobilePlayerButton.screenshot:
          return actionButton(button, Symbols.photo_camera_rounded, '截图');
        case MobilePlayerButton.aspect:
          return actionButton(
            button,
            Symbols.aspect_ratio_rounded,
            '画面比例',
            active: prefs.playerAspect != PlayerVideoAspect.fit,
          );
        case MobilePlayerButton.zoom:
          return actionButton(
            button,
            Symbols.zoom_in_rounded,
            '画面缩放',
            active: (state.videoZoom - 1.0).abs() > 0.005,
          );
        case MobilePlayerButton.repeat:
          return actionButton(
            button,
            prefs.playerRepeatMode == PlayerRepeatMode.one
                ? Symbols.repeat_one_rounded
                : Symbols.repeat_rounded,
            '循环模式',
            active: prefs.playerRepeatMode != PlayerRepeatMode.off,
          );
        case MobilePlayerButton.shuffle:
          return actionButton(
            button,
            Symbols.shuffle_rounded,
            '随机播放',
            active: prefs.playerShuffle,
          );
        case MobilePlayerButton.orientation:
          return actionButton(
            button,
            Symbols.screen_rotation_rounded,
            '屏幕方向',
            active: prefs.playerOrientation != PlayerOrientationMode.landscape,
          );
        case MobilePlayerButton.gestureSettings:
          return actionButton(button, Symbols.touch_app_rounded, '手势与控制');
      }
    }

    return Container(
      key: const ValueKey('player-mobile-bottom-bar'),
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            const Color(0xFF0B0A10).withValues(alpha: 0.74),
            const Color(0xFF0B0A10).withValues(alpha: 0.34),
          ],
        ),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.09)),
        ),
      ),
      padding: EdgeInsets.fromLTRB(10, 4, 10, 6 + bottomInset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 42,
                child: Text(
                  fmtTime(displayPosition.inSeconds),
                  style: archiveMonoStyle(
                    size: 10.5,
                    color: Colors.white.withValues(alpha: 0.94),
                  ),
                ),
              ),
              Expanded(
                child: SizedBox(
                  height: 46,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            key: const ValueKey('player-progress-track'),
                            painter: PlayerProgressPainter(
                              valueMs: valueMs,
                              bufferedMs: bufferedMs,
                              maxMs: maxMs,
                              chapters: state.chapters,
                              durationMs: durationMs,
                              accent: archive.accent,
                              accent2: archive.accent2,
                              trackInset: 24,
                            ),
                          ),
                        ),
                      ),
                      SliderTheme(
                        data: progressTheme,
                        child: Slider(
                          key: const ValueKey('player-mobile-progress-slider'),
                          value: valueMs,
                          max: maxMs,
                          onChanged: hasDuration
                              ? (v) {
                                  showControls();
                                  setState(() {
                                    _dragPosition = Duration(
                                      milliseconds: v.round(),
                                    );
                                  });
                                }
                              : null,
                          onChangeEnd: hasDuration
                              ? (v) {
                                  setState(() => _dragPosition = null);
                                  unawaited(
                                    notifier.seek(
                                      Duration(milliseconds: v.round()),
                                    ),
                                  );
                                  showControls();
                                }
                              : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                width: 42,
                child: Text(
                  fmtTime(state.duration.inSeconds),
                  textAlign: TextAlign.right,
                  style: archiveMonoStyle(
                    size: 10.5,
                    color: Colors.white.withValues(alpha: 0.78),
                  ),
                ),
              ),
            ],
          ),
          LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: constraints.maxWidth),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [for (final button in buttons) buildButton(button)],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MobileMoreSheet extends ConsumerWidget {
  const _MobileMoreSheet({
    required this.anchorContext,
    required this.onShowControls,
    required this.onScreenshot,
    required this.onToggleDrawer,
    required this.abLoopHasA,
    required this.abLoopActive,
    required this.onAbLoop,
    required this.onLock,
    required this.onSleepTimer,
    required this.sleepActive,
    required this.onAspect,
    required this.onZoom,
    required this.onOrientation,
    required this.onRepeat,
    required this.onButtons,
  });

  final BuildContext anchorContext;
  final VoidCallback onShowControls;
  final VoidCallback onScreenshot;
  final VoidCallback onToggleDrawer;
  final bool abLoopHasA;
  final bool abLoopActive;
  final VoidCallback onAbLoop;
  final VoidCallback onLock;
  final VoidCallback onSleepTimer;
  final bool sleepActive;
  final VoidCallback onAspect;
  final VoidCallback onZoom;
  final VoidCallback onOrientation;
  final VoidCallback onRepeat;
  final VoidCallback onButtons;

  Future<void> _run(
    BuildContext sheetContext,
    Future<void> Function() show,
  ) async {
    onShowControls();
    Navigator.of(sheetContext).pop();
    await show();
    onShowControls();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final prefs = ref.watch(uiPrefsProvider);
    final chapters = ref.watch(
      embeddedPlayerProvider.select((s) => s.chapters),
    );
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF14111A).withValues(alpha: 0.88),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(top: BorderSide(color: archive.lineStrong)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text('播放器功能', style: context.texts.titleMedium),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _MobileMoreTile(
                    icon: Symbols.hd_rounded,
                    label: '画质与超分',
                    onTap: () => _run(
                      context,
                      () => showPlayerQualityDialog(anchorContext),
                    ),
                  ),
                  _MobileMoreTile(
                    icon: Symbols.speed_rounded,
                    label: '播放倍速',
                    onTap: () => _run(
                      context,
                      () => showPlayerSpeedDialog(anchorContext),
                    ),
                  ),
                  _MobileMoreTile(
                    icon: Symbols.bookmarks_rounded,
                    label: '章节',
                    enabled: chapters.isNotEmpty,
                    onTap: chapters.isEmpty
                        ? null
                        : () => _run(
                            context,
                            () => showPlayerChaptersDialog(anchorContext),
                          ),
                  ),
                  _MobileMoreTile(
                    icon: Symbols.closed_caption_rounded,
                    label: '音轨与字幕',
                    onTap: () => _run(
                      context,
                      () => showPlayerTracksDialog(anchorContext),
                    ),
                  ),
                  _MobileMoreTile(
                    icon: Symbols.subtitles_gear_rounded,
                    label: '字幕样式',
                    onTap: () => _run(
                      context,
                      () => showPlayerSubtitleSettingsDialog(anchorContext),
                    ),
                  ),
                  _MobileMoreTile(
                    icon: Symbols.subtitles_rounded,
                    label: prefs.danmakuEnabled ? '弹幕：开' : '弹幕：关',
                    active: prefs.danmakuEnabled,
                    onTap: () {
                      onShowControls();
                      ref
                          .read(uiPrefsProvider.notifier)
                          .setDanmakuEnabled(!prefs.danmakuEnabled);
                    },
                  ),
                  _MobileMoreTile(
                    icon: Symbols.tune_rounded,
                    label: '弹幕设置',
                    onTap: () => _run(
                      context,
                      () => showPlayerDanmakuSettingsDialog(anchorContext),
                    ),
                  ),
                  _MobileMoreTile(
                    icon: Symbols.fast_forward_rounded,
                    label: '跳过 OP 设置',
                    onTap: () => _run(
                      context,
                      () => showPlayerOpSkipDialog(anchorContext),
                    ),
                  ),
                  _MobileMoreTile(
                    icon: Symbols.photo_camera_rounded,
                    label: '截图',
                    onTap: () {
                      onShowControls();
                      Navigator.of(context).pop();
                      onScreenshot();
                    },
                  ),
                  _MobileMoreTile(
                    icon: Symbols.playlist_play_rounded,
                    label: '选集',
                    onTap: () {
                      onShowControls();
                      Navigator.of(context).pop();
                      onToggleDrawer();
                    },
                  ),
                  _MobileMoreTile(
                    icon: Symbols.touch_app_rounded,
                    label: '手势与控制',
                    onTap: () => _run(
                      context,
                      () => showPlayerGestureSettingsDialog(anchorContext),
                    ),
                  ),
                  _MobileMoreTile(
                    icon: Symbols.lock_rounded,
                    label: '锁定屏幕',
                    onTap: () {
                      onShowControls();
                      Navigator.of(context).pop();
                      onLock();
                    },
                  ),
                  _MobileMoreTile(
                    icon: Symbols.repeat_rounded,
                    label: abLoopActive
                        ? 'A-B 循环中'
                        : (abLoopHasA ? 'A-B 设 B 点' : 'A-B 循环'),
                    active: abLoopActive,
                    onTap: () {
                      onShowControls();
                      Navigator.of(context).pop();
                      onAbLoop();
                    },
                  ),
                  _MobileMoreTile(
                    icon: Symbols.schedule_rounded,
                    label: sleepActive ? '定时关闭（开）' : '定时关闭',
                    active: sleepActive,
                    onTap: () {
                      Navigator.of(context).pop();
                      onSleepTimer();
                    },
                  ),
                  _MobileMoreTile(
                    icon: Symbols.aspect_ratio_rounded,
                    label: '画面比例',
                    active: prefs.playerAspect != PlayerVideoAspect.fit,
                    onTap: () {
                      onShowControls();
                      Navigator.of(context).pop();
                      onAspect();
                    },
                  ),
                  _MobileMoreTile(
                    icon: Symbols.zoom_in_rounded,
                    label: '画面缩放',
                    onTap: () {
                      onShowControls();
                      Navigator.of(context).pop();
                      onZoom();
                    },
                  ),
                  _MobileMoreTile(
                    icon: Symbols.screen_rotation_rounded,
                    label: '屏幕方向',
                    active:
                        prefs.playerOrientation !=
                        PlayerOrientationMode.landscape,
                    onTap: () {
                      onShowControls();
                      Navigator.of(context).pop();
                      onOrientation();
                    },
                  ),
                  _MobileMoreTile(
                    icon: Symbols.repeat_rounded,
                    label: '循环与随机',
                    active:
                        prefs.playerRepeatMode != PlayerRepeatMode.off ||
                        prefs.playerShuffle,
                    onTap: () {
                      onShowControls();
                      Navigator.of(context).pop();
                      onRepeat();
                    },
                  ),
                  _MobileMoreTile(
                    icon: Symbols.dashboard_customize_rounded,
                    label: '播放器按钮',
                    onTap: () {
                      onShowControls();
                      Navigator.of(context).pop();
                      onButtons();
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MobileMoreTile extends StatefulWidget {
  const _MobileMoreTile({
    required this.icon,
    required this.label,
    this.onTap,
    this.active = false,
    this.enabled = true,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool active;
  final bool enabled;

  @override
  State<_MobileMoreTile> createState() => _MobileMoreTileState();
}

class _MobileMoreTileState extends State<_MobileMoreTile> {
  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final enabled = widget.enabled && widget.onTap != null;
    final highlight = widget.active;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: enabled ? widget.onTap : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        width: 86,
        height: 68,
        decoration: BoxDecoration(
          color: highlight
              ? archive.tint(0.18)
              : Colors.white.withValues(alpha: enabled ? 0.04 : 0.02),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: highlight ? archive.tint(0.45) : archive.line,
          ),
        ),
        child: Opacity(
          opacity: enabled ? 1 : 0.35,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                widget.icon,
                size: 22,
                color: highlight ? archive.accent : archive.text,
              ),
              const SizedBox(height: 5),
              Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: ArchiveFonts.sans,
                  fontFamilyFallback: ArchiveFonts.sansFallback,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: highlight ? archive.accent : archive.textDim,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SeekRipple extends StatelessWidget {
  const _SeekRipple({required this.forward, required this.label});

  final bool forward;
  final String label;

  @override
  Widget build(BuildContext context) {
    final radius = Radius.circular(999);
    final icon = Icon(
      forward ? Symbols.fast_forward_rounded : Symbols.fast_rewind_rounded,
      size: 20,
      color: Colors.white.withValues(alpha: 0.72),
    );
    return Container(
      key: const ValueKey('player-seek-ripple'),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: forward
            ? BorderRadius.horizontal(left: radius)
            : BorderRadius.horizontal(right: radius),
      ),
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!forward) icon,
            if (!forward) const SizedBox(width: 4),
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontFamily: ArchiveFonts.sans,
                fontFamilyFallback: ArchiveFonts.sansFallback,
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: Colors.white.withValues(alpha: 0.92),
                height: 1.1,
              ),
            ),
            if (forward) const SizedBox(width: 4),
            if (forward) icon,
          ],
        ),
      ),
    );
  }
}

class _LockSlider extends StatefulWidget {
  const _LockSlider({required this.onUnlock});

  final VoidCallback onUnlock;

  @override
  State<_LockSlider> createState() => _LockSliderState();
}

class _LockSliderState extends State<_LockSlider> {
  static const double _trackWidth = 208;
  static const double _knobSize = 48;
  static const double _padding = 4;

  double _offset = 0;

  double get _maxOffset => _trackWidth - _knobSize - _padding * 2;

  void _onDragUpdate(DragUpdateDetails details) {
    setState(() {
      _offset = (_offset + details.delta.dx).clamp(0.0, _maxOffset);
    });
  }

  void _onDragEnd([DragEndDetails? _]) {
    if (_offset >= _maxOffset * 0.8) {
      widget.onUnlock();
      return;
    }
    setState(() => _offset = 0);
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final progress = _maxOffset > 0
        ? (_offset / _maxOffset).clamp(0.0, 1.0)
        : 0.0;
    return GestureDetector(
      key: const ValueKey('player-lock-slider'),
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: _onDragEnd,
      onHorizontalDragCancel: _onDragEnd,
      child: Container(
        width: _trackWidth,
        height: 56,
        padding: const EdgeInsets.all(_padding),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.54),
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
        ),
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: Opacity(
                  opacity: (1 - progress).clamp(0.0, 1.0),
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 44),
                      child: Text(
                        '滑动解锁',
                        style: TextStyle(
                          fontFamily: ArchiveFonts.sans,
                          fontFamilyFallback: ArchiveFonts.sansFallback,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Colors.white.withValues(alpha: 0.84),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Transform.translate(
              offset: Offset(_offset, 0),
              child: Container(
                key: const ValueKey('player-lock-knob'),
                width: _knobSize,
                height: _knobSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: archive.gradient,
                  boxShadow: [
                    BoxShadow(
                      color: archive.accent.withValues(alpha: 0.28),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: Icon(
                  progress > 0.5
                      ? Symbols.lock_open_rounded
                      : Symbols.lock_rounded,
                  size: 22,
                  color: archive.accentInk,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
