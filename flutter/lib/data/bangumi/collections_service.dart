import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../json_store.dart';
import '../library/library_store.dart';
import '../models.dart';
import '../network/bangumi_network.dart';
import '../progress/progress.dart' show jsToNumber;
import '../text/js.dart';
import '../../core/app_paths.dart';

const Map<int, String> bgmTypeLabel = {
  1: '想看',
  2: '看过',
  3: '在看',
  4: '搁置',
  5: '抛弃',
};

const int bgmWriteMirrorInterval = 7000;
const int bgmWriteProxyInterval = 1500;

int _imax(int a, int b) => a > b ? a : b;

String _isoAt(int ms) =>
    DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String();

int _roundCeil(double v) => v.ceil();

/// Bangumi 收藏同步、状态推送、批量任务与自动同步。
///
/// 对应 server.js 的 `bgmUsername / nextBgmUsername / fetchCollectionsNext /
/// fetchCollectionsV0 / commitCollections / fetchCollections / enqueueBgmWrite /
/// pushBgmType / setBgmState / startBgmBatch / sleepWithCancel / autoSyncBangumi /
/// pushShowToBangumi` 与全局 `COLL` / `BGM_BATCH`。
class CollectionsService {
  CollectionsService({
    required this.net,
    required this.store,
    required this.paths,
    this.log,
    int Function()? clock,
    Future<void> Function(Duration)? delay,
  }) : _clock = clock ?? _defaultClock,
       _delay = delay ?? Future<void>.delayed {
    loadCache();
  }

  final BangumiNetwork net;
  final LibraryStore store;
  final AppPaths paths;
  final void Function(String message)? log;
  final int Function() _clock;
  final Future<void> Function(Duration) _delay;

  String? username;
  num fetched = 0;
  Map<String, dynamic> collMap = <String, dynamic>{};

  Future<void> _writeChain = Future<void>.value();
  int _lastWriteAt = 0;
  int _writeBlockedUntil = 0;
  bool _autoSyncRunning = false;
  Map<String, dynamic>? _batch;

  /// 批量任务进度通知（对应旧版 SSE `bangumi-batch`）。
  void Function(Map<String, dynamic> summary)? onBatchUpdate;

  static int _defaultClock() => DateTime.now().millisecondsSinceEpoch;

  void _log(String m) => log?.call(m);

  /// 启动时读取收藏缓存文件。对应 server.js `if (cachedColl && cachedColl.map) COLL = cachedColl;`。
  void loadCache() {
    final cached = readJsonFile(paths.collectionsFile, null);
    if (cached is Map && cached['map'] is Map) {
      username = cached['username'] == null ? null : jsString(cached['username']);
      fetched = cached['fetched'] is num ? cached['fetched'] as num : 0;
      collMap = Map<String, dynamic>.from(cached['map'] as Map);
    } else {
      username = null;
      fetched = 0;
      collMap = <String, dynamic>{};
    }
  }

  void _writeColl() {
    writeJsonFile(paths.collectionsFile, {
      'username': username,
      'fetched': fetched,
      'map': collMap,
    });
  }

  String? _isoNow() => _isoAt(_clock());

  /// 收藏状态标签（1 想看 / 2 看过 / 3 在看 / 4 搁置 / 5 抛弃）。
  static String? typeLabel(Object? type) {
    if (type is num) return bgmTypeLabel[type.toInt()];
    final n = int.tryParse(jsString(type));
    return n == null ? null : bgmTypeLabel[n];
  }

  // ---- 旧版 v0 API ----

  Future<String?> bgmUsername() async {
    if (username == null || username!.isEmpty) {
      final me = await net.bgmRequest('GET', '/v0/me');
      if (me is Map && jtruthy(me['username'])) {
        username = jsString(me['username']);
      }
    }
    if (username == null || username!.isEmpty) {
      final nx = await net.nextBgmRequest('/p1/me');
      if (nx.ok && nx.data is Map && jtruthy((nx.data as Map)['username'])) {
        username = jsString((nx.data as Map)['username']);
      }
    }
    return username;
  }

  Future<String?> nextBgmUsername() async {
    if (username != null && username!.isNotEmpty) return username;
    final me = await net.nextBgmRequest('/p1/me');
    if (me.ok && me.data is Map && jtruthy((me.data as Map)['username'])) {
      username = jsString((me.data as Map)['username']);
    }
    return username;
  }

  /// 新版 API 拉收藏：一次返回全部条目，item.interest.type 就是收藏状态。
  /// 对应 server.js `fetchCollectionsNext`。
  Future<({bool ok, String? error, Map<String, dynamic> map, int total})>
  fetchCollectionsNext() async {
    final map = <String, dynamic>{};
    var total = 0;
    var offset = 0;
    for (;;) {
      var res = await net.nextBgmRequest(
        '/p1/collections/subjects?limit=100&offset=$offset',
      );
      if (!res.ok || res.data is! Map || (res.data as Map)['data'] is! List) {
        // 镜像偶尔限流，稍等后重试一次
        await _delay(const Duration(milliseconds: 1200));
        res = await net.nextBgmRequest(
          '/p1/collections/subjects?limit=100&offset=$offset',
        );
      }
      final j = res.ok && res.data is Map
          ? res.data as Map
          : null;
      if (j == null || j['data'] is! List) {
        final code = res.status == 0 ? '?' : '${res.status}';
        return (
          ok: false,
          error: 'next API offset=$offset 请求失败（HTTP $code）',
          map: map,
          total: total,
        );
      }
      var got = 0;
      for (final raw in j['data'] as List) {
        got++;
        if (raw is! Map) continue;
        final it = raw;
        if (jsToNumber(it['type']) != 2) continue; // 只要动画（subject type 2）
        final interest = it['interest'];
        if (interest is! Map || !jtruthy(interest['type'])) continue;
        map[jsString(it['id'])] = <String, dynamic>{
          'type': jsNumber(jsToNumber(interest['type'])),
          'epStatus': jtruthy(interest['epStatus']) ? interest['epStatus'] : 0,
          'rate': jtruthy(interest['rate']) ? interest['rate'] : 0,
          'updatedAt': jtruthy(interest['updatedAt'])
              ? _isoAt((jsToNumber(interest['updatedAt']) * 1000).round())
              : null,
          'name': jtruthy(it['nameCN'])
              ? it['nameCN']
              : (jtruthy(it['name']) ? it['name'] : ''),
          'eps': jtruthy(it['eps']) ? it['eps'] : 0,
        };
        total++;
      }
      final totalCountRaw = jsToNumber(j['total']);
      final totalCount = totalCountRaw.isFinite ? totalCountRaw : 0.0;
      if (got == 0 || offset + got >= totalCount) break;
      offset += got;
      if (offset > 5000) break;
      await _delay(const Duration(milliseconds: 250)); // 避免镜像限流
    }
    return (ok: true, error: null, map: map, total: total);
  }

  /// 旧版 API 拉收藏（官方站/旧镜像），作为 next API 失败时的后备。
  /// 对应 server.js `fetchCollectionsV0`。
  Future<
    ({
      bool ok,
      String? error,
      Map<String, dynamic> map,
      int total,
      String? username,
    })
  >
  fetchCollectionsV0() async {
    if (await net.detectBgmHost() == null) {
      return (
        ok: false,
        error: 'Bangumi 当前不可达（镜像和代理都不通）',
        map: <String, dynamic>{},
        total: 0,
        username: null,
      );
    }
    final name = await bgmUsername();
    if (name == null || name.isEmpty) {
      return (
        ok: false,
        error: '无法获取 Bangumi 用户名（token 可能失效）',
        map: <String, dynamic>{},
        total: 0,
        username: null,
      );
    }
    final map = <String, dynamic>{};
    var total = 0;
    var complete = true;
    var failure = '';
    for (final type in [1, 2, 3, 4, 5]) {
      var offset = 0;
      for (;;) {
        final j = await net.bgmRequest(
          'GET',
          '/v0/users/$name/collections?subject_type=2&type=$type&limit=50&offset=$offset',
        );
        // 任意一页失败都视为本次同步不完整：不能拿残缺结果覆盖旧缓存
        if (j is! Map || j['data'] is! List) {
          complete = false;
          failure = 'type=$type offset=$offset 请求失败';
          break;
        }
        for (final raw in j['data'] as List) {
          if (raw is! Map) continue;
          final it = raw;
          final subject = it['subject'] is Map ? it['subject'] as Map : null;
          map[jsString(it['subject_id'])] = <String, dynamic>{
            'type': type,
            'epStatus': jtruthy(it['ep_status']) ? it['ep_status'] : 0,
            'rate': jtruthy(it['rate']) ? it['rate'] : 0,
            'updatedAt': jtruthy(it['updated_at']) ? it['updated_at'] : null,
            'name': subject != null
                ? (jtruthy(subject['name_cn'])
                      ? subject['name_cn']
                      : (jtruthy(subject['name']) ? subject['name'] : ''))
                : '',
            'eps': subject != null && jtruthy(subject['eps'])
                ? subject['eps']
                : 0,
          };
        }
        final dataLen = (j['data'] as List).length;
        total += dataLen;
        final jTotalRaw = jsToNumber(j['total']);
        final jTotal = jTotalRaw.isFinite ? jTotalRaw : 0.0;
        if (dataLen < 50 || offset + 50 >= jTotal) break;
        offset += 50;
        if (offset > 2000) break;
      }
      if (!complete) break;
    }
    if (!complete) {
      return (
        ok: false,
        error: failure,
        map: <String, dynamic>{},
        total: 0,
        username: null,
      );
    }
    return (ok: true, error: null, map: map, total: total, username: name);
  }

  /// 写入收藏缓存：先做空数据保护，再备份上一版。
  /// 对应 server.js `commitCollections`。
  Map<String, dynamic> commitCollections(
    Map<String, dynamic> map,
    int total,
    String username,
    String source,
  ) {
    final oldCount = collMap.length;
    if (total == 0 && oldCount > 0) {
      _log(
        'Bangumi 返回 0 条收藏（$source），保留旧数据 $oldCount 条'
        '（确需清空请删除 ${paths.collectionsFile}）',
      );
      return {'ok': false, 'error': 'Bangumi 返回 0 条收藏，已保留旧数据'};
    }
    try {
      final f = File(paths.collectionsFile);
      if (f.existsSync()) f.copySync('${paths.collectionsFile}.bak');
    } catch (_) {}
    this.username = username;
    fetched = _clock();
    collMap = map;
    _writeColl();
    _log('Bangumi 收藏已同步（$source）：$total 条（账号 $username）');
    return {'ok': true, 'total': total, 'username': username, 'source': source};
  }

  /// 拉取收藏（代理优先官方 v0，否则新版镜像，最后旧镜像兜底）。
  /// 对应 server.js `fetchCollections`。
  Future<Map<String, dynamic>> fetchCollections() async {
    if (net.token.isEmpty) {
      return {'ok': false, 'error': '请在软件设置中填写 Bangumi 令牌'};
    }
    final oldCount = collMap.length;
    final hasProxy = await net.detectProxy();
    var v0tried = false;
    var v0err = '';
    var nexterr = '';

    if (hasProxy) {
      v0tried = true;
      final v0 = await fetchCollectionsV0();
      if (v0.ok) {
        return commitCollections(v0.map, v0.total, v0.username ?? '', 'v0 API 代理');
      }
      v0err = v0.error ?? '未知';
      _log('代理接口拉取收藏失败（$v0err），改用新版镜像接口…');
    }

    final next = await fetchCollectionsNext();
    if (next.ok) {
      final name = (await nextBgmUsername()) ?? '';
      return commitCollections(next.map, next.total, name, 'next API 免代理');
    }
    nexterr = next.error ?? '未知';
    _log(
      'next API 拉取收藏失败（$nexterr）${v0tried ? '' : '，尝试旧接口…'}',
    );

    if (!v0tried) {
      final v0 = await fetchCollectionsV0();
      if (v0.ok) {
        return commitCollections(v0.map, v0.total, v0.username ?? '', 'v0 API');
      }
      v0err = v0.error ?? '未知';
    }

    final finalErr = v0err.isNotEmpty ? v0err : nexterr;
    _log('Bangumi 收藏同步未完成（$finalErr），保留旧数据 $oldCount 条');
    return {'ok': false, 'error': 'Bangumi 收藏同步未完成，已保留旧数据：$finalErr'};
  }

  // ---- 写入限速与状态推送 ----

  /// 串行 + 限速的 Bangumi 写入队列。对应 server.js `enqueueBgmWrite`。
  Future<Map<String, dynamic>> enqueueBgmWrite(
    Future<Map<String, dynamic>> Function() fn,
  ) {
    Future<Map<String, dynamic>> run() async {
      final now = _clock();
      if (now < _writeBlockedUntil) {
        return {
          'ok': false,
          'rateLimited': true,
          'error':
              'Bangumi 写入限流，约 ${_roundCeil((_writeBlockedUntil - now) / 1000)} 秒后再试',
        };
      }
      final hasProxy = await net.detectProxy();
      final interval = hasProxy ? bgmWriteProxyInterval : bgmWriteMirrorInterval;
      final wait = _lastWriteAt + interval - _clock();
      if (wait > 0) {
        await _delay(Duration(milliseconds: wait));
      }
      Map<String, dynamic> res;
      try {
        res = await fn();
      } catch (e) {
        res = {'ok': false, 'error': _errText(e, '写入失败')};
      }
      _lastWriteAt = _clock();
      if (jtruthy(res['rateLimited'])) {
        _writeBlockedUntil = _clock() + 60 * 1000;
      }
      return res;
    }

    final p = _writeChain.then((_) => run(), onError: (_) => run());
    _writeChain = p.then<void>((_) {}, onError: (_) {});
    return p;
  }

  static String? _v0RejectError(Object? r) {
    if (r == null) return null;
    final m = r is Map ? r : const {};
    final title = m['title'];
    final desc = m['description'];
    if (!jtruthy(title) && !jtruthy(desc)) return '';
    return 'Bangumi 拒绝：${jsString(jtruthy(desc) ? desc : title)}';
  }

  /// 推送收藏状态：代理开着走官方 v0（含取消收藏）；代理关着走新版镜像 API。
  /// 对应 server.js `pushBgmType`。
  Future<Map<String, dynamic>> pushBgmType(Object? bgmId, int type) {
    return enqueueBgmWrite(() async {
      final hasProxy = await net.detectProxy();
      final v0Path = '/v0/users/-/collections/${jsString(bgmId)}';
      Future<Object?> callV0() => type == 0
          ? net.bgmRequest('DELETE', v0Path)
          : net.bgmRequest('POST', v0Path, body: {'type': type});

      if (hasProxy) {
        final r = await callV0();
        final rejection = _v0RejectError(r);
        if (rejection != null) {
          if (rejection.isEmpty) return {'ok': true, 'source': 'v0 代理'};
          return {'ok': false, 'error': rejection};
        }
        // r === null：代理链路失败，继续尝试免代理镜像
      }

      if (type >= 1 && type <= 5) {
        final nx = await net.nextBgmRequest(
          '/p1/collections/subjects/${Uri.encodeComponent(jsString(bgmId))}',
          method: 'PUT',
          body: {'type': type},
        );
        if (nx.ok) return {'ok': true, 'source': 'next'};
        if (nx.status == 429) {
          return {
            'ok': false,
            'rateLimited': true,
            'error': '镜像写入限流（429），请稍后再试',
          };
        }
      }

      if (!hasProxy) {
        final r = await callV0();
        final rejection = _v0RejectError(r);
        if (rejection != null) {
          if (rejection.isEmpty) return {'ok': true, 'source': 'v0'};
          return {'ok': false, 'error': rejection};
        }
      }
      return {'ok': false, 'error': 'Bangumi 请求失败（代理和镜像都不通）'};
    });
  }

  Map<String, dynamic>? _metaForShow(Show show, Map<String, dynamic> meta) {
    final direct = meta[show.id];
    if (direct is Map) return Map<String, dynamic>.from(direct);
    final mk = jtruthy(show.metaKey) ? show.metaKey! : '';
    final viaKey = meta[mk];
    return viaKey is Map ? Map<String, dynamic>.from(viaKey) : null;
  }

  /// 手动设置某部番在 Bangumi 的收藏状态（1 想看 2 看过 3 在看 4 搁置 5 抛弃；0 取消收藏）。
  /// 对应 server.js `setBgmState`。
  Future<Map<String, dynamic>> setBgmState(
    Show show,
    Map<String, dynamic> meta,
    Object? type,
  ) async {
    final m = _metaForShow(show, meta);
    if (m == null || !jtruthy(m['bgmId'])) {
      return {'ok': false, 'error': '这部番还没匹配到 Bangumi 条目'};
    }
    final n = jsToNumber(type);
    final valid = n.isFinite && n == n.roundToDouble() && n >= 0 && n <= 5;
    if (!valid) return {'ok': false, 'error': '无效的状态'};
    final t = n.toInt();
    final pushed = await pushBgmType(m['bgmId'], t);
    if (!jtruthy(pushed['ok'])) {
      if (t == 0) {
        return {'ok': false, 'error': '取消收藏暂不可用：旧接口需要代理，代理恢复后再试'};
      }
      final err = jtruthy(pushed['error'])
          ? jsString(pushed['error'])
          : 'Bangumi 请求失败（可能不可达）';
      return {'ok': false, 'error': err};
    }
    final key = jsString(m['bgmId']);
    if (t == 0) {
      collMap.remove(key);
    } else {
      final prev = collMap[key] is Map
          ? Map<String, dynamic>.from(collMap[key] as Map)
          : <String, dynamic>{};
      collMap[key] = {
        ...prev,
        'type': t,
        'updatedAt': _isoNow(),
        'name': m['title'],
      };
    }
    _writeColl();
    store.appendLog({
      'action': 'bangumi-state',
      'show': show.title,
      'bgmId': m['bgmId'],
      'type': t,
    });
    final label = t == 0 ? '取消收藏' : (bgmTypeLabel[t] ?? '$t');
    _log('设置 Bangumi 状态：${show.title} → $label');
    return {'ok': true, 'type': t, 'label': label};
  }

  /// 把本地观看状态推送到 Bangumi（单部，只同步收藏状态）。
  /// 对应 server.js `pushShowToBangumi`。
  Future<Map<String, dynamic>> pushShowToBangumi(
    Show show,
    Map<String, dynamic> meta,
  ) async {
    final m = _metaForShow(show, meta);
    if (m == null || !jtruthy(m['bgmId'])) {
      return {
        'ok': false,
        'error': '这部番还没匹配到 Bangumi 条目，请先修正匹配',
      };
    }
    final key = jsString(m['bgmId']);
    final col = collMap[key] is Map
        ? Map<String, dynamic>.from(collMap[key] as Map)
        : null;
    final finished =
        (show.primaryCount ?? 0) > 0 && show.finishedCount == show.primaryCount;
    int? newType;
    if (finished) {
      if (col == null || col['type'] != 2) newType = 2;
    } else if (show.watchedCount > 0) {
      if (col == null || col['type'] != 3) newType = 3;
    } else {
      return {'ok': false, 'error': '本地还没有观看记录，无需推送'};
    }
    if (newType == null) {
      return {'ok': true, 'skipped': true, 'msg': 'Bangumi 状态已是最新，无需更新'};
    }
    final pushed = await pushBgmType(m['bgmId'], newType);
    if (!jtruthy(pushed['ok'])) {
      final err = jtruthy(pushed['error'])
          ? jsString(pushed['error'])
          : '推送失败（网络或 token 问题）';
      return {'ok': false, 'error': err};
    }
    collMap[key] = {
      ...?col,
      'type': newType,
      'name': m['title'],
    };
    _writeColl();
    final body = {'type': newType};
    store.appendLog({
      'action': 'bangumi-push',
      'show': show.title,
      'bgmId': m['bgmId'],
      'body': body,
    });
    _log('推送 Bangumi：${show.title} → ${jsonEncode(body)}');
    return {
      'ok': true,
      'updated': body,
      'typeLabel': bgmTypeLabel[newType],
    };
  }

  // ---- 自动同步（时间优先）----

  double _dateParse(Object? v) {
    if (v is! String || v.isEmpty) return double.nan;
    final dt = DateTime.tryParse(v);
    return dt == null ? double.nan : dt.millisecondsSinceEpoch.toDouble();
  }

  /// 自动同步：本地观看时间比 Bangumi 收藏更新时间新 → 推送状态；否则尊重 Bangumi。
  /// 对应 server.js `autoSyncBangumi`。
  Future<Map<String, dynamic>> autoSyncBangumi() async {
    if (_autoSyncRunning) return {'ok': true, 'skipped': true, 'msg': '同步进行中'};
    _autoSyncRunning = true;
    try {
      // 先拉最新收藏；拉取不完整就直接跳过本次自动同步
      final fresh = await fetchCollections();
      if (!jtruthy(fresh['ok'])) {
        final err = jtruthy(fresh['error']) ? jsString(fresh['error']) : '';
        return {'ok': false, 'error': '拉取 Bangumi 收藏失败，跳过自动同步：$err'};
      }
      final lib = store.loadEnriched();
      final meta = store.readMeta();
      final pushed = <String>[];
      final errs = <String>[];
      for (final sh in lib?.shows ?? const <Show>[]) {
        final m = _metaForShow(sh, meta);
        if (m == null || !jtruthy(m['bgmId'])) continue;
        final key = jsString(m['bgmId']);
        final col = collMap[key] is Map
            ? collMap[key] as Map
            : null;
        if (col == null) continue; // 不自动新增收藏：只同步 Bangumi 里已有的条目
        final localAt = jsToNumber(jtruthy(sh.lastAt) ? sh.lastAt : 0);
        if (!(localAt.isFinite && localAt != 0)) continue; // 本地没看过 → 不动
        final rawBgmAt = jtruthy(col['updatedAt']) ? _dateParse(col['updatedAt']) : 0.0;
        final bgmAt = rawBgmAt.isFinite ? rawBgmAt : 0.0;
        if (bgmAt != 0 && localAt <= bgmAt + 60 * 1000) continue; // 以 Bangumi 为准
        final finished =
            (sh.primaryCount ?? 0) > 0 && sh.finishedCount == sh.primaryCount;
        final wantType = finished ? 2 : 3;
        if (col['type'] == wantType) continue; // 状态已一致
        // 不降级：Bangumi 已标记「看过」时，本地「在看」不覆盖
        if (col['type'] == 2 && wantType == 3) continue;
        // 不降级：Bangumi 已标记「抛弃/搁置」时，除非本地确看完，否则不覆盖
        if ((col['type'] == 4 || col['type'] == 5) && !finished) continue;
        final pushedRes = await pushBgmType(m['bgmId'], wantType);
        if (jtruthy(pushedRes['ok'])) {
          collMap[key] = {
            ...Map<String, dynamic>.from(col),
            'type': wantType,
            'updatedAt': _isoNow(),
            'name': m['title'],
          };
          pushed.add('${sh.title} → ${bgmTypeLabel[wantType]}');
          await _delay(const Duration(milliseconds: 700)); // 限速
        } else {
          final err = jtruthy(pushedRes['error'])
              ? jsString(pushedRes['error'])
              : '推送失败';
          errs.add('${sh.title}：$err');
        }
      }
      _writeColl();
      if (pushed.isNotEmpty) {
        store.appendLog({'action': 'bangumi-auto-sync', 'pushed': pushed});
      }
      _log(
        'Bangumi 自动同步：推送 ${pushed.length} 部'
        '${errs.isNotEmpty ? '，失败 ${errs.length}' : ''}',
      );
      return {
        'ok': true,
        'pushed': pushed.length,
        'list': pushed.take(10).toList(),
        'errors': errs.take(5).toList(),
      };
    } finally {
      _autoSyncRunning = false;
    }
  }

  // ---- 批量修改 Bangumi 状态 ----

  Future<bool> _sleepWithCancel(Map<String, dynamic> job, int ms) async {
    final end = _clock() + ms;
    while (_clock() < end) {
      if (job['cancel'] == true) return false;
      final remain = end - _clock();
      await _delay(Duration(milliseconds: remain < 1000 ? remain : 1000));
    }
    return job['cancel'] != true;
  }

  Map<String, dynamic> _summary(Map<String, dynamic> job) {
    final errors = job['errors'] as List<String>;
    final tail = errors.length > 5
        ? errors.sublist(errors.length - 5)
        : List<String>.of(errors);
    return {...job, 'errors': tail};
  }

  void _emitBatch() {
    final job = _batch;
    if (job == null) return;
    onBatchUpdate?.call(_summary(job));
  }

  /// 启动批量设置 Bangumi 收藏状态。对应 server.js `startBgmBatch`。
  Future<Map<String, dynamic>> startBgmBatch(Object? showIds, Object? type) async {
    if (_batch != null && _batch!['running'] == true) {
      return {'ok': false, 'error': '已有批量任务在进行中，请等它完成'};
    }
    final now = _clock();
    if (now < _writeBlockedUntil) {
      return {
        'ok': false,
        'error':
            'Bangumi 写入限流，约 ${_roundCeil((_writeBlockedUntil - now) / 1000)} 秒后再试',
      };
    }
    final tNum = jsToNumber(type);
    final validType =
        tNum.isFinite && tNum == tNum.roundToDouble() && tNum >= 0 && tNum <= 5;
    if (!validType) return {'ok': false, 'error': '无效的状态'};
    final t = tNum.toInt();
    final ids = <String>[];
    for (final raw in (showIds is List ? showIds : const [])) {
      final s = jsString(raw);
      if (!ids.contains(s)) ids.add(s);
    }
    final limitedIds = ids.take(200).toList();
    if (limitedIds.isEmpty) return {'ok': false, 'error': '没有选中番剧'};

    final lib = store.loadEnriched();
    final byId = <String, Show>{
      for (final s in lib?.shows ?? const <Show>[]) s.id: s,
    };
    final meta = store.readMeta();
    final targets = <({String id, String title, Object? bgmId})>[];
    final skipped = <Map<String, dynamic>>[];
    for (final id in limitedIds) {
      final show = byId[id] ?? byId[id.split('#')[0]];
      if (show == null) {
        skipped.add({'id': id, 'reason': '找不到条目'});
        continue;
      }
      final m = _metaForShow(show, meta);
      if (m == null || !jtruthy(m['bgmId'])) {
        skipped.add({'id': id, 'title': show.title, 'reason': '未匹配 Bangumi'});
        continue;
      }
      targets.add((id: show.id, title: show.title, bgmId: m['bgmId']));
    }
    if (targets.isEmpty) {
      return {
        'ok': false,
        'error': '选中的番剧都没有匹配 Bangumi',
        'skipped': skipped,
      };
    }

    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final rnd = Random();
    final suffix = List.generate(
      4,
      (_) => chars[rnd.nextInt(chars.length)],
    ).join();
    final job = <String, dynamic>{
      'id': '${now.toRadixString(36)}$suffix',
      'type': t,
      'running': true,
      'cancel': false,
      'total': targets.length,
      'done': 0,
      'ok': 0,
      'failed': 0,
      'skipped': skipped.length,
      'current': '',
      'errors': <String>[],
      'startedAt': now,
      'finishedAt': null,
    };
    _batch = job;
    _emitBatch();

    unawaited(() async {
      try {
        for (final target in targets) {
          if (job['cancel'] == true) break;
          job['current'] = target.title;
          _emitBatch();

          // 遇到 429 不判失败：等冷却结束，重试同一部（最多 3 次）
          Map<String, dynamic>? r;
          var cancelled = false;
          for (var attempt = 0; attempt < 3 && !cancelled; attempt++) {
            r = await pushBgmType(target.bgmId, t);
            if (jtruthy(r['ok']) || !jtruthy(r['rateLimited'])) break;
            if (job['cancel'] == true) {
              cancelled = true;
              break;
            }
            final waitMs = _imax(1000, _writeBlockedUntil - _clock());
            job['current'] =
                '${target.title}（限流，等待 ${_roundCeil(waitMs / 1000)} 秒）';
            _emitBatch();
            if (!await _sleepWithCancel(job, waitMs)) {
              cancelled = true;
              break;
            }
            job['current'] = target.title;
            _emitBatch();
          }
          if (cancelled) break;

          job['done'] = (job['done'] as int) + 1;
          if (r != null && jtruthy(r['ok'])) {
            job['ok'] = (job['ok'] as int) + 1;
            final key = jsString(target.bgmId);
            if (t == 0) {
              collMap.remove(key);
            } else {
              final prev = collMap[key] is Map
                  ? Map<String, dynamic>.from(collMap[key] as Map)
                  : <String, dynamic>{};
              collMap[key] = {
                ...prev,
                'type': t,
                'updatedAt': _isoNow(),
                'name': target.title,
              };
            }
          } else {
            job['failed'] = (job['failed'] as int) + 1;
            (job['errors'] as List<String>).add(
              '${target.title}：${(r != null && jtruthy(r['error'])) ? jsString(r['error']) : '失败'}',
            );
          }
          _emitBatch();
        }
        try {
          _writeColl();
        } catch (_) {}
        job['running'] = false;
        job['finishedAt'] = _clock();
        job['current'] = '';
        store.appendLog({
          'action': 'bangumi-batch',
          'type': t,
          'total': job['total'],
          'ok': job['ok'],
          'failed': job['failed'],
          'skipped': skipped.length,
          'cancelled': job['cancel'] == true,
        });
        _log(
          '批量修改 Bangumi 状态：${job['ok']}/${job['total']} 成功，'
          '失败 ${job['failed']}，跳过 ${skipped.length}'
          '${job['cancel'] == true ? '（已停止剩余）' : ''}',
        );
        _emitBatch();
      } catch (e) {
        job['running'] = false;
        job['finishedAt'] = _clock();
        (job['errors'] as List<String>).add(_errText(e, ''));
        _log('批量修改异常：${_errText(e, '')}');
        _emitBatch();
      }
    }());

    return {
      'ok': true,
      'job': {
        'id': job['id'],
        'type': t,
        'total': targets.length,
        'skipped': skipped,
      },
    };
  }

  /// 批量任务状态。对应 `/api/bangumi/batch-status`。
  Map<String, dynamic> batchStatus() => {
    'ok': true,
    'job': _batch == null ? null : _summary(_batch!),
  };

  /// 请求停止剩余。对应 `/api/bangumi/batch-cancel`。
  Map<String, dynamic> batchCancel() {
    final job = _batch;
    if (job != null && job['running'] == true) job['cancel'] = true;
    return {'ok': true};
  }
}

String _errText(Object e, String fallback) {
  final s = e.toString();
  final m = s.startsWith('Exception: ') ? s.substring(11) : s;
  return m.isEmpty ? fallback : m;
}
