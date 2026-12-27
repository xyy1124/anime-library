import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../json_store.dart';
import '../text/js.dart';
import 'http_transport.dart';

/// 新版（next）Bangumi API 主机。
class NextHost {
  const NextHost(this.host, {required this.viaProxy});

  final String host;
  final bool viaProxy;
}

/// 网络层配置（对应旧版 CFG 中与网络相关的字段）。
class NetworkConfig {
  NetworkConfig({
    List<String>? bgmHosts,
    this.bgmImgHost = 'lain.bangumi.vip',
    this.danmakuApi = 'https://danmaku-api.152468.xyz',
    this.matchAuto = 0.75,
    this.matchConfirm = 0.5,
    this.proxyProbeUrl = 'https://www.gstatic.com/generate_204',
    List<String>? proxyFallbacks,
    List<String>? bgmSearchHosts,
    this.bgmFallbackHost = 'https://api.bgmapi.com',
    this.anilistUrl = 'https://graphql.anilist.co',
    this.wsrvBase = 'https://wsrv.nl/?url=',
    List<NextHost>? nextHosts,
    this.bgmUserAgent =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/126.0 Safari/537.36',
    this.nextUserAgent = 'Bangumi/2.0.0 (iPhone; iOS 18.0; Build 2000)',
    this.danmakuUserAgent = 'anime-library/1.0',
  }) : bgmHosts =
           bgmHosts ??
           const [
             'https://api.bgm.tv',
             'https://api.bgmapi.com',
             'https://api.bangumi.vip',
           ],
       proxyFallbacks =
           proxyFallbacks ??
           const ['http://127.0.0.1:7897', 'http://127.0.0.1:10809'],
       bgmSearchHosts =
           bgmSearchHosts ?? const ['https://api.bgm.tv', 'https://api.bgmapi.com'],
       nextHosts =
           nextHosts ??
           const [
             NextHost('https://next.bgm.tv', viaProxy: true),
             NextHost('https://next.bangumi.vip', viaProxy: false),
           ];

  final List<String> bgmHosts;
  final String bgmImgHost;
  final String danmakuApi;
  final double matchAuto;
  final double matchConfirm;
  final String proxyProbeUrl;
  final List<String> proxyFallbacks;
  final List<String> bgmSearchHosts;
  final String bgmFallbackHost;
  final String anilistUrl;
  final String wsrvBase;
  final List<NextHost> nextHosts;
  final String bgmUserAgent;
  final String nextUserAgent;
  final String danmakuUserAgent;
}

class NextBgmResult {
  NextBgmResult({
    required this.ok,
    required this.status,
    required this.data,
    required this.error,
  });

  final bool ok;
  final int status;
  final Object? data;
  final String? error;
}

class BgmSearchOutcome {
  const BgmSearchOutcome(this.list, {required this.networkOk});

  final List<Map<String, dynamic>> list;

  /// 至少有一条线路拿到了有效的 Bangumi 响应（list 为空也算网络正常）。
  final bool networkOk;
}

final RegExp _bgmImageDisplayRe = RegExp(
  r'^https?://(lain\.bgm\.tv|lain\.bangumi\.vip|api\.bgm\.tv)/',
  caseSensitive: false,
);

/// 把 Bangumi 封面地址转成界面可直接加载的图片代理地址。
/// 界面里的 Image.network 不走应用代理，原域直连通常不可达。
String bgmImageDisplayUrl(String url) {
  if (url.isEmpty || !_bgmImageDisplayRe.hasMatch(url)) return url;
  final raw = url.replaceFirst(RegExp(r'^https?://'), '');
  return 'https://wsrv.nl/?url=${Uri.encodeComponent(raw)}';
}

/// Bangumi / AniList / 封面 / 新版 API 的网络层。
///
/// 对应 server.js `runCurl / detectProxy / detectBgmHost / bgmRequest /
/// splitBgmSearch / downloadCover / downloadCoverViaProxy / anilistSearch /
/// nextBgmRequest`。所有请求带超时，日志不输出令牌或请求头。
class BangumiNetwork {
  BangumiNetwork({
    required this.transport,
    required this.coversDir,
    NetworkConfig? config,
    this.proxy = 'http://127.0.0.1:7890',
    this.token = '',
    this.log,
    int Function()? clock,
  }) : config = config ?? NetworkConfig(),
       _clock = clock ?? _defaultClock {
    try {
      Directory(coversDir).createSync(recursive: true);
    } catch (_) {}
  }

  final HttpTransport transport;
  final String coversDir;
  final NetworkConfig config;
  final void Function(String message)? log;
  final int Function() _clock;

  String proxy;
  String token;

  static const int proxyTtlMs = 30 * 1000;
  static const int bgmHostTtlMs = 30 * 1000;

  bool? proxyOk;
  int proxyCheckedAt = 0;
  String? _bgmHost;
  bool _bgmViaProxy = false;
  int _bgmChecked = 0;

  static int _defaultClock() => DateTime.now().millisecondsSinceEpoch;

  /// 设置保存后调用：刷新代理与令牌（对应 `Object.assign(CFG, Settings.load())`）。
  void updateSettings({required String proxy, required String token}) {
    final proxyChanged = this.proxy != proxy;
    this.proxy = proxy;
    this.token = token;
    if (proxyChanged) {
      proxyOk = null;
      proxyCheckedAt = 0;
      _bgmHost = null;
      _bgmChecked = 0;
    }
  }

  String? get bgmHost => _bgmHost;
  bool get bgmViaProxy => _bgmViaProxy;

  void _log(String message) => log?.call(message);

  Future<HttpResponse?> _send(
    String method,
    String url, {
    String? proxy,
    Map<String, String>? headers,
    String? body,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    try {
      return await transport.send(
        HttpRequestSpec(
          method: method,
          url: url,
          headers: headers ?? const {},
          body: body,
          proxy: proxy,
          timeout: timeout,
        ),
      );
    } catch (_) {
      return null;
    }
  }

  static bool _ok2xx(int status) => status >= 200 && status < 300;
  static bool _ok23xx(int status) => status >= 200 && status < 400;

  /// 代理探测：依次尝试配置的代理与常见本地端口，探测 gstatic 204。
  /// 对应 server.js `detectProxy`。
  Future<bool> detectProxy({bool force = false}) async {
    final now = _clock();
    final cached = proxyOk;
    if (!force && cached != null && now - proxyCheckedAt < proxyTtlMs) {
      return cached;
    }
    final candidates = <String>[];
    void add(String value) {
      if (!candidates.contains(value)) candidates.add(value);
    }

    add(proxy);
    for (final p in config.proxyFallbacks) {
      add(p);
    }
    for (final candidate in candidates) {
      if (candidate.isEmpty) continue;
      final r = await _send(
        'GET',
        config.proxyProbeUrl,
        proxy: candidate,
        timeout: const Duration(seconds: 4),
      );
      final status = r?.status ?? 0;
      final ok = status == 204 || status == 200 || (status >= 300 && status <= 309);
      if (ok) {
        if (candidate != proxy) {
          _log('代理端口自动切换：$proxy → $candidate');
        }
        proxy = candidate;
        proxyOk = true;
        proxyCheckedAt = now;
        _log('Bangumi 代理（$candidate）检测：可用');
        return true;
      }
    }
    proxyOk = false;
    proxyCheckedAt = now;
    _log('Bangumi 代理检测：不可用（走镜像；30 秒后自动重试）');
    return false;
  }

  /// 选择可用的 Bangumi 主机：本地代理 + 原站优先，否则社区镜像直连。
  /// 对应 server.js `detectBgmHost`。
  Future<String?> detectBgmHost({bool force = false}) async {
    final now = _clock();
    final cachedHost = _bgmHost;
    if (!force &&
        cachedHost != null &&
        cachedHost.isNotEmpty &&
        now - _bgmChecked < bgmHostTtlMs) {
      return cachedHost;
    }
    final original =
        config.bgmHosts.isNotEmpty ? config.bgmHosts[0] : 'https://api.bgm.tv';
    if (await detectProxy(force: force)) {
      final r = await _send(
        'GET',
        '$original/v0/subjects/1',
        proxy: proxy,
        timeout: const Duration(seconds: 5),
      );
      if (r != null && _ok23xx(r.status)) {
        _bgmHost = original;
        _bgmViaProxy = true;
        _bgmChecked = now;
        _log('Bangumi：原站（经本地代理）');
        return _bgmHost;
      }
    }
    for (final host in config.bgmHosts.skip(1)) {
      final r = await _send(
        'GET',
        '$host/v0/subjects/1',
        timeout: const Duration(seconds: 5),
      );
      if (r != null && _ok23xx(r.status)) {
        _bgmHost = host;
        _bgmViaProxy = false;
        _bgmChecked = now;
        _log('Bangumi：镜像 $host（免代理）');
        return _bgmHost;
      }
    }
    _bgmHost = null;
    _bgmChecked = now;
    _log('Bangumi：无可用主机（封面用弹弹play 兜底，30 秒后重试）');
    return null;
  }

  /// Bangumi 请求（GET/POST/DELETE；原站走代理，镜像直连；失败自动换路重试一次）。
  /// 对应 server.js `bgmRequest`。
  Future<Object?> bgmRequest(String method, String urlPath, {Object? body}) async {
    final nullOk = method == 'POST' || method == 'DELETE';
    Future<Object?> run(String host, bool viaProxy) async {
      final headers = <String, String>{
        'User-Agent': config.bgmUserAgent,
        'Accept-Language': 'zh-CN,zh;q=0.9,ja;q=0.8,en;q=0.7',
        if (token.isNotEmpty) 'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      };
      final r = await _send(
        method,
        '$host$urlPath',
        proxy: viaProxy ? proxy : null,
        headers: headers,
        body: method == 'POST' ? jsonEncode(body ?? <String, dynamic>{}) : null,
        timeout: const Duration(seconds: 15),
      );
      if (r == null) return null;
      final text = r.text;
      if (text.isEmpty) return nullOk ? <String, dynamic>{} : null;
      try {
        return jsonDecode(text);
      } catch (_) {
        return nullOk ? <String, dynamic>{} : null;
      }
    }

    var host = await detectBgmHost();
    if (host == null) return null;
    var res = await run(host, _bgmViaProxy);
    if (res != null) return res;

    // 当前路由失败（多半是代理刚开/刚关）→ 强制重判，换另一条路重试一次
    _bgmHost = null;
    _bgmChecked = 0;
    proxyOk = null;
    proxyCheckedAt = 0;
    host = await detectBgmHost(force: true);
    if (host != null) {
      final retry = await run(host, _bgmViaProxy);
      if (retry != null) return retry;
    }
    // 最后的鉴权/详情镜像：api.bgmapi.com 走代理，代理也不可用时直连再试
    if (await detectProxy()) {
      final viaProxy = await run(config.bgmFallbackHost, true);
      if (viaProxy != null) return viaProxy;
    }
    return run(config.bgmFallbackHost, false);
  }

  /// Bangumi 搜索（区分「确实没有结果」与「所有线路都连不上」）。
  ///
  /// 优先沿用旧版路线：代理可用时先经代理请求原站/镜像；代理不可用、探测失败
  /// 或经代理的路线全部无有效响应时，直连社区镜像再试，避免代理没开就完全搜不了。
  Future<BgmSearchOutcome> searchSubjects(String keyword) async {
    String urlOf(String host) =>
        '$host/search/subject/${Uri.encodeComponent(keyword)}'
        '?type=2&responseGroup=medium&max_results=6';
    final headers = <String, String>{
      'User-Agent': config.bgmUserAgent,
      'Accept-Language': 'zh-CN,zh;q=0.9,ja;q=0.8,en;q=0.7',
    };
    var networkOk = false;

    Future<BgmSearchOutcome?> tryHost(String host, String? viaProxy) async {
      final r = await _send(
        'GET',
        urlOf(host),
        proxy: viaProxy,
        headers: headers,
        timeout: const Duration(seconds: 15),
      );
      if (r == null || !_ok2xx(r.status)) return null;
      final text = r.text;
      if (text.isEmpty) return null;
      Object? j;
      try {
        j = jsonDecode(text);
      } catch (_) {
        return null;
      }
      if (j is! Map || j['list'] is! List) return null;
      networkOk = true;
      final list = (j['list'] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      return BgmSearchOutcome(list, networkOk: true);
    }

    if (await detectProxy()) {
      for (final host in config.bgmSearchHosts) {
        final found = await tryHost(host, proxy);
        if (found != null && found.list.isNotEmpty) return found;
      }
    }
    // 经代理已有有效响应（只是确实没有结果）时不必再绕直连
    if (networkOk) return const BgmSearchOutcome([], networkOk: true);

    final direct = await tryHost(config.bgmFallbackHost, null);
    if (direct != null) return direct;
    return BgmSearchOutcome(const [], networkOk: networkOk);
  }

  /// 官方 legacy 搜索。对应 server.js `splitBgmSearch`（新增加直连镜像兜底）。
  Future<List<Map<String, dynamic>>> splitBgmSearch(String keyword) async =>
      (await searchSubjects(keyword)).list;

  Future<List<Map<String, dynamic>>> bgmSearch(String keyword) =>
      splitBgmSearch(keyword);

  Future<String?> _downloadToFile(
    String target,
    String url, {
    String? proxy,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final r = await _send('GET', url, proxy: proxy, timeout: timeout);
    if (r != null) {
      try {
        File(target).writeAsBytesSync(r.bytes);
      } catch (_) {}
    }
    try {
      final f = File(target);
      if (f.existsSync() && f.lengthSync() > 1000) return target;
    } catch (_) {}
    return null;
  }

  static final RegExp _bgmImgRe = RegExp(
    r'lain\.bgm\.tv|lain\.bangumi\.vip|api\.bgm\.tv',
  );

  /// 下载封面（自动选择图片镜像与 wsrv.nl 兜底）。对应 server.js `downloadCover`。
  Future<String?> downloadCover(Object? showId, Object? imgUrlRaw) async {
    final imgUrl = imgUrlRaw is String ? imgUrlRaw : '';
    if (imgUrl.isEmpty) return null;
    final name =
        '${sha1Hex('${showId == null ? '' : jsString(showId)}$imgUrl').substring(0, 16)}.jpg';
    final target = p.join(coversDir, name);
    // 无代理时把原站图片域替换成镜像图片域（lain.bgm.tv → lain.bangumi.vip）
    var url = imgUrl;
    if (!_bgmViaProxy && url.contains('lain.bgm.tv')) {
      url = url.replaceFirst(
        'lain.bgm.tv',
        config.bgmImgHost.isNotEmpty ? config.bgmImgHost : 'lain.bangumi.vip',
      );
    }
    final viaProxy = _bgmViaProxy;
    // 无代理时图片镜像域经常连不上，缩短第一段等待，尽快回退到 wsrv 图片代理
    if (await _downloadToFile(
          target,
          url,
          proxy: viaProxy ? proxy : null,
          timeout: viaProxy
              ? const Duration(seconds: 30)
              : const Duration(seconds: 6),
        ) !=
        null) {
      return name;
    }
    // 图片域名被墙时走 wsrv.nl 图片代理（Kazumi 同款兜底）
    if (_bgmImgRe.hasMatch(imgUrl)) {
      final raw = imgUrl.replaceFirst(RegExp(r'^https?://'), '');
      final wsrv = '${config.wsrvBase}${Uri.encodeComponent(raw)}';
      final useProxy = await detectProxy();
      if (await _downloadToFile(
            target,
            wsrv,
            proxy: useProxy ? proxy : null,
          ) !=
          null) {
        return name;
      }
    }
    return null;
  }

  /// 经代理下载封面（拆分/关联/AI 匹配用）。对应 server.js `downloadCoverViaProxy`。
  Future<String?> downloadCoverViaProxy(Object? showId, Object? imgUrlRaw) async {
    final imgUrl = imgUrlRaw is String ? imgUrlRaw : '';
    if (imgUrl.isEmpty) return null;
    if (!await detectProxy()) return null;
    final name =
        '${sha1Hex('${showId == null ? '' : jsString(showId)}$imgUrl').substring(0, 16)}.jpg';
    final target = p.join(coversDir, name);
    if (await _downloadToFile(target, imgUrl, proxy: proxy) != null) {
      return name;
    }
    if (_bgmImgRe.hasMatch(imgUrl)) {
      final raw = imgUrl.replaceFirst(RegExp(r'^https?://'), '');
      final wsrv = '${config.wsrvBase}${Uri.encodeComponent(raw)}';
      if (await _downloadToFile(target, wsrv, proxy: proxy) != null) {
        return name;
      }
    }
    return null;
  }

  static const String anilistQuery =
      'query(\$s:String){Page(perPage:5){media(search:\$s,type:ANIME)'
      '{id title{romaji native english} coverImage{large} startDate{year month day} '
      'averageScore genres}}}';

  /// AniList GraphQL 搜索（经代理）。对应 server.js `anilistSearch`。
  Future<List<Map<String, dynamic>>> anilistSearch(String keyword) async {
    if (!await detectProxy()) return [];
    final r = await _send(
      'POST',
      config.anilistUrl,
      proxy: proxy,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'query': anilistQuery,
        'variables': {'s': keyword},
      }),
      timeout: const Duration(seconds: 20),
    );
    if (r == null) return [];
    final text = r.text;
    if (text.isEmpty) return [];
    try {
      final j = jsonDecode(text);
      if (j is Map) {
        final data = j['data'];
        if (data is Map) {
          final page = data['Page'];
          if (page is Map && page['media'] is List) {
            return (page['media'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();
          }
        }
      }
    } catch (_) {}
    return [];
  }

  /// 新版 API 请求：官方 next.bgm.tv（走代理）/ 社区 next.bangumi.vip（直连）。
  /// 对应 server.js `nextBgmRequest`。
  Future<NextBgmResult> nextBgmRequest(
    String urlPath, {
    String method = 'GET',
    Object? body,
  }) async {
    var last = NextBgmResult(
      ok: false,
      status: 0,
      data: <String, dynamic>{},
      error: '网络错误',
    );
    for (final next in config.nextHosts) {
      if (next.viaProxy && !await detectProxy()) continue;
      final headers = <String, String>{
        'User-Agent': config.nextUserAgent,
        if (token.isNotEmpty) 'Authorization': 'Bearer $token',
        'Accept': 'application/json',
      };
      if (method != 'GET') {
        headers['Content-Type'] = 'application/json';
      }
      final r = await _send(
        method,
        '${next.host}$urlPath',
        proxy: next.viaProxy ? proxy : null,
        headers: headers,
        body: method != 'GET' && body != null ? jsonEncode(body) : null,
        timeout: const Duration(seconds: 25),
      );
      if (r == null) {
        last = NextBgmResult(
          ok: false,
          status: 0,
          data: null,
          error: '网络错误',
        );
        continue;
      }
      final status = r.status;
      final bodyText = r.text;
      Object? data;
      if (bodyText.trim().isNotEmpty) {
        try {
          data = jsonDecode(bodyText);
        } catch (_) {}
      }
      final ok = _ok2xx(status) && (data != null || bodyText.trim().isEmpty);
      final result = NextBgmResult(
        ok: ok,
        status: status,
        data: jtruthy(data) ? data : <String, dynamic>{},
        error: ok ? null : (status == 429 ? 'RATE_LIMIT' : 'HTTP $status'),
      );
      if (ok) return result;
      last = result;
      if (status == 429) return result; // 限流时不要继续撞镜像
    }
    return last;
  }
}
