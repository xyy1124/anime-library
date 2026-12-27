import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/platform.dart';
import 'app_paths_provider.dart';
import 'backend_providers.dart';
import 'batch_provider.dart';
import 'library_providers.dart';
import 'sync_providers.dart';
import 'toast_provider.dart';

/// 启动后的后台任务（对应旧版 server.js 启动块 + 页面脚本的定时器）：
/// - 无缓存库且有目录：立即扫描一次（快速检查）
/// - 有令牌：1.5 秒后拉取 Bangumi 收藏
/// - 有缓存库：5 秒后为拆分条目做匹配
/// - 打开 2.5 秒后「时间优先」同步 Bangumi 观看状态
/// - 1.2 秒后接回可能仍在运行的批量任务
void runStartupTasks(ProviderContainer container) {
  container.read(syncControllerProvider.notifier).startAuto();
  if (isMobilePlatform) {
    // 安卓端不执行本地扫描/Bangumi 自动任务，只走 S3 同步与内嵌播放。
    return;
  }
  final repo = container.read(libraryRepositoryProvider);
  final backend = container.read(backendProvider);
  final paths = container.read(appPathsProvider);
  final cfg = backend.settings.load();
  final offline = repo.offline;
  final hasLib = File(paths.libraryFile).existsSync();

  if (!hasLib && cfg.roots.isNotEmpty) {
    unawaited(() async {
      try {
        await backend.requestScan(const {'mode': 'quick'});
      } catch (e) {
        debugPrint('[startup] 首次扫描启动失败：$e');
      }
    }());
  }

  if (!offline && cfg.bangumiToken.isNotEmpty) {
    Timer(const Duration(milliseconds: 1500), () {
      unawaited(() async {
        try {
          final r = await backend.refreshBangumi();
          if (r.ok && r.body['ok'] == true) {
            await container.read(libraryDataProvider.notifier).refresh();
          }
        } catch (e) {
          debugPrint('[startup] 拉取 Bangumi 收藏失败：$e');
        }
      }());
    });
  }

  if (hasLib && !offline) {
    Timer(const Duration(milliseconds: 5000), () {
      try {
        backend.startMatchSplits(null);
      } catch (e) {
        debugPrint('[startup] 拆分条目匹配失败：$e');
      }
    });
    // 旧文库已有 Bangumi 元数据但缺每集标题：启动后空闲时自动补拉。
    Timer(const Duration(milliseconds: 7000), () {
      unawaited(() async {
        try {
          await backend.match.backfillEpisodeTitles();
        } catch (e) {
          debugPrint('[startup] 剧集标题补全失败：$e');
        }
      }());
    });
  }

  if (!offline && cfg.autoSync && cfg.bangumiToken.isNotEmpty) {
    Timer(const Duration(milliseconds: 2500), () {
      unawaited(() async {
        try {
          final res = await backend.autoSyncBangumi();
          final pushed = res.body['pushed'];
          if (res.ok && res.body['ok'] == true && pushed is num && pushed > 0) {
            container
                .read(toastProvider.notifier)
                .show('已按最新时间同步 $pushed 部番的 Bangumi 状态');
            await container.read(libraryDataProvider.notifier).refresh();
          }
        } catch (_) {}
      }());
    });
  }

  Timer(const Duration(milliseconds: 1200), () {
    unawaited(container.read(batchProvider.notifier).restore());
  });
}
