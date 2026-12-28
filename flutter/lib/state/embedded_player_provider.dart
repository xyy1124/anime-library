import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../core/ui_prefs.dart';
import '../data/models.dart';
import '../data/player/danmaku_prefetch.dart';
import '../data/player/danmaku_service.dart';
import '../data/player/playback_progress.dart';
import '../services/device_controls.dart';
import '../services/media/media_source.dart';
import '../services/player/player_engine.dart';
import '../services/player/shader_assets.dart';
import 'app_paths_provider.dart';
import 'backend_providers.dart';
import 'library_providers.dart';
import 'media_source_provider.dart';
import 'toast_provider.dart';
import 'ui_prefs_provider.dart';

/// 播放引擎（生产环境为 media_kit；测试可覆盖为假实现）。
final playerEngineProvider = Provider<PlayerEngine>((ref) {
  final dataDir = ref.watch(appPathsProvider).dataDir;
  final engine = MediaKitPlayerEngine(dataDir: dataDir);
  ref.onDispose(() {
    unawaited(engine.dispose());
  });
  return engine;
});

EngineSubtitleSettings subtitleSettingsFromPrefs(UiPrefs prefs) =>
    EngineSubtitleSettings(
      font: prefs.subtitleFont,
      fontSize: prefs.subtitleFontSize,
      scale: prefs.subtitleScale,
      color: prefs.subtitleColor,
      outlineSize: prefs.subtitleOutlineSize,
      outlineColor: prefs.subtitleOutlineColor,
      blur: prefs.subtitleBlur,
      marginY: prefs.subtitleMarginY,
      overrideAssStyle: prefs.subtitleOverrideAss,
      autoLoad: prefs.subtitleAutoLoad,
    );

bool _sameSubtitlePrefs(UiPrefs a, UiPrefs b) =>
    a.subtitleFont == b.subtitleFont &&
    a.subtitleFontSize == b.subtitleFontSize &&
    a.subtitleScale == b.subtitleScale &&
    a.subtitleColor == b.subtitleColor &&
    a.subtitleOutlineSize == b.subtitleOutlineSize &&
    a.subtitleOutlineColor == b.subtitleOutlineColor &&
    a.subtitleBlur == b.subtitleBlur &&
    a.subtitleMarginY == b.subtitleMarginY &&
    a.subtitleOverrideAss == b.subtitleOverrideAss &&
    a.subtitleAutoLoad == b.subtitleAutoLoad;

final shaderAssetsProvider = Provider<ShaderAssets>((ref) {
  final dataDir = ref.watch(appPathsProvider).dataDir;
  return ShaderAssets(dir: p.join(dataDir, 'shaders'));
});

final playbackProgressStoreProvider = Provider<PlaybackProgressStore>((ref) {
  final settings = ref.watch(settingsServiceProvider).load();
  return PlaybackProgressStore(paths: settings.progressPaths());
});

/// 周期写进度的间隔（默认 5 秒，对齐 mpv bridge.lua；测试可缩短）。
final playerProgressIntervalProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 5),
);

final danmakuServiceProvider = Provider<DanmakuService>((ref) {
  final paths = ref.watch(appPathsProvider);
  final backend = ref.watch(backendProvider);
  final settings = ref.watch(settingsServiceProvider).load();
  return DanmakuService(
    transport: backend.transport,
    cacheDir: paths.danmakuDir,
    dandanAccount: settings.dandanAccount,
    dandanPassword: settings.dandanPassword,
    proxy: settings.proxy,
  );
});

class EmbeddedPlayerState {
  const EmbeddedPlayerState({
    this.active = false,
    this.loading = false,
    this.file,
    this.showId,
    this.bgmId,
    this.showTitle,
    this.episodeTitle,
    this.episodeNum,
    this.queue = const [],
    this.queueIndex = -1,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.buffered = Duration.zero,
    this.chapters = const [],
    this.playing = false,
    this.buffering = false,
    this.completed = false,
    this.volume = 100,
    this.rate = 1.0,
    this.videoZoom = 1.0,
    this.audioTracks = const [],
    this.subtitleTracks = const [],
    this.currentAudioId = 'auto',
    this.currentSubtitleId = 'auto',
    this.subtitleDelay = Duration.zero,
    this.error,
    this.danmaku = const [],
    this.danmakuStatus = 'idle',
    this.danmakuAnimeTitle,
    this.danmakuEpisodeTitle,
    this.danmakuMessage,
  });

  static const Object _unset = Object();

  final bool active;
  final bool loading;
  final String? file;
  final String? showId;
  final num? bgmId;
  final String? showTitle;
  final String? episodeTitle;
  final num? episodeNum;
  final List<String> queue;
  final int queueIndex;
  final Duration position;
  final Duration duration;

  /// 已缓冲到的绝对位置（来自 mpv demuxer-cache-time）。
  final Duration buffered;

  /// 媒体内嵌章节（按起始时间升序）；无章节时为空。
  final List<EngineChapter> chapters;
  final bool playing;
  final bool buffering;
  final bool completed;
  final double volume;
  final double rate;

  /// 画面缩放倍率（1.0 = 原始大小，范围 1.0–3.0）。
  final double videoZoom;
  final List<EngineTrack> audioTracks;
  final List<EngineTrack> subtitleTracks;
  final String currentAudioId;
  final String currentSubtitleId;
  final Duration subtitleDelay;
  final String? error;

  final List<DanmakuComment> danmaku;

  /// idle / loading / ready / empty / disabled / error
  final String danmakuStatus;
  final String? danmakuAnimeTitle;
  final String? danmakuEpisodeTitle;
  final String? danmakuMessage;

  bool get hasPrevious => queueIndex > 0 && queue.isNotEmpty;
  bool get hasNext =>
      queueIndex >= 0 && queueIndex + 1 < queue.length && queue.isNotEmpty;

  String get fileName {
    final f = file;
    if (f == null || f.isEmpty) return '';
    return f.split(RegExp(r'[\\/]')).last;
  }

  String get displayTitle {
    final show = (showTitle ?? '').trim();
    if (show.isNotEmpty) return show;
    if (episodeTitle != null && episodeTitle!.trim().isNotEmpty) {
      return episodeTitle!.trim();
    }
    return fileName;
  }

  String get episodeLabel {
    final t = (episodeTitle ?? '').trim();
    final n = episodeNum;
    if (n != null) {
      final numText = n == n.roundToDouble()
          ? n.toInt().toString()
          : n.toString();
      final base = '第 $numText 集';
      if (t.isNotEmpty && t != base && t != fileName) return '$base · $t';
      return base;
    }
    if (t.isNotEmpty && t != fileName) return t;
    return '';
  }

  EmbeddedPlayerState copyWith({
    Object? active = _unset,
    Object? loading = _unset,
    Object? file = _unset,
    Object? showId = _unset,
    Object? bgmId = _unset,
    Object? showTitle = _unset,
    Object? episodeTitle = _unset,
    Object? episodeNum = _unset,
    Object? queue = _unset,
    Object? queueIndex = _unset,
    Object? position = _unset,
    Object? duration = _unset,
    Object? buffered = _unset,
    Object? chapters = _unset,
    Object? playing = _unset,
    Object? buffering = _unset,
    Object? completed = _unset,
    Object? volume = _unset,
    Object? rate = _unset,
    Object? videoZoom = _unset,
    Object? audioTracks = _unset,
    Object? subtitleTracks = _unset,
    Object? currentAudioId = _unset,
    Object? currentSubtitleId = _unset,
    Object? subtitleDelay = _unset,
    Object? error = _unset,
    Object? danmaku = _unset,
    Object? danmakuStatus = _unset,
    Object? danmakuAnimeTitle = _unset,
    Object? danmakuEpisodeTitle = _unset,
    Object? danmakuMessage = _unset,
  }) => EmbeddedPlayerState(
    active: identical(active, _unset) ? this.active : active as bool,
    loading: identical(loading, _unset) ? this.loading : loading as bool,
    file: identical(file, _unset) ? this.file : file as String?,
    showId: identical(showId, _unset) ? this.showId : showId as String?,
    bgmId: identical(bgmId, _unset) ? this.bgmId : bgmId as num?,
    showTitle: identical(showTitle, _unset)
        ? this.showTitle
        : showTitle as String?,
    episodeTitle: identical(episodeTitle, _unset)
        ? this.episodeTitle
        : episodeTitle as String?,
    episodeNum: identical(episodeNum, _unset)
        ? this.episodeNum
        : episodeNum as num?,
    queue: identical(queue, _unset)
        ? this.queue
        : List<String>.unmodifiable((queue as List).cast<String>()),
    queueIndex: identical(queueIndex, _unset)
        ? this.queueIndex
        : queueIndex as int,
    position: identical(position, _unset)
        ? this.position
        : position as Duration,
    duration: identical(duration, _unset)
        ? this.duration
        : duration as Duration,
    buffered: identical(buffered, _unset)
        ? this.buffered
        : buffered as Duration,
    chapters: identical(chapters, _unset)
        ? this.chapters
        : List<EngineChapter>.unmodifiable(
            (chapters as List).cast<EngineChapter>(),
          ),
    playing: identical(playing, _unset) ? this.playing : playing as bool,
    buffering: identical(buffering, _unset)
        ? this.buffering
        : buffering as bool,
    completed: identical(completed, _unset)
        ? this.completed
        : completed as bool,
    volume: identical(volume, _unset) ? this.volume : volume as double,
    rate: identical(rate, _unset) ? this.rate : rate as double,
    videoZoom: identical(videoZoom, _unset)
        ? this.videoZoom
        : videoZoom as double,
    audioTracks: identical(audioTracks, _unset)
        ? this.audioTracks
        : List<EngineTrack>.unmodifiable(
            (audioTracks as List).cast<EngineTrack>(),
          ),
    subtitleTracks: identical(subtitleTracks, _unset)
        ? this.subtitleTracks
        : List<EngineTrack>.unmodifiable(
            (subtitleTracks as List).cast<EngineTrack>(),
          ),
    currentAudioId: identical(currentAudioId, _unset)
        ? this.currentAudioId
        : currentAudioId as String,
    currentSubtitleId: identical(currentSubtitleId, _unset)
        ? this.currentSubtitleId
        : currentSubtitleId as String,
    subtitleDelay: identical(subtitleDelay, _unset)
        ? this.subtitleDelay
        : subtitleDelay as Duration,
    error: identical(error, _unset) ? this.error : error as String?,
    danmaku: identical(danmaku, _unset)
        ? this.danmaku
        : List<DanmakuComment>.unmodifiable(
            (danmaku as List).cast<DanmakuComment>(),
          ),
    danmakuStatus: identical(danmakuStatus, _unset)
        ? this.danmakuStatus
        : danmakuStatus as String,
    danmakuAnimeTitle: identical(danmakuAnimeTitle, _unset)
        ? this.danmakuAnimeTitle
        : danmakuAnimeTitle as String?,
    danmakuEpisodeTitle: identical(danmakuEpisodeTitle, _unset)
        ? this.danmakuEpisodeTitle
        : danmakuEpisodeTitle as String?,
    danmakuMessage: identical(danmakuMessage, _unset)
        ? this.danmakuMessage
        : danmakuMessage as String?,
  );
}

final embeddedPlayerProvider =
    NotifierProvider<EmbeddedPlayerNotifier, EmbeddedPlayerState>(
      EmbeddedPlayerNotifier.new,
    );

class EmbeddedPlayerNotifier extends Notifier<EmbeddedPlayerState> {
  PlayerEngine? _engine;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _progressTimer;
  String? _currentFile;
  bool _progressStarted = false;
  Duration _lastPosition = Duration.zero;
  Duration _lastDuration = Duration.zero;
  double _lastVolume = 100;
  Timer? _volumePersistTimer;
  bool _volumeDirty = false;
  UiPrefsNotifier? _prefsNotifier;
  int _openSeq = 0;
  int _danmakuSeq = 0;
  bool _completedHandled = false;
  bool _disposed = false;
  String? _appliedShaderKey;
  Future<void> _shaderQueue = Future<void>.value();
  List<num?> _queueNums = const [];
  List<String?> _queueTitles = const [];
  PlaybackProgressStore? _progressStore;
  final List<int> _shuffleHistory = [];
  final math.Random _random = math.Random();

  @override
  EmbeddedPlayerState build() {
    ref.listen<UiPrefs>(uiPrefsProvider, (previous, next) {
      if (previous?.anime4kMode != next.anime4kMode ||
          previous?.anime4kShader != next.anime4kShader) {
        unawaited(applyCurrentShaders());
      }
      if (previous?.playerAspect != next.playerAspect) {
        unawaited(applyVideoTransform(next));
      }
      if (previous == null || !_sameSubtitlePrefs(previous, next)) {
        unawaited(applyCurrentSubtitles(next));
      }
      if (previous?.danmakuEnabled != next.danmakuEnabled) {
        if (!next.danmakuEnabled) {
          state = state.copyWith(danmakuStatus: 'disabled');
        } else if (state.active && state.danmakuStatus != 'ready') {
          unawaited(_loadDanmakuForCurrent());
        }
      }
    });
    ref.onDispose(() {
      _volumePersistTimer?.cancel();
      _volumePersistTimer = null;
      _flushVolumeNow();
      _disposed = true;
      _progressTimer?.cancel();
      _progressTimer = null;
      for (final sub in _subs) {
        unawaited(sub.cancel());
      }
      _subs.clear();
      _finalizeCurrentSync();
    });
    final savedVolume = ref
        .read(uiPrefsProvider)
        .playerVolume
        .clamp(0.0, 100.0)
        .toDouble();
    _lastVolume = savedVolume > 0 ? savedVolume : 100;
    return EmbeddedPlayerState(volume: savedVolume);
  }

  void _scheduleVolumePersist() {
    try {
      _prefsNotifier ??= ref.read(uiPrefsProvider.notifier);
    } catch (_) {
      return;
    }
    _volumeDirty = true;
    _volumePersistTimer?.cancel();
    _volumePersistTimer = Timer(
      const Duration(milliseconds: 250),
      _flushVolumeNow,
    );
  }

  void _flushVolumeNow() {
    _volumePersistTimer?.cancel();
    _volumePersistTimer = null;
    if (!_volumeDirty) return;
    _volumeDirty = false;
    try {
      _prefsNotifier?.setPlayerVolume(_lastVolume);
    } catch (_) {
      // 音量记忆写入失败不影响播放。
    }
  }

  PlayerEngine? get engine => _engine;

  PlayerEngine _ensureEngine() {
    final existing = _engine;
    if (existing != null) return existing;
    final engine = ref.read(playerEngineProvider);
    _engine = engine;
    _appliedShaderKey = null;
    _subs.add(engine.positionStream.listen(_onPosition));
    _subs.add(engine.durationStream.listen(_onDuration));
    _subs.add(engine.bufferStream.listen(_onBuffer));
    _subs.add(engine.playingStream.listen(_onPlaying));
    _subs.add(engine.bufferingStream.listen(_onBuffering));
    _subs.add(engine.completedStream.listen(_onCompleted));
    _subs.add(engine.tracksStream.listen(_onTracks));
    _subs.add(engine.chaptersStream.listen(_onChapters));
    _subs.add(engine.errorStream.listen(_onError));
    return engine;
  }

  void _onBuffer(Duration value) {
    if (_disposed || _currentFile == null) return;
    if (value != state.buffered) state = state.copyWith(buffered: value);
  }

  void _onChapters(List<EngineChapter> chapters) {
    if (_disposed) return;
    final current = state.chapters;
    var same = current.length == chapters.length;
    if (same) {
      for (var i = 0; i < chapters.length; i++) {
        if (current[i] != chapters[i]) {
          same = false;
          break;
        }
      }
    }
    if (!same) state = state.copyWith(chapters: chapters);
  }

  void _onPosition(Duration value) {
    if (_disposed || _currentFile == null) return;
    _lastPosition = value;
    if (value != state.position) state = state.copyWith(position: value);
  }

  void _onDuration(Duration value) {
    if (_disposed || _currentFile == null) return;
    _lastDuration = value;
    if (value <= Duration.zero) return;
    if (value != state.duration) state = state.copyWith(duration: value);
  }

  void _onPlaying(bool value) {
    if (_disposed || _currentFile == null) return;
    if (value == state.playing) return;
    state = state.copyWith(playing: value);
    if (!value) _saveProgress(finalize: false);
  }

  void _onBuffering(bool value) {
    if (_disposed || _currentFile == null) return;
    if (state.buffering == value) return;
    state = state.copyWith(buffering: value);
  }

  void _onCompleted(bool value) {
    if (_disposed || !value || _currentFile == null || !state.active) return;
    if (_completedHandled) return;
    _completedHandled = true;
    unawaited(_handleCompleted());
  }

  void _onTracks(EngineTracks tracks) {
    if (_disposed) return;
    state = state.copyWith(
      audioTracks: tracks.audio,
      subtitleTracks: tracks.subtitle,
      currentAudioId: tracks.currentAudioId,
      currentSubtitleId: tracks.currentSubtitleId,
    );
  }

  void _onError(String message) {
    if (_disposed) return;
    debugPrint('[player] $message');
    if (!state.active) return;
    if (state.error == message) return;
    state = state.copyWith(error: message);
  }

  static List<String> _sameReleasePlaylist(Show show, Episode ep) {
    final out = <String>[];
    final seen = <String>{};
    for (final e in sameReleaseEpisodes(show, ep)) {
      final path = episodePath(show, e);
      if (seen.add(p.windows.normalize(path).toLowerCase())) out.add(path);
    }
    return out.isEmpty ? [episodePath(show, ep)] : out;
  }

  String _showTitleFor(Show show) => danmakuShowTitle(show);

  static String? _episodeTitleFor(Episode episode) {
    final title = danmakuEpisodeTitle(episode);
    return title.isEmpty ? null : title;
  }

  /// 从番剧列表/详情页打开一集（自动推导剧集信息与同版本连播队列）。
  Future<bool> openFile({
    required String file,
    required List<Show> shows,
    bool autoPlay = true,
  }) async {
    final norm = p.windows.normalize(file).toLowerCase();
    Show? show;
    Episode? episode;
    for (final s in shows) {
      for (final e in s.episodes) {
        if (p.windows.normalize(episodePath(s, e)).toLowerCase() == norm) {
          show = s;
          episode = e;
          break;
        }
      }
      if (show != null) break;
    }
    final settings = ref.read(settingsServiceProvider).load();
    final fullQueue =
        (episode != null && episode.kind == 'main' && show != null)
        ? _sameReleasePlaylist(show, episode)
        : <String>[file];
    var fullIndex = fullQueue.indexWhere(
      (f) => p.windows.normalize(f).toLowerCase() == norm,
    );
    if (fullIndex < 0) fullIndex = 0;
    final queue = settings.autoNext ? fullQueue : <String>[file];
    final index = settings.autoNext ? fullIndex : 0;
    final queueNums = <num?>[];
    final queueTitles = <String?>[];
    for (final item in queue) {
      final normItem = p.windows.normalize(item).toLowerCase();
      Episode? found;
      for (final s in shows) {
        for (final e in s.episodes) {
          if (p.windows.normalize(episodePath(s, e)).toLowerCase() ==
              normItem) {
            found = e;
            break;
          }
        }
        if (found != null) break;
      }
      queueNums.add(found?.num);
      queueTitles.add(found == null ? null : _episodeTitleFor(found));
    }
    _queueNums = queueNums;
    _queueTitles = queueTitles;
    _shuffleHistory.clear();
    final epTitle = episode == null ? null : _episodeTitleFor(episode);
    return _openPath(
      file,
      queue: queue,
      queueIndex: index,
      showId: show?.id,
      bgmId: show?.bgmId,
      showTitle: show == null ? null : _showTitleFor(show),
      episodeNum: episode?.num,
      episodeTitle: epTitle,
      autoPlay: autoPlay,
    );
  }

  Future<bool> _openPath(
    String file, {
    List<String>? queue,
    int queueIndex = 0,
    bool preserveMeta = false,
    String? showId,
    num? bgmId,
    String? showTitle,
    num? episodeNum,
    String? episodeTitle,
    bool autoPlay = true,
    bool finalizePrevious = true,
  }) async {
    if (finalizePrevious) {
      await _finalizeCurrent();
    }
    final seq = ++_openSeq;
    _progressTimer?.cancel();
    _progressTimer = null;
    _completedHandled = false;
    final old = state;
    final nextQueue = queue ?? (preserveMeta ? old.queue : <String>[file]);
    final nextShowId = preserveMeta ? old.showId : showId;
    final nextBgmId = preserveMeta ? old.bgmId : bgmId;
    final nextShowTitle = preserveMeta ? old.showTitle : showTitle;
    final nextEpisodeNum = preserveMeta
        ? (queueIndex >= 0 && queueIndex < _queueNums.length
              ? _queueNums[queueIndex]
              : old.episodeNum)
        : episodeNum;
    final nextEpisodeTitle = preserveMeta
        ? (queueIndex >= 0 && queueIndex < _queueTitles.length
              ? _queueTitles[queueIndex]
              : old.episodeTitle)
        : episodeTitle;
    final prefs = ref.read(uiPrefsProvider);
    _progressStore = ref.read(playbackProgressStoreProvider);
    final resume = _progressStore!.resumePositionFor(file);
    _currentFile = file;
    _lastPosition = resume ?? Duration.zero;
    _lastDuration = Duration.zero;
    _progressStarted = false;
    ++_danmakuSeq;
    state = EmbeddedPlayerState(
      active: true,
      loading: true,
      file: file,
      showId: nextShowId,
      bgmId: nextBgmId,
      showTitle: nextShowTitle,
      episodeTitle: nextEpisodeTitle,
      episodeNum: nextEpisodeNum,
      queue: nextQueue,
      queueIndex: queueIndex,
      position: resume ?? Duration.zero,
      duration: Duration.zero,
      volume: old.volume,
      rate: old.rate,
      videoZoom: 1.0,
      audioTracks: old.audioTracks,
      subtitleTracks: old.subtitleTracks,
      currentAudioId: old.currentAudioId,
      currentSubtitleId: old.currentSubtitleId,
      subtitleDelay: old.subtitleDelay,
      danmakuStatus: prefs.danmakuEnabled ? 'loading' : 'disabled',
    );
    if (prefs.danmakuEnabled && (nextShowTitle ?? '').trim().isNotEmpty) {
      // 与视频打开并行开始拉弹幕；_loadDanmakuForCurrent 稍后会复用同一在途请求或缓存。
      unawaited(
        ref
            .read(danmakuServiceProvider)
            .prefetch(
              showTitle: nextShowTitle!.trim(),
              episodeNumber: nextEpisodeNum,
              episodeName: nextEpisodeTitle,
              bgmId: nextBgmId,
            ),
      );
    }
    try {
      final source = ref.read(mediaSourceProvider);
      final missing = source.missingReason(file);
      if (missing != null) throw Exception(missing);
      final target = await source.resolve(file);
      if (seq != _openSeq || _disposed) return false;
      final engine = _ensureEngine();
      await engine.configureSubtitles(subtitleSettingsFromPrefs(prefs));
      await _applyShadersIfNeeded(engine);
      if (seq != _openSeq || _disposed) return false;
      if (ref.read(mobileUiProvider) &&
          ref.read(deviceControlsProvider).isSupported) {
        await engine.setVolume(100);
        unawaited(_syncSystemVolume(seq));
      } else {
        await engine.setVolume(old.volume);
      }
      await engine.setRate(old.rate);
      await applyVideoTransform(prefs);
      if (seq != _openSeq || _disposed) return false;
      await engine.open(
        target.uri,
        startPosition: resume,
        play: autoPlay,
        httpHeaders: target.headers.isEmpty ? null : target.headers,
      );
      if (seq != _openSeq || _disposed) return false;
      _onTracks(engine.currentTracks);
      _progressStarted = true;
      state = state.copyWith(
        active: true,
        loading: false,
        playing: autoPlay,
        error: null,
      );
      unawaited(applyVideoTransform(prefs));
      _startProgressTimer();
      if (target.remote) {
        unawaited(_attachRemoteSubtitles(engine, source, file, seq));
      }
      unawaited(_loadDanmakuForCurrent());
      return true;
    } catch (e) {
      debugPrint('[player] 打开失败：$e');
      if (seq == _openSeq && !_disposed) {
        _currentFile = null;
        _progressStarted = false;
        _lastPosition = Duration.zero;
        _lastDuration = Duration.zero;
        _progressTimer?.cancel();
        _progressTimer = null;
        state = EmbeddedPlayerState(
          active: false,
          loading: false,
          file: file,
          showId: nextShowId,
          bgmId: nextBgmId,
          showTitle: nextShowTitle,
          episodeTitle: nextEpisodeTitle,
          episodeNum: nextEpisodeNum,
          error: _errorText(e),
          volume: old.volume,
          rate: old.rate,
          danmakuStatus: 'disabled',
        );
      }
      return false;
    }
  }

  Future<void> _attachRemoteSubtitles(
    PlayerEngine engine,
    MediaSource source,
    String file,
    int seq,
  ) async {
    try {
      final subs = await source.discoverSubtitles(file);
      if (_disposed || seq != _openSeq || subs.isEmpty) return;
      // 反向添加，让匹配度最高的字幕最后添加并被选中。
      for (final sub in subs.reversed) {
        if (_disposed || seq != _openSeq) return;
        await engine.addSubtitleUrl(sub.url, title: sub.name);
      }
    } catch (e) {
      debugPrint('[player] 远程字幕加载失败：$e');
    }
  }

  static String _errorText(Object error) {
    final s = error.toString();
    return s.startsWith('Exception: ') ? s.substring(11) : s;
  }

  void _startProgressTimer() {
    _progressTimer?.cancel();
    final interval = ref.read(playerProgressIntervalProvider);
    _progressTimer = Timer.periodic(interval, (_) {
      _saveProgress(finalize: false);
    });
  }

  void _saveProgress({required bool finalize}) {
    final file = _currentFile;
    if (file == null) return;
    final durationSec = _lastDuration.inMilliseconds / 1000;
    if (durationSec <= 0) return;
    final positionSec = _lastPosition.inMilliseconds / 1000;
    final countPlay = finalize && _progressStarted;
    try {
      final PlaybackProgressStore? store = _progressStore;
      if (store == null) return;
      store.record(
        file: file,
        position: positionSec,
        duration: durationSec,
        finalize: finalize,
        countPlay: countPlay,
      );
    } catch (e) {
      debugPrint('[player] 写入进度失败：$e');
    }
    if (finalize) _progressStarted = false;
  }

  Future<void> _finalizeCurrent() async {
    _progressTimer?.cancel();
    _progressTimer = null;
    if (_currentFile == null) return;
    _saveProgress(finalize: true);
  }

  void _finalizeCurrentSync() {
    if (_currentFile == null) return;
    _progressTimer?.cancel();
    _progressTimer = null;
    _saveProgress(finalize: true);
  }

  /// 立即保存一次当前进度（不做 finalize，不增加播放次数）。
  void saveProgressNow() {
    if (_currentFile == null) return;
    _saveProgress(finalize: false);
  }

  /// 退出应用前同步落盘进度与音量（由窗口关闭/托盘退出流程调用）。
  void flushForExit() {
    _flushVolumeNow();
    if (_currentFile == null) return;
    _progressTimer?.cancel();
    _progressTimer = null;
    _saveProgress(finalize: true);
  }

  Future<void> _handleCompleted() async {
    final file = _currentFile;
    if (file == null) return;
    await _finalizeCurrent();
    if (_disposed || _currentFile != file) return;
    final current = state;
    if (current.file == file) {
      state = current.copyWith(completed: true, playing: false);
    }
    final prefs = ref.read(uiPrefsProvider);
    if (prefs.playerRepeatMode == PlayerRepeatMode.one) {
      _completedHandled = false;
      await seek(Duration.zero);
      if (_disposed || _currentFile != file) return;
      await play();
      return;
    }
    final cfg = ref.read(settingsServiceProvider).load();
    final idx = state.queueIndex;
    final queue = state.queue;
    if (idx < 0 || idx >= queue.length) return;
    int? target;
    if (prefs.playerShuffle && queue.length > 1) {
      target = _pickShuffleIndex(queue.length, idx);
    } else if (idx + 1 < queue.length && queue[idx + 1] != file) {
      target = idx + 1;
    } else if (prefs.playerRepeatMode == PlayerRepeatMode.all &&
        queue.length == 1) {
      target = 0;
    } else if (prefs.playerRepeatMode == PlayerRepeatMode.all &&
        queue.isNotEmpty &&
        queue.first != file) {
      target = 0;
    }
    if (target == null) return;
    if (!cfg.autoNext && prefs.playerRepeatMode == PlayerRepeatMode.off) {
      return;
    }
    if (prefs.playerShuffle && queue.length > 1) {
      _shuffleHistory.add(idx);
    }
    if (target == idx && queue[target] == file) {
      _completedHandled = false;
      await seek(Duration.zero);
      if (_disposed || _currentFile != file) return;
      await play();
      return;
    }
    await _openPath(queue[target], queueIndex: target, preserveMeta: true);
  }

  int _pickShuffleIndex(int length, int exclude) {
    final pick = _random.nextInt(length - 1);
    return pick >= exclude ? pick + 1 : pick;
  }

  Future<void> _applyShadersIfNeeded(
    PlayerEngine engine, {
    bool force = false,
  }) async {
    final prefs = ref.read(uiPrefsProvider);
    final key = '${prefs.anime4kMode.id}:${prefs.anime4kShader.id}';
    if (!force && _appliedShaderKey == key) return;
    try {
      final paths = await ref
          .read(shaderAssetsProvider)
          .prepare(prefs.anime4kMode, prefs.anime4kShader);
      await engine.setShaders(paths);
      _appliedShaderKey = key;
    } catch (e) {
      debugPrint('[player] 应用着色器失败：$e');
      _appliedShaderKey = null;
    }
  }

  /// 把字幕样式偏好即时应用到内嵌 libmpv（字幕设置弹窗/设置页调用）。
  Future<void> applyCurrentSubtitles([UiPrefs? prefs]) async {
    final engine = _engine;
    if (engine == null) return;
    final UiPrefs p = prefs ?? ref.read(uiPrefsProvider);
    try {
      await engine.configureSubtitles(subtitleSettingsFromPrefs(p));
    } catch (e) {
      debugPrint('[player] 应用字幕设置失败：$e');
    }
  }

  /// 按当前界面偏好重新应用 Anime4K 着色器（画质菜单/设置页调用）。
  Future<void> applyCurrentShaders() {
    final engine = _engine;
    if (engine == null) return Future<void>.value();
    _shaderQueue = _shaderQueue
        .then((_) async {
          if (_disposed || _engine != engine) return;
          await _applyShadersIfNeeded(engine, force: true);
        })
        .catchError((Object e) {
          debugPrint('[player] 切换着色器失败：$e');
        });
    return _shaderQueue;
  }

  Future<void> _loadDanmakuForCurrent() async {
    final file = _currentFile;
    if (file == null || !state.active) return;
    final prefs = ref.read(uiPrefsProvider);
    if (!prefs.danmakuEnabled) {
      state = state.copyWith(
        danmaku: const [],
        danmakuStatus: 'disabled',
        danmakuMessage: null,
      );
      return;
    }
    final title = (state.showTitle ?? '').trim();
    final seq = ++_danmakuSeq;
    if (title.isEmpty) {
      state = state.copyWith(
        danmaku: const [],
        danmakuStatus: 'empty',
        danmakuMessage: '缺少番名，无法加载弹幕',
      );
      return;
    }
    state = state.copyWith(
      danmaku: const [],
      danmakuStatus: 'loading',
      danmakuMessage: null,
      danmakuAnimeTitle: null,
      danmakuEpisodeTitle: null,
    );
    try {
      final result = await ref
          .read(danmakuServiceProvider)
          .fetch(
            showTitle: title,
            episodeNumber: state.episodeNum,
            episodeName: state.episodeTitle,
            bgmId: state.bgmId,
          );
      if (_disposed || seq != _danmakuSeq || _currentFile != file) return;
      if (!ref.read(uiPrefsProvider).danmakuEnabled) return;
      if (result.ok) {
        final comments = result.comments;
        state = state.copyWith(
          danmaku: comments,
          danmakuStatus: comments.isEmpty ? 'empty' : 'ready',
          danmakuAnimeTitle: result.animeTitle,
          danmakuEpisodeTitle: result.episodeTitle,
          danmakuMessage: result.message,
        );
        if (comments.isNotEmpty) _prefetchNextDanmaku();
      } else {
        state = state.copyWith(
          danmaku: const [],
          danmakuStatus: 'error',
          danmakuMessage: result.message ?? '弹幕加载失败',
        );
      }
    } catch (e) {
      if (_disposed || seq != _danmakuSeq || _currentFile != file) return;
      state = state.copyWith(
        danmaku: const [],
        danmakuStatus: 'error',
        danmakuMessage: _errorText(e),
      );
    }
  }

  /// 当前集弹幕就绪后，后台预取连播队列下一集，避免自动连播时再等下载。
  void _prefetchNextDanmaku() {
    final current = state;
    if (!current.active || _disposed) return;
    if (!ref.read(uiPrefsProvider).danmakuEnabled) return;
    final title = (current.showTitle ?? '').trim();
    if (title.isEmpty) return;
    final idx = current.queueIndex;
    final next = idx + 1;
    if (idx < 0 || next >= current.queue.length) return;
    final nextNum = next < _queueNums.length ? _queueNums[next] : null;
    final nextTitle = next < _queueTitles.length ? _queueTitles[next] : null;
    if (nextNum == null && (nextTitle ?? '').trim().isEmpty) return;
    unawaited(
      ref
          .read(danmakuServiceProvider)
          .prefetch(
            showTitle: title,
            episodeNumber: nextNum,
            episodeName: nextTitle,
            bgmId: current.bgmId,
          ),
    );
  }

  Future<void> reloadDanmaku() => _loadDanmakuForCurrent();

  Future<void> play() async {
    final engine = _engine;
    if (engine == null || !state.active || state.loading) return;
    final file = _currentFile;
    try {
      if (state.completed) {
        await seek(Duration.zero);
      }
      await engine.play();
      if (_currentFile != file || _disposed) return;
      state = state.copyWith(playing: true, completed: false);
    } catch (e) {
      if (!_disposed) state = state.copyWith(error: _errorText(e));
    }
  }

  Future<void> pause() async {
    final engine = _engine;
    if (engine == null || !state.active || state.loading) return;
    try {
      await engine.pause();
      if (_disposed) return;
      state = state.copyWith(playing: false);
      _saveProgress(finalize: false);
    } catch (e) {
      if (!_disposed) state = state.copyWith(error: _errorText(e));
    }
  }

  Future<void> togglePlay() => state.playing ? pause() : play();

  Future<void> seek(Duration position) async {
    final engine = _engine;
    if (engine == null || !state.active || state.loading) return;
    var target = position;
    if (target < Duration.zero) target = Duration.zero;
    final duration = state.duration;
    if (duration > Duration.zero && target > duration) target = duration;
    _completedHandled = false;
    try {
      await engine.seek(target);
      _lastPosition = target;
      if (_disposed || _currentFile == null) return;
      state = state.copyWith(position: target, completed: false);
    } catch (e) {
      if (!_disposed) state = state.copyWith(error: _errorText(e));
    }
  }

  Future<void> seekBy(Duration delta) => seek(state.position + delta);

  /// 在当前连播队列内切换文件（保留番名/集号信息）。
  Future<void> openQueuePath(String path) async {
    final current = state;
    final norm = p.windows.normalize(path).toLowerCase();
    final idx = current.queue.indexWhere(
      (f) => p.windows.normalize(f).toLowerCase() == norm,
    );
    if (idx < 0) {
      await openFile(file: path, shows: const []);
      return;
    }
    await _openPath(current.queue[idx], queueIndex: idx, preserveMeta: true);
  }

  Future<void> nextEpisode() => _jumpQueue(1);

  Future<void> previousEpisode() => _jumpQueue(-1);

  Future<void> _jumpQueue(int delta) async {
    final current = state;
    if (!current.active || current.loading) return;
    final idx = current.queueIndex;
    if (idx < 0) return;
    final prefs = ref.read(uiPrefsProvider);
    int target;
    if (prefs.playerShuffle && current.queue.length > 1) {
      if (delta > 0) {
        _shuffleHistory.add(idx);
        target = _pickShuffleIndex(current.queue.length, idx);
      } else if (_shuffleHistory.isNotEmpty) {
        target = _shuffleHistory.removeLast();
      } else {
        target = idx + delta;
      }
    } else {
      target = idx + delta;
    }
    if (target < 0 || target >= current.queue.length) return;
    await _openPath(
      current.queue[target],
      queueIndex: target,
      preserveMeta: true,
    );
  }

  Future<void> _syncSystemVolume(int seq) async {
    final controls = ref.read(deviceControlsProvider);
    final systemVolume = await controls.getVolume();
    if (_disposed || seq != _openSeq) return;
    if (systemVolume != null) {
      if (systemVolume > 0) _lastVolume = systemVolume;
      state = state.copyWith(volume: systemVolume);
    }
  }

  Future<void> setVolume(double volume, {bool showUi = true}) async {
    final engine = _engine;
    final v = volume.clamp(0.0, 100.0).toDouble();
    if (ref.read(mobileUiProvider)) {
      final controls = ref.read(deviceControlsProvider);
      if (controls.isSupported) {
        final applied = await controls.setVolume(v, showUi: showUi);
        if (applied != null) {
          if (v > 0) _lastVolume = v;
          if (!_disposed) state = state.copyWith(volume: applied);
          if (engine != null) {
            try {
              await engine.setVolume(100);
            } catch (e) {
              debugPrint('[player] 设置引擎音量失败：$e');
            }
          }
          return;
        }
      }
    }
    if (v > 0) {
      _lastVolume = v;
      _scheduleVolumePersist();
    }
    state = state.copyWith(volume: v);
    if (engine == null) return;
    try {
      await engine.setVolume(v);
    } catch (e) {
      debugPrint('[player] 设置音量失败：$e');
    }
  }

  Future<void> toggleMute() =>
      setVolume(state.volume > 0 ? 0 : (_lastVolume > 0 ? _lastVolume : 100));

  double _zoomToMpv(double zoom) {
    final z = zoom.clamp(1.0, 3.0);
    if ((z - 1.0).abs() < 0.001) return 0.0;
    return math.log(z) / math.ln2;
  }

  Future<void> applyVideoTransform([UiPrefs? prefs]) async {
    final engine = _engine;
    if (engine == null) return;
    final UiPrefs p = prefs ?? ref.read(uiPrefsProvider);
    final aspect = p.playerAspect;
    String override = '-1';
    switch (aspect) {
      case PlayerVideoAspect.r16x9:
        override = '16:9';
      case PlayerVideoAspect.r4x3:
        override = '4:3';
      case PlayerVideoAspect.r21x9:
        override = '21:9';
      case PlayerVideoAspect.r1x1:
        override = '1:1';
      case PlayerVideoAspect.fit:
      case PlayerVideoAspect.stretch:
      case PlayerVideoAspect.crop:
        override = '-1';
    }
    final values = <String, String>{
      'keepaspect': aspect == PlayerVideoAspect.stretch ? 'no' : 'yes',
      'panscan': aspect == PlayerVideoAspect.crop ? '1.0' : '0',
      'video-aspect-override': override,
      'video-zoom': _zoomToMpv(state.videoZoom).toStringAsFixed(4),
    };
    try {
      for (final entry in values.entries) {
        await engine.setProperty(entry.key, entry.value);
      }
    } catch (e) {
      debugPrint('[player] 应用画面比例失败：$e');
    }
  }

  Future<void> setVideoZoom(double zoom) async {
    final z = zoom.clamp(1.0, 3.0).toDouble();
    if (_disposed) return;
    state = state.copyWith(videoZoom: z);
    final engine = _engine;
    if (engine == null) return;
    try {
      await engine.setProperty('video-zoom', _zoomToMpv(z).toStringAsFixed(4));
    } catch (e) {
      debugPrint('[player] 设置画面缩放失败：$e');
    }
  }

  Future<void> resetVideoZoom() => setVideoZoom(1.0);

  Future<void> setRate(double rate) async {
    final engine = _engine;
    final r = rate.clamp(0.25, 4.0).toDouble();
    state = state.copyWith(rate: r);
    if (engine == null) return;
    try {
      await engine.setRate(r);
    } catch (e) {
      debugPrint('[player] 设置倍速失败：$e');
    }
  }

  Future<void> setAudioTrack(String id) async {
    final engine = _engine;
    state = state.copyWith(currentAudioId: id);
    if (engine == null) return;
    try {
      await engine.setAudioTrack(id);
    } catch (e) {
      debugPrint('[player] 切换音轨失败：$e');
    }
  }

  Future<void> setSubtitleTrack(String id) async {
    final engine = _engine;
    state = state.copyWith(currentSubtitleId: id);
    if (engine == null) return;
    try {
      await engine.setSubtitleTrack(id);
    } catch (e) {
      debugPrint('[player] 切换字幕轨失败：$e');
    }
  }

  Future<void> setSubtitleDelay(Duration delay) async {
    final engine = _engine;
    final ms = delay.inMilliseconds.clamp(-10000, 10000);
    final d = Duration(milliseconds: ms);
    state = state.copyWith(subtitleDelay: d);
    if (engine == null) return;
    try {
      await engine.setSubtitleDelay(d);
    } catch (e) {
      debugPrint('[player] 设置字幕延迟失败：$e');
    }
  }

  Future<String?> takeScreenshot() async {
    final engine = _engine;
    if (engine == null) return null;
    Uint8List? bytes;
    try {
      bytes = await engine.screenshot();
    } catch (e) {
      debugPrint('[player] 截图失败：$e');
      return null;
    }
    if (bytes == null || bytes.isEmpty) return null;
    try {
      final dir = ref.read(appPathsProvider).screenshotsDir;
      Directory(dir).createSync(recursive: true);
      final file = p.join(
        dir,
        'screenshot-${DateTime.now().millisecondsSinceEpoch}.png',
      );
      File(file).writeAsBytesSync(bytes, flush: true);
      return file;
    } catch (e) {
      debugPrint('[player] 保存截图失败：$e');
      return null;
    }
  }

  Future<void> stop() async {
    await _finalizeCurrent();
    _openSeq++;
    _currentFile = null;
    _progressStarted = false;
    _completedHandled = false;
    ++_danmakuSeq;
    _lastPosition = Duration.zero;
    _lastDuration = Duration.zero;
    _queueNums = const [];
    _queueTitles = const [];
    _progressTimer?.cancel();
    _progressTimer = null;
    final engine = _engine;
    if (engine != null) {
      try {
        await engine.stop();
      } catch (_) {}
    }
    if (_disposed) return;
    state = EmbeddedPlayerState(volume: _lastVolume);
  }

  /// 供界面层提示使用（例如截图保存路径）。
  void notify(String message) {
    if (_disposed) return;
    ref.read(toastProvider.notifier).show(message);
  }
}
