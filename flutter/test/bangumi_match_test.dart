import 'dart:io';

import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/data/bangumi/bangumi_match_service.dart';
import 'package:anime_library/data/json_store.dart';
import 'package:anime_library/data/library/library_store.dart';
import 'package:anime_library/data/models.dart';
import 'package:anime_library/data/network/bangumi_network.dart';
import 'package:anime_library/data/network/http_transport.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_transport.dart';

class MatchEnv {
  MatchEnv({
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
  final BangumiMatchService svc;
  final List<Map<String, dynamic>> events = [];
}

MatchEnv makeMatchEnv(
  Directory base,
  Future<HttpResponse> Function(HttpRequestSpec) handler, {
  String dir = 'home',
  String proxy = 'http://p:1',
  String token = 'tok',
}) {
  final home = w(base.path, dir);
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
  final svc = BangumiMatchService(
    net: net,
    store: store,
    log: logs.add,
    delay: (d) async {
      delays.add(d);
    },
    clock: clock.call,
    environment: const {},
  );
  final env = MatchEnv(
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
  svc.onLibraryChanged = env.events.add;
  return env;
}

/// 代理在线：gstatic 204 + Bangumi 原站探测 200。
Future<HttpResponse> viaProxy(HttpRequestSpec req) async {
  if (req.url == 'https://www.gstatic.com/generate_204') {
    return jsonResponse(204, null);
  }
  if (req.url == 'https://api.bgm.tv/v0/subjects/1') {
    return textResponse(200, '{"id":1}');
  }
  return networkError(req);
}

String coverName(String showId, String imgUrl) =>
    '${sha1Hex('$showId$imgUrl').substring(0, 16)}.jpg';

void main() {
  late Directory base;

  setUp(() {
    base = Directory.systemTemp.createTempSync('anime_match_test_');
  });

  tearDown(() {
    try {
      base.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('seasonNumber：第N季 / 中文数字 / S1 / Season 1', () {
    expect(seasonNumber('测试番 第二季'), 2);
    expect(seasonNumber('第3季'), 3);
    expect(seasonNumber('第 10 季'), 10);
    expect(seasonNumber('第11季'), 11);
    expect(seasonNumber('测试番 S2'), 2);
    expect(seasonNumber('S01'), 1);
    expect(seasonNumber('Test Season 4'), 4);
    expect(seasonNumber('season3'), 3);
    expect(seasonNumber('测试番 第0季'), 0);
    expect(seasonNumber('测试番'), 0);
    expect(seasonNumber(''), 0);
    expect(seasonNumber(null), 0);
    expect(seasonNumber('S2 第1季'), 1);
  });

  test('fetchFromBangumi：搜索 → 详情 → 写 meta 与封面；无结果/阈值不足返回 false', () async {
    const img = 'https://lain.bgm.tv/pic/cover/l/x.jpg';
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {
          'list': [
            {
              'id': 100,
              'name': 'Sousou no Frieren',
              'name_cn': '葬送的芙莉莲',
              'air_date': '2023-09-29',
              'rating': {'score': 9.0},
              'images': {
                'large': img,
                'common': 'https://lain.bgm.tv/pic/cover/c/x.jpg',
              },
              'eps': 28,
            },
          ],
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/100') {
        expect(req.headers['Authorization'], 'Bearer tok');
        return jsonResponse(200, {
          'id': 100,
          'date': '2023-09-29',
          'tags': [
            {'name': '奇幻'},
            {'name': '冒险'},
          ],
        });
      }
      if (req.url == img) return bytesResponse(200, const [], fill: 2000);
      return viaProxy(req);
    });

    final meta = <String, dynamic>{};
    final show = Show(id: 's1', title: '葬送的芙莉莲', dir: '');
    expect(await env.svc.fetchFromBangumi(show, meta), true);
    final m = meta['s1'] as Map;
    expect(m['source'], 'bangumi');
    expect(m['bgmId'], 100);
    expect(m['title'], '葬送的芙莉莲');
    expect(m['nameJp'], 'Sousou no Frieren');
    expect(m['cover'], coverName('s1', img));
    expect(File(w(env.home, 'covers', coverName('s1', img))).existsSync(), true);
    expect(m['rating'], 9.0);
    expect(m['date'], '2023-09-29');
    expect(m['tags'], ['奇幻', '冒险']);
    expect(m['url'], 'https://bgm.tv/subject/100');
    expect(m['matchScore'], 1.0);
    expect(m['matchQuery'], isNotEmpty);
    expect(m['needConfirm'], false);
    expect((readJsonMap(w(env.home, 'data', 'meta.json'))['s1'] as Map)['bgmId'], 100);

    final searchReq = env.tx.requests.firstWhere(
      (r) => r.url.contains('/search/subject/'),
    );
    expect(searchReq.proxy, 'http://p:1');
    expect(
      searchReq.url.contains(Uri.encodeComponent('葬送的芙莉莲')),
      true,
    );

    // 搜索无结果
    final env2 = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {'list': <dynamic>[]});
      }
      return viaProxy(req);
    }, dir: 'home2');
    expect(
      await env2.svc.fetchFromBangumi(
        Show(id: 's1', title: '没有这个番', dir: ''),
        <String, dynamic>{},
      ),
      false,
    );
    expect(File(w(env2.home, 'data', 'meta.json')).existsSync(), false);

    // 低分候选 + minScore 阈值不足
    final env3 = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {
          'list': [
            {
              'id': 100,
              'name': 'Sousou no Frieren',
              'name_cn': '葬送的芙莉莲',
              'images': {'large': img},
            },
          ],
        });
      }
      return viaProxy(req);
    }, dir: 'home3');
    final meta3 = <String, dynamic>{};
    expect(
      await env3.svc.fetchFromBangumi(
        Show(id: 's1', title: 'ZZZ', dir: ''),
        meta3,
        minScore: 0.99,
      ),
      false,
    );
    expect(meta3, isEmpty);
  });

  test('fetchFromDanmaku：命中写封面、无结果写 noresult、网络失败静默', () async {
    const img = 'https://img.example/1.jpg';
    final env = makeMatchEnv(base, (req) async {
      if (req.url ==
          'https://danmaku-api.152468.xyz/api/v2/search/anime?keyword=${Uri.encodeComponent('测试番')}') {
        return jsonResponse(200, {
          'animes': [
            {
              'animeId': 12345,
              'animeTitle': '测试番',
              'imageUrl': img,
              'rating': 8.5,
            },
          ],
        });
      }
      if (req.url == img) return bytesResponse(200, const [], fill: 1500);
      return networkError(req);
    });
    final meta = <String, dynamic>{};
    await env.svc.fetchFromDanmaku(Show(id: 's1', title: '测试番', dir: ''), meta);
    final m = meta['s1'] as Map;
    expect(m, {
      'source': 'dandanplay',
      'bgmId': 12345,
      'title': '测试番',
      'cover': coverName('s1', img),
      'rating': 8.5,
      'matchScore': 1.0,
      'needConfirm': false,
    });
    final coverFile = File(w(env.home, 'covers', coverName('s1', img)));
    expect(coverFile.existsSync(), true);
    expect(coverFile.lengthSync(), 1500);
    expect((readJsonMap(w(env.home, 'data', 'meta.json'))['s1'] as Map)['bgmId'], 12345);

    // 无结果
    final env2 = makeMatchEnv(
      base,
      (req) async => jsonResponse(200, {'animes': <dynamic>[]}),
      dir: 'home2',
    );
    final meta2 = <String, dynamic>{};
    await env2.svc.fetchFromDanmaku(
      Show(id: 's1', title: '找不到', dir: ''),
      meta2,
    );
    expect(meta2['s1'], {'tried': '找不到', 'noresult': true});
    expect(
      (readJsonMap(w(env2.home, 'data', 'meta.json'))['s1'] as Map)['noresult'],
      true,
    );

    // 网络失败：不抛异常、不写 meta
    final env3 = makeMatchEnv(base, networkError, dir: 'home3');
    final meta3 = <String, dynamic>{};
    await env3.svc.fetchFromDanmaku(
      Show(id: 's1', title: '测试番', dir: ''),
      meta3,
    );
    expect(meta3, isEmpty);
  });

  test('fetchMetaForShow：主机不可用不写 noresult；有结果缓存后跳过；封面存在跳过', () async {
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://danmaku-api.152468.xyz/')) {
        return jsonResponse(200, {'animes': <dynamic>[]});
      }
      return networkError(req);
    });
    final meta = <String, dynamic>{};
    final show = Show(id: 's1', title: '番甲', dir: '');
    await env.svc.fetchMetaForShow(show, meta);
    // Bangumi 主机不可用只是暂时网络问题：不缓存 noresult，后续扫描会重试
    expect(meta, isEmpty);
    expect(env.tx.urls.any((u) => u.contains('danmaku-api')), true);
    expect(env.tx.urls.any((u) => u.contains('api.bgm.tv/search')), false);

    // Bangumi 可用但确实无结果 → 写 noresult；再次调用不再发请求
    final envBgm = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://danmaku-api.152468.xyz/')) {
        return jsonResponse(200, {'animes': <dynamic>[]});
      }
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {'list': <dynamic>[]});
      }
      return viaProxy(req);
    }, dir: 'home-bgm');
    final metaBgm = <String, dynamic>{};
    await envBgm.svc.fetchMetaForShow(show, metaBgm);
    expect(metaBgm['s1'], {'tried': '番甲', 'noresult': true});
    expect(envBgm.tx.urls.any((u) => u.contains('api.bgm.tv/search')), true);
    final n1 = envBgm.tx.requests.length;
    await envBgm.svc.fetchMetaForShow(show, metaBgm);
    expect(envBgm.tx.requests.length, n1);

    // meta 已有封面且封面文件存在 → 跳过
    final coverFile = File(w(envBgm.home, 'covers', 'exists.jpg'));
    coverFile.writeAsBytesSync(List<int>.filled(32, 3));
    metaBgm['s2'] = {'cover': 'exists.jpg', 'title': '番乙'};
    final n2 = envBgm.tx.requests.length;
    await envBgm.svc.fetchMetaForShow(
      Show(id: 's2', title: '番乙', dir: ''),
      metaBgm,
    );
    expect(envBgm.tx.requests.length, n2);
  });

  test('fetchSubjectDetail / fetchRelations：重试一次、过滤非动画关联、写缓存', () async {
    var detailCalls = 0;
    final env = makeMatchEnv(base, (req) async {
      if (req.url == 'https://api.bgm.tv/v0/subjects/77') {
        detailCalls++;
        if (detailCalls == 1) return jsonResponse(200, {'name': 'no id'});
        return jsonResponse(200, {'id': 77, 'name': '测试详情'});
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/88/subjects') {
        return jsonResponse(200, [
          {'id': 1, 'type': 2, 'relation': '续集', 'name': 'S2'},
          {'id': 2, 'type': 1, 'relation': '续集', 'name': 'Book'},
          {'id': 3, 'type': 2, 'relation': '角色出演', 'name': 'X'},
          {'id': 4, 'type': 2, 'relation': '片头曲', 'name': 'OP'},
          {'id': 5, 'type': 2, 'relation': '前传', 'name': 'S0'},
          {'id': 6, 'type': 2, 'relation': '原声带', 'name': 'OST'},
        ]);
      }
      return viaProxy(req);
    });

    final d = await env.svc.fetchSubjectDetail(77);
    expect(d, {'id': 77, 'name': '测试详情'});
    expect(detailCalls, 2);
    expect(env.delays.contains(const Duration(milliseconds: 400)), true);
    await env.svc.fetchSubjectDetail('77');
    expect(detailCalls, 2); // 命中缓存

    final rels = await env.svc.fetchRelations(88);
    expect(rels.map((e) => e['id']).toList(), [1, 5]);
    expect(env.delays.contains(const Duration(milliseconds: 80)), true);
    final count = env.tx.requests.length;
    final rels2 = await env.svc.fetchRelations('88');
    expect(rels2.length, 2);
    expect(env.tx.requests.length, count);

    // 详情始终失败 → null（并重试一次）
    var badCalls = 0;
    final env2 = makeMatchEnv(base, (req) async {
      if (req.url == 'https://api.bgm.tv/v0/subjects/999') {
        badCalls++;
        return jsonResponse(200, {'name': 'still no id'});
      }
      return viaProxy(req);
    }, dir: 'home2');
    expect(await env2.svc.fetchSubjectDetail(999), isNull);
    expect(badCalls, 2);
  });

  test('matchSplitViaBangumi：代理必需、普通条目匹配、剧场版平台校验', () async {
    const img300 = 'https://lain.bgm.tv/pic/300.jpg';
    const img301 = 'https://lain.bgm.tv/pic/301.jpg';
    var platform301 = 'TV';
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {
          'list': [
            {
              'id': 300,
              'name': 'Test Show',
              'name_cn': '测试番',
              'images': {'large': img300},
              'rating': {'score': 8.6},
              'air_date': '2022-01-01',
            },
            {
              'id': 301,
              'name': 'Test Movie',
              'name_cn': '测试番 剧场版',
              'images': {'large': img301},
              'rating': {'score': 8.8},
              'air_date': '2023-01-01',
              'eps': 1,
            },
          ],
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/300') {
        return jsonResponse(200, {
          'id': 300,
          'date': '2022-01-01',
          'tags': [
            {'name': '原创'},
          ],
          'platform': 'TV',
          'type': 2,
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/301') {
        return jsonResponse(200, {
          'id': 301,
          'date': '2023-01-01',
          'tags': <dynamic>[],
          'platform': platform301,
          'type': 2,
        });
      }
      if (req.url == img300 || req.url == img301) {
        return bytesResponse(200, const [], fill: 1500);
      }
      return viaProxy(req);
    });

    // 普通条目
    final meta = <String, dynamic>{};
    expect(
      await env.svc.matchSplitViaBangumi(Show(id: 'sp1', title: '测试番', dir: ''), meta),
      true,
    );
    final m = meta['sp1'] as Map;
    expect(m['source'], 'bangumi');
    expect(m['bgmId'], 300);
    expect(m['title'], '测试番');
    expect(m['nameJp'], 'Test Show');
    expect(m['cover'], coverName('sp1', img300));
    expect(m['rating'], 8.6);
    expect(m['date'], '2022-01-01');
    expect(m['tags'], ['原创']);
    expect(m['url'], 'https://bgm.tv/subject/300');
    expect(m['matchScore'], 1.0);
    expect(m['matchQuery'], '测试番');
    expect(m['needConfirm'], false);
    expect(File(w(env.home, 'covers', coverName('sp1', img300))).existsSync(), true);

    // 剧场版卡：命中条目详情 platform=TV → 拒绝
    Show movieShow(String id) => Show(
      id: id,
      title: '测试番 剧场版',
      dir: '',
    )
      ..orderLabel = '剧场版'
      ..subTitle = '剧场版';
    final metaTv = <String, dynamic>{};
    expect(await env.svc.matchSplitViaBangumi(movieShow('mv1'), metaTv), false);
    expect(metaTv, isEmpty);

    // platform=剧场版 → 接受
    platform301 = '剧场版';
    final metaMv = <String, dynamic>{};
    expect(await env.svc.matchSplitViaBangumi(movieShow('mv2'), metaMv), true);
    final mv = metaMv['mv2'] as Map;
    expect(mv['bgmId'], 301);
    expect(mv['title'], '测试番 剧场版');
    expect(mv['cover'], coverName('mv2', img301));
    expect(mv['matchScore'], 0.9);
    expect(mv['needConfirm'], false);
    expect(mv['matchQuery'], '剧场版');

    // 无代理：直接返回 false，不发搜索请求
    final envNo = makeMatchEnv(base, networkError, dir: 'home-no', proxy: '');
    final metaNo = <String, dynamic>{};
    expect(
      await envNo.svc.matchSplitViaBangumi(
        Show(id: 'sp1', title: '测试番', dir: ''),
        metaNo,
      ),
      false,
    );
    expect(envNo.tx.urls.any((u) => u.contains('/search/')), false);
    expect(metaNo, isEmpty);
  });

  test('fetchFromAniList：匹配 AniList 条目写入来源/标题/评分/日期/封面', () async {
    const img = 'https://s4.anilist.co/x.jpg';
    final env = makeMatchEnv(base, (req) async {
      if (req.url == 'https://graphql.anilist.co') {
        return jsonResponse(200, {
          'data': {
            'Page': {
              'media': [
                {
                  'id': 55,
                  'title': {
                    'romaji': 'Sousou no Frieren',
                    'native': '葬送のフリーレン',
                    'english': 'Frieren',
                  },
                  'coverImage': {'large': img},
                  'startDate': {'year': 2023, 'month': 9, 'day': 29},
                  'averageScore': 86,
                  'genres': ['Adventure', 'Drama'],
                  'format': 'TV',
                },
              ],
            },
          },
        });
      }
      if (req.url == img) return bytesResponse(200, const [], fill: 1500);
      return viaProxy(req);
    });
    final meta = <String, dynamic>{};
    final show = Show(id: 'an1', title: '葬送のフリーレン', dir: '');
    expect(await env.svc.fetchFromAniList(show, meta, null), true);
    final m = meta['an1'] as Map;
    expect(m['source'], 'anilist');
    expect(m['bgmId'], isNull);
    expect(m['anilistId'], 55);
    expect(m['title'], '葬送のフリーレン');
    expect(m['cover'], coverName('an1', img));
    expect(m['rating'], 8.6);
    expect(m['date'], '2023-09-29');
    expect(m['tags'], ['Adventure', 'Drama']);
    expect(m['matchScore'], 1.0);
    expect(m['needConfirm'], false);
  });

  test('fetchAllCovers：缺封面的抓取（弹弹play 无结果标记），已有封面跳过且不占延迟', () async {
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {'list': <dynamic>[]});
      }
      if (req.url.startsWith('https://danmaku-api.152468.xyz/')) {
        return jsonResponse(200, {'animes': <dynamic>[]});
      }
      return viaProxy(req);
    });
    putJson(w(env.home, 'data', 'library.json'), {
      'shows': [
        {'id': 's1', 'title': '甲番', 'dir': w(env.home, 'a'), 'episodes': <dynamic>[]},
        {'id': 's2', 'title': '乙番', 'dir': w(env.home, 'b'), 'episodes': <dynamic>[]},
      ],
    });
    putJson(w(env.home, 'data', 'meta.json'), {
      's2': {'cover': 'existing.jpg', 'title': '乙番', 'episodes': <dynamic>[]},
    });
    File(w(env.home, 'covers', 'existing.jpg')).writeAsBytesSync(
      List<int>.filled(32, 1),
    );
    await env.svc.fetchAllCovers();
    expect(env.svc.coverRunning, false);
    final saved = readJsonMap(w(env.home, 'data', 'meta.json'));
    expect((saved['s1'] as Map)['noresult'], true);
    expect(saved['s2'], {
      'cover': 'existing.jpg',
      'title': '乙番',
      'episodes': <dynamic>[],
    });
    expect(
      env.tx.urls.any((u) => u.contains(Uri.encodeComponent('乙番'))),
      false,
    );
    expect(
      env.delays.where((d) => d == const Duration(milliseconds: 350)).length,
      1,
    );
  });

  test('fetchAllCovers：新增番剧只等自己，重扫会重试 noresult 并成功匹配', () async {
    const img = 'https://lain.bgm.tv/pic/cover/l/new.jpg';
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {
          'list': [
            {
              'id': 552533,
              'name': '天幕のジャードゥーガル',
              'name_cn': '穹庐下的魔女',
              'images': {'large': img},
              'rating': {'score': 8.0},
              'air_date': '2026-01-01',
            },
          ],
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/552533') {
        return jsonResponse(200, {
          'id': 552533,
          'date': '2026-01-01',
          'tags': <dynamic>[],
        });
      }
      if (req.url == img) return bytesResponse(200, const [], fill: 1500);
      return viaProxy(req);
    });
    final shows = <Map<String, dynamic>>[];
    final meta = <String, dynamic>{};
    Directory(w(env.home, 'covers')).createSync(recursive: true);
    for (var i = 0; i < 40; i++) {
      final id = 'old$i';
      final cover = 'c$i.jpg';
      File(w(env.home, 'covers', cover)).writeAsBytesSync(
        List<int>.filled(32, 1),
      );
      shows.add({
        'id': id,
        'title': '旧番$i',
        'dir': w(env.home, 'm', '旧番$i'),
        'episodes': <dynamic>[],
      });
      meta[id] = {
        'source': 'bangumi',
        'bgmId': i + 1,
        'title': '旧番$i',
        'cover': cover,
        'episodes': <dynamic>[],
      };
    }
    shows.add({
      'id': 'new',
      'title': '穹庐下的魔女',
      'dir': w(env.home, 'm', '穹庐下的魔女'),
      'episodes': <dynamic>[],
    });
    meta['new'] = {'tried': '穹庐下的魔女', 'noresult': true};
    putJson(w(env.home, 'data', 'library.json'), {'shows': shows});
    putJson(w(env.home, 'data', 'meta.json'), meta);
    await env.svc.fetchAllCovers();
    final saved = readJsonMap(w(env.home, 'data', 'meta.json'));
    final m = saved['new'] as Map;
    expect(m['bgmId'], 552533);
    expect(m['title'], '穹庐下的魔女');
    expect(m.containsKey('noresult'), false);
    expect(
      env.delays.where((d) => d == const Duration(milliseconds: 350)).length,
      1,
    );
    expect(
      env.tx.urls.any((u) => u.contains(Uri.encodeComponent('旧番'))),
      false,
    );
  });

  test('fixBaseSeasonShows：按季号重配、fileSplit 写回系列字段、已匹配跳过', () async {
    const img = 'https://lain.bgm.tv/pic/500.jpg';
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {
          'list': [
            {
              'id': 500,
              'name_cn': '测试番 第二季',
              'name': 'Test S2',
              'images': {'large': img},
              'rating': {'score': 8.1},
              'air_date': '2021-04-01',
            },
            {
              'id': 501,
              'name_cn': '测试番 第三季',
              'name': 'Test S3',
              'images': {'large': 'https://lain.bgm.tv/pic/501.jpg'},
            },
            {
              'id': 502,
              'name_cn': '其他番',
              'name': 'Other',
              'images': {'large': 'https://lain.bgm.tv/pic/502.jpg'},
            },
          ],
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/500') {
        return jsonResponse(200, {
          'id': 500,
          'date': '2021-04-01',
          'tags': [
            {'name': '续作'},
          ],
        });
      }
      if (req.url == img) return bytesResponse(200, const [], fill: 1500);
      return viaProxy(req);
    });
    final lib = LibraryData(
      shows: [
        Show(id: 's1', title: '测试番 第二季', dir: ''),
        Show(id: 's2', title: '测试番 第1季', dir: ''),
      ],
    );
    final meta = <String, dynamic>{};
    await env.svc.fixBaseSeasonShows(lib, meta);
    final m = meta['s1'] as Map;
    expect(m['source'], 'bangumi');
    expect(m['bgmId'], 500);
    expect(m['title'], '测试番 第二季');
    expect(m['nameJp'], 'Test S2');
    expect(m['cover'], coverName('s1', img));
    expect(m['rating'], 8.1);
    expect(m['date'], '2021-04-01');
    expect(m['tags'], ['续作']);
    expect(m['url'], 'https://bgm.tv/subject/500');
    expect(m['matchScore'], 0.9);
    expect(m['needConfirm'], false);
    expect(m['seasonNo'], 2);
    expect(meta.containsKey('s2'), false);
    expect(
      (readJsonMap(w(env.home, 'data', 'meta.json'))['s1'] as Map)['bgmId'],
      500,
    );
    expect(env.delays.contains(const Duration(milliseconds: 200)), true);

    // 再跑一次：已匹配且一致 → 不再拉详情/封面；第1季跳过；不覆盖旧 meta
    final searches = env.tx.urls.where((u) => u.contains('/search/subject/')).length;
    final metaAgain = Map<String, dynamic>.from(meta);
    await env.svc.fixBaseSeasonShows(lib, metaAgain);
    final searchesAfter = env.tx.urls
        .where((u) => u.contains('/search/subject/'))
        .length;
    expect(searchesAfter - searches, 1);
    expect(
      env.tx.urls.last.contains(Uri.encodeComponent('测试番 第二季')),
      true,
    );
    expect(
      env.tx.urls.any((u) => u.contains(Uri.encodeComponent('测试番 第1季'))),
      false,
    );
    expect(
      env.tx.urls.where((u) => u == 'https://api.bgm.tv/v0/subjects/500').length,
      1,
    );
    expect(metaAgain['s1'], m);
  });

  test('resolveSeriesByRelations：用关联条目按季号对齐（第2季 → 第二部 TV）', () async {
    const img400 = 'https://lain.bgm.tv/pic/400.jpg';
    const img401 = 'https://lain.bgm.tv/pic/401.jpg';
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {
          'list': [
            {
              'id': 400,
              'name': 'Test A',
              'name_cn': '测试番',
              'air_date': '2020-01-01',
              'images': {'large': img400},
            },
          ],
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/400') {
        return jsonResponse(200, {
          'id': 400,
          'type': 2,
          'platform': 'TV',
          'eps': 12,
          'date': '2020-01-01',
          'name_cn': '测试番',
          'name': 'Test A',
          'images': {'large': img400},
          'rating': {'score': 8.0},
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/400/subjects') {
        return jsonResponse(200, [
          {'id': 401, 'type': 2, 'relation': '续集'},
        ]);
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/401') {
        return jsonResponse(200, {
          'id': 401,
          'type': 2,
          'platform': 'TV',
          'eps': 12,
          'date': '2021-01-01',
          'name_cn': '测试番 第二季',
          'name': 'Test B',
          'images': {'large': img401},
          'rating': {'score': 8.4},
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/401/subjects') {
        return jsonResponse(200, <dynamic>[]);
      }
      if (req.url == img401) return bytesResponse(200, const [], fill: 1500);
      return viaProxy(req);
    });
    final lib = LibraryData(
      shows: [
        Show(id: 'base', title: '测试番', dir: '')
          ..seriesTitle = '测试番'
          ..orderLabel = '',
        Show(id: 'base#D2', title: '测试番 第二季', dir: '')
          ..seriesTitle = '测试番'
          ..orderLabel = '第2季',
      ],
    );
    final meta = <String, dynamic>{};
    await env.svc.resolveSeriesByRelations(lib, meta);
    expect(meta.containsKey('base'), false);
    final m = meta['base#D2'] as Map;
    expect(m['source'], 'bangumi');
    expect(m['bgmId'], 401);
    expect(m['title'], '测试番 第二季');
    expect(m['nameJp'], 'Test B');
    expect(m['cover'], coverName('base#D2', img401));
    expect(m['rating'], 8.4);
    expect(m['date'], '2021-01-01');
    expect(m['tags'], isEmpty);
    expect(m['url'], 'https://bgm.tv/subject/401');
    expect(m['matchScore'], 0.9);
    expect(m['needConfirm'], false);
    expect(m['seasonNo'], 2);
    expect(
      File(w(env.home, 'covers', coverName('base#D2', img401))).existsSync(),
      true,
    );
    expect(env.tx.urls.any((u) => u.endsWith('/v0/subjects/400/subjects')), true);
    expect(env.tx.urls.any((u) => u.endsWith('/v0/subjects/401/subjects')), true);
  });

  test('matchSplitShows：拆分条目匹配 → fixBase → resolve → 广播 finished 事件', () async {
    const img600 = 'https://lain.bgm.tv/pic/600.jpg';
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {
          'list': [
            {
              'id': 600,
              'name_cn': '测试番 第一季',
              'name': 'Test S1',
              'air_date': '2021-04-01',
              'images': {'large': img600},
              'rating': {'score': 8.2},
            },
          ],
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/600') {
        return jsonResponse(200, {
          'id': 600,
          'type': 2,
          'platform': 'TV',
          'eps': 12,
          'date': '2021-04-01',
          'name_cn': '测试番 第一季',
          'name': 'Test S1',
          'air_date': '2021-04-01',
          'images': {'large': img600},
          'rating': {'score': 8.2},
          'tags': [
            {'name': '奇幻'},
          ],
        });
      }
      if (req.url == img600) return bytesResponse(200, const [], fill: 1500);
      return viaProxy(req);
    });
    final showDir = w(env.home, 'media', '测试番');
    final eps = <Map<String, dynamic>>[];
    for (final season in ['第一季', '第二季']) {
      for (var i = 1; i <= 2; i++) {
        final file = '$season\\测试番 $season 第0$i话.mkv';
        eps.add({
          'path': w(showDir, file),
          'file': file,
          'name': '测试番 $season 第0$i话.mkv',
          'num': i,
        });
      }
    }
    putJson(w(env.home, 'data', 'library.json'), {
      'shows': [
        {
          'id': 'base',
          'title': '测试番',
          'dir': showDir,
          'root': 'r',
          'tag': '',
          'episodes': eps,
        },
      ],
    });

    final r = await env.svc.matchSplitShows(limit: 1);
    expect(r, {'ok': true, 'total': 1, 'matched': 1});
    expect(env.svc.splitMatchRunning, false);
    final saved = readJsonMap(w(env.home, 'data', 'meta.json'));
    final m = saved['base#D1'] as Map;
    expect(m['source'], 'bangumi');
    expect(m['bgmId'], 600);
    expect(m['title'], '测试番 第一季');
    expect(m['cover'], coverName('base#D1', img600));
    expect(m['rating'], 8.2);
    expect(m['date'], '2021-04-01');
    expect(m['tags'], ['奇幻']);
    expect(m['url'], 'https://bgm.tv/subject/600');
    expect(m['needConfirm'], false);
    expect(m.containsKey('seasonNo'), false);
    expect(saved.containsKey('base#D2'), false);
    expect(env.events.isNotEmpty, true);
    expect(env.events.last['match'], 'splits');
    expect(env.events.last['done'], 1);
    expect(env.events.last['finished'], true);

    // 无代理 → 跳过并报错
    final envNo = makeMatchEnv(base, networkError, dir: 'home-no', proxy: '');
    putJson(w(envNo.home, 'data', 'library.json'), {
      'shows': [
        {
          'id': 'base',
          'title': '测试番',
          'dir': showDir,
          'root': 'r',
          'tag': '',
          'episodes': eps,
        },
      ],
    });
    expect(await envNo.svc.matchSplitShows(), {
      'ok': false,
      'error': '代理不可用，拆分条目匹配已跳过',
    });
  });

  test('fetchFromBangumi：同时拉取 /v0/episodes 写入 meta；拉取失败不影响匹配', () async {
    const img = 'https://lain.bgm.tv/pic/cover/l/e.jpg';
    Future<HttpResponse> handler(HttpRequestSpec req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {
          'list': [
            {
              'id': 110,
              'name': 'Test Show',
              'name_cn': '测试番',
              'images': {'large': img},
            },
            {
              'id': 111,
              'name': 'Test Show 2',
              'name_cn': '测试番 第二季',
              'images': {'large': img},
            },
          ],
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/110') {
        return jsonResponse(200, {'id': 110, 'tags': <dynamic>[]});
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/111') {
        return jsonResponse(200, {'id': 111, 'tags': <dynamic>[]});
      }
      if (req.url.startsWith('https://api.bgm.tv/v0/episodes?subject_id=110')) {
        return jsonResponse(200, {
          'total': 2,
          'limit': 200,
          'offset': 0,
          'data': [
            {'type': 0, 'sort': 1, 'ep': 1, 'name': 'Original 1', 'name_cn': '第一话'},
            {'type': 0, 'sort': 2, 'ep': 2, 'name': '第二話', 'name_cn': ''},
          ],
        });
      }
      if (req.url.startsWith('https://api.bgm.tv/v0/episodes?subject_id=111')) {
        return jsonResponse(404, {'error': 'not found'});
      }
      if (req.url == img) return bytesResponse(200, const [], fill: 1500);
      return viaProxy(req);
    }

    final env = makeMatchEnv(base, handler);
    Show showOf(String id, String title) => Show(
      id: id,
      title: title,
      dir: '',
      episodes: [
        Episode(file: '01.mkv', name: '01.mkv', num: 1, kind: 'main'),
        Episode(file: '02.mkv', name: '02.mkv', num: 2, kind: 'main'),
      ],
    );
    final meta = <String, dynamic>{};
    expect(
      await env.svc.fetchFromBangumi(showOf('s1', '测试番'), meta),
      true,
    );
    expect((meta['s1'] as Map)['episodes'], [
      {'type': 0, 'sort': 1, 'ep': 1, 'name': '第一话'},
      {'type': 0, 'sort': 2, 'ep': 2, 'name': '第二話'},
    ]);

    // 已缓存同一 bgmId，不再重复请求 /v0/episodes
    final before = env.tx.urls
        .where((u) => u.contains('/v0/episodes?subject_id=110'))
        .length;
    expect(before, 1);
    final eps = await env.svc.fetchSubjectEpisodes(110);
    expect(eps, isNotNull);
    expect(eps!.length, 2);
    expect(
      env.tx.urls.where((u) => u.contains('/v0/episodes?subject_id=110')).length,
      1,
    );

    // 剧集接口失败：仍然匹配成功，但 meta 不写入 episodes（后续可补拉）
    final meta2 = <String, dynamic>{};
    expect(
      await env.svc.fetchFromBangumi(showOf('s2', '测试番 第二季'), meta2),
      true,
    );
    expect((meta2['s2'] as Map).containsKey('episodes'), false);
  });

  test('fetchMetaForShow：已有封面但缺少剧集列表时补拉 episodes', () async {
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/v0/episodes?subject_id=500')) {
        return jsonResponse(200, {
          'total': 1,
          'limit': 200,
          'offset': 0,
          'data': [
            {'type': 0, 'sort': 1, 'ep': 1, 'name': '第一话', 'name_cn': ''},
          ],
        });
      }
      return viaProxy(req);
    });
    Directory(w(env.home, 'covers')).createSync(recursive: true);
    File(w(env.home, 'covers', 'exists.jpg')).writeAsBytesSync(
      List<int>.filled(32, 2),
    );
    final meta = <String, dynamic>{
      's2': {
        'source': 'bangumi',
        'bgmId': 500,
        'cover': 'exists.jpg',
        'title': '番乙',
      },
    };
    final show = Show(
      id: 's2',
      title: '番乙',
      dir: '',
      episodes: [Episode(file: '01.mkv', name: '01.mkv', num: 1, kind: 'main')],
    );
    await env.svc.fetchMetaForShow(show, meta);
    expect((meta['s2'] as Map)['episodes'], [
      {'type': 0, 'sort': 1, 'ep': 1, 'name': '第一话'},
    ]);
    // 已有 episodes 后再调用：不再发请求
    final count = env.tx.requests.length;
    await env.svc.fetchMetaForShow(show, meta);
    expect(env.tx.requests.length, count);
  });

  test('backfillEpisodeTitles：为旧 Bangumi 元数据补拉剧集，跳过非 Bangumi/已有数据', () async {
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/v0/episodes?subject_id=800')) {
        return jsonResponse(200, {
          'total': 2,
          'limit': 200,
          'offset': 0,
          'data': [
            {'type': 0, 'sort': 1, 'ep': 1, 'name': '第一话', 'name_cn': ''},
            {'type': 0, 'sort': 2, 'ep': 2, 'name': '第二话', 'name_cn': ''},
          ],
        });
      }
      return viaProxy(req);
    });
    final dir = w(env.home, 'media', '番甲');
    putJson(w(env.home, 'data', 'library.json'), {
      'shows': [
        {
          'id': 's1',
          'title': '番甲',
          'dir': dir,
          'episodes': [
            {'path': w(dir, '01.mkv'), 'file': '01.mkv', 'name': '01.mkv', 'num': 1},
            {'path': w(dir, '02.mkv'), 'file': '02.mkv', 'name': '02.mkv', 'num': 2},
          ],
        },
        {
          'id': 's2',
          'title': '弹弹番',
          'dir': w(env.home, 'media', '弹弹番'),
          'episodes': [
            {'path': w(env.home, 'media', '弹弹番', '01.mkv'), 'file': '01.mkv', 'name': '01.mkv', 'num': 1},
          ],
        },
        {
          'id': 's3',
          'title': '已有标题',
          'dir': w(env.home, 'media', '已有标题'),
          'episodes': [
            {'path': w(env.home, 'media', '已有标题', '01.mkv'), 'file': '01.mkv', 'name': '01.mkv', 'num': 1},
          ],
        },
      ],
    });
    putJson(w(env.home, 'data', 'meta.json'), {
      's1': {'source': 'bangumi', 'bgmId': 800, 'title': '番甲'},
      's2': {'source': 'dandanplay', 'bgmId': 900, 'title': '弹弹番'},
      's3': {
        'source': 'bangumi',
        'bgmId': 801,
        'title': '已有标题',
        'episodes': [
          {'type': 0, 'sort': 1, 'ep': 1, 'name': '已有'},
        ],
      },
    });

    expect(await env.svc.backfillEpisodeTitles(), 1);
    final saved = readJsonMap(w(env.home, 'data', 'meta.json'));
    expect((saved['s1'] as Map)['episodes'], [
      {'type': 0, 'sort': 1, 'ep': 1, 'name': '第一话'},
      {'type': 0, 'sort': 2, 'ep': 2, 'name': '第二话'},
    ]);
    expect((saved['s2'] as Map).containsKey('episodes'), false);
    expect(((saved['s3'] as Map)['episodes'] as List).length, 1);
    expect(
      env.tx.urls.where((u) => u.contains('subject_id=900') || u.contains('subject_id=801')),
      isEmpty,
    );
    expect(env.events.any((e) => e['meta'] == 'episodes'), true);
    expect(env.svc.episodeBackfillRunning, false);

    // 再次运行不会重复请求
    final epCalls = env.tx.urls.where((u) => u.contains('/v0/episodes')).length;
    expect(await env.svc.backfillEpisodeTitles(), 0);
    expect(env.tx.urls.where((u) => u.contains('/v0/episodes')).length, epCalls);
  });

  test('meta 追踪写入：并发任务只合并自己改动过的条目，不覆盖其他写入', () async {
    final env = makeMatchEnv(base, viaProxy);
    env.store.writeMeta({
      'old': {'bgmId': 1, 'title': '旧'},
    });
    final stale = env.store.readMeta();
    env.store.trackMeta(stale);
    final fresh = env.store.readMeta();
    fresh['new'] = {'source': 'bangumi', 'bgmId': 2, 'title': '新'};
    fresh['old'] = {'source': 'bangumi', 'bgmId': 1, 'title': '并发更新'};
    env.store.writeMeta(fresh);
    stale['added'] = {'bgmId': 3, 'title': '后来'};
    env.store.writeMeta(stale);
    final saved = readJsonMap(w(env.home, 'data', 'meta.json'));
    expect(saved['new'], {'source': 'bangumi', 'bgmId': 2, 'title': '新'});
    expect((saved['old'] as Map)['title'], '并发更新');
    expect(saved['added'], {'bgmId': 3, 'title': '后来'});
  });

  test('fetchFromBangumi：传入旧快照时自动追踪，不覆盖磁盘上其他条目', () async {
    const img = 'https://lain.bgm.tv/pic/cover/l/x.jpg';
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {
          'list': [
            {
              'id': 100,
              'name': 'Test',
              'name_cn': '测试番',
              'images': {'large': img},
              'rating': {'score': 8.0},
            },
          ],
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/100') {
        return jsonResponse(200, {'id': 100, 'tags': <dynamic>[]});
      }
      if (req.url == img) return bytesResponse(200, const [], fill: 1500);
      return viaProxy(req);
    });
    env.store.writeMeta({
      'keep': {'source': 'bangumi', 'bgmId': 1, 'title': '旧'},
    });
    final stale = env.store.readMeta();
    final fresh = env.store.readMeta();
    fresh['keep'] = {
      'source': 'bangumi',
      'bgmId': 1,
      'title': '手动修正后的标题',
    };
    env.store.writeMeta(fresh);
    expect(
      await env.svc.fetchFromBangumi(
        Show(id: 's1', title: '测试番', dir: ''),
        stale,
      ),
      true,
    );
    final saved = readJsonMap(w(env.home, 'data', 'meta.json'));
    expect((saved['s1'] as Map)['bgmId'], 100);
    expect((saved['keep'] as Map)['title'], '手动修正后的标题');
  });

  test('matchSplitViaBangumi：清洗 S1/S2、方括号与 OVA/SP，并按季号选对候选', () async {
    const img1 = 'https://lain.bgm.tv/pic/s1.jpg';
    const img2 = 'https://lain.bgm.tv/pic/s2.jpg';
    const imgB = 'https://lain.bgm.tv/pic/b.jpg';
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        final q = Uri.decodeComponent(
          req.url.split('/search/subject/')[1].split('?').first,
        );
        if (q == '女神咖啡厅') {
          return jsonResponse(200, {
            'list': [
              {
                'id': 398943,
                'name': '女神のカフェテラス',
                'name_cn': '女神咖啡厅',
                'images': {'large': img1},
                'air_date': '2023-04-08',
              },
              {
                'id': 442673,
                'name': '女神のカフェテラス 第2期',
                'name_cn': '女神咖啡厅 第二季',
                'images': {'large': img2},
                'air_date': '2024-07-05',
              },
            ],
          });
        }
        if (q == '圣诞之吻SS') {
          return jsonResponse(200, {
            'list': [
              {
                'id': 5656,
                'name': 'アマガミSS',
                'name_cn': '圣诞之吻SS',
                'images': {'large': imgB},
              },
              {
                'id': 24649,
                'name': 'アマガミSS+ plus',
                'name_cn': '圣诞之吻SS+ plus',
                'images': {'large': imgB},
              },
              {
                'id': 18864,
                'name': 'アマガミSS OVA',
                'name_cn': '圣诞之吻SS OVA',
                'images': {'large': imgB},
              },
            ],
          });
        }
        if (q == '吊带袜天使') {
          return jsonResponse(200, {
            'list': [
              {
                'id': 8402,
                'name': 'Panty',
                'name_cn': '吊带袜天使',
                'images': {'large': imgB},
              },
            ],
          });
        }
        return jsonResponse(200, {'list': <dynamic>[]});
      }
      for (final id in [398943, 442673, 5656, 8402]) {
        if (req.url == 'https://api.bgm.tv/v0/subjects/$id') {
          return jsonResponse(200, {'id': id, 'tags': <dynamic>[]});
        }
      }
      if (req.url == img1 || req.url == img2 || req.url == imgB) {
        return bytesResponse(200, const [], fill: 1500);
      }
      return viaProxy(req);
    });
    final d1 = Show(id: 'd1', title: '女神咖啡厅 S1', dir: '')
      ..subTitle = 'S1'
      ..orderLabel = '第1季'
      ..seasonIndex = 1;
    final meta1 = <String, dynamic>{};
    expect(await env.svc.matchSplitViaBangumi(d1, meta1), true);
    expect((meta1['d1'] as Map)['bgmId'], 398943);
    expect((meta1['d1'] as Map)['matchQuery'], '女神咖啡厅');
    expect((meta1['d1'] as Map)['matchScore'], 1.0);

    final d2 = Show(id: 'd2', title: '女神咖啡厅 S2', dir: '')
      ..subTitle = 'S2'
      ..orderLabel = '第2季'
      ..seasonIndex = 2;
    final meta2 = <String, dynamic>{};
    expect(await env.svc.matchSplitViaBangumi(d2, meta2), true);
    expect((meta2['d2'] as Map)['bgmId'], 442673);
    expect((meta2['d2'] as Map)['title'], '女神咖啡厅 第二季');
    expect((meta2['d2'] as Map)['matchQuery'], '女神咖啡厅');
    expect(
      env.tx.urls.any((u) => u.contains(Uri.encodeComponent('女神咖啡厅 S1'))),
      false,
    );
    expect(
      env.tx.urls.any((u) => u.contains(Uri.encodeComponent('女神咖啡厅 S2'))),
      false,
    );

    final bracket = Show(
      id: 'br',
      title: '圣诞之吻SS OVA [HKGPOPGOSumiSora][Amagami_SS][BDrip][MP4]',
      dir: '',
    )
      ..subTitle = '[HKGPOPGOSumiSora][Amagami_SS][BDrip][MP4]'
      ..orderLabel = '第1部'
      ..seasonIndex = 1;
    final meta3 = <String, dynamic>{};
    expect(await env.svc.matchSplitViaBangumi(bracket, meta3), true);
    expect((meta3['br'] as Map)['bgmId'], 5656);
    expect((meta3['br'] as Map)['title'], '圣诞之吻SS');

    final ova = Show(id: 'ov', title: '吊带袜天使 OVA/SP', dir: '')
      ..orderLabel = 'OVA/SP';
    final meta4 = <String, dynamic>{};
    expect(await env.svc.matchSplitViaBangumi(ova, meta4), true);
    expect((meta4['ov'] as Map)['bgmId'], 8402);
  });

  test('matchSplitViaBangumi：季号候选缺标记时按关联条目与播出日期选出第二季', () async {
    const img = 'https://lain.bgm.tv/pic/saga.jpg';
    final env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {
          'list': [
            {
              'id': 252655,
              'name': 'ゾンビランドサガ',
              'name_cn': '佐贺偶像是传奇',
              'images': {'large': img},
              'eps': 12,
            },
            {
              'id': 353181,
              'name': 'ゾンビランドサガ ゆめぎんがパラダイス',
              'name_cn': '佐贺偶像是传奇 梦想银河乐园',
              'images': {'large': img},
              'eps': 1,
            },
            {
              'id': 287488,
              'name': 'ゾンビランドサガ リベンジ',
              'name_cn': '佐贺偶像是传奇 复仇',
              'images': {'large': img},
              'eps': 12,
            },
          ],
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/252655') {
        return jsonResponse(200, {
          'id': 252655,
          'type': 2,
          'platform': 'TV',
          'eps': 12,
          'date': '2018-10-04',
          'name_cn': '佐贺偶像是传奇',
          'name': 'ゾンビランドサガ',
          'images': {'large': img},
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/287488') {
        return jsonResponse(200, {
          'id': 287488,
          'type': 2,
          'platform': 'TV',
          'eps': 12,
          'date': '2021-04-08',
          'name_cn': '佐贺偶像是传奇 复仇',
          'name': 'ゾンビランドサガ リベンジ',
          'images': {'large': img},
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/353181') {
        return jsonResponse(200, {
          'id': 353181,
          'type': 2,
          'platform': '剧场版',
          'eps': 1,
          'date': '2025-10-24',
          'name_cn': '佐贺偶像是传奇 梦想银河乐园',
          'name': 'ゾンビランドサガ ゆめぎんがパラダイス',
          'images': {'large': img},
        });
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/252655/subjects') {
        return jsonResponse(200, [
          {
            'id': 287488,
            'type': 2,
            'relation': '续集',
            'name_cn': '佐贺偶像是传奇 复仇',
          },
          {
            'id': 353181,
            'type': 2,
            'relation': '剧场版',
            'name_cn': '佐贺偶像是传奇 梦想银河乐园',
          },
        ]);
      }
      if (req.url.endsWith('/subjects')) {
        return jsonResponse(200, <dynamic>[]);
      }
      if (req.url == img) return bytesResponse(200, const [], fill: 1500);
      return viaProxy(req);
    });
    final show = Show(
      id: 'saga2',
      title: '佐贺偶像是传奇 [KTXP][Zombieland_Saga_S2][01-12][GB][1080p][BDrip]',
      dir: '',
    )
      ..subTitle = '[KTXP][Zombieland_Saga_S2][01-12][GB][1080p][BDrip]'
      ..orderLabel = '第2季'
      ..seasonIndex = 2;
    final meta = <String, dynamic>{};
    expect(await env.svc.matchSplitViaBangumi(show, meta), true);
    final m = meta['saga2'] as Map;
    expect(m['bgmId'], 287488);
    expect(m['title'], '佐贺偶像是传奇 复仇');
    expect(m['matchScore'], greaterThanOrEqualTo(0.9));
    expect(m['needConfirm'], false);
  });

  test('matchSplitShows：AI 兜底读取最新 meta，结束写入不覆盖并发匹配', () async {
    late MatchEnv env;
    var injected = false;
    env = makeMatchEnv(base, (req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        if (!injected) {
          injected = true;
          final cur = readJsonMap(w(env.home, 'data', 'meta.json'));
          cur['newshow'] = {
            'source': 'bangumi',
            'bgmId': 999,
            'title': '新番',
            'cover': 'x.jpg',
          };
          putJson(w(env.home, 'data', 'meta.json'), cur);
        }
        return jsonResponse(200, {'list': <dynamic>[]});
      }
      return viaProxy(req);
    });
    putJson(w(env.home, 'data', 'library.json'), {
      'shows': [
        {
          'id': 'base',
          'title': '测试番 第二季',
          'dir': w(env.home, 'media', '测试番'),
          'episodes': <dynamic>[],
        },
      ],
    });
    putJson(w(env.home, 'data', 'meta.json'), <String, dynamic>{});
    Map<String, dynamic>? hookMeta;
    env.svc.aiResolveHook = (lib, meta, filter, limit) async {
      hookMeta = Map<String, dynamic>.from(meta);
      return {'ok': true};
    };
    env.svc.aiEnabledHook = () => true;
    final r = await env.svc.matchSplitShows();
    expect(r['ok'], true);
    expect(injected, true);
    expect(hookMeta?['newshow'], isNotNull);
    final saved = readJsonMap(w(env.home, 'data', 'meta.json'));
    expect((saved['newshow'] as Map)['bgmId'], 999);
  });

  test('searchResultItem：/api/bgm-search 条目映射', () {
    expect(
      BangumiMatchService.searchResultItem({
        'id': 100,
        'name_cn': '中文名',
        'name': 'JP Name',
        'air_date': '2023-01-01',
        'rating': {'score': 8.2},
        'images': {'common': 'c.jpg', 'small': 's.jpg'},
      }),
      {
        'bgmId': 100,
        'title': '中文名',
        'nameJp': 'JP Name',
        'date': '2023-01-01',
        'rating': 8.2,
        'img': 'c.jpg',
      },
    );
    expect(
      BangumiMatchService.searchResultItem({'id': 7, 'name': 'Only JP'}),
      {
        'bgmId': 7,
        'title': 'Only JP',
        'nameJp': 'Only JP',
        'date': '',
        'rating': null,
        'img': null,
      },
    );
  });
}
