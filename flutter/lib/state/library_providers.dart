import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/models.dart';
import '../data/repository/library_repository.dart';
import '../data/settings/settings_service.dart';
import '../services/media/webdav_scan_source.dart';
import 'app_paths_provider.dart';
import 'backend_providers.dart';
import 'media_source_provider.dart';
import 'toast_provider.dart';

/// 设置服务（读写 `<root>/data/settings.json`）。
final settingsServiceProvider = Provider<SettingsService>((ref) {
  return SettingsService(ref.watch(appPathsProvider).root);
});

int _aiClassifyLimit() {
  final raw = int.tryParse(Platform.environment['AI_CLASSIFY_LIMIT'] ?? '');
  return raw == null || raw == 0 ? 120 : raw;
}

Future<void> _refreshLibrary(Ref ref) async {
  if (!ref.mounted) return;
  await ref.read(libraryDataProvider.notifier).refresh();
}

Future<void> _runCoverTask(Ref ref, LibraryRepository repo) async {
  final backend = ref.read(backendProvider);
  final task = backend.match.fetchAllCovers();
  // 与旧版 pollScan 的 coverRunning 刷新一致：封面陆续下载时定期静默刷新。
  final timer = Timer.periodic(const Duration(seconds: 8), (_) {
    if (!backend.match.coverRunning) return;
    repo.invalidate();
    unawaited(_refreshLibrary(ref));
  });
  try {
    await task;
  } finally {
    timer.cancel();
  }
  repo.invalidate();
  await _refreshLibrary(ref);
}

/// 文库仓库：缓存构建结果、监听数据文件、驱动扫描与扫描后的后台任务。
final Provider<LibraryRepository> libraryRepositoryProvider =
    Provider<LibraryRepository>((ref) {
      final repo = LibraryRepository(
        paths: ref.watch(appPathsProvider),
        settings: ref.watch(settingsServiceProvider),
        aiEnabled: () => ref.read(backendProvider).ai.enabled,
        onBackgroundError: (label, error) {
          debugPrint('[repo] $label：$error');
        },
        webDavScanSource: () {
          if (!ref.read(mobileUiProvider)) return null;
          return WebDavScanSource(
            config: ref.read(webDavConfigProvider),
            mappingFile: ref.read(appPathsProvider).webDavMapFile,
          );
        },
      );

      // 进度文件变化后（约 20 秒防抖）自动同步 Bangumi 收藏状态。
      repo.autoSyncHook = () async {
        final backend = ref.read(backendProvider);
        final r = await backend.autoSyncBangumi();
        final pushed = r.body['pushed'];
        if (r.ok && r.body['ok'] == true && pushed is num && pushed > 0) {
          ref
              .read(toastProvider.notifier)
              .show('已按最新时间同步 $pushed 部番的 Bangumi 状态');
          await _refreshLibrary(ref);
        }
      };

      // 扫描后的后台任务（与旧版 scanLibrary 末尾的 setTimeout 一一对应）。
      // 每次都执行封面/元数据任务：pending-only 过滤让全部已匹配时几乎零开销，
      // 同时让重扫可以重试上次失败/标记 noresult 的条目。
      repo.addPostScanTask(const Duration(milliseconds: 200), () async {
        await _runCoverTask(ref, repo);
      });
      repo.addPostScanTask(const Duration(milliseconds: 1200), () async {
        await ref.read(backendProvider).match.matchSplitShows();
      });
      repo.addPostScanTask(const Duration(milliseconds: 4500), () async {
        final backend = ref.read(backendProvider);
        if (!backend.ai.enabled) return;
        await backend.aiPasses.aiClassifyPass(limit: _aiClassifyLimit());
      });

      ref.onDispose(() {
        unawaited(repo.dispose());
      });
      return repo;
    });

/// 当前文库数据。首次加载后订阅仓库事件做静默刷新（不闪加载态）。
final libraryDataProvider =
    AsyncNotifierProvider<LibraryDataNotifier, LibraryData>(
      LibraryDataNotifier.new,
    );

class LibraryDataNotifier extends AsyncNotifier<LibraryData> {
  StreamSubscription<LibraryEvent>? _sub;
  bool _refreshing = false;
  bool _pendingRefresh = false;

  @override
  Future<LibraryData> build() async {
    final repo = ref.watch(libraryRepositoryProvider);
    _sub = repo.events.listen((_) {
      unawaited(_refresh());
    });
    ref.onDispose(() {
      unawaited(_sub?.cancel());
      _sub = null;
    });
    return repo.load();
  }

  Future<void> _refresh() async {
    if (_refreshing) {
      _pendingRefresh = true;
      return;
    }
    _refreshing = true;
    try {
      do {
        _pendingRefresh = false;
        final repo = ref.read(libraryRepositoryProvider);
        final data = await repo.load();
        if (!ref.mounted) return;
        state = AsyncData(data);
      } while (_pendingRefresh && ref.mounted);
    } catch (e, st) {
      if (!ref.mounted) return;
      state = AsyncError(e, st);
    } finally {
      _refreshing = false;
    }
  }

  /// 手动刷新（例如用户点击刷新按钮）。
  Future<void> refresh() => _refresh();

  /// 强制丢弃缓存后刷新（例如设置保存、封面写入之后）。
  Future<void> forceRefresh() async {
    ref.read(libraryRepositoryProvider).invalidate();
    await _refresh();
  }

  /// 触发扫描；扫描完成后仓库会发出事件，界面自动静默刷新。
  Future<Map<String, dynamic>?> scan({
    Object? mode,
    Object? roots,
    Object? dirs,
  }) {
    final repo = ref.read(libraryRepositoryProvider);
    return repo.scan(mode: mode, roots: roots, dirs: dirs);
  }
}
