import 'dart:convert';
import 'dart:io';

import 'package:anime_library/data/json_store.dart';
import 'package:anime_library/data/models.dart';
import 'package:anime_library/data/progress/progress.dart';
import 'package:anime_library/data/scanning/scanner.dart';
import 'package:anime_library/data/text/collation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String _w(String a, [String? b, String? c, String? d, String? e, String? f]) {
  var out = a;
  for (final part in [b, c, d, e, f]) {
    if (part != null) out = p.windows.join(out, part);
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('json_store', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('anime_json_test_'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('readJsonFile 缺失或损坏返回 fallback', () {
      final missing = _w(tmp.path, 'missing.json');
      expect(readJsonFile(missing, 'fb'), 'fb');
      final bad = _w(tmp.path, 'bad.json');
      File(bad).writeAsStringSync('{oops');
      expect(readJsonFile(bad, 42), 42);
      final good = _w(tmp.path, 'good.json');
      File(good).writeAsStringSync('{"a":1}');
      expect(readJsonFile(good, null), {'a': 1});
    });

    test('writeJsonFile 原子写入且不留临时文件', () {
      final file = _w(tmp.path, 'data', 'x.json');
      Directory(p.dirname(file)).createSync(recursive: true);
      writeJsonFile(file, {'a': 1, 'b': [1, 2]});
      expect(jsonDecode(File(file).readAsStringSync()), {'a': 1, 'b': [1, 2]});
      final raw = File(file).readAsStringSync();
      expect(raw, const JsonEncoder.withIndent(' ').convert({'a': 1, 'b': [1, 2]}));
      writeJsonFile(file, {'c': true});
      expect(jsonDecode(File(file).readAsStringSync()), {'c': true});
      final leftovers = Directory(p.dirname(file))
          .listSync()
          .map((e) => p.basename(e.path))
          .where((n) => n.endsWith('.tmp'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('writeJsonFile mergeExisting 模拟 meta.json 合并与 null 删除', () {
      final meta = _w(tmp.path, 'meta.json');
      writeJsonFile(meta, {
        'keep': {'x': 1},
        'old': {'x': 2},
      }, mergeExisting: true);
      expect(jsonDecode(File(meta).readAsStringSync()), {
        'keep': {'x': 1},
        'old': {'x': 2},
      });
      writeJsonFile(meta, {
        'new': {'y': 1},
        'old': null,
      }, mergeExisting: true);
      expect(jsonDecode(File(meta).readAsStringSync()), {
        'keep': {'x': 1},
        'new': {'y': 1},
      });
      // 再次删除已不存在的条目不会报错也不会复活
      writeJsonFile(meta, {'old': null}, mergeExisting: true);
      expect(jsonDecode(File(meta).readAsStringSync()), {
        'keep': {'x': 1},
        'new': {'y': 1},
      });
      // 文件损坏时按空对象合并
      File(meta).writeAsStringSync('{broken');
      writeJsonFile(meta, {'a': 1, 'b': null}, mergeExisting: true);
      expect(jsonDecode(File(meta).readAsStringSync()), {'a': 1});
    });

    test('appendActionLog 只保留最近 500 条并补 at', () {
      final logFile = _w(tmp.path, 'actions-log.json');
      final initial = [
        for (var i = 0; i < 505; i++) {'at': i, 'action': 'a$i'},
      ];
      File(logFile).writeAsStringSync(jsonEncode(initial));
      appendActionLog(logFile, {'action': 'last', 'ok': true}, clock: () => 999);
      final list = jsonDecode(File(logFile).readAsStringSync()) as List;
      expect(list.length, 500);
      expect(list.first, {'at': 6, 'action': 'a6'});
      expect(list.last, {'at': 999, 'action': 'last', 'ok': true});
      // 文件不存在时从空开始
      final fresh = _w(tmp.path, 'fresh-log.json');
      appendActionLog(fresh, {'action': 'first'}, clock: () => 1);
      expect(jsonDecode(File(fresh).readAsStringSync()), [
        {'at': 1, 'action': 'first'},
      ]);
    });

    test('sha1/md5 与 Node 一致', () {
      expect(sha1Hex('abc'), 'a9993e364706816aba3e25717850c26c9cd0d89d');
      expect(md5Upper('abc'), '900150983CD24FB0D6963F7D28E17F72');
      expect(md5Upper(r'Z:\测试\某番 - 01.mkv'), md5Upper(r'Z:\测试\某番 - 01.mkv'));
    });
  });

  group('models', () {
    test('Episode 磁盘/接口序列化', () {
      final ep = Episode.fromJson({
        'path': r'Z:\anime\Show - 01.mkv',
        'file': 'Show - 01.mkv',
        'name': 'Show - 01.mkv',
        'num': 1,
        'start': 12.5,
        'duration': 1440,
        'percent': 0.8680555555555556,
        'watched': true,
        'finished': false,
        'at': 1700000000123.5,
        'plays': 2,
        'source': 'tracker',
      });
      final disk = ep.toDiskJson();
      expect(disk.keys.toList(), [
        'path',
        'file',
        'name',
        'num',
        'start',
        'duration',
        'percent',
        'watched',
        'finished',
        'at',
        'plays',
        'source',
      ]);
      ep.kind = 'main';
      ep.ver = 'BD';
      ep.src = 'Group';
      ep.srcCn = '某组';
      ep.season = 'S2';
      ep.subdir = '第二季';
      final api = ep.toApiJson(r'Z:\anime');
      expect(api.containsKey('path'), isFalse);
      expect(api.containsKey('at'), isFalse);
      expect(api.containsKey('plays'), isFalse);
      expect(api.containsKey('source'), isFalse);
      expect(api['kind'], 'main');
      expect(api['srcCn'], '某组');
      expect(api['subdir'], '第二季');
      // 路径无法由 dir+file 还原时保留 path
      final other = ep.copy()..path = r'Z:\other\Show - 01.mkv';
      expect(other.toApiJson(r'Z:\anime')['path'], r'Z:\other\Show - 01.mkv');
      final inSub = ep.copy()
        ..path = r'Z:\anime\第一季\Show - 01.mkv'
        ..file = r'第一季\Show - 01.mkv';
      expect(inSub.toApiJson(r'Z:\anime').containsKey('path'), isFalse);
    });

    test('Show 磁盘/接口结构、clone 的显式 null 语义', () {
      final s = Show.fromJson({
        'id': 'abc',
        'title': '某番',
        'dir': r'Z:\a\某番',
        'tag': '正剧',
        'root': '正追',
        'epCount': 2,
        'watchedCount': 1,
        'finishedCount': 0,
        'lastAt': 1700000000000,
        'current': null,
        'episodes': [
          {'path': r'Z:\a\某番\01.mkv', 'file': '01.mkv', 'name': '01.mkv', 'num': 1},
        ],
        'scan': {'dir': r'Z:\a\某番', 'depth': 3, 'at': 1, 'verifiedAt': 2, 'flatFiles': [], 'subdirs': [], 'deepFiles': []},
        'metaKey': 'should-be-ignored',
      });
      expect(s.metaKey, isNull);
      expect(s.scan, isNotNull);
      final disk = s.toDiskJson();
      expect(disk.keys.toList(), [
        'id',
        'title',
        'dir',
        'tag',
        'root',
        'epCount',
        'watchedCount',
        'finishedCount',
        'lastAt',
        'current',
        'episodes',
        'scan',
      ]);
      s.primaryCount = 1;
      s.extraCount = 0;
      s.canTidySeasons = false;
      s.folderTitle = '某番';
      s.displayTitle = '某番';
      s.tags = const ['奇幻'];
      final api = s.toApiJson();
      expect(api['primaryCount'], 1);
      expect(api['tags'], ['奇幻']);
      expect(api['cardSub'], '');
      expect(api['needConfirm'], false);
      expect(api['seasonNo'], 0);
      expect(api.containsKey('metaKey'), isFalse);
      expect(api['lastAt'], 1700000000000);

      // clone：未指定字段继承；clear* 写显式 null；指定值写 present
      s.metaKeyPresent = true;
      s.metaKey = 'mk';
      s.subTitlePresent = true;
      s.subTitle = 'sub';
      final inherited = s.clone(id: 'abc#1');
      expect(inherited.metaKeyPresent, isTrue);
      expect(inherited.metaKey, 'mk');
      expect(inherited.subTitle, 'sub');
      expect(identical(inherited.episodes, s.episodes), isTrue);
      final cleared = s.clone(clearMetaKey: true, clearSubTitle: true, subTitle: 'new');
      expect(cleared.metaKeyPresent, isTrue);
      expect(cleared.metaKey, isNull);
      expect(cleared.subTitlePresent, isTrue);
      expect(cleared.subTitle, 'new');
      final fresh = Show(id: 'x', title: 't', dir: 'd').clone();
      expect(fresh.metaKeyPresent, isFalse);
      expect(fresh.subTitlePresent, isFalse);
      expect(fresh.toApiJson().containsKey('metaKey'), isFalse);
      expect(fresh.toApiJson().containsKey('subTitle'), isFalse);
    });

    test('LibraryData 空库结构与 bangumi 摘要', () {
      final lib = LibraryData(
        shows: [],
        stats: LibraryStats(shows: 0, episodes: 0),
        empty: true,
      );
      expect(lib.toApiJson(), {
        'generated': null,
        'missingRoots': [],
        'stats': {'shows': 0, 'episodes': 0, 'watching': 0},
        'shows': [],
        'empty': true,
      });
      final stats = LibraryStats(shows: 2, episodes: 24, watching: 1, extras: 5);
      expect(stats.toDiskJson(), {'shows': 2, 'episodes': 24, 'watching': 1});
      expect(stats.toApiJson(), {
        'shows': 2,
        'episodes': 24,
        'extras': 5,
        'watching': 1,
      });
    });
  });

  group('progress', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('anime_prog_test_'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('多源优先级：tracker > watch_later > history，durations 参与计算', () {
      final data = _w(tmp.path, 'data');
      final script = _w(tmp.path, 'mpv', 'portable_config', 'script-data');
      final wl = _w(tmp.path, 'mpv', 'portable_config', '_cache', 'watch_later');
      Directory(data).createSync(recursive: true);
      Directory(script).createSync(recursive: true);
      Directory(wl).createSync(recursive: true);

      final pA = r'Z:\m\A - 01.mkv';
      final pB = r'Z:\m\B - 01.mkv';
      final pC = r'Z:\m\C - 01.mkv';
      final pD = r'Z:\m\D - 01.mkv';
      final pE = r'Z:\m\E - 01.mkv';
      final pF = r'Z:\m\F - 01.mkv';
      final pG = r'Z:\m\G - 01.mkv';
      final pH = r'Z:\m\H - 01.mkv';

      File(_w(script, 'anime_library_progress.json')).writeAsStringSync(
        jsonEncode({
          pA: {'p': 100, 'd': 1000, 't': 1700000005, 'done': false},
          pB: {'p': 200, 'd': 1000, 't': 1700000010, 'done': false},
          pD: {'p': 0, 'd': 0, 't': 1},
          pE: {'p': 1500, 'd': 1000, 't': 1700000001.5, 'done': false, 'plays': 4},
        }),
      );
      File(_w(data, 'progress.json')).writeAsStringSync(
        jsonEncode({
          pA: {'p': 900, 'd': 1000, 't': 1700000000, 'done': true}, // 旧于 legacy → 保留 legacy
          pB: {'p': 300, 'd': 1000, 't': 1700000010, 'done': false}, // t 相等 → 覆盖
          pC: {'p': 500, 'd': 1000, 't': 1700000020, 'done': false, 'plays': 2},
          pD: {'p': 40, 'd': 1000, 't': 1700000030, 'done': false},
          pE: {'p': 1500, 'd': 1000, 't': 1700000001.5, 'done': false, 'plays': 4},
        }),
      );
      File(_w(script, 'anime_library_durations.json')).writeAsStringSync(
        jsonEncode({pF: 1000, pG: 2000}),
      );
      File(_w(data, 'durations.json')).writeAsStringSync(
        jsonEncode({pG: 3000, pH: 800}),
      );
      final historyLines = [
        jsonEncode({'filename': 'file://${pF.replaceAll(r'\', '/')}', 'start_time': 10}),
        jsonEncode({'filename': 'file://${pF.replaceAll(r'\', '/')}', 'start_time': 25.5}),
        jsonEncode({'path': pF, 'time': 20}),
        jsonEncode({'media_title': r'Z:\m\H - 01.mkv', 'start_time': 3}),
        'garbage',
        jsonEncode({'filename': 123, 'start_time': 5}),
      ];
      File(_w(script, 'watch_history.jsonl')).writeAsStringSync(
        '${historyLines.join('\n')}\n',
      );
      File(_w(wl, md5Upper(pG))).writeAsStringSync('start=50.5\nspeed=1\n');
      final fixed = DateTime.fromMillisecondsSinceEpoch(1735689600123, isUtc: true);
      File(_w(wl, md5Upper(pG))).setLastModifiedSync(fixed);
      File(_w(wl, md5Upper(pH))).writeAsStringSync('# redirect\n');

      final ctx = loadProgressContext(
        ProgressPaths(
          legacyProgressFile: _w(script, 'anime_library_progress.json'),
          progressFile: _w(data, 'progress.json'),
          legacyDurations: _w(script, 'anime_library_durations.json'),
          durations: _w(data, 'durations.json'),
          watchHistory: _w(script, 'watch_history.jsonl'),
          watchLater: wl,
        ),
      );

      // A：legacy 的 t 更新 → 用 legacy 记录（watched，未完成）
      final a = getProgress(pA, ctx);
      expect(a.start, 100);
      expect(a.duration, 1000);
      expect(a.percent, 10);
      expect(a.watched, isTrue);
      expect(a.finished, isFalse);
      expect(a.at, 1700000005000);
      expect(a.plays, 0);
      expect(a.source, 'tracker');

      // B：t 相等 → progress.json 覆盖
      final b = getProgress(pB, ctx);
      expect(b.start, 300);
      expect(b.percent, 30);
      expect(b.watched, isTrue);

      // C：0.92 阈值判完成；plays 来自 tracker
      final c = getProgress(pC, ctx);
      expect(c.start, 500);
      expect(c.finished, isFalse);
      expect(c.plays, 2);
      final cDone = getProgress(r'Z:\m\C2.mkv', ctx);
      expect(cDone.watched, isFalse);

      // D：legacy d=0 视为无记录 → progress.json 接管
      final d = getProgress(pD, ctx);
      expect(d.start, 40);
      expect(d.source, 'tracker');

      // E：start>d 百分比夹到 100，0.92 阈值判完成，at 为小数
      final e = getProgress(pE, ctx);
      expect(e.percent, 100);
      expect(e.finished, isTrue);
      expect(e.watched, isTrue);
      expect(e.at, 1700000001500);
      expect(e.plays, 4);

      // F：仅历史记录 → watched + plays + at
      final f = getProgress(pF, ctx);
      expect(f.watched, isTrue);
      expect(f.finished, isFalse);
      expect(f.plays, 3);
      expect(f.at, 25500);
      expect(f.source, 'history');
      expect(f.duration, 1000);
      expect(f.percent, 0);

      // G：watch_later + 覆盖后的 durations
      final g = getProgress(pG, ctx);
      expect(g.start, 50.5);
      expect(g.watched, isTrue);
      expect(g.duration, 3000);
      expect(g.percent, closeTo(1.6833333333333333, 1e-9));
      expect(g.finished, isFalse);
      expect(g.source, 'watch_later');
      expect(g.at, 1735689600123);

      // H：# redirect 的 watch_later 被忽略，但 history 仍生效
      final h = getProgress(pH, ctx);
      expect(h.start, 0);
      expect(h.duration, 800);
      expect(h.watched, isTrue);
      expect(h.source, 'history');
      expect(h.plays, 1);
      expect(h.at, 3000);

      // 无任何记录
      final none = getProgress(r'Z:\m\无.mkv', ctx);
      expect(none.start, 0);
      expect(none.duration, 0);
      expect(none.percent, isNull);
      expect(none.watched, isFalse);
      expect(none.at, isNull);
      expect(none.source, isNull);
    });
  });

  group('collation & stableSort', () {
    test('ZhNumericCollator 数字按数值比较', () {
      expect(ZhNumericCollator.compare('2', '10'), lessThan(0));
      expect(ZhNumericCollator.compare('第2季', '第10季'), lessThan(0));
      expect(ZhNumericCollator.compare('a', 'b'), lessThan(0));
      expect(ZhNumericCollator.compare('相同', '相同'), 0);
      expect(ZhNumericCollator.compare('abc', 'abc'), 0);
    });

    test('stableSort 保持相等元素的原顺序', () {
      final items = [
        (key: 2, id: 'a'),
        (key: 1, id: 'b'),
        (key: 2, id: 'c'),
        (key: 1, id: 'd'),
        (key: 2, id: 'e'),
      ];
      stableSort(items, (x, y) => x.key - y.key);
      expect(items.map((e) => e.id).toList(), ['b', 'd', 'a', 'c', 'e']);
    });
  });

  group('scanner helpers', () {
    late Directory tmp;
    late String rootA;
    late String rootB;
    late LibraryScanner scanner;
    var clock = 1000000;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('anime_scan_unit_');
      rootA = _w(tmp.path, 'rootA');
      rootB = _w(tmp.path, 'rootB');
      Directory(rootA).createSync(recursive: true);
      Directory(rootB).createSync(recursive: true);
      clock = 1000000;
      scanner = LibraryScanner(
        roots: [
          RootConfig(id: 'a', name: '正追', path: rootA, tag: '正剧'),
          RootConfig(id: 'b', name: '完结', path: rootB, tag: '完结'),
        ],
        libFile: _w(tmp.path, 'data', 'library.json'),
        progressPaths: ProgressPaths(
          legacyProgressFile: _w(tmp.path, 'none1.json'),
          progressFile: _w(tmp.path, 'none2.json'),
          legacyDurations: _w(tmp.path, 'none3.json'),
          durations: _w(tmp.path, 'none4.json'),
          watchHistory: _w(tmp.path, 'none5.jsonl'),
          watchLater: _w(tmp.path, 'nonewl'),
        ),
        clock: () => clock,
      );
    });
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('scanOptions 校验与归一', () {
      final def = scanner.scanOptions();
      expect(def.mode, 'quick');
      expect(def.roots.map((r) => r.name).toList(), ['正追', '完结']);
      expect(def.dirs, isEmpty);

      final picked = scanner.scanOptions(mode: 'deep', roots: ['完结', '完结']);
      expect(picked.mode, 'deep');
      expect(picked.roots.map((r) => r.name).toList(), ['完结']);

      final sub = _w(rootA, '某番');
      Directory(sub).createSync(recursive: true);
      final subUpper = _w(rootA.toUpperCase(), '某番');
      final withDirs = scanner.scanOptions(
        mode: 'smart',
        roots: ['完结'],
        dirs: [sub, subUpper, _w(rootA, '另一部')],
      );
      // 同一目录（忽略大小写/归一化）后者覆盖前者的解析结果，但保持插入顺序
      expect(withDirs.dirs, [subUpper, _w(rootA, '另一部')]);

      // 只给 dirs 时不包含任何整根
      final dirsOnly = scanner.scanOptions(dirs: [sub]);
      expect(dirsOnly.roots, isEmpty);
      expect(dirsOnly.dirs, [sub]);

      // 选中整根时，其下的 dirs 被过滤掉
      final covered = scanner.scanOptions(roots: ['正追'], dirs: [rootA, sub]);
      expect(covered.roots.map((r) => r.name).toList(), ['正追']);
      expect(covered.dirs, isEmpty);

      expect(
        () => scanner.scanOptions(mode: 'bogus'),
        throwsA(isA<ScanException>().having((e) => e.message, 'msg', '未知扫描模式')),
      );
      expect(
        () => scanner.scanOptions(roots: 'abc'),
        throwsA(isA<ScanException>().having((e) => e.message, 'msg', 'roots 必须是字符串数组')),
      );
      expect(
        () => scanner.scanOptions(dirs: [1]),
        throwsA(isA<ScanException>().having((e) => e.message, 'msg', 'dirs 必须是字符串数组')),
      );
      expect(
        () => scanner.scanOptions(roots: ['不存在']),
        throwsA(isA<ScanException>().having((e) => e.message, 'msg', '未知根目录：不存在')),
      );
      final outside = _w(tmp.path, 'outside');
      expect(
        () => scanner.scanOptions(dirs: [outside]),
        throwsA(
          isA<ScanException>().having(
            (e) => e.message,
            'msg',
            startsWith('目录不在允许的根目录内：'),
          ),
        ),
      );
      expect(
        () => scanner.scanOptions(roots: []),
        throwsA(isA<ScanException>().having((e) => e.message, 'msg', '请至少选择一个扫描目标')),
      );
    });

    test('validScan / cacheFresh / fileSignature', () {
      ScanRecord rec({
        String? dir,
        int depth = 3,
        int? verifiedAt = 1000,
        List<ScanPathRef> deepFiles = const [],
      }) => ScanRecord(
        dir: dir ?? rootA,
        depth: depth,
        at: 1,
        verifiedAt: verifiedAt,
        flatFiles: const [],
        subdirs: const [],
        deepFiles: deepFiles,
      );

      final inside = ScanPathRef(path: _w(rootA, 'a.mkv'), size: 0);
      final outside = ScanPathRef(path: _w(rootB, 'b.mkv'), size: 0);
      expect(scanner.validScan(rec(dir: rootA, deepFiles: [inside]), rootA), isTrue);
      expect(scanner.validScan(rec(dir: rootA.toLowerCase(), deepFiles: [inside]), rootA), isFalse);
      expect(scanner.validScan(rec(depth: 2), rootA), isFalse);
      expect(scanner.validScan(rec(deepFiles: [outside]), rootA), isFalse);
      expect(scanner.validScan(null, rootA), isFalse);
      // validScan 本身不检查 verifiedAt（由 cacheFresh 检查）
      expect(scanner.validScan(rec(verifiedAt: null), rootA), isTrue);

      // cacheFresh：与旧版相同的错峰公式
      final dir = rootA;
      var h = 7;
      for (var i = 0; i < dir.length; i++) {
        h = (h * 31 + dir.codeUnitAt(i)) % 9973;
      }
      final window = scanner.verifyMs * (0.6 + 0.8 * (h / 9973));
      clock = 1000000;
      final base = rec(verifiedAt: 1000000);
      expect(scanner.cacheFresh(base, dir), isTrue);
      clock = 1000000 + window.floor() - 1;
      expect(scanner.cacheFresh(base, dir), isTrue);
      clock = 1000000 + window.ceil() + 1;
      expect(scanner.cacheFresh(base, dir), isFalse);
      // 目录不匹配/无 verifiedAt 一律不信任
      expect(scanner.cacheFresh(rec(dir: rootB, verifiedAt: 1000000), rootA), isFalse);
      expect(scanner.cacheFresh(rec(verifiedAt: null), rootA), isFalse);
      expect(scanner.cacheFresh(null, rootA), isFalse);

      // fileSignature：与顺序无关、按 dirKey 小写比较、大小参与
      final sig1 = scanner.fileSignature([
        (path: _w(rootA, 'B.mkv'), size: 5),
        (path: _w(rootA, 'a.mkv'), size: null),
      ]);
      final sig2 = scanner.fileSignature([
        (path: _w(rootA, 'A.MKV').toLowerCase(), size: null),
        (path: _w(rootA, 'b.mkv'), size: 5),
      ]);
      expect(sig1, sig2);
      final sig3 = scanner.fileSignature([
        (path: _w(rootA, 'a.mkv'), size: 6),
        (path: _w(rootA, 'B.mkv'), size: 5),
      ]);
      expect(sig1, isNot(sig3));
      expect(sig1, jsonEncode([[dirKey(_w(rootA, 'a.mkv')), null], [dirKey(_w(rootA, 'b.mkv')), 5]]));
    });

    test('writeLib 局部合并、去重、备份与统计', () {
      final libFile = scanner.libFile;
      final oldShowA = Show(
        id: 'a1',
        title: '旧A',
        dir: _w(rootA, '旧A'),
        tag: '正剧',
        root: '正追',
        epCount: 1,
        episodes: [Episode(file: 'x.mkv')],
      );
      final oldShowB = Show(
        id: 'b1',
        title: '旧B',
        dir: _w(rootB, '旧B'),
        tag: '完结',
        root: '完结',
        epCount: 1,
        watchedCount: 1,
        finishedCount: 0,
        episodes: [Episode(file: 'y.mkv')],
      );
      final oldLib = {
        'generated': 1,
        'missingRoots': <String>[],
        'partial': true,
        'extraKey': 'kept',
        'shows': [oldShowA.toDiskJson(), oldShowB.toDiskJson()],
      };
      Directory(p.dirname(libFile)).createSync(recursive: true);
      File(libFile).writeAsStringSync(jsonEncode(oldLib));

      final newB = Show(
        id: 'b2',
        title: '新B',
        dir: _w(rootB, '新B'),
        tag: '完结',
        root: '完结',
        epCount: 2,
        watchedCount: 1,
        finishedCount: 1,
        episodes: [Episode(file: '1.mkv'), Episode(file: '2.mkv')],
      );
      final dup = Show(id: 'a1', title: '重复', dir: _w(rootB, '重复'), root: '完结');
      clock = 4242;
      final written = scanner.writeLib(
        [newB, dup],
        (roots: ['完结'], dirs: const []),
        ['X'],
      );
      expect(written['generated'], 4242);
      expect(written['missingRoots'], ['X']);
      expect(written['extraKey'], 'kept');
      expect(written.containsKey('partial'), isFalse);
      final shows = (written['shows'] as List).cast<Map>();
      expect(shows.map((s) => s['id']).toList(), ['a1', 'b2']);
      expect(written['stats'], {'shows': 2, 'episodes': 3, 'watching': 1});

      final onDisk = jsonDecode(File(libFile).readAsStringSync()) as Map;
      expect(onDisk['generated'], 4242);
      expect((onDisk['shows'] as List).length, 2);
      expect(File('$libFile.bak').existsSync(), isTrue);
      final bak = jsonDecode(File('$libFile.bak').readAsStringSync()) as Map;
      expect((bak['shows'] as List).length, 2);
      expect((bak['shows'] as List).first['title'], '旧A');
      expect(File('$libFile.tmp').existsSync(), isFalse);
      expect(File('$libFile.bak.tmp').existsSync(), isFalse);

      // 第二次写入：不匹配范围的旧条目保持原顺序与原始内容
      final newA = Show(
        id: 'a2',
        title: '新A',
        dir: _w(rootA, '新A'),
        root: '正追',
        tag: '正剧',
        episodes: [Episode(file: 'z.mkv')],
      );
      final second = scanner.writeLib([newA], (roots: const [], dirs: [_w(rootA, '旧A')]), const []);
      final ids = (second['shows'] as List).map((s) => (s as Map)['id']).toList();
      expect(ids, ['a2', 'b2']);
    });

    test('buildShow 排序、相对路径与进度', () {
      final dir = _w(rootA, '某番');
      final files = [
        _w(dir, 'inc', '[Group] 某番 - 10.mkv'),
        _w(dir, '[Group] 某番 - 02.mkv'),
        _w(dir, '[Group] 某番 - 01.mkv'),
        _w(dir, '[Group] 某番 - 02.5.mkv'),
        _w(dir, '[Group] 某番 - [无集号].mkv'),
        _w(dir, '[Group] 某番 - [无集号 2].mkv'),
      ];
      final ctx = ProgressContext(
        tracker: {
          files[2]: {'p': 60, 'd': 100, 't': 100, 'done': false},
          files[1]: {'p': 10, 'd': 100, 't': 200, 'done': false},
        },
        durations: const {},
        history: const {},
        wlSet: const {},
        watchLaterDir: _w(tmp.path, 'wl'),
      );
      final show = scanner.buildShow(
        title: '某番',
        dir: dir,
        tag: '正剧',
        root: '正追',
        files: files,
        ctx: ctx,
      );
      expect(show.id, sha1Hex(dir).substring(0, 12));
      expect(show.epCount, 6);
      expect(show.episodes.map((e) => e.num).toList(), [
        1,
        2,
        2,
        2.5,
        10,
        null,
      ]);
      expect(show.episodes[0].file, '[Group] 某番 - 01.mkv');
      expect(show.episodes[4].file, r'inc\[Group] 某番 - 10.mkv');
      expect(show.watchedCount, 2);
      expect(show.finishedCount, 0);
      expect(show.lastAt, 200000);
      expect(show.current, isNotNull);
      expect(show.current!.num, 2);
    });
  });
}
