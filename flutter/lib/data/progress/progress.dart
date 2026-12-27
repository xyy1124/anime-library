import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../json_store.dart';
import '../models.dart';
import '../text/js.dart';

final class _FILETIME extends Struct {
  @Uint32()
  external int dwLowDateTime;
  @Uint32()
  external int dwHighDateTime;
}

final class _Win32FileAttributeData extends Struct {
  @Uint32()
  external int dwFileAttributes;
  external _FILETIME ftCreationTime;
  external _FILETIME ftLastAccessTime;
  external _FILETIME ftLastWriteTime;
  @Uint32()
  external int nFileSizeHigh;
  @Uint32()
  external int nFileSizeLow;
}

typedef _GetFileAttributesExNative =
    Int32 Function(Pointer<Utf16>, Int32, Pointer<Void>);
typedef _GetFileAttributesExDart =
    int Function(Pointer<Utf16>, int, Pointer<Void>);

_GetFileAttributesExDart? _getFileAttributesEx;
bool _loadedKernel32 = false;

/// 文件修改时间（毫秒，保留 100ns 级小数），与 Node `statSync().mtimeMs` 一致。
num fileMtimeMs(String path) {
  if (!_loadedKernel32) {
    _loadedKernel32 = true;
    try {
      final lib = DynamicLibrary.open('kernel32.dll');
      _getFileAttributesEx = lib.lookupFunction<
        _GetFileAttributesExNative,
        _GetFileAttributesExDart
      >('GetFileAttributesExW');
    } catch (_) {}
  }
  final fn = _getFileAttributesEx;
  if (fn != null) {
    final name = path.toNativeUtf16();
    final buf = calloc<_Win32FileAttributeData>();
    try {
      if (fn(name, 0, buf.cast()) != 0) {
        final ft = buf.ref.ftLastWriteTime;
        final ticks =
            (ft.dwHighDateTime << 32) | (ft.dwLowDateTime & 0xffffffff);
        return jsNumber((ticks - 116444736000000000) / 10000);
      }
    } finally {
      calloc.free(name);
      calloc.free(buf);
    }
  }
  try {
    return File(path).statSync().modified.millisecondsSinceEpoch;
  } catch (_) {
    return 0;
  }
}

/// 进度相关文件路径（由设置解析得到，对应 config.js load() 里的字段）。
class ProgressPaths {
  const ProgressPaths({
    required this.legacyProgressFile,
    required this.progressFile,
    required this.legacyDurations,
    required this.durations,
    required this.watchHistory,
    required this.watchLater,
  });

  final String legacyProgressFile;
  final String progressFile;
  final String legacyDurations;
  final String durations;
  final String watchHistory;
  final String watchLater;
}

/// 多源进度的快照。对应 server.js `PROG_CTX`。
class ProgressContext {
  ProgressContext({
    required this.tracker,
    required this.durations,
    required this.history,
    required this.wlSet,
    required this.watchLaterDir,
  });

  final Map<String, dynamic> tracker;
  final Map<String, dynamic> durations;

  /// watch_history.jsonl 聚合：规范化路径 → `{count, last}`。
  final Map<String, dynamic> history;
  final Set<String> wlSet;
  final String watchLaterDir;
}

typedef ProgressResult = ({
  num start,
  num duration,
  num? percent,
  bool watched,
  bool finished,
  num? at,
  int plays,
  String? source,
});

/// JS `Number(x)`。
double jsToNumber(Object? v) {
  if (v == null) return 0;
  if (v is num) return v.toDouble();
  if (v is bool) return v ? 1 : 0;
  if (v is String) {
    final s = v.trim();
    if (s.isEmpty) return 0;
    return double.tryParse(s) ?? double.nan;
  }
  return double.nan;
}

double _numOrZero(Object? v) {
  if (!jtruthy(v)) return 0;
  return jsToNumber(v);
}

num _clampPercent(double value) {
  final v = value.isNaN ? 0.0 : value.clamp(0.0, 100.0).toDouble();
  return jsNumber(v);
}

/// 读取多源进度：tracker（progress.json 覆盖 legacy）→ 时长 → watch_history → watch_later 清单。
/// 对应 server.js `loadProgressCtx`。
ProgressContext loadProgressContext(ProgressPaths paths) {
  final legacy = readJsonFile(paths.legacyProgressFile, <String, dynamic>{});
  final tracker = <String, dynamic>{
    if (legacy is Map)
      for (final e in legacy.entries) '${e.key}': e.value,
  };
  final progressFile = readJsonFile(paths.progressFile, <String, dynamic>{});
  if (progressFile is Map) {
    for (final entry in progressFile.entries) {
      final file = '${entry.key}';
      final progress = entry.value;
      final existing = tracker[file];
      final pt = progress is Map ? _numOrZero(progress['t']) : 0.0;
      final et = existing is Map ? _numOrZero(existing['t']) : 0.0;
      if (!jtruthy(existing) || pt >= et) tracker[file] = progress;
    }
  }

  final legDur = readJsonFile(paths.legacyDurations, <String, dynamic>{});
  final durFile = readJsonFile(paths.durations, <String, dynamic>{});
  final durations = <String, dynamic>{
    if (legDur is Map)
      for (final e in legDur.entries) '${e.key}': e.value,
    if (durFile is Map)
      for (final e in durFile.entries) '${e.key}': e.value,
  };

  final history = <String, dynamic>{};
  try {
    final raw = File(paths.watchHistory).readAsStringSync();
    for (final line in raw.split('\n')) {
      if (line.trim().isEmpty) continue;
      try {
        final j = jsonDecode(line);
        if (j is! Map) continue;
        Object? f = j['filename'];
        if (!jtruthy(f)) f = j['path'];
        if (!jtruthy(f)) f = j['media_title'];
        if (f is! String || f.isEmpty) continue;
        final key = p.windows.normalize(f.replaceFirst(RegExp(r'^file://'), ''));
        final existing = history[key];
        final Map<String, dynamic> h;
        if (existing is Map) {
          h = existing.cast<String, dynamic>();
        } else {
          h = <String, dynamic>{'count': 0, 'last': 0};
          history[key] = h;
        }
        h['count'] = (h['count'] as num).toInt() + 1;
        Object? t = j['start_time'];
        if (!jtruthy(t)) t = j['playback_start'];
        if (!jtruthy(t)) t = j['time'];
        if (!jtruthy(t)) t = 0;
        if (t is num && t > (h['last'] as num)) h['last'] = t;
      } catch (_) {}
    }
  } catch (_) {}

  final wlSet = <String>{};
  try {
    for (final f in Directory(paths.watchLater).listSync()) {
      wlSet.add(p.windows.basename(f.path));
    }
  } catch (_) {}

  return ProgressContext(
    tracker: tracker,
    durations: durations,
    history: history,
    wlSet: wlSet,
    watchLaterDir: paths.watchLater,
  );
}

/// 单集进度：tracker → watch_later → watch_history 兜底。对应 server.js `getProgress`。
ProgressResult getProgress(String videoPath, ProgressContext ctx) {
  num start = 0;
  num duration = 0;
  num? percent;
  var watched = false;
  var finished = false;
  num? at;
  var plays = 0;
  String? source;

  final t = ctx.tracker[videoPath];
  if (t is Map && t['d'] is num && (t['d'] as num) > 0) {
    final d = (t['d'] as num).toDouble();
    duration = jsNumber(d);
    final pv = t['p'];
    final startNum = jtruthy(pv) ? jsToNumber(pv) : 0.0;
    start = jsNumber(startNum);
    percent = _clampPercent((startNum / d) * 100);
    finished = jtruthy(t['done']) || startNum / d >= 0.92;
    watched = finished || startNum > 1;
    final tv = t['t'];
    at = jtruthy(tv) && tv is num ? jsNumber(tv.toDouble() * 1000) : null;
    plays = t['plays'] is num ? (t['plays'] as num).toInt() : 0;
    source = 'tracker';
  } else {
    final h = md5Upper(videoPath);
    if (ctx.wlSet.contains(h)) {
      try {
        final wlFile = p.windows.join(ctx.watchLaterDir, h);
        final c = File(wlFile).readAsStringSync();
        if (!c.startsWith('# redirect')) {
          final m = RegExp(r'start\s*=\s*([\d.]+)').firstMatch(c);
          if (m != null) {
            final startVal = double.parse(m.group(1)!);
            start = jsNumber(startVal);
            watched = startVal > 1;
            at = fileMtimeMs(wlFile);
            source = 'watch_later';
          }
        }
      } catch (_) {}
    }
    final d = ctx.durations[videoPath];
    if (d is num && d > 0) duration = jsNumber(d.toDouble());
    if (duration > 0) {
      percent = _clampPercent((start.toDouble() / duration.toDouble()) * 100);
      finished = start.toDouble() / duration.toDouble() >= 0.92;
    }
  }

  final wh = ctx.history[videoPath];
  if (wh is Map) {
    final count = wh['count'] is num ? (wh['count'] as num).toInt() : 0;
    if (count > plays) plays = count;
    if (!watched) {
      watched = true;
      if (source == null || source.isEmpty) source = 'history';
    }
    final last = wh['last'];
    if (!jtruthy(at) && jtruthy(last) && last is num) {
      at = jsNumber(last.toDouble() * 1000);
    }
  }

  return (
    start: start,
    duration: duration,
    percent: percent,
    watched: watched,
    finished: finished,
    at: at,
    plays: plays,
    source: source,
  );
}

/// 把进度写回单集字段（对应 `Object.assign(ep, getProgress(...))`）。
void applyProgress(Episode ep, ProgressResult r) {
  ep.start = r.start;
  ep.duration = r.duration;
  ep.percent = r.percent;
  ep.watched = r.watched;
  ep.finished = r.finished;
  ep.at = r.at;
  ep.plays = r.plays;
  ep.source = r.source;
}
