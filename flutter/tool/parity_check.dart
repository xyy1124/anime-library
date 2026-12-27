// 对照工具：用 Dart 实现重放旧 Node 版的文库响应 / 扫描，并与 Node oracle 输出做 JSON 深度比较。
//
// 用法：
//   dart run tool/parity_check.dart library <homeDir> <oracleLibJson> [--out <file>]
//   dart run tool/parity_check.dart scan <homeDir> <optsJson> <outFile>
//
// 仅读写传入的 homeDir（测试请用临时副本，不要指向真实数据目录）。
import 'dart:convert';
import 'dart:io';

import 'package:anime_library/data/json_store.dart';
import 'package:anime_library/data/library/pipeline.dart';
import 'package:anime_library/data/models.dart';
import 'package:anime_library/data/progress/progress.dart';
import 'package:anime_library/data/scanning/scanner.dart';
import 'package:path/path.dart' as p;

String _resolve(String root, String value) {
  if (value.isEmpty) return '';
  return p.windows.normalize(
    p.windows.isAbsolute(value) ? value : p.windows.join(root, value),
  );
}

class HomePaths {
  HomePaths(this.home)
    : dataDir = p.windows.join(home, 'data'),
      coversDir = p.windows.join(home, 'covers');

  final String home;
  final String dataDir;
  final String coversDir;

  String get libFile => p.windows.join(dataDir, 'library.json');
  String get metaFile => p.windows.join(dataDir, 'meta.json');
  String get collFile => p.windows.join(dataDir, 'bangumi-collections.json');
  String get groupsFile => p.windows.join(dataDir, 'groups.json');
  String get settingsFile => p.windows.join(dataDir, 'settings.json');

  Map<String, dynamic> get rawSettings {
    final v = readJsonFile(settingsFile, <String, dynamic>{});
    return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  }

  String get rootPath => home;

  List<RootConfig> roots() {
    final raw = rawSettings;
    final list = raw['roots'];
    if (list is! List) return [];
    final out = <RootConfig>[];
    for (final r in list) {
      if (r is! Map) continue;
      final pathValue = r['path'] is String ? r['path'] as String : '';
      final resolved = _resolve(home, pathValue);
      out.add(
        RootConfig(
          id: r['id'] is String ? r['id'] as String : '',
          name: r['name'] is String ? r['name'] as String : '',
          path: resolved,
          tag: r['tag'] is String ? r['tag'] as String : '正剧',
        ),
      );
    }
    return out;
  }

  ProgressPaths progressPaths() {
    final raw = rawSettings;
    final mpv = _resolve(home, raw['mpv'] is String ? raw['mpv'] as String : '');
    final mpvConfig = p.windows.join(
      p.windows.dirname(mpv.isNotEmpty ? mpv : home),
      'portable_config',
    );
    final scriptData = p.windows.join(mpvConfig, 'script-data');
    return ProgressPaths(
      legacyProgressFile: p.windows.join(scriptData, 'anime_library_progress.json'),
      progressFile: p.windows.join(dataDir, 'progress.json'),
      legacyDurations: p.windows.join(scriptData, 'anime_library_durations.json'),
      durations: p.windows.join(dataDir, 'durations.json'),
      watchHistory: p.windows.join(scriptData, 'watch_history.jsonl'),
      watchLater: p.windows.join(mpvConfig, '_cache', 'watch_later'),
    );
  }

  Map<String, String> groupCn() {
    final v = readJsonFile(groupsFile, <String, dynamic>{});
    if (v is! Map) return const {};
    final out = <String, String>{};
    for (final e in v.entries) {
      final val = e.value;
      if (val is Map && val['cn'] is String) {
        out['${e.key}'] = val['cn'] as String;
      }
    }
    return out;
  }
}

int compareJson(
  Object? actual,
  Object? expected,
  String path,
  List<String> diffs, {
  int limit = 60,
}) {
  void add(String msg) {
    if (diffs.length < limit) diffs.add('$path: $msg');
  }

  int count = 0;
  if (expected is num && actual is num) {
    if (actual != expected) {
      add('number actual=$actual expected=$expected');
      count++;
    }
    return count;
  }
  if (expected == null || actual == null) {
    if (actual != expected) {
      add('actual=$actual expected=$expected');
      return 1;
    }
    return 0;
  }
  if (expected is bool || actual is bool) {
    if (actual != expected) {
      add('actual=$actual expected=$expected');
      return 1;
    }
    return 0;
  }
  if (expected is String || actual is String) {
    if (actual != expected) {
      final a = '$actual', e = '$expected';
      final shown = a.length > 120 || e.length > 120
          ? 'actual=${a.length > 120 ? '${a.substring(0, 120)}…' : a} expected=${e.length > 120 ? '${e.substring(0, 120)}…' : e}'
          : 'actual=$a expected=$e';
      add(shown);
      return 1;
    }
    return 0;
  }
  if (expected is List && actual is List) {
    if (actual.length != expected.length) {
      add('list length actual=${actual.length} expected=${expected.length}');
      count++;
    }
    final n = actual.length < expected.length ? actual.length : expected.length;
    for (var i = 0; i < n; i++) {
      count += compareJson(actual[i], expected[i], '$path[$i]', diffs, limit: limit);
    }
    return count;
  }
  if (expected is Map && actual is Map) {
    final aKeys = actual.keys.map((k) => '$k').toSet();
    final eKeys = expected.keys.map((k) => '$k').toSet();
    for (final k in eKeys.difference(aKeys)) {
      add('missing key "$k"');
      count++;
    }
    for (final k in aKeys.difference(eKeys)) {
      add('extra key "$k"');
      count++;
    }
    final common = aKeys.intersection(eKeys).toList()..sort();
    for (final k in common) {
      count += compareJson(
        actual[k],
        expected[k],
        '$path.$k',
        diffs,
        limit: limit,
      );
    }
    return count;
  }
  add('type mismatch actual=${actual.runtimeType} expected=${expected.runtimeType}');
  return 1;
}

/// 只去掉扫描里易变的时间字段（generated / scan.at / scan.verifiedAt / ms），
/// 保留进度字段 `at`。
Object? normalizeVolatile(Object? v, {bool inScan = false}) {
  if (v is Map) {
    final out = <String, dynamic>{};
    for (final e in v.entries) {
      final k = '${e.key}';
      if (!inScan && (k == 'generated' || k == 'ms')) continue;
      if (inScan && (k == 'at' || k == 'verifiedAt')) continue;
      out[k] = normalizeVolatile(
        e.value,
        inScan: inScan || k == 'scan' || k == 'children',
      );
    }
    return out;
  }
  if (v is List) {
    return [for (final x in v) normalizeVolatile(x, inScan: inScan)];
  }
  return v;
}

LibraryData buildDartLibrary(HomePaths home) {
  final ctx = loadProgressContext(home.progressPaths());
  return buildLibraryResponseFromFiles(
    libFile: home.libFile,
    metaFile: home.metaFile,
    collectionsFile: home.collFile,
    ctx: ctx,
    groupCn: home.groupCn(),
  );
}

Future<int> cmdLibrary(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln('usage: library <homeDir> <oracleLibJson> [--out <file>]');
    return 2;
  }
  final home = HomePaths(p.windows.normalize(p.windows.absolute(args[0])));
  final oracle = jsonDecode(File(args[1]).readAsStringSync());
  String? outFile;
  final outIdx = args.indexOf('--out');
  if (outIdx >= 0 && outIdx + 1 < args.length) outFile = args[outIdx + 1];
  final lib = buildDartLibrary(home);
  final api = lib.toApiJson();
  if (outFile != null) {
    File(outFile).writeAsStringSync(jsonEncode(api));
  }
  final diffs = <String>[];
  final count = compareJson(api, oracle, r'$', diffs);
  final stats = api['stats'];
  stdout.writeln(
    'dart shows=${lib.shows.length} episodes=${stats?['episodes']} extras=${stats?['extras']} watching=${stats?['watching']}',
  );
  if (count == 0) {
    stdout.writeln('PARITY OK');
    return 0;
  }
  stdout.writeln('PARITY MISMATCH diffs=$count');
  for (final d in diffs) {
    stdout.writeln('  $d');
  }
  return 1;
}

Future<int> cmdScan(List<String> args) async {
  if (args.length < 3) {
    stderr.writeln('usage: scan <homeDir> <optsJson|-> <outFile>');
    return 2;
  }
  final home = HomePaths(p.windows.normalize(p.windows.absolute(args[0])));
  final optsRaw = args[1] == '-'
      ? <String, dynamic>{}
      : Map<String, dynamic>.from(jsonDecode(File(args[1]).readAsStringSync()) as Map);
  final scanner = LibraryScanner(
    roots: home.roots(),
    libFile: home.libFile,
    progressPaths: home.progressPaths(),
    groupCn: home.groupCn(),
  );
  final lib = await scanner.scanLibrary(
    mode: optsRaw['mode'],
    roots: optsRaw['roots'],
    dirs: optsRaw['dirs'],
  );
  if (lib == null) {
    stderr.writeln('scan returned null');
    return 1;
  }
  final response = buildDartLibrary(home).toApiJson();
  File(args[2]).writeAsStringSync(jsonEncode(response));
  stdout.writeln(
    'scan done shows=${(lib['shows'] as List).length} error=${scanner.state.error}',
  );
  return 0;
}

Future<void> main(List<String> argv) async {
  if (argv.isEmpty) {
    stderr.writeln('commands: library | scan');
    exit(2);
  }
  final cmd = argv[0];
  final rest = argv.sublist(1);
  int code;
  if (cmd == 'library') {
    code = await cmdLibrary(rest);
  } else if (cmd == 'scan') {
    code = await cmdScan(rest);
  } else {
    stderr.writeln('unknown command: $cmd');
    code = 2;
  }
  exit(code);
}
