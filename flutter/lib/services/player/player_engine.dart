import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

/// 引擎无关的轨道描述（供控制层展示与选择）。
class EngineTrack {
  const EngineTrack({
    required this.id,
    this.title,
    this.language,
    this.kind = 'audio',
  });

  final String id;
  final String? title;
  final String? language;
  final String kind;

  bool get isAuto => id == 'auto';
  bool get isNo => id == 'no';

  String get displayName {
    if (isAuto) return kind == 'audio' ? '自动选择' : '自动';
    if (isNo) return kind == 'audio' ? '关闭音频' : '关闭字幕';
    final t = (title ?? '').trim();
    final l = (language ?? '').trim();
    if (t.isNotEmpty &&
        l.isNotEmpty &&
        !t.toLowerCase().contains(l.toLowerCase())) {
      return '$t · $l';
    }
    if (t.isNotEmpty) return t;
    if (l.isNotEmpty) return l;
    return kind == 'audio' ? '音轨 $id' : '字幕 $id';
  }

  @override
  bool operator ==(Object other) =>
      other is EngineTrack &&
      other.id == id &&
      other.title == title &&
      other.language == language &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(id, title, language, kind);
}

class EngineTracks {
  const EngineTracks({
    this.audio = const [],
    this.subtitle = const [],
    this.currentAudioId = 'auto',
    this.currentSubtitleId = 'auto',
  });

  final List<EngineTrack> audio;
  final List<EngineTrack> subtitle;
  final String currentAudioId;
  final String currentSubtitleId;
}

/// 媒体文件内嵌章节（mkv chapters 等）。
class EngineChapter {
  const EngineChapter({required this.start, this.title = ''});

  final Duration start;
  final String title;

  String get displayTitle => title.trim().isNotEmpty ? title.trim() : '章节';

  @override
  bool operator ==(Object other) =>
      other is EngineChapter && other.start == start && other.title == title;

  @override
  int get hashCode => Object.hash(start, title);
}

/// 原生 libass 字幕参数；默认值对齐 mpv-lazy 的字幕配置。
class EngineSubtitleSettings {
  const EngineSubtitleSettings({
    this.font = 'LXGW WenKai Mono',
    this.fontSize = 55.0,
    this.scale = 1.0,
    this.color = 'FFD766',
    this.outlineSize = 4.0,
    this.outlineColor = '000000',
    this.blur = 1.0,
    this.marginY = 8,
    this.overrideAssStyle = false,
    this.autoLoad = 'fuzzy',
  });

  final String font;
  final double fontSize;
  final double scale;
  final String color;
  final double outlineSize;
  final String outlineColor;
  final double blur;
  final int marginY;
  final bool overrideAssStyle;
  final String autoLoad;

  @override
  bool operator ==(Object other) =>
      other is EngineSubtitleSettings &&
      other.font == font &&
      other.fontSize == fontSize &&
      other.scale == scale &&
      other.color == color &&
      other.outlineSize == outlineSize &&
      other.outlineColor == outlineColor &&
      other.blur == blur &&
      other.marginY == marginY &&
      other.overrideAssStyle == overrideAssStyle &&
      other.autoLoad == autoLoad;

  @override
  int get hashCode => Object.hash(
    font,
    fontSize,
    scale,
    color,
    outlineSize,
    outlineColor,
    blur,
    marginY,
    overrideAssStyle,
    autoLoad,
  );
}

/// 播放引擎抽象：生产实现为 media_kit/libmpv，测试可注入假实现。
abstract class PlayerEngine {
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<Duration> get bufferStream;
  Stream<bool> get playingStream;
  Stream<bool> get bufferingStream;
  Stream<bool> get completedStream;
  Stream<EngineTracks> get tracksStream;
  Stream<List<EngineChapter>> get chaptersStream;
  Stream<String> get errorStream;

  EngineTracks get currentTracks;
  List<EngineChapter> get currentChapters;

  Widget buildVideo({BoxFit fit = BoxFit.contain});

  Future<void> open(
    String path, {
    Duration? startPosition,
    bool play = true,
    Map<String, String>? httpHeaders,
  });
  Future<void> addSubtitleUrl(String url, {String? title}) async {}
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> stop();
  Future<void> setVolume(double volume);
  Future<void> setRate(double rate);
  Future<void> setAudioTrack(String id);
  Future<void> setSubtitleTrack(String id);
  Future<void> setSubtitleDelay(Duration delay);
  Future<void> configureSubtitles(EngineSubtitleSettings settings);
  Future<void> setShaders(List<String> paths);
  Future<Uint8List?> screenshot();
  Future<String?> getProperty(String property);
  Future<void> setProperty(String property, String value);
  Future<void> dispose();
}

/// media_kit（Predidit fork）+ libmpv 的实现。
class MediaKitPlayerEngine implements PlayerEngine {
  MediaKitPlayerEngine._(this._player, this._videoController, {String? dataDir})
    : _fontsDir = dataDir == null ? null : p.join(dataDir, 'fonts'),
      _shaderCacheDir = dataDir == null
          ? null
          : p.join(dataDir, 'cache', 'shader') {
    _tracks = _player.state.tracks;
    _track = _player.state.track;
    _subs.add(
      _player.stream.tracks.listen((value) {
        _tracks = value;
        _emitTracks();
      }),
    );
    _subs.add(
      _player.stream.track.listen((value) {
        _track = value;
        _emitTracks();
      }),
    );
    _subs.add(
      _player.stream.error.listen((message) {
        if (!_errorCtrl.isClosed) _errorCtrl.add(message);
      }),
    );
  }

  factory MediaKitPlayerEngine({String? dataDir}) {
    MediaKit.ensureInitialized();
    final player = Player(
      configuration: const PlayerConfiguration(
        title: '番剧库',
        logLevel: MPVLogLevel.warn,
        bufferSize: 24 * 1024 * 1024,
        // 原生 libass 渲染：保留 ASS 特效字幕的字体、位置、动画与卡拉OK/AA 效果。
        libass: true,
      ),
    );
    final videoController = VideoController(
      player,
      configuration: const VideoControllerConfiguration(
        // 与 mpv-lazy 一致：硬解后拷贝回系统内存再由 gpu-next 上传，
        // 与 D3D11 render API 的兼容性最好，避免零拷贝路径回退到软解。
        hwdec: 'auto-copy',
      ),
    );
    return MediaKitPlayerEngine._(player, videoController, dataDir: dataDir);
  }

  static const String _bundledFontAsset =
      'assets/fonts/LXGWWenKaiMono-Regular.ttf';
  static const String _bundledFontFile = 'LXGWWenKaiMono-Regular.ttf';

  final Player _player;
  final VideoController _videoController;
  final String? _fontsDir;
  final String? _shaderCacheDir;
  final List<StreamSubscription<dynamic>> _subs = [];
  final StreamController<EngineTracks> _tracksCtrl =
      StreamController<EngineTracks>.broadcast();
  final StreamController<List<EngineChapter>> _chaptersCtrl =
      StreamController<List<EngineChapter>>.broadcast();
  final StreamController<String> _errorCtrl =
      StreamController<String>.broadcast();

  Tracks _tracks = const Tracks();
  Track _track = const Track();
  List<EngineChapter> _chapters = const [];
  bool _disposed = false;
  bool _chaptersObserved = false;
  int _openSeq = 0;
  Timer? _chapterRetryTimer;
  EngineSubtitleSettings _subtitleSettings = const EngineSubtitleSettings();
  Future<void>? _readyFuture;
  Future<void>? _fontFuture;

  EngineTracks _mapTracks() => EngineTracks(
    audio: [
      for (final t in _tracks.audio)
        EngineTrack(
          id: t.id,
          title: t.title,
          language: t.language,
          kind: 'audio',
        ),
    ],
    subtitle: [
      for (final t in _tracks.subtitle)
        EngineTrack(
          id: t.id,
          title: t.title,
          language: t.language,
          kind: 'subtitle',
        ),
    ],
    currentAudioId: _track.audio.id,
    currentSubtitleId: _track.subtitle.id,
  );

  void _emitTracks() {
    if (_tracksCtrl.isClosed) return;
    _tracksCtrl.add(_mapTracks());
  }

  @override
  EngineTracks get currentTracks => _mapTracks();

  @override
  Stream<Duration> get positionStream => _player.stream.position;

  @override
  Stream<Duration> get durationStream => _player.stream.duration;

  @override
  Stream<Duration> get bufferStream => _player.stream.buffer;

  @override
  Stream<bool> get playingStream => _player.stream.playing;

  @override
  Stream<bool> get bufferingStream => _player.stream.buffering;

  @override
  Stream<bool> get completedStream => _player.stream.completed;

  @override
  Stream<EngineTracks> get tracksStream => _tracksCtrl.stream;

  @override
  Stream<List<EngineChapter>> get chaptersStream => _chaptersCtrl.stream;

  @override
  List<EngineChapter> get currentChapters => _chapters;

  @override
  Stream<String> get errorStream => _errorCtrl.stream;

  @override
  Widget buildVideo({BoxFit fit = BoxFit.contain}) {
    return Video(
      controller: _videoController,
      controls: NoVideoControls,
      fit: fit,
      // libass 开启后字幕直接烧录到 mpv 画面纹理里；隐藏 Flutter 文本字幕层，
      // 避免纯文本 SubtitleView 覆盖 ASS 特效字幕。
      subtitleViewConfiguration: const SubtitleViewConfiguration(
        visible: false,
      ),
    );
  }

  NativePlayer? get _native {
    try {
      final platform = _player.platform;
      if (platform is NativePlayer) return platform;
    } catch (_) {}
    return null;
  }

  Future<void> _prepareFonts() {
    final dir = _fontsDir;
    if (dir == null) return Future<void>.value();
    return _fontFuture ??= () async {
      try {
        final target = File(p.join(dir, _bundledFontFile));
        if (target.existsSync() && target.lengthSync() > 0) return;
        final data = await rootBundle.load(_bundledFontAsset);
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        await Directory(dir).create(recursive: true);
        final temp = File('${target.path}.tmp-$pid');
        await temp.writeAsBytes(bytes, flush: true);
        if (target.existsSync()) target.deleteSync();
        await temp.rename(target.path);
      } catch (e) {
        debugPrint('[player] 准备字幕字体失败：$e');
      }
    }();
  }

  static String _num(double value) {
    if ((value - value.roundToDouble()).abs() < 1e-9) {
      return value.round().toString();
    }
    return value
        .toStringAsFixed(3)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  Future<void> _setPropertySafe(
    NativePlayer native,
    String name,
    String value,
  ) async {
    try {
      await native.setProperty(name, value, waitForInitialization: false);
    } catch (e) {
      debugPrint('[player] 设置 mpv 属性 $name 失败：$e');
    }
  }

  Future<void> _applySubtitleProperties(
    NativePlayer native,
    EngineSubtitleSettings s,
  ) async {
    final color = s.color.replaceFirst('#', '').trim().toUpperCase();
    final outline = s.outlineColor.replaceFirst('#', '').trim().toUpperCase();
    final props = <String, String>{
      'sub-font': s.font,
      'sub-font-size': _num(s.fontSize),
      'sub-scale': _num(s.scale),
      'sub-color': '#$color',
      'sub-outline-size': _num(s.outlineSize),
      'sub-outline-color': '#$outline',
      'sub-blur': _num(s.blur),
      'sub-margin-y': '${s.marginY}',
      'sub-use-margins': 'yes',
      'sub-ass-force-margins': 'yes',
      'sub-ass-override': s.overrideAssStyle ? 'force' : 'no',
      'secondary-sub-ass-override': 'no',
      'sub-auto': s.autoLoad,
      'sub-file-paths': 'sub;subtitles',
      'sub-codepage': 'GB18030',
      'slang': 'chs,sc,zh-cn,chi,zh,zh-tw,cht,zho,ze',
      'subs-fallback': 'yes',
      'sub-scale-signs': 'yes',
    };
    for (final entry in props.entries) {
      await _setPropertySafe(native, entry.key, entry.value);
    }
  }

  Future<void> _ensureReady() {
    final native = _native;
    if (native == null) return Future<void>.value();
    return _readyFuture ??= () async {
      await native.waitForPlayerInitialization;
      await native.waitForVideoControllerInitializationIfAttached;
      await _prepareFonts();
      final fontsDir = _fontsDir;
      if (fontsDir != null) {
        await _setPropertySafe(native, 'sub-fonts-dir', fontsDir);
      }
      final cacheDir = _shaderCacheDir;
      if (cacheDir != null) {
        try {
          await Directory(cacheDir).create(recursive: true);
        } catch (_) {}
        await _setPropertySafe(native, 'gpu-shader-cache-dir', cacheDir);
      }
      await _applySubtitleProperties(native, _subtitleSettings);
      if (!_chaptersObserved) {
        _chaptersObserved = true;
        try {
          await native.observeProperty(
            'chapter-list',
            (value) async => _updateChapters(value),
            waitForInitialization: false,
          );
        } catch (e) {
          debugPrint('[player] 监听章节失败：$e');
        }
      }
    }();
  }

  static bool _sameChapters(List<EngineChapter> a, List<EngineChapter> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _setChapters(List<EngineChapter> chapters) {
    if (_disposed || _sameChapters(_chapters, chapters)) return;
    _chapters = List<EngineChapter>.unmodifiable(chapters);
    if (!_chaptersCtrl.isClosed) _chaptersCtrl.add(_chapters);
  }

  /// mpv 的 `chapter-list` 以 JSON 数组字符串返回：`[{"title":"OP","time":0.0}, ...]`。
  void _updateChapters(String raw) {
    final text = raw.trim();
    if (text.isEmpty) {
      _setChapters(const []);
      return;
    }
    try {
      final decoded = jsonDecode(text);
      if (decoded is! List) return;
      final out = <EngineChapter>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final rawTime = item['time'];
        final seconds = rawTime is num
            ? rawTime.toDouble()
            : double.tryParse('$rawTime');
        if (seconds == null || seconds.isNaN || seconds < 0) continue;
        final rawTitle = item['title'];
        out.add(
          EngineChapter(
            start: Duration(milliseconds: (seconds * 1000).round()),
            title: rawTitle is String ? rawTitle.trim() : '',
          ),
        );
      }
      out.sort((a, b) => a.start.compareTo(b.start));
      _setChapters(out);
    } catch (e) {
      debugPrint('[player] 解析章节失败：$e');
    }
  }

  Future<void> _refreshChapters(int gen, int attempt) async {
    if (_disposed || gen != _openSeq) return;
    final raw = await getProperty('chapter-list');
    if (_disposed || gen != _openSeq) return;
    if (raw != null) _updateChapters(raw);
    if (attempt < 4 && _chapters.isEmpty) {
      _chapterRetryTimer?.cancel();
      _chapterRetryTimer = Timer(
        Duration(milliseconds: 250 * (attempt + 1)),
        () {
          unawaited(_refreshChapters(gen, attempt + 1));
        },
      );
    }
  }

  @override
  Future<void> open(
    String path, {
    Duration? startPosition,
    bool play = true,
    Map<String, String>? httpHeaders,
  }) async {
    await _ensureReady();
    final gen = ++_openSeq;
    _chapterRetryTimer?.cancel();
    _chapterRetryTimer = null;
    _setChapters(const []);
    final media = Media(
      path,
      start: startPosition,
      httpHeaders: (httpHeaders == null || httpHeaders.isEmpty)
          ? null
          : httpHeaders,
    );
    await _player.open(media, play: play);
    unawaited(_refreshChapters(gen, 0));
  }

  @override
  Future<void> addSubtitleUrl(String url, {String? title}) async {
    if (url.trim().isEmpty) return;
    await _ensureReady();
    try {
      await _player.setSubtitleTrack(SubtitleTrack.uri(url, title: title));
    } catch (_) {
      // 外挂字幕加载失败不影响正片播放。
    }
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> stop() async {
    _chapterRetryTimer?.cancel();
    _chapterRetryTimer = null;
    _setChapters(const []);
    await _player.stop();
  }

  @override
  Future<void> setVolume(double volume) =>
      _player.setVolume(volume.clamp(0.0, 100.0).toDouble());

  @override
  Future<void> setRate(double rate) =>
      _player.setRate(rate.clamp(0.25, 4.0).toDouble());

  @override
  Future<void> setAudioTrack(String id) async {
    AudioTrack? match;
    if (id == 'auto') {
      match = AudioTrack.auto();
    } else if (id == 'no') {
      match = AudioTrack.no();
    } else {
      for (final t in _tracks.audio) {
        if (t.id == id) {
          match = t;
          break;
        }
      }
    }
    if (match == null) return;
    await _player.setAudioTrack(match);
  }

  @override
  Future<void> setSubtitleTrack(String id) async {
    SubtitleTrack? match;
    if (id == 'auto') {
      match = SubtitleTrack.auto();
    } else if (id == 'no') {
      match = SubtitleTrack.no();
    } else {
      for (final t in _tracks.subtitle) {
        if (t.id == id) {
          match = t;
          break;
        }
      }
    }
    if (match == null) return;
    await _player.setSubtitleTrack(match);
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    final native = _native;
    if (native == null) return;
    await _ensureReady();
    final seconds = (delay.inMilliseconds / 1000).toStringAsFixed(3);
    await _setPropertySafe(native, 'sub-delay', seconds);
  }

  @override
  Future<void> configureSubtitles(EngineSubtitleSettings settings) async {
    _subtitleSettings = settings;
    final native = _native;
    if (native == null) return;
    await _ensureReady();
    await _applySubtitleProperties(native, _subtitleSettings);
  }

  @override
  Future<void> setShaders(List<String> paths) async {
    final native = _native;
    if (native == null) return;
    await _ensureReady();
    // 原子替换整条着色器链：避免逐个 append 时 mpv 为中间链反复编译着色器。
    if (paths.isEmpty) {
      await native.command([
        'change-list',
        'glsl-shaders',
        'clr',
        '',
      ], waitForInitialization: false);
      return;
    }
    await native.command([
      'change-list',
      'glsl-shaders',
      'set',
      paths.join(';'),
    ], waitForInitialization: false);
  }

  @override
  Future<Uint8List?> screenshot() async {
    try {
      return await _player.screenshot(
        format: 'image/png',
        includeLibassSubtitles: true,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> getProperty(String property) async {
    final native = _native;
    if (native == null) return null;
    await _ensureReady();
    try {
      final value = await native.getProperty(
        property,
        waitForInitialization: false,
      );
      return value.isEmpty ? null : value;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> setProperty(String property, String value) async {
    final native = _native;
    if (native == null) return;
    await _ensureReady();
    await _setPropertySafe(native, property, value);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _chapterRetryTimer?.cancel();
    _chapterRetryTimer = null;
    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();
    await _tracksCtrl.close();
    await _chaptersCtrl.close();
    await _errorCtrl.close();
    try {
      await _player.dispose();
    } catch (_) {}
  }
}
