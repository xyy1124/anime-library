import 'dart:convert';
import 'dart:io';

import 'sync_config.dart';

/// 一条已保存的 WebDAV 连接（对应「编辑连接」表单）。
///
/// 相比完整 URL，主机/IP、端口、路径分开保存，换网时只需改主机或切换连接。
class WebDavConnection {
  const WebDavConnection({
    required this.id,
    required this.name,
    this.protocol = defaultProtocol,
    required this.host,
    this.port = 0,
    this.path = defaultPath,
    this.anonymous = false,
    this.username = '',
    this.password = '',
    this.https = false,
    this.allowSelfSigned = true,
    this.virtualRoot = '',
  });

  final String id;
  final String name;
  final String protocol;
  final String host;

  /// 0 表示使用协议默认端口（http 80 / https 443）。
  final int port;
  final String path;
  final bool anonymous;
  final String username;
  final String password;
  final bool https;
  final bool allowSelfSigned;

  /// 可选的电脑端虚拟目录前缀（如 `Z:\动漫`）；留空时自动识别。
  final String virtualRoot;

  static const String defaultProtocol = 'webdav';
  static const String defaultPath = '/dav/';

  bool get isConfigured => host.trim().isNotEmpty;

  String get scheme => https ? 'https' : 'http';

  int get effectivePort => port > 0 ? port : (https ? 443 : 80);

  String get normalizedPath {
    var p = path.trim().replaceAll('\\', '/');
    if (p.isEmpty) return '/';
    if (!p.startsWith('/')) p = '/$p';
    return p;
  }

  String get baseUrl {
    final h = host.trim();
    final defaultPort = https ? 443 : 80;
    final portPart = (port <= 0 || port == defaultPort) ? '' : ':$port';
    return '$scheme://$h$portPart$normalizedPath';
  }

  /// 转换为媒体源使用的单地址配置；匿名访问时不携带用户名密码。
  WebDavConfig toConfig() => WebDavConfig(
    baseUrl: baseUrl,
    username: anonymous ? '' : username.trim(),
    password: anonymous ? '' : password,
    allowSelfSigned: allowSelfSigned,
    virtualRoot: WebDavConfig.normalizeVirtualRoot(virtualRoot),
  );

  WebDavConnection copyWith({
    String? id,
    String? name,
    String? protocol,
    String? host,
    int? port,
    String? path,
    bool? anonymous,
    String? username,
    String? password,
    bool? https,
    bool? allowSelfSigned,
    String? virtualRoot,
  }) => WebDavConnection(
    id: id ?? this.id,
    name: name ?? this.name,
    protocol: protocol ?? this.protocol,
    host: host ?? this.host,
    port: port ?? this.port,
    path: path ?? this.path,
    anonymous: anonymous ?? this.anonymous,
    username: username ?? this.username,
    password: password ?? this.password,
    https: https ?? this.https,
    allowSelfSigned: allowSelfSigned ?? this.allowSelfSigned,
    virtualRoot: virtualRoot ?? this.virtualRoot,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'protocol': protocol,
    'host': host,
    'port': port,
    'path': path,
    'anonymous': anonymous,
    'username': username,
    'password': password,
    'https': https,
    'allowSelfSigned': allowSelfSigned,
    'virtualRoot': WebDavConfig.normalizeVirtualRoot(virtualRoot),
  };

  factory WebDavConnection.fromJson(Map<String, dynamic> json) {
    final rawPort = json['port'];
    var port = 0;
    if (rawPort is num && rawPort.isFinite) {
      port = rawPort.round();
    } else if (rawPort is String) {
      port = int.tryParse(rawPort.trim()) ?? 0;
    }
    if (port < 0 || port > 65535) port = 0;
    final path = json['path'] is String ? (json['path'] as String).trim() : '';
    final host = json['host'] is String ? (json['host'] as String).trim() : '';
    return WebDavConnection(
      id: json['id'] is String ? json['id'] as String : '',
      name: json['name'] is String ? (json['name'] as String).trim() : '',
      protocol: defaultProtocol,
      host: host,
      port: port,
      path: path.isEmpty ? defaultPath : path,
      anonymous: json['anonymous'] is bool ? json['anonymous'] as bool : false,
      username: json['username'] is String
          ? (json['username'] as String).trim()
          : '',
      password: json['password'] is String ? json['password'] as String : '',
      https: json['https'] is bool ? json['https'] as bool : false,
      allowSelfSigned: json['allowSelfSigned'] is bool
          ? json['allowSelfSigned'] as bool
          : true,
      virtualRoot: WebDavConfig.normalizeVirtualRoot(
        json['virtualRoot'] is String ? json['virtualRoot'] as String : '',
      ),
    );
  }

  /// URI 路径转为可编辑/可读的解码路径（保留末尾斜杠），如 `/dav/115/动漫/`。
  static String displayPath(Uri uri) {
    if (uri.pathSegments.isEmpty) return '/';
    final joined = uri.pathSegments.join('/');
    return uri.path.endsWith('/') ? '/$joined/' : '/$joined';
  }

  /// 从旧版单地址配置迁移（例如 `http://192.168.1.10:5244/dav/115/`）。
  factory WebDavConnection.fromConfig(
    WebDavConfig cfg, {
    required String id,
    String? name,
  }) {
    final raw = WebDavConfig.normalizeBaseUrl(cfg.baseUrl);
    final uri = Uri.tryParse(raw);
    final https = uri?.scheme == 'https';
    final host = uri?.host ?? raw.trim();
    final port = (uri != null && uri.hasPort) ? uri.port : 0;
    final path = uri != null ? displayPath(uri) : '/';
    final anonymous = cfg.username.isEmpty && cfg.password.isEmpty;
    final display = (name ?? '').trim();
    return WebDavConnection(
      id: id,
      name: display.isNotEmpty ? display : (host.isNotEmpty ? host : 'WebDAV'),
      host: host,
      port: port,
      path: path,
      anonymous: anonymous,
      username: cfg.username,
      password: cfg.password,
      https: https,
      allowSelfSigned: cfg.allowSelfSigned,
      virtualRoot: cfg.virtualRoot,
    );
  }

  /// 解析用户在「主机/IP 地址」输入框里可能粘贴的完整地址或 `主机:端口`。
  /// 未出现的部分返回 null/0，交由调用方保留原有值。
  static ({String host, int port, String? path, bool? https}) parseHostField(
    String input,
  ) {
    final v = input.trim();
    bool? https;
    String? path;
    var hostPart = v;
    final schemeMatch = RegExp(
      r'^(https?)://',
      caseSensitive: false,
    ).firstMatch(v);
    if (schemeMatch != null) {
      https = schemeMatch.group(1)!.toLowerCase() == 'https';
      hostPart = v.substring(schemeMatch.end);
    }
    final slash = hostPart.indexOf('/');
    if (slash >= 0) {
      path = hostPart.substring(slash);
      hostPart = hostPart.substring(0, slash);
    }
    var port = 0;
    final colon = hostPart.lastIndexOf(':');
    if (colon > 0 && !hostPart.endsWith(']')) {
      final parsed = int.tryParse(hostPart.substring(colon + 1));
      if (parsed != null && parsed >= 0 && parsed <= 65535) {
        port = parsed;
        hostPart = hostPart.substring(0, colon);
      }
    }
    return (host: hostPart.trim(), port: port, path: path, https: https);
  }
}

class WebDavConnectionsState {
  const WebDavConnectionsState({this.connections = const [], this.activeId});

  final List<WebDavConnection> connections;
  final String? activeId;

  WebDavConnection? get active {
    for (final c in connections) {
      if (c.id == activeId) return c;
    }
    return null;
  }

  bool get hasActive => active != null;
}

/// 读写 `data/webdav.json`：同时保留旧版单地址字段（当前生效连接的 baseUrl 等），
/// 并额外保存 `connections` / `activeId` 供多条连接一键切换。
class WebDavConnectionsStore {
  WebDavConnectionsStore(this.file);

  final String file;

  Map<String, dynamic>? _readMap() {
    try {
      final decoded = jsonDecode(File(file).readAsStringSync());
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  /// 文件是否已是多连接格式（用于判断旧版单地址配置是否需要迁移落盘）。
  bool hasConnectionsFormat() => _readMap()?['connections'] is List;

  WebDavConnectionsState load() {
    final map = _readMap();
    if (map == null) return const WebDavConnectionsState();
    final rawList = map['connections'];
    final list = <WebDavConnection>[];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is! Map) continue;
        final conn = WebDavConnection.fromJson(Map<String, dynamic>.from(item));
        if (conn.id.isEmpty || conn.host.isEmpty) continue;
        list.add(conn);
      }
    }
    if (list.isNotEmpty) {
      var activeId = map['activeId'] is String
          ? map['activeId'] as String
          : null;
      if (activeId == null || !list.any((c) => c.id == activeId)) {
        activeId = list.first.id;
      }
      return WebDavConnectionsState(connections: list, activeId: activeId);
    }
    // 旧版单地址配置迁移为一条「默认连接」。
    final legacy = WebDavConfig.fromJson(map);
    if (!legacy.isConfigured) return const WebDavConnectionsState();
    final migrated = WebDavConnection.fromConfig(
      legacy,
      id: 'default',
      name: '默认连接',
    );
    return WebDavConnectionsState(
      connections: [migrated],
      activeId: migrated.id,
    );
  }

  void save(WebDavConnectionsState state) {
    final target = File(file);
    target.parent.createSync(recursive: true);
    final active = state.active;
    final cfg = active?.toConfig() ?? const WebDavConfig();
    final map = <String, dynamic>{
      'version': 2,
      'baseUrl': cfg.baseUrl,
      'username': cfg.username,
      'password': cfg.password,
      'allowSelfSigned': cfg.allowSelfSigned,
      'virtualRoot': cfg.virtualRoot,
      'activeId': state.activeId,
      'connections': [for (final c in state.connections) c.toJson()],
    };
    final temp = File('$file.tmp-$pid');
    temp.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(map),
      flush: true,
    );
    temp.renameSync(file);
  }
}
