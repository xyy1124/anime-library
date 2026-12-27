import '../data/models.dart';

/// 与旧版 `fmtTime` 一致：不足一小时 `m:ss`，否则 `h:mm:ss`。
String fmtTime(num? sec) {
  if (sec == null) return '';
  final value = sec.toDouble();
  if (value.isNaN || value.isInfinite) return '';
  final total = value.floor();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  String pad(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${pad(m)}:${pad(s)}' : '$m:${pad(s)}';
}

/// 单集观看状态文字（旧版 `statusText`）。
String episodeStatusText(Episode ep) {
  if (ep.finished) return '已看完 ✓';
  final pct = ep.percent;
  if (pct != null) {
    return '看到 ${fmtTime(ep.start)} / ${fmtTime(ep.duration)} · ${pct.round()}%';
  }
  if (ep.start > 0) return '看到 ${fmtTime(ep.start)}';
  return '';
}

/// 卡片进度百分比（0-100）。
double progressPercent(Show s) {
  final cur = s.current;
  final pct = cur?.percent;
  if (cur != null && pct != null) return pct.toDouble();
  final primary = s.primaryCount ?? 0;
  if (primary <= 0) return 0;
  return s.watchedCount / primary * 100;
}

/// 封面右上角进度徽章（旧版 `progressBadgeHtml` 的文字部分）。
String progressBadgeText(Show s) {
  final primary = s.primaryCount ?? 0;
  if (primary > 0 && s.finishedCount == primary) return '已看完';
  final cur = s.current;
  if (cur != null && cur.watched && cur.num != null) {
    final pct = cur.percent;
    return '看到第 ${cur.num} 集${pct != null ? ' · ${pct.round()}%' : ''}';
  }
  if (s.watchedCount > 0) return '已看 ${s.watchedCount} 集';
  return '';
}

/// 接着看卡片的副标题（旧版 `continueSubText`）。
String continueSubText(Show s) {
  final cur = s.current;
  if (cur == null) return '';
  final curName = cur.name.isNotEmpty ? cur.name : cur.file;
  final shortName = curName.length > 20 ? curName.substring(0, 20) : curName;
  final epLabel = cur.num != null ? '看到第 ${cur.num} 集' : '看到 $shortName';
  final pct = cur.percent;
  final start = cur.start;
  return '$epLabel${pct != null ? ' · ${pct.round()}%' : ''}${start > 0 ? ' · ${fmtTime(start)}' : ''}';
}

const Map<int, String> kBgmStateLabels = {
  1: '想看',
  2: '看过',
  3: '在看',
  4: '搁置',
  5: '抛弃',
};

/// 自动匹配可信阈值（与旧版 `CFG.matchAuto` 一致）：不低于它就不必再人工确认。
const double kMatchAutoThreshold = 0.75;

/// 是否需要提示「名字待确认」。历史 meta 里可能残留旧阈值（0.85）写下的
/// `needConfirm`；分数已达到自动匹配阈值、标题也对得上时不再打扰用户。
bool needsMatchConfirm(Show s) {
  if (!s.needConfirm) return false;
  final score = s.matchScore;
  return score == null || score < kMatchAutoThreshold;
}

/// Bangumi 收藏状态徽章文字（旧版 `bgmBadge`）。
String bgmBadgeText(Show s) {
  final status = s.bgmStatus;
  if (status != null && kBgmStateLabels.containsKey(status)) {
    return kBgmStateLabels[status]!;
  }
  if (needsMatchConfirm(s)) return '名字待确认';
  return '';
}

const Map<String, String> kScanModeLabels = {
  'quick': '快速检查',
  'smart': '智能增量',
  'deep': '深度重扫',
};

String scanModeLabel(Object? mode) => kScanModeLabels['$mode'] ?? '扫描';

const Map<int, String> kBatchStateLabels = {
  0: '取消收藏',
  1: '想看',
  2: '看过',
  3: '在看',
  4: '搁置',
  5: '抛弃',
};

String batchStateLabel(int type) => kBatchStateLabels[type] ?? '';

/// 扫描完成后的汇总提示（旧版 `pollScan` 文案）。
String scanSummaryToast({
  required Map<String, dynamic> summary,
  required bool failed,
}) {
  int n(String key) {
    final v = summary[key];
    return v is num ? v.toInt() : 0;
  }

  final mode = scanModeLabel(summary['mode']);
  final checked = n('checked');
  final changed = n('changed');
  final added = n('added');
  final removed = n('removed');
  final ms = n('ms');
  final unchanged = checked - changed - added;
  return '$mode${failed ? '部分完成' : '完成'}：$checked 部 · 未变化 ${unchanged < 0 ? 0 : unchanged}'
      ' · 新增 $added · 变化 $changed · 移除 $removed'
      ' · 用时 ${(ms / 1000).toStringAsFixed(1)} 秒'
      '${failed ? '（部分目录读取失败，已保留旧数据）' : ''}';
}

/// 读取子目录列表时忽略的目录（对应旧版 `/api/fslist` 过滤）。
bool isHiddenScanSubdir(String name) =>
    name.startsWith('.') || name == r'$RECYCLE.BIN';

String formatBytes(int bytes) {
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '$bytes B';
}
