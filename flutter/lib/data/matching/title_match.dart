import 'package:unorm_dart/unorm_dart.dart' as unorm;

import '../models.dart';
import 'episode_rules.dart';
import '../text/js.dart';

/// 搜索/匹配候选（Bangumi、弹弹play、AniList 等条目在打分时只看这几个字段）。
class BgmSubjectRef {
  BgmSubjectRef({this.id, this.name, this.nameCn});

  final Object? id;
  final String? name;
  final String? nameCn;

  static String? _str(Object? v) => v is String ? v : null;

  factory BgmSubjectRef.fromJson(Map<String, dynamic> json) => BgmSubjectRef(
    id: json['id'],
    name: _str(json['name']),
    nameCn: _str(json['name_cn']),
  );
}

class PickResult {
  PickResult({this.pick, required this.score});

  final BgmSubjectRef? pick;
  final double score;
}

class MoviePickResult {
  MoviePickResult({this.x, required this.score});

  final BgmSubjectRef? x;
  final double score;
}

/// NFKC + 小写 + 去空白。对应 server.js `normKeepBang`。
String normKeepBang(String? s) =>
    unorm.nfkc(jstr(s)).toLowerCase().replaceAll(RegExp(r'\s+'), '');

/// 小写并只保留字母数字（含假名/汉字）。对应 server.js `normPlain`。
String normPlain(String? s) =>
    jstr(s).toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u3040-\u30ff\u4e00-\u9fff]'), '');

int levenshtein(String a, String b) {
  final m = a.length, n = b.length;
  if (m == 0) return n;
  if (n == 0) return m;
  var prev = List<int>.generate(n + 1, (i) => i);
  for (var i = 1; i <= m; i++) {
    final cur = List<int>.filled(n + 1, 0);
    cur[0] = i;
    for (var j = 1; j <= n; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      var v = prev[j] + 1;
      final v2 = cur[j - 1] + 1;
      if (v2 < v) v = v2;
      final v3 = prev[j - 1] + cost;
      if (v3 < v) v = v3;
      cur[j] = v;
    }
    prev = cur;
  }
  return prev[n];
}

int longestCommonSubstring(String a, String b) {
  var best = 0;
  final dp = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    var prev = 0;
    for (var j = 1; j <= b.length; j++) {
      final tmp = dp[j];
      dp[j] = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? prev + 1 : 0;
      if (dp[j] > best) best = dp[j];
      prev = tmp;
    }
  }
  return best;
}

final RegExp _simStrip = RegExp(
  r'''[\s/\-—~～:：·・,，。.!！?？'"「」《》【】\[\]()（）]''',
);

String _simNorm(String? s) => jstr(s).toLowerCase().replaceAll(_simStrip, '');

/// 两串相似度 0~1（含错别字容错）。对应 server.js `similarity`。
double similarity(String? a, String? b) {
  final x = _simNorm(a);
  final y = _simNorm(b);
  if (x.isEmpty || y.isEmpty) return 0;
  if (x == y) return 1;
  if (x.contains(y) || y.contains(x)) {
    final ratio =
        (x.length < y.length ? x.length : y.length) /
        (x.length > y.length ? x.length : y.length);
    return 0.72 + ratio * 0.26;
  }
  final maxLen = x.length > y.length ? x.length : y.length;
  final dScore = 1 - levenshtein(x, y) / maxLen;
  if (dScore > 0.45) return dScore * 0.88;
  final lcs = longestCommonSubstring(x, y);
  final v = (lcs / maxLen) * 0.75;
  return v < 0.6 ? v : 0.6;
}

final RegExp _bqNoise = RegExp(
  r'(TV\+?劇場版|全\d+[話话集]|CDx?\d+|Scans?|chap\w*\)?|特典|OVA|OAD|BDRip|WEB-?Rip|合集)',
  caseSensitive: false,
);
final RegExp _bqBracketNotes = RegExp(r'[(（【\[].*?[)）】\]]');
final RegExp _bqTail = RegExp(r'(等更好的字幕|等更好的|未完待续)$');

/// 生成多个搜索关键词（应对标题带副标题 / 别名 / 尾巴注释）。
/// 对应 server.js `buildQueries`。
List<String> buildQueries(String title) {
  final qs = <String>[];
  void push(String? raw) {
    final s = jstr(raw).trim();
    if (s.isNotEmpty && s.length >= 2 && !qs.contains(s)) qs.add(s);
  }

  push(
    title
        .replaceAll(_bqNoise, ' ')
        .replaceAll(RegExp(r'[+＋]'), ' ')
        .replaceAll(RegExp(r'[()（）]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim(),
  );
  push(
    title
        .replaceAll(_bqBracketNotes, ' ')
        .replaceAll(_bqTail, '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim(),
  );
  push(title.split(RegExp(r'\s')).first);
  if (title.length > 8) push(title.substring(0, 8));
  if (title.length > 5) push(title.substring(0, 5));
  if (title.length > 4) push(title.substring(0, 4));
  push(title.trim());
  return qs.where((x) => x.length >= 2).take(6).toList();
}

const Map<String, int> _seasonOfCn = {'一': 1, '二': 2, '三': 3, '四': 4, '五': 5};
final RegExp _seasonOf1 = RegExp(r'第\s*([一二三四五\d]+)\s*[季部]');
final RegExp _seasonOf2a = RegExp(r'[Ss]eason\s*(\d)', caseSensitive: false);
final RegExp _seasonOf2b = RegExp(r'\b[Ss](\d)\b');
final RegExp _seasonOf3 = RegExp(r'\s(\d)\s*$');

/// 从标题识别第几季。对应 server.js `seasonOf`。
int? seasonOf(String? s) {
  final str = jstr(s);
  var m = _seasonOf1.firstMatch(str);
  if (m != null) {
    final k = m.group(1)!;
    final v = _seasonOfCn[k] ?? int.tryParse(k);
    return (v == null || v == 0) ? null : v;
  }
  m = _seasonOf2a.firstMatch(str) ?? _seasonOf2b.firstMatch(str);
  if (m != null) return int.parse(m.group(1)!);
  m = _seasonOf3.firstMatch(str);
  if (m != null) return int.parse(m.group(1)!);
  return null;
}

/// 单个候选与标题的相似度得分（含季号修正）；供 [pickBest] 与 AI 候选列表共用。
double candidateScore(String title, BgmSubjectRef x) {
  final wantSeason = seasonOf(title);
  final names = <String>[
    if (x.nameCn != null && x.nameCn!.isNotEmpty) x.nameCn!,
    if (x.name != null && x.name!.isNotEmpty) x.name!,
  ];
  var sc = 0.0;
  for (final n in names) {
    final v = similarity(title, n);
    if (v > sc) sc = v;
  }
  final candSeason = seasonOf(
    (x.nameCn != null && x.nameCn!.isNotEmpty) ? x.nameCn : x.name,
  );
  if (wantSeason != null && candSeason != null && wantSeason != candSeason) {
    sc -= 0.3;
  }
  if (wantSeason == null && candSeason != null && candSeason > 1) {
    sc -= 0.08;
  }
  return sc;
}

/// 在候选中选出最佳匹配。对应 server.js `pickBest`。
PickResult pickBest(String title, List<BgmSubjectRef> list) {
  BgmSubjectRef? best;
  var bestScore = -1.0;
  for (final x in list) {
    final sc = candidateScore(title, x);
    if (sc > bestScore) {
      bestScore = sc;
      best = x;
    }
  }
  return PickResult(pick: best, score: bestScore > 0 ? bestScore : 0);
}

final RegExp _mpTheatrical = RegExp(r'剧场版|劇場版|映画|电影', caseSensitive: false);
final RegExp _mpCjk = RegExp(r'[\u4e00-\u9fff\u3040-\u30ff]');

/// 剧场版候选打分：中文主标题包含优先。对应 server.js `moviePickBest`。
MoviePickResult? moviePickBest(String? query, List<BgmSubjectRef> list) {
  final q = jstr(query).trim();
  final qn = normPlain(q);
  final qCjk = _mpCjk
      .allMatches(q)
      .map((m) => m.group(0)!)
      .join('');
  final scored = <({BgmSubjectRef x, double score, String names})>[];
  for (final x in list) {
    final names = <String>[
      if (x.nameCn != null && x.nameCn!.isNotEmpty) x.nameCn!,
      if (x.name != null && x.name!.isNotEmpty) x.name!,
    ];
    var sc = 0.0;
    for (final name in names) {
      final nn = normPlain(name);
      if (nn.isEmpty) continue;
      if (qn.isNotEmpty && nn == qn) {
        if (1 > sc) sc = 1;
      } else if (qCjk.length >= 3 && name.contains(qCjk)) {
        if (0.9 > sc) sc = 0.9;
      } else if (qn.length >= 4 && nn.contains(qn)) {
        if (0.86 > sc) sc = 0.86;
      } else if (qn.isNotEmpty && nn.length >= 4 && qn.contains(nn)) {
        if (0.8 > sc) sc = 0.8;
      }
      final v = similarity(q, name);
      if (v > sc) sc = v;
    }
    scored.add((x: x, score: sc, names: names.join(' ')));
  }
  if (scored.isEmpty) return null;
  stableSortByScore(scored);
  var best = scored[0];
  if (best.score >= 0.7) {
    final near = scored.where((s) => s.score >= best.score - 0.15).toList();
    final marked = near.where((s) => _mpTheatrical.hasMatch(s.names)).toList();
    if (marked.isNotEmpty) best = marked[0];
  }
  return MoviePickResult(x: best.x, score: best.score);
}

void stableSortByScore<T extends ({BgmSubjectRef x, double score, String names})>(
  List<T> list,
) {
  final order = List<int>.generate(list.length, (i) => i);
  order.sort((i, j) {
    final c = list[j].score.compareTo(list[i].score);
    return c != 0 ? c : i.compareTo(j);
  });
  final copy = List<T>.of(list);
  for (var i = 0; i < order.length; i++) {
    list[i] = copy[order[i]];
  }
}

final RegExp _relBracketChars = RegExp(r'[\[\]【】〔〕()（）]');
final RegExp _relNoiseLatin = RegExp(
  r'\b(?:2160p|1080[pi]|720p|480p|576p|4k|uhd|sdr|hdr10?|hevc|avc|h\.?264|h\.?265|x264|x265|10bit|8bit|hi10p|aac|flac|ac3|eac3|dts(?:-hd)?|truehd|atmos|lpcm|opus|bdrip|bdremux|bluray|blu-?ray|webrip|web-?dl|webdl|remux|mp4|mkv|mka|chs|cht|big5|jpsc|jpn|gb|raws?|subs?|movie(?:\s*\d{1,3})?)\b',
  caseSensitive: false,
);
final RegExp _relNoiseCjk = RegExp(
  r'简体外挂|内嵌|外挂|简繁|字幕|剧场版|劇場版|gekijouban',
  caseSensitive: false,
);
const List<String> _relSeriesNames = [
  '名侦探柯南',
  '名探偵コナン',
  'detective conan',
  'conan',
  'コナン',
];
final RegExp _relEpNum = RegExp(
  r'\b(?:第\s*)?\d{1,3}\s*(?:部|作|弹)?\b',
  caseSensitive: false,
);
final RegExp _relExt = RegExp(r'\.[a-z0-9]{2,5}$', caseSensitive: false);
final RegExp _relCjkWord = RegExp(r'[\u4e00-\u9fff\u3040-\u30ff]');
final RegExp _relLatinWord = RegExp(r'[a-z]{3,}');
final RegExp _relLatin4 = RegExp(r'[a-z]{4,}', caseSensitive: false);
final RegExp _relCjkCount = RegExp(r'[\u4e00-\u9fff\u3040-\u30ff]');

String _escapeRegExp(String v) =>
    v.replaceAllMapped(RegExp(r'[.*+?^${}()|[\]\\]'), (m) => '\\${m.group(0)}');

/// 从发布目录/文件名里提取片名候选。对应 server.js `releaseTitleCandidates`。
List<String> releaseTitleCandidates(Show show) {
  final raw = <String>{};
  for (final ep in show.episodes) {
    raw.add(ep.name);
    final segs = jstr(ep.file.isNotEmpty ? ep.file : ep.path).split(
      RegExp(r'[\\/]+'),
    );
    if (segs.length > 1) {
      for (final seg in segs.sublist(0, segs.length - 1)) {
        raw.add(seg);
      }
    }
  }
  if (show.subTitle != null && show.subTitle!.isNotEmpty) raw.add(show.subTitle!);
  final seriesText = (show.seriesTitle ?? show.title)
      .replaceAll(_relBracketChars, ' ')
      .replaceAll(RegExp(r'[_./-]+'), ' ');
  final seriesWords = RegExp(
    r'[a-z]{4,}',
  ).allMatches(seriesText.toLowerCase()).map((m) => m.group(0)!).toList();
  final out = <String>[];
  final seen = <String>{};
  for (final r in raw) {
    var t = jstr(r).replaceFirst(_relExt, ' ');
    t = t
        .replaceAll(_relBracketChars, ' ')
        .replaceAll(RegExp(r'[_.]+'), ' ')
        .replaceAll(RegExp(r'[-–—]+'), ' ');
    t = t.replaceAll(_relNoiseLatin, ' ').replaceAll(_relNoiseCjk, ' ');
    for (final w in _relSeriesNames) {
      t = t.replaceAll(RegExp(_escapeRegExp(w), caseSensitive: false), ' ');
    }
    for (final w in seriesWords) {
      if (w.length >= 4) {
        t = t.replaceAll(
          RegExp('\\b${_escapeRegExp(w)}\\b', caseSensitive: false),
          ' ',
        );
      }
    }
    t = t.replaceAll(_relEpNum, ' ');
    final kept = <String>[];
    final lowerSeen = <String>{};
    for (final w in t.split(RegExp(r'\s+'))) {
      if (w.isEmpty) continue;
      if (!(_relCjkWord.hasMatch(w) || _relLatinWord.hasMatch(w))) continue;
      if (!lowerSeen.add(w.toLowerCase())) continue;
      kept.add(w);
    }
    t = kept.join(' ');
    t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.isEmpty) continue;
    final cjkLen = _relCjkCount.allMatches(t).length;
    if (cjkLen < 2 && !_relLatin4.hasMatch(t)) continue;
    final k = normPlain(t);
    if (k.isEmpty || !seen.add(k)) continue;
    out.add(t);
  }
  return out.take(8).toList();
}

/// 从第一集文件名提取搜索标题。对应 server.js `fileSearchTitle`。
String fileSearchTitleOf(Show show) {
  Episode? ep;
  for (final e in show.episodes) {
    if (e.kind == 'main') {
      ep = e;
      break;
    }
  }
  ep ??= show.episodes.isNotEmpty ? show.episodes.first : null;
  return fileSearchTitleFromName(ep?.name);
}
