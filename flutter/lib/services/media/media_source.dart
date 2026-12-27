import 'dart:io';

import '../../core/sync_config.dart';
import 'webdav_client.dart';

class ResolvedMedia {
  const ResolvedMedia({
    required this.uri,
    this.headers = const {},
    this.remote = false,
  });

  final String uri;
  final Map<String, String> headers;
  final bool remote;
}

class RemoteSubtitle {
  const RemoteSubtitle({required this.url, required this.name, this.rank = 0});

  final String url;
  final String name;
  final int rank;
}

/// 把文库里的标准路径（来自 PC 扫描的 Windows 绝对路径）解析为可播放目标。
abstract class MediaSource {
  bool canOpen(String libraryPath);

  /// 无法播放时给用户看的原因。
  String? missingReason(String libraryPath);

  Future<ResolvedMedia> resolve(String libraryPath);

  /// 远程播放时查找同目录外挂字幕；本地文件由 mpv 自动加载，返回空列表即可。
  Future<List<RemoteSubtitle>> discoverSubtitles(String libraryPath);
}

class FileMediaSource implements MediaSource {
  const FileMediaSource();

  @override
  bool canOpen(String libraryPath) => File(libraryPath).existsSync();

  @override
  String? missingReason(String libraryPath) =>
      File(libraryPath).existsSync() ? null : '文件不存在：$libraryPath';

  @override
  Future<ResolvedMedia> resolve(String libraryPath) async =>
      ResolvedMedia(uri: libraryPath);

  @override
  Future<List<RemoteSubtitle>> discoverSubtitles(String libraryPath) async =>
      const [];
}

/// WebDAV 媒体源：Android 端不挂载本地目录，直接把 PC 扫描出的路径映射为 WebDAV URL。
///
/// 映射规则：去掉盘符（`Z:\`）后的相对路径追加到 WebDAV 地址后，
/// 即 WebDAV 的基地址应指向电脑媒体根目录（例如 `Z:\`）对应的位置。
class WebDavMediaSource implements MediaSource {
  WebDavMediaSource({required this.config, WebDavClient? client})
    : client = client ?? WebDavClient(config: config);

  final WebDavConfig config;
  final WebDavClient client;

  static const List<String> subtitleExts = [
    '.ass',
    '.ssa',
    '.srt',
    '.vtt',
    '.sub',
  ];

  @override
  bool canOpen(String libraryPath) =>
      config.isConfigured && _relativeSegments(libraryPath).isNotEmpty;

  @override
  String? missingReason(String libraryPath) {
    if (!config.isConfigured) {
      return '尚未配置 WebDAV 媒体源，请在「设置 → WebDAV 媒体源」填写局域网地址';
    }
    if (_relativeSegments(libraryPath).isEmpty) {
      return '无法映射到 WebDAV 路径：$libraryPath';
    }
    return null;
  }

  List<String> _relativeSegments(String windowsPath) {
    var raw = windowsPath.trim().replaceAll('\\', '/');
    if (raw.startsWith('//')) raw = raw.substring(2);
    raw = raw.replaceFirst(RegExp(r'^[A-Za-z]:'), '');
    return raw.split('/').where((s) => s.isNotEmpty).toList();
  }

  Uri mapLibraryPath(String windowsPath) {
    final raw = WebDavConfig.normalizeBaseUrl(config.baseUrl);
    final base = Uri.tryParse(raw);
    if (base == null || base.host.isEmpty) {
      throw StateError('WebDAV 地址格式不正确');
    }
    final segments = _relativeSegments(windowsPath);
    final encoded = segments.map(Uri.encodeComponent).join('/');
    var basePath = base.path;
    while (basePath.endsWith('/')) {
      basePath = basePath.substring(0, basePath.length - 1);
    }
    final authority = base.hasPort ? '${base.host}:${base.port}' : base.host;
    final fullPath = '$basePath/$encoded';
    return Uri.parse('${base.scheme}://$authority$fullPath');
  }

  Map<String, String> _headers() {
    final auth = client.authHeader;
    return {'Authorization': ?auth};
  }

  @override
  Future<ResolvedMedia> resolve(String libraryPath) async {
    if (!config.isConfigured) {
      throw StateError(missingReason(libraryPath) ?? '尚未配置 WebDAV 媒体源');
    }
    final uri = mapLibraryPath(libraryPath);
    return ResolvedMedia(
      uri: uri.toString(),
      headers: _headers(),
      remote: true,
    );
  }

  @override
  Future<List<RemoteSubtitle>> discoverSubtitles(String libraryPath) async {
    if (!config.isConfigured) return const [];
    final raw = libraryPath.trim().replaceAll('\\', '/');
    final slash = raw.lastIndexOf('/');
    if (slash < 0) return const [];
    final dir = raw.substring(0, slash);
    final baseName = raw.substring(slash + 1);
    final dirUri = mapLibraryPath('$dir/');
    List<WebDavEntry> entries;
    try {
      entries = await client.listDirectory(dirUri);
    } catch (_) {
      return const [];
    }
    final matched = <({WebDavEntry entry, int rank})>[];
    for (final entry in entries) {
      if (entry.isCollection) continue;
      final lower = entry.name.toLowerCase();
      if (!subtitleExts.any(lower.endsWith)) continue;
      final rank = subtitleMatchRank(baseName, entry.name);
      if (rank != null) matched.add((entry: entry, rank: rank));
    }
    matched.sort((a, b) {
      final r = a.rank.compareTo(b.rank);
      return r != 0 ? r : a.entry.name.compareTo(b.entry.name);
    });
    return [
      for (final m in matched.take(8))
        RemoteSubtitle(
          url: m.entry.url.toString(),
          name: m.entry.name,
          rank: m.rank,
        ),
    ];
  }

  static String _stem(String name) {
    final nameNoDir = name.replaceAll('\\', '/').split('/').last;
    final dot = nameNoDir.lastIndexOf('.');
    return (dot > 0 ? nameNoDir.substring(0, dot) : nameNoDir).toLowerCase();
  }

  static String _normalize(String stem) =>
      stem.replaceAll(RegExp(r'[\s._\-\[\]()（）【】]+'), '');

  /// 字幕文件名匹配：返回越小越优先；null 表示不匹配。
  static int? subtitleMatchRank(String videoName, String subtitleName) {
    final v = _stem(videoName);
    final s = _stem(subtitleName);
    if (v.isEmpty || s.isEmpty) return null;
    if (s == v) return 0;
    final vn = _normalize(v);
    final sn = _normalize(s);
    if (vn.isNotEmpty && sn == vn) return 1;
    if (v.startsWith(s) || s.startsWith(v)) return 2;
    if (vn.length >= 4 && sn.contains(vn)) return 2;
    if (sn.length >= 4 && vn.contains(sn)) return 3;
    return null;
  }
}
