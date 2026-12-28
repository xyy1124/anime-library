import 'dart:convert';
import 'dart:io';

class WindowBounds {
  const WindowBounds({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final double x;
  final double y;
  final double width;
  final double height;

  factory WindowBounds.fromJson(Map<String, dynamic> json) => WindowBounds(
    x: (json['x'] as num).toDouble(),
    y: (json['y'] as num).toDouble(),
    width: (json['width'] as num).toDouble(),
    height: (json['height'] as num).toDouble(),
  );

  Map<String, dynamic> toJson() => {
    'x': x,
    'y': y,
    'width': width,
    'height': height,
  };

  @override
  bool operator ==(Object other) =>
      other is WindowBounds &&
      other.x == x &&
      other.y == y &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(x, y, width, height);
}

/// 播放器内核：内嵌 media_kit 或外接 mpv-lazy。
enum PlayerMode {
  embedded('embedded', '内嵌播放器'),
  external('external', '外接 MPV');

  const PlayerMode(this.id, this.label);

  final String id;
  final String label;

  static PlayerMode parse(Object? value) {
    for (final mode in PlayerMode.values) {
      if (mode.id == value) return mode;
    }
    return PlayerMode.embedded;
  }
}

/// Anime4K 画质档（对齐 Kazumi 的两档预设）。
enum Anime4kMode {
  off('off', '关闭', '不启用超分，最省性能'),
  efficiency('efficiency', '效率档', 'Anime4K S/M 模型，开销较低'),
  quality('quality', '质量档', 'Anime4K VL 模型，需要较强图形性能');

  const Anime4kMode(this.id, this.label, this.description);

  final String id;
  final String label;
  final String description;

  static Anime4kMode parse(Object? value) {
    for (final mode in Anime4kMode.values) {
      if (mode.id == value) return mode;
    }
    return Anime4kMode.off;
  }
}

enum Anime4kShaderKind {
  fragment('fragment', '片段着色器', 'Anime4K 原版，兼容性最好'),
  compute('compute', '计算着色器', '面向 mpv gpu-next 的计算管线，首次编译稍慢，运行通常更省显卡');

  const Anime4kShaderKind(this.id, this.label, this.description);

  final String id;
  final String label;
  final String description;

  static Anime4kShaderKind parse(Object? value) {
    for (final kind in Anime4kShaderKind.values) {
      if (kind.id == value) return kind;
    }
    return Anime4kShaderKind.fragment;
  }
}

/// 手机播放页屏幕方向。
enum PlayerOrientationMode {
  landscape('landscape', '横屏'),
  portrait('portrait', '竖屏'),
  auto('auto', '自动旋转');

  const PlayerOrientationMode(this.id, this.label);

  final String id;
  final String label;

  static PlayerOrientationMode parse(Object? value) {
    for (final mode in PlayerOrientationMode.values) {
      if (mode.id == value) return mode;
    }
    return PlayerOrientationMode.landscape;
  }
}

/// 手机播放页画面比例（对齐 NeoPlayer 的 Fit / Stretch / Crop 与常用比例）。
enum PlayerVideoAspect {
  fit('fit', '适应'),
  stretch('stretch', '拉伸'),
  crop('crop', '裁剪填充'),
  r16x9('16:9', '16:9'),
  r4x3('4:3', '4:3'),
  r21x9('21:9', '21:9'),
  r1x1('1:1', '1:1');

  const PlayerVideoAspect(this.id, this.label);

  final String id;
  final String label;

  static PlayerVideoAspect parse(Object? value) {
    for (final aspect in PlayerVideoAspect.values) {
      if (aspect.id == value) return aspect;
    }
    return PlayerVideoAspect.fit;
  }
}

/// 播放队列循环方式。
enum PlayerRepeatMode {
  off('off', '不循环'),
  all('all', '列表循环'),
  one('one', '单集循环');

  const PlayerRepeatMode(this.id, this.label);

  final String id;
  final String label;

  static PlayerRepeatMode parse(Object? value) {
    for (final mode in PlayerRepeatMode.values) {
      if (mode.id == value) return mode;
    }
    return PlayerRepeatMode.off;
  }
}

/// 手机播放页可自定义显示的功能按钮（顺序即底栏从左到右的显示顺序）。
enum MobilePlayerButton {
  playPause('playPause', '播放/暂停'),
  previous('previous', '上一集'),
  next('next', '下一集'),
  mute('mute', '静音'),
  danmaku('danmaku', '弹幕开关'),
  episodes('episodes', '选集'),
  lock('lock', '锁定控件'),
  speed('speed', '倍速'),
  quality('quality', '画质与超分'),
  chapters('chapters', '章节'),
  tracks('tracks', '音轨与字幕'),
  subtitleStyle('subtitleStyle', '字幕样式'),
  danmakuSettings('danmakuSettings', '弹幕设置'),
  abLoop('abLoop', 'A-B 循环'),
  sleepTimer('sleepTimer', '定时关闭'),
  screenshot('screenshot', '截图'),
  aspect('aspect', '画面比例'),
  zoom('zoom', '画面缩放'),
  repeat('repeat', '循环模式'),
  shuffle('shuffle', '随机播放'),
  orientation('orientation', '屏幕方向'),
  gestureSettings('gestureSettings', '手势与控制'),
  more('more', '更多');

  const MobilePlayerButton(this.id, this.label);

  final String id;
  final String label;

  static MobilePlayerButton? tryParse(Object? value) {
    for (final button in MobilePlayerButton.values) {
      if (button.id == value) return button;
    }
    return null;
  }
}

const List<String> kDefaultMobilePlayerButtons = [
  'playPause',
  'previous',
  'next',
  'mute',
  'danmaku',
  'episodes',
  'lock',
  'more',
];

List<String> normalizeMobilePlayerButtons(Iterable<String> raw) {
  final enabled = raw.toSet();
  final result = <String>[
    for (final button in MobilePlayerButton.values)
      if (enabled.contains(button.id)) button.id,
  ];
  if (!result.contains(MobilePlayerButton.more.id)) {
    result.add(MobilePlayerButton.more.id);
  }
  return List<String>.unmodifiable(result);
}

/// 界面偏好，存放在 `<root>/data/ui-prefs.json`。
class UiPrefs {
  const UiPrefs({
    this.themeId = defaultThemeId,
    this.closeToTray = false,
    this.windowBounds,
    this.windowMaximized = false,
    this.lastScanMode,
    this.scanRoots,
    this.scanDirs = const [],
    this.playerMode = PlayerMode.embedded,
    this.anime4kMode = Anime4kMode.off,
    this.anime4kShader = Anime4kShaderKind.fragment,
    this.opSkipSeconds = 90,
    this.playerVolume = 100.0,
    this.doubleTapSeekSeconds = 10,
    this.doubleTapAreaPercent = 30,
    this.holdSpeedRate = 3.0,
    this.gestureSeekSwipeSeconds = 180,
    this.gestureDoubleTapSeek = true,
    this.gestureDoubleTapPlay = true,
    this.gesturePinchZoom = true,
    this.gestureBrightness = true,
    this.gestureVolume = true,
    this.gestureSwapVolumeBrightness = false,
    this.gestureSwipeSeek = true,
    this.gestureLongPressSpeed = true,
    this.showGestureFeedback = true,
    this.playerOrientation = PlayerOrientationMode.landscape,
    this.playerAspect = PlayerVideoAspect.fit,
    this.playerRepeatMode = PlayerRepeatMode.off,
    this.playerShuffle = false,
    this.mobilePlayerButtons = kDefaultMobilePlayerButtons,
    this.danmakuEnabled = true,
    this.danmakuOpacity = 0.85,
    this.danmakuFontSize = 18,
    this.danmakuArea = 0.8,
    this.danmakuSpeed = 10,
    this.danmakuBlockWords = const [],
    this.danmakuBlockRegex = const [],
    this.danmakuScroll = true,
    this.danmakuTop = true,
    this.danmakuBottom = true,
    this.danmakuSpecial = true,
    this.danmakuStroke = true,
    this.danmakuStrokeWidth = 1.8,
    this.danmakuFontWeight = 5,
    this.danmakuLineHeight = 1.5,
    this.danmakuStaticDuration = 5.0,
    this.danmakuFollowSpeed = true,
    this.danmakuMassive = false,
    this.danmakuSafeArea = true,
    this.danmakuTimeOffset = 0.0,
    this.danmakuMarginTop = 0.0,
    this.danmakuMarginBottom = 0.0,
    this.subtitleFont = defaultSubtitleFont,
    this.subtitleFontSize = 55.0,
    this.subtitleScale = 1.0,
    this.subtitleColor = defaultSubtitleColor,
    this.subtitleOutlineSize = 4.0,
    this.subtitleOutlineColor = '000000',
    this.subtitleBlur = 1.0,
    this.subtitleMarginY = 8,
    this.subtitleOverrideAss = false,
    this.subtitleAutoLoad = 'fuzzy',
  });

  static const String defaultSubtitleFont = 'LXGW WenKai Mono';
  static const String defaultSubtitleColor = 'FFD766';
  static const List<String> subtitleAutoLoadModes = ['fuzzy', 'exact', 'no'];

  static const String defaultThemeId = 'vermilion';

  final String themeId;
  final bool closeToTray;
  final WindowBounds? windowBounds;
  final bool windowMaximized;
  final String? lastScanMode;

  /// 上次扫描设置里勾选的根目录名称；null 表示从未设置（对话框默认全选）。
  final List<String>? scanRoots;

  /// 上次扫描设置里勾选的番剧子目录（绝对路径）。
  final List<String> scanDirs;

  final PlayerMode playerMode;
  final Anime4kMode anime4kMode;
  final Anime4kShaderKind anime4kShader;

  /// 「跳 OP」按钮从当前位置向后跳过的时长秒数（5–600）。
  final int opSkipSeconds;

  /// 上次非静音的内嵌播放器音量（0–100），启动后自动恢复。
  final double playerVolume;

  /// 手机播放页双击左/右快进的单次秒数（5–30），连点可累加。
  final int doubleTapSeekSeconds;

  /// 手机播放页左/右双击判定区占屏宽百分比（20–40）。
  final int doubleTapAreaPercent;

  /// 手机播放页长按临时快进的目标倍速（2.0–4.0）。
  final double holdSpeedRate;

  /// 手机播放页横向滑动调进度时一屏宽度对应的秒数（60–600）。
  final int gestureSeekSwipeSeconds;

  /// 手机播放页左右双击/连点快进快退开关。
  final bool gestureDoubleTapSeek;

  /// 手机播放页中间双击暂停/继续开关。
  final bool gestureDoubleTapPlay;

  /// 手机播放页双指缩放画面开关。
  final bool gesturePinchZoom;

  /// 手机播放页上下滑调亮度手势开关（使用手机系统/窗口原生亮度）。
  final bool gestureBrightness;

  /// 手机播放页上下滑调音量手势开关（使用手机系统媒体音量）。
  final bool gestureVolume;

  /// 手机播放页左右半屏的音量/亮度手势互换。
  final bool gestureSwapVolumeBrightness;

  /// 手机播放页横向滑动调进度开关。
  final bool gestureSwipeSeek;

  /// 手机播放页长按临时变速开关。
  final bool gestureLongPressSpeed;

  /// 是否显示手势操作提示（进度/亮度/缩放 OSD 与双击边缘提示）。
  final bool showGestureFeedback;

  /// 播放页屏幕方向（手机端生效）。
  final PlayerOrientationMode playerOrientation;

  /// 播放页画面比例。
  final PlayerVideoAspect playerAspect;

  /// 播放队列循环方式。
  final PlayerRepeatMode playerRepeatMode;

  /// 是否随机播放下一条/下一集。
  final bool playerShuffle;

  /// 手机播放页底栏显示的按钮（「更多」始终保留）。
  final List<String> mobilePlayerButtons;

  final bool danmakuEnabled;

  /// 0.1 - 1.0。
  final double danmakuOpacity;

  /// 逻辑字号（像素）。
  final double danmakuFontSize;

  /// 弹幕显示区域比例 0.1 - 1.0。
  final double danmakuArea;

  /// 滚动弹幕横穿屏幕所需秒数（越小越快）。
  final double danmakuSpeed;

  final List<String> danmakuBlockWords;

  /// 正则屏蔽规则（每行一条，忽略大小写；非法表达式会被忽略）。
  final List<String> danmakuBlockRegex;

  /// 弹幕类型开关：滚动/顶部/底部/特殊（高级）弹幕。
  final bool danmakuScroll;
  final bool danmakuTop;
  final bool danmakuBottom;
  final bool danmakuSpecial;

  /// 弹幕描边开关与描边宽度。
  final bool danmakuStroke;
  final double danmakuStrokeWidth;

  /// FontWeight.values 的下标（0 = w100 ... 8 = w900），默认 5 = w600。
  final int danmakuFontWeight;

  final double danmakuLineHeight;

  /// 顶部/底部固定弹幕停留秒数。
  final double danmakuStaticDuration;

  /// 弹幕滚动/停留时长是否随播放倍速同比缩放。
  final bool danmakuFollowSpeed;

  /// 轨道占满时允许叠加（海量弹幕模式）。
  final bool danmakuMassive;

  /// 为底部字幕预留空间。
  final bool danmakuSafeArea;

  /// 弹幕时间校准（秒）：正数表示弹幕延后出现。
  final double danmakuTimeOffset;

  /// 弹幕显示区域与画面顶部的距离（逻辑像素）。
  final double danmakuMarginTop;

  /// 弹幕显示区域与画面底部的距离（逻辑像素）。
  final double danmakuMarginBottom;

  // ---------------------------------------------------------------------------
  // 原生 libass 字幕（默认对齐 mpv-lazy）
  // ---------------------------------------------------------------------------

  /// libass 字体族名；随包 LXGW WenKai Mono 会被注册到 libass。
  final String subtitleFont;

  /// 非 ASS 字幕字号（mpv `sub-font-size`，mpv-lazy 为 55）。
  final double subtitleFontSize;

  /// 字幕缩放倍率（mpv `sub-scale`）。
  final double subtitleScale;

  /// 字幕主色（RRGGBB 十六进制）。
  final String subtitleColor;

  /// 描边宽度（mpv `sub-outline-size`，mpv-lazy 为 4）。
  final double subtitleOutlineSize;

  /// 描边颜色（RRGGBB 十六进制）。
  final String subtitleOutlineColor;

  /// 描边模糊（mpv `sub-blur`，mpv-lazy 为 1）。
  final double subtitleBlur;

  /// 字幕底部垂直边距（mpv `sub-margin-y`，mpv-lazy 为 8）。
  final int subtitleMarginY;

  /// 是否强制用上方样式覆盖 ASS 特效字幕（mpv `sub-ass-override`）。
  /// 默认 false：保留字幕组自带的字体、位置、卡拉OK/AA 等特效。
  final bool subtitleOverrideAss;

  /// 自动加载同名字幕：fuzzy / exact / no（mpv `sub-auto`）。
  final String subtitleAutoLoad;

  factory UiPrefs.fromJson(Map<String, dynamic> json) {
    WindowBounds? bounds;
    final rawBounds = json['windowBounds'];
    if (rawBounds is Map) {
      try {
        bounds = WindowBounds.fromJson(Map<String, dynamic>.from(rawBounds));
      } catch (_) {
        bounds = null;
      }
    }
    List<String>? scanRoots;
    if (json['scanRoots'] is List) {
      scanRoots = [
        for (final r in json['scanRoots'] as List)
          if (r is String) r,
      ];
    }
    final scanDirs = <String>[];
    if (json['scanDirs'] is List) {
      for (final d in json['scanDirs'] as List) {
        if (d is String) scanDirs.add(d);
      }
    }
    List<String> readStringList(Object? raw, {bool trim = true}) {
      final out = <String>[];
      if (raw is List) {
        for (final w in raw) {
          if (w is String && w.trim().isNotEmpty) {
            out.add(trim ? w.trim() : w);
          }
        }
      }
      return out;
    }

    final blockWords = readStringList(json['danmakuBlockWords']);
    final blockRegex = readStringList(json['danmakuBlockRegex']);
    double readNumber(Object? raw, double fallback, double low, double high) {
      if (raw is num && raw.isFinite) {
        final v = raw.toDouble();
        if (v >= low && v <= high) return v;
      }
      return fallback;
    }

    bool readBool(Object? raw, bool fallback) => raw is bool ? raw : fallback;

    int readInt(Object? raw, int fallback, int low, int high) {
      if (raw is num && raw.isFinite) {
        final v = raw.round();
        if (v >= low && v <= high) return v;
      }
      return fallback;
    }

    String readHexColor(Object? raw, String fallback) {
      if (raw is String) {
        final value = raw.replaceFirst('#', '').trim().toUpperCase();
        if (RegExp(r'^[0-9A-F]{6}$').hasMatch(value)) return value;
      }
      return fallback;
    }

    String readSubtitleAutoLoad(Object? raw) {
      if (raw is String && subtitleAutoLoadModes.contains(raw)) return raw;
      return 'fuzzy';
    }

    final rawFont = json['subtitleFont'];
    final subtitleFont = rawFont is String && rawFont.trim().isNotEmpty
        ? rawFont.trim()
        : defaultSubtitleFont;
    List<String> mobileButtons = kDefaultMobilePlayerButtons;
    final rawButtons = json['mobilePlayerButtons'];
    if (rawButtons is List) {
      final parsed = <String>[
        for (final item in rawButtons)
          if (item is String && MobilePlayerButton.tryParse(item) != null) item,
      ];
      mobileButtons = normalizeMobilePlayerButtons(parsed);
    }

    return UiPrefs(
      themeId: json['themeId'] is String
          ? json['themeId'] as String
          : defaultThemeId,
      closeToTray: json['closeToTray'] == true,
      windowBounds: bounds,
      windowMaximized: json['windowMaximized'] == true,
      lastScanMode: json['lastScanMode'] is String
          ? json['lastScanMode'] as String
          : null,
      scanRoots: scanRoots,
      scanDirs: scanDirs,
      playerMode: PlayerMode.parse(json['playerMode']),
      anime4kMode: Anime4kMode.parse(json['anime4kMode']),
      anime4kShader: Anime4kShaderKind.parse(json['anime4kShader']),
      opSkipSeconds: readInt(json['opSkipSeconds'], 90, 5, 600),
      playerVolume: readNumber(json['playerVolume'], 100.0, 0, 100),
      doubleTapSeekSeconds: readInt(json['doubleTapSeekSeconds'], 10, 5, 30),
      doubleTapAreaPercent: readInt(json['doubleTapAreaPercent'], 30, 20, 40),
      holdSpeedRate: readNumber(json['holdSpeedRate'], 3.0, 2.0, 4.0),
      gestureSeekSwipeSeconds: readInt(
        json['gestureSeekSwipeSeconds'],
        180,
        60,
        600,
      ),
      gestureDoubleTapSeek: readBool(json['gestureDoubleTapSeek'], true),
      gestureDoubleTapPlay: readBool(json['gestureDoubleTapPlay'], true),
      gesturePinchZoom: readBool(json['gesturePinchZoom'], true),
      gestureBrightness: readBool(json['gestureBrightness'], true),
      gestureVolume: readBool(json['gestureVolume'], true),
      gestureSwapVolumeBrightness: readBool(
        json['gestureSwapVolumeBrightness'],
        false,
      ),
      gestureSwipeSeek: readBool(json['gestureSwipeSeek'], true),
      gestureLongPressSpeed: readBool(json['gestureLongPressSpeed'], true),
      showGestureFeedback: readBool(json['showGestureFeedback'], true),
      playerOrientation: PlayerOrientationMode.parse(json['playerOrientation']),
      playerAspect: PlayerVideoAspect.parse(json['playerAspect']),
      playerRepeatMode: PlayerRepeatMode.parse(json['playerRepeatMode']),
      playerShuffle: readBool(json['playerShuffle'], false),
      mobilePlayerButtons: mobileButtons,
      danmakuEnabled: json['danmakuEnabled'] != false,
      danmakuOpacity: readNumber(json['danmakuOpacity'], 0.85, 0.1, 1.0),
      danmakuFontSize: readNumber(json['danmakuFontSize'], 18, 10, 48),
      danmakuArea: readNumber(json['danmakuArea'], 0.8, 0.1, 1.0),
      danmakuSpeed: readNumber(json['danmakuSpeed'], 10, 3, 30),
      danmakuBlockWords: List<String>.unmodifiable(blockWords),
      danmakuBlockRegex: List<String>.unmodifiable(blockRegex),
      danmakuScroll: readBool(json['danmakuScroll'], true),
      danmakuTop: readBool(json['danmakuTop'], true),
      danmakuBottom: readBool(json['danmakuBottom'], true),
      danmakuSpecial: readBool(json['danmakuSpecial'], true),
      danmakuStroke: readBool(json['danmakuStroke'], true),
      danmakuStrokeWidth: readNumber(json['danmakuStrokeWidth'], 1.8, 0, 8),
      danmakuFontWeight: readInt(json['danmakuFontWeight'], 5, 0, 8),
      danmakuLineHeight: readNumber(json['danmakuLineHeight'], 1.5, 1.0, 3.0),
      danmakuStaticDuration: readNumber(
        json['danmakuStaticDuration'],
        5.0,
        1.0,
        30.0,
      ),
      danmakuFollowSpeed: readBool(json['danmakuFollowSpeed'], true),
      danmakuMassive: readBool(json['danmakuMassive'], false),
      danmakuSafeArea: readBool(json['danmakuSafeArea'], true),
      danmakuTimeOffset: readNumber(json['danmakuTimeOffset'], 0.0, -60, 60),
      danmakuMarginTop: readNumber(json['danmakuMarginTop'], 0.0, 0, 300),
      danmakuMarginBottom: readNumber(json['danmakuMarginBottom'], 0.0, 0, 300),
      subtitleFont: subtitleFont,
      subtitleFontSize: readNumber(json['subtitleFontSize'], 55, 10, 200),
      subtitleScale: readNumber(json['subtitleScale'], 1.0, 0.25, 4.0),
      subtitleColor: readHexColor(json['subtitleColor'], defaultSubtitleColor),
      subtitleOutlineSize: readNumber(json['subtitleOutlineSize'], 4, 0, 20),
      subtitleOutlineColor: readHexColor(
        json['subtitleOutlineColor'],
        '000000',
      ),
      subtitleBlur: readNumber(json['subtitleBlur'], 1.0, 0, 20),
      subtitleMarginY: readInt(json['subtitleMarginY'], 8, 0, 400),
      subtitleOverrideAss: readBool(json['subtitleOverrideAss'], false),
      subtitleAutoLoad: readSubtitleAutoLoad(json['subtitleAutoLoad']),
    );
  }

  Map<String, dynamic> toJson() => {
    'version': 1,
    'themeId': themeId,
    'closeToTray': closeToTray,
    if (windowBounds != null) 'windowBounds': windowBounds!.toJson(),
    'windowMaximized': windowMaximized,
    if (lastScanMode != null) 'lastScanMode': lastScanMode,
    if (scanRoots != null) 'scanRoots': scanRoots,
    if (scanDirs.isNotEmpty) 'scanDirs': scanDirs,
    'playerMode': playerMode.id,
    'anime4kMode': anime4kMode.id,
    'anime4kShader': anime4kShader.id,
    'opSkipSeconds': opSkipSeconds,
    'playerVolume': playerVolume,
    'doubleTapSeekSeconds': doubleTapSeekSeconds,
    'doubleTapAreaPercent': doubleTapAreaPercent,
    'holdSpeedRate': holdSpeedRate,
    'gestureSeekSwipeSeconds': gestureSeekSwipeSeconds,
    'gestureDoubleTapSeek': gestureDoubleTapSeek,
    'gestureDoubleTapPlay': gestureDoubleTapPlay,
    'gesturePinchZoom': gesturePinchZoom,
    'gestureBrightness': gestureBrightness,
    'gestureVolume': gestureVolume,
    'gestureSwapVolumeBrightness': gestureSwapVolumeBrightness,
    'gestureSwipeSeek': gestureSwipeSeek,
    'gestureLongPressSpeed': gestureLongPressSpeed,
    'showGestureFeedback': showGestureFeedback,
    'playerOrientation': playerOrientation.id,
    'playerAspect': playerAspect.id,
    'playerRepeatMode': playerRepeatMode.id,
    'playerShuffle': playerShuffle,
    'mobilePlayerButtons': mobilePlayerButtons,
    'danmakuEnabled': danmakuEnabled,
    'danmakuOpacity': danmakuOpacity,
    'danmakuFontSize': danmakuFontSize,
    'danmakuArea': danmakuArea,
    'danmakuSpeed': danmakuSpeed,
    if (danmakuBlockWords.isNotEmpty) 'danmakuBlockWords': danmakuBlockWords,
    if (danmakuBlockRegex.isNotEmpty) 'danmakuBlockRegex': danmakuBlockRegex,
    'danmakuScroll': danmakuScroll,
    'danmakuTop': danmakuTop,
    'danmakuBottom': danmakuBottom,
    'danmakuSpecial': danmakuSpecial,
    'danmakuStroke': danmakuStroke,
    'danmakuStrokeWidth': danmakuStrokeWidth,
    'danmakuFontWeight': danmakuFontWeight,
    'danmakuLineHeight': danmakuLineHeight,
    'danmakuStaticDuration': danmakuStaticDuration,
    'danmakuFollowSpeed': danmakuFollowSpeed,
    'danmakuMassive': danmakuMassive,
    'danmakuSafeArea': danmakuSafeArea,
    'danmakuTimeOffset': danmakuTimeOffset,
    'danmakuMarginTop': danmakuMarginTop,
    'danmakuMarginBottom': danmakuMarginBottom,
    'subtitleFont': subtitleFont,
    'subtitleFontSize': subtitleFontSize,
    'subtitleScale': subtitleScale,
    'subtitleColor': subtitleColor,
    'subtitleOutlineSize': subtitleOutlineSize,
    'subtitleOutlineColor': subtitleOutlineColor,
    'subtitleBlur': subtitleBlur,
    'subtitleMarginY': subtitleMarginY,
    'subtitleOverrideAss': subtitleOverrideAss,
    'subtitleAutoLoad': subtitleAutoLoad,
  };

  UiPrefs copyWith({
    String? themeId,
    bool? closeToTray,
    WindowBounds? windowBounds,
    bool? windowMaximized,
    String? lastScanMode,
    List<String>? scanRoots,
    List<String>? scanDirs,
    PlayerMode? playerMode,
    Anime4kMode? anime4kMode,
    Anime4kShaderKind? anime4kShader,
    int? opSkipSeconds,
    double? playerVolume,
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
    PlayerOrientationMode? playerOrientation,
    PlayerVideoAspect? playerAspect,
    PlayerRepeatMode? playerRepeatMode,
    bool? playerShuffle,
    List<String>? mobilePlayerButtons,
    bool? danmakuEnabled,
    double? danmakuOpacity,
    double? danmakuFontSize,
    double? danmakuArea,
    double? danmakuSpeed,
    List<String>? danmakuBlockWords,
    List<String>? danmakuBlockRegex,
    bool? danmakuScroll,
    bool? danmakuTop,
    bool? danmakuBottom,
    bool? danmakuSpecial,
    bool? danmakuStroke,
    double? danmakuStrokeWidth,
    int? danmakuFontWeight,
    double? danmakuLineHeight,
    double? danmakuStaticDuration,
    bool? danmakuFollowSpeed,
    bool? danmakuMassive,
    bool? danmakuSafeArea,
    double? danmakuTimeOffset,
    double? danmakuMarginTop,
    double? danmakuMarginBottom,
    String? subtitleFont,
    double? subtitleFontSize,
    double? subtitleScale,
    String? subtitleColor,
    double? subtitleOutlineSize,
    String? subtitleOutlineColor,
    double? subtitleBlur,
    int? subtitleMarginY,
    bool? subtitleOverrideAss,
    String? subtitleAutoLoad,
  }) => UiPrefs(
    themeId: themeId ?? this.themeId,
    closeToTray: closeToTray ?? this.closeToTray,
    windowBounds: windowBounds ?? this.windowBounds,
    windowMaximized: windowMaximized ?? this.windowMaximized,
    lastScanMode: lastScanMode ?? this.lastScanMode,
    scanRoots: scanRoots ?? this.scanRoots,
    scanDirs: scanDirs ?? this.scanDirs,
    playerMode: playerMode ?? this.playerMode,
    anime4kMode: anime4kMode ?? this.anime4kMode,
    anime4kShader: anime4kShader ?? this.anime4kShader,
    opSkipSeconds: opSkipSeconds ?? this.opSkipSeconds,
    playerVolume: playerVolume ?? this.playerVolume,
    doubleTapSeekSeconds: doubleTapSeekSeconds ?? this.doubleTapSeekSeconds,
    doubleTapAreaPercent: doubleTapAreaPercent ?? this.doubleTapAreaPercent,
    holdSpeedRate: holdSpeedRate ?? this.holdSpeedRate,
    gestureSeekSwipeSeconds:
        gestureSeekSwipeSeconds ?? this.gestureSeekSwipeSeconds,
    gestureDoubleTapSeek: gestureDoubleTapSeek ?? this.gestureDoubleTapSeek,
    gestureDoubleTapPlay: gestureDoubleTapPlay ?? this.gestureDoubleTapPlay,
    gesturePinchZoom: gesturePinchZoom ?? this.gesturePinchZoom,
    gestureBrightness: gestureBrightness ?? this.gestureBrightness,
    gestureVolume: gestureVolume ?? this.gestureVolume,
    gestureSwapVolumeBrightness:
        gestureSwapVolumeBrightness ?? this.gestureSwapVolumeBrightness,
    gestureSwipeSeek: gestureSwipeSeek ?? this.gestureSwipeSeek,
    gestureLongPressSpeed: gestureLongPressSpeed ?? this.gestureLongPressSpeed,
    showGestureFeedback: showGestureFeedback ?? this.showGestureFeedback,
    playerOrientation: playerOrientation ?? this.playerOrientation,
    playerAspect: playerAspect ?? this.playerAspect,
    playerRepeatMode: playerRepeatMode ?? this.playerRepeatMode,
    playerShuffle: playerShuffle ?? this.playerShuffle,
    mobilePlayerButtons: mobilePlayerButtons == null
        ? this.mobilePlayerButtons
        : normalizeMobilePlayerButtons(mobilePlayerButtons),
    danmakuEnabled: danmakuEnabled ?? this.danmakuEnabled,
    danmakuOpacity: danmakuOpacity ?? this.danmakuOpacity,
    danmakuFontSize: danmakuFontSize ?? this.danmakuFontSize,
    danmakuArea: danmakuArea ?? this.danmakuArea,
    danmakuSpeed: danmakuSpeed ?? this.danmakuSpeed,
    danmakuBlockWords: danmakuBlockWords ?? this.danmakuBlockWords,
    danmakuBlockRegex: danmakuBlockRegex ?? this.danmakuBlockRegex,
    danmakuScroll: danmakuScroll ?? this.danmakuScroll,
    danmakuTop: danmakuTop ?? this.danmakuTop,
    danmakuBottom: danmakuBottom ?? this.danmakuBottom,
    danmakuSpecial: danmakuSpecial ?? this.danmakuSpecial,
    danmakuStroke: danmakuStroke ?? this.danmakuStroke,
    danmakuStrokeWidth: danmakuStrokeWidth ?? this.danmakuStrokeWidth,
    danmakuFontWeight: danmakuFontWeight ?? this.danmakuFontWeight,
    danmakuLineHeight: danmakuLineHeight ?? this.danmakuLineHeight,
    danmakuStaticDuration: danmakuStaticDuration ?? this.danmakuStaticDuration,
    danmakuFollowSpeed: danmakuFollowSpeed ?? this.danmakuFollowSpeed,
    danmakuMassive: danmakuMassive ?? this.danmakuMassive,
    danmakuSafeArea: danmakuSafeArea ?? this.danmakuSafeArea,
    danmakuTimeOffset: danmakuTimeOffset ?? this.danmakuTimeOffset,
    danmakuMarginTop: danmakuMarginTop ?? this.danmakuMarginTop,
    danmakuMarginBottom: danmakuMarginBottom ?? this.danmakuMarginBottom,
    subtitleFont: subtitleFont ?? this.subtitleFont,
    subtitleFontSize: subtitleFontSize ?? this.subtitleFontSize,
    subtitleScale: subtitleScale ?? this.subtitleScale,
    subtitleColor: subtitleColor ?? this.subtitleColor,
    subtitleOutlineSize: subtitleOutlineSize ?? this.subtitleOutlineSize,
    subtitleOutlineColor: subtitleOutlineColor ?? this.subtitleOutlineColor,
    subtitleBlur: subtitleBlur ?? this.subtitleBlur,
    subtitleMarginY: subtitleMarginY ?? this.subtitleMarginY,
    subtitleOverrideAss: subtitleOverrideAss ?? this.subtitleOverrideAss,
    subtitleAutoLoad: subtitleAutoLoad ?? this.subtitleAutoLoad,
  );
}

class UiPrefsStore {
  UiPrefsStore(this.file);

  final String file;

  UiPrefs load() {
    try {
      final decoded = jsonDecode(File(file).readAsStringSync());
      if (decoded is Map<String, dynamic>) return UiPrefs.fromJson(decoded);
    } catch (_) {
      // 首次启动或文件损坏时回到默认偏好。
    }
    return const UiPrefs();
  }

  Future<void> save(UiPrefs prefs) async {
    final target = File(file);
    await target.parent.create(recursive: true);
    final temp = File('$file.tmp-$pid');
    await temp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(prefs.toJson()),
      flush: true,
    );
    await temp.rename(file);
  }

  /// 同步写入：退出流程里没有机会等待异步 Future 完成。
  void saveSync(UiPrefs prefs) {
    final target = File(file);
    target.parent.createSync(recursive: true);
    final temp = File('$file.tmp-$pid');
    temp.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(prefs.toJson()),
      flush: true,
    );
    temp.renameSync(file);
  }
}
