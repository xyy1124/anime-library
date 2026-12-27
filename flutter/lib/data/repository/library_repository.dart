import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../../core/app_paths.dart';
import '../../services/media/webdav_scan_source.dart';
import '../ai/ai_cache_lookup.dart';
import '../ai/ai_settings.dart';
import '../json_store.dart';
import '../library/match_carry.dart';
import '../library/pipeline.dart';
import '../models.dart';
import '../progress/progress.dart';
import '../scanning/scanner.dart';
import '../settings/settings_service.dart';

/// 仓库变更事件（进程内替代旧版 SSE：`progress` / `library`）。
class LibraryEvent {
  LibraryEvent(this.kind, {this.at, this.scan = false});

  final String kind;
  final int? at;
  final bool scan;

  @override
  String toString() => 'LibraryEvent($kind, at: $at, scan: $scan)';
}

/// 在后台 Isolate 里执行一次完整的「读库 + 富化 + 接口字段」构建。
/// 参数全部是字符串路径，可以直接跨 Isolate 传递。
LibraryData buildLibraryFromSpec(Map<String, String> spec) {
  final ctx = loadProgressContext(
    ProgressPaths(
      legacyProgressFile: spec['legacyProgressFile']!,
      progressFile: spec['progressFile']!,
      legacyDurations: spec['legacyDurations']!,
      durations: spec['durations']!,
      watchHistory: spec['watchHistory']!,
      watchLater: spec['watchLater']!,
    ),
  );
  // AI 已缓存的分类结果（AI 启用时生效，等价于 server.js classifyEpisode 里的
  // AI.classifyCached 同步读取）；手动指定的分类即使未启用 AI 也始终生效。
  String? Function(String name, String dir)? aiHook;
  final cacheFile = spec['aiCacheFile'] ?? '';
  final cache = cacheFile.isEmpty ? null : readJsonFile(cacheFile, null);
  final classify = cache is Map ? cache['classify'] : null;
  if (classify is Map) {
    final aiOn = spec['aiEnabled'] == '1';
    aiHook = (name, dir) => aiOn
        ? aiClassifiedKind(classify, name, dir)
        : aiManualKind(classify, name, dir);
  }
  List<String> parseList(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final parsed = jsonDecode(raw);
      if (parsed is List) return [for (final x in parsed) '$x'];
    } catch (_) {}
    return const [];
  }

  return buildLibraryResponseFromFiles(
    libFile: spec['libFile']!,
    metaFile: spec['metaFile']!,
    collectionsFile: spec['collFile']!,
    ctx: ctx,
    groupCn: readGroupCn(spec['groupsFile']!),
    aiClassifyCached: aiHook,
    configuredRoots: parseList(spec['rootNames']),
    configuredRootPaths: parseList(spec['rootPaths']),
  );
}

class _BackgroundTask {
  _BackgroundTask(this.delay, this.task);

  final Duration delay;
  final Future<void> Function() task;
}

/// 文库仓库：缓存 `/api/library` 响应的构建结果、监听数据文件变化、驱动扫描与后台任务。
///
/// 旧版的 20 秒轮询 / SSE 在这里换成进程内 Stream：文件变化后先失效缓存，
/// 防抖合并后发出一个 [LibraryEvent]；界面只需订阅事件并重新 `load()`。
class LibraryRepository {
  LibraryRepository({
    required this.paths,
    required this.settings,
    bool? offline,
    this.useIsolate = true,
    this.watchDebounce = const Duration(milliseconds: 400),
    this.ensureProgressFile = true,
    this.autoSyncDelay = const Duration(seconds: 20),
    this.onBackgroundError,
    this.aiEnabled,
    this.webDavScanSource,
  }) : offline =
           offline ?? Platform.environment['ANIME_LIBRARY_OFFLINE'] == '1';

  final AppPaths paths;
  final SettingsService settings;
  final bool offline;
  final bool useIsolate;
  final Duration watchDebounce;
  final bool ensureProgressFile;
  final Duration autoSyncDelay;
  final void Function(String message, Object error)? onBackgroundError;

  /// 手机端 WebDAV 扫描来源；为 null 时按 settings.json 的本地/网络目录扫描。
  final WebDavScanSource? Function()? webDavScanSource;

  bool get usesWebDavScan => webDavScanSource != null;

  /// AI 是否启用（用于文库重建时采用 AI 缓存分类）；默认按 ai-config/环境变量判断。
  final bool Function()? aiEnabled;

  /// 扫描完成后的后台任务（Phase 3 在此接入封面刷新 / 拆分匹配 / AI 分类）。
  final List<_BackgroundTask> _postScanTasks = [];

  /// 进度变化后的自动收藏同步钩子（Phase 3 接入）；离线模式不会触发。
  Future<void> Function()? autoSyncHook;

  /// 当前/最近一次扫描器（界面用来读取实时进度）。
  LibraryScanner? lastScanner;

  LibraryData? _cached;
  String? _cacheKey;
  Future<LibraryData>? _inflight;
  String? _inflightKey;

  final StreamController<LibraryEvent> _events =
      StreamController<LibraryEvent>.broadcast();
  Stream<LibraryEvent> get events => _events.stream;

  List<StreamSubscription<FileSystemEvent>> _subs = [];
  final List<Timer> _scanTimers = [];
  Timer? _debounceTimer;
  Timer? _autoSyncTimer;
  bool _pendingProgress = false;
  bool _pendingLibrary = false;
  bool _disposed = false;

  bool get isWatching => _subs.isNotEmpty;

  /// 在扫描完成后延迟执行的后台任务（例如封面刷新 200ms、拆分匹配 1200ms）。
  void addPostScanTask(Duration delay, Future<void> Function() task) {
    _postScanTasks.add(_BackgroundTask(delay, task));
  }

  int _now() => DateTime.now().millisecondsSinceEpoch;

  /// 与旧版 `apiCacheKey()` 相同：取相关文件 mtime 拼成缓存键（缺失记 0）。
  String apiCacheKey() {
    final cfg = settings.load();
    final files = [
      paths.libraryFile,
      paths.metaFile,
      paths.collectionsFile,
      cfg.progressFile,
      cfg.legacyProgressFile,
      cfg.durations,
      cfg.legacyDurations,
      cfg.watchHistory,
      cfg.watchLater,
      paths.aiCacheFile,
    ];
    final parts = <String>[];
    for (final f in files) {
      try {
        parts.add('${FileStat.statSync(f).modified.millisecondsSinceEpoch}');
      } catch (_) {
        parts.add('0');
      }
    }
    return parts.join('|');
  }

  bool _aiEnabled() {
    final fn = aiEnabled;
    if (fn != null) return fn();
    return AiSettingsService(dataDir: paths.dataDir).load().enabled;
  }

  Map<String, String> _buildSpec(AppSettings cfg) {
    // 手机端 WebDAV 扫描的根目录由远端解析，不套用 settings.json 里的电脑端目录过滤。
    final scanRoots = webDavScanSource == null
        ? cfg.roots
        : const <SettingsRoot>[];
    return {
      'libFile': paths.libraryFile,
      'metaFile': paths.metaFile,
      'collFile': paths.collectionsFile,
      'groupsFile': paths.groupsFile,
      'legacyProgressFile': cfg.legacyProgressFile,
      'progressFile': cfg.progressFile,
      'legacyDurations': cfg.legacyDurations,
      'durations': cfg.durations,
      'watchHistory': cfg.watchHistory,
      'watchLater': cfg.watchLater,
      'aiCacheFile': paths.aiCacheFile,
      'aiEnabled': _aiEnabled() ? '1' : '0',
      'rootNames': jsonEncode([for (final r in scanRoots) r.name]),
      'rootPaths': jsonEncode([for (final r in scanRoots) r.path]),
    };
  }

  /// 读取并富化文库（大 JSON 解析/富化在 Isolate 中执行）；结果按文件 mtime 缓存。
  Future<LibraryData> load({bool force = false}) {
    final key = apiCacheKey();
    if (!force && _cached != null && _cacheKey == key) {
      return Future.value(_cached);
    }
    if (!force && _inflight != null && _inflightKey == key) {
      return _inflight!;
    }
    final cfg = settings.load();
    final spec = _buildSpec(cfg);
    final future = _build(spec).then((data) {
      _cached = data;
      _cacheKey = key;
      _inflight = null;
      _inflightKey = null;
      return data;
    }, onError: (Object e) {
      _inflight = null;
      _inflightKey = null;
      throw e;
    });
    _inflight = future;
    _inflightKey = key;
    return future;
  }

  Future<LibraryData> _build(Map<String, String> spec) async {
    if (!useIsolate) return buildLibraryFromSpec(spec);
    return Isolate.run(() => buildLibraryFromSpec(spec));
  }

  /// 丢弃缓存（文件监听 / 扫描 / 设置保存后调用）。
  void invalidate() {
    _cached = null;
    _cacheKey = null;
    _inflight = null;
    _inflightKey = null;
  }

  /// 设置保存后调用：失效缓存、重建监听并通知界面刷新。
  Future<void> onSettingsSaved() async {
    invalidate();
    await startWatching();
    if (!_events.isClosed) {
      _events.add(LibraryEvent('library', at: _now()));
    }
  }

  /// 开始监听进度/文库相关文件（串行防抖后发出事件）。对应 server.js `installProgressWatchers`。
  Future<void> startWatching() async {
    if (_disposed) return;
    await _stopWatching();
    final cfg = settings.load();
    if (ensureProgressFile) {
      final f = File(cfg.progressFile);
      if (!f.existsSync()) {
        try {
          f.parent.createSync(recursive: true);
          f.writeAsStringSync('{}');
        } catch (_) {}
      }
    }
    final progressNames = <String>{
      p.basename(cfg.progressFile).toLowerCase(),
      p.basename(cfg.legacyProgressFile).toLowerCase(),
      p.basename(cfg.durations).toLowerCase(),
      p.basename(cfg.legacyDurations).toLowerCase(),
      p.basename(cfg.watchHistory).toLowerCase(),
    };
    final watched = <String>[
      cfg.progressFile,
      cfg.legacyProgressFile,
      cfg.durations,
      cfg.legacyDurations,
      cfg.watchHistory,
      paths.libraryFile,
      paths.metaFile,
      paths.collectionsFile,
      paths.groupsFile,
    ];
    final byDir = <String, Set<String>>{};
    for (final file in watched) {
      final dir = p.dirname(file);
      byDir.putIfAbsent(dir, () => {}).add(p.basename(file).toLowerCase());
    }
    for (final entry in byDir.entries) {
      if (!Directory(entry.key).existsSync()) continue;
      try {
        final sub = Directory(entry.key).watch().listen(
          (event) {
            final name = p.basename(event.path).toLowerCase();
            if (!entry.value.contains(name)) return;
            _onFileTouched(name, progressNames.contains(name));
          },
          onError: (Object _) {},
        );
        _subs.add(sub);
      } catch (_) {}
    }
  }

  Future<void> _stopWatching() async {
    final subs = _subs;
    _subs = [];
    for (final s in subs) {
      try {
        await s.cancel();
      } catch (_) {}
    }
  }

  void _onFileTouched(String name, bool isProgress) {
    invalidate();
    if (isProgress) {
      _pendingProgress = true;
      _scheduleAutoSync();
    } else {
      _pendingLibrary = true;
    }
    _debounceTimer?.cancel();
    _debounceTimer = Timer(watchDebounce, () {
      final progress = _pendingProgress;
      final library = _pendingLibrary;
      _pendingProgress = false;
      _pendingLibrary = false;
      if (_events.isClosed) return;
      final at = _now();
      if (progress) _events.add(LibraryEvent('progress', at: at));
      if (library) _events.add(LibraryEvent('library', at: at));
    });
  }

  void _scheduleAutoSync() {
    if (offline || autoSyncHook == null) return;
    final cfg = settings.load();
    if (!cfg.autoSync || cfg.bangumiToken.isEmpty) return;
    _autoSyncTimer?.cancel();
    _autoSyncTimer = Timer(autoSyncDelay, () {
      final hook = autoSyncHook;
      if (hook == null) return;
      unawaited(hook().catchError((Object e) => onBackgroundError?.call('自动同步失败', e)));
    });
  }

  /// 扫描（整根/指定目录），完成后失效缓存、发出 `library` 事件并调度后台任务。
  Future<Map<String, dynamic>?> scan({
    Object? mode,
    Object? roots,
    Object? dirs,
    void Function(String message)? log,
    int Function()? clock,
  }) async {
    final source = webDavScanSource?.call();
    final LibraryScanner scanner;
    if (source != null) {
      final cfg = settings.load();
      final resolvedRoots = await source.resolveRoots(
        libraryFile: paths.libraryFile,
      );
      scanner = LibraryScanner(
        roots: resolvedRoots,
        libFile: paths.libraryFile,
        progressPaths: cfg.progressPaths(),
        groupCn: readGroupCn(paths.groupsFile),
        log: log,
        clock: clock,
        listDir: source.listDir,
      );
    } else {
      scanner = createScanner(log: log, clock: clock);
    }
    lastScanner = scanner;
    final aliasSnapshot = snapshotDirAliases(
      paths.libraryFile,
      paths.metaFile,
    );
    final result = await scanner.scanLibrary(mode: mode, roots: roots, dirs: dirs);
    if (result != null) {
      try {
        carryOverMovedMatches(paths.libraryFile, paths.metaFile, aliasSnapshot);
      } catch (_) {}
    }
    invalidate();
    if (!_events.isClosed) {
      _events.add(LibraryEvent('library', at: _now(), scan: true));
    }
    if (result != null) _schedulePostScan();
    return result;
  }

  /// 当前生效的扫描根目录：桌面端取 settings.json；手机端从 WebDAV 解析。
  Future<List<RootConfig>> resolveScanRoots() async {
    final source = webDavScanSource?.call();
    if (source != null) {
      return source.resolveRoots(libraryFile: paths.libraryFile);
    }
    final cfg = settings.load();
    return [for (final r in cfg.roots) r.toRootConfig()];
  }

  /// 扫描设置对话框展开根目录时列出子目录（手机端走 WebDAV PROPFIND）。
  Future<List<String>> listScanSubdirs(String dir) async {
    final source = webDavScanSource?.call();
    final names = <String>[];
    if (source != null) {
      final entries = await source.listDir(dir);
      for (final entity in entries) {
        if (!entity.directory || entity.name.startsWith('.') ||
            entity.name == r'$RECYCLE.BIN') {
          continue;
        }
        names.add(entity.name);
      }
    } else {
      final directory = Directory(dir);
      if (directory.existsSync()) {
        for (final entity in directory.listSync(followLinks: false)) {
          if (entity is! Directory) continue;
          final name = p.windows.basename(entity.path);
          if (name.startsWith('.') || name == r'$RECYCLE.BIN') continue;
          names.add(name);
        }
      }
    }
    names.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return names;
  }

  /// 按当前设置创建扫描器（根目录取解析后的绝对路径）。
  LibraryScanner createScanner({
    void Function(String message)? log,
    int Function()? clock,
  }) {
    final cfg = settings.load();
    return LibraryScanner(
      roots: [for (final r in cfg.roots) r.toRootConfig()],
      libFile: paths.libraryFile,
      progressPaths: cfg.progressPaths(),
      groupCn: readGroupCn(paths.groupsFile),
      log: log,
      clock: clock,
    );
  }

  void _schedulePostScan() {
    _cancelScanTimers();
    if (offline) return;
    for (final t in _postScanTasks) {
      _scanTimers.add(
        Timer(t.delay, () {
          unawaited(
            t.task().catchError((Object e) => onBackgroundError?.call('后台任务失败', e)),
          );
        }),
      );
    }
  }

  void _cancelScanTimers() {
    for (final t in _scanTimers) {
      t.cancel();
    }
    _scanTimers.clear();
  }

  Future<void> dispose() async {
    _disposed = true;
    _debounceTimer?.cancel();
    _autoSyncTimer?.cancel();
    _cancelScanTimers();
    await _stopWatching();
    await _events.close();
  }
}
