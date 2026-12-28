import 'package:path/path.dart' as p;

import '../bangumi/episode_titles.dart';
import '../json_store.dart';
import '../matching/episode_rules.dart';
import '../matching/title_match.dart';
import '../models.dart';
import '../progress/progress.dart';
import '../scanning/scanner.dart' show dirKey;
import '../text/collation.dart';
import '../text/js.dart';

int _numCompare(num a, num b) => a < b ? -1 : (a > b ? 1 : 0);

const Map<String, int> _cnDigits = {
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

int _cnOrNumber(String v) {
  final cn = _cnDigits[v];
  if (cn != null) return cn;
  return int.tryParse(v) ?? 0;
}

/// 重算一个条目的统计（正片/特典数、已看、最近观看、接着看）。对应 server.js `computeShowStats`。
Show computeShowStats(Show s) {
  var primary = s.episodes.where((e) => e.kind == 'main').toList();
  if (primary.isEmpty) primary = s.episodes.where((e) => e.kind == 'movie').toList();
  if (primary.isEmpty) primary = List<Episode>.of(s.episodes);
  final numSet = <num?>{for (final e in primary) e.num};
  if (primary.length > 3 && numSet.length == 1 && primary.first.num != null) {
    for (final e in primary) {
      e.num = null;
    }
  }
  s.primaryCount = primary.length;
  s.extraCount = s.episodes.length - primary.length;
  s.watchedCount = primary.where((e) => e.watched).length;
  s.finishedCount = primary.where((e) => e.finished).length;
  num lastAt = 0;
  for (final e in s.episodes) {
    final a = e.at;
    if (a != null && a > lastAt) lastAt = a;
  }
  s.lastAt = lastAt;
  final watched = primary.where((e) => e.watched).toList();
  final withAt = watched.where((e) => e.at != null && e.at != 0).toList();
  stableSort(withAt, (a, b) => _numCompare(b.at ?? 0, a.at ?? 0));
  if (withAt.isNotEmpty) {
    s.current = withAt.first;
  } else if (s.watchedCount > 0) {
    Episode? next;
    for (final e in primary) {
      if (!e.watched) {
        next = e;
        break;
      }
    }
    s.current = next;
  } else {
    s.current = null;
  }
  return s;
}

class _SubCluster {
  _SubCluster({
    required this.clean,
    required this.movie,
    required this.order,
    required this.isBase,
  });

  String clean;
  final bool movie;
  int order;
  final bool isBase;
  final List<Episode> episodes = [];
  bool removed = false;
}

final RegExp _subNormStrip = RegExp(
  r'[\s\-_·・，,。.：:；;／/\\（）()\[\]【】《》<>「」『』]',
);
final RegExp _seasonMarkRe = RegExp(
  r'第[一二三四五六七八九十\d]+季|[Ss]\d{1,2}(?![0-9])|Season\s*\d+|剧场版|劇場版',
);
final RegExp _cjkRe = RegExp(r'[一-鿿]');
final RegExp _latin3Re = RegExp(r'[a-z]{3,}', caseSensitive: false);
final RegExp _versionDirRe = RegExp(r'字幕组|字幕社|压制组|招募|合集|全集|字幕', caseSensitive: false);
final RegExp _orderCnRe = RegExp(r'第([一二三四五六七八九十\d]+)季');
final RegExp _orderSnRe = RegExp(r'[Ss](\d{1,2})(?![0-9])|Season\s*(\d{1,2})', caseSensitive: false);
final RegExp _orderLeadRe = RegExp(r'^\((\d+)\)');
final RegExp _orderTailRe = RegExp(r'(?:^|[\s_\-])(\d{1,2})(?=[\s_\-\[\]\.]|$)');
final RegExp _cjkChunksRe = RegExp(r'[一-鿿]+');
final RegExp _latinTokenRe = RegExp(r'[a-z0-9]{3,}');
final RegExp _genericGroupRe = RegExp(
  r'^(TV|SP|SPs|OVA|OAD|Movie|Movies|Specials?|Extras?|特典|剧场版|劇場版|合集|全集|正片|第[一二三四五六七八九十\d]+[季部]|[Ss]eason\s*\d+|[Ss]\d{1,2})$',
  caseSensitive: false,
);
final RegExp _titleCleanNoiseRe = RegExp(r'招募|合集|全集|字幕组|字幕社|压制组', caseSensitive: false);

int _subOrderOf(String key) {
  final cn = _orderCnRe.firstMatch(key);
  if (cn != null) return _cnOrNumber(cn.group(1)!);
  final sn = _orderSnRe.firstMatch(key);
  if (sn != null) {
    final v = sn.group(1) ?? sn.group(2) ?? '';
    return int.tryParse(v) ?? 0;
  }
  final lead = _orderLeadRe.firstMatch(key);
  if (lead != null) return int.parse(lead.group(1)!);
  final tail = _orderTailRe.firstMatch(key);
  if (tail != null) return int.parse(tail.group(1)!);
  return 0;
}

/// 同一番剧目录下按一级子目录拆条目。对应 server.js `splitBySubdirs`。
List<Show> splitBySubdirs(List<Show> shows) {
  String norm(String? t) => jstr(t).toLowerCase().replaceAll(_subNormStrip, '');
  bool hasSeasonMark(String t) => _seasonMarkRe.hasMatch(t);
  bool isCJK(String? t) => _cjkRe.hasMatch(jstr(t));
  bool isMovieGroup(List<Episode> eps) =>
      eps.any((e) => e.kind == 'movie') &&
      eps.every((e) => const ['movie', 'extra', 'oped', 'pv', 'ova'].contains(e.kind));
  String extraOf(String longer, String shorter) =>
      longer.contains(shorter) ? longer.replaceFirst(shorter, '').trim() : '';

  final out = <Show>[];
  for (final s in shows) {
    final groups = <String, List<Episode>>{};
    for (final ep in s.episodes) {
      final key = ep.subdir;
      groups.putIfAbsent(key, () => []).add(ep);
    }
    int mainCount(List<Episode> eps) =>
        eps.where((e) => e.kind == 'main' || e.kind == 'movie').length;
    final mainGroups = groups.entries
        .where(
          (g) =>
              mainCount(g.value) >= 2 ||
              g.value.any((e) => e.kind == 'movie'),
        )
        .toList();
    stableSort(mainGroups, (a, b) {
      final oa = _subOrderOf(a.key), ob = _subOrderOf(b.key);
      if (oa != ob) return oa - ob;
      return ZhNumericCollator.compare(a.key, b.key);
    });
    if (mainGroups.length < 2) {
      out.add(s);
      continue;
    }

    final clusters = <_SubCluster>[];
    for (final g in mainGroups) {
      final key = g.key;
      final eps = g.value;
      final clean = key.isNotEmpty ? cleanTitle(key) : s.title;
      final movie = isMovieGroup(eps);
      _SubCluster? target;
      for (final c in clusters) {
        if (c.movie != movie) continue;
        if (clean.isEmpty || c.clean.isEmpty) {
          target = c;
          break;
        }
        if (_versionDirRe.hasMatch(clean)) {
          target = c;
          break;
        }
        if (norm(clean) == norm(c.clean)) {
          target = c;
          break;
        }
        if (hasSeasonMark(clean) || hasSeasonMark(c.clean)) continue;
        final e1 = extraOf(clean, c.clean);
        final e2 = extraOf(c.clean, clean);
        if (e1.isNotEmpty && isCJK(c.clean) && _latin3Re.hasMatch(e1)) {
          target = c;
          break;
        }
        if (e2.isNotEmpty && isCJK(clean) && _latin3Re.hasMatch(e2)) {
          target = c;
          break;
        }
      }
      if (target == null) {
        target = _SubCluster(
          clean: clean,
          movie: movie,
          order: _subOrderOf(key),
          isBase: key.isEmpty || clean == s.title,
        );
        clusters.add(target);
      }
      target.episodes.addAll(eps);
      final order = _subOrderOf(key);
      if (target.order == 0 && order > 0) target.order = order;
      if (target.clean.isEmpty ||
          (clean.isNotEmpty && clean.length < target.clean.length)) {
        target.clean = clean;
      }
    }

    Set<num> epNums(_SubCluster c) => {
      for (final e in c.episodes)
        if (e.kind == 'main' && e.num != null) e.num!,
    };
    _SubCluster? base;
    for (final c in clusters) {
      if (c.isBase && !c.movie) {
        base = c;
        break;
      }
    }
    if (base != null) {
      final bn = epNums(base);
      for (final c in clusters) {
        if (identical(c, base) || c.movie) continue;
        final cn = epNums(c);
        var inter = 0;
        for (final n in cn) {
          if (bn.contains(n)) inter++;
        }
        final unionRaw = bn.length + cn.length - inter;
        final union = unionRaw == 0 ? 1 : unionRaw;
        if (inter / union >= 0.7) {
          base.episodes.addAll(c.episodes);
          c.removed = true;
        }
      }
    }
    final finalClusters = clusters.where((c) => !c.removed).toList();
    if (finalClusters.length < 2) {
      out.add(s);
      continue;
    }
    final mainKeys = {for (final g in mainGroups) g.key};

    Set<String> cjkBigrams(String t) {
      final set = <String>{};
      for (final m in _cjkChunksRe.allMatches(t)) {
        final chunk = m.group(0)!;
        for (var i = 0; i + 1 < chunk.length; i++) {
          set.add(chunk.substring(i, i + 2));
        }
      }
      return set;
    }

    Set<String> latinTokens(String t) => _latinTokenRe
        .allMatches(t.toLowerCase())
        .map((m) => m.group(0)!)
        .where((w) => !const ['the', 'and', 'movie', 'season'].contains(w))
        .toSet();

    bool genericGroup(String t) => _genericGroupRe.hasMatch(t.trim());

    bool relatedTitle(String a, String b) {
      final na = norm(a), nb = norm(b);
      if (na.isEmpty || nb.isEmpty) return true;
      if (genericGroup(a) || genericGroup(b)) return true;
      if (na == nb || na.contains(nb) || nb.contains(na)) return true;
      if (hasSeasonMark(a) && hasSeasonMark(b)) return true;
      final la = latinTokens(a), lb = latinTokens(b);
      for (final w in la) {
        if (lb.contains(w)) return true;
      }
      final ca = cjkBigrams(a), cb = cjkBigrams(b);
      for (final w in ca) {
        if (cb.contains(w)) return true;
      }
      return false;
    }

    var unrelatedAll = true;
    for (var i = 0; i < finalClusters.length && unrelatedAll; i++) {
      for (var j = 0; j < i; j++) {
        if (relatedTitle(finalClusters[i].clean, finalClusters[j].clean)) {
          unrelatedAll = false;
          break;
        }
      }
    }

    if (unrelatedAll) {
      Show? firstIndependent;
      for (var i = 0; i < finalClusters.length; i++) {
        final c = finalClusters[i];
        final clean = c.clean;
        final sub = s.clone(
          id: '${s.id}#I${i + 1}',
          clearMetaKey: true,
          clearInheritMetaKey: true,
          clearSeasonLabel: true,
          seasonIndex: 0,
          orderLabel: '',
          clearSubTitle: clean.isEmpty,
          subTitle: clean.isEmpty ? null : clean,
          seriesTitle: clean.isEmpty ? s.title : clean,
          subdirSplit: true,
          independent: true,
          title: clean.isEmpty ? s.title : clean,
          episodes: c.episodes,
        );
        computeShowStats(sub);
        out.add(sub);
        firstIndependent ??= sub;
      }
      final extras = s.episodes.where((ep) => !mainKeys.contains(ep.subdir)).toList();
      if (firstIndependent != null && extras.isNotEmpty) {
        firstIndependent.episodes = [...firstIndependent.episodes, ...extras];
        computeShowStats(firstIndependent);
      }
      continue;
    }

    final orderKind = mainGroups.any(
      (g) => RegExp(
        r'第[一二三四五六七八九十\d]+季|[Ss]\d{1,2}(?![0-9])|Season\s*\d+',
      ).hasMatch(g.key),
    )
        ? '季'
        : '部';
    Show? first;
    var partSeq = 0;
    for (var i = 0; i < finalClusters.length; i++) {
      final c = finalClusters[i];
      final clean = c.clean;
      var title = s.title;
      if (_titleCleanNoiseRe.hasMatch(clean)) {
        title = s.title;
      } else if (clean.isNotEmpty && clean != s.title) {
        final rest = clean.startsWith(s.title)
            ? clean.substring(s.title.length).trim()
            : clean;
        title = rest.isNotEmpty ? '${s.title} $rest' : s.title;
      }
      var orderLabel = '';
      var seasonIndex = 0;
      if (c.movie) {
        orderLabel = '剧场版';
      } else if (orderKind == '季') {
        if (c.order > 0) {
          orderLabel = '第${c.order}季';
          seasonIndex = c.order;
        }
      } else {
        partSeq++;
        orderLabel = '第$partSeq部';
        seasonIndex = partSeq;
      }
      final sub = s.clone(
        id: '${s.id}#D${i + 1}',
        metaKey: i == 0 ? s.id : null,
        clearMetaKey: i != 0,
        inheritMetaKey: s.id,
        seasonLabel: clean.isEmpty ? null : clean,
        clearSeasonLabel: clean.isEmpty,
        seasonIndex: seasonIndex,
        orderLabel: orderLabel,
        subTitle: clean.isEmpty ? null : clean,
        clearSubTitle: clean.isEmpty,
        seriesTitle: s.title,
        subdirSplit: true,
        title: title,
        episodes: c.episodes,
      );
      computeShowStats(sub);
      out.add(sub);
      first ??= sub;
    }
    final extras = s.episodes.where((ep) => !mainKeys.contains(ep.subdir)).toList();
    if (first != null && extras.isNotEmpty) {
      first.episodes = [...first.episodes, ...extras];
      computeShowStats(first);
    }
  }
  return out;
}

final RegExp _fsExtRe = RegExp(r'\.[^.]+$');
final RegExp _fsLeadBracketRe = RegExp(r'^(?:\[[^\]]*\]\s*)+');
final RegExp _fsTitle1Re = RegExp(r'^(.+?)\s*\[(\d{1,3})(?:v\d+)?\]');
final RegExp _fsTitle2Re = RegExp(r'^(.+?)[\s._-]+(\d{1,3})(?:v\d+)?(?:\s|$)');
final RegExp _fsNormStrip = RegExp(r'[^a-z0-9぀-ヿ一-鿿]');
final RegExp _fsArcRe = RegExp(r'物语|monogatari', caseSensitive: false);

String _fileTitle(String name) {
  var t = jstr(name).replaceFirst(_fsExtRe, '');
  t = t.replaceFirst(_fsLeadBracketRe, '');
  var m = _fsTitle1Re.firstMatch(t);
  m ??= _fsTitle2Re.firstMatch(t);
  if (m == null) return '';
  return m
      .group(1)!
      .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
      .replaceAll(RegExp(r'[._]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceFirst(RegExp(r'[-–—~]+$'), '')
      .trim();
}

String _fsNorm(String? t) => jstr(t).toLowerCase().replaceAll(_fsNormStrip, '');

/// 同一发布目录里混了两部不同的番：按文件名里的系列名再拆一层。
/// 对应 server.js `splitByFileSeries`。
List<Show> splitByFileSeries(List<Show> shows) {
  bool sameSeries(String a, String b) {
    final na = _fsNorm(a), nb = _fsNorm(b);
    if (na.isEmpty || nb.isEmpty) return true;
    return na == nb || na.contains(nb) || nb.contains(na);
  }

  final out = <Show>[];
  for (final s in shows) {
    final mains = s.episodes
        .where((e) => e.kind == 'main' && e.num != null)
        .toList();
    if (mains.length < 4) {
      out.add(s);
      continue;
    }
    final groups = <String, ({String title, List<Episode> episodes})>{};
    var titled = 0;
    for (final ep in mains) {
      final title = _fileTitle(ep.name);
      if (title.isEmpty) continue;
      titled++;
      final key = _fsNorm(title);
      final g = groups.putIfAbsent(key, () => (title: title, episodes: []));
      g.episodes.add(ep);
    }
    if (titled < mains.length * 0.8) {
      out.add(s);
      continue;
    }
    final clusters = <({String title, List<Episode> episodes})>[];
    final small = <({String title, List<Episode> episodes})>[];
    for (final g in groups.values) {
      if (g.episodes.length < 2) {
        small.add(g);
        continue;
      }
      ({String title, List<Episode> episodes})? target;
      for (final c in clusters) {
        if (sameSeries(c.title, g.title)) {
          target = c;
          break;
        }
      }
      if (target != null) {
        target.episodes.addAll(g.episodes);
      } else {
        clusters.add((title: g.title, episodes: [...g.episodes]));
      }
    }
    if (clusters.length < 2) {
      out.add(s);
      continue;
    }
    final sortedClusters = List.of(clusters);
    stableSort(
      sortedClusters,
      (a, b) => b.episodes.length.compareTo(a.episodes.length),
    );
    final biggest = sortedClusters.first;
    for (final g in small) {
      biggest.episodes.addAll(g.episodes);
    }
    final parentSeries = (jtruthy(s.seriesTitle) ? s.seriesTitle! : s.title).trim();
    final used = <String>{
      for (final c in clusters)
        for (final e in c.episodes) e.path.isNotEmpty ? e.path : e.file,
    };
    final extras = s.episodes
        .where((e) => !used.contains(e.path.isNotEmpty ? e.path : e.file))
        .toList();
    final firstOutIndex = out.length;
    for (var ci = 0; ci < clusters.length; ci++) {
      final c = clusters[ci];
      final arcOfParent =
          _fsArcRe.hasMatch(parentSeries) && _fsArcRe.hasMatch(c.title);
      final sub = s.clone(
        id: '${s.id}#F${ci + 1}',
        clearMetaKey: true,
        clearInheritMetaKey: true,
        clearSeasonLabel: true,
        seasonIndex: 0,
        orderLabel: '',
        subTitle: c.title,
        seriesTitle: arcOfParent ? parentSeries : c.title,
        subdirSplit: true,
        fileSplit: true,
        independent: true,
        title: c.title,
        episodes: [...c.episodes],
      );
      computeShowStats(sub);
      out.add(sub);
    }
    for (final ep in extras) {
      final key = _fsNorm(ep.name);
      var targetIdx = clusters.indexWhere((c) => key.contains(_fsNorm(c.title)));
      if (targetIdx < 0) targetIdx = clusters.indexOf(biggest);
      final sub = out[firstOutIndex + targetIdx];
      sub.episodes.add(ep);
      computeShowStats(sub);
    }
  }
  return out;
}

/// TV 与剧场版/OVA 分开。对应 server.js `splitByKind`。
List<Show> splitByKind(List<Show> shows) {
  final out = <Show>[];
  for (final s in shows) {
    final main = s.episodes.where((e) => e.kind == 'main').toList();
    final movies = s.episodes.where((e) => e.kind == 'movie').toList();
    final ovas = s.episodes.where((e) => e.kind == 'ova').toList();
    final rest = s.episodes
        .where((e) => !const ['main', 'movie', 'ova'].contains(e.kind))
        .toList();
    final series = jtruthy(s.seriesTitle) ? s.seriesTitle! : s.title;
    if (main.isNotEmpty && movies.isNotEmpty) {
      final tv = s.clone(episodes: [...main, ...rest]);
      computeShowStats(tv);
      out.add(tv);
      final mv = s.clone(
        id: '${s.id}#M',
        clearMetaKey: true,
        clearInheritMetaKey: true,
        kindSplit: true,
        subdirSplit: false,
        title: '$series 剧场版',
        seriesTitle: series,
        orderLabel: '剧场版',
        clearSeasonLabel: true,
        episodes: movies,
      );
      computeShowStats(mv);
      out.add(mv);
      continue;
    }
    if (main.isNotEmpty && ovas.length >= 2) {
      final tv = s.clone(episodes: [...main, ...rest]);
      computeShowStats(tv);
      out.add(tv);
      final ov = s.clone(
        id: '${s.id}#O',
        clearMetaKey: true,
        clearInheritMetaKey: true,
        kindSplit: true,
        subdirSplit: false,
        title: '$series OVA/SP',
        seriesTitle: series,
        orderLabel: 'OVA/SP',
        clearSeasonLabel: true,
        episodes: ovas,
      );
      computeShowStats(ov);
      out.add(ov);
      continue;
    }
    out.add(s);
  }
  return out;
}

final RegExp _vsOrderCnRe = RegExp(r'第\s*([一二三四五六七八九十\d]+)\s*[季部]');
final RegExp _vsOrderSnRe = RegExp(r'[Ss](\d{1,2})(?![0-9])|Season\s*(\d{1,2})', caseSensitive: false);
final RegExp _vsVersionishRe = RegExp(
  r'合集|全集|招募|字幕|Fin|Plus|TV\+?剧场版',
  caseSensitive: false,
);
final RegExp _vsNormTheatricalRe = RegExp(r'剧场版|劇場版|OVA/?SP', caseSensitive: false);
final RegExp _vsNormPunctRe = RegExp(r'[\s\p{P}\p{S}]', unicode: true);
final RegExp _vsSpecialOrderRe = RegExp(r'剧场版|OVA/SP');
final RegExp _vsCleanTitleRe = RegExp(r'招募|合集|字幕组', caseSensitive: false);

String _vsNormTitle(String? t) => jstr(t)
    .replaceAll(_vsNormTheatricalRe, '')
    .replaceAll(_vsNormPunctRe, '')
    .toLowerCase();

int _mergeSeasonNum(Show s) {
  final si = s.seasonIndex;
  if (si != null && si > 0) return si;
  final t = jtruthy(s.orderLabel)
      ? s.orderLabel!
      : (jtruthy(s.seasonLabel) ? s.seasonLabel! : '');
  final cn = _vsOrderCnRe.firstMatch(t);
  if (cn != null) return _cnOrNumber(cn.group(1)!);
  final sn = _vsOrderSnRe.firstMatch(t);
  if (sn != null) {
    final v = sn.group(1) ?? sn.group(2) ?? '';
    return int.tryParse(v) ?? 0;
  }
  return 0;
}

String _versionEpisodeKey(Episode e) {
  final rel = (e.file.isNotEmpty ? e.file : e.path).trim().toLowerCase();
  if (rel.isNotEmpty) return rel;
  return e.name.trim().toLowerCase();
}

/// 同一系列、同一季的多个版本（字幕组/合集）按集号重叠合并成一张卡。
/// 对应 server.js `mergeVersionShows`。
List<Show> mergeVersionShows(List<Show> shows) {
  Set<num> nums(Show show) => {
    for (final e in show.episodes)
      if (e.kind == 'main' && e.num != null) e.num!,
  };
  final groups = <String, List<Show>>{};
  for (final s in shows) {
    final series = (jtruthy(s.seriesTitle) ? s.seriesTitle! : s.title).trim();
    final key = '$series\u0001${_mergeSeasonNum(s)}';
    groups.putIfAbsent(key, () => []).add(s);
  }
  final out = <Show>[];
  for (final arr in groups.values) {
    if (arr.length < 2) {
      out.addAll(arr);
      continue;
    }
    final merged = <Show>[];
    for (final s in arr) {
      final sn = nums(s);
      Show? target;
      for (final m in merged) {
        final mn = nums(m);
        var inter = 0;
        for (final n in sn) {
          if (mn.contains(n)) inter++;
        }
        final unionRaw = mn.length + sn.length - inter;
        final union = unionRaw == 0 ? 1 : unionRaw;
        if (inter / union >= 0.6) {
          final ta = _vsNormTitle(m.title), tb = _vsNormTitle(s.title);
          final sameOrVersion =
              ta.isEmpty ||
              tb.isEmpty ||
              ta == tb ||
              ta.contains(tb) ||
              tb.contains(ta) ||
              _vsVersionishRe.hasMatch('${m.title} ${s.title}');
          if (!sameOrVersion) continue;
          target = m;
          break;
        }
        final mo = m.orderLabel ?? '';
        final so = s.orderLabel ?? '';
        if (mo == so &&
            _vsSpecialOrderRe.hasMatch(mo) &&
            _vsNormTitle(m.title).isNotEmpty &&
            _vsNormTitle(m.title) == _vsNormTitle(s.title)) {
          target = m;
          break;
        }
      }
      if (target != null) {
        final seenKeys = {
          for (final e in target.episodes) _versionEpisodeKey(e),
        }..remove('');
        for (final e in s.episodes) {
          final key = _versionEpisodeKey(e);
          if (key.isNotEmpty && seenKeys.contains(key)) continue;
          target.episodes.add(e);
          if (key.isNotEmpty) seenKeys.add(key);
        }
        if (s.title.length < target.title.length &&
            !_vsCleanTitleRe.hasMatch(s.title)) {
          target.title = s.title;
        }
        if (!jtruthy(target.metaKey) && jtruthy(s.metaKey)) {
          target.metaKey = s.metaKey;
          target.metaKeyPresent = true;
          target.inheritMetaKey = s.inheritMetaKey;
          target.inheritMetaKeyPresent = s.inheritMetaKeyPresent;
        }
        computeShowStats(target);
      } else {
        merged.add(s.clone());
      }
    }
    out.addAll(merged);
  }
  return out;
}

final RegExp _ssTitleSeasonRe = RegExp(
  r'(第[一二三四五六七八九十\d]+季|[Ss]\d{1,2}(?![0-9])|\d(?:nd|rd|th)\s*[Ss]eason)',
);
final RegExp _ssSKeyRe = RegExp(r'^S(\d+)$');
final RegExp _ssNonDigitRe = RegExp(r'\D');

/// 按季拆分：同一目录里同时存在"第二季及以上"和第一季的文件时，拆成多个条目。
/// 对应 server.js `splitSeasons`。
List<Show> splitSeasons(List<Show> shows) {
  final out = <Show>[];
  for (final s in shows) {
    if (_ssTitleSeasonRe.hasMatch(s.title)) {
      out.add(s);
      continue;
    }
    final seasons = <String, List<Episode>>{};
    for (final ep in s.episodes) {
      final key = ep.season.isNotEmpty ? ep.season : 'S1';
      seasons.putIfAbsent(key, () => []).add(ep);
    }
    int mainCount(List<Episode> eps) =>
        eps.where((e) => e.kind == 'main' || e.kind == 'movie').length;
    final valid = seasons.entries.where((e) => mainCount(e.value) >= 2).toList();
    final hasLater = valid.any((e) {
      final m = _ssSKeyRe.firstMatch(e.key);
      return m != null && int.parse(m.group(1)!) >= 2;
    });
    if (!hasLater || valid.length < 2) {
      out.add(s);
      continue;
    }
    int seasonKeyNum(String key) {
      final digits = key.replaceAll(_ssNonDigitRe, '');
      return int.tryParse(digits) ?? 0;
    }

    stableSort(valid, (a, b) => seasonKeyNum(a.key) - seasonKeyNum(b.key));
    final series = jtruthy(s.seriesTitle) ? s.seriesTitle! : s.title;
    final titleBase = _titleCleanNoiseRe.hasMatch(s.title) ? series : s.title;
    for (var i = 0; i < valid.length; i++) {
      final key = valid[i].key;
      final eps = valid[i].value;
      final name = seasonCn[key] ?? '${key.replaceFirst('S', '第')}季';
      final sub = s.clone(
        id: '${s.id}#$key',
        metaKey: i == 0 ? s.id : null,
        clearMetaKey: i != 0,
        seasonLabel: name,
        seasonIndex: i + 1,
        orderLabel: name,
        subTitle: name,
        seriesTitle: series,
        title: '$titleBase $name',
        episodes: eps,
      );
      computeShowStats(sub);
      out.add(sub);
    }
    final usedKeys = {for (final e in valid) e.key};
    final leftovers = s.episodes
        .where((ep) => !usedKeys.contains(ep.season.isNotEmpty ? ep.season : 'S1'))
        .toList();
    if (leftovers.isNotEmpty) {
      final targetId = '${s.id}#${valid.first.key}';
      final idx = out.indexWhere((x) => x.id == targetId);
      if (idx >= 0) {
        final target = out[idx];
        target.episodes = [...target.episodes, ...leftovers];
        computeShowStats(target);
      }
    }
  }
  return out;
}

final RegExp _seasonDirRe = RegExp(
  r'第[一二三四五六七八九十\d]+季|[Ss]\d{1,2}(?![0-9])|Season\s*\d+|剧场版|劇場版',
);
final RegExp _organizedSeasonRe = RegExp(r'(^|[\\/])第[一二三四五六七八九十\d]+季([\\/]|$)');

/// 富化：进度 + 内容分类 + 版本/来源 + 拆并流水线 + 统计 + 排序。
/// 对应 server.js `enrichProgress`（会改动传入的 [lib]）。
LibraryData enrichProgress(
  LibraryData lib,
  ProgressContext ctx, {
  Map<String, String> groupCn = const {},
  String? Function(String name, String dir)? aiClassifyCached,
}) {
  for (final s in lib.shows) {
    for (final ep in s.episodes) {
      applyProgress(ep, getProgress(ep.path, ctx));
      final fname = ep.name.isNotEmpty
          ? ep.name
          : p.windows.basename(ep.file);
      // 兼容旧文库：文件名解析规则更新后，加载时为缺少集号的条目补齐集号。
      if (ep.num == null) {
        final parsed = extractNum(fname);
        if (parsed != null) ep.num = parsed;
      }
      final epPath = ep.path.isNotEmpty
          ? ep.path
          : (ep.file.isNotEmpty ? ep.file : s.dir);
      ep.kind = classifyEpisode(
        fname,
        p.windows.dirname(epPath),
        aiClassifyCached: aiClassifyCached,
      );
      ep.ver = detectVersion(fname, ep.file.isNotEmpty ? ep.file : s.dir);
      final lbl = sourceLabel(ep.file.isNotEmpty ? ep.file : fname);
      ep.src = lbl?.raw;
      if (lbl != null && lbl.raw.isNotEmpty) {
        final cn = groupCn[lbl.raw];
        ep.srcCn = (cn != null && cn.isNotEmpty) ? cn : lbl.raw;
      } else {
        ep.srcCn = null;
      }
      ep.season = lbl != null ? lbl.season : '';
      final rel = ep.file;
      final dirs = rel.split(RegExp(r'[\\/]+')).toList()..removeLast();
      final filtered = dirs.where((d) => d.isNotEmpty).toList();
      String? seasonSeg;
      for (final d in filtered.reversed) {
        if (_seasonDirRe.hasMatch(d)) {
          seasonSeg = d;
          break;
        }
      }
      ep.subdir = seasonSeg ?? (filtered.isNotEmpty ? filtered.first : '');
    }
    computeShowStats(s);
  }
  lib.shows = splitBySubdirs(lib.shows);
  lib.shows = splitByFileSeries(lib.shows);
  lib.shows = splitSeasons(lib.shows);
  lib.shows = splitByKind(lib.shows);
  lib.shows = mergeVersionShows(lib.shows);
  final tidySet = <String>{};
  for (final s in lib.shows) {
    if (jtruthy(s.seasonLabel) && s.subdirSplit != true && s.kindSplit != true) {
      tidySet.add(jtruthy(s.metaKey) ? s.metaKey! : s.id);
    }
  }
  for (final s in lib.shows) {
    final flagged = tidySet.contains(s.id) ||
        (jtruthy(s.metaKey) && tidySet.contains(s.metaKey!));
    final organized = s.episodes.isNotEmpty &&
        s.episodes.every((ep) => _organizedSeasonRe.hasMatch(ep.path));
    s.canTidySeasons = flagged && !organized;
  }
  stableSort(lib.shows, (a, b) => _numCompare(b.lastAt, a.lastAt));
  lib.stats = LibraryStats(
    shows: lib.shows.length,
    episodes: lib.shows.fold<int>(0, (n, x) => n + (x.primaryCount ?? 0)),
    extras: lib.shows.fold<int>(0, (n, x) => n + (x.extraCount ?? 0)),
    watching: lib.shows
        .where(
          (x) =>
              x.watchedCount > 0 && x.finishedCount < (x.primaryCount ?? 0),
        )
        .length,
  );
  return lib;
}

/// 只按 id 去重。对应 server.js `dedupeShows`。
List<Show> dedupeShows(List<Show> shows) {
  final seenIds = <String>{};
  final out = <Show>[];
  for (final s in shows) {
    final id = s.id;
    if (id.isNotEmpty && seenIds.contains(id)) continue;
    if (id.isNotEmpty) seenIds.add(id);
    out.add(s);
  }
  return out;
}

final RegExp _dupDirectionalRe = RegExp(
  r'[上下前后]|第[一二三四五六七八九十\d]+[部章]|part\s*\d|[ⅠⅡⅢⅣ]|season\s*\d',
  caseSensitive: false,
);
final RegExp _dupVersionWordsRe = RegExp(
  r'合集|全集|招募|字幕|Fin|Plus|TV\+?剧场版',
  caseSensitive: false,
);
final RegExp _dupSpecialChapterRe = RegExp(
  r'总集篇|総集編|recap|特别篇|特別篇|OVA|OAD|剧场版|劇場版',
  caseSensitive: false,
);
final RegExp _dupChapterDiffRe = RegExp(
  r'黑|白|Kuro|Shiro|前篇|后篇|上篇|下篇|上卷|下卷|第[一二三四五六七八九十\d]+[部章]|part\s*\d',
  caseSensitive: false,
);
final RegExp _dupBracketRe = RegExp(r'\[[^\]]*\]');
final RegExp _dupSpaceRe = RegExp(r'\s+');

/// 同一 Bangumi 条目下的重复版本合并成一张卡。对应 server.js `mergeSameBgmDuplicates`。
List<Show> mergeSameBgmDuplicates(
  List<Show> shows,
  Map<String, dynamic> meta,
) {
  final groups = <String, List<Show>>{};
  for (final s in shows) {
    final m = meta[s.id];
    if (m is! Map) continue;
    final bgmId = m['bgmId'];
    if (!jtruthy(bgmId)) continue;
    final key = jsString(bgmId);
    groups.putIfAbsent(key, () => []).add(s);
  }
  final removed = <String>{};
  Set<Object> numSet(Show s) => {
    for (final e in s.episodes)
      if (e.num != null) e.num!,
  };
  Set<Object> nameSet(Show s) => {
    for (final e in s.episodes)
      e.name.toLowerCase().replaceAll(_dupBracketRe, '').trim(),
  }..remove('');
  bool directional(Show s) => _dupDirectionalRe.hasMatch(
    '${jtruthy(s.subTitle) ? s.subTitle! : ''} ${s.title}',
  );
  for (final arr in groups.values) {
    if (arr.length < 2) continue;
    for (var i = 0; i < arr.length; i++) {
      for (var j = i + 1; j < arr.length; j++) {
        final a = arr[i], b = arr[j];
        if (removed.contains(a.id) || removed.contains(b.id)) continue;
        var na = numSet(a), nb = numSet(b);
        if (na.isEmpty || nb.isEmpty) {
          na = nameSet(a);
          nb = nameSet(b);
        }
        if (na.isEmpty || nb.isEmpty) continue;
        var inter = 0;
        for (final n in na) {
          if (nb.contains(n)) inter++;
        }
        final unionRaw = na.length + nb.length - inter;
        final union = unionRaw == 0 ? 1 : unionRaw;
        final minSize = na.length < nb.length ? na.length : nb.length;
        final maxSize = na.length < nb.length ? nb.length : na.length;
        final subset = inter == minSize && minSize >= 2;
        if (inter / union < 0.7 && !subset) continue;
        final oa = (a.orderLabel ?? '').trim();
        final ob = (b.orderLabel ?? '').trim();
        final ta = normPlain(a.title), tb = normPlain(b.title);
        final versionWords =
            _dupVersionWordsRe.hasMatch('${a.title} ${b.title}');
        var ci = 0;
        while (ci < ta.length &&
            ci < tb.length &&
            ta.codeUnitAt(ci) == tb.codeUnitAt(ci)) {
          ci++;
        }
        final commonBase = ci >= 4;
        final chapterBlob =
            '${a.title} ${b.title} ${jtruthy(a.subTitle) ? a.subTitle! : ''} ${jtruthy(b.subTitle) ? b.subTitle! : ''}';
        final specialChapter = _dupSpecialChapterRe.hasMatch(chapterBlob);
        final chapterDiff = _dupChapterDiffRe.hasMatch(chapterBlob);
        final mergable =
            ta == tb ||
            ta.contains(tb) ||
            tb.contains(ta) ||
            (((oa.isEmpty && ob.isNotEmpty) ||
                    (ob.isEmpty && oa.isNotEmpty)) &&
                commonBase) ||
            versionWords ||
            (subset &&
                oa == ob &&
                !specialChapter &&
                !chapterDiff &&
                !directional(a) &&
                !directional(b));
        if (!mergable || (directional(a) && directional(b))) continue;
        var keep = (oa.isEmpty && ob.isNotEmpty) ? b : a;
        if (oa == ob && na.length < nb.length) keep = b;
        final drop = identical(keep, a) ? b : a;
        String epKey(Episode e) {
          final kind = e.kind;
          if ((kind == 'main' || kind == 'ova') && e.num != null) {
            return '$kind:${jsNumToString(e.num!)}';
          }
          final nm = e.name.isNotEmpty ? e.name : e.file;
          return '$kind:${nm.toLowerCase().replaceAll(_dupBracketRe, '').replaceAll(_dupSpaceRe, ' ').trim()}';
        }

        final subsetStrict = subset && minSize <= maxSize * 0.75;
        Set<String> srcOf(Show s) => {
          for (final e in s.episodes)
            if (e.kind == 'main' && e.src != null && e.src!.isNotEmpty) e.src!,
        };
        final sa = srcOf(a), sb = srcOf(b);
        final diffSrc = sa.isEmpty ||
            sb.isEmpty ||
            sa.any((x) => !sb.contains(x)) ||
            sb.any((x) => !sa.contains(x));
        final keepBothVersions = subsetStrict && diffSrc;
        final seen = <String>{
          for (final e in keep.episodes)
            keepBothVersions
                ? (e.path.isNotEmpty
                      ? e.path
                      : (e.file.isNotEmpty ? e.file : e.name))
                : epKey(e),
        };
        for (final e in drop.episodes) {
          final key = keepBothVersions
              ? (e.path.isNotEmpty
                    ? e.path
                    : (e.file.isNotEmpty ? e.file : e.name))
              : epKey(e);
          if (key.isNotEmpty && !seen.contains(key)) {
            keep.episodes.add(e);
            seen.add(key);
          }
        }
        computeShowStats(keep);
        removed.add(drop.id);
      }
    }
  }
  return shows.where((s) => !removed.contains(s.id)).toList();
}

final RegExp _orphanKindRe = RegExp(r'OVA/SP|剧场版');
final RegExp _kindSplitIdRe = RegExp(r'#[OM]$');

/// Bangumi 没有给 OVA/SP/剧场版单独立项时，把 kindSplit 卡并回 TV 正片。
/// 对应 server.js `mergeOrphanKindSplits`。
List<Show> mergeOrphanKindSplits(
  List<Show> shows,
  Map<String, dynamic> meta,
) {
  final byId = <String, Show>{for (final s in shows) s.id: s};
  final removed = <String>{};
  for (final s in List<Show>.of(shows)) {
    if (!s.kindSplit || !_orphanKindRe.hasMatch(s.orderLabel ?? '')) continue;
    final baseId = s.id.replaceFirst(_kindSplitIdRe, '');
    final tv = byId[baseId];
    if (tv == null || identical(tv, s)) continue;
    final mKind = meta[s.id];
    Object? mTv = meta[tv.id];
    if (!jtruthy(mTv)) {
      mTv = jtruthy(tv.metaKey) ? meta[tv.metaKey!] : null;
    }
    final distinct = mKind is Map &&
        jtruthy(mKind['bgmId']) &&
        (mTv is! Map ||
            mTv['bgmId'] == null ||
            jsString(mKind['bgmId']) != jsString(mTv['bgmId']));
    if (distinct) continue;
    final seen = <String>{
      for (final e in tv.episodes) e.path.isNotEmpty ? e.path : e.file,
    };
    for (final e in s.episodes) {
      final key = e.path.isNotEmpty ? e.path : e.file;
      if (key.isNotEmpty && !seen.contains(key)) {
        tv.episodes.add(e);
        seen.add(key);
      }
    }
    computeShowStats(tv);
    removed.add(s.id);
  }
  return shows.where((s) => !removed.contains(s.id)).toList();
}

const Map<String, int> _cnMonth = {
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
  '十一': 11,
  '十二': 12,
};

final RegExp _quarterDateRe = RegExp(r'^\d{4}-\d{2}');
final RegExp _quarterHayRe = RegExp(
  r'(20\d{2}|\d{2})\s*年\s*(?:(\d{1,2})\s*月|([一二三四五六七八九十]{1,2})\s*月|(春季|夏季|秋季|冬季|春|夏|秋|冬))',
);
const Map<String, int> _seasonMonth = {'春': 4, '夏': 7, '秋': 10, '冬': 1};

/// 计算放送季度：优先 Bangumi 首播日期，其次根目录/文件夹名。对应 server.js `quarterForShow`。
({String quarter, String quarterLabel}) quarterForShow(Show s) {
  int? y;
  int? m;
  final date = jstr(s.airDate);
  if (_quarterDateRe.hasMatch(date)) {
    y = int.parse(date.substring(0, 4));
    m = int.parse(date.substring(5, 7));
  }
  if (y == 0 || m == 0) {
    y = null;
    m = null;
  }
  if (y == null || m == null) {
    final hay = [s.root, s.dir, s.title].where((x) => x.isNotEmpty).join(' ');
    final ym = _quarterHayRe.firstMatch(hay);
    if (ym != null) {
      final g1 = ym.group(1)!;
      y = g1.length == 2 ? 2000 + int.parse(g1) : int.parse(g1);
      if (ym.group(2) != null) {
        m = int.parse(ym.group(2)!);
      } else if (ym.group(3) != null) {
        m = _cnMonth[ym.group(3)!];
      } else if (ym.group(4) != null) {
        m = _seasonMonth[ym.group(4)![0]];
      }
    }
  }
  if (y == null || m == null || y == 0 || m < 1 || m > 12) {
    return (quarter: '', quarterLabel: '');
  }
  final q = (m / 3).ceil();
  return (quarter: '$y-Q$q', quarterLabel: '$y Q$q');
}

const Map<int, String> _typeLabel = {
  1: '想看',
  2: '看过',
  3: '在看',
  4: '搁置',
  5: '抛弃',
};

final RegExp _fileSplitSeason1 = RegExp(r'第\s*[一二三四五六七八九十\d]+\s*季.*$');
final RegExp _fileSplitSeason2 = RegExp(r'[Ss]eason\s*\d+.*$');
final RegExp _fileSplitSeason3 = RegExp(
  r'\b\d+(?:st|nd|rd|th)\s*Season\b.*$',
  caseSensitive: false,
);
final RegExp _partOrderRe = RegExp(r'^第\d+部$');

/// 汇总文库接口响应（富化 + 拆并 + 元数据字段 + 季度 + Bangumi 状态 + 排序）。
/// 对应 server.js `buildLibraryResponse`。返回的数据通过 `toApiJson()` 输出。
LibraryData buildLibraryResponse({
  required LibraryData? rawLib,
  required ProgressContext ctx,
  required Map<String, dynamic> meta,
  required Map<String, dynamic> collectionsMap,
  String? collUsername,
  num? collFetched,
  Map<String, String> groupCn = const {},
  String? Function(String name, String dir)? aiClassifyCached,
  List<String> configuredRoots = const [],
  List<String> configuredRootPaths = const [],
}) {
  if (rawLib != null &&
      (configuredRoots.isNotEmpty || configuredRootPaths.isNotEmpty)) {
    final known = configuredRoots.toSet();
    final bases = [
      for (final x in configuredRootPaths)
        if (x.trim().isNotEmpty) dirKey(x),
    ];
    bool underKnownRoot(String dir) {
      if (dir.trim().isEmpty || bases.isEmpty) return false;
      final dk = dirKey(dir);
      for (final base in bases) {
        if (dk == base || dk.startsWith('$base${p.windows.separator}')) {
          return true;
        }
      }
      return false;
    }

    rawLib.shows.removeWhere((s) {
      final root = s.root.trim();
      if (root.isNotEmpty && known.contains(root)) return false;
      if (underKnownRoot(s.dir)) return false;
      return root.isNotEmpty || s.dir.trim().isNotEmpty;
    });
  }
  final lib = rawLib == null
      ? LibraryData(
          shows: [],
          stats: LibraryStats(shows: 0, episodes: 0),
          empty: true,
        )
      : enrichProgress(
          rawLib,
          ctx,
          groupCn: groupCn,
          aiClassifyCached: aiClassifyCached,
        );
  lib.shows = dedupeShows(lib.shows);
  lib.shows = mergeOrphanKindSplits(lib.shows, meta);
  lib.shows = mergeSameBgmDuplicates(lib.shows, meta);
  if (lib.stats != null) {
    lib.stats!.shows = lib.shows.length;
    lib.stats!.episodes = lib.shows.fold<int>(
      0,
      (n, s) => n + s.episodes.length,
    );
  }
  lib.bangumi = BangumiSummary(
    username: collUsername,
    fetched: collFetched,
    count: collectionsMap.length,
  );
  for (final s in lib.shows) {
    Object? m = meta[s.id];
    if (!jtruthy(m)) {
      m = meta[jtruthy(s.metaKey) ? s.metaKey! : ''];
    }
    final mm = m is Map ? m : const <String, dynamic>{};
    final seasonNoRaw = mm['seasonNo'];
    final officialSeason = jsToNumber(jtruthy(seasonNoRaw) ? seasonNoRaw : 0);
    if (s.fileSplit && officialSeason > 0) {
      final base = (jtruthy(s.seriesTitle) ? s.seriesTitle! : s.title)
          .replaceFirst(_fileSplitSeason1, '')
          .replaceFirst(_fileSplitSeason2, '')
          .replaceFirst(_fileSplitSeason3, '')
          .trim();
      if (base.isNotEmpty) {
        s.seriesTitle = base;
        if ((s.orderLabel ?? '').trim().isEmpty) {
          s.orderLabel = '第${jsString(seasonNoRaw)}季';
        }
      }
    }
    s.folderTitle = s.title;
    final mTitle = mm['title'];
    s.displayTitle = jtruthy(mTitle) ? jsString(mTitle) : s.title;
    final mCover = mm['cover'];
    s.cover = jtruthy(mCover) ? '/covers/${jsString(mCover)}' : null;
    s.bgmTitle = jtruthy(mTitle) ? jsString(mTitle) : null;
    final mRating = mm['rating'];
    s.rating = jtruthy(mRating) && mRating is num ? mRating : null;
    final mUrl = mm['url'];
    s.bgmUrl = jtruthy(mUrl) ? jsString(mUrl) : null;
    final mBgmId = mm['bgmId'];
    s.bgmId = jtruthy(mBgmId) && mBgmId is num ? mBgmId : null;
    final mDate = mm['date'];
    s.airDate = jtruthy(mDate) ? jsString(mDate) : null;
    final mTags = mm['tags'];
    s.tags = mTags is List ? mTags : const [];
    final mMatchScore = mm['matchScore'];
    s.matchScore = mMatchScore != null && mMatchScore is num
        ? mMatchScore
        : null;
    s.needConfirm = jtruthy(mm['needConfirm']);
    final orderText = (s.orderLabel ?? '').trim();
    final subTitleRaw = s.subTitle;
    final subTrim = (subTitleRaw ?? '').trim();
    final partExtra =
        _partOrderRe.hasMatch(orderText) &&
            jtruthy(subTitleRaw) &&
            subTrim != orderText &&
            !orderText.contains(subTrim) &&
            !subTitleRaw!.contains(orderText)
        ? subTrim
        : '';
    s.seasonNo = officialSeason.isFinite ? officialSeason.truncate() : 0;
    final orderForCard =
        officialSeason > 0 && _partOrderRe.hasMatch(orderText)
        ? '第${jsString(jsNumber(officialSeason))}季'
        : orderText;
    final arcExtra =
        s.fileSplit &&
            orderText.isEmpty &&
            jtruthy(subTitleRaw) &&
            subTrim != (s.seriesTitle ?? '').trim()
        ? subTrim
        : '';
    s.cardSub = s.kindSplit
        ? orderForCard
        : [
            jtruthy(s.seriesTitle) ? s.seriesTitle! : '',
            orderForCard,
            partExtra.isNotEmpty ? partExtra : arcExtra,
          ].where((x) => x.isNotEmpty).join(' · ');
    final q = quarterForShow(s);
    s.quarter = q.quarter;
    s.quarterLabel = q.quarterLabel;
    final bgmId = s.bgmId;
    final colRaw = (bgmId != null && jtruthy(bgmId))
        ? collectionsMap[jsString(bgmId)]
        : null;
    final col = colRaw is Map ? colRaw : null;
    final colType = col?['type'];
    s.bgmStatus = colType is num ? colType.toInt() : null;
    s.bgmStatusLabel = colType is num ? _typeLabel[colType.toInt()] : null;
    final epStatus = col?['epStatus'];
    s.bgmEpStatus = epStatus is num ? epStatus : null;
    applyBangumiEpisodeTitles(s, mm['episodes']);
  }
  stableSort(lib.shows, (a, b) {
    final byRecent = b.lastAt - a.lastAt;
    if (byRecent != 0) return byRecent < 0 ? -1 : 1;
    final sa = jtruthy(a.seriesTitle) ? a.seriesTitle! : a.title;
    final sb = jtruthy(b.seriesTitle) ? b.seriesTitle! : b.title;
    if (sa == sb) {
      final ka = a.seasonNo, kb = b.seasonNo;
      if (ka != 0 && kb != 0 && ka != kb) return ka - kb;
      if (ka != 0 && kb == 0) return -1;
      if (ka == 0 && kb != 0) return 1;
    }
    return 0;
  });
  return lib;
}

/// 读取 groups.json（字幕组 → 中文名），对应 server.js 的 GROUPS 全局。
Map<String, String> readGroupCn(String groupsFile) {
  final v = readJsonFile(groupsFile, <String, dynamic>{});
  if (v is! Map) return const {};
  final out = <String, String>{};
  for (final e in v.entries) {
    final val = e.value;
    if (val is Map && val['cn'] is String) {
      out['${e.key}'] = val['cn'] as String;
    }
  }
  return out;
}

/// 从文件读库并生成 `/api/library` 响应。对应 server.js `buildLibraryResponse()` 的文件读取部分。
LibraryData buildLibraryResponseFromFiles({
  required String libFile,
  required String metaFile,
  required String collectionsFile,
  required ProgressContext ctx,
  Map<String, String> groupCn = const {},
  String? Function(String name, String dir)? aiClassifyCached,
  List<String> configuredRoots = const [],
  List<String> configuredRootPaths = const [],
}) {
  final rawLibJson = readJsonFile(libFile, null);
  LibraryData? rawLib;
  if (rawLibJson is Map) rawLib = LibraryData.fromJson(Map<String, dynamic>.from(rawLibJson));
  final metaJson = readJsonFile(metaFile, <String, dynamic>{});
  final meta = metaJson is Map
      ? Map<String, dynamic>.from(metaJson)
      : <String, dynamic>{};
  final collJson = readJsonFile(collectionsFile, <String, dynamic>{});
  final coll = collJson is Map ? collJson : <String, dynamic>{};
  final collMapRaw = coll['map'];
  final collMap = collMapRaw is Map
      ? Map<String, dynamic>.from(collMapRaw)
      : <String, dynamic>{};
  return buildLibraryResponse(
    rawLib: rawLib,
    ctx: ctx,
    meta: meta,
    collectionsMap: collMap,
    collUsername: coll['username'] is String ? coll['username'] as String : null,
    collFetched: coll['fetched'] is num ? coll['fetched'] as num : null,
    groupCn: groupCn,
    aiClassifyCached: aiClassifyCached,
    configuredRoots: configuredRoots,
    configuredRootPaths: configuredRootPaths,
  );
}
