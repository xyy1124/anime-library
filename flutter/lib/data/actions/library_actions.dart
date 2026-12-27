import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_paths.dart';
import '../bangumi/episode_titles.dart';
import '../json_store.dart';
import '../library/library_store.dart';
import '../matching/episode_rules.dart' show seasonCn, sourceLabel;
import '../network/bangumi_network.dart';
import '../scanning/scanner.dart';
import '../settings/settings_service.dart';
import '../text/js.dart';

/// 库操作：修正匹配（改名/移动/迁移进度与元数据）、按季整理、打开文件夹。
///
/// 对应 server.js `migrateWatchLater / patchLibraryPaths / fixMatch / tidySeasons`
/// 与 `/api/open-folder`。
class LibraryActions {
  LibraryActions({
    required this.net,
    required this.store,
    required this.paths,
    required this.settings,
    this.log,
    int Function()? clock,
    void Function(String dir)? openFolderLauncher,
    this.rescanDelay = const Duration(milliseconds: 300),
  }) : _clock = clock ?? _defaultClock,
       _openFolder = openFolderLauncher ?? _defaultOpenFolder;

  final BangumiNetwork net;
  final LibraryStore store;
  final AppPaths paths;
  final SettingsService settings;
  final void Function(String message)? log;
  final int Function() _clock;
  final Duration rescanDelay;
  final void Function(String dir) _openFolder;

  /// 「按季整理」后的定向重扫回调（由仓库/界面注入）。
  Future<void> Function(String dir)? onRescanDir;

  static int _defaultClock() => DateTime.now().millisecondsSinceEpoch;

  void _log(String m) => log?.call(m);

  static void _defaultOpenFolder(String dir) {
    try {
      unawaited(
        Process.start(
          'explorer.exe',
          [dir],
          mode: ProcessStartMode.detached,
        ).then((_) {}, onError: (_) {}),
      );
    } catch (_) {}
  }

  /// 交换 watch_later 记录（目录改名后进度不丢）。对应 server.js `migrateWatchLater`。
  void migrateWatchLater(String oldPath, String newPath) {
    try {
      final cfg = settings.load();
      final a = p.windows.join(cfg.watchLater, md5Upper(oldPath));
      final b = p.windows.join(cfg.watchLater, md5Upper(newPath));
      if (File(a).existsSync() && !File(b).existsSync()) {
        File(a).renameSync(b);
      }
    } catch (e) {
      _log('watch_later 迁移失败：${_err(e)}');
    }
  }

  /// 就地更新 library.json 中的路径（不触发全量重扫）。对应 server.js `patchLibraryPaths`。
  void patchLibraryPaths(String showId, String oldDir, String newDir) {
    final raw = readJsonFile(paths.libraryFile, null);
    if (raw is! Map) return;
    final shows = raw['shows'];
    if (shows is! List) return;
    Map? target;
    for (final s in shows) {
      if (s is Map && s['id'] is String && s['id'] == showId) {
        target = s;
        break;
      }
    }
    if (target == null) return;
    target['dir'] = newDir;
    final eps = target['episodes'];
    if (eps is List) {
      for (final ep in eps) {
        if (ep is! Map) continue;
        final oldPath = ep['path'];
        if (oldPath is! String) continue;
        final np = oldPath.replaceFirst(oldDir, newDir);
        migrateWatchLater(oldPath, np);
        ep['path'] = np;
        ep['file'] = p.windows.basename(np);
      }
    }
    writeJsonFile(paths.libraryFile, raw);
  }

  /// 把「按文件路径作键」的 JSON（progress.json / durations.json 等）里的旧目录前缀改写成新目录。
  void _migratePathMapFile(String file, String oldDir, String newDir) {
    try {
      final f = File(file);
      if (!f.existsSync()) return;
      final raw = readJsonFile(file, null);
      if (raw is! Map) return;
      final out = <String, dynamic>{};
      var changed = false;
      for (final e in raw.entries) {
        final k = '${e.key}';
        if (k.startsWith(oldDir)) {
          out['$newDir${k.substring(oldDir.length)}'] = e.value;
          changed = true;
        } else {
          out[k] = e.value;
        }
      }
      if (changed) writeJsonFile(file, out);
    } catch (e) {
      _log('进度文件迁移失败（$file）：${_err(e)}');
    }
  }

  /// 目录改名/移动后迁移条目的磁盘身份：library.json 的 id/dir/root/tag/剧集路径/扫描缓存，
  /// meta.json 的主键（含 `id#...` 拆分键），以及本地进度与时长文件里的路径键。
  /// 否则下次扫描会按新目录路径哈希出新 id，旧 meta 对不上而变成「未匹配」。
  String _migrateShowDir(
    String oldId,
    String oldDir,
    String newDir, {
    String? newRootName,
    String? newRootTag,
  }) {
    final newId = sha1Hex(newDir).substring(0, 12);
    final srcId = oldId.split('#').first;
    final raw = readJsonFile(paths.libraryFile, null);
    if (raw is Map && raw['shows'] is List) {
      Map? target;
      for (final s in raw['shows'] as List) {
        if (s is Map && s['id'] is String && s['id'] == srcId) {
          target = s;
          break;
        }
      }
      if (target != null) {
        target['id'] = newId;
        target['dir'] = newDir;
        if (newRootName != null) target['root'] = newRootName;
        if (newRootTag != null) target['tag'] = newRootTag;
        final eps = target['episodes'];
        if (eps is List) {
          for (final ep in eps) {
            if (ep is! Map) continue;
            final oldPath = ep['path'];
            if (oldPath is! String) continue;
            final np = oldPath.replaceFirst(oldDir, newDir);
            migrateWatchLater(oldPath, np);
            ep['path'] = np;
            ep['file'] = p.windows.basename(np);
          }
        }
        final scan = target['scan'];
        if (scan is Map) {
          final sc = Map<String, dynamic>.from(scan);
          if (sc['dir'] == oldDir) sc['dir'] = newDir;
          if (sc['deepFiles'] is List) {
            sc['deepFiles'] = [
              for (final f in sc['deepFiles'] as List)
                if (f is Map)
                  {
                    ...Map<String, dynamic>.from(f),
                    if (f['path'] is String)
                      'path': (f['path'] as String).replaceFirst(
                        oldDir,
                        newDir,
                      ),
                  }
                else
                  f,
            ];
          }
          target['scan'] = sc;
        }
        writeJsonFile(paths.libraryFile, raw);
      }
    }

    if (newId != srcId) {
      final meta = store.readMeta();
      store.trackMeta(meta);
      final movedKeys = <String, dynamic>{};
      var changed = false;
      for (final k in meta.keys.toList()) {
        if (k == srcId || k.startsWith('$srcId#')) {
          final v = meta[k];
          if (v == null) continue;
          movedKeys['$newId${k.substring(srcId.length)}'] = v;
          meta[k] = null; // writeMeta 的删除标记
          changed = true;
        }
      }
      if (changed) {
        meta.addAll(movedKeys);
        store.writeMeta(meta);
      }
    }

    final cfg = settings.load();
    for (final file in [
      cfg.progressFile,
      cfg.legacyProgressFile,
      cfg.durations,
      cfg.legacyDurations,
    ]) {
      // 只处理 data 目录或自定义位置的进度 JSON；watch_later 已在 episodes 循环里按 md5 迁移。
      if (file == cfg.watchLater || file == cfg.watchHistory) continue;
      _migratePathMapFile(file, oldDir, newDir);
    }
    return newId;
  }

  /// 从文库移除条目：只改 library.json 与 meta.json，不删除磁盘文件，也不清除观看进度。
  /// [showIds] 可以是原始条目 id，也可以是拆分后的 id（`<原始id>#...`），都会解析到原始目录条目。
  Map<String, dynamic> removeShows(Iterable<Object?> showIds) {
    final requested = <String>{
      for (final id in showIds)
        if (id != null && jsString(id).trim().isNotEmpty) jsString(id).trim(),
    };
    if (requested.isEmpty) {
      return {'ok': false, 'error': '未指定要移除的条目', 'removed': 0, 'shows': 0};
    }
    final raw = readJsonFile(paths.libraryFile, null);
    if (raw is! Map || raw['shows'] is! List) {
      return {'ok': false, 'error': '文库为空或尚未扫描', 'removed': 0, 'shows': 0};
    }
    final lib = Map<String, dynamic>.from(raw);
    final shows = lib['shows'] as List;
    final removedIds = <String>[];
    final kept = <dynamic>[];
    for (final item in shows) {
      final id = item is Map && item['id'] is String ? item['id'] as String : '';
      final hit =
          id.isNotEmpty && requested.any((r) => r == id || r.startsWith('$id#'));
      if (hit) {
        removedIds.add(id);
      } else {
        kept.add(item);
      }
    }
    if (removedIds.isEmpty) {
      return {
        'ok': false,
        'error': '找不到对应条目（可能已被移除或重扫）',
        'removed': 0,
        'shows': shows.length,
      };
    }
    int epLen(Object? x) {
      if (x is! Map) return 0;
      final eps = x['episodes'];
      return eps is List ? eps.length : 0;
    }

    int fieldInt(Object? x, String key) {
      if (x is! Map) return 0;
      final v = x[key];
      return v is num ? v.toInt() : 0;
    }

    lib['generated'] = _clock();
    lib['stats'] = <String, dynamic>{
      'shows': kept.length,
      'episodes': kept.fold<int>(0, (n, x) => n + epLen(x)),
      'watching': kept
          .where(
            (x) =>
                fieldInt(x, 'watchedCount') > 0 &&
                fieldInt(x, 'finishedCount') < epLen(x),
          )
          .length,
    };
    lib['shows'] = kept;
    final libFile = File(paths.libraryFile);
    final tmpFile = File('${paths.libraryFile}.tmp');
    tmpFile.writeAsStringSync(stringifyJsonPretty(lib), flush: true);
    if (libFile.existsSync()) {
      libFile.copySync('${paths.libraryFile}.bak.tmp');
      File('${paths.libraryFile}.bak.tmp').renameSync('${paths.libraryFile}.bak');
    }
    tmpFile.renameSync(paths.libraryFile);

    final meta = store.readMeta();
    store.trackMeta(meta);
    var metaChanged = false;
    for (final key in meta.keys.toList()) {
      if (removedIds.any((id) => key == id || key.startsWith('$id#'))) {
        meta[key] = null; // meta.json 的删除标记（writeMeta 合并时移除）
        metaChanged = true;
      }
    }
    if (metaChanged) store.writeMeta(meta);
    return {
      'ok': true,
      'removed': removedIds.length,
      'shows': kept.length,
      'removedIds': removedIds,
    };
  }

  /// 修正匹配：拉 Bangumi 详情写入 meta，可选重命名目录/移动到其他分类目录。
  /// 对应 server.js `fixMatch`。
  Future<Map<String, dynamic>> fixMatch(
    Object? showId,
    Object? bgmId,
    bool doRename,
    String? moveRoot,
  ) async {
    final meta = store.readMeta();
    store.trackMeta(meta);
    final show = store.findShowAny(showId);
    if (show == null) {
      return {'ok': false, 'error': '找不到该条目（可能已重新扫描，请刷新页面）'};
    }
    var baseId = (show.metaKey != null && show.metaKey!.isNotEmpty)
        ? show.metaKey!
        : show.id;
    final showIdKey = jsString(showId);
    final result = <String, dynamic>{
      'ok': true,
      'renamed': null,
      'moved': null,
      'meta': null,
    };

    // 1. 先从 Bangumi 拉该条目详情，更新 meta
    if (jtruthy(bgmId)) {
      final detailRaw = await net.bgmRequest(
        'GET',
        '/v0/subjects/${jsString(bgmId)}',
      );
      if (detailRaw is! Map) {
        return {'ok': false, 'error': '无法获取 Bangumi 条目详情'};
      }
      final detail = Map<String, dynamic>.from(detailRaw);
      final img = _imgUrlOf(detail);
      final oldEntry = meta[showIdKey];
      final oldCover = oldEntry is Map ? oldEntry['cover'] : null;
      final cover = await net.downloadCover(showIdKey, img);
      final rating = detail['rating'];
      final eps = show.episodes.isEmpty
          ? null
          : await fetchBangumiEpisodes(net, detail['id'] ?? bgmId);
      meta[show.id] = <String, dynamic>{
        'source': 'bangumi',
        'bgmId': detail['id'],
        'title': _orStr([detail['name_cn'], detail['name']]),
        'nameJp': detail['name'],
        'cover': _firstTruthy([cover, oldCover, null]),
        'rating': rating is Map && jtruthy(rating['score'])
            ? rating['score']
            : null,
        'date': jtruthy(detail['date']) ? detail['date'] : null,
        'url': 'https://bgm.tv/subject/${detail['id']}',
        'matchScore': 1,
        'matchQuery': '(手动指定)',
        'needConfirm': false,
        'episodes': ?eps,
      };
      store.writeMeta(meta);
      final stored = meta[show.id] ?? meta[baseId];
      result['meta'] = stored is Map ? stored : null;
    }

    final metaEntry = meta[show.id] is Map
        ? meta[show.id] as Map
        : (meta[baseId] is Map ? meta[baseId] as Map : const {});
    final properNameRaw = metaEntry['title'];
    final properName = jtruthy(properNameRaw) ? jsString(properNameRaw) : null;
    var curDir = show.dir;

    // 2. 重命名目录（仅当该条目是 root 下的子目录时）
    if (doRename &&
        properName != null &&
        properName.isNotEmpty &&
        curDir != p.windows.dirname(curDir)) {
      final cfg = settings.load();
      final parent = p.windows.dirname(curDir);
      final isRootDir = cfg.roots.any((r) => r.path == curDir);
      if (!isRootDir) {
        final target = p.windows.join(
          parent,
          properName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_'),
        );
        if (FileSystemEntity.typeSync(target) !=
                FileSystemEntityType.notFound &&
            target.toLowerCase() != curDir.toLowerCase()) {
          result['renameError'] = '目标已存在：${p.windows.basename(target)}';
        } else if (target != curDir) {
          try {
            Directory(curDir).renameSync(target);
            store.appendLog({
              'action': 'rename',
              'from': curDir,
              'to': target,
            });
            baseId = _migrateShowDir(baseId, curDir, target);
            result['renamed'] = {
              'from': p.windows.basename(curDir),
              'to': p.windows.basename(target),
            };
            curDir = target;
          } catch (e) {
            result['renameError'] = _err(e);
          }
        }
      } else {
        result['renameError'] = '这项不是独立文件夹（位于扫描根目录），未重命名';
      }
    }

    // 3. 移动到其他分类目录（如 正追 → 完结）
    if (moveRoot != null && moveRoot.isNotEmpty) {
      final cfg = settings.load();
      SettingsRoot? root;
      for (final r in cfg.roots) {
        if (r.name == moveRoot) {
          root = r;
          break;
        }
      }
      if (root == null) {
        result['moveError'] = '未知的分类目录';
      } else if (FileSystemEntity.typeSync(root.path) ==
          FileSystemEntityType.notFound) {
        result['moveError'] = '目标目录不存在：${root.path}';
      } else if (curDir == root.path ||
          curDir.startsWith('${root.path}${p.windows.separator}')) {
        result['moveError'] = '已经在这个分类里了';
      } else {
        final target = p.windows.join(root.path, p.windows.basename(curDir));
        if (FileSystemEntity.typeSync(target) !=
            FileSystemEntityType.notFound) {
          result['moveError'] = '目标已存在：$target';
        } else {
          try {
            Directory(curDir).renameSync(target);
            store.appendLog({'action': 'move', 'from': curDir, 'to': target});
            baseId = _migrateShowDir(
              baseId,
              curDir,
              target,
              newRootName: root.name,
              newRootTag: root.tag,
            );
            result['moved'] = {'to': root.name, 'target': target};
            curDir = target;
          } catch (e) {
            result['moveError'] = _err(e);
          }
        }
      }
    }

    return result;
  }

  /// 把同一目录里混放的多季文件整理到「第一季 / 第二季…」子目录（迁移观看进度）。
  /// 对应 server.js `tidySeasons`。
  Future<Map<String, dynamic>> tidySeasons(Object? showId) async {
    final sub = store.findShowAny(showId);
    if (sub == null) {
      return {'ok': false, 'error': '找不到该条目（请刷新页面后重试）'};
    }
    final baseDir = sub.dir;
    final cfg = settings.load();
    final scanner = LibraryScanner(
      roots: const [],
      libFile: paths.libraryFile,
      progressPaths: cfg.progressPaths(),
      log: log,
    );
    // 直接扫描目录，保证整理的是当前磁盘上的真实文件
    final files = await scanner.findVideos(baseDir, 3, null, null);
    if (files.isEmpty) {
      return {'ok': false, 'error': '该目录下没有找到视频文件'};
    }
    final groups = <String, List<String>>{};
    for (final f in files) {
      final lbl = sourceLabel(p.windows.basename(f));
      final key = (lbl != null && lbl.season.isNotEmpty) ? lbl.season : 'S1';
      groups.putIfAbsent(key, () => []).add(f);
    }
    final valid = groups.entries.where((e) => e.value.isNotEmpty).toList();
    if (valid.length < 2) {
      return {'ok': false, 'error': '没有检测到多个季/版本，无需整理'};
    }

    final movedNames = <String>[];
    final errors = <String>[];
    final summary = <String>[];
    for (final entry in valid) {
      final key = entry.key;
      final filePaths = entry.value;
      final dirName = seasonCn[key] ?? '${key.replaceFirst('S', '第')}季';
      final targetDir = p.windows.join(baseDir, dirName);
      try {
        Directory(targetDir).createSync(recursive: true);
      } catch (e) {
        errors.add('$dirName: 创建目录失败 ${_err(e)}');
        continue;
      }
      var n = 0;
      for (final src in filePaths) {
        // 已经在目标子目录里的跳过
        if (p.windows.dirname(src) == targetDir) {
          n++;
          continue;
        }
        final dest = p.windows.join(targetDir, p.windows.basename(src));
        if (FileSystemEntity.typeSync(dest) !=
            FileSystemEntityType.notFound) {
          errors.add('已存在同名文件：$dirName/${p.windows.basename(dest)}');
          continue;
        }
        try {
          File(src).renameSync(dest);
          migrateWatchLater(src, dest);
          movedNames.add(p.windows.basename(src));
          n++;
        } catch (e) {
          errors.add('${p.windows.basename(src)}: ${_err(e)}');
        }
      }
      summary.add('$dirName $n 个');
    }
    store.appendLog({
      'action': 'tidy-seasons',
      'dir': baseDir,
      'moved': movedNames.length,
      'summary': summary,
      'errors': errors.take(20).toList(),
    });
    _log(
      '按季整理：$baseDir → ${summary.join('、')}（移动 ${movedNames.length} 个）',
    );
    // 后台重扫，页面数据自动更新
    final cb = onRescanDir;
    if (cb != null) {
      Timer(rescanDelay, () {
        unawaited(
          cb(baseDir).catchError((Object e) {
            _log('定向扫描失败：${_err(e)}');
            return <String, dynamic>{};
          }),
        );
      });
    }
    return {
      'ok': true,
      'moved': movedNames.length,
      'summary': summary,
      'errors': errors.take(6).toList(),
    };
  }

  /// 在资源管理器中打开目录。对应 `/api/open-folder`。
  Map<String, dynamic> openFolder(Map<String, dynamic>? body) {
    final dir = body?['dir'];
    if (dir is String && dir.isNotEmpty &&
        FileSystemEntity.typeSync(dir) != FileSystemEntityType.notFound) {
      _openFolder(dir);
      return {'ok': true};
    }
    return {'ok': false};
  }

  /// 供 `rematch` 计算时间戳（保留供测试注入时钟）。
  int nowMs() => _clock();
}

String _err(Object e) {
  final s = e.toString();
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}

Object? _firstTruthy(List<Object?> values) {
  for (var i = 0; i + 1 < values.length; i++) {
    if (jtruthy(values[i])) return values[i];
  }
  return values.isEmpty ? null : values.last;
}

String _orStr(List<Object?> values) {
  final v = _firstTruthy([...values, '']);
  return jtruthy(v) ? jsString(v) : '';
}

String? _imgUrlOf(Map? x) {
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
