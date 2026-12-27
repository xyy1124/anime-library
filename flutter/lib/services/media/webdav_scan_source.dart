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

/// 手机端通过 WebDAV 扫描番剧目录：把虚拟盘符路径（如 `Z:\正追\某番`）
/// 映射到当前 WebDAV 基地址下的同名相对路径，并用 PROPFIND 列目录。
class WebDavScanSource {
  factory WebDavScanSource({
    required WebDavConfig config,
    WebDavClient? client,
  }) {
    final dav = client ?? WebDavClient(config: config);
    return WebDavScanSource._(
      config: config,
      client: dav,
      mediaSource: WebDavMediaSource(config: config, client: dav),
    );
  }

  WebDavScanSource._({
    required this.config,
    required this.client,
    required this.mediaSource,
  });

  final WebDavConfig config;
  final WebDavClient client;
  final WebDavMediaSource mediaSource;

  void _ensureConfigured() {
    if (!config.isConfigured) {
      throw ScanException('尚未配置 WebDAV 媒体源，请先在「设置 → WebDAV 媒体源」添加连接');
    }
    final invalid = WebDavClient.validateBaseUrl(config);
    if (invalid != null) throw ScanException(invalid);
  }

  Future<List<ScanDirEntry>> listDir(String dir) async {
    _ensureConfigured();
    Uri uri;
    try {
      uri = mediaSource.mapLibraryPath(dir);
    } on StateError catch (e) {
      throw ScanException(e.message);
    }
    final entries = await client.listDirectory(uri);
    final out = <ScanDirEntry>[
      for (final e in entries)
        ScanDirEntry(name: e.name, directory: e.isCollection),
    ];
    out.sort((a, b) => a.name.compareTo(b.name));
    return out;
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
    for (final item in shows) {
      if (item is! Map) continue;
      final rawRoot = item['root'] is String ? (item['root'] as String).trim() : '';
      final rawDir = item['dir'] is String ? (item['dir'] as String).trim() : '';
      final rawTag = item['tag'] is String ? (item['tag'] as String).trim() : '';
      if (rawDir.isNotEmpty) {
        final m = RegExp(r'^([A-Za-z]):[\\/]').firstMatch(rawDir);
        if (m != null) drive = m.group(1)!.toUpperCase();
      }
      if (rawRoot.isEmpty || rawDir.isEmpty) continue;
      if (templates.containsKey(rawRoot)) continue;
      templates[rawRoot] = _RootTemplate(
        name: rawRoot,
        path: p.windows.dirname(rawDir),
        tag: rawTag.isEmpty ? '正剧' : rawTag,
      );
      templateOrder.add(rawRoot);
    }

    final driveRoot = '$drive:\\';
    List<ScanDirEntry> top;
    try {
      top = await listDir(driveRoot);
    } on ScanException {
      rethrow;
    } catch (e) {
      throw ScanException('读取 WebDAV 目录失败：$e');
    }

    final roots = <RootConfig>[];
    final matched = <String>{};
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
        final path = p.windows.join(driveRoot, entry.name);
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
            Uri.tryParse(
              WebDavConfig.normalizeBaseUrl(config.baseUrl),
            )?.pathSegments.where((s) => s.isNotEmpty).toList() ??
            const <String>[];
        final segment = segments.isEmpty ? '' : segments.last;
        roots.add(
          RootConfig(
            id: _rootId(driveRoot),
            name: segment.isEmpty ? 'WebDAV' : segment,
            path: driveRoot,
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
