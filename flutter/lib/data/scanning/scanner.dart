import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../json_store.dart';
import '../matching/episode_rules.dart';
import '../models.dart';
import '../progress/progress.dart';
import '../text/collation.dart';
import '../text/js.dart';

const List<String> defaultVideoExts = [
  '.mkv',
  '.mp4',
  '.avi',
  '.ts',
  '.m2ts',
  '.webm',
  '.mov',
  '.flv',
  '.rmvb',
  '.wmv',
  '.m4v',
];

class ScanException implements Exception {
  ScanException(this.message);

  final String message;

  @override
  String toString() => message;
}

class RootConfig {
  RootConfig({
    required this.id,
    required this.name,
    required this.path,
    this.tag = '正剧',
  });

  final String id;
  final String name;
  final String path;
  final String tag;
}

/// 目录项（对应 readScanDir 的返回元素；size/mtimeMs 与旧版一致恒为 0）。
class ScanDirEntry {
  ScanDirEntry({
    required this.name,
    required this.directory,
    this.size = 0,
    this.mtimeMs = 0,
  });

  final String name;
  final bool directory;
  final int size;
  final num mtimeMs;
}

/// 目录读取器：默认读取本地文件系统；手机端 WebDAV 扫描注入远程实现。
typedef ScanDirLister = Future<List<ScanDirEntry>> Function(String dir);

/// 扫描任务状态（对应 server.js `SCAN`）。
class ScanState {
  bool running = false;
  int done = 0;
  int total = 0;
  String current = '';
  int lastDone = 0;
  String mode = 'quick';
  List<String> targets = [];
  int startedAt = 0;
  Map<String, dynamic>? summary;
  String? error;
}

/// Node `path.resolve(dir).toLowerCase()` 的近似（输入均为绝对路径）。
String dirKey(String dir) => p.windows.absolute(dir).toLowerCase();

bool withinDir(String dir, String base) {
  final d = dirKey(dir);
  final b = dirKey(base);
  return d == b || d.startsWith('$b${p.windows.separator}');
}

typedef ScanOptions = ({String mode, List<RootConfig> roots, List<String> dirs});

/// 扫描器：串行目录读取队列 + quick/smart/deep 三种模式 + writeLib 局部合并。
/// 对应 server.js 的扫描部分（readScanDir / findVideos / scanOptions / writeLib /
/// fileSignature / validScan / cacheFresh / scanDirectory / scanWholeRoot / scanLibrary / buildShow）。
class LibraryScanner {
  LibraryScanner({
    required this.roots,
    required this.libFile,
    required this.progressPaths,
    this.videoExts = defaultVideoExts,
    this.maxDepth = 3,
    this.verifyMs = 7 * 24 * 3600 * 1000,
    this.groupCn = const {},
    this.aiClassifyCached,
    this.log,
    this.onFinished,
    this.listDir,
    int Function()? clock,
  }) : _clock = clock ?? _defaultNow;

  final List<RootConfig> roots;
  final String libFile;
  final ProgressPaths progressPaths;
  final List<String> videoExts;
  final int maxDepth;
  final int verifyMs;
  final Map<String, String> groupCn;
  final String? Function(String name, String dir)? aiClassifyCached;
  final void Function(String message)? log;
  final void Function(Map<String, dynamic> summary, String? error)? onFinished;
  final ScanDirLister? listDir;
  final int Function() _clock;

  final ScanState state = ScanState();

  Future<void> _listingTail = Future<void>.value();

  static int _defaultNow() => DateTime.now().millisecondsSinceEpoch;

  int _now() => _clock();

  bool isVideo(String name) => videoExts.contains(extLower(name));

  bool _scanSubdir(ScanDirEntry i) =>
      i.directory && !i.name.startsWith('.') && i.name != r'$RECYCLE.BIN';

  void _log(String msg) => log?.call(msg);

  /// 串行读取目录（任何时候都不并发访问挂载目录）。对应 server.js `readScanDir`。
  Future<List<ScanDirEntry>> readScanDir(String dir) {
    Future<List<ScanDirEntry>> run() async {
      final custom = listDir;
      if (custom != null) {
        final items = await custom(dir);
        final out = [
          for (final i in items)
            ScanDirEntry(
              name: i.name,
              directory: i.directory,
              size: i.size,
              mtimeMs: i.mtimeMs,
            ),
        ];
        out.sort((a, b) => a.name.compareTo(b.name));
        return out;
      }
      final entities = await Directory(dir).list(followLinks: false).toList();
      final out = <ScanDirEntry>[];
      for (final e in entities) {
        out.add(
          ScanDirEntry(
            name: p.windows.basename(e.path),
            directory: e is Directory,
            size: 0,
            mtimeMs: 0,
          ),
        );
      }
      out.sort((a, b) => a.name.compareTo(b.name));
      return out;
    }

    final next = _listingTail.then(
      (_) => run(),
      onError: (Object _, StackTrace _) => run(),
    );
    _listingTail = next.then((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  /// 递归查找视频文件。对应 server.js `findVideos`。
  Future<List<String>> findVideos(
    String dir,
    int depth,
    List<ScanDirEntry>? listed,
    List<ScanPathRef>? records,
  ) async {
    final out = <String>[];
    if (records != null) {
      final items = listed ?? await readScanDir(dir);
      for (final it in items) {
        if (!it.directory && isVideo(it.name)) {
          final file = p.windows.join(dir, it.name);
          out.add(file);
          records.add(ScanPathRef(path: file, size: it.size));
        }
      }
      if (depth > 0) {
        for (final it in items) {
          if (_scanSubdir(it)) {
            out.addAll(
              await findVideos(
                p.windows.join(dir, it.name),
                depth - 1,
                null,
                records,
              ),
            );
          }
        }
      }
      return out;
    }
    List<ScanDirEntry> items;
    try {
      items = await readScanDir(dir);
    } catch (_) {
      return out;
    }
    for (final it in items) {
      if (!it.directory && isVideo(it.name)) {
        out.add(p.windows.join(dir, it.name));
      }
    }
    if (depth > 0) {
      for (final it in items) {
        if (_scanSubdir(it)) {
          out.addAll(
            await findVideos(p.windows.join(dir, it.name), depth - 1, null, null),
          );
        }
      }
    }
    return out;
  }

  RootConfig? scanRootFor(String dir) {
    if (!p.windows.isAbsolute(dir) || dir.contains('\u0000')) return null;
    for (final r in roots) {
      if (withinDir(dir, r.path)) return r;
    }
    return null;
  }

  /// 解析并校验扫描参数。对应 server.js `scanOptions`。
  ScanOptions scanOptions({Object? mode, Object? roots, Object? dirs}) {
    final m = mode ?? 'quick';
    if (m is! String || !const ['quick', 'smart', 'deep'].contains(m)) {
      throw ScanException('未知扫描模式');
    }
    if (roots != null &&
        (roots is! List || roots.any((v) => v is! String))) {
      throw ScanException('roots 必须是字符串数组');
    }
    if (dirs != null && (dirs is! List || dirs.any((v) => v is! String))) {
      throw ScanException('dirs 必须是字符串数组');
    }
    final all = roots == null && dirs == null;
    final List<RootConfig> selectedRoots;
    if (all) {
      selectedRoots = [...this.roots];
    } else {
      final rootsRaw = roots == null ? const <dynamic>[] : roots as List;
      final names = <String>{for (final n in rootsRaw) n as String};
      selectedRoots = [];
      for (final name in names) {
        RootConfig? found;
        for (final r in this.roots) {
          if (r.name == name) {
            found = r;
            break;
          }
        }
        if (found == null) throw ScanException('未知根目录：$name');
        selectedRoots.add(found);
      }
    }
    final dirMap = <String, String>{};
    final dirsRaw = dirs == null ? const <dynamic>[] : dirs as List;
    for (final raw in dirsRaw) {
      final dir = raw as String;
      if (scanRootFor(dir) == null) {
        throw ScanException('目录不在允许的根目录内：$dir');
      }
      dirMap[dirKey(dir)] = p.windows.absolute(dir);
    }
    final selectedDirs = dirMap.values
        .where((dir) => !selectedRoots.any((r) => withinDir(dir, r.path)))
        .toList();
    if (selectedRoots.isEmpty && selectedDirs.isEmpty) {
      throw ScanException('请至少选择一个扫描目标');
    }
    return (mode: m, roots: selectedRoots, dirs: selectedDirs);
  }

  /// 仅替换已完成的范围；保留其他条目的内容和顺序，临时文件落盘后原子替换。
  /// 对应 server.js `writeLib`。返回写盘后的库对象（Map 结构）。
  Map<String, dynamic> writeLib(
    List<Show> shows,
    ({List<String> roots, List<String> dirs}) scope,
    List<String> missingRoots,
  ) {
    Map<String, dynamic> old;
    final libFileObj = File(libFile);
    if (libFileObj.existsSync()) {
      old = Map<String, dynamic>.from(
        jsonDecode(libFileObj.readAsStringSync()) as Map,
      );
    } else {
      old = <String, dynamic>{
        'shows': <dynamic>[],
        'missingRoots': <dynamic>[],
      };
    }
    bool matches(Map<dynamic, dynamic> s) {
      final root = s['root'];
      if (scope.roots.contains(root)) return true;
      final dir = s['dir'];
      if (dir is! String) return false;
      final dk = dirKey(dir);
      return scope.dirs.any((d) => dirKey(d) == dk);
    }

    final oldShows = (old['shows'] as List?) ?? const <dynamic>[];
    final knownRoots = {for (final r in roots) r.name};
    bool staleRoot(Object? item) {
      if (roots.isEmpty) return false;
      final root = item is Show
          ? item.root
          : (item is Map && item['root'] is String ? item['root'] as String : '');
      final trimmed = root.trim();
      return trimmed.isNotEmpty && !knownRoots.contains(trimmed);
    }

    final merged = <Object?>[];
    var inserted = false;
    for (final item in oldShows) {
      final isMatch = item is Map && matches(item);
      if (!isMatch) {
        if (staleRoot(item)) continue;
        merged.add(item);
      } else if (!inserted) {
        merged.addAll(shows);
        inserted = true;
      }
    }
    if (!inserted) merged.addAll(shows);

    final seenIds = <String>{};
    final deduped = <Object?>[];
    for (final item in merged) {
      final id = item is Show
          ? item.id
          : (item is Map ? jstr(item['id']) : '');
      if (id.isNotEmpty && seenIds.contains(id)) continue;
      if (id.isNotEmpty) seenIds.add(id);
      deduped.add(item is Show ? item.toDiskJson() : item);
    }

    int epLen(Object? x) {
      if (x is Show) return x.episodes.length;
      if (x is Map) {
        final eps = x['episodes'];
        return eps is List ? eps.length : 0;
      }
      return 0;
    }

    int fieldInt(Object? x, String key) {
      if (x is Show) {
        return key == 'watchedCount'
            ? x.watchedCount
            : (key == 'finishedCount' ? x.finishedCount : 0);
      }
      if (x is Map) {
        final v = x[key];
        return v is num ? v.toInt() : 0;
      }
      return 0;
    }

    final stats = <String, dynamic>{
      'shows': deduped.length,
      'episodes': deduped.fold<int>(0, (n, x) => n + epLen(x)),
      'watching': deduped
          .where(
            (x) =>
                fieldInt(x, 'watchedCount') > 0 &&
                fieldInt(x, 'finishedCount') < epLen(x),
          )
          .length,
    };
    final lib = <String, dynamic>{
      ...old,
      'generated': _now(),
      'missingRoots': missingRoots,
      'stats': stats,
      'shows': deduped,
    };
    lib.remove('partial');
    final tmp = '$libFile.tmp';
    final tmpFile = File(tmp);
    tmpFile.writeAsStringSync(stringifyJsonPretty(lib), flush: true);
    if (libFileObj.existsSync()) {
      libFileObj.copySync('$libFile.bak.tmp');
      File('$libFile.bak.tmp').renameSync('$libFile.bak');
    }
    tmpFile.renameSync(libFile);
    return lib;
  }

  /// `JSON.stringify(files.map(f => [dirKey(f.path), f.size]).sort(...))`。
  String fileSignature(List<({String path, int? size})> files) {
    final arr = [
      for (final f in files) <Object?>[dirKey(f.path), f.size],
    ];
    stableSort(arr, (a, b) {
      final x = a[0] as String, y = b[0] as String;
      return x.compareTo(y);
    });
    return jsonEncode(arr);
  }

  bool validScan(ScanRecord? scan, String dir) {
    if (scan == null) return false;
    if (scan.dir != dir) return false;
    if (scan.depth != maxDepth) return false;
    return scan.deepFiles.every((f) => withinDir(f.path, dir));
  }

  /// 能否直接信任缓存（连目录都不读）。对应 server.js `cacheFresh`。
  bool cacheFresh(ScanRecord? scan, String dir) {
    if (!validScan(scan, dir) || scan!.verifiedAt == null) return false;
    var h = 7;
    for (var i = 0; i < dir.length; i++) {
      h = (h * 31 + dir.codeUnitAt(i)) % 9973;
    }
    return (_now() - scan.verifiedAt!) < verifyMs * (0.6 + 0.8 * (h / 9973));
  }

  /// 扫描单个目录。对应 server.js `scanDirectory`。
  Future<ScanRecord> scanDirectory(
    String dir,
    ScanRecord? cached,
    String mode, [
    List<ScanDirEntry>? listed,
  ]) async {
    final items = listed ?? await readScanDir(dir);
    final flatFiles = [
      for (final i in items)
        if (!i.directory && isVideo(i.name))
          ScanFileRef(name: i.name, size: i.size),
    ];
    final subdirs = [
      for (final i in items)
        if (_scanSubdir(i)) ScanSubdirRef(name: i.name, mtimeMs: i.mtimeMs),
    ];
    final now = _now();
    final trusted = cached != null &&
        validScan(cached, dir) &&
        cached.verifiedAt != null &&
        (now - cached.verifiedAt!) < verifyMs;
    final sameNames = trusted &&
        jsonEncode([for (final f in flatFiles) f.toJson()]) ==
            jsonEncode([
              for (final f in cached.flatFiles) {'name': f.name, 'size': f.size},
            ]) &&
        jsonEncode([for (final s in subdirs) s.name]) ==
            jsonEncode([for (final s in cached.subdirs) s.name]);
    // 顶层名字没变且上次完整递归还在信任期内：无需再逐个读子目录（smart 与 deep 都适用，
    // deep 仍会读每个番剧目录的顶层，只是不再重复递归未变化的子目录）。
    final bool reuseNested =
        sameNames && (mode == 'smart' || mode == 'deep');
    final List<ScanPathRef> deepFiles;
    if (reuseNested) {
      deepFiles = [
        for (final f in cached.deepFiles)
          ScanPathRef(path: f.path, size: f.size),
      ];
    } else {
      deepFiles = [];
      await findVideos(dir, maxDepth, items, deepFiles);
    }
    return ScanRecord(
      dir: dir,
      depth: maxDepth,
      at: now,
      verifiedAt: reuseNested ? cached.verifiedAt : now,
      flatFiles: flatFiles,
      subdirs: subdirs,
      deepFiles: deepFiles,
    );
  }

  ScanRecord? _scanOfOld(Map<dynamic, dynamic>? old) {
    if (old == null) return null;
    final scan = old['scan'];
    if (scan is! Map) return null;
    return ScanRecord.fromJson(Map<String, dynamic>.from(scan));
  }

  Map<String, dynamic>? _findOldShow(
    List<Map<String, dynamic>> oldShows,
    String dir,
  ) {
    final key = dirKey(dir);
    for (final s in oldShows) {
      final d = s['dir'];
      if (d is String && dirKey(d) == key) return s;
    }
    return null;
  }

  /// 扫描整个根目录（保持单文件目录合并判定）。对应 server.js `scanWholeRoot`。
  Future<List<Show>> scanWholeRoot(
    RootConfig root,
    List<Map<String, dynamic>> oldShows,
    String mode,
    ProgressContext ctx,
  ) async {
    final items = await readScanDir(root.path);
    final rootFiles = [
      for (final i in items)
        if (!i.directory && isVideo(i.name))
          p.windows.join(root.path, i.name),
    ];
    final dirs = items.where(_scanSubdir).toList();
    state.total += dirs.length;
    final rootShow = _findOldShow(oldShows, root.path);
    final collected = <_Collected>[];
    for (final d in dirs) {
      state.current = '${root.name} / ${d.name}';
      final dir = p.windows.join(root.path, d.name);
      final old = _findOldShow(oldShows, dir);
      ScanRecord? cached;
      if (old != null) {
        cached = _scanOfOld(old);
      } else if (rootShow != null) {
        final rscan = _scanOfOld(rootShow);
        if (rscan != null) {
          for (final c in rscan.children ?? const <ScanRecord>[]) {
            if (c.dir == dir) {
              cached = c;
              break;
            }
          }
        }
      }
      // 三种模式的目录读取量（都不并发访问挂载目录）：
      // - quick：已有有效扫描记录的番剧直接复用，连番剧目录都不读（只读根目录）；
      // - smart：信任期内（约 7 天按目录错峰）连目录都不读，过期的才核对顶层；
      // - deep：每个番剧都核对顶层，子目录仅在缓存无效/过期或顶层变化时重新递归。
      final ScanRecord scan;
      final bool reuseCached = mode == 'quick'
          ? validScan(cached, dir)
          : (mode == 'smart' && cacheFresh(cached, dir));
      if (reuseCached) {
        scan = cached!.copyWith(at: _now());
      } else {
        scan = await scanDirectory(
          dir,
          cached,
          mode == 'quick' ? 'smart' : mode,
        );
      }
      state.done++;
      final files = [for (final f in scan.deepFiles) f.path];
      if (files.isNotEmpty) {
        collected.add(_Collected(name: d.name, dir: dir, files: files, scan: scan));
      }
    }
    bool isSingle(_Collected c) {
      if (c.files.length != 1) return false;
      final base = p.windows.basename(c.files[0]);
      final noExt = base.replaceFirst(RegExp(r'\.[^.]+$'), '');
      final dn = c.name.toLowerCase();
      final fn = noExt.toLowerCase();
      final bn = base.toLowerCase();
      return dn == fn || dn == bn || fn.startsWith(dn) || dn.startsWith(fn);
    }

    final singles = collected.where(isSingle).toList();
    final normals = collected.where((c) => !isSingle(c)).toList();
    final mergeSingles =
        singles.length >= 2 || (singles.length == 1 && rootFiles.isNotEmpty);
    final showJobs = <_ShowJob>[];
    final flatFiles = [
      for (final i in items)
        if (!i.directory && isVideo(i.name))
          ScanFileRef(name: i.name, size: i.size),
    ];
    final deepFiles = [
      for (final f in flatFiles)
        ScanPathRef(path: p.windows.join(root.path, f.name), size: f.size),
    ];
    if (mergeSingles) {
      deepFiles.addAll(singles.expand((c) => c.scan.deepFiles));
    }
    final now = _now();
    final rootScan = ScanRecord(
      dir: root.path,
      depth: maxDepth,
      at: now,
      flatFiles: flatFiles,
      subdirs: [
        for (final i in items)
          if (_scanSubdir(i)) ScanSubdirRef(name: i.name, mtimeMs: i.mtimeMs),
      ],
      deepFiles: deepFiles,
      children: mergeSingles
          ? [for (final c in singles) c.scan]
          : const <ScanRecord>[],
    );
    if (mergeSingles) {
      final merged = [
        ...rootFiles,
        ...singles.expand((c) => c.files),
      ];
      if (merged.isNotEmpty) {
        showJobs.add(_ShowJob(
          title: root.name,
          dir: root.path,
          files: merged,
          scan: rootScan,
        ));
      }
    } else {
      if (rootFiles.isNotEmpty) {
        showJobs.add(_ShowJob(
          title: root.name,
          dir: root.path,
          files: rootFiles,
          scan: rootScan,
        ));
      }
      for (final c in singles) {
        showJobs.add(_ShowJob(
          title: cleanTitle(c.name),
          dir: c.dir,
          files: c.files,
          scan: c.scan,
        ));
      }
    }
    for (final c in normals) {
      showJobs.add(_ShowJob(
        title: cleanTitle(c.name),
        dir: c.dir,
        files: c.files,
        scan: c.scan,
      ));
    }
    return [
      for (final job in showJobs)
        buildShow(
            title: job.title,
            dir: job.dir,
            tag: root.tag,
            root: root.name,
            files: job.files,
            ctx: ctx,
          )..scan = job.scan,
    ];
  }

  /// 构建单个条目。对应 server.js `buildShow`。
  Show buildShow({
    required String title,
    required String dir,
    required String tag,
    required String root,
    required List<String> files,
    required ProgressContext ctx,
  }) {
    final eps = <Episode>[];
    for (final f in files) {
      final name = p.windows.basename(f);
      String rel;
      try {
        rel = p.windows.relative(f, from: dir);
      } catch (_) {
        rel = f;
      }
      if (rel.isEmpty || rel.startsWith('..') || p.windows.isAbsolute(rel)) {
        rel = name;
      }
      final pr = getProgress(f, ctx);
      eps.add(
        Episode(
          path: f,
          file: rel,
          name: name,
          num: extractNum(name),
          start: pr.start,
          duration: pr.duration,
          percent: pr.percent,
          watched: pr.watched,
          finished: pr.finished,
          at: pr.at,
          plays: pr.plays,
          source: pr.source,
        ),
      );
    }
    stableSort(eps, (a, b) {
      final an = a.num, bn = b.num;
      if (an != null && bn != null && an != bn) return an < bn ? -1 : 1;
      if (an != null && bn == null) return -1;
      if (an == null && bn != null) return 1;
      return ZhNumericCollator.compare(
        a.name.isNotEmpty ? a.name : a.file,
        b.name.isNotEmpty ? b.name : b.file,
      );
    });
    final watchedCount = eps.where((e) => e.watched).length;
    final finishedCount = eps.where((e) => e.finished).length;
    num lastAt = 0;
    for (final e in eps) {
      if (e.at != null && e.at! > lastAt) lastAt = e.at!;
    }
    Episode? current;
    final watchedEps = eps.where((e) => e.watched).toList();
    final latest = watchedEps.where((e) => e.at != null && e.at != 0).toList();
    stableSort(latest, (a, b) {
      final c = (b.at ?? 0) - (a.at ?? 0);
      return c == 0 ? 0 : (c < 0 ? -1 : 1);
    });
    if (latest.isNotEmpty) {
      current = latest.first;
    } else if (watchedCount > 0) {
      for (final e in eps) {
        if (!e.watched) {
          current = e;
          break;
        }
      }
    }
    return Show(
      id: sha1Hex(dir).substring(0, 12),
      title: title,
      dir: dir,
      tag: tag,
      root: root,
      epCount: eps.length,
      watchedCount: watchedCount,
      finishedCount: finishedCount,
      lastAt: lastAt,
      current: current,
      episodes: eps,
    );
  }

  /// 扫描入口。对应 server.js `scanLibrary`。
  Future<Map<String, dynamic>?> scanLibrary({
    Object? mode,
    Object? roots,
    Object? dirs,
  }) async {
    if (state.running) return null;
    final opts = scanOptions(mode: mode, roots: roots, dirs: dirs);
    state
      ..running = true
      ..done = 0
      ..total = 0
      ..current = ''
      ..mode = opts.mode
      ..targets = [...opts.roots.map((r) => r.name), ...opts.dirs]
      ..startedAt = _now()
      ..summary = null
      ..error = null;
    final summary = <String, dynamic>{
      'mode': opts.mode,
      'targets': state.targets,
      'ms': 0,
      'checked': 0,
      'changed': 0,
      'added': 0,
      'removed': 0,
    };
    final ctx = loadProgressContext(progressPaths);
    final errors = <String>[];
    Map<String, dynamic> lib;
    final existing = readJsonFile(libFile, null);
    if (existing is Map) {
      lib = Map<String, dynamic>.from(existing);
    } else {
      lib = <String, dynamic>{
        'shows': <dynamic>[],
        'missingRoots': <dynamic>[],
      };
    }
    final missingRoots = <dynamic>[
      ...(lib['missingRoots'] is List ? lib['missingRoots'] as List : const []),
    ];

    List<Map<String, dynamic>> oldShows() =>
        ((lib['shows'] as List?) ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();

    void commit(List<Show> shows, ({List<String> roots, List<String> dirs}) scope) {
      final previous = oldShows()
          .where(
            (s) =>
                scope.roots.contains(s['root']) ||
                scope.dirs.any(
                  (dir) =>
                      s['dir'] is String &&
                      dirKey(s['dir'] as String) == dirKey(dir),
                ),
          )
          .toList();
      final before = <String, Map<String, dynamic>>{
        for (final s in previous) dirKey(s['dir'] as String): s,
      };
      final after = {for (final s in shows) dirKey(s.dir)};
      final changes = <String, int>{
        'checked': shows.length,
        'changed': 0,
        'added': 0,
        'removed': previous
            .where((s) => !after.contains(dirKey(s['dir'] as String)))
            .length,
      };
      for (final s in shows) {
        final old = before[dirKey(s.dir)];
        if (old == null) {
          changes['added'] = changes['added']! + 1;
        } else {
          final oldScan = _scanOfOld(old);
          final oldDir = old['dir'] is String ? old['dir'] as String : '';
          final a = oldScan != null && validScan(oldScan, oldDir)
              ? [
                  for (final f in oldScan.deepFiles)
                    (path: f.path, size: f.size as int?),
                ]
              : [
                  for (final e in (old['episodes'] is List
                      ? old['episodes'] as List
                      : const []))
                    (
                      path: (e is Map && e['path'] is String)
                          ? e['path'] as String
                          : '',
                      size: null,
                    ),
                ];
          final b = s.scan != null && validScan(s.scan, s.dir)
              ? [
                  for (final f in s.scan!.deepFiles)
                    (path: f.path, size: f.size as int?),
                ]
              : [
                  for (final e in s.episodes)
                    (path: e.path, size: null),
                ];
          if (fileSignature(a) != fileSignature(b) || old['title'] != s.title) {
            changes['changed'] = changes['changed']! + 1;
          }
        }
      }
      lib = writeLib(shows, scope, missingRoots.cast<String>().toList());
      for (final key in changes.keys) {
        summary[key] = (summary[key] as int) + changes[key]!;
      }
    }

    try {
      for (final root in opts.roots) {
        state.current = root.name;
        try {
          final shows = await scanWholeRoot(root, oldShows(), opts.mode, ctx);
          missingRoots.removeWhere(
            (key) => key is String && dirKey(key) == dirKey(root.path),
          );
          commit(shows, (roots: [root.name], dirs: const []));
          _log(
            '扫描 ${root.name} 完成（${shows.length} 部，库内共 ${(lib['shows'] as List).length} 部）',
          );
        } catch (e) {
          final msg = e is ScanException ? e.message : '$e';
          errors.add('${root.name}：$msg');
          if (!missingRoots.contains(root.path)) missingRoots.add(root.path);
          _log('保留 ${root.name} 旧数据：$msg');
        }
      }
      for (final dir in opts.dirs) {
        final root = scanRootFor(dir)!;
        state.current = '${root.name} / ${p.windows.basename(dir)}';
        try {
          List<Show> shows;
          if (dirKey(dir) == dirKey(root.path)) {
            shows = (await scanWholeRoot(root, oldShows(), opts.mode, ctx))
                .where((s) => dirKey(s.dir) == dirKey(dir))
                .toList();
          } else {
            state.total++;
            Map<String, dynamic>? old;
            for (final s in oldShows()) {
              if (s['dir'] is String && dirKey(s['dir'] as String) == dirKey(dir)) {
                old = s;
                break;
              }
            }
            final scan = await scanDirectory(dir, _scanOfOld(old), opts.mode);
            final files = [for (final f in scan.deepFiles) f.path];
            shows = files.isNotEmpty
                ? [
                    buildShow(
                        title: cleanTitle(p.windows.basename(dir)),
                        dir: dir,
                        tag: root.tag,
                        root: root.name,
                        files: files,
                        ctx: ctx,
                      )..scan = scan,
                  ]
                : <Show>[];
            state.done++;
          }
          commit(shows, (roots: const [], dirs: [dir]));
        } catch (e) {
          final msg = e is ScanException ? e.message : '$e';
          errors.add('$dir：$msg');
          _log('保留目录旧数据：$msg');
        }
      }
      _log(
        '扫描完成：${(lib['shows'] as List).length} 部，用时 ${((_now() - state.startedAt) / 1000).toStringAsFixed(1)}s',
      );
      return lib;
    } catch (e) {
      errors.add('$e');
      _log('扫描出错：$e');
      return null;
    } finally {
      summary['ms'] = _now() - state.startedAt;
      state
        ..running = false
        ..current = ''
        ..lastDone = _now()
        ..summary = summary
        ..error = errors.isNotEmpty ? errors.join('\n') : null;
      onFinished?.call(summary, state.error);
    }
  }
}

class _Collected {
  _Collected({
    required this.name,
    required this.dir,
    required this.files,
    required this.scan,
  });

  final String name;
  final String dir;
  final List<String> files;
  final ScanRecord scan;
}

class _ShowJob {
  _ShowJob({
    required this.title,
    required this.dir,
    required this.files,
    required this.scan,
  });

  final String title;
  final String dir;
  final List<String> files;
  final ScanRecord scan;
}
