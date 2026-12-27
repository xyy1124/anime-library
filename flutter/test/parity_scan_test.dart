import 'dart:convert';
import 'dart:io';

import 'package:anime_library/data/json_store.dart';
import 'package:anime_library/data/progress/progress.dart';
import 'package:anime_library/data/scanning/scanner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../tool/parity_check.dart' show HomePaths, compareJson, buildDartLibrary;
import 'helpers/oracle_runner.dart';

/// 只去掉扫描里易变的时间字段（generated / scan.at / scan.verifiedAt / ms），
/// 保留进度字段 `at` 以便真实比较。
Object? normalizeScanTimes(Object? v, {bool inScan = false}) {
  if (v is Map) {
    final out = <String, dynamic>{};
    for (final e in v.entries) {
      final k = '${e.key}';
      if (!inScan && (k == 'generated' || k == 'ms')) continue;
      if (inScan && (k == 'at' || k == 'verifiedAt')) continue;
      out[k] = normalizeScanTimes(
        e.value,
        inScan: inScan || k == 'scan' || k == 'children',
      );
    }
    return out;
  }
  if (v is List) {
    return [for (final x in v) normalizeScanTimes(x, inScan: inScan)];
  }
  return v;
}

void writeFile(String path, [String content = 'x']) {
  final f = File(path);
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(content);
}

class Fixture {
  Fixture(this.base);

  final Directory base;
  String get basePath => p.windows.normalize(base.path);
  String get mediaDir => p.windows.join(basePath, 'media');
  String get rootA => p.windows.join(mediaDir, 'rootA');
  String get rootB => p.windows.join(mediaDir, 'rootB');
  String get templateHome => p.windows.join(basePath, 'template');

  ProgressPaths progressPathsFor(String home) {
    final mpvConfig = p.windows.join(home, 'mpv', 'portable_config');
    final scriptData = p.windows.join(mpvConfig, 'script-data');
    return ProgressPaths(
      legacyProgressFile: p.windows.join(
        scriptData,
        'anime_library_progress.json',
      ),
      progressFile: p.windows.join(home, 'data', 'progress.json'),
      legacyDurations: p.windows.join(
        scriptData,
        'anime_library_durations.json',
      ),
      durations: p.windows.join(home, 'data', 'durations.json'),
      watchHistory: p.windows.join(scriptData, 'watch_history.jsonl'),
      watchLater: p.windows.join(mpvConfig, '_cache', 'watch_later'),
    );
  }

  List<RootConfig> roots() => [
    RootConfig(id: 'ra', name: '正追', path: rootA, tag: '正剧'),
    RootConfig(id: 'rb', name: '完结', path: rootB, tag: '完结'),
  ];

  void createMedia() {
    // ---- rootA: 番剧甲（正片 + SPs + 杂项 + 隐藏目录 + 违禁目录）----
    final jia = p.windows.join(rootA, '番剧甲');
    writeFile(p.windows.join(jia, '[Sakurato] 番剧甲 - 01 [1080p][CHS].mkv'));
    writeFile(p.windows.join(jia, '[Sakurato] 番剧甲 - 02 [1080p][CHS].mkv'));
    writeFile(p.windows.join(jia, '[Sakurato] 番剧甲 - 03 [1080p][CHS].mkv'));
    writeFile(p.windows.join(jia, '[Sakurato] 番剧甲 - 04 [1080p][CHS].mkv'));
    writeFile(
      p.windows.join(jia, 'SPs', '[Sakurato] 番剧甲 - SP1 [1080p].mkv'),
    );
    writeFile(p.windows.join(jia, 'readme.txt'));
    writeFile(p.windows.join(jia, 'cover.jpg'));
    writeFile(p.windows.join(jia, '.hidden', 'secret 01.mkv'));
    writeFile(p.windows.join(jia, r'$RECYCLE.BIN', 'trash 01.mkv'));

    // ---- 多季番：按子目录拆季 ----
    final dj = p.windows.join(rootA, '多季番');
    for (var i = 1; i <= 3; i++) {
      writeFile(
        p.windows.join(dj, '第一季', '[Group] 多季番 - 0$i [1080p].mkv'),
      );
    }
    for (var i = 1; i <= 4; i++) {
      writeFile(
        p.windows.join(dj, '第二季', '[Group] 多季番 - 0$i [1080p].mkv'),
      );
    }
    writeFile(p.windows.join(dj, 'SPs', '[Group] 多季番 OVA 01.mkv'));
    writeFile(p.windows.join(dj, 'SPs', '[Group] 多季番 OVA 02.mkv'));

    // ---- 物语系列：按子目录拆部 + 剧场版 ----
    final wy = p.windows.join(rootA, '物语系列');
    for (var i = 1; i <= 3; i++) {
      writeFile(
        p.windows.join(wy, '化物语', '[Group] 化物语 - 0$i [BD].mkv'),
      );
      writeFile(
        p.windows.join(wy, '伪物语', '[Group] 伪物语 - 0$i [BD].mkv'),
      );
    }
    writeFile(p.windows.join(wy, '剧场版', '[Group] 伤物语 剧场版 [BD].mkv'));

    // ---- Yuru Camp + Heya Camp：按文件名系列拆 ----
    final yc = p.windows.join(rootA, 'Yuru Camp');
    for (var i = 1; i <= 6; i++) {
      writeFile(
        p.windows.join(yc, '[Group] Yuru Camp - 0$i [1080p].mkv'),
      );
      writeFile(
        p.windows.join(yc, '[Group] Heya Camp - 0$i [1080p].mkv'),
      );
    }

    // ---- K-ON!：同目录混放两季（文件名带 S1/S2 标识）----
    final kon = p.windows.join(rootA, 'K-ON!');
    for (var i = 1; i <= 3; i++) {
      writeFile(
        p.windows.join(kon, '[Group] K-ON! [S1] - 0$i [BDRip].mkv'),
      );
      writeFile(
        p.windows.join(kon, '[Group] K-ON!! [S2] - 0$i [BDRip].mkv'),
      );
    }

    // ---- 番剧乙：两个版本（根目录 + 合集子目录）集号重叠 ----
    final yi = p.windows.join(rootA, '番剧乙');
    for (var i = 1; i <= 6; i++) {
      writeFile(
        p.windows.join(yi, '[GroupA][番剧乙][0$i][BD 1080p].mkv'),
      );
      writeFile(
        p.windows.join(yi, '合集', '[GroupB][番剧乙][0$i][WEB 1080p].mkv'),
      );
    }

    // ---- 番剧丙：TV + 剧场版 ----
    final bing = p.windows.join(rootA, '番剧丙');
    for (var i = 1; i <= 4; i++) {
      writeFile(
        p.windows.join(bing, '[Group] 番剧丙 - 0$i [WEB-DL 1080p].mkv'),
      );
    }
    writeFile(p.windows.join(bing, '[Group] 番剧丙 剧场版 [BD 1080p].mkv'));

    // ---- 番剧戊：TV + 两个 OVA ----
    final wu = p.windows.join(rootA, '番剧戊');
    for (var i = 1; i <= 4; i++) {
      writeFile(
        p.windows.join(wu, '[Group] 番剧戊 - 0$i [WEB-DL 1080p].mkv'),
      );
    }
    writeFile(p.windows.join(wu, '[Group] 番剧戊 OVA 01 [BD 1080p].mkv'));
    writeFile(p.windows.join(wu, '[Group] 番剧戊 OVA 02 [BD 1080p].mkv'));

    // ---- 番剧丁：同目录混放 S1/S2（文件名带季标识，需要 splitSeasons）----
    final ding = p.windows.join(rootA, '番剧丁');
    for (var i = 1; i <= 3; i++) {
      writeFile(
        p.windows.join(ding, '[Group] 番剧丁 [S1] - 0$i [1080p].mkv'),
      );
      writeFile(
        p.windows.join(ding, '[Group] 番剧丁 [S2] - 0$i [1080p].mkv'),
      );
    }

    // ---- 虫师目录下混了两部不相关的番 → 独立拆分 ----
    final chong = p.windows.join(rootA, '虫师');
    for (var i = 1; i <= 3; i++) {
      writeFile(
        p.windows.join(chong, 'Hibike! Euphonium', 'Hibike! Euphonium - 0$i.mkv'),
      );
      writeFile(
        p.windows.join(chong, 'Mushishi', 'Mushishi - 0$i.mkv'),
      );
    }

    // ---- 普通番 / 深层目录 / 单文件目录（与根目录文件合并）----
    writeFile(p.windows.join(rootA, '普通番', '[Group] 普通番 - 01.mkv'));
    writeFile(p.windows.join(rootA, '普通番', '[Group] 普通番 - 02.mkv'));
    writeFile(
      p.windows.join(rootA, '深层', 'd1', 'd2', 'd3', '深文件 - 01.mkv'),
    );
    writeFile(
      p.windows.join(rootA, '深层', 'd1', 'd2', 'd3', 'd4', '超深 - 01.mkv'),
    );
    writeFile(p.windows.join(rootA, '某剧场版', '某剧场版.mkv'));
    writeFile(p.windows.join(rootA, '另一单集', '另一单集 01.mkv'));
    writeFile(p.windows.join(rootA, '[Group] 根目录特别篇.mkv'));

    // ---- rootB ----
    final wa = p.windows.join(rootB, '完结番A');
    for (var i = 1; i <= 5; i++) {
      writeFile(
        p.windows.join(wa, '[VCB-Studio] 完结番A - 0$i [Ma10p_1080p].mkv'),
      );
    }
    writeFile(p.windows.join(wa, '[VCB-Studio] 完结番A NCOP [Ma10p_1080p].mkv'));
    final wb = p.windows.join(rootB, '完结番B');
    for (var i = 1; i <= 3; i++) {
      writeFile(p.windows.join(wb, '完结番B 第0$i话.mp4'));
    }
    writeFile(p.windows.join(rootB, '单个文件目录', '单个文件目录 - 01.mkv'));
    Directory(p.windows.join(rootB, '空目录')).createSync(recursive: true);
    writeFile(p.windows.join(rootB, '根目录文件.mp4'));
  }

  void writeJson(String path, Object value) {
    final f = File(path);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(jsonEncode(value));
  }

  void createTemplateData() {
    final data = p.windows.join(templateHome, 'data');
    final mpvConfig = p.windows.join(templateHome, 'mpv', 'portable_config');
    final scriptData = p.windows.join(mpvConfig, 'script-data');
    final watchLater = p.windows.join(mpvConfig, '_cache', 'watch_later');

    writeJson(p.windows.join(data, 'settings.json'), {
      'version': 1,
      'port': 8788,
      'mpv': p.windows.join(templateHome, 'mpv', 'mpv.exe'),
      'roots': [
        {'id': 'ra', 'name': '正追', 'path': rootA, 'tag': '正剧'},
        {'id': 'rb', 'name': '完结', 'path': rootB, 'tag': '完结'},
      ],
      'proxy': '',
    });

    final jia01 = p.windows.join(rootA, '番剧甲', '[Sakurato] 番剧甲 - 01 [1080p][CHS].mkv');
    final jia02 = p.windows.join(rootA, '番剧甲', '[Sakurato] 番剧甲 - 02 [1080p][CHS].mkv');
    final jia03 = p.windows.join(rootA, '番剧甲', '[Sakurato] 番剧甲 - 03 [1080p][CHS].mkv');
    final jiaSp = p.windows.join(rootA, '番剧甲', 'SPs', '[Sakurato] 番剧甲 - SP1 [1080p].mkv');
    final yi01 = p.windows.join(rootA, '番剧乙', '[GroupA][番剧乙][01][BD 1080p].mkv');
    final yi03 = p.windows.join(rootA, '番剧乙', '[GroupA][番剧乙][03][BD 1080p].mkv');
    final wanA01 = p.windows.join(rootB, '完结番A', '[VCB-Studio] 完结番A - 01 [Ma10p_1080p].mkv');
    final wanB02 = p.windows.join(rootB, '完结番B', '完结番B 第02话.mp4');
    final deep01 = p.windows.join(rootA, '深层', 'd1', 'd2', 'd3', '深文件 - 01.mkv');
    final movie = p.windows.join(rootA, '某剧场版', '某剧场版.mkv');

    // tracker：progress.json 与 legacy 文件合并（t 大者胜）
    writeJson(p.windows.join(scriptData, 'anime_library_progress.json'), {
      jia01: {'p': 200, 'd': 1440, 't': 1699990000, 'done': false, 'plays': 1},
      yi01: {'p': 10, 'd': 1440, 't': 1699999000, 'done': false},
      wanA01: {'p': 1400, 'd': 1440, 't': 1700000300, 'done': true, 'plays': 3},
    });
    writeJson(p.windows.join(data, 'progress.json'), {
      jia01: {'p': 300, 'd': 1440, 't': 1700000100, 'done': false, 'plays': 2},
      jia02: {'p': 1400, 'd': 1440, 't': 1700000200.5, 'done': true, 'plays': 1},
      jiaSp: {'p': 100, 'd': 300, 't': 1700000250, 'done': false},
      deep01: {'p': 500, 'd': 1440, 't': 1700000260, 'done': false},
      movie: {'p': 6000, 'd': 6000, 't': 1700000270, 'done': true},
      r'Z:\不存在\不存在 - 01.mkv': {'p': 1, 'd': 10, 't': 1, 'done': false},
    });

    // durations：legacy 被 durations.json 覆盖
    writeJson(p.windows.join(scriptData, 'anime_library_durations.json'), {
      jia03: 1000,
      yi03: 1430.5,
      wanA01: 1440,
    });
    writeJson(p.windows.join(data, 'durations.json'), {
      jia03: 1420,
      wanB02: 1450,
    });

    // watch_history.jsonl
    final historyLines = [
      jsonEncode({'filename': 'file:///${jia03.replaceAll(r'\', '/')}', 'start_time': 12.5}),
      jsonEncode({'filename': 'file:///${jia03.replaceAll(r'\', '/')}', 'start_time': 30}),
      jsonEncode({'path': jia03, 'time': 20}),
      jsonEncode({'filename': movie, 'playback_start': 6000}),
      jsonEncode({'filename': '$jia03/extra/x', 'start_time': 5}),
      jsonEncode({'media_title': '不存在的媒体', 'start_time': 99}),
      'not json at all',
      '   ',
      jsonEncode({'filename': 12345, 'start_time': 1}),
      jsonEncode({'filename': 'file:///${wanA01.replaceAll(r'\', '/')}', 'start_time': 100}),
      jsonEncode({'filename': yi03, 'start_time': 40}),
    ];
    final historyFile = File(p.windows.join(scriptData, 'watch_history.jsonl'));
    historyFile.parent.createSync(recursive: true);
    historyFile.writeAsStringSync('${historyLines.join('\n')}\n');

    // watch_later：一个正常 start、一个 # redirect
    Directory(watchLater).createSync(recursive: true);
    writeFile(
      p.windows.join(watchLater, md5Upper(wanB02)),
      'start=123.45\nspeed=1\n',
    );
    writeFile(
      p.windows.join(watchLater, md5Upper(yi03)),
      '# redirect to something\n',
    );

    // 字幕组中文名
    writeJson(p.windows.join(data, 'groups.json'), {
      'Sakurato': {'cn': '樱都字幕组'},
      'Group': {'cn': '某字幕组'},
      'VCB-Studio': {'cn': 'VCB 压制组'},
    });

    // 元数据与收藏（关联番剧甲 / 完结番A）
    final idJia = sha1Hex(jia).substring(0, 12);
    final idWanA = sha1Hex(wa).substring(0, 12);
    final idBing = sha1Hex(p.windows.join(rootA, '番剧丙')).substring(0, 12);
    final idWu = sha1Hex(p.windows.join(rootA, '番剧戊')).substring(0, 12);
    writeJson(p.windows.join(data, 'meta.json'), {
      '$idBing#M': {'title': '番剧丙 剧场版', 'bgmId': 32345, 'cover': 'bing-m.jpg', 'date': '2025-07-01'},
      '$idWu#O': {'title': '番剧戊 OVA', 'bgmId': 42345},
      idJia: {
        'title': '番剧甲 官方名',
        'cover': 'jia.jpg',
        'bgmId': 12345,
        'rating': 7.8,
        'url': 'https://bgm.tv/subject/12345',
        'date': '2025-04-06',
        'tags': ['奇幻', '冒险'],
        'matchScore': 0.92,
        'seasonNo': 1,
      },
      idWanA: {
        'title': '完结番A 官方名',
        'cover': 'wanA.jpg',
        'bgmId': 22345,
        'rating': 8,
        'date': null,
        'needConfirm': true,
        'seasonNo': 2,
      },
    });
    writeJson(p.windows.join(data, 'bangumi-collections.json'), {
      'username': 'tester',
      'fetched': 1700000000000,
      'map': {
        '12345': {'type': 3, 'epStatus': 2},
        '22345': {'type': 2, 'epStatus': 5},
      },
    });
  }

  /// 复制模板 home 到新目录，并把 watch_later 的 mtime 固定成同一时刻。
  String prepareHome(String name) {
    final dst = p.windows.join(basePath, name);
    copyDirSync(Directory(templateHome), Directory(dst));
    final wl = Directory(
      p.windows.join(dst, 'mpv', 'portable_config', '_cache', 'watch_later'),
    );
    final fixed = DateTime.fromMillisecondsSinceEpoch(1735689600123, isUtc: true);
    for (final f in wl.listSync()) {
      if (f is File) f.setLastModifiedSync(fixed);
    }
    // settings.json 里的 mpv 路径指向各自 home（虽然只影响 derive 出的路径）
    final settingsFile = p.windows.join(dst, 'data', 'settings.json');
    final settings = jsonDecode(File(settingsFile).readAsStringSync()) as Map;
    settings['mpv'] = p.windows.join(dst, 'mpv', 'mpv.exe');
    File(settingsFile).writeAsStringSync(jsonEncode(settings));
    return dst;
  }

  String get jia => p.windows.join(rootA, '番剧甲');
  String get wanA => p.windows.join(rootB, '完结番A');
  String get wa => wanA;
}

void main() {
  late Fixture fx;
  late String oracleHome;
  late String dartHome;
  late int step;

  LibraryScanner scannerFor(String home) {
    final hp = HomePaths(home);
    return LibraryScanner(
      roots: hp.roots(),
      libFile: hp.libFile,
      progressPaths: hp.progressPaths(),
      groupCn: hp.groupCn(),
      // Dart 版的 quick/smart/deep 会按缓存信任期少读目录以加速（见 scanner.dart）；
      // 对照测试把信任期设为 0 让每个目录都真正重读，从而逐字节比较扫描规则本身的结果。
      verifyMs: 0,
    );
  }

  Future<Map<String, dynamic>> parityStep(
    Fixture fx,
    Map<String, dynamic> opts,
  ) async {
    step++;
    final oracleOut = p.windows.join(fx.basePath, 'oracle-api-$step.json');
    final oracleResp = oracleScan(oracleHome, opts, oracleOut);

    final scanner = scannerFor(dartHome);
    final lib = await scanner.scanLibrary(
      mode: opts['mode'],
      roots: opts['roots'],
      dirs: opts['dirs'],
    );
    expect(lib, isNotNull, reason: 'dart scan failed: ${scanner.state.error}');
    final dartResp = buildDartLibrary(HomePaths(dartHome)).toApiJson();

    final diffs = <String>[];
    final cnt = compareJson(
      normalizeScanTimes(dartResp),
      normalizeScanTimes(oracleResp),
      r'$api',
      diffs,
    );
    expect(cnt, 0, reason: 'step $step API diffs (${opts.toString()}):\n${diffs.join('\n')}');

    // 同时比较磁盘 library.json（含未输出到接口的内部字段）
    final oracleLib = jsonDecode(
      File(p.windows.join(oracleHome, 'data', 'library.json')).readAsStringSync(),
    );
    final dartLib = jsonDecode(
      File(p.windows.join(dartHome, 'data', 'library.json')).readAsStringSync(),
    );
    final diskDiffs = <String>[];
    final diskCnt = compareJson(
      normalizeScanTimes(dartLib),
      normalizeScanTimes(oracleLib),
      r'$disk',
      diskDiffs,
    );
    expect(diskCnt, 0, reason: 'step $step disk diffs:\n${diskDiffs.join('\n')}');
    return Map<String, dynamic>.from(oracleResp as Map);
  }

  setUpAll(() {
    fx = Fixture(Directory.systemTemp.createTempSync('anime_parity_scan_'));
    fx.createMedia();
    fx.createTemplateData();
    oracleHome = fx.prepareHome('home_oracle');
    dartHome = fx.prepareHome('home_dart');
    step = 0;
  });

  tearDownAll(() {
    try {
      fx.base.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('扫描结果（deep/quick/smart、局部扫描、缺失根目录）与 Node oracle 一致', () async {
    // 1) 首次 deep 全量扫描
    final first = await parityStep(fx, {'mode': 'deep'});
    final firstShows = (first['shows'] as List).cast<Map>();
    final firstIds = firstShows.map((s) => '${s['id']}').toList();
    expect(
      firstIds.any((id) => id.contains('#D1')),
      isTrue,
      reason: 'splitBySubdirs present',
    );
    expect(
      firstIds.any((id) => id.contains('#F1')),
      isTrue,
      reason: 'splitByFileSeries present',
    );
    expect(
      firstIds.any((id) => id.endsWith('#M')),
      isTrue,
      reason: 'splitByKind movie present',
    );
    expect(
      firstIds.any((id) => id.endsWith('#O')),
      isTrue,
      reason: 'splitByKind ova present',
    );
    expect(
      firstIds.any((id) => id.endsWith('#S1')),
      isTrue,
      reason: 'splitSeasons present',
    );
    expect(
      firstIds.any((id) => id.contains('#I1')),
      isTrue,
      reason: 'independent subdir split present',
    );
    expect(
      firstShows.any((s) => s['fileSplit'] == true),
      isTrue,
      reason: 'fileSplit flag present',
    );
    expect(
      firstShows.any((s) => s['cardSub'] != null && '${s['cardSub']}'.contains(' · ')),
      isTrue,
      reason: 'cardSub composed',
    );
    expect(firstShows.any((s) => s['cover'] != null), isTrue, reason: 'meta attached');
    expect(firstShows.any((s) => s['bgmStatus'] != null), isTrue, reason: 'collection attached');
    // 根目录单文件合并：含 children 的扫描记录
    expect(
      firstShows.any(
        (s) =>
            s['scan'] is Map &&
            s['scan']['children'] is List &&
            (s['scan']['children'] as List).isNotEmpty,
      ),
      isTrue,
      reason: 'mergeSingles root scan children present',
    );
    // 进度：番剧甲已有 tracker（progress.json 覆盖 legacy）与 history 兜底
    final jiaShow = firstShows.firstWhere((s) => '${s['dir']}'.endsWith('番剧甲'));
    final jiaEps = (jiaShow['episodes'] as List).cast<Map>();
    expect(jiaEps.length, 5); // 4 正片 + 1 SP
    final ep01 = jiaEps.firstWhere((e) => '${e['name']}'.contains(' - 01 '));
    expect(ep01['watched'], true);
    expect(ep01['start'], 300); // progress.json 的 t 更新，覆盖 legacy 的 200
    final ep02 = jiaEps.firstWhere((e) => '${e['name']}'.contains(' - 02 '));
    expect(ep02['finished'], true);
    expect(ep02['percent'], closeTo(97.22222222222221, 1e-9));
    final idJia = '${jiaShow['id']}';
    expect(firstShows.firstWhere((s) => s['id'] == idJia)['bgmTitle'], '番剧甲 官方名');
    expect(firstShows.firstWhere((s) => s['id'] == idJia)['bgmStatus'], 3);
    expect(firstShows.firstWhere((s) => s['id'] == idJia)['bgmStatusLabel'], '在看');
    expect(firstShows.firstWhere((s) => s['id'] == idJia)['quarter'], '2025-Q2');

    // 2) 修改目录树后 quick 扫描（fresh 目录直接复用缓存，变更目录重新读取）
    writeFile(p.windows.join(fx.jia, '[Sakurato] 番剧甲 - 05 [1080p][CHS].mkv'));
    File(p.windows.join(fx.rootA, '番剧乙', '[GroupA][番剧乙][06][BD 1080p].mkv'))
        .deleteSync();
    writeFile(p.windows.join(fx.rootA, '新番', '[Group] 新番 - 01 [1080p].mkv'));
    writeFile(p.windows.join(fx.rootA, '新番', '[Group] 新番 - 02 [1080p].mkv'));
    writeFile(p.windows.join(fx.rootA, '单独新番', '单独新番.mkv'));
    await parityStep(fx, {'mode': 'quick'});

    // 3) 无改动再 quick（全部命中缓存信任期）
    await parityStep(fx, {'mode': 'quick'});

    // 4) smart 扫描
    await parityStep(fx, {'mode': 'smart'});

    // 5) 单目录扫描（deep）
    await parityStep(fx, {
      'mode': 'deep',
      'dirs': [fx.jia],
    });

    // 6) 只扫一个根目录（quick）
    await parityStep(fx, {
      'mode': 'quick',
      'roots': ['完结'],
    });

    // 7) 根目录缺失：保留旧数据并记录 missingRoots
    final backup = '${fx.rootB}_missing';
    Directory(fx.rootB).renameSync(backup);
    try {
      // 先扫缺失的「完结」（失败并记入 missingRoots），再扫「正追」（成功提交并把 missingRoots 落盘）
      final missingResp = await parityStep(fx, {
        'mode': 'quick',
        'roots': ['完结', '正追'],
      });
      expect(
        (missingResp['missingRoots'] as List).contains(fx.rootB),
        isTrue,
        reason: 'missingRoots records the unavailable root',
      );
      expect(
        (missingResp['shows'] as List).any(
          (s) => (s as Map)['root'] == '完结',
        ),
        isTrue,
        reason: 'old shows of missing root preserved',
      );
    } finally {
      Directory(backup).renameSync(fx.rootB);
    }

    // 8) 恢复后再 deep 一次，missingRoots 应清除
    await parityStep(fx, {'mode': 'deep'});
  }, timeout: const Timeout(Duration(minutes: 3)));
}
