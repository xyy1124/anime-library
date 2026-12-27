import 'dart:async';

import 'package:path/path.dart' as p;

import '../../core/app_paths.dart';
import '../bangumi/bangumi_match_service.dart';
import '../json_store.dart';
import '../library/library_store.dart';
import '../matching/episode_rules.dart';
import '../matching/title_match.dart';
import '../models.dart';
import '../network/bangumi_network.dart';
import '../progress/progress.dart' show jsToNumber;
import '../text/js.dart';
import 'ai_service.dart';

List<String> _dedupeTruthy(Iterable<Object?> values) {
  final out = <String>[];
  for (final v in values) {
    if (!jtruthy(v)) continue;
    final s = jsString(v);
    if (s.isNotEmpty && !out.contains(s)) out.add(s);
  }
  return out;
}

typedef _ClassifyItem = ({
  String name,
  String dir,
  String promptDir,
  String current,
});

/// AI 手动扫描用到的两个批量任务：未匹配条目分析 + 歧义文件分类。
///
/// 对应 server.js `aiShowContext / aiPickFromList / aiAssignShow /
/// aiResolveUnmatched / aiClassifyPass`。
class AiPassRunner {
  AiPassRunner({
    required this.ai,
    required this.match,
    required this.net,
    required this.store,
    required this.paths,
    this.log,
    Future<void> Function(Duration)? delay,
    int Function()? clock,
  }) : _delay = delay ?? Future<void>.delayed,
       _clock = clock ?? _defaultClock;

  final AiService ai;
  final BangumiMatchService match;
  final BangumiNetwork net;
  final LibraryStore store;
  final AppPaths paths;
  final void Function(String message)? log;
  final Future<void> Function(Duration) _delay;
  final int Function() _clock;

  bool _resolveRunning = false;
  bool _classifyRunning = false;

  bool get resolveRunning => _resolveRunning;
  bool get classifyRunning => _classifyRunning;

  /// 文库内容变化通知（对应旧版 SSE `library` 广播）。
  void Function(Map<String, dynamic> payload)? onLibraryChanged;

  static int _defaultClock() => DateTime.now().millisecondsSinceEpoch;

  void _log(String m) => log?.call(m);

  Map<String, dynamic> aiShowContext(Show s) {
    final eps = <Map<String, String>>[];
    for (final e in s.episodes.take(6)) {
      final full = e.path.isNotEmpty
          ? e.path
          : (e.file.isNotEmpty ? e.file : s.dir);
      final dir = e.subdir.isNotEmpty
          ? e.subdir
          : p.windows.basename(p.windows.dirname(full));
      eps.add({'name': e.name, 'dir': dir});
    }
    return {
      'title': s.title,
      'series_title': s.seriesTitle,
      'sub_title': s.subTitle,
      'order_label': s.orderLabel,
      'episodes': eps,
    };
  }

  ({Map<String, dynamic> pick, double score})? aiPickFromList(
    Show show,
    String query,
    List<Map<String, dynamic>> list,
  ) {
    final refs = [for (final m in list) BgmSubjectRef.fromJson(m)];
    if (RegExp(r'剧场版|劇場版').hasMatch(show.orderLabel ?? '')) {
      final hit = moviePickBest(query, refs);
      final idx = hit?.x == null ? -1 : refs.indexOf(hit!.x!);
      return idx >= 0 ? (pick: list[idx], score: hit!.score) : null;
    }
    final hit = pickBest(query, refs);
    final idx = hit.pick == null ? -1 : refs.indexOf(hit.pick!);
    return idx >= 0 ? (pick: list[idx], score: hit.score) : null;
  }

  /// 把 AI/联网分析出的候选写进 meta；只用于原本没有 meta 的条目。
  /// 对应 server.js `aiAssignShow`。
  Future<bool> aiAssignShow(
    Show show,
    Map<String, dynamic> meta,
    Map<String, dynamic> pick,
    double score,
    String query, [
    Map<String, dynamic> info = const {},
  ]) async {
    if (!jtruthy(pick['id'])) return false;
    store.trackMeta(meta);
    final existing = meta[show.id];
    if (existing is Map && jtruthy(existing['bgmId'])) return false;
    final detail = await match.fetchSubjectDetail(pick['id']);
    final platform = detail != null ? jstr(detail['platform']) : '';
    final orderLabel = show.orderLabel ?? '';
    final isMovieCard = RegExp(r'剧场版|劇場版').hasMatch(orderLabel);
    // 平台能拿到时严格校验：剧场版卡不能收 TV/OVA，TV 卡也不能收剧场版
    if (isMovieCard && platform.isNotEmpty && platform != '剧场版') return false;
    if (!isMovieCard && platform == '剧场版') return false;
    // OVA/SP 卡只有在 Bangumi 真有独立 OVA/OAD 条目时才收
    if (RegExp(r'OVA/SP').hasMatch(orderLabel)) {
      final ovaOk =
          RegExp(r'^(OVA|OAD)$', caseSensitive: false).hasMatch(platform) ||
          (platform.isEmpty &&
              RegExp(r'OVA|OAD|特别篇|特典').hasMatch(
                '${jstr(pick['name_cn'])} ${jstr(pick['name'])}',
              ));
      if (!ovaOk) return false;
    }

    String? img = _imageUrl(pick);
    img ??= _imageUrl(detail);
    final cover = await net.downloadCoverViaProxy(show.id, img);
    final eps = show.episodes.isEmpty
        ? null
        : await match.fetchSubjectEpisodes(pick['id']);
    final confidence = info['confidence'];
    final confNum = jsToNumber(jtruthy(confidence) ? confidence : 0);
    meta[show.id] = <String, dynamic>{
      'source': 'bangumi',
      'bgmId': pick['id'],
      'title': _firstTruthy([
        pick['name_cn'],
        detail?['name_cn'],
        pick['name'],
        detail?['name'],
      ]),
      'nameJp': _firstTruthy([pick['name'], detail?['name']]),
      'cover': cover,
      'rating': _firstTruthy([
        detail != null && detail['rating'] is Map
            ? (detail['rating'] as Map)['score']
            : null,
        pick['rating'] is Map ? (pick['rating'] as Map)['score'] : null,
        null,
      ]),
      'date': _firstTruthy([detail?['date'], pick['air_date'], null]),
      'tags': detail != null && detail['tags'] is List
          ? (detail['tags'] as List)
                .take(15)
                .map((t) => t is Map ? _firstTruthy([t['name'], t]) : t)
                .toList()
          : <dynamic>[],
      'url': 'https://bgm.tv/subject/${pick['id']}',
      'matchScore': jsNumber((_min1(score) * 100).roundToDouble() / 100),
      'matchQuery': query,
      'needConfirm': score < 0.85 || (!confNum.isNaN && confNum < 0.8),
      'ai': {
        'confidence': ?confidence,
        'reason': _firstTruthy([info['reason'], '']),
        'media_type': _firstTruthy([info['media_type'], '']),
        'evidence_urls': _firstTruthy([info['evidence_urls'], <dynamic>[]]),
      },
      'episodes': ?eps,
    };
    store.writeMeta(meta);
    _log(
      '[AI] 匹配：${show.title} → ${meta[show.id]['title']}'
      '（${pick['id']}，${score.toStringAsFixed(2)}，$query）'
      '${cover != null ? ' ✓' : ''}',
    );
    return true;
  }

  String _showLabel(Show s) =>
      (s.displayTitle != null && s.displayTitle!.isNotEmpty)
      ? s.displayTitle!
      : s.title;

  /// AI 智能匹配（只生成候选，不写入 meta）：逐部让 AI 分析片名、检索 Bangumi（必要时联网补充），
  /// 返回候选列表供界面统一确认后再应用。
  Future<Map<String, dynamic>> aiProposeMatches(
    List<Show> shows, {
    void Function(int done, int total, String current)? onProgress,
    bool Function()? cancelled,
  }) async {
    if (!ai.enabled) {
      return {
        'ok': false,
        'error': 'AI 未启用，请先到「AI 扫描」页配置并启用',
        'proposals': <dynamic>[],
        'skipped': <dynamic>[],
      };
    }
    final proposals = <Map<String, dynamic>>[];
    final skipped = <Map<String, dynamic>>[];
    var done = 0;
    for (final s in shows) {
      if (cancelled?.call() == true) break;
      onProgress?.call(done, shows.length, _showLabel(s));
      if (cancelled?.call() == true) break;
      done++;
      try {
        final r = await _proposeOne(s, cancelled: cancelled);
        if (cancelled?.call() == true) break;
        final p = r.proposal;
        if (p == null) {
          skipped.add({
            'showId': s.id,
            'title': _showLabel(s),
            'reason': r.skipReason ?? '没有找到合适的 Bangumi 候选',
          });
        } else {
          proposals.add(p);
        }
      } catch (e) {
        skipped.add({
          'showId': s.id,
          'title': _showLabel(s),
          'reason': _errText(e),
        });
      }
      if (cancelled?.call() == true) break;
      await _delay(const Duration(milliseconds: 200));
    }
    onProgress?.call(done, shows.length, '');
    return {
      'ok': true,
      'total': shows.length,
      'analyzed': done,
      'cancelled': cancelled?.call() == true,
      'proposals': proposals,
      'skipped': skipped,
    };
  }

  /// 修正匹配面板的「AI 联网搜索」：对单个条目联网核实片名并在 Bangumi 找候选。
  Future<Map<String, dynamic>> aiSearchShow(
    Show s, {
    bool Function()? cancelled,
  }) async {
    if (!ai.enabled) {
      return {'ok': false, 'error': 'AI 未启用，请先到「AI 扫描」页配置并启用'};
    }
    if (_resolveRunning || _classifyRunning) {
      return {'ok': false, 'error': '其他 AI 任务进行中，请稍候'};
    }
    _resolveRunning = true;
    try {
      final r = await _proposeOne(s, cancelled: cancelled, webFirst: true);
      if (cancelled?.call() == true) {
        return {'ok': false, 'error': '已取消'};
      }
      final p = r.proposal;
      if (p == null) {
        return {
          'ok': false,
          'error': r.skipReason ?? 'AI 没有找到合适的 Bangumi 候选，可尝试修改关键词手动搜索',
        };
      }
      return {
        'ok': true,
        'showId': s.id,
        'candidates': p['candidates'],
        'ai': p['ai'],
      };
    } finally {
      _resolveRunning = false;
    }
  }

  /// 用 AI 联网核实作品正式名与 Bangumi 搜索词。
  /// `deepseek-flash` 走内置 `deepseek_web_search`（不单独计费）；
  /// 其他模型回退到旧的独立搜索 + 网页提取路径。
  Future<
    ({
      List<String> queries,
      double confidence,
      Map<String, dynamic> info,
      List<String> titles,
    })?
  >
  _webRefine(
    Show s,
    Map<String, dynamic> ctx,
    AiTitleAnalysis analysis, {
    bool Function()? cancelled,
  }) async {
    if (ai.supportsBuiltinWebSearch) {
      final webInfo = await ai.normalizeTitle(ctx, webSearch: true);
      if (cancelled?.call() == true) return null;
      if (webInfo == null) return null;
      return (
        queries: _dedupeTruthy([
          ...webInfo.searchQueries,
          webInfo.titleCn,
          webInfo.titleJp,
          webInfo.specificTitle,
        ]).take(5).toList(),
        confidence: webInfo.confidence,
        info: webInfo.toInfoMap(),
        titles: _dedupeTruthy([
          webInfo.titleCn,
          webInfo.titleJp,
          webInfo.specificTitle,
          webInfo.seriesTitle,
        ]),
      );
    }
    final webQuery = analysis.searchQueries.isNotEmpty
        ? analysis.searchQueries.first
        : '${s.title} 动画';
    final results = await ai.search(webQuery, count: 5, needContent: true);
    if (cancelled?.call() == true) return null;
    if (results.isEmpty) return null;
    final webInfo = await ai.extractFromWeb(ctx, results);
    if (cancelled?.call() == true) return null;
    if (webInfo == null) return null;
    return (
      queries: _dedupeTruthy([
        ...webInfo.searchQueries,
        webInfo.titleCn,
        webInfo.titleJp,
      ]).take(5).toList(),
      confidence: webInfo.confidence,
      info: webInfo.toInfoMap(),
      titles: _dedupeTruthy([webInfo.titleCn, webInfo.titleJp]),
    );
  }

  Future<({Map<String, dynamic>? proposal, String? skipReason})> _proposeOne(
    Show s, {
    bool Function()? cancelled,
    bool webFirst = false,
  }) async {
    const stopped = (proposal: null, skipReason: null);
    final ctx = aiShowContext(s);
    final initialWeb = webFirst && ai.supportsBuiltinWebSearch;
    AiTitleAnalysis? analysis;
    try {
      analysis = await ai.normalizeTitle(ctx, webSearch: initialWeb);
    } catch (e) {
      _log('[AI] 片名分析失败（${s.title}）：${_errText(e)}');
    }
    if (cancelled?.call() == true) return stopped;
    final confident = analysis != null && analysis.confidence >= 0.75;
    final orderLabel = s.orderLabel ?? '';
    final isMovieCard = RegExp(r'剧场版|劇場版').hasMatch(orderLabel);
    final movieNames = s.episodes
        .where((e) => e.kind == 'movie')
        .map((e) => e.name)
        .join(' ');
    final movieParts = RegExp(
      r'前編|後編|前篇|后篇|新編|新篇',
    ).allMatches(movieNames).map((m) => m.group(0)!).toSet();
    if (isMovieCard && movieParts.length > 1) return stopped;

    final cands = <int, Map<String, dynamic>>{};
    // 联网/网页核实出的正式片名也参与候选打分，避免本地乱码目录名把正确候选滤掉。
    final weightTitles = <String>[s.title];
    void addWeightTitles(Iterable<String> ts) {
      for (final t in ts) {
        final v = t.trim();
        if (v.isNotEmpty && !weightTitles.contains(v)) weightTitles.add(v);
      }
    }

    if (initialWeb && analysis != null) {
      addWeightTitles([
        analysis.titleCn,
        analysis.titleJp,
        analysis.specificTitle,
        analysis.seriesTitle,
      ]);
    }
    double scoreOf(Map<String, dynamic> c) => (c['score'] as num).toDouble();
    double bestScore() => cands.isEmpty
        ? 0.0
        : cands.values.map(scoreOf).reduce((a, b) => a > b ? a : b);

    void addCandidates(List<Map<String, dynamic>> list, String q) {
      for (final item in list) {
        final idRaw = item['id'];
        final id = idRaw is num
            ? idRaw.toInt()
            : int.tryParse('$idRaw') ?? 0;
        if (id == 0) continue;
        final ref = BgmSubjectRef(
          id: idRaw,
          name: item['name'] is String ? item['name'] as String : null,
          nameCn: item['name_cn'] is String ? item['name_cn'] as String : null,
        );
        var sc = 0.0;
        for (final t in weightTitles) {
          final v = candidateScore(t, ref);
          if (v > sc) sc = v;
        }
        if (sc < 0.45) continue;
        final prev = cands[id];
        if (prev != null && scoreOf(prev) >= sc) continue;
        cands[id] = {
          ...BangumiMatchService.searchResultItem(item),
          'bgmId': id,
          'score': (_min1(sc) * 100).roundToDouble() / 100,
          'query': q,
        };
      }
    }

    var searched = false;
    var networkOk = false;
    final queries = confident
        ? _dedupeTruthy([
            ...analysis.searchQueries,
            s.subTitle,
            s.title,
          ]).take(6).toList()
        : _dedupeTruthy([s.title, s.subTitle]).take(3).toList();
    for (final q in queries) {
      if (cancelled?.call() == true) return stopped;
      searched = true;
      final found = await net.searchSubjects(q);
      if (found.networkOk) networkOk = true;
      final list = found.list;
      if (list.isEmpty) continue;
      addCandidates(list, q);
      if (bestScore() >= 0.78) break;
    }

    // Bangumi 搜索没有高把握结果时，用 AI 联网搜索再补一轮候选。
    if (bestScore() < 0.78 && analysis != null && !initialWeb) {
      try {
        final refined = await _webRefine(s, ctx, analysis, cancelled: cancelled);
        if (cancelled?.call() == true) return stopped;
        if (refined != null && refined.confidence >= 0.75) {
          addWeightTitles(refined.titles);
          for (final q in refined.queries) {
            if (cancelled?.call() == true) return stopped;
            searched = true;
            final found = await net.searchSubjects(q);
            if (found.networkOk) networkOk = true;
            final list = found.list;
            if (list.isEmpty) continue;
            addCandidates(list, 'ai-web:$q');
            if (bestScore() >= 0.8) break;
          }
        }
      } catch (e) {
        _log('[AI] 联网搜索失败（${s.title}）：${_errText(e)}');
      }
    }

    if (cands.isEmpty) {
      return (
        proposal: null,
        skipReason: searched && !networkOk
            ? 'Bangumi 搜索网络不可用，请检查网络或代理后重试'
            : null,
      );
    }
    final sorted = cands.values.toList()
      ..sort((a, b) => scoreOf(b).compareTo(scoreOf(a)));
    final top = sorted.take(5).toList();
    return (
      proposal: {
        'showId': s.id,
        'title': _showLabel(s),
        'folderTitle': s.title,
        'dir': s.dir,
        'root': s.root,
        'cover': s.cover,
        'episodes': s.episodes.length,
        'candidates': top,
        'ai': analysis == null
            ? <String, dynamic>{}
            : {
                'confidence': analysis.confidence,
                'reason': analysis.reason,
                'mediaType': analysis.mediaType,
                'searchQueries': analysis.searchQueries,
              },
      },
      skipReason: null,
    );
  }

  /// 对仍然没有 Bangumi 元数据的条目：AI 片名分析 → Bangumi 搜索 → 联网兜底。
  /// 对应 server.js `aiResolveUnmatched`。
  Future<Map<String, dynamic>> aiResolveUnmatched(
    LibraryData? lib,
    Map<String, dynamic> meta, {
    String filter = '',
    int? limit = 6,
    bool dryRun = false,
  }) async {
    if (!ai.enabled || _resolveRunning) return {'ok': false, 'skipped': true};
    store.trackMeta(meta);
    _resolveRunning = true;
    try {
      final lim = (limit == null || limit == 0) ? 6 : (limit < 1 ? 1 : limit);
      final targets = (lib?.shows ?? const <Show>[])
          .where((s) {
            final m = meta[s.id];
            if (m is Map && (jtruthy(m['bgmId']) || jtruthy(m['noresult']))) {
              return false;
            }
            if (filter.isEmpty) return true;
            return jstr(s.title).contains(filter) ||
                jstr(s.seriesTitle).contains(filter);
          })
          .take(lim)
          .toList();

      var analyzed = 0;
      var matched = 0;
      for (final s in targets) {
        final ctx = aiShowContext(s);
        final analysis = await ai.normalizeTitle(ctx);
        // 低置信度不自动写库：宁可留给人工修正
        if (analysis == null || analysis.confidence < 0.75) {
          final confText = analysis != null
              ? analysis.confidence.toStringAsFixed(2)
              : '0';
          _log('[AI] 跳过（分析置信度 $confText）：${s.title}');
          analyzed++;
          continue;
        }
        final orderLabel = s.orderLabel ?? '';
        final isMovieCard = RegExp(r'剧场版|劇場版').hasMatch(orderLabel);
        final isOvaCard = RegExp(r'OVA/SP').hasMatch(orderLabel);
        // 「前篇/后篇/新篇」多部剧场版合并在一张卡：不能硬匹配成其中一部
        final movieNames = s.episodes
            .where((e) => e.kind == 'movie')
            .map((e) => e.name)
            .join(' ');
        final movieParts = RegExp(
          r'前編|後編|前篇|后篇|新編|新篇',
        ).allMatches(movieNames).map((m) => m.group(0)!).toSet();
        if (isMovieCard && movieParts.length > 1) {
          _log('[AI] 跳过多剧场版合集：${s.title}');
          analyzed++;
          continue;
        }
        if (isMovieCard &&
            !const ['movie', 'unknown'].contains(analysis.mediaType)) {
          _log('[AI] 跳过（分析类型 ${analysis.mediaType} 与剧场版卡不符）：${s.title}');
          analyzed++;
          continue;
        }
        if (!isMovieCard &&
            !isOvaCard &&
            analysis.mediaType == 'special') {
          _log('[AI] 跳过（special 不自动匹配普通 TV 卡）：${s.title}');
          analyzed++;
          continue;
        }
        final queries = _dedupeTruthy([
          ...analysis.searchQueries,
          s.subTitle,
          s.title,
        ]).take(6).toList();

        var assigned = false;
        for (final q in queries) {
          final list = await net.splitBgmSearch(q);
          if (list.isEmpty) continue;
          final hit = aiPickFromList(s, q, list);
          if (hit == null || hit.score < 0.78) continue;
          if (dryRun) {
            _log(
              '[AI][dry] ${s.title} → ${_firstTruthy([hit.pick['name_cn'], hit.pick['name']])}'
              '（${hit.pick['id']}，${hit.score.toStringAsFixed(2)}，$q）',
            );
            assigned = true;
            break;
          }
          if (await aiAssignShow(
            s,
            meta,
            hit.pick,
            hit.score,
            q,
            analysis.toInfoMap(),
          )) {
            assigned = true;
            matched++;
            break;
          }
        }

        // Bangumi 仍然没有：用 AI 联网核实正式名再回 Bangumi 搜
        if (!assigned) {
          final refined = await _webRefine(s, ctx, analysis);
          if (refined != null && refined.confidence < 0.75) {
            _log(
              '[AI] 跳过联网结果（置信度 ${refined.confidence.toStringAsFixed(2)}）：${s.title}',
            );
          } else if (refined != null) {
            for (final q in refined.queries) {
              final list = await net.splitBgmSearch(q);
              if (list.isEmpty) continue;
              final hit = aiPickFromList(s, q, list);
              if (hit == null || hit.score < 0.8) continue;
              if (dryRun) {
                _log(
                  '[AI][dry] web ${s.title} → ${_firstTruthy([hit.pick['name_cn'], hit.pick['name']])}'
                  '（${hit.pick['id']}，${hit.score.toStringAsFixed(2)}，$q）',
                );
                assigned = true;
                break;
              }
              if (await aiAssignShow(
                s,
                meta,
                hit.pick,
                hit.score,
                'ai-web:$q',
                refined.info,
              )) {
                assigned = true;
                matched++;
                break;
              }
            }
          }
        }

        analyzed++;
        await _delay(const Duration(milliseconds: 250));
      }
      if (!dryRun) store.writeMeta(meta);
      _log('[AI] 未匹配条目分析完成：$analyzed 条，命中 $matched 条');
      return {
        'ok': true,
        'total': targets.length,
        'analyzed': analyzed,
        'matched': matched,
      };
    } finally {
      _resolveRunning = false;
    }
  }

  Map? _findClassifyShow(Object? showId, List showsRaw) {
    final rawId = jsString(showId).split('#').first;
    for (final s in showsRaw) {
      if (s is Map && jstr(s['id']) == rawId) return s;
    }
    return null;
  }

  List<_ClassifyItem> _collectClassifyItems(
    List showsRaw, {
    required bool force,
    required int limit,
  }) {
    final items = <_ClassifyItem>[];
    final extraMarkRe = RegExp(
      r'特典|menu|メニュー|映像特典|ncop|nced|creditless|(^|[^a-z0-9])(pv|cm)\d{0,2}(?![a-z0-9])|yokoku\d{0,3}|预告|予告',
      caseSensitive: false,
    );
    final movieMarkRe = RegExp(
      r'movie\s*\d|剧场版|劇場版|映画|gekijouban',
      caseSensitive: false,
    );
    for (final sRaw in showsRaw) {
      if (sRaw is! Map) continue;
      final sDir = jstr(sRaw['dir']);
      final eps = sRaw['episodes'] is List
          ? sRaw['episodes'] as List
          : const [];
      for (final epRaw in eps) {
        if (epRaw is! Map) continue;
        final epPath = jstr(epRaw['path']);
        final epFile = jstr(epRaw['file']);
        final full = epPath.isNotEmpty
            ? epPath
            : (epFile.isNotEmpty ? epFile : sDir);
        final dirFull = p.windows.dirname(full);
        final name = jtruthy(epRaw['name'])
            ? jstr(epRaw['name'])
            : p.windows.basename(epFile);
        final relDirs = epFile.isEmpty
            ? <String>[]
            : (epFile.split(RegExp(r'[\\/]+')).toList()..removeLast());
        final promptDir = relDirs.isNotEmpty && relDirs[0].isNotEmpty
            ? relDirs[0]
            : p.windows.basename(dirFull);
        final current = classifyEpisode(
          name,
          dirFull,
          aiClassifyCached: ai.classifyCached,
        );
        final extraMark = extraMarkRe.hasMatch(name);
        final movieMark = movieMarkRe.hasMatch(name);
        final movieDirHint =
            epRaw['num'] == null && movieMarkRe.hasMatch(promptDir);
        final conflict =
            (current == 'movie' && extraMark) ||
            (current == 'movie' && epRaw['num'] != null && !movieMark) ||
            (current == 'main' && extraMark) ||
            (current == 'main' && (movieMark || movieDirHint));
        if (!conflict && !force) continue;
        // 手动指定的分类始终保留，批量 AI 分类（含 force）不覆盖。
        if (ai.isManualClassified(name, dirFull)) continue;
        if (!force && ai.classifyCached(name, dirFull) != null) continue;
        items.add((
          name: name,
          dir: dirFull,
          promptDir: promptDir,
          current: current,
        ));
        if (items.length >= limit) return items;
      }
    }
    return items;
  }

  /// 定位单部番剧里的某一集，并计算与 classifyEpisode / 分类缓存一致的 name 与 dir。
  ({Show show, Episode ep, String name, String dir, String promptDir})?
  _resolveEpisodeTarget(Object? showId, Object? episodePath) {
    final show = store.findShowAny(showId);
    if (show == null) return null;
    String fullOf(Episode e) => e.path.isNotEmpty
        ? e.path
        : (e.file.isNotEmpty ? p.windows.join(show.dir, e.file) : show.dir);
    String norm(String s) => p.windows.normalize(s).toLowerCase();
    final rawPath = jstr(episodePath).trim();
    final wanted = rawPath.isEmpty ? '' : norm(rawPath);
    Episode? ep;
    if (wanted.isNotEmpty) {
      for (final e in show.episodes) {
        if (norm(fullOf(e)) == wanted || norm(e.path) == wanted) {
          ep = e;
          break;
        }
      }
      if (ep == null) {
        for (final e in show.episodes) {
          if (e.file.isNotEmpty && norm(e.file) == wanted) {
            ep = e;
            break;
          }
        }
      }
    }
    if (ep == null) return null;
    final full = fullOf(ep);
    final dir = p.windows.dirname(full);
    final displayName = ep.name.isNotEmpty
        ? ep.name
        : p.windows.basename(ep.file);
    final name = p.windows.basename(displayName);
    final relDirs = ep.file.isEmpty
        ? <String>[]
        : (ep.file.split(RegExp(r'[\\/]+')).toList()..removeLast());
    final promptDir = relDirs.isNotEmpty && relDirs[0].isNotEmpty
        ? relDirs[0]
        : p.windows.basename(dir);
    return (
      show: show,
      ep: ep,
      name: name,
      dir: dir,
      promptDir: promptDir,
    );
  }

  /// 手动指定某一集的分类（立即生效并持久化，不要求启用 AI）。
  Map<String, dynamic> setEpisodeKind(
    Object? showId,
    Object? episodePath,
    Object? kindRaw,
  ) {
    final kind = jstr(kindRaw).trim();
    if (!aiClassifyKinds.contains(kind)) {
      return {'ok': false, 'error': '未知的剧集分类：$kind'};
    }
    final target = _resolveEpisodeTarget(showId, episodePath);
    if (target == null) {
      return {'ok': false, 'error': '找不到该剧集（可能已重新扫描，请刷新页面）'};
    }
    ai.setManualKind(target.name, target.dir, kind);
    _log('[手动] 分类：${target.name} → $kind');
    onLibraryChanged?.call({'at': _clock(), 'ai': 'classify-manual'});
    return {
      'ok': true,
      'showId': target.show.id,
      'name': target.name,
      'kind': kind,
      'manual': true,
    };
  }

  /// 清除某一集的手动/AI 分类缓存，恢复按文件名规则自动判断。
  Map<String, dynamic> clearEpisodeKind(Object? showId, Object? episodePath) {
    final target = _resolveEpisodeTarget(showId, episodePath);
    if (target == null) {
      return {'ok': false, 'error': '找不到该剧集（可能已重新扫描，请刷新页面）'};
    }
    final cleared = ai.clearClassify(target.name, target.dir);
    _log('[分类] 恢复自动判断：${target.name}');
    onLibraryChanged?.call({'at': _clock(), 'ai': 'classify-clear'});
    return {
      'ok': true,
      'showId': target.show.id,
      'name': target.name,
      'cleared': cleared,
    };
  }

  /// 让 AI 单独重新判断某一集；置信度 >= 0.7 时立即覆盖分类并写缓存。
  Future<Map<String, dynamic>> aiReclassifyEpisode(
    Object? showId,
    Object? episodePath,
  ) async {
    if (!ai.enabled) {
      return {'ok': false, 'error': 'AI 未启用，请先到「AI 扫描」页配置并启用'};
    }
    if (_classifyRunning) {
      return {'ok': false, 'error': 'AI 分类正在进行中，请稍候'};
    }
    final target = _resolveEpisodeTarget(showId, episodePath);
    if (target == null) {
      return {'ok': false, 'error': '找不到该剧集（可能已重新扫描，请刷新页面）'};
    }
    _classifyRunning = true;
    try {
      ai.clearLastError();
      final current = target.ep.kind.isNotEmpty
          ? target.ep.kind
          : classifyEpisode(
              target.name,
              target.dir,
              aiClassifyCached: ai.classifyCached,
            );
      final res = await ai.classifyEpisodes([
        {
          'name': target.name,
          'dir': target.dir,
          'promptDir': target.promptDir,
          'current': current,
        },
      ], dryRun: true);
      if (res.isEmpty) {
        final lastError = ai.stats()['lastError'];
        final error = (lastError is String && lastError.isNotEmpty)
            ? lastError
            : 'AI 没有返回有效的分类结果，请稍后重试';
        _log('[AI] 单项分类失败：${target.name}（$error）');
        return {'ok': false, 'error': error};
      }
      final r = res.first;
      final applied = r.confidence >= 0.7;
      final changed = applied && r.kind != current;
      if (applied) {
        ai.setAiKind(
          target.name,
          target.dir,
          r.kind,
          confidence: r.confidence,
          reason: r.reason,
        );
        _log(
          '[AI] 单项分类：${target.name} $current → ${r.kind}'
          '（${r.confidence.toStringAsFixed(2)}，${r.reason}）',
        );
        onLibraryChanged?.call({'at': _clock(), 'ai': 'classify-episode'});
      }
      return {
        'ok': true,
        'showId': target.show.id,
        'name': target.name,
        'current': current,
        'kind': r.kind,
        'confidence': r.confidence,
        'reason': r.reason,
        'applied': applied,
        'changed': changed,
      };
    } finally {
      _classifyRunning = false;
    }
  }

  /// 统计单部番剧里规则拿不准、尚未 AI 分类的文件数（不发请求、不写缓存）。
  Map<String, dynamic> classifyShowPreview(Object? showId) {
    final raw = readJsonFile(paths.libraryFile, null);
    final showsRaw = raw is Map && raw['shows'] is List
        ? raw['shows'] as List
        : const [];
    final sRaw = _findClassifyShow(showId, showsRaw);
    if (sRaw == null) {
      return {'ok': false, 'error': '找不到该条目（可能已重新扫描，请刷新页面）'};
    }
    final eps = sRaw['episodes'];
    final total = eps is List ? eps.length : 0;
    final items = _collectClassifyItems([sRaw], force: false, limit: 120);
    return {'ok': true, 'episodes': total, 'pending': items.length};
  }

  /// 单部番剧的 AI 歧义分类（详情页「更多」入口）。
  Future<Map<String, dynamic>> aiClassifyShow(
    Object? showId, {
    bool force = false,
  }) async {
    if (!ai.enabled) {
      return {'ok': false, 'error': 'AI 未启用，请先到「AI 扫描」页配置并启用'};
    }
    if (_classifyRunning) {
      return {'ok': false, 'error': 'AI 分类正在进行中，请稍候'};
    }
    final raw = readJsonFile(paths.libraryFile, null);
    final showsRaw = raw is Map && raw['shows'] is List
        ? raw['shows'] as List
        : const [];
    final sRaw = _findClassifyShow(showId, showsRaw);
    if (sRaw == null) {
      return {'ok': false, 'error': '找不到该条目（可能已重新扫描，请刷新页面）'};
    }
    final epsRaw = sRaw['episodes'];
    final total = epsRaw is List ? epsRaw.length : 0;
    final items = _collectClassifyItems([sRaw], force: force, limit: 120);
    if (items.isEmpty) {
      return {
        'ok': true,
        'total': total,
        'pending': 0,
        'checked': 0,
        'changed': 0,
        'failed': false,
        'results': <dynamic>[],
      };
    }
    _classifyRunning = true;
    try {
      final results = <Map<String, dynamic>>[];
      var changed = 0;
      for (var i = 0; i < items.length; i += 20) {
        final end = i + 20 > items.length ? items.length : i + 20;
        final batch = items.sublist(i, end);
        final res = await ai.classifyEpisodes([
          for (final it in batch)
            {
              'name': it.name,
              'dir': it.dir,
              'promptDir': it.promptDir,
              'current': it.current,
            },
        ]);
        for (final r in res) {
          final idx = r.i - 1;
          if (idx < 0 || idx >= batch.length) continue;
          final it = batch[idx];
          final applied = r.confidence >= 0.7;
          final diff = applied && r.kind != it.current;
          if (diff) {
            changed++;
            _log(
              '[AI] 分类修正（${it.promptDir}）：${it.name} ${it.current} → '
              '${r.kind}（${r.confidence.toStringAsFixed(2)}，${r.reason}）',
            );
          }
          results.add({
            'name': it.name,
            'promptDir': it.promptDir,
            'current': it.current,
            'kind': r.kind,
            'confidence': r.confidence,
            'reason': r.reason,
            'applied': applied,
            'changed': diff,
          });
        }
        if (end < items.length) {
          await _delay(const Duration(milliseconds: 200));
        }
      }
      final checked = results.length;
      var failed = false;
      var error = '';
      if (results.isEmpty) {
        failed = true;
        final lastError = ai.stats()['lastError'];
        error = (lastError is String && lastError.isNotEmpty)
            ? lastError
            : 'AI 没有返回有效的分类结果，请稍后重试';
      } else {
        ai.flush();
        onLibraryChanged?.call({'at': _clock(), 'ai': 'classify-show'});
      }
      _log('[AI] 单部歧义分类：检查 $checked 个，修正 $changed 个');
      return {
        'ok': true,
        'total': total,
        'pending': items.length,
        'checked': checked,
        'changed': changed,
        'failed': failed,
        if (failed) 'error': error,
        'results': results,
      };
    } finally {
      _classifyRunning = false;
    }
  }

  /// 对规则拿不准的文件（剧场版/特典/预告/菜单等）批量做 AI 分类。
  /// 对应 server.js `aiClassifyPass`。
  Future<Map<String, dynamic>> aiClassifyPass({
    int limit = 120,
    bool force = false,
    bool dryRun = false,
  }) async {
    if (!ai.enabled || _classifyRunning) return {'ok': false, 'skipped': true};
    _classifyRunning = true;
    try {
      final raw = readJsonFile(paths.libraryFile, null);
      final showsRaw = raw is Map && raw['shows'] is List
          ? raw['shows'] as List
          : const [];
      final items = _collectClassifyItems(showsRaw, force: force, limit: limit);

      var checked = 0;
      var changed = 0;
      for (var i = 0; i < items.length; i += 20) {
        final end = i + 20 > items.length ? items.length : i + 20;
        final batch = items.sublist(i, end);
        final res = await ai.classifyEpisodes([
          for (final it in batch)
            {
              'name': it.name,
              'dir': it.dir,
              'promptDir': it.promptDir,
              'current': it.current,
            },
        ], dryRun: dryRun);
        if (dryRun) {
          for (final r in res) {
            final idx = r.i - 1;
            if (idx < 0 || idx >= batch.length) continue;
            final it = batch[idx];
            _log(
              '[AI][dry] 分类 ${it.name}（${it.promptDir}）当前 ${it.current} → '
              '${r.kind}（${r.confidence.toStringAsFixed(2)}，${r.reason}）',
            );
          }
          checked += batch.length;
          continue;
        }
        for (final r in res) {
          final idx = r.i - 1;
          if (idx < 0 || idx >= batch.length) continue;
          final it = batch[idx];
          if (r.confidence < 0.7) continue;
          if (r.kind != it.current) {
            changed++;
            _log(
              '[AI] 分类修正：${it.name}（${it.promptDir}）${it.current} → '
              '${r.kind}（${r.confidence.toStringAsFixed(2)}，${r.reason}）',
            );
          }
        }
        checked += batch.length;
        if (checked % 40 == 0) _log('[AI] 分类进度 $checked/${items.length}');
        await _delay(const Duration(milliseconds: 200));
      }
      if (!dryRun && items.isNotEmpty) {
        ai.flush();
        onLibraryChanged?.call({'at': _clock(), 'ai': 'classify'});
      }
      _log('[AI] 歧义文件分类完成：$checked 个，修正 $changed 个');
      return {
        'ok': true,
        'total': items.length,
        'checked': checked,
        'changed': changed,
      };
    } finally {
      _classifyRunning = false;
    }
  }
}

double _min1(double v) => v > 1 ? 1 : v;

String _errText(Object e) {
  final s = e.toString();
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}

Object? _firstTruthy(List<Object?> values) {
  for (var i = 0; i + 1 < values.length; i++) {
    if (jtruthy(values[i])) return values[i];
  }
  return values.isEmpty ? null : values.last;
}

String? _imageUrl(Map? x) {
  if (x == null) return null;
  final images = x['images'];
  if (images is! Map) return null;
  final v = _firstTruthy([
    images['large'],
    images['common'],
    images['medium'],
    null,
  ]);
  return (v is String && v.isNotEmpty) ? v : null;
}
