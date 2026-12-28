import 'package:path/path.dart' as p;

import '../../core/sync_config.dart';
import '../../data/json_store.dart';
import '../../data/scanning/scanner.dart';
import 'media_source.dart';
import 'webdav_client.dart';

class _RootTemplate {
  const _RootTemplate({
    required this.name,
    required this.path,
    required this.tag,
  });

  final String name;
  final String path;
  final String tag;
}

/// 手机端通过 WebDAV 扫描番剧目录：把虚拟盘符路径（如 `Z:\动漫\正追\某番`）
/// 映射到当前 WebDAV 基地址下的相对路径，并用 PROPFIND 列目录。
///
/// 若 WebDAV 地址对应电脑上更深的目录（如 `/dav/115/动漫/` 对应 `Z:\动漫`），
/// 扫描时自动识别电脑目录前缀并写入本地映射，供播放与后续扫描复用；
/// 也可在连接配置里手动指定前缀覆盖自动识别。
class WebDavScanSource {
  factory WebDavScanSource({
    required WebDavConfig config,
    WebDavClient? client,
    String? mappingFile,
  }) {
    final dav = client ?? WebDavClient(config: config);
    return WebDavScanSource._(
      config: config,
      client: dav,
      mappingFile: mappingFile,
    );
  }

  WebDavScanSource._({
    required this.config,
    required this.client,
    this.mappingFile,
  });

  final WebDavConfig config;
  final WebDavClient client;
  final String? mappingFile;

  String? _activeRoot;

  void _ensureConfigured() {
    if (!config.isConfigured) {
      throw ScanException('尚未配置 WebDAV 媒体源，请先在「设置 → WebDAV 媒体源」添加连接');
    }
    final invalid = WebDavClient.validateBaseUrl(config);
    if (invalid != null) throw ScanException(invalid);
  }

  Uri _baseUri() {
    final raw = WebDavConfig.normalizeBaseUrl(config.baseUrl);
    final base = Uri.tryParse(raw);
    if (base == null || base.host.isEmpty) {
      throw ScanException('WebDAV 地址格式不正确');
    }
    final path = base.path.endsWith('/') ? base.path : '${base.path}/';
    return base.replace(path: path);
  }

  static String _normalized(String path) =>
      WebDavConfig.normalizeVirtualRoot(path);

  static bool _isRootOnly(String path) =>
      RegExp(r'^[A-Za-z]:\\$').hasMatch(path);

  static bool _isUnderOrEqual(String parent, String child) {
    final pth = _normalized(parent).toLowerCase();
    final cth = _normalized(child).toLowerCase();
    if (pth.isEmpty || cth.isEmpty) return false;
    if (pth == cth) return true;
    final base = pth.endsWith('\\') ? pth : '$pth\\';
    return cth.startsWith(base);
  }

  /// [dir] 相对 [prefix] 的路径段；不在前缀下时返回 null。
  static List<String>? _relativeSegments(String prefix, String dir) {
    final root = _normalized(prefix);
    final full = _normalized(dir);
    if (root.isEmpty || full.isEmpty) return null;
    final rootSlash = root.replaceAll('\\', '/').toLowerCase();
    final fullSlash = full.replaceAll('\\', '/').toLowerCase();
    final base = rootSlash.endsWith('/') ? rootSlash : '$rootSlash/';
    if (!fullSlash.startsWith(base)) return null;
    final tail = full.replaceAll('\\', '/').substring(base.length);
    return tail.split('/').where((s) => s.isNotEmpty).toList();
  }

  /// 从番剧目录向上枚举候选电脑前缀（如 `Z:\动漫\正追`、`Z:\动漫`、`Z:\`）。
  static List<String> _ancestorPrefixes(List<String> showDirs) {
    final out = <String>[];
    for (final raw in showDirs) {
      final dir = _normalized(raw);
      if (dir.isEmpty) continue;
      var current = _normalized(p.windows.dirname(dir));
      for (var i = 0; i < 32 && current.isNotEmpty; i++) {
        if (!out.contains(current)) out.add(current);
        if (_isRootOnly(current)) break;
        final parent = _normalized(p.windows.dirname(current));
        if (parent.isEmpty || parent == current) break;
        current = parent;
      }
    }
    return out;
  }

  Future<List<ScanDirEntry>> _listUri(Uri uri) async {
    final entries = await client.listDirectory(uri);
    final out = <ScanDirEntry>[
      for (final e in entries)
        ScanDirEntry(name: e.name, directory: e.isCollection),
    ];
    out.sort((a, b) => a.name.compareTo(b.name));
    return out;
  }

  Future<List<ScanDirEntry>> listDir(String dir) async {
    _ensureConfigured();
    final media = WebDavMediaSource(
      config: config,
      client: client,
      virtualRoot: _activeRoot,
      mappingFile: mappingFile,
    );
    Uri uri;
    try {
      uri = media.mapLibraryPath(dir);
    } on StateError catch (e) {
      throw ScanException(e.message);
    }
    return _listUri(uri);
  }

  static String _rootId(String path) =>
      sha1Hex(path.toLowerCase()).substring(0, 12);

  static String _guessTag(String name) {
    if (name.contains('追') || name.contains('新')) return '在追';
    if (name.contains('完结') || name.contains('完結')) return '完结';
    return '正剧';
  }

  static bool _hidden(String name) =>
      name.startsWith('.') || name == r'$RECYCLE.BIN';

  static bool _isVideoName(String name) =>
      defaultVideoExts.any((ext) => name.toLowerCase().endsWith(ext));

  /// 根据文库里的电脑目录与 WebDAV 顶层目录自动识别虚拟前缀。
  Future<String?> _detectPrefix({
    required List<String> showDirs,
    required List<ScanDirEntry> top,
  }) async {
    if (showDirs.isEmpty) return null;
    final topNames = {
      for (final e in top)
        if (e.directory && !_hidden(e.name)) e.name.toLowerCase(),
    };
    if (topNames.isEmpty) return null;

    final scored = <({String prefix, int matched, int depth})>[];
    for (final prefix in _ancestorPrefixes(showDirs)) {
      var matched = 0;
      for (final dir in showDirs) {
        final rel = _relativeSegments(prefix, dir);
        if (rel == null || rel.isEmpty) continue;
        if (topNames.contains(rel.first.toLowerCase())) matched++;
      }
      if (matched > 0) {
        scored.add((prefix: prefix, matched: matched, depth: prefix.length));
      }
    }
    scored.sort((a, b) {
      final byMatched = b.matched.compareTo(a.matched);
      if (byMatched != 0) return byMatched;
      return b.depth.compareTo(a.depth);
    });

    for (final candidate in scored.take(8)) {
      final sampleDirs = <String>[];
      for (final dir in showDirs) {
        final rel = _relativeSegments(candidate.prefix, dir);
        if (rel == null || rel.isEmpty) continue;
        if (!topNames.contains(rel.first.toLowerCase())) continue;
        if (!sampleDirs.contains(dir)) sampleDirs.add(dir);
        if (sampleDirs.length >= 2) break;
      }
      if (sampleDirs.isEmpty) continue;
      final probe = WebDavMediaSource(
        config: config,
        client: client,
        virtualRoot: candidate.prefix,
      );
      for (final dir in sampleDirs) {
        try {
          final uri = probe.mapLibraryPath(dir);
          await client.listDirectory(uri);
          return candidate.prefix;
        } catch (_) {}
      }
    }
    return null;
  }

  /// 空文库时用 WebDAV 地址最后一段猜电脑目录前缀（如 `/dav/115/动漫/` → `Z:\动漫`）。
  String? _urlHintPrefix(String drive) {
    final uri = Uri.tryParse(WebDavConfig.normalizeBaseUrl(config.baseUrl));
    if (uri == null) return null;
    final segments = uri.pathSegments
        .where((s) => s.trim().isNotEmpty)
        .toList();
    if (segments.isEmpty) return null;
    final last = segments.last.trim();
    final lower = last.toLowerCase();
    if (last.isEmpty || RegExp(r'^\d+$').hasMatch(last)) return null;
    if (lower == 'dav' || lower == 'webdav') return null;
    return WebDavConfig.normalizeVirtualRoot('$drive:\\$last');
  }

  /// 根据当前文库（S3 同步来的电脑端根目录/分类）与 WebDAV 顶层目录解析扫描根。
  Future<List<RootConfig>> resolveRoots({required String libraryFile}) async {
    _ensureConfigured();
    final lib = readJsonFile(libraryFile, null);
    final shows = lib is Map && lib['shows'] is List
        ? lib['shows'] as List
        : const [];
    var drive = 'Z';
    final templates = <String, _RootTemplate>{};
    final templateOrder = <String>[];
    final showDirs = <String>[];
    for (final item in shows) {
      if (item is! Map) continue;
      final rawRoot = item['root'] is String
          ? (item['root'] as String).trim()
          : '';
      final rawDir = item['dir'] is String
          ? (item['dir'] as String).trim()
          : '';
      final rawTag = item['tag'] is String
          ? (item['tag'] as String).trim()
          : '';
      if (rawDir.isNotEmpty) {
        final m = RegExp(r'^([A-Za-z]):[\\/]').firstMatch(rawDir);
        if (m != null) drive = m.group(1)!.toUpperCase();
        final normDir = _normalized(rawDir);
        if (normDir.isNotEmpty && !showDirs.contains(normDir)) {
          showDirs.add(normDir);
        }
      }
      if (rawRoot.isEmpty || rawDir.isEmpty) continue;
      if (templates.containsKey(rawRoot)) continue;
      final parentRaw = p.windows.dirname(rawDir);
      final parentNorm = _normalized(parentRaw);
      templates[rawRoot] = _RootTemplate(
        name: rawRoot,
        path: parentNorm.isEmpty ? parentRaw : parentNorm,
        tag: rawTag.isEmpty ? '正剧' : rawTag,
      );
      templateOrder.add(rawRoot);
    }

    final driveRoot = '$drive:\\';
    List<ScanDirEntry> top;
    try {
      top = await _listUri(_baseUri());
    } on ScanException {
      rethrow;
    } catch (e) {
      throw ScanException('读取 WebDAV 目录失败：$e');
    }

    final mapStore = WebDavMappingStore(
      mappingFile ?? p.join(p.dirname(libraryFile), 'webdav-map.json'),
    );
    String? saved;
    try {
      saved = mapStore.read(config.baseUrl);
    } catch (_) {}

    final manual = _normalized(config.virtualRoot);
    late String prefix;
    if (manual.isNotEmpty) {
      prefix = manual;
    } else {
      String? detected;
      if (showDirs.isNotEmpty) {
        if (saved != null &&
            showDirs.every((d) => _isUnderOrEqual(saved!, d))) {
          detected = saved;
        } else {
          detected = await _detectPrefix(showDirs: showDirs, top: top);
        }
      } else {
        detected = saved ?? _urlHintPrefix(drive);
      }
      if (detected != null && detected.isNotEmpty) {
        prefix = detected;
        try {
          mapStore.write(config.baseUrl, prefix);
        } catch (_) {}
      } else if (saved != null &&
          showDirs.any((d) => _isUnderOrEqual(saved!, d))) {
        prefix = saved;
      } else {
        prefix = driveRoot;
        if (saved != null && showDirs.isNotEmpty) {
          try {
            mapStore.clear(config.baseUrl);
          } catch (_) {}
        }
      }
    }
    _activeRoot = prefix;

    final roots = <RootConfig>[];
    final matched = <String>{};
    final prefixTemplates = [
      for (final t in templates.values)
        if (_normalized(t.path).toLowerCase() == prefix.toLowerCase()) t,
    ];
    if (prefixTemplates.isNotEmpty) {
      // 电脑端根目录正好等于识别出的前缀（如根为 Z:\动漫、WebDAV 指向 动漫），
      // 顶层列出的就是番剧/子目录，直接使用该根，不再把顶层目录逐个当根。
      for (final template in prefixTemplates) {
        if (matched.contains(template.name)) continue;
        matched.add(template.name);
        roots.add(
          RootConfig(
            id: _rootId(template.path),
            name: template.name,
            path: template.path,
            tag: template.tag,
          ),
        );
      }
    } else {
      for (final entry in top) {
        if (!entry.directory || _hidden(entry.name)) continue;
        _RootTemplate? template = templates[entry.name];
        if (template == null) {
          for (final candidate in templates.values) {
            if (p.windows.basename(candidate.path).toLowerCase() ==
                entry.name.toLowerCase()) {
              template = candidate;
              break;
            }
          }
        }
        if (template != null) {
          matched.add(template.name);
          roots.add(
            RootConfig(
              id: _rootId(template.path),
              name: template.name,
              path: template.path,
              tag: template.tag,
            ),
          );
        } else {
          final path = p.windows.join(prefix, entry.name);
          final hasTemplatesUnder = templates.values.any(
            (t) => _isUnderOrEqual(path, t.path),
          );
          if (hasTemplatesUnder) continue;
          roots.add(
            RootConfig(
              id: _rootId(path),
              name: entry.name,
              path: path,
              tag: _guessTag(entry.name),
            ),
          );
        }
      }
    }

    // 电脑端配置过、但本次 WebDAV 顶层未列出的根仍保留：扫描失败时会记录缺失并
    // 保留旧条目，不会把该根下已有番剧从文库中移除。
    for (final name in templateOrder) {
      if (matched.contains(name)) continue;
      final template = templates[name]!;
      roots.add(
        RootConfig(
          id: _rootId(template.path),
          name: template.name,
          path: template.path,
          tag: template.tag,
        ),
      );
    }

    if (roots.isEmpty) {
      if (top.any((e) => !e.directory && _isVideoName(e.name))) {
        final segments =
            Uri.tryParse(WebDavConfig.normalizeBaseUrl(config.baseUrl))
                ?.pathSegments
                .where((s) => s.isNotEmpty)
                .toList() ??
            const <String>[];
        final segment = segments.isEmpty ? '' : segments.last;
        final name = _isRootOnly(prefix)
            ? (segment.isEmpty ? 'WebDAV' : segment)
            : p.windows.basename(prefix);
        roots.add(
          RootConfig(
            id: _rootId(prefix),
            name: name.isEmpty ? 'WebDAV' : name,
            path: prefix,
            tag: '正剧',
          ),
        );
      } else {
        throw ScanException('WebDAV 根目录下没有可扫描的番剧文件夹');
      }
    }
    return roots;
  }
}
