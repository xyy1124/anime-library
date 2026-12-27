import 'dart:io';

import '../json_store.dart';
import '../progress/progress.dart';

/// 内嵌播放器的进度读写：与 `mpv/anime_library_bridge.lua` 共用同一份
/// `<root>/data/progress.json`，条目格式为 `{d, p, t, done, plays}`。
class PlaybackProgressStore {
  PlaybackProgressStore({
    required this.paths,
    int Function()? nowSec,
  }) : _nowSec =
           nowSec ?? (() => DateTime.now().millisecondsSinceEpoch ~/ 1000);

  final ProgressPaths paths;
  final int Function() _nowSec;

  /// 续播位置：未看完、已看到 3 秒以后时返回 `p` 秒；否则返回 null（从头播放）。
  Duration? resumePositionFor(String file) {
    try {
      final ctx = loadProgressContext(paths);
      final pr = getProgress(file, ctx);
      if (pr.finished) return null;
      if (pr.start > 3) {
        return Duration(milliseconds: (pr.start * 1000).round());
      }
    } catch (_) {
      // 进度文件损坏或不可读时从头播放。
    }
    return null;
  }

  /// 记录一次进度（对齐 bridge.lua 的 `record(final)`）：
  /// - 读最新磁盘内容并合并，避免覆盖其它播放器写入的条目；
  /// - `done` 一旦为真保持为真，否则按 position/duration >= 0.9 计算；
  /// - 仅在 [finalize] 且 [countPlay] 为真时 `plays + 1`。
  Map<String, dynamic>? record({
    required String file,
    required num position,
    required num duration,
    bool finalize = false,
    bool countPlay = false,
  }) {
    if (file.isEmpty || duration <= 0) return null;
    final raw = readJsonFile(paths.progressFile, const <String, dynamic>{});
    final data = <String, dynamic>{};
    if (raw is Map) {
      for (final entry in raw.entries) {
        data['${entry.key}'] = entry.value;
      }
    }
    final existing = data[file];
    final item = existing is Map
        ? <String, dynamic>{
            for (final e in existing.entries) '${e.key}': e.value,
          }
        : <String, dynamic>{};
    final pos = _round3(position);
    final dur = _round3(duration);
    item['d'] = dur;
    item['p'] = pos;
    item['t'] = _nowSec();
    item['done'] = item['done'] == true || (dur > 0 && pos / dur >= 0.9);
    if (finalize && countPlay) {
      final prev = item['plays'];
      item['plays'] = (prev is num ? prev.toInt() : 0) + 1;
    }
    data[file] = item;
    try {
      Directory(paths.progressFile).parent.createSync(recursive: true);
      writeJsonFile(paths.progressFile, data);
    } catch (_) {
      // 写盘失败不影响正在进行的播放。
    }
    return item;
  }

  static num _round3(num value) => (value.toDouble() * 1000).round() / 1000;
}
