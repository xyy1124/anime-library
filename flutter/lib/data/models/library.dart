import 'show.dart';

class LibraryStats {
  LibraryStats({
    this.shows = 0,
    this.episodes = 0,
    this.watching = 0,
    this.extras,
  });

  int shows;
  int episodes;
  int watching;
  int? extras;

  factory LibraryStats.fromJson(Map<String, dynamic> json) => LibraryStats(
    shows: json['shows'] is num ? (json['shows'] as num).toInt() : 0,
    episodes: json['episodes'] is num ? (json['episodes'] as num).toInt() : 0,
    watching: json['watching'] is num ? (json['watching'] as num).toInt() : 0,
    extras: json['extras'] is num ? (json['extras'] as num).toInt() : null,
  );

  Map<String, dynamic> toDiskJson() => {
    'shows': shows,
    'episodes': episodes,
    'watching': watching,
  };

  Map<String, dynamic> toApiJson() => {
    'shows': shows,
    'episodes': episodes,
    if (extras != null) 'extras': extras,
    'watching': watching,
  };
}

class BangumiSummary {
  BangumiSummary({this.username, this.fetched, this.count = 0});

  String? username;
  num? fetched;
  int count;

  factory BangumiSummary.fromJson(Map<String, dynamic> json) => BangumiSummary(
    username: json['username'] is String ? json['username'] as String : null,
    fetched: json['fetched'] is num ? json['fetched'] as num : null,
    count: json['count'] is num ? (json['count'] as num).toInt() : 0,
  );

  Map<String, dynamic> toJson() => {
    'username': username,
    'fetched': fetched,
    'count': count,
  };
}

/// 文库数据：library.json 的结构 + 接口响应附加的 bangumi 摘要。
class LibraryData {
  LibraryData({
    this.generated,
    List<String>? missingRoots,
    this.stats,
    List<Show>? shows,
    this.bangumi,
    this.empty = false,
  }) : missingRoots = missingRoots ?? [],
       shows = shows ?? [];

  num? generated;
  List<String> missingRoots;
  LibraryStats? stats;
  List<Show> shows;
  BangumiSummary? bangumi;

  /// 库文件不存在时的空响应标记（`/api/library` 的 `empty: true`）。
  bool empty;

  factory LibraryData.fromJson(Map<String, dynamic> json) => LibraryData(
    generated: json['generated'] is num ? json['generated'] as num : null,
    missingRoots: [
      for (final r in (json['missingRoots'] is List ? json['missingRoots'] as List : const []))
        if (r is String) r,
    ],
    stats: json['stats'] is Map
        ? LibraryStats.fromJson(Map<String, dynamic>.from(json['stats'] as Map))
        : null,
    shows: [
      for (final s in (json['shows'] is List ? json['shows'] as List : const []))
        if (s is Map) Show.fromJson(Map<String, dynamic>.from(s)),
    ],
    bangumi: json['bangumi'] is Map
        ? BangumiSummary.fromJson(Map<String, dynamic>.from(json['bangumi'] as Map))
        : null,
  );

  /// 写回 library.json 的结构（不含 bangumi 摘要）。
  Map<String, dynamic> toDiskJson() => {
    'generated': generated,
    'missingRoots': missingRoots,
    if (stats != null) 'stats': stats!.toDiskJson(),
    'shows': [for (final s in shows) s.toDiskJson()],
  };

  /// `/api/library` 响应结构。
  Map<String, dynamic> toApiJson() => {
    'generated': generated,
    'missingRoots': missingRoots,
    if (stats != null) 'stats': stats!.toApiJson(),
    'shows': [for (final s in shows) s.toApiJson()],
    if (bangumi != null) 'bangumi': bangumi!.toJson(),
    if (empty) 'empty': true,
  };
}
