import 'package:path/path.dart' as p;

typedef JNum = num;

/// 单集：磁盘字段（12 个）+ 富化时计算的运行时字段。
class Episode {
  Episode({
    this.path = '',
    this.file = '',
    this.name = '',
    this.num,
    this.start = 0,
    this.duration = 0,
    this.percent,
    this.watched = false,
    this.finished = false,
    this.at,
    this.plays = 0,
    this.source,
    this.kind = 'main',
    this.ver,
    this.src,
    this.srcCn,
    this.season = '',
    this.subdir = '',
    this.bangumiTitle,
  });

  // ---- 磁盘字段（与 library.json 一致）----
  String path;
  String file;
  String name;

  /// 集号：整数或 12.5 这类小数；识别不出为 null。
  JNum? num;
  JNum start;
  JNum duration;
  JNum? percent;
  bool watched;
  bool finished;

  /// 最近观看时间（毫秒时间戳）；未看过为 null。
  JNum? at;
  int plays;

  /// 进度来源：tracker / watch_later / history / null。
  String? source;

  // ---- 富化字段（仅内存，不写回 library.json）----
  String kind; // main / movie / ova / oped / pv / extra
  String? ver; // BD / WEB / TV / null
  String? src; // 字幕组 / 发布组
  String? srcCn; // 字幕组中文名
  String season; // S1 / S2 / ...
  String subdir; // 所属子目录（按子目录拆分用）

  /// Bangumi 剧集标题（运行时从 meta.episodes 映射，不写回 library.json）。
  String? bangumiTitle;

  factory Episode.fromJson(Map<String, dynamic> json) => Episode(
    path: json['path'] is String ? json['path'] as String : '',
    file: json['file'] is String ? json['file'] as String : '',
    name: json['name'] is String ? json['name'] as String : '',
    num: json['num'] is JNum ? json['num'] as JNum : null,
    start: json['start'] is JNum ? json['start'] as JNum : 0,
    duration: json['duration'] is JNum ? json['duration'] as JNum : 0,
    percent: json['percent'] is JNum ? json['percent'] as JNum : null,
    watched: json['watched'] == true,
    finished: json['finished'] == true,
    at: json['at'] is JNum ? json['at'] as JNum : null,
    plays: json['plays'] is JNum ? (json['plays'] as JNum).toInt() : 0,
    source: json['source'] is String ? json['source'] as String : null,
    bangumiTitle: json['bangumiTitle'] is String
        ? json['bangumiTitle'] as String
        : null,
  );

  /// 写回 library.json 的 12 个字段。
  Map<String, dynamic> toDiskJson() => {
    'path': path,
    'file': file,
    'name': name,
    'num': num,
    'start': start,
    'duration': duration,
    'percent': percent,
    'watched': watched,
    'finished': finished,
    'at': at,
    'plays': plays,
    'source': source,
  };

  /// `/api/library` 里的单集结构：省略能还原的 path 与内部字段 at/plays/source。
  Map<String, dynamic> toApiJson(String showDir) {
    final map = <String, dynamic>{
      'path': path,
      'file': file,
      'name': name,
      'num': num,
      'start': start,
      'duration': duration,
      'percent': percent,
      'watched': watched,
      'finished': finished,
      'at': at,
      'plays': plays,
      'source': source,
      'kind': kind,
      'ver': ver,
      'src': src,
      'srcCn': srcCn,
      'season': season,
      'subdir': subdir,
      if (bangumiTitle != null && bangumiTitle!.isNotEmpty)
        'bangumiTitle': bangumiTitle,
    };
    map.remove('at');
    map.remove('plays');
    map.remove('source');
    if (file.isNotEmpty && path == p.windows.join(showDir, file)) {
      map.remove('path');
    }
    return map;
  }

  /// 复制一份（进度字段与富化字段都带上），用于拆分/合并时的 `{...s}` 语义。
  Episode copy() => Episode(
    path: path,
    file: file,
    name: name,
    num: num,
    start: start,
    duration: duration,
    percent: percent,
    watched: watched,
    finished: finished,
    at: at,
    plays: plays,
    source: source,
    kind: kind,
    ver: ver,
    src: src,
    srcCn: srcCn,
    season: season,
    subdir: subdir,
    bangumiTitle: bangumiTitle,
  );
}
