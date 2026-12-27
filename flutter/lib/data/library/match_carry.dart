import 'package:path/path.dart' as p;

import '../json_store.dart';

bool _hasBgm(Object? entry) {
  if (entry is! Map) return false;
  final id = entry['bgmId'];
  return (id is num && id > 0) || (id is String && int.tryParse(id) != null);
}

/// meta 里是否已有该主键（或其 `id#...` 拆分键）的 Bangumi 匹配。
bool hasMatchedMeta(Map<dynamic, dynamic> meta, String id) {
  if (_hasBgm(meta[id])) return true;
  for (final k in meta.keys) {
    if (k is String && k.startsWith('$id#') && _hasBgm(meta[k])) return true;
  }
  return false;
}

/// 扫描前记录「目录名（小写 basename）→ 当前条目 id」的快照。
/// 番剧被移到别的分类目录（路径变了但文件夹名没变）后，扫描会用新路径哈希出新 id，
/// 靠这份快照把原来的匹配元数据带到新 id 上。
Map<String, String> snapshotDirAliases(String libraryFile, String metaFile) {
  final out = <String, String>{};
  final raw = readJsonFile(libraryFile, null);
  final metaRaw = readJsonFile(metaFile, null);
  if (raw is! Map || raw['shows'] is! List || metaRaw is! Map) return out;
  for (final s in raw['shows'] as List) {
    if (s is! Map) continue;
    final id = s['id'];
    final dir = s['dir'];
    if (id is! String || id.isEmpty || dir is! String || dir.isEmpty) continue;
    if (!hasMatchedMeta(metaRaw, id)) continue;
    final key = p.windows.basename(dir).toLowerCase();
    if (key.isNotEmpty) out[key] = id;
  }
  return out;
}

/// 扫描后：新条目没有 meta 时，按文件夹名从快照里找回旧条目的匹配并复制到新 id 下
/// （连同 `id#...` 拆分键一起迁移）。返回迁移的条目数。
int carryOverMovedMatches(
  String libraryFile,
  String metaFile,
  Map<String, String> snapshot,
) {
  if (snapshot.isEmpty) return 0;
  final raw = readJsonFile(libraryFile, null);
  final metaRaw = readJsonFile(metaFile, null);
  if (raw is! Map || raw['shows'] is! List) return 0;
  final meta = metaRaw is Map
      ? Map<String, dynamic>.from(metaRaw)
      : <String, dynamic>{};
  final moved = <String, dynamic>{};
  var count = 0;
  for (final s in raw['shows'] as List) {
    if (s is! Map) continue;
    final id = s['id'];
    final dir = s['dir'];
    if (id is! String || id.isEmpty || dir is! String || dir.isEmpty) continue;
    if (hasMatchedMeta(meta, id)) continue;
    final target = snapshot[p.windows.basename(dir).toLowerCase()];
    if (target == null || target == id) continue;
    var copied = false;
    for (final k in meta.keys.toList()) {
      if (k != target && !k.startsWith('$target#')) continue;
      final v = meta[k];
      if (!_hasBgm(v)) continue;
      final nk = '$id${k.substring(target.length)}';
      if (_hasBgm(meta[nk]) || _hasBgm(moved[nk])) continue;
      moved[nk] = v;
      copied = true;
    }
    if (copied) count++;
  }
  if (count == 0) return 0;
  meta.addAll(moved);
  writeJsonFile(metaFile, meta, mergeExisting: true);
  return count;
}
