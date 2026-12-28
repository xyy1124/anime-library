import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../json_store.dart';
import '../models.dart';

/// 单集播放路径：优先 `ep.path`，否则 `show.dir + ep.file`。
String episodePath(Show show, Episode ep) =>
    ep.path.isNotEmpty ? ep.path : p.windows.join(show.dir, ep.file);

/// 弹幕搜索使用的番名：优先 Bangumi 标题，其次显示标题，最后原目录名。
String danmakuShowTitle(Show show) {
  final bgm = (show.bgmTitle ?? '').trim();
  if (bgm.isNotEmpty) return bgm;
  final display = (show.displayTitle ?? '').trim();
  if (display.isNotEmpty) return display;
  return show.title;
}

/// 弹幕匹配使用的剧集标题：Bangumi 分集标题 > 文件名名称 > 文件名。
String danmakuEpisodeTitle(Episode ep) {
  final bgmTitle = (ep.bangumiTitle ?? '').trim();
  if (bgmTitle.isNotEmpty) return bgmTitle;
  final name = ep.name.trim();
  if (name.isNotEmpty) return name;
  return ep.file.trim();
}

/// 同一版本（字幕组 + 季 + 片源）的正片列表。对应 `mpv/danmaku.js` 的 `sameRelease`。
List<Episode> sameReleaseEpisodes(Show show, Episode ep) => [
  for (final e in show.episodes)
    if (e.kind == 'main' &&
        (e.src ?? '') == (ep.src ?? '') &&
        e.season == ep.season &&
        (e.ver ?? '') == (ep.ver ?? ''))
      e,
];

/// 详情页预取弹幕时要处理的那一集（未看完的当前集；看完则取同版本下一集）。
/// 对应 `mpv/danmaku.js` 的 `target(show)`。
Episode? danmakuTarget(Show? show) {
  if (show == null) return null;
  Episode? first;
  for (final e in show.episodes) {
    if (e.kind == 'main') {
      first = e;
      break;
    }
  }
  final current = show.current;
  if (first == null || current == null) return first;
  if (current.kind != 'main') return null;
  if (!current.finished) return current;
  final list = sameReleaseEpisodes(show, current);
  final curPath = episodePath(show, current);
  final pos = list.indexWhere((e) => episodePath(show, e) == curPath);
  if (pos < 0) return null;
  for (final e in list.skip(pos + 1)) {
    final curNum = current.num;
    final eNum = e.num;
    if (!e.finished && (curNum == null || eNum == null || eNum > curNum)) {
      return e;
    }
  }
  return null;
}

/// 从某集开始的连播队列（同版本正片后续集）。对应 `mpv/danmaku.js` 的 `playlist(shows, file)`。
List<String> danmakuPlaylist(List<Show> shows, String file) {
  final key = p.windows.normalize(file).toLowerCase();
  for (final show in shows) {
    Episode? ep;
    for (final e in show.episodes) {
      if (episodePath(show, e).toLowerCase() == key) {
        ep = e;
        break;
      }
    }
    if (ep == null) continue;
    if (ep.kind != 'main') break;
    final list = sameReleaseEpisodes(show, ep);
    final epPath = episodePath(show, ep);
    var pos = list.indexWhere((e) => identical(e, ep));
    if (pos < 0) {
      pos = list.indexWhere((e) => episodePath(show, e) == epPath);
    }
    final out = <String>[file];
    for (final e in list.skip(pos + 1)) {
      final path = episodePath(show, e);
      if (!out.contains(path)) out.add(path);
    }
    return out;
  }
  return [file];
}

/// 弹幕预取任务句柄（默认由 `Process.start` 实现；测试可注入假实现）。
abstract class DanmakuJobHandle {
  Future<void> get exited;
  void kill();
}

class DanmakuJobSpec {
  DanmakuJobSpec({
    required this.exe,
    required this.args,
    required this.cwd,
    required this.environment,
    required this.timeout,
  });

  final String exe;
  final List<String> args;
  final String cwd;
  final Map<String, String> environment;
  final Duration timeout;
}

typedef DanmakuJobSpawn = Future<DanmakuJobHandle> Function(
  DanmakuJobSpec spec,
);

class _ProcessJobHandle implements DanmakuJobHandle {
  _ProcessJobHandle(this._process);

  final Process _process;

  @override
  Future<void> get exited => _process.exitCode.then((_) {});

  @override
  void kill() {
    try {
      _process.kill();
    } catch (_) {}
  }
}

Future<DanmakuJobHandle> _defaultSpawn(DanmakuJobSpec spec) async {
  final process = await Process.start(
    spec.exe,
    spec.args,
    workingDirectory: spec.cwd,
    environment: {...Platform.environment, ...spec.environment},
    runInShell: false,
  );
  // 子进程不输出终端日志，但仍把管道读空避免缓冲写满阻塞。
  unawaited(process.stdout.drain<void>().catchError((_) {}));
  unawaited(process.stderr.drain<void>().catchError((_) {}));
  return _ProcessJobHandle(process);
}

String _randomHex(int bytes) {
  final rnd = Random.secure();
  final sb = StringBuffer();
  for (var i = 0; i < bytes; i++) {
    sb.write(rnd.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

Object? _readJsonSafe(String file, Object? fallback) {
  try {
    return readJsonFile(file, fallback);
  } catch (_) {
    return fallback;
  }
}

void _writeJsonSafe(String file, Object value) {
  try {
    writeJsonFile(file, value);
  } catch (_) {}
}

void _removeFile(String file) {
  try {
    File(file).deleteSync();
  } catch (_) {}
}

final RegExp _jobFileRe = RegExp(
  r'^library-[a-f0-9]{64}\.json(?:\.[a-f0-9]{24}|\.tmp-\d+)?$',
);

/// 弹幕预取：按旧版 `mpv/danmaku.js` 的缓存协议调用 mpv-lazy 的 uosc_danmaku 插件，
/// 只对缓存库里的条目工作、只预取一集，不改动播放器自身的匹配/下载规则。
class DanmakuPrefetcher {
  DanmakuPrefetcher({DanmakuJobSpawn? spawn, int Function()? nowSec})
    : _spawn = spawn ?? _defaultSpawn,
      _nowSec = nowSec ?? (() => DateTime.now().millisecondsSinceEpoch ~/ 1000);

  final DanmakuJobSpawn _spawn;
  final int Function() _nowSec;
  final Map<String, Future<Map<String, dynamic>>> _active = {};
  final Set<String> _cleaned = {};

  void _cleanOldJobs(String dir) {
    if (_cleaned.contains(dir)) return;
    _cleaned.add(dir);
    List<FileSystemEntity> entries;
    try {
      entries = Directory(dir).listSync();
    } catch (_) {
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final e in entries) {
      final name = p.windows.basename(e.path);
      if (!_jobFileRe.hasMatch(name)) continue;
      try {
        if (now - File(e.path).lastModifiedSync().millisecondsSinceEpoch >
            1200000) {
          _removeFile(e.path);
        }
      } catch (_) {}
    }
  }

  Future<Map<String, dynamic>> prefetch({
    required bool danmakuPrefetch,
    required String mpv,
    required bool offline,
    required Show show,
  }) async {
    if (offline ||
        !danmakuPrefetch ||
        mpv.isEmpty ||
        !RegExp(
          r'^mpv\.(exe|com)$',
          caseSensitive: false,
        ).hasMatch(p.windows.basename(mpv))) {
      return {'state': 'skip'};
    }
    final ep = danmakuTarget(show);
    if (ep == null || ep.file.isEmpty || !p.windows.isAbsolute(show.dir)) {
      return {'state': 'skip'};
    }
    final video = episodePath(show, ep);
    final home = p.windows.join(p.windows.dirname(mpv), 'portable_config');
    final plugin = p.windows.join(home, 'scripts', 'uosc_danmaku');
    if (!File(p.windows.join(plugin, 'modules', 'library.lua')).existsSync()) {
      return {'state': 'skip'};
    }
    final dir = p.windows.join(home, 'script-data', 'uosc_danmaku_cache');
    final normalized = video
        .replaceAll('\\', '/')
        .replaceAllMapped(RegExp('[A-Z]'), (m) => m.group(0)!.toLowerCase());
    final key = sha256.convert(utf8.encode(normalized)).toString();
    final file = p.windows.join(dir, 'library-$key.json');
    final pendingJob = _active[file];
    if (pendingJob != null) return pendingJob;
    if (_active.length >= 2) return {'state': 'skip'};
    try {
      Directory(dir).createSync(recursive: true);
    } catch (_) {
      return {'state': 'skip'};
    }
    _cleanOldJobs(dir);
    final prevRaw = _readJsonSafe(file, const <String, dynamic>{});
    final prev = prevRaw is Map ? prevRaw : const <String, dynamic>{};
    Map<String, dynamic> report(String state) => {
      'state': state,
      'num': ep.num,
    };
    final now = _nowSec();
    final created = prev['created'] is num
        ? (prev['created'] as num).toInt()
        : 0;
    final hasPrevCreated = prev['created'] is num;
    final age = hasPrevCreated ? now - created : -1;
    final prevId = prev['id'];
    if (age >= 0 &&
        age < 1200 &&
        prev['state'] == 'ready' &&
        prevId is int &&
        File(p.windows.join(dir, '$prevId.json')).existsSync()) {
      return report('ready');
    }
    if (age >= 0 && age < 60 && prev['state'] == 'miss') {
      return report('miss');
    }
    final token = _randomHex(12);
    final job = <String, dynamic>{
      'state': 'pending',
      'created': now,
      'path': video,
      'token': token,
    };
    final resultFile = '$file.$token';
    _writeJsonSafe(file, job);
    Timer? heartbeat;
    Timer? timeoutTimer;
    final task = Completer<Map<String, dynamic>>();
    var finished = false;

    void finish() {
      if (finished) return;
      finished = true;
      heartbeat?.cancel();
      timeoutTimer?.cancel();
      var state = 'skip';
      try {
        final cur = _readJsonSafe(file, const <String, dynamic>{});
        if (cur is Map && cur['token'] == token) {
          final answerRaw = _readJsonSafe(
            resultFile,
            const <String, dynamic>{},
          );
          final answer = answerRaw is Map
              ? answerRaw
              : const <String, dynamic>{};
          final answerState = answerRaw is Map ? answer['state'] : null;
          if (answerState == 'ready' ||
              answerState == 'miss' ||
              answerState == 'matched') {
            File(resultFile).renameSync(file);
            state = answerState as String;
          } else {
            _removeFile(file);
          }
        }
      } catch (_) {
        _removeFile(file);
      }
      _removeFile(resultFile);
      if (!task.isCompleted) task.complete(report(state));
    }

    final future = task.future.whenComplete(() {
      _active.remove(file);
    });
    // 与旧版一致：在首次 await 之前就登记，重复打开同一集只会启动一次预取。
    _active[file] = future;

    final args = [
      '--config-dir=$home',
      '--idle=yes',
      '--force-window=no',
      '--terminal=no',
      '--load-scripts=no',
      '--scripts-clr',
      '--osc=no',
      '--ytdl=no',
      '--input-ipc-server=',
      '--vo=null',
      '--ao=null',
      '--save-position-on-quit=no',
      '--save-watch-history=no',
      '--script=$plugin',
    ];
    unawaited(() async {
      try {
        final started = await _spawn(
          DanmakuJobSpec(
            exe: mpv,
            args: args,
            cwd: p.windows.dirname(mpv),
            environment: {'ANIME_LIBRARY_DANMAKU_JOB': key},
            timeout: const Duration(milliseconds: 34000),
          ),
        );
        if (finished) {
          try {
            started.kill();
          } catch (_) {}
          return;
        }
        unawaited(
          started.exited.then((_) => finish(), onError: (_) => finish()),
        );
        timeoutTimer = Timer(const Duration(milliseconds: 34000), () {
          try {
            started.kill();
          } catch (_) {}
          finish();
        });
        heartbeat = Timer.periodic(const Duration(milliseconds: 1200), (_) {
          try {
            final cur = _readJsonSafe(file, const <String, dynamic>{});
            if (cur is Map && cur['token'] == token) {
              _writeJsonSafe(file, {...job, 'tick': _nowSec()});
            }
          } catch (_) {}
        });
      } catch (_) {
        finish();
      }
    }());
    return future;
  }
}
