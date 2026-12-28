import '../models.dart';
import '../network/bangumi_network.dart';
import '../progress/progress.dart' show jsToNumber;
import '../text/js.dart';

const int _episodesPageSize = 200;
const int _episodesMaxPages = 10;

num? _numOf(Object? v) {
  if (v is num) return v.isFinite ? v : null;
  if (v is String && v.trim().isNotEmpty) {
    final n = jsToNumber(v);
    if (n.isFinite) return n;
  }
  return null;
}

/// 规范化 Bangumi `/v0/episodes` 返回或 meta 中缓存的单集数据。
///
/// 只保留映射需要的字段：`type`（0 本篇 / 1 SP / 2 OP / 3 ED / 4 PV / 5 MAD / 6 其他）、
/// `sort`、`ep`（本篇集号）与标题 `name`（优先中文名）。相邻条目顺序即接口原顺序。
List<Map<String, dynamic>> normalizeBangumiEpisodes(Object? rawList) {
  if (rawList is! List) return const [];
  final out = <Map<String, dynamic>>[];
  for (final raw in rawList) {
    if (raw is! Map) continue;
    final type = _numOf(raw['type'])?.toInt() ?? 0;
    final ep = _numOf(raw['ep']);
    final sort = _numOf(raw['sort']) ?? ep ?? 0;
    final nameCn = raw['name_cn'] is String
        ? (raw['name_cn'] as String).trim()
        : '';
    final nameRaw = raw['name'] is String ? (raw['name'] as String).trim() : '';
    final title = nameCn.isNotEmpty ? nameCn : nameRaw;
    out.add(<String, dynamic>{
      'type': type,
      'sort': sort,
      'ep': ?ep,
      'name': title,
    });
  }
  return out;
}

/// 拉取一个 Bangumi 条目的全部剧集（自动翻页，最多 10 页）。
///
/// 成功返回列表（可能为空数组，表示条目暂无剧集）；网络/接口失败返回 null。
/// [cache] 按条目 id 缓存成功结果，供同一 bgmId 的拆分条目复用。
Future<List<Map<String, dynamic>>?> fetchBangumiEpisodes(
  BangumiNetwork net,
  Object? subjectId, {
  Map<String, List<Map<String, dynamic>>>? cache,
}) async {
  final id = subjectId == null ? '' : jsString(subjectId).trim();
  if (id.isEmpty || id == 'null') return null;
  final cached = cache?[id];
  if (cached != null) return cached;
  final all = <Map<String, dynamic>>[];
  var offset = 0;
  var gotPage = false;
  for (var page = 0; page < _episodesMaxPages; page++) {
    final j = await net.bgmRequest(
      'GET',
      '/v0/episodes?subject_id=${Uri.encodeQueryComponent(id)}'
      '&limit=$_episodesPageSize&offset=$offset',
    );
    if (j is! Map || j['data'] is! List) {
      if (!gotPage) return null;
      break;
    }
    gotPage = true;
    final data = j['data'] as List;
    all.addAll(normalizeBangumiEpisodes(data));
    final total = _numOf(j['total'])?.toInt();
    offset += data.length;
    if (data.isEmpty) break;
    if (total != null && offset >= total) break;
    if (data.length < _episodesPageSize) break;
  }
  if (!gotPage) return null;
  cache?[id] = all;
  return all;
}

class _BgmEp {
  const _BgmEp({
    required this.type,
    required this.sort,
    required this.ep,
    required this.title,
    required this.order,
  });

  final int type;
  final num sort;
  final num? ep;
  final String title;
  final int order;

  num get sortKey => sort != 0 ? sort : (ep ?? 0);

  /// 本篇优先使用 `ep`（第二季等条目的 `sort` 可能是跨季累计编号）。
  num get mainNumber => (ep != null && ep! > 0) ? ep! : sort;
}

int _cmpBgmEp(_BgmEp a, _BgmEp b) {
  final c = a.sortKey.compareTo(b.sortKey);
  if (c != 0) return c;
  final ea = a.ep ?? 0, eb = b.ep ?? 0;
  final ce = ea.compareTo(eb);
  if (ce != 0) return ce;
  return a.order - b.order;
}

class _LocalEp {
  const _LocalEp(this.ep, this.order);

  final Episode ep;
  final int order;
}

int _cmpLocal(_LocalEp a, _LocalEp b) {
  final an = a.ep.num, bn = b.ep.num;
  if (an != null && bn != null && an != bn) return an.compareTo(bn);
  if (an != null && bn == null) return -1;
  if (an == null && bn != null) return 1;
  final ap = a.ep.path.isNotEmpty ? a.ep.path : a.ep.file;
  final bp = b.ep.path.isNotEmpty ? b.ep.path : b.ep.file;
  final c = ap.compareTo(bp);
  if (c != 0) return c;
  return a.order - b.order;
}

final RegExp _genericArcKeywordRe = RegExp(
  r'^(?:第[一二三四五六七八九十百零\d]+[季部章]|season\s*\d+|s\d{1,2}|剧场版|劇場版|ova\s*/\s*sp|ova|oad|sp|特别篇|特典)$',
  caseSensitive: false,
);
final RegExp _normMatchStripRe = RegExp(r'[\s\p{P}\p{S}]', unicode: true);
final RegExp _opNameRe = RegExp(
  r'(?:^|[^a-z])(?:nc)?op(?=\d|_|\b)|\bopening\b',
  caseSensitive: false,
);
final RegExp _edNameRe = RegExp(
  r'(?:^|[^a-z])(?:nc)?ed(?=\d|_|\b)|\bending\b',
  caseSensitive: false,
);

String _normForMatch(String s) =>
    s.toLowerCase().replaceAll(_normMatchStripRe, '');

bool _isSplitShow(Show s) =>
    s.subdirSplit == true ||
    s.fileSplit == true ||
    s.kindSplit == true ||
    ((s.seriesTitle ?? '').trim().isNotEmpty &&
        (s.seriesTitle ?? '').trim() != s.title.trim());

List<String> _showArcKeywords(Show s) {
  final out = <String>[];
  void add(String? raw) {
    final t = (raw ?? '').trim();
    if (t.length < 2) return;
    if (_genericArcKeywordRe.hasMatch(t)) return;
    if (!out.contains(t)) out.add(t);
  }

  add(s.subTitle);
  add(s.seasonLabel);
  final series = (s.seriesTitle ?? '').trim();
  if (series.isNotEmpty) {
    final title = s.title.trim();
    if (title.startsWith(series)) {
      final rest = title
          .substring(series.length)
          .replaceFirst(RegExp(r'^[\s\-–—·:：]+'), '')
          .trim();
      add(rest);
    } else if (title.isNotEmpty && title != series) {
      add(title);
    }
  }
  return out;
}

/// 同一 Bangumi 条目被多个章节子目录共享时（例如《物语系列 第二季》下的倾物语/囮物语），
/// 用子目录标题关键词从本篇剧集里切出对应的一段，避免各子目录都从第 1 集开始错配。
List<_BgmEp> _slicePoolForShow(Show show, List<_BgmEp> pool) {
  if (pool.length <= 1 || !_isSplitShow(show)) return pool;
  for (final kw in _showArcKeywords(show)) {
    final nk = _normForMatch(kw);
    if (nk.isEmpty) continue;
    final matched = <_BgmEp>[
      for (final e in pool)
        if (_normForMatch(e.title).contains(nk)) e,
    ];
    if (matched.isNotEmpty && matched.length < pool.length) return matched;
  }
  return pool;
}

_BgmEp? _findByNumber(
  List<_BgmEp> pool,
  num target,
  num Function(_BgmEp) numberOf,
) {
  for (final e in pool) {
    if ((numberOf(e) - target).abs() < 1e-6) return e;
  }
  return null;
}

void _assignPool(
  Show show,
  List<_LocalEp> group,
  List<_BgmEp> basePool, {
  required num Function(_BgmEp) numberOf,
  bool useSlice = false,
  bool allowOrdinal = true,
}) {
  if (group.isEmpty || basePool.isEmpty) return;
  final pool = useSlice ? _slicePoolForShow(show, basePool) : basePool;
  if (pool.isEmpty) return;
  num? minNum;
  for (final l in group) {
    final n = l.ep.num;
    if (n != null && (minNum == null || n < minNum)) minNum = n;
  }
  // 只有本地条目不多于标题池时才按顺序兜底；否则（如语音剧混入正片）宁可
  // 不显示标题，也不能把错位的标题强行套到条目上。
  final canOrdinal = allowOrdinal && group.length <= pool.length;
  for (var i = 0; i < group.length; i++) {
    final ep = group[i].ep;
    final numVal = ep.num;
    _BgmEp? hit;
    if (numVal != null) hit = _findByNumber(pool, numVal, numberOf);
    if (hit == null && numVal != null && minNum != null) {
      // 本地集号整体平移（如第二季文件编为 13-24）或共享条目切片时按最小集号对齐。
      final d = numVal - minNum;
      if (d >= 0 && d == d.roundToDouble()) {
        final idx = d.round();
        if (idx >= 0 && idx < pool.length) hit = pool[idx];
      }
    }
    if (hit == null && numVal == null && canOrdinal && i < pool.length) {
      hit = pool[i];
    }
    final title = hit?.title.trim() ?? '';
    if (title.isNotEmpty) ep.bangumiTitle = title;
  }
}

bool _isOpName(String s) => _opNameRe.hasMatch(s);

bool _isEdName(String s) => _edNameRe.hasMatch(s);

/// 把 meta 中缓存的 Bangumi 剧集列表映射到本地条目每一集，写入运行时字段
/// [Episode.bangumiTitle]（不落盘）。
void applyBangumiEpisodeTitles(Show show, Object? rawEpisodes) {
  for (final e in show.episodes) {
    e.bangumiTitle = null;
  }
  if (rawEpisodes is! List || rawEpisodes.isEmpty) return;
  final entries = <_BgmEp>[];
  for (var i = 0; i < rawEpisodes.length; i++) {
    final raw = rawEpisodes[i];
    if (raw is! Map) continue;
    final type = _numOf(raw['type'])?.toInt() ?? 0;
    final sort = _numOf(raw['sort']) ?? 0;
    final epVal = _numOf(raw['ep']);
    final nameCn = raw['name_cn'] is String
        ? (raw['name_cn'] as String).trim()
        : '';
    final nameRaw = raw['name'] is String
        ? (raw['name'] as String).trim()
        : '';
    entries.add(
      _BgmEp(
        type: type,
        sort: sort,
        ep: epVal,
        title: nameCn.isNotEmpty ? nameCn : nameRaw,
        order: i,
      ),
    );
  }
  if (entries.isEmpty) return;

  List<_BgmEp> poolOf(int type) =>
      entries.where((e) => e.type == type).toList()..sort(_cmpBgmEp);
  List<_BgmEp> poolOfAny(Set<int> types) =>
      entries.where((e) => types.contains(e.type)).toList()..sort(_cmpBgmEp);

  final type0 = poolOf(0);
  final type1 = poolOf(1);
  final type2 = poolOf(2);
  final type3 = poolOf(3);
  final type4 = poolOf(4);
  final typeOthers = poolOfAny({5, 6});

  final byKind = <String, List<_LocalEp>>{};
  for (var i = 0; i < show.episodes.length; i++) {
    final ep = show.episodes[i];
    final kind = ep.kind.isEmpty ? 'main' : ep.kind;
    byKind.putIfAbsent(kind, () => []).add(_LocalEp(ep, i));
  }
  for (final list in byKind.values) {
    list.sort(_cmpLocal);
  }

  final mainGroup = byKind['main'] ?? const <_LocalEp>[];
  final movieGroup = byKind['movie'] ?? const <_LocalEp>[];
  final ovaGroup = byKind['ova'] ?? const <_LocalEp>[];
  final opedGroup = byKind['oped'] ?? const <_LocalEp>[];
  final pvGroup = byKind['pv'] ?? const <_LocalEp>[];
  final extraGroup = byKind['extra'] ?? const <_LocalEp>[];

  // 正片：本篇 type 0（个别纯特别篇条目的本篇为空时退回 SP）。
  final mainPool = type0.isNotEmpty ? type0 : type1;
  _assignPool(
    show,
    mainGroup,
    mainPool,
    numberOf: (e) => e.mainNumber,
    useSlice: true,
  );

  // 剧场版：条目本篇通常只有一集本篇。
  final moviePool = type0.isNotEmpty ? type0 : type1;
  _assignPool(
    show,
    movieGroup,
    moviePool,
    numberOf: (e) => e.mainNumber,
  );

  // OVA/SP：优先 SP（type 1）；纯 OVA 条目本篇若是 type 0 则退回 type 0。
  final hasLocalMainOrMovie = mainGroup.isNotEmpty || movieGroup.isNotEmpty;
  final ovaPool = type1.isNotEmpty
      ? type1
      : (hasLocalMainOrMovie ? const <_BgmEp>[] : type0);
  _assignPool(show, ovaGroup, ovaPool, numberOf: (e) => e.sort);

  // OP/ED：按文件名区分 OP 与 ED，分别匹配 type 2 / type 3。
  if (opedGroup.isNotEmpty && (type2.isNotEmpty || type3.isNotEmpty)) {
    String category(Episode ep) {
      final label = '${ep.name} ${ep.file}';
      final op = _isOpName(label);
      final ed = _isEdName(label);
      if (op && !ed) return 'op';
      if (ed && !op) return 'ed';
      return 'mixed';
    }

    final opGroup = <_LocalEp>[];
    final edGroup = <_LocalEp>[];
    final mixedGroup = <_LocalEp>[];
    for (final l in opedGroup) {
      final c = category(l.ep);
      if (c == 'op') {
        opGroup.add(l);
      } else if (c == 'ed') {
        edGroup.add(l);
      } else {
        mixedGroup.add(l);
      }
    }
    final opPool = type2.isNotEmpty ? type2 : type3;
    final edPool = type3.isNotEmpty ? type3 : type2;
    final mixedPool = [...type2, ...type3]..sort(_cmpBgmEp);
    _assignPool(show, opGroup, opPool, numberOf: (e) => e.sort);
    _assignPool(show, edGroup, edPool, numberOf: (e) => e.sort);
    _assignPool(show, mixedGroup, mixedPool, numberOf: (e) => e.sort);
  }

  // PV
  _assignPool(show, pvGroup, type4, numberOf: (e) => e.sort);

  // 其他特典：只按明确集号匹配，避免把菜单/扫描件错配到 MAD 等条目上。
  _assignPool(
    show,
    extraGroup,
    typeOthers,
    numberOf: (e) => e.sort,
    allowOrdinal: false,
  );
}
