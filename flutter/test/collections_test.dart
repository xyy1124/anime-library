import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/data/bangumi/collections_service.dart';
import 'package:anime_library/data/library/library_store.dart';
import 'package:anime_library/data/models.dart';
import 'package:anime_library/data/network/bangumi_network.dart';
import 'package:anime_library/data/network/http_transport.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_transport.dart';

class CollEnv {
  CollEnv({
    required this.home,
    required this.clock,
    required this.logs,
    required this.delays,
    required this.tx,
    required this.paths,
    required this.settings,
    required this.net,
    required this.store,
    required this.svc,
  });

  final String home;
  final FakeClock clock;
  final List<String> logs;
  final List<Duration> delays;
  final FakeTransport tx;
  final AppPaths paths;
  final SettingsService settings;
  final BangumiNetwork net;
  final LibraryStore store;
  final CollectionsService svc;
}

CollEnv makeCollEnv(
  Directory base,
  Future<HttpResponse> Function(HttpRequestSpec) handler, {
  String proxy = 'http://p:1',
  String token = 'tok',
}) {
  final home = w(base.path, 'home');
  Directory(w(home, 'data')).createSync(recursive: true);
  putJson(w(home, 'data', 'settings.json'), {
    'roots': <dynamic>[],
    'mpv': '',
    'proxy': proxy,
    'bangumiToken': token,
    'autoSync': false,
  });
  final clock = FakeClock();
  final logs = <String>[];
  final delays = <Duration>[];
  final tx = FakeTransport(handler);
  final paths = AppPaths(home);
  final settings = SettingsService(
    home,
    environment: const {
      'BANGUMI_TOKEN': '',
      'ANIME_LIBRARY_PORT': '',
      'ANIME_LIBRARY_HOME': '',
    },
  );
  final net = BangumiNetwork(
    transport: tx,
    coversDir: w(home, 'covers'),
    proxy: proxy,
    token: token,
    log: logs.add,
    clock: clock.call,
  );
  final store = LibraryStore(paths: paths, settings: settings, log: logs.add);
  final svc = CollectionsService(
    net: net,
    store: store,
    paths: paths,
    log: logs.add,
    clock: clock.call,
    delay: (d) async {
      delays.add(d);
      clock.advance(d.inMilliseconds);
    },
  );
  return CollEnv(
    home: home,
    clock: clock,
    logs: logs,
    delays: delays,
    tx: tx,
    paths: paths,
    settings: settings,
    net: net,
    store: store,
    svc: svc,
  );
}

Future<void> waitJobDone(CollectionsService svc) async {
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(end)) {
    final job = svc.batchStatus()['job'];
    if (job == null || job['running'] != true) return;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  throw StateError('批量任务未在预期时间内结束');
}

void main() {
  late Directory base;

  setUp(() {
    base = Directory.systemTemp.createTempSync('anime_coll_test_');
  });

  tearDown(() {
    try {
      base.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('fetchCollectionsNext：分页、过滤非动画/无收藏状态、时间与字段映射、失败重试', () async {
    var retryMode = false;
    final env = makeCollEnv(base, (req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return networkError(req);
      }
      if (req.url ==
          'https://next.bangumi.vip/p1/collections/subjects?limit=100&offset=0') {
        if (retryMode) return textResponse(500, 'oops');
        return jsonResponse(200, {
          'data': [
            {'id': 1, 'type': 1, 'interest': {'type': 3}},
            {
              'id': 200,
              'type': 2,
              'nameCN': '甲番',
              'name': 'A',
              'eps': 12,
              'interest': {
                'type': 3,
                'epStatus': 5,
                'rate': 7,
                'updatedAt': 1700000000,
              },
            },
          ],
          'total': 3,
        });
      }
      if (req.url ==
          'https://next.bangumi.vip/p1/collections/subjects?limit=100&offset=2') {
        return jsonResponse(200, {
          'data': [
            {
              'id': '201',
              'type': 2,
              'name': '乙番',
              'interest': {'type': 2, 'updatedAt': 1700086400},
            },
            {'id': '202', 'type': 2},
          ],
          'total': 4,
        });
      }
      return networkError(req);
    });

    final r = await env.svc.fetchCollectionsNext();
    expect(r.ok, true);
    expect(r.total, 2);
    expect(r.error, isNull);
    expect(r.map.keys.toSet(), {'200', '201'});
    expect(r.map['200'], {
      'type': 3,
      'epStatus': 5,
      'rate': 7,
      'updatedAt': DateTime.fromMillisecondsSinceEpoch(
        1700000000 * 1000,
        isUtc: true,
      ).toIso8601String(),
      'name': '甲番',
      'eps': 12,
    });
    expect(r.map['201'], {
      'type': 2,
      'epStatus': 0,
      'rate': 0,
      'updatedAt': DateTime.fromMillisecondsSinceEpoch(
        1700086400 * 1000,
        isUtc: true,
      ).toIso8601String(),
      'name': '乙番',
      'eps': 0,
    });
    expect(env.delays, [const Duration(milliseconds: 250)]);
    expect(
      env.tx.urls.where((u) => u.contains('next.bangumi.vip')).toList(),
      [
        'https://next.bangumi.vip/p1/collections/subjects?limit=100&offset=0',
        'https://next.bangumi.vip/p1/collections/subjects?limit=100&offset=2',
      ],
    );

    // 首次请求失败 → 等待 1200ms 重试一次
    retryMode = true;
    var calls = 0;
    final env2 = makeCollEnv(base, (req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return networkError(req);
      }
      if (req.url ==
          'https://next.bangumi.vip/p1/collections/subjects?limit=100&offset=0') {
        calls++;
        if (calls == 1) return textResponse(500, 'oops');
        return jsonResponse(200, {
          'data': [
            {
              'id': 5,
              'type': 2,
              'name': '丙番',
              'interest': {'type': 3},
            },
          ],
          'total': 1,
        });
      }
      return networkError(req);
    });
    final r2 = await env2.svc.fetchCollectionsNext();
    expect(r2.ok, true);
    expect(r2.total, 1);
    expect(r2.map['5'], isNotNull);
    expect(env2.delays, [const Duration(milliseconds: 1200)]);
    expect(calls, 2);
  });

  test('fetchCollections：代理优先 v0（备份旧文件）；无代理失败保留旧数据；令牌缺失', () async {
    // A) 代理可用 → v0 API
    final env = makeCollEnv(base, (req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/1') {
        return textResponse(200, '{"id":1}');
      }
      if (req.url == 'https://api.bgm.tv/v0/me') {
        return jsonResponse(200, {'username': 'alice'});
      }
      if (req.url.startsWith(
        'https://api.bgm.tv/v0/users/alice/collections?subject_type=2&type=3&limit=50&offset=0',
      )) {
        expect(req.headers['Authorization'], 'Bearer tok');
        return jsonResponse(200, {
          'data': [
            {
              'subject_id': 100,
              'ep_status': 8,
              'rate': 0,
              'updated_at': '2024-01-02T03:04:05.000Z',
              'subject': {'name_cn': '番甲', 'name': 'A', 'eps': 12},
            },
          ],
          'total': 1,
        });
      }
      if (req.url.startsWith(
        'https://api.bgm.tv/v0/users/alice/collections?subject_type=2&type=',
      )) {
        return jsonResponse(200, {'data': <dynamic>[], 'total': 0});
      }
      return networkError(req);
    });
    final collFile = w(env.home, 'data', 'bangumi-collections.json');
    putJson(collFile, {
      'fetched': 1,
      'map': {
        'old': {'type': 3},
      },
    });
    env.svc.loadCache();

    final r = await env.svc.fetchCollections();
    expect(r, {
      'ok': true,
      'total': 1,
      'username': 'alice',
      'source': 'v0 API 代理',
    });
    final saved = readJsonMap(collFile);
    expect(saved['username'], 'alice');
    expect((saved['map'] as Map).keys.toList(), ['100']);
    expect((saved['map'] as Map)['100'], {
      'type': 3,
      'epStatus': 8,
      'rate': 0,
      'updatedAt': '2024-01-02T03:04:05.000Z',
      'name': '番甲',
      'eps': 12,
    });
    expect(File('$collFile.bak').existsSync(), true);
    expect(
      (readJsonMap('$collFile.bak')['map'] as Map).keys.toList(),
      ['old'],
    );
    expect(env.tx.urls.any((u) => u.contains('next.')), false);

    // B) 无代理且接口失败 → 保留旧数据
    final env2 = makeCollEnv(base, (req) async {
      if (req.url.startsWith('https://next.bangumi.vip/')) {
        return textResponse(500, 'err');
      }
      return networkError(req);
    });
    final collFile2 = w(env2.home, 'data', 'bangumi-collections.json');
    final oldContent = {
      'username': 'old',
      'fetched': 1,
      'map': {
        '1': {'type': 3},
      },
    };
    putJson(collFile2, oldContent);
    env2.svc.loadCache();
    final r2 = await env2.svc.fetchCollections();
    expect(r2['ok'], false);
    expect(
      r2['error'],
      'Bangumi 收藏同步未完成，已保留旧数据：Bangumi 当前不可达（镜像和代理都不通）',
    );
    expect(env2.svc.collMap.keys.toList(), ['1']);
    expect(readJsonMap(collFile2), oldContent);
    expect(
      env2.logs.join('\n'),
      contains('保留旧数据 1 条'),
    );

    // C) 令牌缺失
    final env3 = makeCollEnv(base, networkError, token: '');
    final r3 = await env3.svc.fetchCollections();
    expect(r3, {'ok': false, 'error': '请在软件设置中填写 Bangumi 令牌'});

    // D) commitCollections 空数据保护
    final env4 = makeCollEnv(base, networkError);
    final collFile4 = w(env4.home, 'data', 'bangumi-collections.json');
    putJson(collFile4, {
      'username': 'u',
      'fetched': 1,
      'map': {
        '9': {'type': 2},
      },
    });
    env4.svc.loadCache();
    final r4 = env4.svc.commitCollections({}, 0, 'u', '测试');
    expect(r4, {'ok': false, 'error': 'Bangumi 返回 0 条收藏，已保留旧数据'});
    expect(env4.svc.collMap.keys.toList(), ['9']);
    expect(env4.logs.join('\n'), contains('Bangumi 返回 0 条收藏（测试），保留旧数据 1 条'));
  });

  test('pushBgmType：代理优先 v0（成功/拒绝），无代理走 next（成功/429/限流封禁）', () async {
    // A) 代理 + v0
    var reject = false;
    final env = makeCollEnv(base, (req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/1') {
        return textResponse(200, '{"id":1}');
      }
      if (req.url == 'https://api.bgm.tv/v0/users/-/collections/100') {
        expect(req.headers['Authorization'], 'Bearer tok');
        if (req.method == 'DELETE') return textResponse(204, '');
        expect(req.method, 'POST');
        expect(jsonDecode(req.body!), {'type': 2});
        if (reject) {
          return jsonResponse(200, {'title': 'Bad Request', 'description': '无效状态'});
        }
        return textResponse(200, '');
      }
      return networkError(req);
    });
    expect(await env.svc.pushBgmType(100, 2), {'ok': true, 'source': 'v0 代理'});
    expect(await env.svc.pushBgmType(100, 0), {'ok': true, 'source': 'v0 代理'});
    reject = true;
    expect(await env.svc.pushBgmType(100, 2), {
      'ok': false,
      'error': 'Bangumi 拒绝：无效状态',
    });
    expect(env.tx.urls.any((u) => u.contains('next.')), false);

    // B) 无代理 → next API
    var nextMode = 'ok';
    final env2 = makeCollEnv(base, (req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return networkError(req);
      }
      if (req.url.startsWith('https://next.bangumi.vip/p1/collections/subjects/')) {
        expect(req.method, 'PUT');
        expect(req.proxy, isNull);
        if (nextMode == 'ok') return textResponse(200, '');
        return jsonResponse(429, {});
      }
      return networkError(req);
    });
    expect(await env2.svc.pushBgmType(100, 2), {'ok': true, 'source': 'next'});
    // 第二次写入需等待镜像限速间隔（7000ms）
    expect(await env2.svc.pushBgmType(100, 2), {'ok': true, 'source': 'next'});
    expect(env2.delays, [const Duration(milliseconds: 7000)]);

    nextMode = '429';
    final r429 = await env2.svc.pushBgmType(101, 2);
    expect(r429, {
      'ok': false,
      'rateLimited': true,
      'error': '镜像写入限流（429），请稍后再试',
    });
    final before = env2.tx.requests.length;
    nextMode = 'ok';
    final blocked = await env2.svc.pushBgmType(102, 2);
    expect(blocked['ok'], false);
    expect(blocked['rateLimited'], true);
    expect(blocked['error'], 'Bangumi 写入限流，约 60 秒后再试');
    expect(env2.tx.requests.length, before); // 被封禁期间不发请求
    env2.clock.advance(61000);
    final after = await env2.svc.pushBgmType(102, 2);
    expect(after, {'ok': true, 'source': 'next'});

    // C) 无代理取消收藏（v0 需要代理）→ 失败
    final rCancel = await env2.svc.pushBgmType(102, 0);
    expect(rCancel['ok'], false);
    expect(rCancel['error'], 'Bangumi 请求失败（代理和镜像都不通）');
  });

  test('setBgmState 与 pushShowToBangumi：更新收藏缓存、动作日志与不降级判断', () async {
    final env = makeCollEnv(base, (req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/1') {
        return textResponse(200, '{"id":1}');
      }
      if (req.url == 'https://api.bgm.tv/v0/users/-/collections/100') {
        if (req.method == 'DELETE') {
          return textResponse(204, '');
        }
        expect(jsonDecode(req.body!).keys.toList(), ['type']);
        return textResponse(200, '');
      }
      return networkError(req);
    });
    final showDir = w(env.home, 'media', '番甲');
    Directory(showDir).createSync(recursive: true);
    putJson(w(env.home, 'data', 'library.json'), {
      'shows': [
        {'id': 'show1', 'title': '番甲', 'dir': showDir, 'episodes': <dynamic>[]},
      ],
    });
    putJson(w(env.home, 'data', 'meta.json'), {
      'show1': {'bgmId': 100, 'title': '番甲'},
      'show2': {'title': '无匹配'},
    });
    final collFile = w(env.home, 'data', 'bangumi-collections.json');
    putJson(collFile, {
      'username': 'u',
      'fetched': 1,
      'map': {
        '100': {
          'type': 3,
          'epStatus': 0,
          'rate': 0,
          'updatedAt': 'old',
          'name': 'old',
        },
      },
    });
    env.svc.loadCache();

    final show = env.store.findShowAny('show1')!;
    final meta = env.store.readMeta();

    final r = await env.svc.setBgmState(show, meta, 2);
    expect(r, {'ok': true, 'type': 2, 'label': '看过'});
    final saved = readJsonMap(collFile);
    final entry = (saved['map'] as Map)['100'] as Map;
    expect(entry['type'], 2);
    expect(entry['name'], '番甲');
    expect(entry['epStatus'], 0);
    expect(
      entry['updatedAt'],
      DateTime.fromMillisecondsSinceEpoch(
        env.clock.ms,
        isUtc: true,
      ).toIso8601String(),
    );
    var actionLog = readJsonAny(w(env.home, 'data', 'actions-log.json')) as List;
    expect(actionLog.length, 1);
    expect(actionLog.last['action'], 'bangumi-state');
    expect(actionLog.last['show'], '番甲');
    expect(actionLog.last['bgmId'], 100);
    expect(actionLog.last['type'], 2);

    expect(await env.svc.setBgmState(show, meta, 9), {
      'ok': false,
      'error': '无效的状态',
    });
    final unmatched = Show(id: 'show2', title: '乙', dir: showDir);
    expect(await env.svc.setBgmState(unmatched, meta, 2), {
      'ok': false,
      'error': '这部番还没匹配到 Bangumi 条目',
    });

    final c = await env.svc.setBgmState(show, meta, 0);
    expect(c, {'ok': true, 'type': 0, 'label': '取消收藏'});
    expect((readJsonMap(collFile)['map'] as Map).containsKey('100'), false);

    // ---- pushShowToBangumi ----
    putJson(collFile, {
      'username': 'u',
      'fetched': 1,
      'map': {
        '100': {'type': 3, 'name': '番甲'},
      },
    });
    env.svc.loadCache();
    final finished = Show(id: 'show1', title: '番甲', dir: showDir)
      ..primaryCount = 2
      ..finishedCount = 2
      ..watchedCount = 2;
    final p1 = await env.svc.pushShowToBangumi(finished, meta);
    expect(p1, {
      'ok': true,
      'updated': {'type': 2},
      'typeLabel': '看过',
    });
    expect(((readJsonMap(collFile)['map'] as Map)['100'] as Map)['type'], 2);
    actionLog = readJsonAny(w(env.home, 'data', 'actions-log.json')) as List;
    expect(actionLog.last['action'], 'bangumi-push');
    expect(actionLog.last['body'], {'type': 2});

    final p2 = await env.svc.pushShowToBangumi(finished, meta);
    expect(p2, {
      'ok': true,
      'skipped': true,
      'msg': 'Bangumi 状态已是最新，无需更新',
    });

    // 未看完（在看）→ 手动推送会覆盖为「在看」
    final watching = Show(id: 'show1', title: '番甲', dir: showDir)
      ..primaryCount = 2
      ..finishedCount = 1
      ..watchedCount = 1;
    final p3 = await env.svc.pushShowToBangumi(watching, meta);
    expect(p3, {
      'ok': true,
      'updated': {'type': 3},
      'typeLabel': '在看',
    });
    final p4 = await env.svc.pushShowToBangumi(watching, meta);
    expect(p4['skipped'], true);

    final unwatched = Show(id: 'show1', title: '番甲', dir: showDir)
      ..primaryCount = 2
      ..finishedCount = 0
      ..watchedCount = 0;
    expect(await env.svc.pushShowToBangumi(unwatched, meta), {
      'ok': false,
      'error': '本地还没有观看记录，无需推送',
    });

    final noMetaShow = Show(id: 'show2', title: '乙', dir: showDir);
    expect(await env.svc.pushShowToBangumi(noMetaShow, meta), {
      'ok': false,
      'error': '这部番还没匹配到 Bangumi 条目，请先修正匹配',
    });

    // 无代理时取消收藏 → 提示需要代理
    final envNoProxy = makeCollEnv(base, networkError);
    final showDir2 = w(envNoProxy.home, 'media', '番乙');
    Directory(showDir2).createSync(recursive: true);
    putJson(w(envNoProxy.home, 'data', 'library.json'), {
      'shows': [
        {'id': 'show1', 'title': '番乙', 'dir': showDir2, 'episodes': <dynamic>[]},
      ],
    });
    putJson(w(envNoProxy.home, 'data', 'meta.json'), {
      'show1': {'bgmId': 100, 'title': '番乙'},
    });
    final show2 = envNoProxy.store.findShowAny('show1')!;
    expect(
      await envNoProxy.svc.setBgmState(show2, envNoProxy.store.readMeta(), 0),
      {'ok': false, 'error': '取消收藏暂不可用：旧接口需要代理，代理恢复后再试'},
    );
  });

  test('startBgmBatch：跳过未匹配、成功/失败统计、错误保留最近 5 条、取消剩余', () async {
    final env = makeCollEnv(base, (req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return networkError(req);
      }
      if (req.url == 'https://next.bangumi.vip/p1/collections/subjects/101') {
        return textResponse(200, '');
      }
      if (req.url == 'https://next.bangumi.vip/p1/collections/subjects/102') {
        return textResponse(500, 'fail');
      }
      return networkError(req);
    });
    final media = w(env.home, 'media');
    putJson(w(env.home, 'data', 'library.json'), {
      'shows': [
        {'id': 's1', 'title': '甲', 'dir': w(media, 'a'), 'episodes': <dynamic>[]},
        {'id': 's2', 'title': '乙', 'dir': w(media, 'b'), 'episodes': <dynamic>[]},
        {'id': 's3', 'title': '丙', 'dir': w(media, 'c'), 'episodes': <dynamic>[]},
      ],
    });
    putJson(w(env.home, 'data', 'meta.json'), {
      's1': {'bgmId': 101, 'title': '甲'},
      's2': {'bgmId': 102, 'title': '乙'},
    });
    final updates = <Map<String, dynamic>>[];
    env.svc.onBatchUpdate = updates.add;

    final start = await env.svc.startBgmBatch(['s1', 's2', 's3', 'missing'], 2);
    expect(start['ok'], true);
    final jobInfo = start['job'] as Map;
    expect(jobInfo['type'], 2);
    expect(jobInfo['total'], 2);
    expect((jobInfo['skipped'] as List).length, 2);

    await waitJobDone(env.svc);
    final job = env.svc.batchStatus()['job'] as Map;
    expect(job['running'], false);
    expect(job['total'], 2);
    expect(job['done'], 2);
    expect(job['ok'], 1);
    expect(job['failed'], 1);
    expect(job['skipped'], 2);
    expect(job['cancel'], false);
    expect(job['current'], '');
    expect(job['finishedAt'], isNotNull);
    expect(job['errors'], ['乙：Bangumi 请求失败（代理和镜像都不通）']);

    final saved = readJsonMap(w(env.home, 'data', 'bangumi-collections.json'));
    final entry = (saved['map'] as Map)['101'] as Map;
    expect(entry['type'], 2);
    expect(entry['name'], '甲');
    final logList = readJsonAny(w(env.home, 'data', 'actions-log.json')) as List;
    expect(logList.last['action'], 'bangumi-batch');
    expect(logList.last['type'], 2);
    expect(logList.last['total'], 2);
    expect(logList.last['ok'], 1);
    expect(logList.last['failed'], 1);
    expect(logList.last['skipped'], 2);
    expect(logList.last['cancelled'], false);
    expect(updates.isNotEmpty, true);

    // 错误最多保留 5 条：5 个失败 + 1 个成功
    final env2 = makeCollEnv(base, (req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return networkError(req);
      }
      if (req.url.startsWith('https://next.bangumi.vip/p1/collections/subjects/')) {
        return textResponse(500, 'fail');
      }
      return networkError(req);
    });
    final shows = <Map<String, dynamic>>[];
    final metaMap = <String, dynamic>{};
    final ids = <String>[];
    for (var i = 0; i < 6; i++) {
      final id = 'x$i';
      ids.add(id);
      shows.add({'id': id, 'title': '番$i', 'dir': w(media, id), 'episodes': <dynamic>[]});
      metaMap[id] = {'bgmId': 500 + i, 'title': '番$i'};
    }
    putJson(w(env2.home, 'data', 'library.json'), {'shows': shows});
    putJson(w(env2.home, 'data', 'meta.json'), metaMap);
    await env2.svc.startBgmBatch(ids, 2);
    await waitJobDone(env2.svc);
    final job2 = env2.svc.batchStatus()['job'] as Map;
    expect(job2['failed'], 6);
    expect((job2['errors'] as List).length, 5);
    expect((job2['errors'] as List).first, contains('番1：'));

    // 取消剩余：进行中再次启动被拒绝，cancel 后不再处理后续条目
    final gate = Completer<void>();
    var started = false;
    final env3 = makeCollEnv(base, (req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return networkError(req);
      }
      if (req.url == 'https://next.bangumi.vip/p1/collections/subjects/201') {
        started = true;
        await gate.future;
        return textResponse(200, '');
      }
      if (req.url == 'https://next.bangumi.vip/p1/collections/subjects/202') {
        return textResponse(200, '');
      }
      return networkError(req);
    });
    putJson(w(env3.home, 'data', 'library.json'), {
      'shows': [
        {'id': 'b1', 'title': '甲', 'dir': w(media, 'b1'), 'episodes': <dynamic>[]},
        {'id': 'b2', 'title': '乙', 'dir': w(media, 'b2'), 'episodes': <dynamic>[]},
      ],
    });
    putJson(w(env3.home, 'data', 'meta.json'), {
      'b1': {'bgmId': 201, 'title': '甲'},
      'b2': {'bgmId': 202, 'title': '乙'},
    });
    final s3 = await env3.svc.startBgmBatch(['b1', 'b2'], 3);
    expect(s3['ok'], true);
    final waitStart = DateTime.now().add(const Duration(seconds: 3));
    while (!started && DateTime.now().isBefore(waitStart)) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(started, true);
    final again = await env3.svc.startBgmBatch(['b1'], 3);
    expect(again, {'ok': false, 'error': '已有批量任务在进行中，请等它完成'});
    expect(env3.svc.batchCancel(), {'ok': true});
    gate.complete();
    await waitJobDone(env3.svc);
    final job3 = env3.svc.batchStatus()['job'] as Map;
    expect(job3['cancel'], true);
    expect(job3['done'], 1);
    expect(job3['ok'], 1);
    expect(
      env3.tx.urls.contains('https://next.bangumi.vip/p1/collections/subjects/202'),
      false,
    );
    final log3 = readJsonAny(w(env3.home, 'data', 'actions-log.json')) as List;
    expect(log3.last['cancelled'], true);

    // 无选中项 / 无效状态
    expect(await env3.svc.startBgmBatch(<dynamic>[], 2), {'ok': false, 'error': '没有选中番剧'});
    expect(await env3.svc.startBgmBatch(['b1'], 9), {'ok': false, 'error': '无效的状态'});
  });

  test('autoSyncBangumi：本地更新则推送、状态一致/未看完不降级则跳过', () async {
    final home = w(base.path, 'auto-home');
    final media = w(home, 'media');
    final showDir = w(media, '正追', '番甲');
    Directory(w(home, 'data')).createSync(recursive: true);
    Directory(showDir).createSync(recursive: true);
    final ep1 = w(showDir, '01.mkv');
    final ep2 = w(showDir, '02.mkv');
    File(ep1).writeAsStringSync('1');
    File(ep2).writeAsStringSync('2');
    putJson(w(home, 'data', 'settings.json'), {
      'roots': [
        {'id': 'r1', 'name': '正追', 'path': w(media, '正追'), 'tag': '正剧'},
      ],
      'mpv': '',
      'proxy': '',
      'bangumiToken': 'tok',
      'autoSync': true,
    });
    putJson(w(home, 'data', 'library.json'), {
      'shows': [
        {
          'id': 's1',
          'title': '番甲',
          'dir': showDir,
          'root': '正追',
          'tag': '正剧',
          'episodes': [
            {'path': ep1, 'file': '01.mkv', 'name': '01.mkv', 'num': 1},
            {'path': ep2, 'file': '02.mkv', 'name': '02.mkv', 'num': 2},
          ],
        },
      ],
    });
    putJson(w(home, 'data', 'meta.json'), {
      's1': {'bgmId': 900, 'title': '番甲'},
    });
    final collFile = w(home, 'data', 'bangumi-collections.json');
    final localSec = 1700000000; // 2023-11-14T22:13:20Z
    putJson(collFile, {
      'username': 'u',
      'fetched': 1,
      'map': {
        '900': {
          'type': 3,
          'name': '番甲',
          'updatedAt': '2023-11-01T00:00:00.000Z',
        },
      },
    });

    var interestType = 3;
    var bgmUpdatedSec = localSec - 86400;
    var putCalls = 0;
    final clock = FakeClock(localSec * 1000);
    final logs = <String>[];
    final paths = AppPaths(home);
    final settings = SettingsService(
      home,
      environment: const {
        'BANGUMI_TOKEN': '',
        'ANIME_LIBRARY_PORT': '',
        'ANIME_LIBRARY_HOME': '',
      },
    );
    final tx = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return networkError(req);
      }
      if (req.url.startsWith(
        'https://next.bangumi.vip/p1/collections/subjects?limit=100&offset=0',
      )) {
        return jsonResponse(200, {
          'data': [
            {
              'id': 900,
              'type': 2,
              'nameCN': '番甲',
              'eps': 2,
              'interest': {
                'type': interestType,
                'epStatus': 0,
                'rate': 0,
                'updatedAt': bgmUpdatedSec,
              },
            },
          ],
          'total': 1,
        });
      }
      if (req.url == 'https://next.bangumi.vip/p1/me') {
        return jsonResponse(200, {'username': 'tester'});
      }
      if (req.url == 'https://next.bangumi.vip/p1/collections/subjects/900') {
        putCalls++;
        interestType = (jsonDecode(req.body!) as Map)['type'] as int;
        bgmUpdatedSec = localSec;
        return textResponse(200, '');
      }
      return networkError(req);
    });
    final net = BangumiNetwork(
      transport: tx,
      coversDir: w(home, 'covers'),
      proxy: '',
      token: 'tok',
      log: logs.add,
      clock: clock.call,
    );
    final store = LibraryStore(paths: paths, settings: settings, log: logs.add);
    final svc = CollectionsService(
      net: net,
      store: store,
      paths: paths,
      log: logs.add,
      clock: clock.call,
      delay: (d) async {
        clock.advance(d.inMilliseconds);
      },
    );
    svc.loadCache();

    // 写入进度：两集都看完 → 本地比 Bangumi 新 → 推送「看过」
    putJson(w(home, 'data', 'progress.json'), {
      ep1: {'d': 100, 'p': 95, 't': localSec, 'done': true, 'plays': 1},
      ep2: {'d': 100, 'p': 95, 't': localSec, 'done': true, 'plays': 1},
    });
    final r = await svc.autoSyncBangumi();
    expect(r['ok'], true);
    expect(r['pushed'], 1);
    expect(r['list'], ['番甲 → 看过']);
    expect(r['errors'], isEmpty);
    expect(putCalls, 1);
    expect(
      ((readJsonMap(collFile)['map'] as Map)['900'] as Map)['type'],
      2,
    );
    final logList = readJsonAny(w(home, 'data', 'actions-log.json')) as List;
    expect(logList.last['action'], 'bangumi-auto-sync');
    expect(logList.last['pushed'], ['番甲 → 看过']);

    // 状态已一致 → 不再推送
    final r2 = await svc.autoSyncBangumi();
    expect(r2['pushed'], 0);
    expect(putCalls, 1);

    // Bangumi 更新时间比本地新 → 以 Bangumi 为准
    bgmUpdatedSec = localSec + 3600;
    interestType = 3;
    final r3 = await svc.autoSyncBangumi();
    expect(r3['pushed'], 0);
    expect(putCalls, 1);

    // 本地只看了一集（在看），Bangumi 已标记看过 → 不降级
    bgmUpdatedSec = localSec - 3600;
    interestType = 2;
    putJson(w(home, 'data', 'progress.json'), {
      ep1: {'d': 100, 'p': 95, 't': localSec, 'done': true, 'plays': 1},
    });
    final r4 = await svc.autoSyncBangumi();
    expect(r4['ok'], true);
    expect(r4['pushed'], 0);
    expect(putCalls, 1);

    // 本地没看过 → 不动
    putJson(w(home, 'data', 'progress.json'), <String, dynamic>{});
    final r5 = await svc.autoSyncBangumi();
    expect(r5['pushed'], 0);
    expect(putCalls, 1);
  });
}
