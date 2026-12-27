import '../../core/app_paths.dart';
import '../json_store.dart';
import '../models.dart';
import '../progress/progress.dart';
import '../settings/settings_service.dart';
import '../text/js.dart';
import 'pipeline.dart';

/// 数据文件的读写入口（library.json / meta.json / 动作日志）与文库富化。
///
/// 对应旧版 server.js 里散落的 `readJson(LIB_FILE, ...)`、`writeJson(META_FILE, meta)`、
/// `enrichProgress(readJson(LIB_FILE, null))`、`appendLog` 与 `findShowAny`。
class LibraryStore {
  LibraryStore({
    required this.paths,
    required this.settings,
    this.aiClassifyCached,
    this.log,
  });

  final AppPaths paths;
  final SettingsService settings;

  /// AI 已缓存的分类结果查询（置信度 >= 0.7 才返回，AI 未启用时返回 null）。
  String? Function(String name, String dir)? aiClassifyCached;
  final void Function(String message)? log;

  String get libraryFile => paths.libraryFile;
  String get metaFile => paths.metaFile;

  Map<String, dynamic> readMeta() {
    final v = readJsonFile(metaFile, <String, dynamic>{});
    return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  }

  final Expando<Map<String, dynamic>> _metaBaselines =
      Expando<Map<String, dynamic>>('metaBaselines');

  /// 记录一份内存 meta 快照的基线。之后对同一 Map 调用 [writeMeta] 时，
  /// 只把相对基线真正改动过的条目合并写入磁盘，避免旧快照覆盖其他后台任务
  /// 或手动修正刚写进去的结果。重复登记同一 Map 不会重置基线。
  void trackMeta(Map<String, dynamic> meta) {
    if (_metaBaselines[meta] != null) return;
    _metaBaselines[meta] = <String, dynamic>{...meta};
  }

  /// 与旧版一致：meta.json 写入先与磁盘现有内容合并，null 作为删除标记。
  ///
  /// 合并时若磁盘上同一 bgmId 条目已缓存了 Bangumi 剧集列表（`episodes`），
  /// 而本次写入的旧快照尚未包含它，则保留磁盘上的 `episodes`，避免后台补全
  /// 剧集标题被并发的匹配/封面任务写回旧数据时覆盖。
  void writeMeta(Map<String, dynamic> meta) {
    final base = _metaBaselines[meta];
    if (base != null) {
      _writeMetaChanges(meta, base);
      return;
    }
    var out = meta;
    try {
      final cur = readMeta();
      out = _mergeMetaSnapshot(cur, meta);
    } catch (_) {}
    writeJsonFile(metaFile, out);
  }

  Map<String, dynamic> _mergeMetaSnapshot(
    Map<String, dynamic> cur,
    Map<String, dynamic> meta,
  ) {
    final merged = <String, dynamic>{...cur};
    for (final entry in meta.entries) {
      final v = entry.value;
      if (v == null) {
        merged.remove(entry.key);
        continue;
      }
      merged[entry.key] = _preserveEpisodes(cur[entry.key], v);
    }
    return merged;
  }

  Object? _preserveEpisodes(Object? oldV, Object? v) {
    if (oldV is Map && v is Map) {
      final oldEps = oldV['episodes'];
      if (oldEps is List &&
          !v.containsKey('episodes') &&
          jtruthy(oldV['bgmId']) &&
          jsString(oldV['bgmId']) == jsString(v['bgmId'])) {
        return <String, dynamic>{
          ...Map<String, dynamic>.from(v),
          'episodes': oldEps,
        };
      }
    }
    return v;
  }

  void _writeMetaChanges(Map<String, dynamic> meta, Map<String, dynamic> base) {
    Map<String, dynamic> cur;
    try {
      cur = readMeta();
    } catch (_) {
      cur = <String, dynamic>{};
    }
    final merged = <String, dynamic>{...cur};
    var changed = false;
    final keys = <String>{...base.keys, ...meta.keys};
    for (final key in keys) {
      final inMeta = meta.containsKey(key);
      final inBase = base.containsKey(key);
      final v = meta[key];
      if (inMeta && inBase && identical(v, base[key])) continue;
      if (!inMeta) {
        if (merged.containsKey(key)) {
          merged.remove(key);
          changed = true;
        }
        base.remove(key);
        continue;
      }
      if (v == null) {
        if (merged.containsKey(key)) {
          merged.remove(key);
          changed = true;
        }
        base[key] = null;
        continue;
      }
      merged[key] = _preserveEpisodes(cur[key], v);
      base[key] = v;
      changed = true;
    }
    if (!changed) return;
    writeJsonFile(metaFile, merged);
  }

  /// 读取 library.json 并富化（不改变磁盘文件）。
  LibraryData? loadEnriched() {
    final raw = readJsonFile(libraryFile, null);
    if (raw is! Map || raw['shows'] is! List) return null;
    final lib = LibraryData.fromJson(Map<String, dynamic>.from(raw));
    final cfg = settings.load();
    return enrichProgress(
      lib,
      loadProgressContext(cfg.progressPaths()),
      groupCn: readGroupCn(paths.groupsFile),
      aiClassifyCached: aiClassifyCached,
    );
  }

  /// 写入 library.json（indent 1，原子写）。
  void writeRawLibrary(Map<String, dynamic> lib) {
    writeJsonFile(libraryFile, lib);
  }

  Map<String, dynamic> readRawLibrary() {
    final v = readJsonFile(libraryFile, null);
    return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  }

  void appendLog(Map<String, dynamic> entry) {
    appendActionLog(paths.actionsLogFile, entry);
  }

  /// 在拆分后的库里查找条目（兼容 `xxx#S2` 拆分 id 与 `metaKey`）。
  /// 对应 server.js `findShowAny`。
  Show? findShowAny(Object? showId) {
    final lib = loadEnriched();
    if (lib == null) return null;
    final id = showId == null ? '' : jsString(showId);
    Show? found;
    for (final x in lib.shows) {
      if (x.id == id) {
        found = x;
        break;
      }
    }
    if (found != null) return found;
    final baseId = id.split('#')[0];
    for (final x in lib.shows) {
      if (x.id == baseId) {
        found = x;
        break;
      }
    }
    if (found != null) return found;
    for (final x in lib.shows) {
      if (x.metaKey == baseId) {
        found = x;
        break;
      }
    }
    return found;
  }
}
