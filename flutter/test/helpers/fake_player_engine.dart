import 'dart:async';
import 'dart:typed_data';

import 'package:anime_library/services/device_controls.dart';
import 'package:anime_library/services/player/player_engine.dart';
import 'package:material_ui/material_ui.dart';

/// 可脚本化的假原生控制：模拟 Android 窗口亮度与系统媒体音量。
class FakeDeviceControls extends DeviceControls {
  FakeDeviceControls({this.brightness = 0.6, this.volume = 80});

  double brightness;
  double volume;
  bool fail = false;
  int resetCalls = 0;
  final List<double> brightnessSets = [];
  final List<({double percent, bool showUi})> volumeSets = [];

  @override
  bool get isSupported => true;

  @override
  Future<double?> getBrightness() async => fail ? null : brightness;

  @override
  Future<bool> setBrightness(double value) async {
    brightnessSets.add(value);
    if (fail) return false;
    brightness = value;
    return true;
  }

  @override
  Future<void> resetBrightness() async {
    resetCalls++;
  }

  @override
  Future<double?> getVolume() async => fail ? null : volume;

  @override
  Future<double?> setVolume(double percent, {bool showUi = true}) async {
    volumeSets.add((percent: percent, showUi: showUi));
    if (fail) return null;
    volume = percent;
    return volume;
  }
}

/// 可脚本化的假播放引擎：记录全部调用，测试通过 emitXxx 推送引擎事件。
class FakePlayerEngine implements PlayerEngine {
  final _position = StreamController<Duration>.broadcast();
  final _duration = StreamController<Duration>.broadcast();
  final _buffer = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _buffering = StreamController<bool>.broadcast();
  final _completed = StreamController<bool>.broadcast();
  final _tracks = StreamController<EngineTracks>.broadcast();
  final _chapters = StreamController<List<EngineChapter>>.broadcast();
  final _error = StreamController<String>.broadcast();

  final List<String> calls = [];
  final List<String> opened = [];
  final List<Duration?> openStarts = [];
  final List<bool> openPlays = [];
  final List<List<String>> shaderHistory = [];
  List<String> lastShaders = [];
  final List<String> selectedAudio = [];
  final List<String> selectedSubtitles = [];
  final List<String> subtitleUrls = [];
  final List<Map<String, String>?> openHeaders = [];
  final List<Duration> subtitleDelays = [];
  final List<EngineSubtitleSettings> subtitleConfigs = [];
  EngineSubtitleSettings? lastSubtitleConfig;
  final Map<String, String?> properties = {};
  final List<double> volumes = [];
  final List<double> rates = [];
  final List<Duration> seeks = [];
  bool failOpen = false;
  bool stopped = false;
  bool disposed = false;
  Uint8List? screenshotBytes = Uint8List.fromList([1, 2, 3, 4]);

  EngineTracks tracks = const EngineTracks(
    audio: [
      EngineTrack(id: 'auto', kind: 'audio'),
      EngineTrack(id: 'no', kind: 'audio'),
      EngineTrack(id: '1', title: '日语', language: 'jpn', kind: 'audio'),
      EngineTrack(id: '2', title: '国语', language: 'chi', kind: 'audio'),
    ],
    subtitle: [
      EngineTrack(id: 'auto', kind: 'subtitle'),
      EngineTrack(id: 'no', kind: 'subtitle'),
      EngineTrack(id: '1', title: '简体中文', language: 'chi', kind: 'subtitle'),
    ],
  );

  @override
  Stream<Duration> get positionStream => _position.stream;

  @override
  Stream<Duration> get durationStream => _duration.stream;

  @override
  Stream<Duration> get bufferStream => _buffer.stream;

  @override
  Stream<bool> get playingStream => _playing.stream;

  @override
  Stream<bool> get bufferingStream => _buffering.stream;

  @override
  Stream<bool> get completedStream => _completed.stream;

  @override
  Stream<EngineTracks> get tracksStream => _tracks.stream;

  @override
  Stream<List<EngineChapter>> get chaptersStream => _chapters.stream;

  @override
  Stream<String> get errorStream => _error.stream;

  @override
  EngineTracks get currentTracks => tracks;

  List<EngineChapter> chapters = const [];

  @override
  List<EngineChapter> get currentChapters => chapters;

  void emitPosition(Duration value) => _position.add(value);

  void emitDuration(Duration value) => _duration.add(value);

  void emitBuffer(Duration value) => _buffer.add(value);

  void emitChapters(List<EngineChapter> value) {
    chapters = List<EngineChapter>.unmodifiable(value);
    _chapters.add(chapters);
  }

  void emitPlaying(bool value) => _playing.add(value);

  void emitBuffering(bool value) => _buffering.add(value);

  void emitCompleted(bool value) => _completed.add(value);

  void emitTracks(EngineTracks value) {
    tracks = value;
    _tracks.add(value);
  }

  void emitError(String message) => _error.add(message);

  @override
  Widget buildVideo({BoxFit fit = BoxFit.contain}) => const ColoredBox(
    key: ValueKey('fake-video-surface'),
    color: Colors.black,
  );

  @override
  Future<void> open(
    String path, {
    Duration? startPosition,
    bool play = true,
    Map<String, String>? httpHeaders,
  }) async {
    opened.add(path);
    openStarts.add(startPosition);
    openPlays.add(play);
    openHeaders.add(httpHeaders);
    calls.add('open');
    if (failOpen) throw Exception('注入的打开失败');
  }

  @override
  Future<void> addSubtitleUrl(String url, {String? title}) async {
    subtitleUrls.add(url);
    calls.add('sub:$title:$url');
  }

  @override
  Future<void> play() async {
    calls.add('play');
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    calls.add('seek:${position.inMilliseconds}');
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    stopped = true;
  }

  @override
  Future<void> setVolume(double volume) async {
    volumes.add(volume);
    calls.add('volume:${volume.round()}');
  }

  @override
  Future<void> setRate(double rate) async {
    rates.add(rate);
    calls.add('rate:$rate');
  }

  @override
  Future<void> setAudioTrack(String id) async {
    selectedAudio.add(id);
    calls.add('audio:$id');
  }

  @override
  Future<void> setSubtitleTrack(String id) async {
    selectedSubtitles.add(id);
    calls.add('subtitle:$id');
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    subtitleDelays.add(delay);
    calls.add('subdelay:${delay.inMilliseconds}');
  }

  @override
  Future<void> configureSubtitles(EngineSubtitleSettings settings) async {
    lastSubtitleConfig = settings;
    subtitleConfigs.add(settings);
    calls.add('subtitles:${settings.font}:${settings.fontSize}');
  }

  @override
  Future<String?> getProperty(String property) async => properties[property];

  @override
  Future<void> setProperty(String property, String value) async {
    properties[property] = value;
    calls.add('set:$property=$value');
  }

  @override
  Future<void> setShaders(List<String> paths) async {
    lastShaders = List<String>.of(paths);
    shaderHistory.add(List<String>.of(paths));
    calls.add('shaders:${paths.length}');
  }

  @override
  Future<Uint8List?> screenshot() async => screenshotBytes;

  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    await Future.wait([
      _position.close(),
      _duration.close(),
      _buffer.close(),
      _playing.close(),
      _buffering.close(),
      _completed.close(),
      _tracks.close(),
      _chapters.close(),
      _error.close(),
    ]);
  }
}
