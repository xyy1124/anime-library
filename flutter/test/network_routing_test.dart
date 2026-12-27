import 'dart:convert';
import 'dart:io';

import 'package:anime_library/data/json_store.dart';
import 'package:anime_library/data/network/bangumi_network.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_transport.dart';

void main() {
  late Directory base;
  late String coversDir;

  setUp(() {
    base = Directory.systemTemp.createTempSync('anime_net_test_');
    coversDir = w(base.path, 'covers');
  });

  tearDown(() {
    try {
      base.deleteSync(recursive: true);
    } catch (_) {}
  });

  BangumiNetwork makeNet(
    FakeTransport tx, {
    NetworkConfig? config,
    String proxy = 'http://127.0.0.1:7890',
    String token = 'tok-secret-123',
    FakeClock? clock,
    List<String>? logs,
  }) {
    return BangumiNetwork(
      transport: tx,
      coversDir: coversDir,
      config: config,
      proxy: proxy,
      token: token,
      log: logs?.add,
      clock: clock?.call ?? () => 1000000,
    );
  }

  test('代理探测：自动切换到备用端口、30 秒缓存、失败回退', () async {
    final clock = FakeClock();
    final logs = <String>[];
    final tx = FakeTransport((req) async {
      expect(req.url, 'https://www.gstatic.com/generate_204');
      if (req.proxy == 'http://127.0.0.1:7890') return networkError(req);
      if (req.proxy == 'http://127.0.0.1:7897') return jsonResponse(204, null);
      return networkError(req);
    });
    final net = makeNet(tx, clock: clock, logs: logs);

    expect(await net.detectProxy(), true);
    expect(net.proxy, 'http://127.0.0.1:7897');
    expect(net.proxyOk, true);
    expect(tx.requests.map((r) => r.proxy).toList(), [
      'http://127.0.0.1:7890',
      'http://127.0.0.1:7897',
    ]);
    expect(logs.join('\n'), contains('代理端口自动切换：http://127.0.0.1:7890 → http://127.0.0.1:7897'));
    expect(logs.join('\n'), contains('检测：可用'));

    // TTL 内直接复用结果
    tx.requests.clear();
    expect(await net.detectProxy(), true);
    expect(tx.requests, isEmpty);

    // 超过 30 秒重新探测（此时首个候选已是切换后的 7897）
    clock.advance(31000);
    expect(await net.detectProxy(), true);
    expect(tx.requests.length, 1);
    expect(tx.requests.first.proxy, 'http://127.0.0.1:7897');

    // 全部不可用
    final bad = FakeTransport(networkError);
    final logs2 = <String>[];
    final net2 = makeNet(bad, clock: FakeClock(), logs: logs2);
    expect(await net2.detectProxy(), false);
    expect(net2.proxyOk, false);
    expect(bad.requests.length, 3);
    expect(logs2.join('\n'), contains('不可用（走镜像；30 秒后自动重试）'));
  });

  test('Bangumi 主机选择：代理+原站优先，否则镜像直连，全失败返回 null', () async {
    // 1) 代理可用 + 原站可达
    final logs = <String>[];
    final tx = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/1') {
        expect(req.proxy, 'http://p:1');
        return textResponse(200, '{}');
      }
      return networkError(req);
    });
    final net = makeNet(tx, proxy: 'http://p:1', logs: logs);
    expect(await net.detectBgmHost(), 'https://api.bgm.tv');
    expect(net.bgmViaProxy, true);
    expect(logs.join('\n'), contains('原站（经本地代理）'));

    // 缓存命中（30 秒内不再探测）
    tx.requests.clear();
    expect(await net.detectBgmHost(), 'https://api.bgm.tv');
    expect(tx.requests, isEmpty);

    // 2) 代理不可用 → 镜像直连
    final logs2 = <String>[];
    final tx2 = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return networkError(req);
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/1') {
        return networkError(req);
      }
      if (req.url == 'https://api.bangumi.vip/v0/subjects/1') {
        expect(req.proxy, isNull);
        return textResponse(200, '{}');
      }
      return networkError(req);
    });
    final net2 = makeNet(tx2, proxy: 'http://p:1', logs: logs2);
    expect(await net2.detectBgmHost(), 'https://api.bangumi.vip');
    expect(net2.bgmViaProxy, false);
    expect(logs2.join('\n'), contains('镜像 https://api.bangumi.vip（免代理）'));

    // 3) 全部不可用
    final logs3 = <String>[];
    final net3 = makeNet(FakeTransport(networkError), proxy: 'http://p:1', logs: logs3);
    expect(await net3.detectBgmHost(), isNull);
    expect(logs3.join('\n'), contains('无可用主机'));

    // 4) 代理不可用：默认镜像顺序优先直连 api.bgmapi.com
    final tx4 = FakeTransport((req) async {
      if (req.url.contains('generate_204')) return networkError(req);
      if (req.url == 'https://api.bgmapi.com/v0/subjects/1') {
        expect(req.proxy, isNull);
        return jsonResponse(200, {'id': 1});
      }
      return networkError(req);
    });
    final net4 = makeNet(tx4, proxy: 'http://p:1');
    expect(await net4.detectBgmHost(), 'https://api.bgmapi.com');
    expect(net4.bgmViaProxy, false);
  });

  test('bgmRequest：带鉴权头（不写日志）、失败换路重试、bgmapi 兜底', () async {
    // A) 原站经代理成功
    final logs = <String>[];
    final tx = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/1') {
        return textResponse(200, '{"id":1}');
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/42') {
        expect(req.headers['Authorization'], 'Bearer tok-secret-123');
        expect(req.headers['User-Agent'], contains('Mozilla/5.0'));
        expect(req.proxy, 'http://p:1');
        return jsonResponse(200, {'id': 42, 'name': '测试条目'});
      }
      return networkError(req);
    });
    final net = makeNet(tx, proxy: 'http://p:1', logs: logs);
    final r = await net.bgmRequest('GET', '/v0/subjects/42');
    expect(r, {'id': 42, 'name': '测试条目'});
    expect(logs.join('\n').contains('tok-secret-123'), false);

    // B) 原站请求失败 → 强制重判 → 镜像直连成功
    var stage = 0;
    final txB = FakeTransport((req) async {
      if (req.url == 'https://probe.test/204') return jsonResponse(204, null);
      if (req.url == 'https://orig.test/v0/subjects/1') {
        // 第一次探测（选择主机时）成功；强制重判时失败
        return stage == 0 ? textResponse(200, '{"id":1}') : networkError(req);
      }
      if (req.url == 'https://orig.test/v0/subjects/7') {
        stage = 1;
        return networkError(req);
      }
      if (req.url == 'https://mirror.test/v0/subjects/1') {
        expect(req.proxy, isNull);
        return textResponse(200, '{"id":1}');
      }
      if (req.url == 'https://mirror.test/v0/subjects/7') {
        expect(req.proxy, isNull);
        return jsonResponse(200, {'id': 7, 'name': '镜像条目'});
      }
      return networkError(req);
    });
    final netB = makeNet(
      txB,
      proxy: 'http://p:1',
      config: NetworkConfig(
        bgmHosts: const ['https://orig.test', 'https://mirror.test'],
        proxyProbeUrl: 'https://probe.test/204',
      ),
    );
    final rB = await netB.bgmRequest('GET', '/v0/subjects/7');
    expect(rB, {'id': 7, 'name': '镜像条目'});
    expect(netB.bgmHost, 'https://mirror.test');
    expect(netB.bgmViaProxy, false);
    // 先试原站 → 再试镜像（中间有两次探测）
    expect(
      txB.urls.where((u) => u.endsWith('/v0/subjects/7')).toList(),
      ['https://orig.test/v0/subjects/7', 'https://mirror.test/v0/subjects/7'],
    );

    // C) 主站与镜像都失败 → api.bgmapi.com 经代理兜底
    var stageC = 0;
    final txC = FakeTransport((req) async {
      if (req.url == 'https://probe.test/204') return jsonResponse(204, null);
      if (req.url == 'https://orig.test/v0/subjects/1') {
        return stageC == 0 ? textResponse(200, '{"id":1}') : networkError(req);
      }
      if (req.url == 'https://orig.test/v0/subjects/9') {
        stageC = 1;
        return networkError(req);
      }
      if (req.url == 'https://fallback.test/v0/subjects/9') {
        expect(req.proxy, 'http://p:1');
        return jsonResponse(200, {'id': 9, 'source': 'bgmapi'});
      }
      return networkError(req);
    });
    final netC = makeNet(
      txC,
      proxy: 'http://p:1',
      config: NetworkConfig(
        bgmHosts: const ['https://orig.test', 'https://mirror.test'],
        bgmFallbackHost: 'https://fallback.test',
        proxyProbeUrl: 'https://probe.test/204',
      ),
    );
    final rC = await netC.bgmRequest('GET', '/v0/subjects/9');
    expect(rC, {'id': 9, 'source': 'bgmapi'});
    expect(txC.requests.last.url, 'https://fallback.test/v0/subjects/9');
    expect(txC.requests.last.proxy, 'http://p:1');

    // D) 无可用主机 → null
    final netD = makeNet(
      FakeTransport(networkError),
      proxy: 'http://p:1',
      config: NetworkConfig(
        bgmHosts: const ['https://orig.test', 'https://mirror.test'],
        proxyProbeUrl: 'https://probe.test/204',
      ),
    );
    expect(await netD.bgmRequest('GET', '/v0/subjects/1'), isNull);

    // E) POST 空响应视为 {}；DELETE 同理
    final txE = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/1') {
        return textResponse(200, '{"id":1}');
      }
      if (req.method == 'POST') {
        expect(req.body, '{"type":2}');
        return textResponse(200, '');
      }
      if (req.method == 'DELETE') return textResponse(204, '');
      return networkError(req);
    });
    final netE = makeNet(txE, proxy: 'http://p:1');
    expect(await netE.bgmRequest('POST', '/v0/users/-/collections/5', body: {'type': 2}), {});
    expect(await netE.bgmRequest('DELETE', '/v0/users/-/collections/5'), {});
  });

  test('splitBgmSearch：无代理时直连 bgmapi 镜像兜底；首主机异常/空结果时切换到第二主机', () async {
    // 无代理（探测失败）：不请求被墙的 bgm.tv，直接走 bgmapi 直连
    final txNoProxy = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') return networkError(req);
      if (req.url.startsWith('https://api.bgmapi.com/search/subject/')) {
        expect(req.proxy, isNull);
        return jsonResponse(200, {
          'list': [
            {'id': 18864, 'name': 'アマガミSS OVA', 'name_cn': '圣诞之吻SS OVA'},
          ],
        });
      }
      return networkError(req);
    });
    final netNoProxy = makeNet(txNoProxy, proxy: 'http://p:1');
    final fallback = await netNoProxy.searchSubjects('圣诞之吻SS OVA');
    expect(fallback.networkOk, true);
    expect(fallback.list.single['id'], 18864);
    final directSearches = txNoProxy.requests
        .where((r) => r.url.contains('/search/subject/'))
        .toList();
    expect(directSearches.length, 1);
    expect(directSearches.single.url, startsWith('https://api.bgmapi.com/search/subject/'));
    expect(directSearches.single.proxy, isNull);

    // 无代理且直连镜像也失败：返回空并标记 networkOk=false（与「确实没有结果」区分）
    final netOffline = makeNet(FakeTransport(networkError), proxy: 'http://p:1');
    final offline = await netOffline.searchSubjects('测试');
    expect(offline.list, isEmpty);
    expect(offline.networkOk, false);

    // 有代理：首主机返回非 JSON → 第二主机返回列表
    final keyword = 'STEINS;GATE 命运石';
    final tx = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return textResponse(200, 'not json');
      }
      if (req.url.startsWith('https://api.bgmapi.com/search/subject/')) {
        expect(req.proxy, 'http://p:1');
        expect(req.headers['User-Agent'], contains('Mozilla/5.0'));
        return jsonResponse(200, {
          'list': [
            {'id': 10380, 'name': 'STEINS;GATE', 'name_cn': '命运石之门'},
          ],
        });
      }
      return networkError(req);
    });
    final net = makeNet(tx, proxy: 'http://p:1');
    final list = await net.bgmSearch(keyword);
    expect(list.length, 1);
    expect(list.first['id'], 10380);
    final encoded = Uri.encodeComponent(keyword);
    expect(tx.requests[1].url, 'https://api.bgm.tv/search/subject/$encoded?type=2&responseGroup=medium&max_results=6');
    expect(tx.requests[2].url, 'https://api.bgmapi.com/search/subject/$encoded?type=2&responseGroup=medium&max_results=6');
  });

  test('downloadCover：无代理时替换图片镜像域并回退 wsrv.nl；有代理走原域', () async {
    final imgUrl = 'https://lain.bgm.tv/pic/cover/l/abc.jpg';
    final expectedName = '${sha1Hex('showA$imgUrl').substring(0, 16)}.jpg';

    // A) 图片镜像直接成功（小文件 <1000 字节不算成功）
    final txA = FakeTransport((req) async {
      if (req.url.startsWith('https://www.gstatic.com/generate_204')) return networkError(req);
      if (req.url == 'https://lain.bangumi.vip/pic/cover/l/abc.jpg') {
        expect(req.proxy, isNull);
        return bytesResponse(200, [], fill: 1500);
      }
      return networkError(req);
    });
    final netA = makeNet(txA, proxy: 'http://p:1');
    expect(await netA.downloadCover('showA', imgUrl), expectedName);
    final saved = File(w(coversDir, expectedName));
    expect(saved.existsSync(), true);
    expect(saved.lengthSync(), 1500);

    // B) 镜像文件过小 → 回退 wsrv.nl
    saved.deleteSync();
    final txB = FakeTransport((req) async {
      if (req.url.startsWith('https://www.gstatic.com/generate_204')) return networkError(req);
      if (req.url == 'https://lain.bangumi.vip/pic/cover/l/abc.jpg') {
        return bytesResponse(200, [1, 2, 3]);
      }
      if (req.url == 'https://wsrv.nl/?url=lain.bgm.tv%2Fpic%2Fcover%2Fl%2Fabc.jpg') {
        expect(req.proxy, isNull);
        return bytesResponse(200, [], fill: 2000);
      }
      return networkError(req);
    });
    final netB = makeNet(txB, proxy: 'http://p:1');
    expect(await netB.downloadCover('showA', imgUrl), expectedName);
    expect(saved.lengthSync(), 2000);
    expect(txB.urls.any((u) => u.startsWith('https://wsrv.nl/?url=lain.bgm.tv%2Fpic%2Fcover%2Fl%2Fabc.jpg')), true);

    // C) 走代理 + 原站主机：不替换图片域，请求经代理
    saved.deleteSync();
    final txC = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') return jsonResponse(204, null);
      if (req.url == 'https://api.bgm.tv/v0/subjects/1') return textResponse(200, '{"id":1}');
      if (req.url == imgUrl) {
        expect(req.proxy, 'http://p:1');
        return bytesResponse(200, [], fill: 1200);
      }
      return networkError(req);
    });
    final netC = makeNet(txC, proxy: 'http://p:1');
    expect(await netC.detectBgmHost(), 'https://api.bgm.tv');
    expect(netC.bgmViaProxy, true);
    expect(await netC.downloadCover('showA', imgUrl), expectedName);
    expect(txC.urls.contains('https://lain.bangumi.vip/pic/cover/l/abc.jpg'), false);

    // D) downloadCoverViaProxy：代理不可用返回 null；可用时失败回退 wsrv
    final txD = FakeTransport((req) async {
      if (req.url.startsWith('https://www.gstatic.com/generate_204')) return networkError(req);
      return bytesResponse(200, [], fill: 1500);
    });
    final netD = makeNet(txD, proxy: 'http://p:1');
    expect(await netD.downloadCoverViaProxy('showA', imgUrl), isNull);
    expect(txD.urls.any((u) => u.contains('lain.')), false);

    saved.deleteSync();
    final wsrvUrl = 'https://wsrv.nl/?url=lain.bgm.tv%2Fpic%2Fcover%2Fl%2Fabc.jpg';
    final txE = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') return jsonResponse(204, null);
      if (req.url == imgUrl) return networkError(req);
      if (req.url == wsrvUrl) {
        expect(req.proxy, 'http://p:1');
        return bytesResponse(200, [], fill: 1800);
      }
      return networkError(req);
    });
    final netE = makeNet(txE, proxy: 'http://p:1');
    expect(await netE.downloadCoverViaProxy('showA', imgUrl), expectedName);
    expect(saved.lengthSync(), 1800);
  });

  test('anilistSearch：GraphQL POST（经代理），无代理/非 JSON 返回空', () async {
    final txNoProxy = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') return networkError(req);
      return jsonResponse(200, {'data': {'Page': {'media': [{'id': 1}]}}});
    });
    final netNoProxy = makeNet(txNoProxy, proxy: 'http://p:1');
    expect(await netNoProxy.anilistSearch('Steins;Gate'), isEmpty);
    expect(txNoProxy.requests.length, 3); // 只探测代理端口，未发 GraphQL

    var mode = 'ok';
    final tx = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') return jsonResponse(204, null);
      if (req.url == 'https://graphql.anilist.co') {
        expect(req.method, 'POST');
        expect(req.proxy, 'http://p:1');
        expect(req.headers['Content-Type'], 'application/json');
        final body = jsonDecode(req.body!) as Map<String, dynamic>;
        expect(body['query'], contains('Page(perPage:5)'));
        expect(body['variables'], {'s': 'Steins;Gate'});
        if (mode == 'bad') return textResponse(200, '<html>');
        return jsonResponse(200, {
          'data': {
            'Page': {
              'media': [
                {
                  'id': 11757,
                  'title': {'romaji': 'Steins;Gate'},
                },
              ],
            },
          },
        });
      }
      return networkError(req);
    });
    final net = makeNet(tx, proxy: 'http://p:1');
    final list = await net.anilistSearch('Steins;Gate');
    expect(list.length, 1);
    expect(list.first['id'], 11757);
    mode = 'bad';
    expect(await net.anilistSearch('x'), isEmpty);
  });

  test('nextBgmRequest：官方 next 走代理失败后切社区镜像直连；429 不撞镜像', () async {
    // A) 官方 500 → 镜像成功
    final tx = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') return jsonResponse(204, null);
      if (req.url == 'https://next.bgm.tv/p1/me') {
        expect(req.proxy, 'http://p:1');
        expect(req.headers['User-Agent'], 'Bangumi/2.0.0 (iPhone; iOS 18.0; Build 2000)');
        expect(req.headers['Authorization'], 'Bearer tok-secret-123');
        expect(req.headers['Accept'], 'application/json');
        return jsonResponse(500, {'error': 'boom'});
      }
      if (req.url == 'https://next.bangumi.vip/p1/me') {
        expect(req.proxy, isNull);
        expect(req.headers['Authorization'], 'Bearer tok-secret-123');
        return jsonResponse(200, {'username': 'tester'});
      }
      return networkError(req);
    });
    final net = makeNet(tx, proxy: 'http://p:1');
    final r = await net.nextBgmRequest('/p1/me');
    expect(r.ok, true);
    expect(r.status, 200);
    expect(r.data, {'username': 'tester'});
    expect(r.error, isNull);
    expect(tx.urls, [
      'https://www.gstatic.com/generate_204',
      'https://next.bgm.tv/p1/me',
      'https://next.bangumi.vip/p1/me',
    ]);

    // B) 首主机 429 → 立即返回，不再请求镜像
    final tx429 = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') return jsonResponse(204, null);
      if (req.url == 'https://next.bgm.tv/p1/me') return jsonResponse(429, {});
      return networkError(req);
    });
    final net429 = makeNet(tx429, proxy: 'http://p:1');
    final r429 = await net429.nextBgmRequest('/p1/me');
    expect(r429.ok, false);
    expect(r429.status, 429);
    expect(r429.error, 'RATE_LIMIT');
    expect(tx429.urls.where((u) => u.contains('next.')), ['https://next.bgm.tv/p1/me']);

    // C) 代理不可用 → 跳过官方主机，仅走直连镜像
    final txNoProxy = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') return networkError(req);
      if (req.url == 'https://next.bangumi.vip/p1/me') {
        expect(req.proxy, isNull);
        return jsonResponse(200, {'username': 'direct'});
      }
      return networkError(req);
    });
    final netNoProxy = makeNet(txNoProxy, proxy: 'http://p:1');
    final rNoProxy = await netNoProxy.nextBgmRequest('/p1/me');
    expect(rNoProxy.ok, true);
    expect(txNoProxy.urls.contains('https://next.bgm.tv/p1/me'), false);

    // D) PUT 携带 JSON 体与 Content-Type
    final txPut = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') return jsonResponse(204, null);
      if (req.url == 'https://next.bgm.tv/p1/collections/subjects/55') {
        expect(req.method, 'PUT');
        expect(req.headers['Content-Type'], 'application/json');
        expect(jsonDecode(req.body!), {'type': 2});
        return textResponse(200, '');
      }
      return networkError(req);
    });
    final netPut = makeNet(txPut, proxy: 'http://p:1');
    final rPut = await netPut.nextBgmRequest(
      '/p1/collections/subjects/55',
      method: 'PUT',
      body: {'type': 2},
    );
    expect(rPut.ok, true);
    expect(rPut.data, <String, dynamic>{});

    // E) 200 但响应体不是 JSON → 视为失败
    final txBad = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') return jsonResponse(204, null);
      if (req.url.startsWith('https://next.bgm.tv/')) return textResponse(200, '<html>oops</html>');
      if (req.url.startsWith('https://next.bangumi.vip/')) return textResponse(200, '<html>oops</html>');
      return networkError(req);
    });
    final netBad = makeNet(txBad, proxy: 'http://p:1');
    final rBad = await netBad.nextBgmRequest('/p1/me');
    expect(rBad.ok, false);
    expect(rBad.status, 200);
    expect(rBad.error, 'HTTP 200');
  });
}
