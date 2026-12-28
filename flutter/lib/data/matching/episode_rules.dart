import 'package:path/path.dart' as p;

import '../text/js.dart';

/// 从文件名提取集号（多重尝试；宁可返回 null 也不猜错）。
/// 对应 server.js `extractNum`。
num? extractNum(String name) {
  final s = name.replaceFirst(RegExp(r'\.[^.]+$'), '');
  const numP = r'(\d{1,3}(?:\.\d{1,2})?)';
  final pats = <(RegExp, int)>[
    (RegExp('[Ss](\\d{1,2})[Ee]$numP'), 2),
    (RegExp('[Ss]eason\\s*(\\d{1,2}).{0,12}?$numP', caseSensitive: false), 2),
    (RegExp('第\\s*$numP\\s*[话話集回]'), 1),
    (RegExp('\\[$numP(?:[vV]\\d)?\\]'), 1),
    (
      RegExp('[Ee][Pp]?$numP(?:[vV]\\d)?(?![a-z0-9])', caseSensitive: false),
      1,
    ),
    (
      RegExp('[-\\s_~]$numP(?:[vV]\\d)?(?=[\\]\\s._\\-~]|\$)'),
      1,
    ),
  ];
  for (final (re, g) in pats) {
    final m = re.firstMatch(s);
    if (m != null && m.group(g) != null) {
      final n = double.tryParse(m.group(g)!);
      if (n != null && !n.isNaN && n > 0 && n < 2000) return jsNumber(n);
    }
  }
  return null;
}

final RegExp _hasEpNumRe = RegExp(
  r'第\s*\d{1,3}\s*[话話集]|[Ss]\d{1,2}\s*E\d{1,3}|(^|[\s_\-])E(?:P)?\d{1,3}(?=[\s_\-\[\]\.]|$)|(?:^|[\s_\-])-\s*\d{1,3}(?:v\d+)?(?=[\s_\-\[\]\.]|$)',
  caseSensitive: false,
);
final RegExp _opedRe = RegExp(
  r'nc(op|ed)|creditless\s*[-_ ]?\s*(op|ed)|ノンテロップ|ノンクレジット|non[-_\s]?credit|(^|[^a-z0-9])(op|ed)\d{1,2}(?![a-z0-9])|opening|ending|片头|片尾|主题曲',
  caseSensitive: false,
);
final RegExp _extraRe = RegExp(
  r'creditless|\[?menu|メニュー|images?\]|\[images?|\[?scans?[\d_\]]|\bbooklet\b|spcd|\[\s*iv\s*\]|image[_\s-]?video|\bsps?\b|\biv\d{1,3}\b|live[_\s-]?event|concert|演唱会',
  caseSensitive: false,
);
final RegExp _extraCodeRe = RegExp(
  r'^[a-z]{2,6}-?\d{3,5}\.(?:mkv|mp4|mka|flac|wav|ape)$',
  caseSensitive: false,
);
final RegExp _pvRe = RegExp(
  r'(^|[^a-z0-9])(pv|cm)\d{0,2}(?![a-z0-9])|preview\d*|trailer|teaser|yokoku\d{0,3}|予告|预告|宣传',
  caseSensitive: false,
);
final RegExp _movieRe = RegExp(
  r'剧场版|劇場版|映画|gekijouban|(^|[^a-z0-9])movie(?:\s*\d{1,3})?(?![a-z0-9])|the[_\s-]movie',
  caseSensitive: false,
);
final RegExp _ovaRe = RegExp(
  r'(^|[^a-z0-9])(ova|oad|sp)(\d{0,2}|[^a-z0-9]|$)|特典|番外|特别篇|special|sp[_\s-]?anime|short[_\s-]?drama|短剧|广播剧|ボイスドラマ|voice[_\s-]?drama|外传|mini[_\s-]?anime|recap|总集篇|picture[_\s-]?drama|spin[_\s-]?off|after[_\s-]?(broadcasting|show)',
  caseSensitive: false,
);

/// 识别剧集内容类型：main / movie / ova / oped / pv / extra。
/// 对应 server.js `classifyEpisode`。
String classifyEpisode(
  String file,
  String dirPath, {
  String? Function(String name, String dir)? aiClassifyCached,
}) {
  final n = jstr(file).toLowerCase();
  final d = p.windows.basename(jstr(dirPath)).toLowerCase();
  if (aiClassifyCached != null) {
    final aiKind = aiClassifyCached(
      p.windows.basename(jstr(file)),
      jstr(dirPath),
    );
    if (aiKind != null && aiKind.isNotEmpty) return aiKind;
  }

  final hasEpNum = _hasEpNumRe.hasMatch(n);
  bool hit(RegExp re) => re.hasMatch(n) || (!hasEpNum && re.hasMatch(d));

  if (hit(_opedRe)) return 'oped';
  if (hit(_extraRe)) return 'extra';
  if (_extraCodeRe.hasMatch(n)) return 'extra';
  if (hit(_pvRe)) return 'pv';
  if (_movieRe.hasMatch(n) || (!hasEpNum && _movieRe.hasMatch(d))) {
    return 'movie';
  }
  if (hit(_ovaRe)) return 'ova';
  return 'main';
}

final RegExp _bdRe = RegExp(
  r'\bbd(?:rip|box|remux)?\b|blu-?ray|bdmv|bd[_\s-]?rip',
  caseSensitive: false,
);
final RegExp _webRe = RegExp(
  r'web-?rip|web-?dl|webdl|[_\[]amzn|cr[_\s-]?web|baha',
  caseSensitive: false,
);
final RegExp _tvRe = RegExp(r'hdtv|tvrip', caseSensitive: false);

/// 识别片源版本：BD / WEB / TV / null。对应 server.js `detectVersion`。
String? detectVersion(String file, String? dirPath) {
  final s = '${dirPath ?? ''} $file';
  if (_bdRe.hasMatch(s)) return 'BD';
  if (_webRe.hasMatch(s)) return 'WEB';
  if (_tvRe.hasMatch(s)) return 'TV';
  return null;
}

const Map<String, String> seasonCn = {
  'S1': '第一季',
  'S2': '第二季',
  'S3': '第三季',
  'S4': '第四季',
  'S5': '第五季',
  'S6': '第六季',
  'S7': '第七季',
  'S8': '第八季',
};

const Map<String, int> _cnDigitSingle = {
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

final RegExp _s3Re = RegExp(r'第([一二三四五六七八九十\d]+)[季部]');
final RegExp _s2Re = RegExp(r'(\d)(?:nd|rd|th)\s*[Ss]eason', caseSensitive: false);
final RegExp _x2aRe = RegExp(
  r'×\s*2(?![0-9])(?:\s*(Shou|Ten|Ketsu|承|轉|转|結|结))?',
  caseSensitive: false,
);
final RegExp _x2bRe = RegExp(
  r'[xX]\s*2\s*(Shou|Ten|Ketsu|承|轉|转|結|结)',
  caseSensitive: false,
);
final RegExp _s1Re = RegExp(r'[Ss](\d)(?=[^0-9]|$)');
const Map<String, String> _courMap = {
  'shou': '承',
  'ten': '转',
  'ketsu': '结',
  '承': '承',
  '轉': '转',
  '转': '转',
  '結': '结',
  '结': '结',
};

/// 提取「来源版本」标签：发布组 + 季标识。对应 server.js `sourceLabel`。
({String raw, String season})? sourceLabel(String file) {
  final full = jstr(file);
  final base = p.windows.basename(full);
  final lastDir = p.windows.basename(p.windows.dirname(full));
  final hay = lastDir.isNotEmpty ? '$lastDir $base' : base;
  final m = RegExp(r'^\[([^\]]{1,40})\]').firstMatch(base);
  var group = m != null ? m.group(1)!.trim() : '';
  if (group.isNotEmpty && (RegExp(r'^\d').hasMatch(group) || RegExp(r'^\d+[pP]$').hasMatch(group))) {
    group = '';
  }
  var season = '';
  final s3 = _s3Re.firstMatch(hay);
  final s2 = _s2Re.firstMatch(hay);
  final x2 = _x2aRe.firstMatch(hay) ?? _x2bRe.firstMatch(hay);
  final s1 = _s1Re.firstMatch(hay);
  if (s3 != null) {
    final v = s3.group(1)!;
    season = 'S${_cnDigitSingle[v] ?? v}';
  } else if (s2 != null) {
    season = 'S${s2.group(1)}';
  } else if (x2 != null) {
    season = 'S2';
    final courier = jstr(x2.group(1)).toLowerCase();
    final cour = _courMap[courier];
    if (cour != null) {
      group = group.isNotEmpty ? '$group ×2 $cour' : '×2 $cour';
    }
  } else if (s1 != null) {
    season = 'S${s1.group(1)}';
  }
  if (group.isEmpty && season.isEmpty) return null;
  return (raw: group, season: season);
}

final RegExp _cleanLeadBracket = RegExp(r'^\s*[\[【〔][^\]】〕]*[\]】〕]\s*');
final RegExp _cleanBracket = RegExp(r'[\[【〔][^\]】〕]*[\]】〕]');
final RegExp _cleanParen = RegExp(r'\([^)]*\)');
final RegExp _cleanNoise = RegExp(
  r'\b(2160p|1080[pi]|720p|480p|HEVC|AVC|H\.?264|H\.?265|x264|x265|AAC|FLAC|WebRip|WEB-DL|BDRip|BluRay|BD|10bit|8bit|Hi10P|CHS|CHT|GB|BIG5|JPSC|JPN|MP4|MKV|V2)\b',
  caseSensitive: false,
);
final RegExp _cleanRange = RegExp(r'\b\d{1,3}\s*[-~～]\s*\d{1,3}\b');

/// 清理文件夹名 → 番剧标题。对应 server.js `cleanTitle`。
String cleanTitle(String dirName) {
  var t = dirName;
  t = t.replaceFirst(_cleanLeadBracket, ' ');
  t = t.replaceAll(_cleanBracket, ' ');
  t = t.replaceAll(_cleanParen, ' ');
  t = t.replaceAll(_cleanNoise, ' ');
  t = t.replaceAll(_cleanRange, ' ');
  t = t.replaceAll(RegExp(r'[._]'), ' ');
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t.isNotEmpty ? t : dirName;
}

final RegExp _fstExt = RegExp(r'\.[^.]+$');
final RegExp _fstCut1 = RegExp(r'\[\s*\d{1,3}(?:\.\d{1,2})?\s*\][\s\S]*$');
final RegExp _fstCut2 = RegExp(r'\s+-\s+\d{1,3}(?:\.\d{1,2})?\b.*$');
final RegExp _fstBracket = RegExp(r'\[[^\]]*\]');
final RegExp _fstNoise = RegExp(
  r'\b(2160p|1080[pi]|720p|480p|HEVC|AVC|H\.?264|H\.?265|x264|x265|AAC|FLAC|WebRip|WEB-DL|BDRip|BluRay|BD|10bit|8bit|Hi10P|CHS|CHT|GB|BIG5|JPSC|JPN|MKV|MP4)\b',
  caseSensitive: false,
);

/// 从第一集文件名提取一个适合搜索的标题（去掉组名/分辨率/集号）。
/// 对应 server.js `fileSearchTitle`（入参为单集文件名）。
String fileSearchTitleFromName(String? epName) {
  var t = jstr(epName);
  t = t.replaceFirst(_fstExt, '');
  t = t.replaceFirst(_fstCut1, ' ');
  t = t.replaceFirst(_fstCut2, ' ');
  t = t.replaceAll(_fstBracket, ' ');
  t = t.replaceAll(_fstNoise, ' ');
  t = t.replaceAll(RegExp(r'[._]'), ' ');
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t;
}
