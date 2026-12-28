import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/platform.dart';
import '../core/sync_config.dart';
import '../core/webdav_connections.dart';
import '../services/media/media_source.dart';
import 'app_paths_provider.dart';

final webDavConfigStoreProvider = Provider<WebDavConfigStore>((ref) {
  return WebDavConfigStore(ref.watch(appPathsProvider).webDavFile);
});

final webDavConfigProvider =
    NotifierProvider<WebDavConfigNotifier, WebDavConfig>(
      WebDavConfigNotifier.new,
    );

class WebDavConfigNotifier extends Notifier<WebDavConfig> {
  @override
  WebDavConfig build() => ref.read(webDavConfigStoreProvider).load();

  void save(WebDavConfig config) {
    final normalized = config.copyWith(
      baseUrl: WebDavConfig.normalizeBaseUrl(config.baseUrl),
      virtualRoot: WebDavConfig.normalizeVirtualRoot(config.virtualRoot),
    );
    ref.read(webDavConfigStoreProvider).saveSync(normalized);
    state = normalized;
  }
}

final webDavConnectionsStoreProvider = Provider<WebDavConnectionsStore>((ref) {
  return WebDavConnectionsStore(ref.watch(appPathsProvider).webDavFile);
});

/// 已保存的多条 WebDAV 连接与当前生效连接；切换后立刻写回 webDavConfigProvider，
/// 播放解析（mediaSourceProvider）随之使用新连接。
final webDavConnectionsProvider =
    NotifierProvider<WebDavConnectionsNotifier, WebDavConnectionsState>(
      WebDavConnectionsNotifier.new,
    );

class WebDavConnectionsNotifier extends Notifier<WebDavConnectionsState> {
  WebDavConnectionsStore get _store => ref.read(webDavConnectionsStoreProvider);

  @override
  WebDavConnectionsState build() {
    final store = ref.read(webDavConnectionsStoreProvider);
    final loaded = store.load();
    // 旧版单地址配置在内存里迁移为一条连接后，顺手落盘为多连接格式。
    if (loaded.connections.isNotEmpty && !store.hasConnectionsFormat()) {
      store.save(loaded);
    }
    return loaded;
  }

  void _commit(WebDavConnectionsState next) {
    _store.save(next);
    final active = next.active;
    ref
        .read(webDavConfigProvider.notifier)
        .save(active?.toConfig() ?? const WebDavConfig());
    state = next;
  }

  void setActive(String id) {
    if (state.activeId == id) return;
    if (!state.connections.any((c) => c.id == id)) return;
    _commit(
      WebDavConnectionsState(connections: state.connections, activeId: id),
    );
  }

  /// 新增或更新一条连接；[makeActive] 为 true 或当前无生效连接时设为当前连接。
  void upsert(WebDavConnection connection, {bool makeActive = false}) {
    final exists = state.connections.any((c) => c.id == connection.id);
    final list = exists
        ? [
            for (final c in state.connections)
              c.id == connection.id ? connection : c,
          ]
        : [...state.connections, connection];
    final activeId =
        (makeActive ||
            state.activeId == null ||
            state.activeId == connection.id)
        ? connection.id
        : state.activeId;
    _commit(WebDavConnectionsState(connections: list, activeId: activeId));
  }

  void remove(String id) {
    final list = state.connections.where((c) => c.id != id).toList();
    var activeId = state.activeId;
    if (activeId == id) activeId = list.isEmpty ? null : list.first.id;
    _commit(WebDavConnectionsState(connections: list, activeId: activeId));
  }
}

/// 移动端是否启用手机版界面（测试可覆盖为 true 来验证手机布局）。
final mobileUiProvider = Provider<bool>((ref) => isMobilePlatform);

/// 播放目标解析：桌面端读取本地文件，Android 端通过 WebDAV 映射。
final mediaSourceProvider = Provider<MediaSource>((ref) {
  if (isMobilePlatform) {
    final config = ref.watch(webDavConfigProvider);
    return WebDavMediaSource(
      config: config,
      mappingFile: ref.watch(appPathsProvider).webDavMapFile,
    );
  }
  return const FileMediaSource();
});
