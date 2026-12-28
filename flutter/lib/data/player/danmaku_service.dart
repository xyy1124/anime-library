import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../json_store.dart';
import '../matching/title_match.dart';
import '../network/http_transport.dart';

/// 一条弹弹play 兼容格式的弹幕（时间/模式/颜色/文本）。
class DanmakuComment {
  const DanmakuComment({
    required this.time,
    required this.mode,
    required this.color,
    required this.text,
  });

  /// 出现时间（秒）。
  final double time;

  /// 1/2/3 滚动，4 底部，5 顶部。
  final int mode;

  /// 十进制 RGB 颜色（0xRRGGBB）。
  final int color;

  final String text;

  Map<String, dynamic> toJson() => {
    'time': time,
    'mode': mode,
    'color': color,
    'text': text,
  };

  static DanmakuComment? tryParse(Object? raw) {
    if (raw is Map) {
      final time = raw['time'];
      final text = raw['text'];
      if (time is! num || text is! String || text.isEmpty) return null;
      final mode = raw['mode'] is num ? (raw['mode'] as num).toInt() : 1;
      final color = raw['color'] is num
          ? (raw['color'] as num).toInt()
          : 0xFFFFFF;
      return DanmakuComment(
        time: time.toDouble(),
        mode: mode,
        color: color,
        text: text,
      );
    }
    if (raw is List && raw.length >= 4) {
      final time = raw[0];
      final text = raw[3];
      if (time is! num || text is! String || text.isEmpty) return null;
      return DanmakuComment(
        time: time.toDouble(),
        mode: raw[1] is num ? (raw[1] as num).toInt() : 1,
        color: raw[2] is num ? (raw[2] as num).toInt() : 0xFFFFFF,
        text: text,
      );
    }
    return null;
  }
}

class DanmakuFetchResult {
  const DanmakuFetchResult({
    required this.ok,
    this.comments = const [],
    this.animeTitle,
    this.episodeTitle,
    this.fromCache = false,
    this.message,
    this.source,
  });

  final bool ok;
  final List<DanmakuComment> comments;
  final String? animeTitle;
  final String? episodeTitle;
  final bool fromCache;
  final String? message;

  /// 弹幕实际来源（dandan / primary / fivedm / animeko），用于缓存升级判断。
  final String? source;
}

/// 屏蔽词/正则过滤：忽略大小写，命中的弹幕被移除；非法正则会静默忽略。
List<DanmakuComment> filterDanmakuComments(
  List<DanmakuComment> comments,
  List<String> blockWords, {
  List<String> blockRegex = const [],
}) {
  final words = [
    for (final w in blockWords)
      if (w.trim().isNotEmpty) w.trim().toLowerCase(),
  ];
  final patterns = <RegExp>[];
  for (final raw in blockRegex) {
    final pattern = raw.trim();
    if (pattern.isEmpty) continue;
    try {
      patterns.add(RegExp(pattern, caseSensitive: false));
    } catch (_) {
      // 非法正则不影响其它屏蔽规则。
    }
  }
  if (words.isEmpty && patterns.isEmpty) return comments;
  return [
    for (final c in comments)
      if (!words.any((w) => c.text.toLowerCase().contains(w)) &&
          !patterns.any((re) => re.hasMatch(c.text)))
        c,
  ];
}

/// 弹幕客户端：配置弹弹play账号时优先走 NipaPlay 中转，其次主接口
/// `danmaku-api.152468.xyz`，缺失时直连回退 5dm 与 Animeko。
/// 流程：番名搜索 → 剧集匹配 → 拉取弹幕；结果缓存到 `data/danmaku/`，异常静默降级。
class DanmakuService {
  DanmakuService({
    required this.transport,
    required this.cacheDir,
    this.baseUrl = kDefaultDanmakuBaseUrl,
    this.fiveDmBaseUrl = kDefaultFiveDmBaseUrl,
    this.animekoBaseUrls = kDefaultAnimekoBaseUrls,
    this.bangumiMirrorUrl = kDefaultBangumiMirrorUrl,
    this.dandanAccount = '',
    this.dandanPassword = '',
    this.nipaplayBaseUrls = kDefaultNipaplayBaseUrls,
    this.proxy = '',
    this.timeout = const Duration(seconds: 12),
    int Function()? nowMs,
    this.cacheTtl = const Duration(days: 7),
  }) : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const String kDefaultDanmakuBaseUrl = 'https://danmaku-api.152468.xyz';
  static const String kDefaultFiveDmBaseUrl = 'https://www.5dm.dev';
  static const String kDefaultBangumiMirrorUrl = 'https://api.agm.lat';
  static const List<String> kDefaultAnimekoBaseUrls = [
    'https://api.animeko.org',
    'https://danmaku-cn.myani.org',
    'https://s1.animeko.openani.org',
    'https://danmaku-global.myani.org',
  ];
  static const List<String> kDefaultNipaplayBaseUrls = [
    'https://nipaplay.aimes-soft.com/dandanplay',
  ];
  static const Duration _animekoNodeTimeout = Duration(seconds: 5);
  static const Duration _nipaNativeTimeout = Duration(seconds: 60);
  static const int _nipaFailureCooldownMs = 45 * 1000;
  static const String _sourceDandan = 'dandan';
  static const String _sourcePrimary = 'primary';
  static const String _sourceFiveDm = 'fivedm';
  static const String _sourceAnimeko = 'animeko';
  static const Map<String, String> _fiveDmHtmlHeaders = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36',
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9',
  };
  static const Map<String, String> _fiveDmJsonHeaders = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36',
    'Accept': 'application/json',
    'Accept-Language': 'zh-CN,zh;q=0.9',
  };
  static const Map<String, String> _animekoHeaders = {
    'Accept': 'application/json',
  };

  final HttpTransport transport;
  final String cacheDir;
  final String baseUrl;
  final String fiveDmBaseUrl;
  final List<String> animekoBaseUrls;
  final String bangumiMirrorUrl;
  final String dandanAccount;
  final String dandanPassword;
  final List<String> nipaplayBaseUrls;
  final String proxy;
  final Duration timeout;
  final Duration cacheTtl;
  final int Function() _nowMs;
  final Map<String, Map<String, dynamic>> _animekoSubjectCache = {};
  final Map<String, Future<DanmakuFetchResult>> _inflight = {};
  final Map<String, Map<String, dynamic>> _nipaJsonCache = {};
  String? _nipaToken;
  String? _nipaTokenGateway;
  int _nipaCooldownUntil = 0;

  bool get _hasDandanAccount =>
      dandanAccount.trim().isNotEmpty && dandanPassword.isNotEmpty;

  Future<DanmakuFetchResult> fetch({
    required String showTitle,
    num? episodeNumber,
    String? episodeName,
    Object? bgmId,
  }) {
    final title = showTitle.trim();
    if (title.isEmpty) {
      return Future.value(const DanmakuFetchResult(ok: false, message: '缺少番名'));
    }
    final cacheFile = _cacheFileFor(title, episodeNumber, episodeName);
    final cached = _readCache(cacheFile);
    final cacheFresh =
        cached != null &&
        _nowMs() - cached.fetchedAt <= cacheTtl.inMilliseconds;
    // 配置账号后，旧版本/兜底源写入的缓存让位给完整弹弹play弹幕重拉一次。
    if (cacheFresh && (!_hasDandanAccount || cached.source == _sourceDandan)) {
      return Future.value(
        DanmakuFetchResult(
          ok: true,
          comments: cached.comments,
          animeTitle: cached.animeTitle,
          episodeTitle: cached.episodeTitle,
          fromCache: true,
          source: cached.source,
        ),
      );
    }
    final key = p.normalize(cacheFile);
    final running = _inflight[key];
    if (running != null) return running;
    final future = _fetchAndCache(
      cacheFile: cacheFile,
      cached: cached,
      showTitle: title,
      episodeNumber: episodeNumber,
      episodeName: episodeName,
      bgmId: bgmId,
    );
    _inflight[key] = future;
    return future.whenComplete(() {
      if (identical(_inflight[key], future)) _inflight.remove(key);
    });
  }

  /// 后台预取：与正常 [fetch] 共享缓存与在途请求，失败静默。
  Future<void> prefetch({
    required String showTitle,
    num? episodeNumber,
    String? episodeName,
    Object? bgmId,
  }) async {
    try {
      await fetch(
        showTitle: showTitle,
        episodeNumber: episodeNumber,
        episodeName: episodeName,
        bgmId: bgmId,
      );
    } catch (_) {
      // 预取失败不影响后续播放时的正常加载。
    }
  }

  Future<DanmakuFetchResult> _fetchAndCache({
    required String cacheFile,
    required _DanmakuCache? cached,
    required String showTitle,
    num? episodeNumber,
    String? episodeName,
    Object? bgmId,
  }) async {
    try {
      final result = await _fetchNetwork(
        showTitle: showTitle,
        episodeNumber: episodeNumber,
        episodeName: episodeName,
        bgmId: bgmId,
      );
      if (result.ok && result.comments.isNotEmpty) {
        _writeCache(cacheFile, result);
      }
      return result;
    } catch (e) {
      if (cached != null) {
        return DanmakuFetchResult(
          ok: true,
          comments: cached.comments,
          animeTitle: cached.animeTitle,
          episodeTitle: cached.episodeTitle,
          fromCache: true,
          message: '弹幕服务不可用，已使用缓存',
          source: cached.source,
        );
      }
      return DanmakuFetchResult(ok: false, message: _shortError(e));
    }
  }

  Future<DanmakuFetchResult> _fetchNetwork({
    required String showTitle,
    num? episodeNumber,
    String? episodeName,
    Object? bgmId,
  }) async {
    final empties = <DanmakuFetchResult>[];
    if (_hasDandanAccount && _nowMs() >= _nipaCooldownUntil) {
      try {
        final dandan = _withSource(
          await _fetchFrom(
            showTitle: showTitle,
            episodeNumber: episodeNumber,
            episodeName: episodeName,
            getJson: _getNipaJson,
          ),
          _sourceDandan,
        );
        _nipaCooldownUntil = 0;
        if (dandan.comments.isNotEmpty) return dandan;
        empties.add(dandan);
      } catch (_) {
        // 账号源连续不可用会耗尽逐请求超时，冷却一段时间内直接走公共源。
        _nipaCooldownUntil = _nowMs() + _nipaFailureCooldownMs;
      }
    }

    DanmakuFetchResult? primary;
    Object? primaryError;
    StackTrace? primaryStack;
    try {
      primary = _withSource(
        await _fetchFrom(
          showTitle: showTitle,
          episodeNumber: episodeNumber,
          episodeName: episodeName,
          getJson: _getJson,
        ),
        _sourcePrimary,
      );
      if (primary.comments.isNotEmpty) return primary;
    } catch (e, st) {
      primaryError = e;
      primaryStack = st;
    }
    if (primary != null) empties.add(primary);

    try {
      final fiveDm = _withSource(
        await _fetchFromFiveDm(
          showTitle: showTitle,
          episodeNumber: episodeNumber,
          episodeName: episodeName,
          bgmId: bgmId,
        ),
        _sourceFiveDm,
      );
      if (fiveDm.comments.isNotEmpty) return fiveDm;
      empties.add(fiveDm);
    } catch (_) {
      // 5dm 不可用时继续尝试 Animeko。
    }

    try {
      final animeko = _withSource(
        await _fetchFromAnimeko(
          showTitle: showTitle,
          episodeNumber: episodeNumber,
          episodeName: episodeName,
          bgmId: bgmId,
        ),
        _sourceAnimeko,
      );
      if (animeko.comments.isNotEmpty) return animeko;
      empties.add(animeko);
    } catch (_) {
      // Animeko 也不可用时按已有空结果/主源错误处理。
    }

    if (empties.isNotEmpty) {
      var best = empties.first;
      for (final result in empties.skip(1)) {
        if (_resultRank(result) > _resultRank(best)) best = result;
      }
      // 主源异常且其它源都没有弹幕时保留错误语义，让 fetch 能回退到旧缓存。
      if (primaryError == null) return best;
    }
    if (primaryError != null) {
      Error.throwWithStackTrace(primaryError, primaryStack!);
    }
    return const DanmakuFetchResult(ok: true, message: '未找到对应剧集');
  }

  Future<DanmakuFetchResult> _fetchFrom({
    required String showTitle,
    num? episodeNumber,
    String? episodeName,
    required Future<Map<String, dynamic>> Function(String path) getJson,
    int maxCandidates = 1,
  }) async {
    final search = await getJson(
      '/api/v2/search/anime?keyword=${Uri.encodeQueryComponent(showTitle)}',
    );
    final animeList = search['animes'] is List
        ? search['animes'] as List
        : const [];
    final candidates = <BgmSubjectRef>[];
    final rawById = <String, Map<String, dynamic>>{};
    for (final item in animeList) {
      if (item is! Map) continue;
      final raw = Map<String, dynamic>.from(item);
      final animeId = raw['animeId'];
      final animeTitle = raw['animeTitle'];
      if (animeId == null || animeTitle is! String || animeTitle.isEmpty) {
        continue;
      }
      final key = '$animeId';
      candidates.add(
        BgmSubjectRef(id: key, name: animeTitle, nameCn: animeTitle),
      );
      rawById[key] = raw;
    }
    if (candidates.isEmpty) {
      return const DanmakuFetchResult(ok: true, message: '未找到匹配的番剧，请检查番名或稍后重试');
    }
    final ranked = <({Map<String, dynamic> raw, double score, int order})>[];
    for (var i = 0; i < candidates.length; i++) {
      final raw = rawById['${candidates[i].id}'];
      if (raw == null) continue;
      ranked.add((
        raw: raw,
        score: candidateScore(showTitle, candidates[i]),
        order: i,
      ));
    }
    ranked.sort((a, b) {
      final c = b.score.compareTo(a.score);
      return c != 0 ? c : a.order.compareTo(b.order);
    });
    if (ranked.isEmpty || ranked.first.score < 0.3) {
      return const DanmakuFetchResult(ok: true, message: '未找到足够相似的番剧');
    }
    final scanCandidates = maxCandidates > 1;
    final limit = maxCandidates < 1 ? 1 : maxCandidates;
    final candidatesToTry = ranked
        .where((c) => c.score >= 0.3)
        .take(limit)
        .toList();
    DanmakuFetchResult? emptyResult;
    Object? lastError;
    void rememberEmpty(DanmakuFetchResult result) {
      if (emptyResult == null ||
          _resultRank(result) > _resultRank(emptyResult!)) {
        emptyResult = result;
      }
    }

    for (final candidate in candidatesToTry) {
      final anime = candidate.raw;
      final animeTitle = anime['animeTitle'] is String
          ? anime['animeTitle'] as String
          : showTitle;
      final bangumiId = anime['bangumiId'];
      if (bangumiId == null) {
        rememberEmpty(
          DanmakuFetchResult(
            ok: true,
            animeTitle: animeTitle,
            message: '该条目缺少剧集信息',
          ),
        );
        if (!scanCandidates) break;
        continue;
      }
      try {
        final detail = await getJson('/api/v2/bangumi/$bangumiId');
        final bangumi = detail['bangumi'] is Map
            ? Map<String, dynamic>.from(detail['bangumi'] as Map)
            : const <String, dynamic>{};
        final episodesRaw = bangumi['episodes'] is List
            ? bangumi['episodes'] as List
            : const [];
        final episodes = [
          for (final e in episodesRaw)
            if (e is Map) Map<String, dynamic>.from(e),
        ];
        final ep = _matchEpisode(episodes, episodeNumber, episodeName);
        if (ep == null) {
          rememberEmpty(
            DanmakuFetchResult(
              ok: true,
              animeTitle: animeTitle,
              message: '未找到对应剧集',
            ),
          );
          if (!scanCandidates) break;
          continue;
        }
        final episodeId = ep['episodeId'];
        final episodeTitle = ep['episodeTitle'] is String
            ? ep['episodeTitle'] as String
            : null;
        if (episodeId == null) {
          rememberEmpty(
            DanmakuFetchResult(
              ok: true,
              animeTitle: animeTitle,
              episodeTitle: episodeTitle,
              message: '未找到对应剧集',
            ),
          );
          if (!scanCandidates) break;
          continue;
        }
        final commentJson = await getJson(
          '/api/v2/comment/$episodeId?withRelated=true&chConvert=1',
        );
        final comments = _parseComments(commentJson);
        final result = DanmakuFetchResult(
          ok: true,
          comments: comments,
          animeTitle: animeTitle,
          episodeTitle: episodeTitle,
          message: comments.isEmpty ? '该集暂无弹幕' : null,
        );
        if (comments.isNotEmpty) return result;
        rememberEmpty(result);
        if (!scanCandidates) return result;
      } catch (e) {
        if (!scanCandidates) rethrow;
        lastError = e;
      }
    }
    if (emptyResult != null) return emptyResult!;
    if (lastError != null) throw lastError;
    return const DanmakuFetchResult(ok: true, message: '未找到对应剧集');
  }

  static int _resultRank(DanmakuFetchResult result) =>
      (result.animeTitle != null ? 2 : 0) +
      (result.episodeTitle != null ? 1 : 0);

  static DanmakuFetchResult _withSource(
    DanmakuFetchResult result,
    String source,
  ) {
    if (result.source == source) return result;
    return DanmakuFetchResult(
      ok: result.ok,
      comments: result.comments,
      animeTitle: result.animeTitle,
      episodeTitle: result.episodeTitle,
      fromCache: result.fromCache,
      message: result.message,
      source: source,
    );
  }

  static Map<String, dynamic>? _matchEpisode(
    List<Map<String, dynamic>> episodes,
    num? episodeNumber,
    String? episodeName,
  ) {
    if (episodes.isEmpty) return null;
    if (episodeNumber != null) {
      final want = episodeNumber.toDouble();
      for (final ep in episodes) {
        final raw = ep['episodeNumber'];
        final n = raw is num ? raw.toDouble() : double.tryParse('$raw');
        if (n != null && (n - want).abs() < 0.001) return ep;
      }
    }
    final name = episodeName?.trim() ?? '';
    if (name.isNotEmpty) {
      Map<String, dynamic>? best;
      var bestScore = 0.0;
      for (final ep in episodes) {
        final t = ep['episodeTitle'];
        if (t is! String || t.isEmpty) continue;
        final sc = similarity(name, t);
        if (sc > bestScore) {
          bestScore = sc;
          best = ep;
        }
      }
      if (best != null && bestScore >= 0.6) return best;
    }
    if (episodes.length == 1) return episodes.first;
    return null;
  }

  static List<DanmakuComment> _parseComments(Map<String, dynamic> json) {
    final list = json['comments'] is List ? json['comments'] as List : const [];
    final out = <DanmakuComment>[];
    for (final item in list) {
      if (item is! Map) continue;
      final pRaw = item['p'];
      final text = item['m'];
      if (pRaw is! String || text is! String || text.trim().isEmpty) continue;
      final parts = pRaw.split(',');
      if (parts.length < 3) continue;
      final time = double.tryParse(parts[0].trim());
      final mode = int.tryParse(parts[1].trim());
      final color = int.tryParse(parts[2].trim());
      if (time == null || time.isNaN || time < 0) continue;
      out.add(
        DanmakuComment(
          time: time,
          mode: mode ?? 1,
          color: color ?? 0xFFFFFF,
          text: text.trim(),
        ),
      );
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }

  static String _trimSlash(String url) =>
      url.trim().replaceAll(RegExp(r'/+$'), '');

  static num? _asNum(Object? value) {
    if (value is num) return value.isFinite ? value : null;
    if (value is String) {
      final parsed = num.tryParse(value.trim());
      return parsed != null && parsed.isFinite ? parsed : null;
    }
    return null;
  }

  static String _decodeHtml(String value) {
    return value
        .replaceAllMapped(
          RegExp(r'&#(\d+);'),
          (m) => String.fromCharCode(int.tryParse(m.group(1)!) ?? 0),
        )
        .replaceAllMapped(
          RegExp(r'&#x([0-9a-fA-F]+);'),
          (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
        )
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&');
  }

  static String _stripHtml(String value) {
    final text = _decodeHtml(value.replaceAll(RegExp(r'<[^>]*>'), ' '));
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static bool _isFiveDmBlocked(String html) {
    return RegExp(
      r'Attention Required|cf-error-details|Sorry, you have been blocked|Just a moment',
      caseSensitive: false,
    ).hasMatch(html);
  }

  List<_FiveDmCandidate> _parseFiveDmSearch(String html) {
    final cards = RegExp(
      r'''<article[^>]*class=["'][^"']*anime-card[^"']*["'][^>]*>([\s\S]*?)</article>''',
      caseSensitive: false,
    ).allMatches(html);
    final out = <_FiveDmCandidate>[];
    final seen = <String>{};
    for (final cardMatch in cards) {
      final card = cardMatch.group(1) ?? '';
      final hrefMatch = RegExp(
        r'''<a[^>]*href=["']([^"']+)["']''',
        caseSensitive: false,
      ).firstMatch(card);
      if (hrefMatch == null) continue;
      final href = _decodeHtml(hrefMatch.group(1)!);
      final id = RegExp(
        r'/dv(\d+)',
        caseSensitive: false,
      ).firstMatch(href)?.group(1);
      if (id == null || !seen.add(id)) continue;
      String title = '';
      final h3Title = RegExp(
        r'''<h3[^>]*title=["']([^"']+)["']''',
        caseSensitive: false,
      ).firstMatch(card);
      if (h3Title != null) title = _stripHtml(h3Title.group(1)!);
      if (title.isEmpty) {
        final h3 = RegExp(
          r'''<h3[^>]*>([\s\S]*?)</h3>''',
          caseSensitive: false,
        ).firstMatch(card);
        if (h3 != null) title = _stripHtml(h3.group(1)!);
      }
      if (title.isEmpty) continue;
      out.add(_FiveDmCandidate(id: id, title: title));
    }
    return out;
  }

  _FiveDmDetail? _parseFiveDmDetail(String html, String requestedId) {
    Map<String, dynamic> config = const {};
    final configMatch = RegExp(
      r'''<script[^>]*id=["']moe-player-config["'][^>]*>([\s\S]*?)</script>''',
      caseSensitive: false,
    ).firstMatch(html);
    if (configMatch != null) {
      try {
        final decoded = jsonDecode(configMatch.group(1)!);
        if (decoded is Map) config = Map<String, dynamic>.from(decoded);
      } catch (_) {
        // 页面配置解析失败时继续尝试解析剧集链接。
      }
    }
    final idRaw = config['id'];
    final id = idRaw != null && '$idRaw'.isNotEmpty ? '$idRaw' : requestedId;
    final line = _asNum(config['line'])?.toInt() ?? 1;
    final restRaw = config['rest'];
    final rest = restRaw is String && restRaw.trim().isNotEmpty
        ? restRaw.trim()
        : null;
    final row =
        RegExp(
          '<tr[^>]*data-source-row=["\']$line["\'][^>]*>([\\s\\S]*?)</tr>',
          caseSensitive: false,
        ).firstMatch(html)?.group(1) ??
        '';
    final episodes = <_FiveDmEpisode>[];
    final seen = <int>{};
    final anchorRe = RegExp(
      r'<a\b([^>]*)>([\s\S]*?)</a>',
      caseSensitive: false,
    );
    for (final anchor in anchorRe.allMatches(row)) {
      final attrs = anchor.group(1) ?? '';
      if (!RegExp(
        r'''class=["'][^"']*multilink-btn''',
        caseSensitive: false,
      ).hasMatch(attrs)) {
        continue;
      }
      final hrefMatch = RegExp(
        r'''href=["']([^"']+)["']''',
        caseSensitive: false,
      ).firstMatch(attrs);
      if (hrefMatch == null) continue;
      final href = _decodeHtml(hrefMatch.group(1)!);
      final uri = Uri.tryParse(href);
      final link = _asNum(uri?.queryParameters['link'])?.toInt();
      if (link == null || link <= 0 || !seen.add(link)) continue;
      final titleAttr = RegExp(
        r'''title=["']([^"']*)["']''',
        caseSensitive: false,
      ).firstMatch(attrs);
      var title = titleAttr == null ? '' : _stripHtml(titleAttr.group(1) ?? '');
      if (title.isEmpty) title = _stripHtml(anchor.group(2) ?? '');
      if (title.isEmpty) title = '第$link集';
      episodes.add(_FiveDmEpisode(link: link, title: title));
    }
    if (episodes.isEmpty) {
      final epNo = _asNum(config['episode'])?.toInt();
      final epTitle = config['episodeTitle'] is String
          ? (config['episodeTitle'] as String).trim()
          : '';
      if (epNo != null && epNo > 0) {
        episodes.add(
          _FiveDmEpisode(
            link: epNo,
            title: epTitle.isNotEmpty ? epTitle : '第$epNo集',
          ),
        );
      }
    }
    if (episodes.isEmpty) return null;
    episodes.sort((a, b) => a.link.compareTo(b.link));
    return _FiveDmDetail(id: id, line: line, restUrl: rest, episodes: episodes);
  }

  List<DanmakuComment> _parseFiveDmComments(Map<String, dynamic> json) {
    const modeMap = <int, int>{0: 1, 1: 5, 2: 4};
    final out = <DanmakuComment>[];
    void add(
      Object? rawTime,
      Object? rawMode,
      Object? rawColor,
      Object? rawText,
    ) {
      final time = _asNum(rawTime);
      final text = rawText is String ? rawText.trim() : '$rawText'.trim();
      if (time == null || time < 0 || text.isEmpty) return;
      if (text == '文明追番，请勿剧透！') return;
      final modeRaw = _asNum(rawMode)?.toInt() ?? 0;
      final colorRaw = _asNum(rawColor)?.toInt() ?? 0xFFFFFF;
      out.add(
        DanmakuComment(
          time: time.toDouble(),
          mode: modeMap[modeRaw] ?? 1,
          color: colorRaw < 0 ? 0xFFFFFF : colorRaw,
          text: text,
        ),
      );
    }

    final data = json['data'];
    if (data is List) {
      for (final item in data) {
        if (item is List && item.length >= 5) {
          add(item[0], item[1], item[2], item[4]);
        } else if (item is Map) {
          add(
            item['time'] ?? item['progress'],
            item['type'] ?? item['position'],
            item['color'] ?? item['bcolor'],
            item['text'] ?? item['content'],
          );
        }
      }
    }
    if (out.isEmpty && json['records'] is List) {
      for (final item in json['records'] as List) {
        if (item is Map) {
          add(item['time'], 0, 0xFFFFFF, item['text'] ?? item['content']);
        }
      }
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }

  int? _directFiveDmLink(num? episodeNumber, List<int> links) {
    if (episodeNumber == null) return links.length == 1 ? links.first : null;
    if (!episodeNumber.isFinite) return null;
    final value = episodeNumber.toDouble();
    if (value <= 0 || (value - value.roundToDouble()).abs() > 0.001) {
      return null;
    }
    final wanted = value.round();
    return links.contains(wanted) ? wanted : null;
  }

  Future<int?> _relativeEpisodeViaAnimeko({
    required String showTitle,
    required num episodeNumber,
    String? episodeName,
    Object? bgmId,
  }) async {
    final subject = await _loadAnimekoSubject(
      showTitle: showTitle,
      bgmId: bgmId,
    );
    if (subject == null) return null;
    final ep = _matchAnimekoEpisode(subject, episodeNumber, episodeName);
    if (ep == null) return null;
    return _animekoRelativeNumber(subject, ep);
  }

  Future<DanmakuFetchResult> _fetchFromFiveDm({
    required String showTitle,
    num? episodeNumber,
    String? episodeName,
    Object? bgmId,
  }) async {
    final queries = <String>[];
    void addQuery(String raw) {
      final q = raw.trim();
      if (q.isNotEmpty && !queries.contains(q)) queries.add(q);
    }

    addQuery(showTitle);
    for (final q in buildQueries(showTitle)) {
      addQuery(q);
    }
    final base = _trimSlash(fiveDmBaseUrl);
    var candidates = const <_FiveDmCandidate>[];
    for (final query in queries.take(3)) {
      final url =
          '$base/?cat=-1%2C4%2C3%2C11&s=${Uri.encodeQueryComponent(query)}&sort=date';
      final html = await _getTextUrl(url, headers: _fiveDmHtmlHeaders);
      if (_isFiveDmBlocked(html)) {
        throw HttpTransportException('5dm 访问受限');
      }
      final parsed = _parseFiveDmSearch(html);
      if (parsed.isNotEmpty) {
        candidates = parsed;
        break;
      }
    }
    if (candidates.isEmpty) {
      return const DanmakuFetchResult(ok: true, message: '5dm 未找到匹配的番剧');
    }

    final wantSeason = seasonOf(showTitle);
    final ranked = <({_FiveDmCandidate candidate, double score, int order})>[];
    for (var i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      var score = candidateScore(
        showTitle,
        BgmSubjectRef(
          id: candidate.id,
          name: candidate.title,
          nameCn: candidate.title,
        ),
      );
      final candSeason = seasonOf(candidate.title);
      if (wantSeason != null && wantSeason > 1 && candSeason == null) {
        score -= 0.12;
      }
      ranked.add((candidate: candidate, score: score, order: i));
    }
    ranked.sort((a, b) {
      final c = b.score.compareTo(a.score);
      return c != 0 ? c : a.order.compareTo(b.order);
    });
    if (ranked.first.score < 0.3) {
      return const DanmakuFetchResult(ok: true, message: '未找到足够相似的番剧');
    }

    DanmakuFetchResult? bestEmpty;
    Object? lastError;
    void rememberEmpty(DanmakuFetchResult result) {
      if (bestEmpty == null || _resultRank(result) > _resultRank(bestEmpty!)) {
        bestEmpty = result;
      }
    }

    for (final entry in ranked.where((e) => e.score >= 0.3).take(4)) {
      final candidate = entry.candidate;
      final candSeason = seasonOf(candidate.title);
      if (wantSeason != null &&
          candSeason != null &&
          wantSeason != candSeason) {
        continue;
      }
      if (wantSeason != null && wantSeason > 1 && candSeason == null) {
        continue;
      }
      try {
        final detailHtml = await _getTextUrl(
          '$base/end/dv${candidate.id}',
          headers: _fiveDmHtmlHeaders,
        );
        if (_isFiveDmBlocked(detailHtml)) {
          throw HttpTransportException('5dm 访问受限');
        }
        final detail = _parseFiveDmDetail(detailHtml, candidate.id);
        if (detail == null) {
          lastError = '5dm 条目缺少剧集信息';
          continue;
        }
        final links = detail.episodes.map((e) => e.link).toList();
        var link = _directFiveDmLink(episodeNumber, links);
        if (link == null && episodeNumber != null) {
          try {
            final relative = await _relativeEpisodeViaAnimeko(
              showTitle: showTitle,
              episodeNumber: episodeNumber,
              episodeName: episodeName,
              bgmId: bgmId,
            );
            if (relative != null && links.contains(relative)) {
              link = relative;
            }
          } catch (_) {
            // 分集映射不可用时继续检查下一个候选。
          }
        }
        if (link == null) {
          rememberEmpty(
            DanmakuFetchResult(
              ok: true,
              animeTitle: candidate.title,
              message: '未找到对应剧集',
            ),
          );
          continue;
        }
        final restUrl =
            detail.restUrl ?? '$base/wp-json/moe/v1/danmaku/${detail.id}';
        final sep = restUrl.contains('?') ? '&' : '?';
        final apiUrl = '$restUrl${sep}line=${detail.line}&episode=$link';
        final json = await _getJsonUrl(apiUrl, headers: _fiveDmJsonHeaders);
        final comments = _parseFiveDmComments(json);
        final episodeTitle = detail.titleFor(link);
        final result = DanmakuFetchResult(
          ok: true,
          comments: comments,
          animeTitle: candidate.title,
          episodeTitle: episodeTitle,
          message: comments.isEmpty ? '该集暂无弹幕' : null,
        );
        if (comments.isNotEmpty) return result;
        rememberEmpty(result);
      } catch (e) {
        lastError = e;
      }
    }
    if (bestEmpty != null) return bestEmpty!;
    if (lastError != null) {
      throw HttpTransportException(_shortError(lastError));
    }
    return const DanmakuFetchResult(ok: true, message: '未找到对应剧集');
  }

  Future<Map<String, dynamic>?> _loadAnimekoSubject({
    required String showTitle,
    Object? bgmId,
  }) async {
    final rawId = bgmId == null ? '' : '$bgmId'.trim();
    if (rawId.isNotEmpty && rawId != 'null') {
      try {
        return await _fetchAnimekoSubjectById(rawId);
      } catch (e) {
        if (!'$e'.contains('HTTP 404')) rethrow;
      }
    }
    final subjectId = await _searchBangumiSubjectId(showTitle);
    if (subjectId == null) return null;
    return _fetchAnimekoSubjectById(subjectId);
  }

  Future<Map<String, dynamic>> _fetchAnimekoSubjectById(
    String subjectId,
  ) async {
    final cached = _animekoSubjectCache[subjectId];
    if (cached != null) return cached;
    Object? lastError;
    for (final base in animekoBaseUrls) {
      try {
        final detail = await _getJsonUrl(
          '${_trimSlash(base)}/v2/subjects/$subjectId',
          headers: _animekoHeaders,
          requestTimeout: _animekoNodeTimeout,
        );
        if (detail['id'] != null && detail['episodes'] is List) {
          _animekoSubjectCache[subjectId] = detail;
          return detail;
        }
        lastError = 'Animeko 响应格式错误';
      } catch (e) {
        lastError = e;
      }
    }
    throw HttpTransportException(_shortError(lastError));
  }

  Future<String?> _searchBangumiSubjectId(String showTitle) async {
    final queries = <String>[];
    void add(String raw) {
      final q = raw.trim();
      if (q.isNotEmpty && !queries.contains(q)) queries.add(q);
    }

    add(showTitle);
    for (final q in buildQueries(showTitle)) {
      add(q);
    }
    final url =
        '${_trimSlash(bangumiMirrorUrl)}/v0/search/subjects?limit=10&offset=0';
    for (final query in queries.take(2)) {
      final payload = jsonEncode({
        'keyword': query,
        'filter': {
          'type': [2],
        },
      });
      final json = await _getJsonUrl(
        url,
        method: 'POST',
        headers: const {'Content-Type': 'application/json'},
        body: payload,
      );
      final items = json['data'] is List ? json['data'] as List : const [];
      String? bestId;
      var bestScore = 0.0;
      for (final item in items) {
        if (item is! Map) continue;
        final id = item['id'];
        if (id == null) continue;
        final ref = BgmSubjectRef(
          id: id,
          name: item['name'] is String ? item['name'] as String : null,
          nameCn: item['name_cn'] is String ? item['name_cn'] as String : null,
        );
        final score = candidateScore(showTitle, ref);
        if (score > bestScore) {
          bestScore = score;
          bestId = '$id';
        }
      }
      if (bestId != null && bestScore >= 0.3) return bestId;
    }
    return null;
  }

  static List<Map<String, dynamic>> _animekoEpisodes(
    Map<String, dynamic> subject,
  ) {
    final raw = subject['episodes'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  static bool _isAnimekoMain(Map<String, dynamic> ep) =>
      '${ep['type'] ?? ''}'.toUpperCase() == 'MAIN';

  static num _animekoSort(Map<String, dynamic> ep) =>
      _asNum(ep['sort']) ?? _asNum(ep['ep']) ?? 0;

  static Map<String, dynamic>? _matchAnimekoEpisode(
    Map<String, dynamic> subject,
    num? episodeNumber,
    String? episodeName,
  ) {
    final all = _animekoEpisodes(subject);
    if (all.isEmpty) return null;
    final main = all.where(_isAnimekoMain).toList()
      ..sort((a, b) => _animekoSort(a).compareTo(_animekoSort(b)));
    final pool = main.isNotEmpty ? main : all;
    if (episodeNumber != null) {
      final want = episodeNumber.toDouble();
      for (final ep in pool) {
        final sort = _asNum(ep['sort']);
        if (sort != null && (sort - want).abs() < 0.001) return ep;
      }
      for (final ep in pool) {
        final numValue = _asNum(ep['ep']);
        if (numValue != null && (numValue - want).abs() < 0.001) return ep;
      }
    }
    final name = episodeName?.trim() ?? '';
    if (name.isNotEmpty) {
      Map<String, dynamic>? best;
      var bestScore = 0.0;
      for (final ep in pool) {
        for (final key in const ['nameCn', 'name']) {
          final text = ep[key];
          if (text is! String || text.trim().isEmpty) continue;
          final score = similarity(name, text);
          if (score > bestScore) {
            bestScore = score;
            best = ep;
          }
        }
      }
      if (best != null && bestScore >= 0.6) return best;
    }
    if (pool.length == 1) return pool.first;
    return null;
  }

  static int? _animekoRelativeNumber(
    Map<String, dynamic> subject,
    Map<String, dynamic> target,
  ) {
    final epNo = _asNum(target['ep']);
    if (epNo != null &&
        epNo > 0 &&
        (epNo - epNo.roundToDouble()).abs() < 0.001) {
      return epNo.round();
    }
    final all = _animekoEpisodes(subject);
    final main = all.where(_isAnimekoMain).toList()
      ..sort((a, b) => _animekoSort(a).compareTo(_animekoSort(b)));
    final pool = main.isNotEmpty ? main : all;
    final targetId = target['episodeId'];
    for (var i = 0; i < pool.length; i++) {
      if (targetId != null && '${pool[i]['episodeId']}' == '$targetId') {
        return i + 1;
      }
      if (identical(pool[i], target)) return i + 1;
    }
    return null;
  }

  static String? _animekoSubjectTitle(Map<String, dynamic> subject) {
    final cn = subject['nameCn'] is String
        ? (subject['nameCn'] as String).trim()
        : '';
    if (cn.isNotEmpty) return cn;
    final name = subject['name'] is String
        ? (subject['name'] as String).trim()
        : '';
    return name.isNotEmpty ? name : null;
  }

  static String? _animekoEpisodeTitle(Map<String, dynamic> ep) {
    final no = _asNum(ep['ep']) ?? _asNum(ep['sort']);
    final number = no == null
        ? ''
        : (no - no.roundToDouble()).abs() < 0.001
        ? '${no.round()}'
        : '$no';
    final cn = ep['nameCn'] is String ? (ep['nameCn'] as String).trim() : '';
    final name = ep['name'] is String ? (ep['name'] as String).trim() : '';
    final title = cn.isNotEmpty ? cn : name;
    if (number.isNotEmpty && title.isNotEmpty) return '第$number话 $title';
    if (number.isNotEmpty) return '第$number话';
    return title.isEmpty ? null : title;
  }

  static List<DanmakuComment> _parseAnimekoComments(List<dynamic> list) {
    final out = <DanmakuComment>[];
    for (final item in list) {
      if (item is! Map) continue;
      final info = item['danmakuInfo'];
      if (info is! Map) continue;
      final playTime = _asNum(info['playTime']);
      final text = info['text'] is String
          ? (info['text'] as String).trim()
          : '';
      if (playTime == null || playTime < 0 || text.isEmpty) continue;
      final location = '${info['location'] ?? ''}'.toUpperCase();
      final mode = switch (location) {
        'TOP' => 5,
        'BOTTOM' => 4,
        _ => 1,
      };
      final rawColor = _asNum(info['color'])?.toInt();
      final color = rawColor == null || rawColor < 0 ? 0xFFFFFF : rawColor;
      out.add(
        DanmakuComment(
          time: playTime / 1000.0,
          mode: mode,
          color: color,
          text: text,
        ),
      );
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }

  Future<DanmakuFetchResult> _fetchFromAnimeko({
    required String showTitle,
    num? episodeNumber,
    String? episodeName,
    Object? bgmId,
  }) async {
    final subject = await _loadAnimekoSubject(
      showTitle: showTitle,
      bgmId: bgmId,
    );
    if (subject == null) {
      return const DanmakuFetchResult(ok: true, message: 'Animeko 未找到匹配的番剧');
    }
    final animeTitle = _animekoSubjectTitle(subject) ?? showTitle;
    final ep = _matchAnimekoEpisode(subject, episodeNumber, episodeName);
    if (ep == null) {
      return DanmakuFetchResult(
        ok: true,
        animeTitle: animeTitle,
        message: '未找到对应剧集',
      );
    }
    final episodeTitle = _animekoEpisodeTitle(ep);
    final episodeId = ep['episodeId'];
    if (episodeId == null) {
      return DanmakuFetchResult(
        ok: true,
        animeTitle: animeTitle,
        episodeTitle: episodeTitle,
        message: '未找到对应剧集',
      );
    }
    Object? lastError;
    for (final base in animekoBaseUrls) {
      try {
        final json = await _getJsonUrl(
          '${_trimSlash(base)}/v1/danmaku/$episodeId',
          headers: _animekoHeaders,
          requestTimeout: _animekoNodeTimeout,
        );
        final list = json['danmakuList'];
        if (list is! List) {
          lastError = 'Animeko 响应格式错误';
          continue;
        }
        final comments = _parseAnimekoComments(list);
        return DanmakuFetchResult(
          ok: true,
          comments: comments,
          animeTitle: animeTitle,
          episodeTitle: episodeTitle,
          message: comments.isEmpty ? '该集暂无弹幕' : null,
        );
      } catch (e) {
        lastError = e;
      }
    }
    throw HttpTransportException(_shortError(lastError));
  }

  Future<Map<String, dynamic>> _getJson(String path) =>
      _getJsonUrl('$baseUrl$path');

  String _nipaLoginError(Map<String, dynamic> json) {
    final message = json['errorMessage'];
    if (message is String && message.trim().isNotEmpty) return message.trim();
    return '弹弹play 登录失败';
  }

  Future<String> _nipaLogin(
    String base,
    String account,
    String password,
  ) async {
    final uri = Uri.tryParse(base);
    if (uri == null || uri.scheme.toLowerCase() != 'https') {
      // 账号密码不能经明文 HTTP 发送。
      throw HttpTransportException('NipaPlay 中转地址必须使用 HTTPS');
    }
    final json = await _getJsonUrl(
      '$base/api/v2/login',
      method: 'POST',
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'userName': account, 'password': password}),
    );
    final token = json['token'];
    if (token is String && token.isNotEmpty) return token;
    // 账号或密码错误时网关返回 HTTP 200 + success:false。
    throw HttpTransportException(_nipaLoginError(json));
  }

  Future<String> _nipaTokenFor(String base) async {
    final cached = _nipaToken;
    if (cached != null && _nipaTokenGateway == base) return cached;
    final token = await _nipaLogin(base, dandanAccount.trim(), dandanPassword);
    _nipaToken = token;
    _nipaTokenGateway = base;
    return token;
  }

  /// 校验弹弹play账号能否通过 NipaPlay 中转登录（设置页「测试登录」用）。
  Future<void> verifyDandanLogin({
    required String account,
    required String password,
  }) async {
    final acc = account.trim();
    final pwd = password.trim();
    if (acc.isEmpty || pwd.isEmpty) {
      throw HttpTransportException('请先填写弹弹play账号和密码');
    }
    Object? lastError;
    for (final rawBase in nipaplayBaseUrls) {
      final base = _trimSlash(rawBase);
      if (base.isEmpty) continue;
      try {
        await _nipaLogin(base, acc, pwd);
        // 测试登录只校验凭据，不把草稿账号的令牌写进播放服务的会话缓存。
        return;
      } catch (e) {
        lastError = e;
      }
    }
    throw HttpTransportException(_shortError(lastError ?? '弹弹play 登录失败'));
  }

  Future<HttpResponse> _sendNipaAuthorized(
    String url,
    String token, {
    bool followRedirects = false,
  }) async {
    Object? lastError;
    final trimmedProxy = proxy.trim();
    final proxies = <String?>[null, if (trimmedProxy.isNotEmpty) trimmedProxy];
    for (final via in proxies) {
      try {
        return await transport.send(
          HttpRequestSpec(
            method: 'GET',
            url: url,
            headers: {
              'Accept': 'application/json',
              'User-Agent': 'AnimeLibrary/2.0',
              'Authorization': 'Bearer $token',
            },
            proxy: via,
            timeout: timeout,
            followRedirects: followRedirects,
          ),
        );
      } catch (e) {
        lastError = e;
      }
    }
    throw HttpTransportException(_shortError(lastError));
  }

  Future<Map<String, dynamic>> _getNipaJson(String path) async {
    final cacheable =
        path.startsWith('/api/v2/search/anime') ||
        path.startsWith('/api/v2/bangumi/');
    if (cacheable) {
      final cached = _nipaJsonCache[path];
      if (cached != null) return Map<String, dynamic>.from(cached);
    }
    Object? lastError;
    for (final rawBase in nipaplayBaseUrls) {
      final base = _trimSlash(rawBase);
      if (base.isEmpty) continue;
      try {
        var token = await _nipaTokenFor(base);
        var res = await _sendNipaAuthorized('$base$path', token);
        if (res.status == 401) {
          // 缓存令牌过期：清掉后重新登录重试一次。
          if (_nipaTokenGateway == base) {
            _nipaToken = null;
            _nipaTokenGateway = null;
          }
          token = await _nipaTokenFor(base);
          res = await _sendNipaAuthorized('$base$path', token);
        }
        if (res.status >= 300 && res.status < 400) {
          // 只有弹幕接口会 302 到弹弹play原生签名地址；其它接口重定向按失败处理。
          if (!path.startsWith('/api/v2/comment/')) {
            lastError = 'HTTP ${res.status}';
            continue;
          }
          final location = res.headers['location']?.trim() ?? '';
          if (location.isEmpty) {
            lastError = 'HTTP ${res.status}';
            continue;
          }
          final resolved = Uri.parse('$base/').resolve(location).toString();
          try {
            if (resolved.startsWith('$base/')) {
              res = await _sendNipaAuthorized(resolved, token);
            } else {
              res = await _requestRaw(
                resolved,
                headers: const {'Accept': 'application/json'},
                requestTimeout: _nipaNativeTimeout,
              );
            }
          } catch (e) {
            lastError = e;
            continue;
          }
        }
        if (res.status < 200 || res.status >= 300) {
          lastError = 'HTTP ${res.status}';
          continue;
        }
        try {
          final decoded = jsonDecode(
            utf8.decode(res.bytes, allowMalformed: true),
          );
          if (decoded is Map) {
            final map = Map<String, dynamic>.from(decoded);
            if (cacheable) {
              if (_nipaJsonCache.length >= 64) {
                _nipaJsonCache.remove(_nipaJsonCache.keys.first);
              }
              _nipaJsonCache[path] = Map<String, dynamic>.from(map);
            }
            return map;
          }
        } catch (_) {
          // 落到统一格式错误。
        }
        lastError = '响应格式错误';
      } catch (e) {
        lastError = e;
      }
    }
    throw HttpTransportException(_shortError(lastError ?? '弹弹play 服务不可用'));
  }

  Future<HttpResponse> _requestRaw(
    String url, {
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
    Duration? requestTimeout,
  }) async {
    Object? lastError;
    final trimmedProxy = proxy.trim();
    final proxies = <String?>[null, if (trimmedProxy.isNotEmpty) trimmedProxy];
    for (final via in proxies) {
      try {
        final res = await transport.send(
          HttpRequestSpec(
            method: method,
            url: url,
            headers: {
              'Accept': 'application/json',
              'User-Agent': 'AnimeLibrary/2.0',
              ...headers,
            },
            body: body,
            proxy: via,
            timeout: requestTimeout ?? timeout,
          ),
        );
        if (res.status < 200 || res.status >= 300) {
          lastError = 'HTTP ${res.status}';
          continue;
        }
        return res;
      } catch (e) {
        lastError = e;
      }
    }
    throw HttpTransportException(_shortError(lastError));
  }

  Future<String> _getTextUrl(
    String url, {
    Map<String, String> headers = const {},
    Duration? requestTimeout,
  }) async {
    final res = await _requestRaw(
      url,
      headers: headers,
      requestTimeout: requestTimeout,
    );
    return utf8.decode(res.bytes, allowMalformed: true);
  }

  Future<Map<String, dynamic>> _getJsonUrl(
    String url, {
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
    Duration? requestTimeout,
  }) async {
    final res = await _requestRaw(
      url,
      method: method,
      headers: headers,
      body: body,
      requestTimeout: requestTimeout,
    );
    try {
      final decoded = jsonDecode(utf8.decode(res.bytes, allowMalformed: true));
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // 落到统一格式错误。
    }
    throw HttpTransportException('响应格式错误');
  }

  String _cacheFileFor(String title, num? episodeNumber, String? episodeName) {
    final key =
        '${title.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim()}|'
        '${episodeNumber ?? ''}|${episodeName ?? ''}';
    return p.join(cacheDir, '${sha1Hex(key)}.json');
  }

  _DanmakuCache? _readCache(String file) {
    try {
      final decoded = jsonDecode(File(file).readAsStringSync());
      if (decoded is! Map) return null;
      final fetchedAt = decoded['fetchedAt'];
      final commentsRaw = decoded['comments'];
      if (fetchedAt is! num || commentsRaw is! List) return null;
      final comments = <DanmakuComment>[];
      for (final raw in commentsRaw) {
        final c = DanmakuComment.tryParse(raw);
        if (c != null) comments.add(c);
      }
      // 空结果不缓存：避免搜索异常/源站无数据时把「暂无弹幕」锁定整个 TTL，
      // 同时兼容忽略旧版本写入的空缓存。
      if (comments.isEmpty) return null;
      comments.sort((a, b) => a.time.compareTo(b.time));
      return _DanmakuCache(
        fetchedAt: fetchedAt.toInt(),
        animeTitle: decoded['animeTitle'] is String
            ? decoded['animeTitle'] as String
            : null,
        episodeTitle: decoded['episodeTitle'] is String
            ? decoded['episodeTitle'] as String
            : null,
        source: decoded['source'] is String
            ? decoded['source'] as String
            : null,
        comments: comments,
      );
    } catch (_) {
      return null;
    }
  }

  void _writeCache(String file, DanmakuFetchResult result) {
    try {
      Directory(cacheDir).createSync(recursive: true);
      writeJsonFile(file, {
        'fetchedAt': _nowMs(),
        'animeTitle': result.animeTitle,
        'episodeTitle': result.episodeTitle,
        'source': result.source,
        'comments': [for (final c in result.comments) c.toJson()],
      });
    } catch (_) {
      // 缓存写入失败不影响播放。
    }
  }

  static String _shortError(Object? error) {
    var s = '$error';
    if (s.startsWith('Exception: ')) s = s.substring(11);
    if (s.length > 80) s = '${s.substring(0, 80)}…';
    return s;
  }
}

class _DanmakuCache {
  const _DanmakuCache({
    required this.fetchedAt,
    required this.comments,
    this.animeTitle,
    this.episodeTitle,
    this.source,
  });

  final int fetchedAt;
  final List<DanmakuComment> comments;
  final String? animeTitle;
  final String? episodeTitle;
  final String? source;
}

class _FiveDmCandidate {
  const _FiveDmCandidate({required this.id, required this.title});

  final String id;
  final String title;
}

class _FiveDmEpisode {
  const _FiveDmEpisode({required this.link, required this.title});

  final int link;
  final String title;
}

class _FiveDmDetail {
  const _FiveDmDetail({
    required this.id,
    required this.line,
    required this.restUrl,
    required this.episodes,
  });

  final String id;
  final int line;
  final String? restUrl;
  final List<_FiveDmEpisode> episodes;

  String? titleFor(int link) {
    for (final ep in episodes) {
      if (ep.link == link) return ep.title;
    }
    return null;
  }
}
