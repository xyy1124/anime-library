import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/platform.dart';
import '../core/sync_config.dart';
import '../data/repository/library_repository.dart';
import '../services/sync/s3_client.dart';
import '../services/sync/sync_service.dart';
import 'app_paths_provider.dart';
import 'library_providers.dart';
import 'toast_provider.dart';

class SyncStatus {
  const SyncStatus({
    this.syncing = false,
    this.lastSyncAt,
    this.lastResult,
    this.error,
  });

  final bool syncing;
  final DateTime? lastSyncAt;
  final SyncResult? lastResult;
  final String? error;

  SyncStatus copyWith({
    bool? syncing,
    DateTime? lastSyncAt,
    SyncResult? lastResult,
    String? error,
    bool clearError = false,
  }) => SyncStatus(
    syncing: syncing ?? this.syncing,
    lastSyncAt: lastSyncAt ?? this.lastSyncAt,
    lastResult: lastResult ?? this.lastResult,
    error: clearError ? null : (error ?? this.error),
  );
}

final syncConfigStoreProvider = Provider<SyncConfigStore>((ref) {
  return SyncConfigStore(ref.watch(appPathsProvider).syncFile);
});

final dataSyncServiceProvider = Provider<DataSyncService>((ref) {
  return DataSyncService(
    paths: ref.watch(appPathsProvider),
    configStore: ref.watch(syncConfigStoreProvider),
    role: isMobilePlatform ? SyncRole.mobile : SyncRole.pc,
    log: (message) => debugPrint('[sync] $message'),
  );
});

final syncControllerProvider = NotifierProvider<SyncController, SyncStatus>(
  SyncController.new,
);

class SyncController extends Notifier<SyncStatus> {
  Timer? _periodic;
  Timer? _changeTimer;
  Timer? _initialTimer;
  StreamSubscription<LibraryEvent>? _sub;
  bool _started = false;

  @override
  SyncStatus build() {
    ref.onDispose(() {
      _periodic?.cancel();
      _changeTimer?.cancel();
      _initialTimer?.cancel();
      unawaited(_sub?.cancel());
      _sub = null;
    });
    return const SyncStatus();
  }

  bool _autoAllowed() {
    final cfg = ref.read(syncConfigStoreProvider).load();
    return cfg.enabled && cfg.autoSync && cfg.isConfigured;
  }

  /// 启动自动同步：启动后同步一次 + 每 90 秒 + 进度变化后 8 秒防抖。
  void startAuto() {
    if (_started) return;
    _started = true;
    if (!_autoAllowed()) return;
    _initialTimer?.cancel();
    _initialTimer = Timer(const Duration(seconds: 3), () {
      if (_autoAllowed()) {
        unawaited(syncNow(silent: true));
      }
    });
    _periodic?.cancel();
    _periodic = Timer.periodic(const Duration(seconds: 90), (_) {
      if (_autoAllowed()) unawaited(syncNow(silent: true));
    });
    try {
      final repo = ref.read(libraryRepositoryProvider);
      _sub?.cancel();
      _sub = repo.events.listen((event) {
        if (event.kind != 'progress') return;
        if (!_autoAllowed()) return;
        _changeTimer?.cancel();
        _changeTimer = Timer(const Duration(seconds: 8), () {
          if (_autoAllowed()) unawaited(syncNow(silent: true));
        });
      });
    } catch (_) {
      // 仓库尚未就绪时忽略，周期同步仍然生效。
    }
  }

  /// 保存同步配置后重新安排自动同步。
  void restartAuto() {
    _started = false;
    _periodic?.cancel();
    _periodic = null;
    _changeTimer?.cancel();
    _changeTimer = null;
    _initialTimer?.cancel();
    _initialTimer = null;
    unawaited(_sub?.cancel());
    _sub = null;
    startAuto();
  }

  Future<SyncResult?> syncNow({bool silent = false}) async {
    if (state.syncing) return null;
    final cfg = ref.read(syncConfigStoreProvider).load();
    if (!cfg.enabled) {
      const msg = 'S3 同步未启用';
      state = state.copyWith(syncing: false, error: msg);
      if (!silent) ref.read(toastProvider.notifier).show(msg);
      return null;
    }
    if (!cfg.isConfigured) {
      const msg = '尚未配置 S3 同步';
      state = state.copyWith(syncing: false, error: msg);
      if (!silent) ref.read(toastProvider.notifier).show(msg);
      return null;
    }
    state = state.copyWith(syncing: true, clearError: true);
    try {
      final result = await ref.read(dataSyncServiceProvider).syncNow();
      state = SyncStatus(
        syncing: false,
        lastSyncAt: DateTime.now(),
        lastResult: result,
      );
      if (result.progressMerged > 0 ||
          result.downloadedJson > 0 ||
          result.uploadedJson > 0) {
        try {
          await ref.read(libraryDataProvider.notifier).refresh();
        } catch (_) {}
      }
      if (!silent) {
        ref.read(toastProvider.notifier).show('同步完成：${result.summary}');
      }
      return result;
    } catch (e) {
      final msg = e.toString();
      state = state.copyWith(syncing: false, error: msg);
      if (!silent) ref.read(toastProvider.notifier).show('同步失败：$msg');
      return null;
    }
  }

  /// 仅测试连接（只读列前缀，不写入）。
  Future<String?> testConnection(SyncConfig config) async {
    if (!config.isConfigured) {
      return '请先填写 Endpoint、Bucket、Access Key 和 Secret Key';
    }
    final client = S3Client(config: config);
    try {
      await client.testConnection();
      return null;
    } catch (e) {
      return e.toString();
    } finally {
      client.close();
    }
  }
}
