import 'episode.dart';
import 'scan_record.dart';

/// 番剧条目：磁盘基础字段 + 拆分/富化/接口响应字段。
class Show {
  Show({
    required this.id,
    required this.title,
    required this.dir,
    this.tag = '',
    this.root = '',
    this.epCount = 0,
    this.watchedCount = 0,
    this.finishedCount = 0,
    this.lastAt = 0,
    this.current,
    List<Episode>? episodes,
    this.scan,
  }) : episodes = episodes ?? [];

  // ---- 磁盘字段（library.json 的 12 个键）----
  String id;
  String title;
  String dir;
  String tag;
  String root;
  int epCount;
  int watchedCount;
  int finishedCount;
  num lastAt;
  Episode? current;
  List<Episode> episodes;
  ScanRecord? scan;

  // ---- 拆分流水线字段（部分字段在 JS 里是“显式 null”，需要区分缺省）----
  bool metaKeyPresent = false;
  String? metaKey;
  bool inheritMetaKeyPresent = false;
  String? inheritMetaKey;
  bool seasonLabelPresent = false;
  String? seasonLabel;
  bool subTitlePresent = false;
  String? subTitle;
  String? orderLabel;
  String? seriesTitle;
  int? seasonIndex;
  bool? subdirSplit;
  bool independent = false;
  bool fileSplit = false;
  bool kindSplit = false;

  // ---- computeShowStats / enrichProgress ----
  int? primaryCount;
  int? extraCount;
  bool? canTidySeasons;

  // ---- /api/library 计算字段 ----
  String? folderTitle;
  String? displayTitle;
  String? cover;
  String? bgmTitle;
  num? rating;
  String? bgmUrl;
  num? bgmId;
  String? airDate;
  List<dynamic> tags = const [];
  num? matchScore;
  bool needConfirm = false;
  int seasonNo = 0;
  String cardSub = '';
  String quarter = '';
  String quarterLabel = '';
  int? bgmStatus;
  String? bgmStatusLabel;
  num? bgmEpStatus;

  factory Show.fromJson(Map<String, dynamic> json) => Show(
    id: json['id'] is String ? json['id'] as String : '',
    title: json['title'] is String ? json['title'] as String : '',
    dir: json['dir'] is String ? json['dir'] as String : '',
    tag: json['tag'] is String ? json['tag'] as String : '',
    root: json['root'] is String ? json['root'] as String : '',
    epCount: json['epCount'] is num ? (json['epCount'] as num).toInt() : 0,
    watchedCount: json['watchedCount'] is num
        ? (json['watchedCount'] as num).toInt()
        : 0,
    finishedCount: json['finishedCount'] is num
        ? (json['finishedCount'] as num).toInt()
        : 0,
    lastAt: json['lastAt'] is num ? json['lastAt'] as num : 0,
    current: json['current'] is Map
        ? Episode.fromJson(Map<String, dynamic>.from(json['current'] as Map))
        : null,
    episodes: [
      for (final e in (json['episodes'] is List ? json['episodes'] as List : const []))
        if (e is Map) Episode.fromJson(Map<String, dynamic>.from(e)),
    ],
    scan: json['scan'] is Map
        ? ScanRecord.fromJson(Map<String, dynamic>.from(json['scan'] as Map))
        : null,
  );

  /// 写回 library.json 的条目结构（子目录/季拆分等运行时字段不落盘）。
  Map<String, dynamic> toDiskJson() => {
    'id': id,
    'title': title,
    'dir': dir,
    'tag': tag,
    'root': root,
    'epCount': epCount,
    'watchedCount': watchedCount,
    'finishedCount': finishedCount,
    'lastAt': lastAt,
    'current': current?.toDiskJson(),
    'episodes': [for (final e in episodes) e.toDiskJson()],
    if (scan != null) 'scan': scan!.toJson(),
  };

  /// `/api/library` 的条目结构。
  Map<String, dynamic> toApiJson() {
    final map = <String, dynamic>{
      'id': id,
      'title': title,
      'dir': dir,
      'tag': tag,
      'root': root,
      'epCount': epCount,
      'watchedCount': watchedCount,
      'finishedCount': finishedCount,
      'lastAt': lastAt,
      'current': current?.toApiJson(dir),
      'episodes': [for (final e in episodes) e.toApiJson(dir)],
      if (scan != null) 'scan': scan!.toJson(),
      if (metaKeyPresent) 'metaKey': metaKey,
      if (inheritMetaKeyPresent) 'inheritMetaKey': inheritMetaKey,
      if (seasonLabelPresent) 'seasonLabel': seasonLabel,
      if (orderLabel != null) 'orderLabel': orderLabel,
      if (seriesTitle != null) 'seriesTitle': seriesTitle,
      if (subTitlePresent) 'subTitle': subTitle,
      if (seasonIndex != null) 'seasonIndex': seasonIndex,
      if (subdirSplit != null) 'subdirSplit': subdirSplit,
      if (independent) 'independent': true,
      if (fileSplit) 'fileSplit': true,
      if (kindSplit) 'kindSplit': true,
      'primaryCount': primaryCount,
      'extraCount': extraCount,
      'canTidySeasons': canTidySeasons,
      'folderTitle': folderTitle,
      'displayTitle': displayTitle,
      'cover': cover,
      'bgmTitle': bgmTitle,
      'rating': rating,
      'bgmUrl': bgmUrl,
      'bgmId': bgmId,
      'airDate': airDate,
      'tags': tags,
      'matchScore': matchScore,
      'needConfirm': needConfirm,
      'seasonNo': seasonNo,
      'cardSub': cardSub,
      'quarter': quarter,
      'quarterLabel': quarterLabel,
      'bgmStatus': bgmStatus,
      'bgmStatusLabel': bgmStatusLabel,
      'bgmEpStatus': bgmEpStatus,
    };
    return map;
  }

  /// 模拟 JS 的 `{...s, ...}`：浅拷贝所有属性，episodes 默认共享同一列表引用。
  Show clone({
    String? id,
    String? title,
    String? dir,
    List<Episode>? episodes,
    bool clearMetaKey = false,
    String? metaKey,
    bool clearInheritMetaKey = false,
    String? inheritMetaKey,
    bool clearSeasonLabel = false,
    String? seasonLabel,
    bool clearSubTitle = false,
    String? subTitle,
    String? orderLabel,
    String? seriesTitle,
    int? seasonIndex,
    bool? subdirSplit,
    bool? independent,
    bool? fileSplit,
    bool? kindSplit,
  }) {
    final c = Show(
      id: id ?? this.id,
      title: title ?? this.title,
      dir: dir ?? this.dir,
      tag: tag,
      root: root,
      epCount: epCount,
      watchedCount: watchedCount,
      finishedCount: finishedCount,
      lastAt: lastAt,
      current: current,
      episodes: episodes ?? this.episodes,
      scan: scan,
    );
    c.metaKeyPresent = metaKeyPresent;
    c.metaKey = this.metaKey;
    if (clearMetaKey) {
      c.metaKeyPresent = true;
      c.metaKey = null;
    }
    if (metaKey != null) {
      c.metaKeyPresent = true;
      c.metaKey = metaKey;
    }
    c.inheritMetaKeyPresent = inheritMetaKeyPresent;
    c.inheritMetaKey = this.inheritMetaKey;
    if (clearInheritMetaKey) {
      c.inheritMetaKeyPresent = true;
      c.inheritMetaKey = null;
    }
    if (inheritMetaKey != null) {
      c.inheritMetaKeyPresent = true;
      c.inheritMetaKey = inheritMetaKey;
    }
    c.seasonLabelPresent = seasonLabelPresent;
    c.seasonLabel = this.seasonLabel;
    if (clearSeasonLabel) {
      c.seasonLabelPresent = true;
      c.seasonLabel = null;
    }
    if (seasonLabel != null) {
      c.seasonLabelPresent = true;
      c.seasonLabel = seasonLabel;
    }
    c.subTitlePresent = subTitlePresent;
    c.subTitle = this.subTitle;
    if (clearSubTitle) {
      c.subTitlePresent = true;
      c.subTitle = null;
    }
    if (subTitle != null) {
      c.subTitlePresent = true;
      c.subTitle = subTitle;
    }
    c.orderLabel = orderLabel ?? this.orderLabel;
    c.seriesTitle = seriesTitle ?? this.seriesTitle;
    c.seasonIndex = seasonIndex ?? this.seasonIndex;
    c.subdirSplit = subdirSplit ?? this.subdirSplit;
    c.independent = independent ?? this.independent;
    c.fileSplit = fileSplit ?? this.fileSplit;
    c.kindSplit = kindSplit ?? this.kindSplit;
    c.primaryCount = primaryCount;
    c.extraCount = extraCount;
    c.canTidySeasons = canTidySeasons;
    return c;
  }
}
