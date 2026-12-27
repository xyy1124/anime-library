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
      final color = raw['color'] is num ? (raw['color'] as num).toInt() : 0xFFFFFF;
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
  });

  final bool ok;
  final List<DanmakuComment> comments;
  final String? animeTitle;
  final String? episodeTitle;
  final bool fromCache;
  final String? message;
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

/// 弹弹play 兼容接口客户端（经 `danmaku-api.152468.xyz` 代理）。
/// 流程：番名搜索 → 剧集匹配 → 拉取弹幕；结果缓存到 `data/danmaku/`，异常静默降级。
class DanmakuService {
  DanmakuService({
    required this.transport,
    required this.cacheDir,
    this.baseUrl = kDefaultDanmakuBaseUrl,
    this.proxy = '',
    this.timeout = const Duration(seconds: 12),
    int Function()? nowMs,
    this.cacheTtl = const Duration(days: 7),
  }) : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const String kDefaultDanmakuBaseUrl = 'https://danmaku-api.152468.xyz';

  final HttpTransport transport;
  final String cacheDir;
  final String baseUrl;
  final String proxy;
  final Duration timeout;
  final Duration cacheTtl;
  final int Function() _nowMs;

  Future<DanmakuFetchResult> fetch({
    required String showTitle,
    num? episodeNumber,
    String? episodeName,
  }) async {
    final title = showTitle.trim();
    if (title.isEmpty) {
      return const DanmakuFetchResult(ok: false, message: '缺少番名');
    }
    final cacheFile = _cacheFileFor(title, episodeNumber, episodeName);
    final cached = _readCache(cacheFile);
    if (cached != null && _nowMs() - cached.fetchedAt <= cacheTtl.inMilliseconds) {
      return DanmakuFetchResult(
        ok: true,
        comments: cached.comments,
        animeTitle: cached.animeTitle,
        episodeTitle: cached.episodeTitle,
        fromCache: true,
        message: cached.comments.isEmpty ? '该集暂无弹幕' : null,
      );
    }
    try {
      final result = await _fetchNetwork(
        showTitle: title,
        episodeNumber: episodeNumber,
        episodeName: episodeName,
      );
      if (result.ok) _writeCache(cacheFile, result);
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
        );
      }
      return DanmakuFetchResult(ok: false, message: _shortError(e));
    }
  }

  Future<DanmakuFetchResult> _fetchNetwork({
    required String showTitle,
    num? episodeNumber,
    String? episodeName,
  }) async {
    final search = await _getJson(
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
      candidates.add(BgmSubjectRef(id: key, name: animeTitle, nameCn: animeTitle));
      rawById[key] = raw;
    }
    if (candidates.isEmpty) {
      return const DanmakuFetchResult(ok: true, message: '未找到匹配的番剧');
    }
    final picked = pickBest(showTitle, candidates);
    if (picked.pick == null || picked.score < 0.3) {
      return const DanmakuFetchResult(ok: true, message: '未找到足够相似的番剧');
    }
    final anime = rawById['${picked.pick!.id}'];
    if (anime == null) {
      return const DanmakuFetchResult(ok: true, message: '未找到匹配的番剧');
    }
    final animeTitle = anime['animeTitle'] is String
        ? anime['animeTitle'] as String
        : showTitle;
    final bangumiId = anime['bangumiId'];
    if (bangumiId == null) {
      return DanmakuFetchResult(
        ok: true,
        animeTitle: animeTitle,
        message: '该条目缺少剧集信息',
      );
    }
    final detail = await _getJson('/api/v2/bangumi/$bangumiId');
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
      return DanmakuFetchResult(
        ok: true,
        animeTitle: animeTitle,
        message: '未找到对应剧集',
      );
    }
    final episodeId = ep['episodeId'];
    final episodeTitle = ep['episodeTitle'] is String
        ? ep['episodeTitle'] as String
        : null;
    if (episodeId == null) {
      return DanmakuFetchResult(
        ok: true,
        animeTitle: animeTitle,
        episodeTitle: episodeTitle,
        message: '未找到对应剧集',
      );
    }
    final commentJson = await _getJson(
      '/api/v2/comment/$episodeId?withRelated=true&chConvert=1',
    );
    final comments = _parseComments(commentJson);
    return DanmakuFetchResult(
      ok: true,
      comments: comments,
      animeTitle: animeTitle,
      episodeTitle: episodeTitle,
      message: comments.isEmpty ? '该集暂无弹幕' : null,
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

  Future<Map<String, dynamic>> _getJson(String path) async {
    final url = '$baseUrl$path';
    Object? lastError;
    final proxies = <String?>[
      null,
      if (proxy.trim().isNotEmpty) proxy.trim(),
    ];
    for (final via in proxies) {
      try {
        final res = await transport.send(
          HttpRequestSpec(
            method: 'GET',
            url: url,
            headers: const {
              'Accept': 'application/json',
              'User-Agent': 'AnimeLibrary/2.0',
            },
            proxy: via,
            timeout: timeout,
          ),
        );
        if (res.status < 200 || res.status >= 300) {
          lastError = 'HTTP ${res.status}';
          continue;
        }
        final decoded = jsonDecode(utf8.decode(res.bytes, allowMalformed: true));
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
        lastError = '响应格式错误';
      } catch (e) {
        lastError = e;
      }
    }
    throw HttpTransportException(_shortError(lastError));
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
      comments.sort((a, b) => a.time.compareTo(b.time));
      return _DanmakuCache(
        fetchedAt: fetchedAt.toInt(),
        animeTitle: decoded['animeTitle'] is String
            ? decoded['animeTitle'] as String
            : null,
        episodeTitle: decoded['episodeTitle'] is String
            ? decoded['episodeTitle'] as String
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
  });

  final int fetchedAt;
  final List<DanmakuComment> comments;
  final String? animeTitle;
  final String? episodeTitle;
}
