import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../json_store.dart';
import '../library/library_store.dart';
import '../matching/title_match.dart';
import '../models.dart';
import '../network/bangumi_network.dart';
import '../network/http_transport.dart';
import '../progress/progress.dart' show jsToNumber;
import '../text/collation.dart';
import '../text/js.dart';
import 'episode_titles.dart';

double _max(double a, double b) => a > b ? a : b;
double _min(double a, double b) => a < b ? a : b;

num _round2(num v) => jsNumber((v * 100).roundToDouble() / 100);

/// JS 的 `a || b || c || fallback`（按真值取第一个）。
Object? _or(List<Object?> values) {
  for (var i = 0; i + 1 < values.length; i++) {
    if (jtruthy(values[i])) return values[i];
  }
  return values.isEmpty ? null : values.last;
}

String _orStr(List<Object?> values, [String fallback = '']) {
  final v = _or([...values, fallback]);
  return jtruthy(v) ? jsString(v) : fallback;
}

String _namesOf(Map<String, dynamic> x) =>
    '${jtruthy(x['name_cn']) ? jsString(x['name_cn']) : ''} '
    '${jtruthy(x['name']) ? jsString(x['name']) : ''}';

String _platformOf(Map<String, dynamic> x) => jstr(x['platform']);

final RegExp _theatricalRe = RegExp(
  r'剧场版|劇場版|电影|映画',
  caseSensitive: false,
);
final RegExp _ovaNameRe = RegExp(
  r'OVA|OAD|特别篇|特別篇|SP|特典|番外|总集|総集|短篇|迷你|寸剧|寸劇|短剧|Ura-On|うらおん|饭动画|飯アニメ|Picture Drama',
  caseSensitive: false,
);
final RegExp _specialNameRe = RegExp(
  r'角色歌|主题歌|片头|片尾|原声|广播剧|特典|初吻',
  caseSensitive: false,
);

bool _isMovie(Map<String, dynamic> x) =>
    _platformOf(x) == '剧场版' || _theatricalRe.hasMatch(_namesOf(x));

bool _isOva(Map<String, dynamic> x) =>
    RegExp(r'^(OVA|OAD)$', caseSensitive: false).hasMatch(_platformOf(x)) ||
    _ovaNameRe.hasMatch(_namesOf(x));

bool _isSpecial(Map<String, dynamic> x) =>
    _isMovie(x) || _isOva(x) || _specialNameRe.hasMatch(_namesOf(x));

String? _imgOf(Map? x) {
  if (x == null) return null;
  final images = x['images'];
  if (images is! Map) return null;
  final v = _or([images['large'], images['common'], images['medium'], null]);
  return (v is String && v.isNotEmpty) ? v : null;
}

String? _imgSmallOf(Map? x) {
  if (x == null) return null;
  final images = x['images'];
  if (images is! Map) return null;
  final v = _or([images['common'], images['medium'], images['small'], null]);
  return (v is String && v.isNotEmpty) ? v : null;
}

Object? _ratingScoreOf(Map? x) {
  final rating = x?['rating'];
  if (rating is Map && jtruthy(rating['score'])) return rating['score'];
  return null;
}

({Map<String, dynamic>? pick, double score}) _pickBestMap(
  String title,
  List<Map<String, dynamic>> list,
) {
  final refs = [for (final m in list) BgmSubjectRef.fromJson(m)];
  final r = pickBest(title, refs);
  final idx = r.pick == null ? -1 : refs.indexOf(r.pick!);
  return (pick: idx >= 0 ? list[idx] : null, score: r.score);
}

({Map<String, dynamic>? x, double score}) _moviePickBestMap(
  String? query,
  List<Map<String, dynamic>> list,
) {
  final refs = [for (final m in list) BgmSubjectRef.fromJson(m)];
  final r = moviePickBest(query, refs);
  final idx = r?.x == null ? -1 : refs.indexOf(r!.x!);
  return (x: idx >= 0 ? list[idx] : null, score: r?.score ?? 0);
}

List<String> _anilistTitleNames(
  Map<String, dynamic> m, [
  List<String> order = const ['romaji', 'native', 'english'],
]) {
  final title = m['title'];
  if (title is! Map) return const [];
  return [
    for (final k in order)
      if (jtruthy(title[k])) jsString(title[k]),
  ];
}

/// 季号识别（`第N季` / `S1` / `Season 1`）。对应 server.js `seasonNumber`。
int seasonNumber(String? text) {
  final s = text ?? '';
  var m = RegExp(r'第\s*([一二三四五六七八九十\d]+)\s*季').firstMatch(s);
  if (m != null) {
    final v = m.group(1)!;
    final cn = _cnSeason[v];
    if (cn != null && cn != 0) return cn;
    final n = jsToNumber(v);
    return n.isFinite && n != 0 ? n.toInt() : 0;
  }
  m = RegExp(r'[Ss](\d{1,2})(?![0-9])|Season\s*(\d{1,2})', caseSensitive: false)
      .firstMatch(s);
  if (m != null) {
    final part = jtruthy(m.group(1)) ? m.group(1)! : (m.group(2) ?? '');
    final n = jsToNumber(part);
    return n.isFinite && n != 0 ? n.toInt() : 0;
  }
  return 0;
}

const Map<String, int> _cnSeason = {
  '一': 1,
  '二': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
  '十': 10,
};

List<String> _dedupeStrings(Iterable<String> values) {
  final out = <String>[];
  for (final v in values) {
    if (v.isNotEmpty && !out.contains(v)) out.add(v);
  }
  return out;
}

final RegExp _titleBracketRe = RegExp(r'[\[【〔][^\]】〕]*[\]】〕]');
final RegExp _titleParenRe = RegExp(r'[（(][^）)]*[）)]');
final RegExp _titleQuoteRe = RegExp(r'[《》「」『』]');
final RegExp _splitSeasonOnlyRe = RegExp(
  r'^(?:第\s*[一二三四五六七八九十\d]+\s*[季部]|[Ss]eason\s*\d{1,2}|[Ss]\d{1,2})$',
  caseSensitive: false,
);
final RegExp _splitTitleTailRe = RegExp(
  r'[\s_\-:：·]*(?:第\s*[一二三四五六七八九十\d]+\s*[季部]|[Ss]eason\s*\d{1,2}|[Ss]\d{1,2}|OVA\s*/\s*SP|OVA|OAD|SP|特别篇|特典)\s*$',
  caseSensitive: false,
);

String _cleanSearchTitle(String raw) => raw
    .replaceAll(_titleBracketRe, ' ')
    .replaceAll(_titleParenRe, ' ')
    .replaceAll(_titleQuoteRe, ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// 拆分/合集中文标题提取可搜索主标题：去掉方括号噪声与尾部 `S1`/`OVA` 等后缀。
String _splitBaseTitle(String raw) {
  var t = _cleanSearchTitle(raw);
  var prev = '';
  while (t != prev) {
    prev = t;
    t = t.replaceFirst(_splitTitleTailRe, '').trim();
  }
  return t.replaceAll(RegExp(r'\s+'), ' ').trim();
}

int _splitWantSeason(Show show) {
  final idx = show.seasonIndex ?? 0;
  if (idx > 0) return idx;
  for (final raw in [
    show.orderLabel,
    show.seasonLabel,
    show.subTitle,
    show.title,
  ]) {
    final s = jstr(raw).trim();
    if (s.isEmpty) continue;
    if (_splitSeasonOnlyRe.hasMatch(s)) {
      final n = seasonOf(s) ?? seasonNumber(s);
      if (n > 0) return n;
    }
  }
  final n = seasonOf(show.title);
  return (n != null && n > 0) ? n : 0;
}

int _splitCandidateSeason(List<String> names) {
  for (final n in names) {
    final sn = seasonNumber(n);
    if (sn > 0) return sn;
    final m = RegExp(r'第\s*([一二三四五六七八九十\d]+)\s*期').firstMatch(n);
    if (m != null) {
      final v = m.group(1)!;
      final cn = _cnSeason[v];
      if (cn != null && cn != 0) return cn;
      final num = jsToNumber(v);
      if (num.isFinite && num != 0) return num.toInt();
    }
  }
  return 0;
}

/// Bangumi 元数据匹配（搜索/详情/封面/AniList/弹弹play/季关系解析）。
///
/// 对应 server.js `fetchFromBangumi / fetchFromDanmaku / fetchMetaForShow /
/// fetchFromAniList / matchSplitViaBangumi / fetchSubjectDetail / fetchRelations /
/// resolveSeriesByRelations / fixBaseSeasonShows / matchSplitShows / fetchAllCovers`。
class BangumiMatchService {
  BangumiMatchService({
    required this.net,
    required this.store,
    this.log,
    Future<void> Function(Duration)? delay,
    int Function()? clock,
    Map<String, String>? environment,
  }) : _delay = delay ?? Future<void>.delayed,
       _clock = clock ?? _defaultClock,
       _env = environment ?? Platform.environment;

  final BangumiNetwork net;
  final LibraryStore store;
  final void Function(String message)? log;
  final Future<void> Function(Duration) _delay;
  final int Function() _clock;
  final Map<String, String> _env;

  /// 拆分/关联匹配末尾的 AI 兜底钩子（由 AI 层注入，避免循环依赖）。
  Future<Map<String, dynamic>> Function(
    LibraryData? lib,
    Map<String, dynamic> meta,
    String filter,
    int limit,
  )?
  aiResolveHook;
  bool Function()? aiEnabledHook;

  /// 文库变化通知（对应旧版 SSE `library` 广播）。
  void Function(Map<String, dynamic> payload)? onLibraryChanged;

  final Map<String, Map<String, dynamic>> _subjectDetailCache = {};
  final Map<String, List<Map<String, dynamic>>> _relationCache = {};
  final Map<String, List<Map<String, dynamic>>> _subjectEpisodesCache = {};
  bool _coverRunning = false;
  bool _coverRerun = false;
  bool _splitMatchRunning = false;
  bool _episodeBackfillRunning = false;

  bool get coverRunning => _coverRunning;
  bool get splitMatchRunning => _splitMatchRunning;
  bool get episodeBackfillRunning => _episodeBackfillRunning;

  static int _defaultClock() => DateTime.now().millisecondsSinceEpoch;

  void _log(String m) => log?.call(m);
  double get _matchAuto => net.config.matchAuto;
  double get _matchConfirm => net.config.matchConfirm;

  void _writeMeta(Map<String, dynamic> meta) => store.writeMeta(meta);

  /// 拉取 Bangumi 条目剧集列表（带会话缓存与翻页）；失败返回 null。
  Future<List<Map<String, dynamic>>?> fetchSubjectEpisodes(Object? rawId) =>
      fetchBangumiEpisodes(net, rawId, cache: _subjectEpisodesCache);

  Future<List<Map<String, dynamic>>?> _episodesForShow(
    Show show,
    Object? bgmId,
  ) async {
    if (show.episodes.isEmpty) return null;
    return fetchSubjectEpisodes(bgmId);
  }

  /// 智能匹配 + 下载封面，写入 meta。对应 server.js `fetchFromBangumi`。
  Future<bool> fetchFromBangumi(
    Show show,
    Map<String, dynamic> meta, {
    String? searchTitle,
    double? minScore,
  }) async {
    store.trackMeta(meta);
    final titleForQuery = (searchTitle != null && searchTitle.isNotEmpty)
        ? searchTitle
        : show.title;
    final trimmedTitle = titleForQuery.trim();
    final cleanedTitle = _cleanSearchTitle(titleForQuery);
    final queries = _dedupeStrings(<String>[
      if (cleanedTitle.isNotEmpty && cleanedTitle != trimmedTitle) cleanedTitle,
      ...buildQueries(titleForQuery),
      if (cleanedTitle.isNotEmpty && cleanedTitle != trimmedTitle)
        ...buildQueries(cleanedTitle),
    ]);
    ({Map<String, dynamic> pick, double score, String query})? result;
    for (final q in queries.take(4)) {
      final list = await net.bgmSearch(q);
      if (list.isEmpty) continue;
      final hit = _pickBestMap(show.title, list);
      if (hit.pick != null &&
          (result == null || hit.score > result.score)) {
        result = (pick: hit.pick!, score: hit.score, query: q);
      }
      if (result != null && result.score >= _matchAuto) break;
    }
    if (result == null) return false;
    final pick = result.pick;
    final score = result.score;
    final threshold = (minScore != null && minScore != 0)
        ? minScore
        : _matchConfirm;
    if (score < threshold) return false;
    // 拉详情（v0 接口）：拿准确的 date 和 tags
    final detailRaw = await net.bgmRequest(
      'GET',
      '/v0/subjects/${jsString(pick['id'])}',
    );
    final detail = detailRaw is Map ? Map<String, dynamic>.from(detailRaw) : null;
    final img = _imgOf(pick);
    final mk = show.id;
    final cover = await net.downloadCover(mk, img);
    final eps = await _episodesForShow(show, pick['id']);
    meta[mk] = <String, dynamic>{
      'source': 'bangumi',
      'bgmId': pick['id'],
      'title': _orStr([pick['name_cn'], pick['name']]),
      'nameJp': pick['name'],
      'cover': cover,
      'rating': _ratingScoreOf(pick),
      'date': _or([detail?['date'], pick['air_date'], null]),
      'tags': detail != null && detail['tags'] is List
          ? (detail['tags'] as List)
                .take(15)
                .map((t) => t is Map ? t['name'] : null)
                .toList()
          : <dynamic>[],
      'url': 'https://bgm.tv/subject/${pick['id']}',
      'matchScore': _round2(score),
      'matchQuery': result.query,
      'needConfirm': score < _matchAuto,
      'episodes': ?eps,
    };
    _writeMeta(meta);
    _log(
      'Bangumi：${show.title} → ${meta[mk]['title']}'
      '（相似 ${score.toStringAsFixed(2)}${score < _matchAuto ? '，待确认' : ''}）'
      '${cover != null ? ' ✓' : ''}',
    );
    return true;
  }

  /// 弹弹play 兜底。对应 server.js `fetchFromDanmaku`。
  ///
  /// [markNoResult] 为 false 时（Bangumi 主机暂时不可用）不缓存 `noresult`，
  /// 避免一次网络抖动让条目以后每次扫描都被永久跳过。
  Future<void> fetchFromDanmaku(
    Show show,
    Map<String, dynamic> meta, {
    bool markNoResult = true,
  }) async {
    store.trackMeta(meta);
    final url =
        '${net.config.danmakuApi}/api/v2/search/anime?keyword='
        '${Uri.encodeComponent(show.title)}';
    Object? j;
    try {
      final resp = await net.transport.send(
        HttpRequestSpec(
          method: 'GET',
          url: url,
          headers: {'User-Agent': net.config.danmakuUserAgent},
          timeout: const Duration(seconds: 30),
        ),
      );
      j = jsonDecode(utf8.decode(resp.bytes, allowMalformed: true));
    } catch (_) {
      return;
    }
    final list = (j is Map && j['animes'] is List) ? j['animes'] as List : const [];
    final mk = show.id;
    if (list.isEmpty) {
      if (!markNoResult) return;
      final prev = meta[mk] is Map
          ? Map<String, dynamic>.from(meta[mk] as Map)
          : <String, dynamic>{};
      meta[mk] = {...prev, 'tried': show.title, 'noresult': true};
      _writeMeta(meta);
      return;
    }
    final subjects = <Map<String, dynamic>>[];
    for (final raw in list) {
      if (raw is! Map) continue;
      final a = raw;
      subjects.add(<String, dynamic>{
        'id': a['animeId'],
        'name': a['animeTitle'],
        'images': {'large': a['imageUrl']},
        'rating': {'score': a['rating']},
      });
    }
    final hit = _pickBestMap(show.title, subjects);
    final pick = hit.pick;
    if (pick == null) return;
    String? cover;
    final imageUrl = pick['images'] is Map ? (pick['images'] as Map)['large'] : null;
    if (imageUrl is String && imageUrl.isNotEmpty) {
      try {
        final ir = await net.transport.send(
          HttpRequestSpec(
            method: 'GET',
            url: imageUrl,
            headers: {'User-Agent': net.config.danmakuUserAgent},
            timeout: const Duration(seconds: 30),
          ),
        );
        if (ir.status >= 200 && ir.status < 300) {
          cover = '${sha1Hex('${show.id}$imageUrl').substring(0, 16)}.jpg';
          Directory(net.coversDir).createSync(recursive: true);
          File(p.join(net.coversDir, cover)).writeAsBytesSync(ir.bytes);
        }
      } catch (_) {}
    }
    meta[mk] = <String, dynamic>{
      'source': 'dandanplay',
      'bgmId': pick['id'],
      'title': pick['name'],
      'cover': cover,
      'rating': _ratingScoreOf(pick),
      'matchScore': _round2(hit.score),
      'needConfirm': hit.score < _matchAuto,
    };
    _writeMeta(meta);
  }

  /// 抓取单部番剧的元数据（封面存在则跳过）。对应 server.js `fetchMetaForShow`。
  Future<void> fetchMetaForShow(
    Show show,
    Map<String, dynamic> meta, [
    String? searchTitle,
  ]) => _fetchMetaForShow(show, meta, searchTitle, retryNoResult: false);

  Future<void> _fetchMetaForShow(
    Show show,
    Map<String, dynamic> meta,
    String? searchTitle, {
    required bool retryNoResult,
  }) async {
    store.trackMeta(meta);
    final cur = meta[show.id];
    if (cur is Map &&
        jtruthy(cur['cover']) &&
        File(p.join(net.coversDir, jsString(cur['cover']))).existsSync()) {
      // 旧数据升级：已有封面但缺 Bangumi 剧集列表时只补拉剧集标题。
      if (cur['source'] == 'bangumi' &&
          jtruthy(cur['bgmId']) &&
          cur['episodes'] is! List &&
          show.episodes.isNotEmpty) {
        final eps = await fetchSubjectEpisodes(cur['bgmId']);
        if (eps != null) {
          final updated = Map<String, dynamic>.from(cur)..['episodes'] = eps;
          meta[show.id] = updated;
          _writeMeta(meta);
          onLibraryChanged?.call({'at': _clock(), 'meta': 'episodes'});
        }
      }
      return;
    }
    if (cur is Map && jtruthy(cur['noresult']) && !retryNoResult) return;
    try {
      final bgmHost = await net.detectBgmHost();
      if (bgmHost != null) {
        if (await fetchFromBangumi(show, meta, searchTitle: searchTitle)) {
          return;
        }
      }
      await fetchFromDanmaku(show, meta, markNoResult: bgmHost != null);
    } catch (e) {
      final prev = meta[show.id] is Map
          ? Map<String, dynamic>.from(meta[show.id] as Map)
          : <String, dynamic>{};
      meta[show.id] = {...prev, 'error': _errorMessage(e)};
      _writeMeta(meta);
    }
  }

  /// 给已有 Bangumi 元数据但缺少剧集列表的条目补拉 `/v0/episodes`
  /// （用于升级后自动补全旧文库的集标题；连续失败 3 次提前结束，避免离线时反复请求）。
  Future<int> backfillEpisodeTitles({int limit = 0}) async {
    if (_episodeBackfillRunning) return 0;
    _episodeBackfillRunning = true;
    try {
      final lib = store.loadEnriched();
      if (lib == null) return 0;
      final meta = store.readMeta();
      var updated = 0;
      var consecutiveFailures = 0;
      final seenKeys = <String>{};
      final pending = <String, ({Object? bgmId, List<Map<String, dynamic>> eps})>{};
      void flush() {
        if (pending.isEmpty) return;
        // 重新读取磁盘 meta 再只更新仍然缺 episodes 的条目，避免覆盖并发发生的
        // 修正匹配/AI 匹配等写入。
        final fresh = store.readMeta();
        var applied = false;
        for (final e in pending.entries) {
          final cur = fresh[e.key];
          if (cur is! Map || cur['source'] != 'bangumi') continue;
          if (jsString(cur['bgmId']) != jsString(e.value.bgmId)) continue;
          if (cur['episodes'] is List) continue;
          fresh[e.key] = <String, dynamic>{
            ...Map<String, dynamic>.from(cur),
            'episodes': e.value.eps,
          };
          applied = true;
        }
        pending.clear();
        if (!applied) return;
        _writeMeta(fresh);
        onLibraryChanged?.call({'at': _clock(), 'meta': 'episodes'});
      }

      for (final s in lib.shows) {
        if (limit > 0 && updated >= limit) break;
        String? key;
        Map? entry;
        final own = meta[s.id];
        if (own is Map) {
          key = s.id;
          entry = own;
        } else if (jtruthy(s.metaKey) && meta[s.metaKey] is Map) {
          key = s.metaKey!;
          entry = meta[s.metaKey] as Map;
        }
        if (key == null || entry == null) continue;
        if (entry['source'] != 'bangumi' || !jtruthy(entry['bgmId'])) continue;
        if (entry['episodes'] is List) continue;
        if (s.episodes.isEmpty) continue;
        if (!seenKeys.add(key)) continue;
        final eps = await fetchSubjectEpisodes(entry['bgmId']);
        if (eps == null) {
          consecutiveFailures++;
          if (consecutiveFailures >= 3) break;
          continue;
        }
        consecutiveFailures = 0;
        pending[key] = (bgmId: entry['bgmId'], eps: eps);
        updated++;
        if (updated % 5 == 0) flush();
        await _delay(const Duration(milliseconds: 150));
      }
      flush();
      if (updated > 0) _log('Bangumi 剧集标题补全：$updated 部');
      return updated;
    } finally {
      _episodeBackfillRunning = false;
    }
  }

  /// 用 AniList 先认出罗马字标题。对应 server.js `anilistExactMedia`。
  Future<({Map<String, dynamic> media, double score})?> anilistExactMedia(
    String? query,
  ) async {
    final q0 = jstr(query).trim();
    if (q0.isEmpty) return null;
    final variants = <String>[q0];
    final princessRe = RegExp(r'\bprincess\b', caseSensitive: false);
    final princessesRe = RegExp(r'\bprincesses\b', caseSensitive: false);
    if (princessRe.hasMatch(q0)) {
      variants.add(q0.replaceAll(princessRe, 'princesses'));
    }
    if (princessesRe.hasMatch(q0)) {
      variants.add(q0.replaceAll(princessesRe, 'princess'));
    }
    final gekiRe = RegExp(r'^gekijouban\b', caseSensitive: false);
    if (gekiRe.hasMatch(q0)) {
      final rest = q0.replaceFirst(gekiRe, '').trim();
      variants.add('$rest Movie');
      variants.add(rest);
    }
    final durararaRe = RegExp(r'!!\s*[×x]\s*\d', caseSensitive: false);
    final durararaCapRe = RegExp(r'!!\s*[×x]\s*(\d)', caseSensitive: false);
    if (durararaRe.hasMatch(q0)) {
      variants.add(q0.replaceAllMapped(durararaCapRe, (m) => ' ${m.group(1)}'));
    }
    Map<String, dynamic>? best;
    var bestScore = 0.0;
    for (final q in _dedupeStrings(variants)) {
      final list = await net.anilistSearch(q);
      for (final m in list) {
        final names = _anilistTitleNames(m);
        var sc = 0.0;
        final qn = normPlain(q0);
        for (final n in names) {
          final nn = normPlain(n);
          if (normKeepBang(n) == normKeepBang(q0)) {
            sc = _max(sc, 1);
          } else if (qn.length >= 8 && nn.contains(qn)) {
            sc = _max(sc, 0.92);
          } else if (qn.length >= 8 && qn.contains(nn)) {
            sc = _max(sc, 0.88);
          } else {
            sc = _max(sc, similarity(q0, n));
          }
        }
        final fmt = jstr(m['format']).toUpperCase();
        if (fmt == 'TV') {
          sc += 0.03;
        } else if ((fmt == 'SPECIAL' || fmt == 'OVA') &&
            !RegExp(
              r'\b(ova|oad|special|sp)\b',
              caseSensitive: false,
            ).hasMatch(q0)) {
          sc -= 0.08;
        } else if (fmt == 'MOVIE' && !_theatricalRe.hasMatch(q0)) {
          sc -= 0.08;
        }
        if (best == null || sc > bestScore) {
          best = m;
          bestScore = sc;
        }
      }
      if (best != null && bestScore >= 0.95) break;
    }
    return (best != null && bestScore >= 0.82)
        ? (media: best, score: bestScore)
        : null;
  }

  /// AniList 认出原名 → Bangumi 搜索日文名 → 返回 Bangumi 条目。
  /// 对应 server.js `findBangumiByAniList`。
  Future<
    ({
      Map<String, dynamic> pick,
      double score,
      Map<String, dynamic> media,
      String query,
    })?
  >
  findBangumiByAniList(String? query) async {
    final hit = await anilistExactMedia(query);
    if (hit == null) return null;
    final m = hit.media;
    final titles = _anilistTitleNames(m, const ['native', 'romaji', 'english']);
    for (final t in titles) {
      final queries = _dedupeStrings(<String>[
        t,
        t.replaceFirst(RegExp(r'[!！?？]+$'), '').trim(),
        t
            .replaceAll(RegExp(r'[（(][^)）]*[)）]'), ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim(),
        t
            .replaceAll(RegExp(r'[☆★・•·]'), ' ')
            .replaceAll(RegExp(r'[～~]'), ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim(),
        t
            .replaceAll(RegExp(r'[☆★・•·]'), ' ')
            .replaceAll(RegExp(r'[～~]'), ' ')
            .replaceAll(RegExp(r'[!！?？]+'), ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim(),
      ]);
      for (final q in queries) {
        final list = await net.splitBgmSearch(q);
        if (list.isEmpty) continue;
        Map<String, dynamic>? exact;
        for (final x in list) {
          if (normKeepBang(jstr(x['name'])) == normKeepBang(t) ||
              normKeepBang(jstr(x['name_cn'])) == normKeepBang(t)) {
            exact = x;
            break;
          }
        }
        final best = _pickBestMap(t, list);
        if (exact != null) {
          return (pick: exact, score: 1.0, media: m, query: q);
        }
        if (best.pick != null && best.score >= 0.72) {
          return (pick: best.pick!, score: best.score, media: m, query: q);
        }
        await _delay(const Duration(milliseconds: 200));
      }
    }
    return null;
  }

  /// 用 AniList 给拆分条目补正式标题/封面/首播日期（不写 Bangumi ID）。
  /// 对应 server.js `fetchFromAniList`。
  Future<bool> fetchFromAniList(
    Show show,
    Map<String, dynamic> meta,
    String? searchTitle, {
    double minScore = 0.8,
  }) async {
    store.trackMeta(meta);
    final fileTitle = fileSearchTitleOf(show);
    final q = _orStr([searchTitle, fileTitle, show.title]);
    final list = await net.anilistSearch(q);
    Map<String, dynamic>? best;
    var bestScore = 0.0;
    for (final m in list) {
      final names = _anilistTitleNames(m);
      var sc = 0.0;
      for (final n in names) {
        sc = _max(sc, similarity(q, n));
      }
      if (best == null || sc > bestScore) {
        best = m;
        bestScore = sc;
      }
    }
    if (best == null || bestScore < minScore) return false;
    if (minScore >= 0.9) {
      final qn = normPlain(q);
      final names = _anilistTitleNames(best);
      if (!names.any((n) => normPlain(n) == qn)) return false;
    }
    final m = best;
    final coverImage = m['coverImage'];
    final coverUrl = coverImage is Map ? coverImage['large'] : null;
    final cover = await net.downloadCoverViaProxy(show.id, coverUrl);
    final d = m['startDate'] is Map ? m['startDate'] as Map : const {};
    String? date;
    if (jtruthy(d['year'])) {
      final month = jtruthy(d['month']) ? jsString(d['month']) : '1';
      final day = jtruthy(d['day']) ? jsString(d['day']) : '1';
      date =
          '${jsString(d['year'])}-${month.padLeft(2, '0')}-${day.padLeft(2, '0')}';
    }
    final titleObj = m['title'];
    final titleText = titleObj is Map
        ? _or([
            titleObj['native'],
            titleObj['romaji'],
            titleObj['english'],
            searchTitle,
          ])
        : searchTitle;
    meta[show.id] = <String, dynamic>{
      'source': 'anilist',
      'bgmId': null,
      'anilistId': m['id'],
      'title': titleText,
      'cover': cover,
      'rating': jtruthy(m['averageScore'])
          ? jsNumber(jsToNumber(m['averageScore']).roundToDouble() / 10)
          : null,
      'date': date,
      'tags': m['genres'] is List
          ? (m['genres'] as List).take(10).toList()
          : <dynamic>[],
      'matchScore': _round2(bestScore),
      'needConfirm': bestScore < 0.85,
    };
    _writeMeta(meta);
    _log(
      'AniList：${show.title} → ${meta[show.id]['title']}'
      '（${bestScore.toStringAsFixed(2)}）${cover != null ? ' ✓' : ''}',
    );
    return true;
  }

  ({Map<String, dynamic>? pick, double score, int season}) _pickSplitBest(
    Show show,
    String baseTitle,
    List<Map<String, dynamic>> list,
  ) {
    final wantSeason = _splitWantSeason(show);
    final subRaw = jstr(show.subTitle).trim();
    final sub = subRaw.isNotEmpty && !_splitSeasonOnlyRe.hasMatch(subRaw)
        ? _splitBaseTitle(subRaw)
        : '';
    final baseNorm = normPlain(baseTitle);
    Map<String, dynamic>? best;
    var bestScore = -1.0;
    var bestSeason = 0;
    for (final x in list) {
      final names = <String>[
        if (jtruthy(x['name_cn'])) jsString(x['name_cn']),
        if (jtruthy(x['name'])) jsString(x['name']),
      ];
      if (names.isEmpty) continue;
      var sc = 0.0;
      for (final n in names) {
        sc = _max(sc, similarity(baseTitle, n));
        if (sub.isNotEmpty) sc = _max(sc, similarity(sub, n));
        final nn = normPlain(n);
        if (baseNorm.isNotEmpty &&
            nn.isNotEmpty &&
            (nn.contains(baseNorm) || baseNorm.contains(nn))) {
          final a = math.min(baseNorm.length, nn.length);
          final b = math.max(baseNorm.length, nn.length);
          sc = _max(sc, 0.72 + (a / b) * 0.26);
        }
      }
      final candSeason = _splitCandidateSeason(names);
      if (wantSeason > 1) {
        if (candSeason == wantSeason) {
          // 明确命中目标季号
        } else if (candSeason <= 1) {
          sc -= 0.2;
        } else {
          sc -= 0.35;
        }
      } else if (wantSeason == 1) {
        if (candSeason > 1) sc -= 0.35;
      } else if (candSeason > 1) {
        sc -= 0.08;
      }
      if (sc > bestScore) {
        best = x;
        bestScore = sc;
        bestSeason = candSeason;
      }
    }
    if (best == null) return (pick: null, score: 0, season: 0);
    return (
      pick: best,
      score: bestScore > 0 ? bestScore : 0,
      season: bestSeason,
    );
  }

  Future<({Map<String, dynamic> x, double score})?>
  _resolveSplitSeasonByRelations(
    String baseTitle,
    List<Map<String, dynamic>> list,
    int wantSeason,
  ) async {
    Map<String, dynamic>? anchor;
    var anchorScore = -1.0;
    for (final x in list) {
      final names = <String>[
        if (jtruthy(x['name_cn'])) jsString(x['name_cn']),
        if (jtruthy(x['name'])) jsString(x['name']),
      ];
      if (names.isEmpty) continue;
      var sc = 0.0;
      for (final n in names) {
        sc = _max(sc, similarity(baseTitle, n));
      }
      if (_splitCandidateSeason(names) > 1) sc -= 0.15;
      if (sc > anchorScore) {
        anchor = x;
        anchorScore = sc;
      }
    }
    final anchorId = anchor == null ? '' : jsString(anchor['id']);
    if (anchorId.isEmpty || anchorScore < 0.6) return null;

    final queue = <String>[anchorId];
    final seen = <String>{anchorId};
    final tv = <Map<String, dynamic>>[];
    var guard = 0;
    while (queue.isNotEmpty && guard < 16) {
      final id = queue.removeAt(0);
      guard++;
      final detail = await fetchSubjectDetail(id);
      if (detail == null) continue;
      final type = detail['type'];
      final platform = _platformOf(detail);
      final eps = jsToNumber(jtruthy(detail['eps']) ? detail['eps'] : 0);
      final isTv =
          type is num &&
          type == 2 &&
          RegExp(r'^(TV|WEB)$', caseSensitive: false).hasMatch(platform) &&
          eps >= 2 &&
          !_isSpecial(detail);
      if (isTv) tv.add(detail);
      if (!(type is num && type == 2)) continue;
      if (!RegExp(
        r'^(TV|WEB|OVA|OAD)$',
        caseSensitive: false,
      ).hasMatch(platform)) {
        continue;
      }
      for (final r in await fetchRelations(id)) {
        final rel = jstr(r['relation']);
        if (RegExp(r'相同世界观|其他|衍生|番外篇|外传').hasMatch(rel)) {
          continue;
        }
        final rid = jsString(r['id']);
        if (rid.isNotEmpty && seen.add(rid)) queue.add(rid);
      }
    }
    if (tv.length < wantSeason) return null;
    stableSort(tv, (a, b) {
      final da = jtruthy(a['date']) ? jstr(a['date']) : '9999-99-99';
      final db = jtruthy(b['date']) ? jstr(b['date']) : '9999-99-99';
      final c = da.compareTo(db);
      if (c != 0) return c;
      return jsString(a['id']).compareTo(jsString(b['id']));
    });
    final chosen = tv[wantSeason - 1];
    Map<String, dynamic>? fromList;
    for (final x in list) {
      if (jsString(x['id']) == jsString(chosen['id'])) {
        fromList = x;
        break;
      }
    }
    final pick =
        fromList ??
        <String, dynamic>{
          ...chosen,
          if (!chosen.containsKey('air_date')) 'air_date': chosen['date'],
        };
    var sc = 0.0;
    final names = <String>[
      if (jtruthy(pick['name_cn'])) jsString(pick['name_cn']),
      if (jtruthy(pick['name'])) jsString(pick['name']),
    ];
    for (final n in names) {
      sc = _max(sc, similarity(baseTitle, n));
    }
    return (x: pick, score: _max(sc, 0.9));
  }

  /// 用 Bangumi 官方搜索给拆分条目匹配中文正式名/封面/首播日期。
  /// 对应 server.js `matchSplitViaBangumi`。
  Future<bool> matchSplitViaBangumi(
    Show show,
    Map<String, dynamic> meta,
  ) async {
    if (!await net.detectProxy()) return false;
    store.trackMeta(meta);
    final titleStr = jstr(show.title);
    final rawParent =
        _orStr([
          titleStr
              .replaceFirst(
                RegExp(r'\s+第[一二三四五六七八九十\d]+[季部]\s*$'),
                '',
              )
              .trim(),
          show.title,
        ]);
    final baseTitle = _splitBaseTitle(titleStr);
    final parent = baseTitle.isNotEmpty
        ? baseTitle
        : _splitBaseTitle(rawParent).isNotEmpty
        ? _splitBaseTitle(rawParent)
        : rawParent;
    final subRaw = jstr(show.subTitle).trim();
    final subQ = (subRaw.isEmpty || _splitSeasonOnlyRe.hasMatch(subRaw))
        ? ''
        : _splitBaseTitle(subRaw);
    final isMovieCard = RegExp(r'剧场版|劇場版').hasMatch(jstr(show.orderLabel));
    final movieQs = isMovieCard ? releaseTitleCandidates(show) : const <String>[];
    final fileTitle = fileSearchTitleOf(show);
    final queries = _dedupeStrings(<String>[
      ...movieQs,
      subQ,
      fileTitle,
      if (!(isMovieCard && movieQs.isNotEmpty)) parent,
    ]);
    final wantSeason = _splitWantSeason(show);
    ({Map<String, dynamic> pick, double score, String query})? best;
    for (final q in queries) {
      final list = await net.splitBgmSearch(q);
      if (list.isEmpty) continue;
      Map<String, dynamic>? pick;
      double score;
      if (isMovieCard) {
        final hit = _moviePickBestMap(q, list);
        pick = hit.x;
        score = hit.score;
      } else {
        final hit = _pickSplitBest(show, parent, list);
        pick = hit.pick;
        score = hit.score;
        if (wantSeason > 1 &&
            pick != null &&
            hit.season != wantSeason) {
          // 候选列表里没有带明确季号的结果（如《佐贺偶像是传奇 复仇》）：
          // 用 Bangumi 关联条目按播出时间排出同系列 TV 季数再取第 N 季。
          final resolved = await _resolveSplitSeasonByRelations(
            parent,
            list,
            wantSeason,
          );
          if (resolved != null) {
            pick = resolved.x;
            score = resolved.score;
          } else {
            pick = null;
            score = 0;
          }
        }
      }
      if (pick != null && (best == null || score > best.score)) {
        best = (pick: pick, score: score, query: q);
      }
      if (best != null && best.score >= 0.85) break;
      await _delay(const Duration(milliseconds: 300));
    }
    // 罗马字/日文目录名：AniList 认原名 → Bangumi 日文名 → 正式中文条目
    if (best == null || best.score < 0.78) {
      final bridgeQueries = _dedupeStrings(<String>[
        ...movieQs,
        subQ,
        fileTitle,
        parent,
      ]);
      for (final bridgeQuery in bridgeQueries) {
        final bridged = await findBangumiByAniList(bridgeQuery);
        if (bridged != null) {
          best = (
            pick: bridged.pick,
            score: _max(0.82, bridged.score),
            query: 'anilist:${bridged.query}',
          );
          break;
        }
      }
    }
    if (best == null || best.score < 0.78) return false;
    final pick = best.pick;
    final score = best.score;
    final detailRaw = await net.bgmRequest(
      'GET',
      '/v0/subjects/${jsString(pick['id'])}',
    );
    final detail = detailRaw is Map ? Map<String, dynamic>.from(detailRaw) : null;
    if (isMovieCard) {
      final nm = '${jstr(pick['name_cn'])} ${jstr(pick['name'])}';
      final platform = detail != null ? jstr(detail['platform']) : '';
      final tags = detail != null && detail['tags'] is List
          ? (detail['tags'] as List)
                .map((t) => t is Map ? t['name'] : t)
                .toList()
          : <dynamic>[];
      final bool movieOk;
      if (platform.isNotEmpty) {
        movieOk = platform == '剧场版';
      } else {
        movieOk =
            _theatricalRe.hasMatch(nm) ||
            tags.any((t) => _theatricalRe.hasMatch(jsString(t))) ||
            (score >= 0.9 &&
                jsToNumber(jtruthy(pick['eps']) ? pick['eps'] : 0) <= 1);
      }
      if (!movieOk) return false;
    }
    final cover = await net.downloadCoverViaProxy(show.id, _imgOf(pick));
    final eps = await _episodesForShow(show, pick['id']);
    meta[show.id] = <String, dynamic>{
      'source': 'bangumi',
      'bgmId': pick['id'],
      'title': _orStr([pick['name_cn'], pick['name']]),
      'nameJp': pick['name'],
      'cover': cover,
      'rating': _ratingScoreOf(pick),
      'date': _or([detail?['date'], pick['air_date'], null]),
      'tags': detail != null && detail['tags'] is List
          ? (detail['tags'] as List)
                .take(15)
                .map((t) => t is Map ? t['name'] : null)
                .toList()
          : <dynamic>[],
      'url': 'https://bgm.tv/subject/${pick['id']}',
      'matchScore': _round2(score),
      'matchQuery': best.query,
      'needConfirm': score < 0.85,
      'episodes': ?eps,
    };
    _writeMeta(meta);
    _log(
      'Bangumi(拆分)：${show.title} → ${meta[show.id]['title']}'
      '（${score.toStringAsFixed(2)}）${cover != null ? ' ✓' : ''}',
    );
    return true;
  }

  /// 主体详情（带缓存，失败重试一次）。对应 server.js `fetchSubjectDetail`。
  Future<Map<String, dynamic>?> fetchSubjectDetail(Object? rawId) async {
    final id = jsString(rawId);
    final cached = _subjectDetailCache[id];
    if (cached != null) return cached;
    Object? j = await net.bgmRequest('GET', '/v0/subjects/$id');
    if (j is! Map || !jtruthy(j['id'])) {
      await _delay(const Duration(milliseconds: 400));
      j = await net.bgmRequest('GET', '/v0/subjects/$id');
    }
    if (j is Map && jtruthy(j['id'])) {
      final detail = Map<String, dynamic>.from(j);
      _subjectDetailCache[id] = detail;
      return detail;
    }
    return null;
  }

  /// 关联条目（只保留动画续作/前传等）。对应 server.js `fetchRelations`。
  Future<List<Map<String, dynamic>>> fetchRelations(Object? rawId) async {
    final id = jsString(rawId);
    final cached = _relationCache[id];
    if (cached != null) return cached;
    final j = await net.bgmRequest('GET', '/v0/subjects/$id/subjects');
    final arr = j is List
        ? j
        : (j is Map && j['data'] is List ? j['data'] as List : const []);
    final out = <Map<String, dynamic>>[];
    for (final raw in arr) {
      if (raw is! Map) continue;
      final x = Map<String, dynamic>.from(raw);
      if (!(x['type'] is num && (x['type'] as num) == 2)) continue;
      final relation = jstr(x['relation']);
      if (RegExp(
        r'角色出演|角色歌|片头|片尾|插入歌|原声|广播|书籍|画集|游戏|三次元',
      ).hasMatch(relation)) {
        continue;
      }
      out.add(x);
    }
    _relationCache[id] = out;
    await _delay(const Duration(milliseconds: 80));
    return out;
  }

  /// 用 Bangumi 关联条目把同系列的季/剧场版/OVA 按顺序对上。
  /// 对应 server.js `resolveSeriesByRelations`。
  Future<void> resolveSeriesByRelations(
    LibraryData? lib,
    Map<String, dynamic> meta, [
    String filter = '',
  ]) async {
    store.trackMeta(meta);
    final groups = <String, List<Show>>{};
    for (final s in lib?.shows ?? const <Show>[]) {
      if (s.subdirSplit == true || jtruthy(s.seasonLabel) || s.kindSplit == true) {
        continue;
      }
      final series = _orStr([s.seriesTitle, s.title]).trim();
      if (series.isEmpty) continue;
      groups.putIfAbsent(series, () => []).add(s);
    }

    Set<String> cjkPairs(String? t) {
      final set = <String>{};
      for (final m in RegExp(r'[一-鿿]+').allMatches(jstr(t))) {
        final chunk = m.group(0)!;
        for (var i = 0; i + 1 < chunk.length; i++) {
          set.add(chunk.substring(i, i + 2));
        }
      }
      return set;
    }

    Set<String> latinWords(String? t) => RegExp(r'[a-z0-9]{3,}')
        .allMatches(jstr(t).toLowerCase())
        .map((m) => m.group(0)!)
        .where((w) => !const ['the', 'and', 'movie', 'season'].contains(w))
        .toSet();

    double textScore(String? aRaw, String? bRaw) {
      final a = jstr(aRaw), b = jstr(bRaw);
      if (a.isEmpty || b.isEmpty) return 0;
      var sc = similarity(a, b);
      final na = normPlain(a), nb = normPlain(b);
      if (na.isNotEmpty &&
          nb.isNotEmpty &&
          (na.contains(nb) || nb.contains(na))) {
        sc = _max(sc, 0.9);
      }
      final wa = latinWords(a), wb = latinWords(b);
      for (final w in wa) {
        if (wb.contains(w)) sc = _max(sc, 0.78);
      }
      final ca = cjkPairs(a), cb = cjkPairs(b);
      final shared = <String>[];
      for (final w in ca) {
        if (cb.contains(w)) shared.add(w);
      }
      if (shared.length >= 2) {
        sc = _max(sc, 0.8);
      } else if (shared.length == 1) {
        final w = shared[0];
        sc = _max(sc, (a.endsWith(w) || b.endsWith(w)) ? 0.72 : 0.55);
      }
      return sc;
    }

    for (final entry in groups.entries) {
      final series = entry.key;
      final shows = entry.value;
      if (filter.isNotEmpty && !series.contains(filter)) continue;
      if (RegExp(r'^第[一二三四五六七八九十\d]+[季部]$').hasMatch(series)) {
        continue;
      }

      final seedIds = <String>{};
      final searchList = await net.splitBgmSearch(series);
      for (final x in searchList) {
        if (textScore(series, _orStr([x['name_cn'], x['name']])) >= 0.8) {
          seedIds.add(jsString(x['id']));
        }
      }
      if (seedIds.isEmpty) {
        for (final s in shows) {
          final m = meta[s.id];
          if (m is Map &&
              jtruthy(m['bgmId']) &&
              textScore(series, jstr(m['title'])) >= 0.65) {
            seedIds.add(jsString(m['bgmId']));
          }
        }
      }
      if (seedIds.isEmpty) {
        for (final s in shows) {
          final m = meta[s.id];
          if (m is Map && jtruthy(m['bgmId'])) seedIds.add(jsString(m['bgmId']));
        }
      }
      if (seedIds.isEmpty) continue;

      final weakRel = RegExp(r'相同世界观|其他|衍生|番外篇|外传', caseSensitive: false);
      final candidates = <String, Map<String, dynamic>>{};
      final seen = <String>{};
      final queue = <({String id, int depth, String rel})>[
        for (final id in seedIds) (id: id, depth: 0, rel: 'seed'),
      ];
      var qIndex = 0;
      while (qIndex < queue.length && candidates.length < 80) {
        final item = queue[qIndex++];
        if (seen.contains(item.id)) continue;
        seen.add(item.id);
        final detail = await fetchSubjectDetail(item.id);
        if (detail == null) continue;
        final detailId = jsString(detail['id']);
        final prev = candidates[detailId];
        if (prev == null ||
            (weakRel.hasMatch(jstr(prev['_rel'])) &&
                !weakRel.hasMatch(item.rel))) {
          candidates[detailId] = {...detail, '_rel': item.rel};
        }
        if (item.depth >= 3) continue;
        final platform = jstr(detail['platform']);
        if (!(detail['type'] is num && (detail['type'] as num) == 2) ||
            !RegExp(
              r'^(TV|WEB|OVA|OAD)$',
              caseSensitive: false,
            ).hasMatch(platform) ||
            jsToNumber(jtruthy(detail['eps']) ? detail['eps'] : 0) < 2) {
          continue;
        }
        for (final r in await fetchRelations(item.id)) {
          final rid = jsString(r['id']);
          if (!seen.contains(rid) && !candidates.containsKey(rid)) {
            queue.add((
              id: rid,
              depth: item.depth + 1,
              rel: r['relation'] is String ? r['relation'] as String : '',
            ));
          }
        }
      }

      int sortByDate(Map<String, dynamic> a, Map<String, dynamic> b) {
        final da = jtruthy(a['date']) ? jsString(a['date']) : '9999';
        final db = jtruthy(b['date']) ? jsString(b['date']) : '9999';
        final c = da.compareTo(db);
        if (c != 0) return c;
        return jsString(a['id']).compareTo(jsString(b['id']));
      }

      final arr = candidates.values
          .where((x) => x['type'] is num && (x['type'] as num) == 2)
          .toList();
      stableSort(arr, sortByDate);
      if (arr.isEmpty) continue;

      bool isMovie(Map<String, dynamic> x) => _isMovie(x);
      bool isOva(Map<String, dynamic> x) => _isOva(x);
      bool isSpecial(Map<String, dynamic> x) => _isSpecial(x);

      final anchorNames = <String>[series];
      for (final id in seedIds) {
        final d = candidates[id];
        if (d != null) {
          if (jtruthy(d['name_cn'])) anchorNames.add(jsString(d['name_cn']));
          if (jtruthy(d['name'])) anchorNames.add(jsString(d['name']));
        }
      }
      double relevance(Map<String, dynamic> x) {
        var sc = 0.0;
        for (final a in anchorNames) {
          for (final n in [
            if (jtruthy(x['name_cn'])) x['name_cn'],
            if (jtruthy(x['name'])) x['name'],
          ]) {
            sc = _max(sc, textScore(a, jsString(n)));
          }
        }
        return sc;
      }

      bool weakOk(Map<String, dynamic> x) =>
          weakRel.hasMatch(jstr(x['_rel']))
          ? relevance(x) >= 0.75
          : relevance(x) >= 0.6;

      final tvAll = arr
          .where(
            (x) =>
                _platformOf(x) == 'TV' &&
                jsToNumber(jtruthy(x['eps']) ? x['eps'] : 0) >= 2 &&
                !isSpecial(x) &&
                weakOk(x),
          )
          .toList();
      final tvBase = tvAll.isNotEmpty
          ? tvAll
          : arr
                .where(
                  (x) =>
                      RegExp(
                        r'^(TV|WEB)$',
                        caseSensitive: false,
                      ).hasMatch(_platformOf(x)) &&
                      jsToNumber(jtruthy(x['eps']) ? x['eps'] : 0) >= 2 &&
                      !isSpecial(x) &&
                      weakOk(x),
                )
                .toList();
      stableSort(tvBase, sortByDate);
      final tv = tvBase;
      final seasonPool = tv.where((x) => relevance(x) >= 0.8).toList();
      final seasonList = seasonPool.length >= 2 ? seasonPool : tv;
      final hintPool = seasonPool.isNotEmpty ? seasonPool : tv;
      final allMovies = arr.where(isMovie).toList();
      stableSort(allMovies, sortByDate);
      final allOvas = arr.where(isOva).toList();
      stableSort(allOvas, sortByDate);
      final movies = allMovies.any(weakOk)
          ? allMovies.where(weakOk).toList()
          : allMovies;
      final ovas = allOvas.any(weakOk)
          ? allOvas.where(weakOk).toList()
          : allOvas;
      _log(
        '关联候选：$series 共 ${arr.length}，TV ${tv.length}'
        '（${tv.take(5).map((x) => _orStr([x['name_cn'], x['name']])).join(' / ')}）',
      );

      // 标题比对：保留 !/? 的差异（K-ON! 与 K-ON!! 是两个季度）
      double titleScore(Object? qRaw, Map<String, dynamic> x) {
        final q = jstr(qRaw).trim();
        if (q.isEmpty) return 0;
        var sc = 0.0;
        final qn = normPlain(q);
        final qTokens = latinWords(q);
        String? numOf(Object? v) {
          final m = RegExp(r'(?:^|[\s:：\-])(\d{1,2})\s*$').firstMatch(jstr(v));
          return m?.group(1);
        }

        final qNum = numOf(q);
        final names = <Object?>[
          if (jtruthy(x['name_cn'])) x['name_cn'],
          if (jtruthy(x['name'])) x['name'],
        ];
        for (final nRaw in names) {
          final n = jsString(nRaw);
          final nn = normPlain(n);
          final nTokens = latinWords(n);
          for (final w in qTokens) {
            if (w.length >= 5 && nTokens.contains(w)) sc = _max(sc, 0.8);
          }
          var extraCount = 0;
          for (final w in nTokens) {
            if (w.length >= 5 &&
                !qTokens.contains(w) &&
                !const ['movie', 'special', 'season', 'ova', 'oad'].contains(w)) {
              extraCount++;
            }
          }
          if (extraCount > 0) {
            sc = _max(0, sc - _min(0.12, extraCount * 0.04));
          }
          final nNum = numOf(n);
          if (qNum != null) {
            if (nNum == null) {
              sc = _max(0, sc - 0.2);
            } else if (nNum != qNum) {
              sc = _max(0, sc - 0.35);
            }
          }
          if (normKeepBang(n) == normKeepBang(q)) {
            sc = _max(sc, 1);
          } else if (qn.isNotEmpty && qn == nn) {
            sc = _max(sc, 0.62);
          } else if (qn.isNotEmpty &&
              nn.isNotEmpty &&
              (qn.contains(nn) || nn.contains(qn))) {
            final shortLen = math.min(qn.length, nn.length);
            final longLen = math.max(qn.length, nn.length);
            var extra = '';
            if (nn.startsWith(qn)) {
              extra = nn.substring(qn.length);
            } else if (nn.endsWith(qn)) {
              extra = nn.substring(0, nn.length - qn.length);
            } else if (qn.startsWith(nn)) {
              extra = qn.substring(nn.length);
            } else if (qn.endsWith(nn)) {
              extra = qn.substring(0, qn.length - nn.length);
            }
            final partMark = RegExp(
              r'第?\d+季|season\s*\d+|s\d+|剧场版|movie|ova|oad|sp|part|篇|章',
              caseSensitive: false,
            ).hasMatch(extra);
            final cjkOnly = RegExp(r'^[一-鿿]+$');
            if (cjkOnly.hasMatch(qn) &&
                qn.length >= 4 &&
                nn.contains(qn)) {
              sc = _max(sc, 0.85);
            } else if (cjkOnly.hasMatch(nn) &&
                nn.length >= 4 &&
                qn.contains(nn)) {
              sc = _max(sc, 0.85);
            } else if (partMark) {
              sc = _max(sc, 0.86);
            } else {
              sc = _max(sc, 0.6 + (shortLen / longLen) * 0.15);
            }
          } else {
            sc = _max(sc, similarity(q, n) * 0.95);
          }
        }
        return sc;
      }

      bool oldTitleMatches(Object? sub, Object? title) {
        final q = normPlain(jstr(sub));
        final n = normPlain(jstr(title));
        if (q.isEmpty || n.isEmpty) return false;
        if (q == n) return true;
        final cjkOnly = RegExp(r'^[一-鿿]+$');
        final partRe = RegExp(
          r'第?\d+季|season\s*\d+|s\d+|movie|ova|oad|sp|part|篇|章',
          caseSensitive: false,
        );
        if (n.startsWith(q)) {
          final extra = n.substring(q.length);
          return cjkOnly.hasMatch(extra) || partRe.hasMatch(extra);
        }
        if (q.startsWith(n)) {
          final extra = q.substring(n.length);
          return cjkOnly.hasMatch(extra) && extra.length <= 2;
        }
        return false;
      }

      ({Map<String, dynamic> x, double score})? bestByTitle(
        Object? q,
        List<Map<String, dynamic>> pool, [
        double min = 0.8,
      ]) {
        ({Map<String, dynamic> x, double score})? best;
        for (final x in pool) {
          final sc = titleScore(q, x);
          if (best == null || sc > best.score) {
            best = (x: x, score: sc);
          }
        }
        return (best != null && best.score >= min) ? best : null;
      }

      final used = <String>{};
      final unresolved = <({Show show, int partNo})>[];

      Future<void> assign(
        Show s,
        Map<String, dynamic>? pick, [
        double score = 0.9,
        Object seasonHint = false,
      ]) async {
        if (pick == null || !jtruthy(pick['id'])) return;
        final pickId = jsString(pick['id']);
        used.add(pickId);
        final tvIdx = tv.indexWhere((x) => jsString(x['id']) == pickId);
        int? officialSeason;
        if (!(seasonHint is bool && seasonHint == false)) {
          if (seasonHint is num && seasonHint != 0) {
            officialSeason = seasonHint.toInt();
          } else if (tvIdx >= 0) {
            officialSeason = tvIdx + 1;
          }
        }
        final old = meta[s.id];
        if (old is Map &&
            jtruthy(old['bgmId']) &&
            jsString(old['bgmId']) == pickId &&
            jtruthy(old['cover'])) {
          if (officialSeason != null && old['seasonNo'] != officialSeason) {
            meta[s.id] = <String, dynamic>{
              ...Map<String, dynamic>.from(old),
              'seasonNo': officialSeason,
            };
          }
          return;
        }
        final cover = await net.downloadCoverViaProxy(s.id, _imgOf(pick));
        final eps = await _episodesForShow(s, pick['id']);
        meta[s.id] = <String, dynamic>{
          'source': 'bangumi',
          'bgmId': pick['id'],
          'title': _or([pick['name_cn'], pick['name']]),
          'nameJp': pick['name'],
          'cover': cover,
          'rating': _ratingScoreOf(pick),
          'date': jtruthy(pick['date']) ? pick['date'] : null,
          'tags': pick['tags'] is List
              ? (pick['tags'] as List)
                    .take(15)
                    .map((t) => t is Map ? _or([t['name'], t]) : t)
                    .toList()
              : <dynamic>[],
          'url': 'https://bgm.tv/subject/${pick['id']}',
          'matchScore': _round2(_min(1, score)),
          'needConfirm': false,
          'seasonNo': ?officialSeason,
          'episodes': ?eps,
        };
        _log(
          '关联匹配：${s.title} → ${meta[s.id]['title']}'
          '（${pick['id']}，${jtruthy(pick['date']) ? pick['date'] : '无日期'}）',
        );
      }

      for (final s in shows) {
        final order = jstr(s.orderLabel);
        final seasonNo = seasonNumber(order);
        final part = RegExp(r'第([一二三四五六七八九十\d]+)部').firstMatch(order);
        Map<String, dynamic>? pick;
        var score = 0.9;
        Object seasonHint = false;
        if (seasonNo > 0) {
          pick = seasonNo - 1 < seasonList.length
              ? seasonList[seasonNo - 1]
              : null;
          seasonHint = pick != null
              ? seasonList.indexWhere((x) => identical(x, pick)) + 1
              : false;
        } else if (RegExp(r'剧场版|劇場版').hasMatch(order)) {
          final movieQs = releaseTitleCandidates(s);
          ({Map<String, dynamic> x, double score})? hit;
          for (final q in movieQs) {
            hit = bestByTitle(q, movies, 0.7);
            if (hit != null) break;
          }
          pick = hit != null
              ? hit.x
              : (movieQs.isNotEmpty
                    ? null
                    : (movies.length == 1 ? movies[0] : null));
          if (hit != null) score = hit.score;
          // 关联候选池可能只返回了系列里的其中一部电影：用具体片名直接搜 Bangumi 补上
          if (pick == null && movieQs.isNotEmpty) {
            for (final q in movieQs) {
              final list = await net.splitBgmSearch(q);
              final cand = _moviePickBestMap(q, list);
              final cx = cand.x;
              if (cx == null || cand.score < 0.8) continue;
              final detail = await fetchSubjectDetail(cx['id']);
              if (detail == null ||
                  !(detail['type'] is num && (detail['type'] as num) == 2)) {
                continue;
              }
              if (jstr(detail['platform']) != '剧场版') continue;
              pick = detail;
              score = _max(0.85, cand.score);
              break;
            }
          }
          if (pick == null && movieQs.isEmpty && movies.isNotEmpty) {
            final ranked = movies
                .map((x) => (x: x, sc: relevance(x)))
                .toList();
            stableSort(ranked, (a, b) => b.sc.compareTo(a.sc));
            if (ranked[0].sc >= 0.5) {
              pick = ranked[0].x;
              score = 0.8;
            }
          }
          if (pick == null) {
            final qs = movieQs.isNotEmpty
                ? movieQs
                : [if (jtruthy(s.subTitle)) s.subTitle!];
            for (final q in qs) {
              if (q.isEmpty) continue;
              final bridged = await findBangumiByAniList(q);
              if (bridged == null) continue;
              final detail = await fetchSubjectDetail(bridged.pick['id']);
              if (detail != null &&
                  detail['type'] is num &&
                  (detail['type'] as num) == 2 &&
                  jstr(detail['platform']) == '剧场版') {
                pick = detail;
                score = bridged.score;
                break;
              }
            }
          }
        } else if (RegExp(r'OVA/SP').hasMatch(order)) {
          final hit = bestByTitle(s.subTitle, ovas, 0.7);
          pick = hit != null ? hit.x : (ovas.length == 1 ? ovas[0] : null);
          if (pick == null && jtruthy(s.subTitle)) {
            final bridged = await findBangumiByAniList(s.subTitle);
            if (bridged != null &&
                (_isOva(bridged.pick) ||
                    ovas.any(
                      (x) => jsString(x['id']) == jsString(bridged.pick['id']),
                    ))) {
              pick = bridged.pick;
              score = bridged.score;
            }
          }
        } else if (part != null) {
          final sub = jstr(s.subTitle).trim();
          final hit = bestByTitle(sub, arr, 0.8);
          if (hit != null) {
            pick = hit.x;
            score = hit.score;
          }
          if (pick == null && sub.isNotEmpty) {
            // 罗马字/日文副标题：AniList 认原名 → Bangumi 日文名 → 正式中文条目
            final bridged = await findBangumiByAniList(sub);
            if (bridged != null) {
              final inPool = arr
                  .where((x) => jsString(x['id']) == jsString(bridged.pick['id']))
                  .toList();
              if (inPool.isNotEmpty) {
                pick = inPool.first;
                score = bridged.score;
              } else if (titleScore(sub, bridged.pick) >= 0.72) {
                pick = bridged.pick;
                score = 0.8;
              }
            }
          }
          if (pick == null && RegExp(r'[一-鿿]').hasMatch(sub)) {
            // 中文章节名直接搜 Bangumi（历物语/伤物语这类不在当前关联池里）
            final list = await net.splitBgmSearch(sub);
            final hit2 = bestByTitle(sub, list, 0.8);
            if (hit2 != null) {
              pick = hit2.x;
              score = hit2.score;
            }
          }
          if (pick == null) {
            // 旧匹配已经是对的（伤物语/猫物语（黑）/终物语上下共用条目）就保留
            final old = meta[s.id];
            final keepOld =
                old is Map &&
                jtruthy(old['bgmId']) &&
                [old['title'], old['nameJp']]
                    .where((t) => jtruthy(t))
                    .any((t) => oldTitleMatches(sub, t));
            if (keepOld) {
              if (arr.any((x) => jsString(x['id']) == jsString(old['bgmId']))) {
                used.add(jsString(old['bgmId']));
              }
              continue;
            }
            // 旧匹配连系列名都对不上时先清掉，宁可不显示错名字
            if (old is Map &&
                jtruthy(old['bgmId']) &&
                textScore(series, jstr(old['title'])) < 0.6) {
              meta[s.id] = null;
              _log('关联清除：${s.title}（旧匹配 ${old['title']} 不属于 $series）');
            }
            unresolved.add((
              show: s,
              partNo: int.tryParse(part.group(1) ?? '') ?? 0,
            ));
          }
          // 拉丁副标题用官方季号；物语的章节名保留第N部
          if (pick != null &&
              RegExp(r'[a-z]', caseSensitive: false).hasMatch(sub)) {
            final idx = hintPool.indexWhere(
              (x) => jsString(x['id']) == jsString(pick!['id']),
            );
            if (idx >= 0) seasonHint = idx + 1;
          }
        } else if (order.isEmpty && jtruthy(s.subTitle)) {
          // 未标季/部的特殊条目：去掉尾缀后按标题找
          final subTitle = s.subTitle!;
          final q = _orStr([
            subTitle
                .replaceFirst(
                  RegExp(
                    r'(剧场版|劇場版|电影|Movie)\s*\d*$',
                    caseSensitive: false,
                  ),
                  '',
                )
                .trim(),
            subTitle,
          ]);
          final hit = bestByTitle(q, arr, 0.75);
          if (hit != null) {
            pick = hit.x;
            score = hit.score;
          }
          if (pick == null) {
            final bridged = await findBangumiByAniList(q);
            if (bridged != null) {
              pick = bridged.pick;
              score = bridged.score;
            }
          }
          // 猫物语（黑）有独立条目：fileSplit 卡的父卡 meta 已是 56117 时直接继承
          if (pick == null && RegExp(r'物语').hasMatch(series)) {
            final q2 = _orStr([s.subTitle, s.title]);
            final parentId = s.id.replaceFirst(RegExp(r'#F\d+$'), '');
            final pm = meta[parentId];
            if (pm is Map &&
                jtruthy(pm['bgmId']) &&
                RegExp(r'kuro|黑', caseSensitive: false).hasMatch(q2) &&
                RegExp(r'黑|kuro', caseSensitive: false).hasMatch(
                  '${jstr(pm['title'])} ${jstr(pm['nameJp'])}',
                )) {
              final cand = arr
                  .where((x) => jsString(x['id']) == jsString(pm['bgmId']))
                  .toList();
              if (cand.isNotEmpty) {
                pick = cand.first;
                score = 0.9;
              } else {
                final detail = await fetchSubjectDetail(pm['bgmId']);
                if (detail != null) {
                  pick = detail;
                  score = 0.9;
                }
              }
            }
          }
          // 猫物语（白）在 Bangumi 没有独立条目，属于《物语系列 第二季》
          if (pick == null && RegExp(r'物语').hasMatch(series)) {
            final shared = tv
                .where(
                  (x) => RegExp(
                    r'第二季|セカンドシーズン',
                    caseSensitive: false,
                  ).hasMatch(_namesOf(x)),
                )
                .toList();
            if (shared.isNotEmpty) {
              pick = shared.first;
              score = 0.8;
            }
          }
          seasonHint = false;
        }
        if (pick != null) await assign(s, pick, score, seasonHint);
      }

      // 剩余“第N部”与剩余 TV 季数量一致时，按时间一一补位
      final unusedTv = tv
          .where((x) => !used.contains(jsString(x['id'])))
          .toList();
      if (unresolved.isNotEmpty && unresolved.length == unusedTv.length) {
        stableSort(unresolved, (a, b) => a.partNo.compareTo(b.partNo));
        for (var i = 0; i < unresolved.length; i++) {
          final u = unresolved[i].show;
          final idx = hintPool.indexWhere(
            (x) => jsString(x['id']) == jsString(unusedTv[i]['id']),
          );
          final hint =
              RegExp(r'[a-z]', caseSensitive: false).hasMatch(jstr(u.subTitle)) &&
                  idx >= 0
              ? idx + 1
              : false;
          await assign(u, unusedTv[i], 0.86, hint);
        }
      } else if (unresolved.isNotEmpty && RegExp(r'物语').hasMatch(series)) {
        final shared = tv
            .where(
              (x) => RegExp(
                r'第二季|セカンドシーズン',
                caseSensitive: false,
              ).hasMatch(_namesOf(x)),
            )
            .toList();
        if (shared.isNotEmpty) {
          for (final u in unresolved) {
            await assign(u.show, shared.first, 0.8, false);
          }
        }
      } else if (unresolved.isNotEmpty) {
        _log(
          '关联未定：$series 还有 ${unresolved.map((u) => u.show.title).join(' / ')}',
        );
      }
    }
  }

  /// 未拆分的整季目录（无职转生2 / 某某 第二季）按季号重新匹配 Bangumi。
  /// 对应 server.js `fixBaseSeasonShows`。
  Future<void> fixBaseSeasonShows(
    LibraryData? lib,
    Map<String, dynamic> meta,
  ) async {
    store.trackMeta(meta);
    for (final s in lib?.shows ?? const <Show>[]) {
      if (jtruthy(s.seasonLabel) || s.kindSplit == true) continue;
      if (s.subdirSplit == true && s.fileSplit != true) continue;
      final raw = jstr(s.title).trim();
      if (raw.isEmpty) continue;
      var sn = 0;
      var base = '';
      Match? m;
      m = RegExp(r'第\s*([一二三四五六七八九十\d]+)\s*季').firstMatch(raw);
      if (m != null) {
        final g = m.group(1)!;
        final cn = _cnSeason[g];
        sn = (cn != null && cn != 0) ? cn : (jsToNumber(g).isFinite ? jsToNumber(g).toInt() : 0);
        base = raw.substring(0, m.start).trim();
      }
      if (sn == 0) {
        m = RegExp(r'[Ss]eason\s*(\d{1,2})', caseSensitive: false).firstMatch(raw);
        if (m != null) {
          final n = jsToNumber(m.group(1)!);
          sn = n.isFinite ? n.toInt() : 0;
          base = raw.substring(0, m.start).trim();
        }
      }
      if (sn == 0) {
        m = RegExp(r'(?:^|[\s_\-])(\d{1,2})\s*$').firstMatch(raw);
        if (m != null) {
          final n = jsToNumber(m.group(1)!);
          sn = n.isFinite ? n.toInt() : 0;
          base = raw.substring(0, m.start).trim();
        }
      }
      if (sn == 0) {
        m = RegExp(r'^(.+?)(\d{1,2})$').firstMatch(raw);
        if (m != null &&
            m.group(1)!.length >= 2 &&
            RegExp(r'[一-鿿]').hasMatch(m.group(1)!)) {
          final n = jsToNumber(m.group(2)!);
          sn = n.isFinite ? n.toInt() : 0;
          base = m.group(1)!.trim();
        }
      }
      if (sn < 2 || base.isEmpty) continue;
      final cn = sn <= 10
          ? const ['', '一', '二', '三', '四', '五', '六', '七', '八', '九', '十'][sn]
          : '$sn';
      final queries = _dedupeStrings(<String>[
        '$base 第$cn季',
        '$base 第$sn季',
        '$base $sn',
        raw,
      ]);
      ({Map<String, dynamic> x, double score, String query})? best;
      for (final q in queries) {
        final list = await net.splitBgmSearch(q);
        for (final x in list) {
          final names = <String>[
            if (jtruthy(x['name_cn'])) jsString(x['name_cn']),
            if (jtruthy(x['name'])) jsString(x['name']),
          ];
          if (!names.any((n) => seasonNumber(n) == sn)) continue;
          var sc = 0.0;
          for (final n in names) {
            var v = similarity(base, n);
            if (normPlain(n).contains(normPlain(base))) v = _max(v, 0.9);
            if (RegExp(
              r'第2部分|第2クール|Part\s*2|后半|後半',
              caseSensitive: false,
            ).hasMatch(n)) {
              v -= 0.35;
            }
            sc = _max(sc, v);
          }
          if (best == null || sc > best.score) {
            best = (x: x, score: sc, query: q);
          }
        }
        if (best != null && best.score >= 0.8) break;
      }
      if (best == null || best.score < 0.6) continue;
      final old = meta[s.id];
      if (old is Map &&
          jsString(old['bgmId']) == jsString(best.x['id']) &&
          jtruthy(old['cover']) &&
          jsToNumber(jtruthy(old['seasonNo']) ? old['seasonNo'] : 0) == sn) {
        continue;
      }
      final detail = await fetchSubjectDetail(best.x['id']);
      final cover = await net.downloadCoverViaProxy(s.id, _imgOf(best.x));
      final eps = await _episodesForShow(s, best.x['id']);
      meta[s.id] = <String, dynamic>{
        'source': 'bangumi',
        'bgmId': best.x['id'],
        'title': _orStr([best.x['name_cn'], best.x['name']]),
        'nameJp': best.x['name'],
        'cover': cover,
        'rating': _ratingScoreOf(best.x),
        'date': _or([detail?['date'], best.x['air_date'], null]),
        'tags': detail != null && detail['tags'] is List
            ? (detail['tags'] as List)
                  .take(15)
                  .map((t) => t is Map ? t['name'] : null)
                  .toList()
            : <dynamic>[],
        'url': 'https://bgm.tv/subject/${best.x['id']}',
        'matchScore': _round2(best.score),
        'needConfirm': false,
        'seasonNo': sn,
        'episodes': ?eps,
      };
      _log('季度匹配：$raw → ${meta[s.id]['title']}（${best.x['id']}）');
      if (s.fileSplit == true) {
        s.seriesTitle = base;
        s.orderLabel = '第$sn季';
        s.seasonIndex = sn;
      }
      await _delay(const Duration(milliseconds: 200));
    }
    _writeMeta(meta);
  }

  /// 给按季/章节拆出来的条目单独匹配（正式名、封面、首播日期）。
  /// 对应 server.js `matchSplitShows`。
  Future<Map<String, dynamic>> matchSplitShows({
    int limit = 0,
    String filter = '',
  }) async {
    if (_splitMatchRunning) return {'ok': true, 'skipped': true};
    if (!await net.detectProxy()) {
      return {'ok': false, 'error': '代理不可用，拆分条目匹配已跳过'};
    }
    _splitMatchRunning = true;
    try {
      final lib = store.loadEnriched();
      final meta = store.readMeta();
      store.trackMeta(meta);
      var targets = (lib?.shows ?? const <Show>[])
          .where(
            (s) =>
                (s.subdirSplit == true ||
                    jtruthy(s.seasonLabel) ||
                    s.kindSplit == true) &&
                !jtruthy(meta[s.id]) &&
                !(meta[s.id] is Map && jtruthy((meta[s.id] as Map)['noresult'])),
          )
          .toList();
      if (filter.isNotEmpty) {
        targets = targets.where((s) => jstr(s.title).contains(filter)).toList();
      }
      if (limit > 0) targets = targets.take(limit).toList();
      var n = 0;
      for (final s in targets) {
        final matched = await matchSplitViaBangumi(s, meta);
        // Bangumi 没有独立条目的章节再用 AniList 罗马字精确匹配
        if (!matched && RegExp(r'部|剧场版').hasMatch(jstr(s.orderLabel))) {
          await fetchFromAniList(
            s,
            meta,
            _orStr([fileSearchTitleOf(s), s.subTitle, s.title]),
            minScore: 0.9,
          );
        }
        n++;
        if (n % 5 == 0) {
          _writeMeta(meta);
          onLibraryChanged?.call({
            'at': _clock(),
            'match': 'splits',
            'done': n,
          });
          _log('拆分条目匹配进度：$n/${targets.length}');
        }
        await _delay(const Duration(milliseconds: 500));
      }
      // 未拆分的整季目录也按季号重新对 Bangumi
      await fixBaseSeasonShows(lib, meta);
      // 用 Bangumi 关联条目把同系列季/剧场版按顺序对齐
      await resolveSeriesByRelations(lib, meta, filter);
      // 先落盘本次拆分/季关系结果；AI 兜底读取磁盘最新 meta，
      // 避免把本轮 fetchAllCovers 刚匹配好的新番当作未匹配再送一次 AI。
      _writeMeta(meta);
      // AI 兜底：只处理仍然没有 meta 的条目
      final hook = aiResolveHook;
      if (hook != null && (aiEnabledHook?.call() ?? true)) {
        try {
          final limitRaw = jsToNumber(_env['AI_RESOLVE_LIMIT'] ?? '');
          final resolveLimit = (limitRaw.isFinite && limitRaw != 0)
              ? limitRaw.toInt()
              : 6;
          final freshMeta = store.readMeta();
          store.trackMeta(freshMeta);
          await hook(lib, freshMeta, filter, resolveLimit);
        } catch (e) {
          _log('[AI] 未匹配条目分析失败：${_errorMessage(e)}');
        }
      }
      _writeMeta(meta);
      onLibraryChanged?.call({
        'at': _clock(),
        'match': 'splits',
        'done': n,
        'finished': true,
      });
      _log('拆分条目匹配完成：$n/${targets.length}');
      return {'ok': true, 'total': targets.length, 'matched': n};
    } finally {
      _splitMatchRunning = false;
    }
  }

  bool _metaNeedsFetch(Show show, Map<String, dynamic> meta) {
    final cur = meta[show.id];
    if (cur is Map) {
      final cover = jsString(cur['cover']);
      if (jtruthy(cur['cover']) &&
          File(p.join(net.coversDir, cover)).existsSync()) {
        // 已有封面：只有旧数据缺 Bangumi 剧集列表时才需要补拉。
        return cur['source'] == 'bangumi' &&
            jtruthy(cur['bgmId']) &&
            cur['episodes'] is! List &&
            show.episodes.isNotEmpty;
      }
    }
    return true;
  }

  /// 为库里所有缺少封面的条目抓取元数据。对应 server.js `fetchAllCovers`。
  ///
  /// 只处理真正需要抓取的条目（未匹配 / 重扫重试 noresult / 缺剧集标题），
  /// 已有封面的条目不再占用 350ms 间隔，新增番剧不会被前面几十部旧番拖慢。
  Future<void> fetchAllCovers() async {
    if (_coverRunning) {
      _coverRerun = true;
      return;
    }
    _coverRunning = true;
    try {
      do {
        _coverRerun = false;
        await _fetchAllCoversOnce();
      } while (_coverRerun);
    } finally {
      _coverRunning = false;
    }
  }

  Future<void> _fetchAllCoversOnce() async {
    final raw = readJsonFile(store.libraryFile, null);
    final meta = store.readMeta();
    store.trackMeta(meta);
    final showsRaw = raw is Map && raw['shows'] is List
        ? raw['shows'] as List
        : const [];
    final pending = <Show>[];
    for (final sRaw in showsRaw) {
      if (sRaw is! Map) continue;
      final show = Show.fromJson(Map<String, dynamic>.from(sRaw));
      if (_metaNeedsFetch(show, meta)) pending.add(show);
    }
    var n = 0;
    for (final show in pending) {
      await _fetchMetaForShow(show, meta, null, retryNoResult: true);
      n++;
      if (n % 10 == 0) _log('封面进度 $n/${pending.length}');
      await _delay(const Duration(milliseconds: 350));
    }
    store.writeMeta(meta);
    _log('封面任务结束');
  }

  /// 供路由层使用：按标题搜索并转成 `/api/bgm-search` 的返回条目。
  static Map<String, dynamic> searchResultItem(Map<String, dynamic> x) => {
    'bgmId': x['id'],
    'title': _or([x['name_cn'], x['name']]),
    'nameJp': x['name'],
    'date': jtruthy(x['air_date']) ? x['air_date'] : '',
    'rating': _ratingScoreOf(x),
    'img': _imgSmallOf(x),
  };
}

String _errorMessage(Object e) {
  if (e is HttpTransportException) return e.message;
  final s = e.toString();
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}
