import 'dart:convert';
import 'dart:io';

import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/data/json_store.dart';
import 'package:anime_library/data/repository/library_repository.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:anime_library/state/library_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../tool/parity_check.dart' show compareJson;

String w(String a, [String? b, String? c, String? d]) {
  var out = a;
  for (final part in [b, c, d]) {
    if (part != null) out = p.windows.join(out, part);
  }
  return out;
}

void putJson(String file, Object value) {
  final f = File(file);
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(jsonEncode(value));
}

Map<String, dynamic> readJson(String file) =>
    jsonDecode(File(file).readAsStringSync()) as Map<String, dynamic>;

void touch(String file, int mtimeMs) {
  File(file).setLastModifiedSync(
    DateTime.fromMillisecondsSinceEpoch(mtimeMs, isUtc: true),
  );
}

class RepoFixture {
  RepoFixture(this.root);

  final String root;
  String get home => w(root, 'home');
  String get data => w(home, 'data');
  String get media => w(root, 'media');
  String get showDir => w(media, '番剧甲');
  String get ep01 => w(showDir, '[Sakurato] 番剧甲 - 01 [WebRip 1080p][CHS].mkv');
  String get ep02 => w(showDir, '[Sakurato] 番剧甲 - 02 [WebRip 1080p][CHS].mkv');
  String get mpvFile => w(home, 'mpv', 'mpv.exe');

  AppPaths get paths => AppPaths(home);

  static RepoFixture create(Directory base, {bool autoSync = false}) {
    final fx = RepoFixture(p.windows.normalize(base.path));
    fx.setup(autoSync: autoSync);
    return fx;
  }

  void setup({bool autoSync = false}) {
    Directory(data).createSync(recursive: true);
    Directory(showDir).createSync(recursive: true);
    Directory(w(home, 'mpv')).createSync(recursive: true);
    File(mpvFile).writeAsStringSync('x');
    File(ep01).writeAsStringSync('v1');
    File(ep02).writeAsStringSync('v2');
    putJson(w(data, 'settings.json'), {
      'version': 1,
      'mpv': mpvFile,
      'proxy': '',
      'autoSync': autoSync,
      'bangumiToken': autoSync ? 'tok' : '',
      'roots': [
        {'id': 'ra', 'name': '正追', 'path': media, 'tag': '正剧'},
      ],
    });
    putJson(w(data, 'progress.json'), {
      ep01: {'d': 100, 'p': 50, 't': 1700000000, 'done': false, 'plays': 1},
    });
    putJson(w(data, 'groups.json'), {
      'Sakurato': {'cn': '樱都字幕组'},
    });
  }

  String get showId => sha1Hex(showDir).substring(0, 12);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory base;

  setUp(() => base = Directory.systemTemp.createTempSync('anime_repo_test_'));
  tearDown(() {
    try {
      base.deleteSync(recursive: true);
    } catch (_) {}
  });

  LibraryRepository repoFor(
    RepoFixture fx, {
    bool useIsolate = false,
    bool offline = true,
    Duration debounce = const Duration(milliseconds: 40),
    Duration autoSyncDelay = const Duration(milliseconds: 40),
    bool ensureProgressFile = true,
  }) {
    return LibraryRepository(
      paths: fx.paths,
      settings: SettingsService(
        fx.home,
        environment: {'BANGUMI_TOKEN': '', 'ANIME_LIBRARY_PORT': ''},
      ),
      offline: offline,
      useIsolate: useIsolate,
      watchDebounce: debounce,
      autoSyncDelay: autoSyncDelay,
      ensureProgressFile: ensureProgressFile,
    );
  }

  test('扫描 → 加载（含 Isolate 路径）→ 元数据/收藏/进度富化', () async {
    final fx = RepoFixture.create(base);
    final repo = repoFor(fx, useIsolate: true);

    // 扫描事件
    final events = <LibraryEvent>[];
    final sub = repo.events.listen(events.add);
    addTearDown(sub.cancel);

    final lib = await repo.scan(mode: 'deep', clock: () => 1700000100000);
    expect(lib, isNotNull);
    expect(File(fx.paths.libraryFile).existsSync(), isTrue);
    expect(repo.lastScanner?.state.error, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(events.any((e) => e.kind == 'library' && e.scan), isTrue);

    // 写 meta / collections 后重新加载（Isolate 内构建）
    putJson(fx.paths.metaFile, {
      fx.showId: {
        'title': '番剧甲 官方名',
        'cover': 'jia.jpg',
        'bgmId': 42,
        'rating': 7.5,
        'date': '2025-04-06',
        'tags': ['奇幻'],
      },
    });
    putJson(fx.paths.collectionsFile, {
      'username': 'tester',
      'fetched': 1700000001000,
      'map': {
        '42': {'type': 3, 'epStatus': 1},
      },
    });

    final data = await repo.load(force: true);
    expect(data.shows.length, 1);
    final show = data.shows.single;
    expect(show.id, fx.showId);
    expect(show.displayTitle, '番剧甲 官方名');
    expect(show.cover, '/covers/jia.jpg');
    expect(show.rating, 7.5);
    expect(show.bgmStatus, 3);
    expect(show.bgmStatusLabel, '在看');
    expect(show.bgmEpStatus, 1);
    expect(show.quarter, '2025-Q2');
    final ep1 = show.episodes.firstWhere((e) => e.name.contains(' - 01 '));
    expect(ep1.start, 50);
    expect(ep1.watched, isTrue);
    expect(ep1.src, 'Sakurato');
    expect(ep1.srcCn, '樱都字幕组');
    expect(ep1.kind, 'main');
    expect(ep1.ver, 'WEB');
    expect(data.stats!.shows, 1);
    expect(data.bangumi?.count, 1);

    await repo.dispose();
  });

  test('旧根目录残留条目：加载时过滤，重扫后从 library.json 清除', () async {
    final fx = RepoFixture.create(base);
    final repo = repoFor(fx, useIsolate: false);
    await repo.scan(mode: 'deep');
    expect((readJson(fx.paths.libraryFile)['shows'] as List).length, 1);

    // 模拟曾经从已移除根目录扫描进库、后来在其它根目录重新整理出的同名条目
    final raw = readJson(fx.paths.libraryFile);
    final shows = (raw['shows'] as List).cast<Map>().toList();
    final current = Map<String, dynamic>.from(shows.single);
    final staleDir = w(fx.root, '26 年 7 月', '番剧甲');
    final staleId = sha1Hex(staleDir).substring(0, 12);
    final stale = Map<String, dynamic>.from(current)
      ..['id'] = staleId
      ..['dir'] = staleDir
      ..['root'] = '26 年 7 月'
      ..['tag'] = '季度';
    stale['episodes'] = [
      for (final e in current['episodes'] as List)
        {
          ...(e as Map).cast<String, dynamic>(),
          'path': w(staleDir, e['file'] as String),
        },
    ];
    putJson(fx.paths.libraryFile, {
      ...raw,
      'shows': [...shows, stale],
    });

    final data = await repo.load(force: true);
    expect(data.shows.length, 1);
    expect(data.shows.single.id, fx.showId);
    expect(data.shows.single.episodes.length, 2);

    await repo.scan(mode: 'deep');
    final cleaned = readJson(fx.paths.libraryFile);
    expect((cleaned['shows'] as List).length, 1);
    expect(((cleaned['shows'] as List).single as Map)['id'], fx.showId);
    await repo.dispose();
  });

  test('缓存按 mtime 键复用；invalidate/force 触发重建', () async {
    final fx = RepoFixture.create(base);
    final repo = repoFor(fx, useIsolate: false);
    await repo.scan(mode: 'deep');
    final first = await repo.load();
    final second = await repo.load();
    expect(identical(first, second), isTrue);

    // 修改 progress.json → 键变化 → 重新读取
    putJson(fx.paths.progressFile, {
      fx.ep01: {'d': 100, 'p': 80, 't': 1700000000, 'done': false, 'plays': 1},
    });
    touch(fx.paths.progressFile, DateTime.now().millisecondsSinceEpoch + 5000);
    final third = await repo.load();
    expect(identical(third, first), isFalse);
    final ep = third.shows.single.episodes.firstWhere((e) => e.name.contains(' - 01 '));
    expect(ep.start, 80);

    // 同时并发调用只构建一次
    repo.invalidate();
    final results = await Future.wait([repo.load(), repo.load()]);
    expect(identical(results[0], results[1]), isTrue);
    await repo.dispose();
  });

  test('监听文件变化：防抖合并、progress/library 事件区分、可停止', () async {
    final fx = RepoFixture.create(base);
    final repo = repoFor(fx, debounce: const Duration(milliseconds: 60));
    final events = <LibraryEvent>[];
    final sub = repo.events.listen(events.add);
    addTearDown(sub.cancel);

    await repo.startWatching();
    expect(repo.isWatching, isTrue);
    // 先扫描生成 library.json（scan 自身会发 library 事件，等它过去再计数）
    await repo.scan(mode: 'deep');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    events.clear();

    // 连续两次写 progress.json → 60ms 防抖后合并成 1 个 progress 事件
    putJson(fx.paths.progressFile, {fx.ep01: {'d': 100, 'p': 10, 't': 1}});
    await Future<void>.delayed(const Duration(milliseconds: 15));
    putJson(fx.paths.progressFile, {fx.ep01: {'d': 100, 'p': 20, 't': 2}});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(events.where((e) => e.kind == 'progress').length, 1);
    expect(events.where((e) => e.kind == 'library').length, 0);

    // 写 library.json → library 事件
    final libMap = readJson(fx.paths.libraryFile);
    putJson(fx.paths.libraryFile, libMap);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(events.where((e) => e.kind == 'library').length, 1);

    // 监听期间缓存已失效，重新 load 得到新进度
    final data = await repo.load();
    final ep = data.shows.single.episodes.firstWhere((e) => e.name.contains(' - 02 '));
    expect(ep.watched, isFalse);
    final ep1 = data.shows.single.episodes.firstWhere((e) => e.name.contains(' - 01 '));
    expect(ep1.start, 20);

    // 停止后不再收到事件
    final before = events.length;
    await repo.onSettingsSaved();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    final afterSettings = events.length;
    expect(afterSettings, greaterThan(before));
    await repo.dispose();
    putJson(fx.paths.progressFile, {fx.ep01: {'d': 100, 'p': 99, 't': 3}});
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(events.length, afterSettings);
  });

  test('startWatching 会补建缺失的 progress.json', () async {
    final fx = RepoFixture.create(base);
    File(fx.paths.progressFile).deleteSync();
    final repo = repoFor(fx);
    await repo.startWatching();
    expect(File(fx.paths.progressFile).existsSync(), isTrue);
    expect(File(fx.paths.progressFile).readAsStringSync(), '{}');
    await repo.dispose();
  });

  test('后台任务：离线不调度；在线按延迟执行；进度变化触发自动同步钩子', () async {
    // 离线：不执行 postScan 任务，也不调度自动同步
    final fxOff = RepoFixture.create(Directory(w(base.path, 'off')), autoSync: true);
    final repoOff = repoFor(fxOff, offline: true);
    repoOff.autoSyncHook = () async {};
    var offRuns = 0;
    repoOff.addPostScanTask(const Duration(milliseconds: 10), () async {
      offRuns++;
    });
    await repoOff.startWatching();
    await repoOff.scan(mode: 'deep');
    putJson(fxOff.paths.progressFile, {fxOff.ep01: {'d': 100, 'p': 5, 't': 9}});
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(offRuns, 0);
    await repoOff.dispose();

    // 在线：postScan 任务执行；autoSync 钩子在进度变化后防抖触发
    final fxOn = RepoFixture.create(Directory(w(base.path, 'on')), autoSync: true);
    final repoOn = repoFor(fxOn, offline: false);
    var onRuns = 0;
    var autoSyncRuns = 0;
    repoOn.addPostScanTask(const Duration(milliseconds: 10), () async {
      onRuns++;
    });
    repoOn.autoSyncHook = () async {
      autoSyncRuns++;
    };
    await repoOn.scan(mode: 'deep');
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(onRuns, 1);
    await repoOn.startWatching();
    putJson(fxOn.paths.progressFile, {fxOn.ep01: {'d': 100, 'p': 6, 't': 9}});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    putJson(fxOn.paths.progressFile, {fxOn.ep01: {'d': 100, 'p': 7, 't': 10}});
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(autoSyncRuns, 1);
    await repoOn.dispose();
  });

  test('providers：settingsService / libraryData 首次加载', () async {
    final fx = RepoFixture.create(base);
    final setupRepo = repoFor(fx, useIsolate: true);
    await setupRepo.scan(mode: 'deep');
    await setupRepo.dispose();
    AppEnv.paths = fx.paths;
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(settingsServiceProvider).root, fx.home);
    final data = await container.read(libraryDataProvider.future);
    expect(data.shows.length, 1);
    expect(data.shows.single.episodes.length, 2);
    expect(container.read(libraryDataProvider).hasValue, isTrue);
  });

  test('扫描缓存策略：quick 只读新增目录、smart 跳过信任期内缓存、deep 核对顶层并在过期后重新递归', () async {
    final fx = RepoFixture.create(base);
    // 嵌套子目录番剧：用来验证 deep 在信任期内复用子目录缓存、过期后重新递归
    final nestedDir = w(fx.media, '番剧丙', 'Season 1');
    Directory(nestedDir).createSync(recursive: true);
    File(w(nestedDir, '[Group] 番剧丙 - 01.mkv')).writeAsStringSync('c1');

    final repo = repoFor(fx);
    var now = 1700000100000;
    Map<String, dynamic> showAt(Map<String, dynamic> lib, String dir) => [
      for (final s in lib['shows'] as List)
        if ((s as Map)['dir'] == dir) Map<String, dynamic>.from(s),
    ].first;

    await repo.scan(mode: 'deep', clock: () => now);
    final idA = fx.showId;
    final dirB = w(fx.media, '番剧乙');
    final dirC = w(fx.media, '番剧丙');

    // 番剧甲顶层新增一集；新增番剧乙；番剧丙的子目录里新增一集（顶层名字不变）
    File(w(fx.showDir, '[Sakurato] 番剧甲 - 03 [WebRip 1080p][CHS].mkv'))
        .writeAsStringSync('v3');
    Directory(dirB).createSync();
    File(w(dirB, '番剧乙 - 01.mkv')).writeAsStringSync('b1');
    File(w(dirB, '番剧乙 - 02.mkv')).writeAsStringSync('b2');
    File(w(nestedDir, '[Group] 番剧丙 - 02.mkv')).writeAsStringSync('c2');

    // quick：已有有效缓存的番剧甲不读目录（仍 2 集），新目录番剧乙被完整扫描
    var lib = await repo.scan(mode: 'quick', clock: () => now + 1000);
    var shows = Map<String, dynamic>.from(lib!);
    expect(showAt(shows, fx.showDir)['id'], idA);
    expect((showAt(shows, fx.showDir)['episodes'] as List).length, 2);
    expect((showAt(shows, dirB)['episodes'] as List).length, 2);
    expect((showAt(shows, dirC)['episodes'] as List).length, 1);

    // smart：缓存都在信任期内 → 直接复用，不读番剧目录
    lib = await repo.scan(mode: 'smart', clock: () => now + 2000);
    shows = Map<String, dynamic>.from(lib!);
    expect((showAt(shows, fx.showDir)['episodes'] as List).length, 2);

    // deep（缓存新鲜）：核对每个番剧顶层 → 发现番剧甲新增的 03 集；番剧丙顶层没变，复用子目录缓存
    lib = await repo.scan(mode: 'deep', clock: () => now + 3000);
    shows = Map<String, dynamic>.from(lib!);
    expect((showAt(shows, fx.showDir)['episodes'] as List).length, 3);
    expect((showAt(shows, dirC)['episodes'] as List).length, 1);

    // 超过缓存信任期（7 天）后 deep 重新递归子目录 → 发现番剧丙子目录里新增的 02 集
    lib = await repo.scan(
      mode: 'deep',
      clock: () => now + 9 * 24 * 3600 * 1000,
    );
    shows = Map<String, dynamic>.from(lib!);
    expect((showAt(shows, dirC)['episodes'] as List).length, 2);
    await repo.dispose();
  });

  test('移动番剧目录后重扫：按文件夹名把匹配元数据（含拆分键）带到新 id', () async {
    final fx = RepoFixture.create(base);
    Directory(w(fx.media, '正追')).createSync();
    Directory(w(fx.media, '完结')).createSync();
    final showDir = w(fx.media, '正追', '番剧甲');
    Directory(fx.showDir).renameSync(showDir);
    putJson(w(fx.data, 'settings.json'), {
      'version': 1,
      'mpv': fx.mpvFile,
      'proxy': '',
      'autoSync': false,
      'bangumiToken': '',
      'roots': [
        {'id': 'ra', 'name': '正追', 'path': w(fx.media, '正追'), 'tag': '正剧'},
        {'id': 'rb', 'name': '完结', 'path': w(fx.media, '完结'), 'tag': '完结'},
      ],
    });
    final repo = repoFor(fx);
    final idA = sha1Hex(showDir).substring(0, 12);
    await repo.scan(mode: 'deep');
    putJson(fx.paths.metaFile, {
      idA: {'source': 'bangumi', 'bgmId': 777, 'title': '测试番', 'cover': null},
      '$idA#D1': {'source': 'bangumi', 'bgmId': 778, 'title': '测试番 第2季'},
    });

    // 在资源管理器/网盘里把整个文件夹移动到另一个分类根目录（文件夹名不变）
    final movedDir = w(fx.media, '完结', '番剧甲');
    Directory(showDir).renameSync(movedDir);
    final lib = await repo.scan(mode: 'quick');
    final idB = sha1Hex(movedDir).substring(0, 12);
    expect(idB, isNot(idA));
    final movedShow = (lib!['shows'] as List).cast<Map>().firstWhere(
      (s) => s['dir'] == movedDir,
    );
    expect(movedShow['id'], idB);
    expect(movedShow['root'], '完结');

    final meta = readJson(fx.paths.metaFile);
    expect((meta[idB] as Map)['bgmId'], 777);
    expect((meta['$idB#D1'] as Map)['bgmId'], 778);
    final data = await repo.load(force: true);
    final show = data.shows.firstWhere((s) => s.dir == movedDir);
    expect(show.bgmId, 777);
    expect(show.bgmTitle, '测试番');
    await repo.dispose();
  });

  test('真实数据副本：仓库加载结果与 Node oracle 完全一致（如本机存在副本）', () async {
    // 冻结的只读副本：真实数据 JSON + 生成 oracle 时的 mpv 进度快照（含相对路径的
    // 假 mpv 路径）。这样本机 mpv-lazy 的实时看番进度不会影响对照结果。
    const oracleHome = r'D:\oracle-vm-home';
    const oracleFile = r'D:\oracle-vm-lib.json';
    if (!File(oracleFile).existsSync() ||
        !File(w(oracleHome, 'data', 'library.json')).existsSync()) {
      return;
    }
    final paths = AppPaths(oracleHome);
    final repo = LibraryRepository(
      paths: paths,
      settings: SettingsService(
        oracleHome,
        environment: const {'BANGUMI_TOKEN': ''},
      ),
      offline: true,
      useIsolate: true,
      // oracle 由旧版在离线且 AI 关闭（AI_ENABLED=0）的状态下生成；
      // 本机环境可能存在 DEEPSEEK_API_KEY，这里显式关闭 AI 缓存分类以保持同条件
      aiEnabled: () => false,
    );
    try {
      final data = await repo.load();
      final actual = data.toApiJson();
      final expected = jsonDecode(File(oracleFile).readAsStringSync());
      expect(data.shows.length, 207);
      expect(data.stats!.episodes, 4534);
      final diffs = <String>[];
      final cnt = compareJson(actual, expected, r'$', diffs);
      expect(cnt, 0, reason: diffs.take(20).join('\n'));
    } finally {
      await repo.dispose();
    }
  });
}
