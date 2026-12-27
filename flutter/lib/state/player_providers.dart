import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/ui_prefs.dart';
import '../data/models.dart';
import '../data/player/danmaku_prefetch.dart';
import '../data/player/external_mpv_service.dart';
import '../data/player/mpv_pipe.dart';
import 'app_paths_provider.dart';
import 'embedded_player_provider.dart';
import 'library_providers.dart';
import 'media_source_provider.dart';
import 'toast_provider.dart';
import 'ui_prefs_provider.dart';

class PlayerStatus {
  const PlayerStatus({
    this.connected = false,
    this.path,
    this.paused,
    this.position = 0,
    this.duration = 0,
    this.title = '',
  });

  final bool connected;
  final String? path;
  final bool? paused;
  final num position;
  final num duration;
  final String title;

  factory PlayerStatus.fromMap(Map<String, dynamic> raw) {
    if (raw['connected'] != true) return const PlayerStatus();
    return PlayerStatus(
      connected: true,
      path: raw['path'] is String ? raw['path'] as String : null,
      paused: raw['paused'] == true,
      position: raw['position'] is num ? raw['position'] as num : 0,
      duration: raw['duration'] is num ? raw['duration'] as num : 0,
      title: raw['title'] is String ? raw['title'] as String : '',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PlayerStatus &&
      other.connected == connected &&
      other.path == path &&
      other.paused == paused &&
      other.position == position &&
      other.duration == duration &&
      other.title == title;

  @override
  int get hashCode =>
      Object.hash(connected, path, paused, position, duration, title);
}

/// 外接 mpv-lazy 播放服务（IPC 命名的管道 + 窗口恢复均由 Dart/FFI 实现）。
final externalMpvServiceProvider = Provider<ExternalMpvService>((ref) {
  final settings = ref.watch(settingsServiceProvider);
  final root = ref.watch(appPathsProvider).root;
  return ExternalMpvService(
    root: root,
    getConfig: () {
      final cfg = settings.load();
      return PlayerConfig(
        mpv: cfg.mpv,
        reusePlayer: cfg.reusePlayer,
        autoNext: cfg.autoNext,
      );
    },
  );
});

/// 详情页弹幕预取器（进程内单例，保证同一集并发打开只预取一次）。
final danmakuPrefetcherProvider = Provider<DanmakuPrefetcher>((ref) {
  return DanmakuPrefetcher();
});

final playerStatusProvider =
    NotifierProvider<PlayerStatusNotifier, PlayerStatus>(
      PlayerStatusNotifier.new,
    );

String errorMessage(Object error) {
  if (error is ExternalMpvException) return error.message;
  if (error is MpvPipeException) return error.message;
  final s = error.toString();
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}

class PlayerStatusNotifier extends Notifier<PlayerStatus> {
  bool _polling = false;

  @override
  PlayerStatus build() => const PlayerStatus();

  Future<void> poll() async {
    if (_polling || !ref.mounted) return;
    _polling = true;
    try {
      final raw = await ref.read(externalMpvServiceProvider).status();
      if (!ref.mounted) return;
      final next = PlayerStatus.fromMap(raw);
      if (next != state) state = next;
    } catch (_) {
      if (ref.mounted) state = const PlayerStatus();
    } finally {
      _polling = false;
    }
  }

  Future<void> control(String action) async {
    try {
      await ref.read(externalMpvServiceProvider).control(action);
    } catch (e) {
      if (ref.mounted) {
        ref.read(toastProvider.notifier).show('操作失败：${errorMessage(e)}');
      }
    }
    await poll();
  }
}

/// 播放某一集（对应旧版 `/api/play` + `play()`）：校验文件、按设置生成连播队列、唤起 mpv。
Future<bool> playEpisodeFile(
  WidgetRef ref,
  String file,
  List<Show> shows,
) async {
  final toast = ref.read(toastProvider.notifier);
  final source = ref.read(mediaSourceProvider);
  if (!source.canOpen(file)) {
    toast.show(source.missingReason(file) ?? '文件不存在：$file');
    return false;
  }
  if (ref.read(uiPrefsProvider).playerMode == PlayerMode.embedded) {
    toast.show('正在打开内嵌播放器…');
    final controller = ref.read(embeddedPlayerProvider.notifier);
    final ok = await controller.openFile(file: file, shows: shows);
    if (!ok) {
      final error = ref.read(embeddedPlayerProvider).error;
      if (ref.context.mounted) {
        toast.show('打开失败：${error ?? '无法播放该文件'}');
      }
      return false;
    }
    if (ref.context.mounted) {
      toast.show('已用内嵌播放器打开 · 进度自动保存');
      try {
        GoRouter.of(ref.context).push('/player');
      } catch (_) {
        // 没有路由上下文（例如纯单元测试）时只开始后台播放。
      }
    }
    return true;
  }
  final cfg = ref.read(settingsServiceProvider).load();
  final episodes = cfg.autoNext ? danmakuPlaylist(shows, file) : <String>[file];
  toast.show('正在用 mpv 打开…');
  try {
    final r = await ref
        .read(externalMpvServiceProvider)
        .play(file, episodes: episodes);
    if (!ref.context.mounted) return true;
    final warning = r['warning'];
    if (warning is String && warning.isNotEmpty) {
      toast.show(warning);
    } else {
      final reused = r['reused'] == true;
      final queued = r['queued'] is num ? (r['queued'] as num).toInt() : 1;
      final tail = queued > 1 ? ' · 已排好后续 ${queued - 1} 集' : '';
      toast.show('${reused ? '已切换到 MPV' : '已用 MPV 打开'}$tail · 进度自动保存');
    }
    unawaited(ref.read(playerStatusProvider.notifier).poll());
    return true;
  } catch (e) {
    if (ref.context.mounted) toast.show('打开失败：${errorMessage(e)}');
    return false;
  }
}
