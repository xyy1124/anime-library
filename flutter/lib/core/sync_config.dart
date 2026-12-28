import 'dart:convert';
import 'dart:io';

/// 编译期默认值（通过 `--dart-define` / `--dart-define-from-file` 注入）。
/// 源码里不保存真实密钥；测试环境为空字符串。
class SyncDefaults {
  SyncDefaults._();

  static const String endpoint = String.fromEnvironment('S3_ENDPOINT');
  static const String region = String.fromEnvironment('S3_REGION');
  static const String bucket = String.fromEnvironment('S3_BUCKET');
  static const String prefix = String.fromEnvironment(
    'S3_PREFIX',
    defaultValue: 'anime-library',
  );
  static const String accessKey = String.fromEnvironment('S3_ACCESS_KEY');
  static const String secretKey = String.fromEnvironment('S3_SECRET_KEY');
  static const String addressing = String.fromEnvironment(
    'S3_ADDRESSING',
    defaultValue: 'virtual',
  );
  static const String tlsVerifySkip = String.fromEnvironment(
    'S3_TLS_VERIFY_SKIP',
    defaultValue: 'true',
  );
  static const String timeoutSec = String.fromEnvironment(
    'S3_TIMEOUT_SEC',
    defaultValue: '60',
  );
  static const String concurrency = String.fromEnvironment(
    'S3_CONCURRENCY',
    defaultValue: '8',
  );
  static const String proxy = String.fromEnvironment('S3_PROXY');
}

class SyncConfig {
  const SyncConfig({
    this.enabled = true,
    this.autoSync = true,
    this.endpoint = '',
    this.region = 'cn-shanghai',
    this.bucket = '',
    this.prefix = 'anime-library',
    this.accessKey = '',
    this.secretKey = '',
    this.addressing = 'virtual',
    this.tlsVerifySkip = true,
    this.timeoutSec = 60,
    this.concurrency = 8,
    this.proxy = '',
  });

  final bool enabled;
  final bool autoSync;
  final String endpoint;
  final String region;
  final String bucket;
  final String prefix;
  final String accessKey;
  final String secretKey;

  /// `virtual`（Virtual-hosted-style）或 `path`（Path-style）。
  final String addressing;
  final bool tlsVerifySkip;
  final int timeoutSec;
  final int concurrency;

  /// 访问 S3 时使用的代理（可留空直连）。
  final String proxy;

  bool get isConfigured =>
      endpoint.trim().isNotEmpty &&
      bucket.trim().isNotEmpty &&
      accessKey.trim().isNotEmpty &&
      secretKey.trim().isNotEmpty;

  bool get usesVirtualHostedStyle => addressing.trim().toLowerCase() != 'path';

  String get normalizedPrefix {
    var value = prefix.trim().replaceAll('\\', '/');
    while (value.startsWith('/')) {
      value = value.substring(1);
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  String objectKey(String name) {
    final clean = name.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
    final pre = normalizedPrefix;
    return pre.isEmpty ? clean : '$pre/$clean';
  }

  static int _readInt(Object? raw, int fallback, int low, int high) {
    if (raw is num && raw.isFinite) {
      final v = raw.round();
      if (v >= low && v <= high) return v;
    }
    if (raw is String) {
      final v = int.tryParse(raw.trim());
      if (v != null && v >= low && v <= high) return v;
    }
    return fallback;
  }

  static bool _readBool(Object? raw, bool fallback) {
    if (raw is bool) return raw;
    if (raw is String) {
      final s = raw.trim().toLowerCase();
      if (s == 'true' || s == '1' || s == 'yes') return true;
      if (s == 'false' || s == '0' || s == 'no') return false;
    }
    if (raw is num) return raw != 0;
    return fallback;
  }

  static String _normalizePrefix(String raw) {
    var value = raw.trim().replaceAll('\\', '/');
    while (value.startsWith('/')) {
      value = value.substring(1);
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  static String _readString(Object? raw, String fallback) =>
      raw is String ? raw.trim() : fallback;

  factory SyncConfig.fromJson(Map<String, dynamic> json) => SyncConfig(
    enabled: _readBool(json['enabled'], true),
    autoSync: _readBool(json['autoSync'], true),
    endpoint: _readString(json['endpoint'], ''),
    region: _readString(json['region'], 'cn-shanghai'),
    bucket: _readString(json['bucket'], ''),
    prefix: _normalizePrefix(_readString(json['prefix'], 'anime-library')),
    accessKey: _readString(json['accessKey'], ''),
    secretKey: _readString(json['secretKey'], ''),
    addressing:
        _readString(
              json['addressing'] ?? json['addressingStyle'],
              'virtual',
            ).toLowerCase() ==
            'path'
        ? 'path'
        : 'virtual',
    tlsVerifySkip: _readBool(json['tlsVerifySkip'], true),
    timeoutSec: _readInt(json['timeoutSec'] ?? json['timeout'], 60, 5, 600),
    concurrency: _readInt(json['concurrency'], 8, 1, 32),
    proxy: _readString(json['proxy'], ''),
  );

  Map<String, dynamic> toJson() => {
    'version': 1,
    'enabled': enabled,
    'autoSync': autoSync,
    'endpoint': endpoint,
    'region': region,
    'bucket': bucket,
    'prefix': prefix,
    'accessKey': accessKey,
    'secretKey': secretKey,
    'addressing': addressing,
    'tlsVerifySkip': tlsVerifySkip,
    'timeoutSec': timeoutSec,
    'concurrency': concurrency,
    'proxy': proxy,
  };

  SyncConfig copyWith({
    bool? enabled,
    bool? autoSync,
    String? endpoint,
    String? region,
    String? bucket,
    String? prefix,
    String? accessKey,
    String? secretKey,
    String? addressing,
    bool? tlsVerifySkip,
    int? timeoutSec,
    int? concurrency,
    String? proxy,
  }) => SyncConfig(
    enabled: enabled ?? this.enabled,
    autoSync: autoSync ?? this.autoSync,
    endpoint: endpoint ?? this.endpoint,
    region: region ?? this.region,
    bucket: bucket ?? this.bucket,
    prefix: prefix ?? this.prefix,
    accessKey: accessKey ?? this.accessKey,
    secretKey: secretKey ?? this.secretKey,
    addressing: addressing ?? this.addressing,
    tlsVerifySkip: tlsVerifySkip ?? this.tlsVerifySkip,
    timeoutSec: timeoutSec ?? this.timeoutSec,
    concurrency: concurrency ?? this.concurrency,
    proxy: proxy ?? this.proxy,
  );

  /// 编译期默认配置（`--dart-define-from-file`）。
  static SyncConfig fromEnvironment() => SyncConfig.fromJson({
    'enabled': SyncDefaults.endpoint.isNotEmpty,
    'autoSync': true,
    'endpoint': SyncDefaults.endpoint,
    'region': SyncDefaults.region.isEmpty ? 'cn-shanghai' : SyncDefaults.region,
    'bucket': SyncDefaults.bucket,
    'prefix': SyncDefaults.prefix,
    'accessKey': SyncDefaults.accessKey,
    'secretKey': SyncDefaults.secretKey,
    'addressing': SyncDefaults.addressing,
    'tlsVerifySkip': SyncDefaults.tlsVerifySkip,
    'timeoutSec': SyncDefaults.timeoutSec,
    'concurrency': SyncDefaults.concurrency,
    'proxy': SyncDefaults.proxy,
  });
}

class SyncConfigStore {
  SyncConfigStore(this.file);

  final String file;

  /// 读取 `<data>/sync.json`；不存在或损坏时回退到编译期默认值。
  SyncConfig load() {
    try {
      final decoded = jsonDecode(File(file).readAsStringSync());
      if (decoded is Map<String, dynamic>) return SyncConfig.fromJson(decoded);
      if (decoded is Map) {
        return SyncConfig.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // 首次启动或文件损坏。
    }
    return SyncConfig.fromEnvironment();
  }

  void saveSync(SyncConfig config) {
    final target = File(file);
    target.parent.createSync(recursive: true);
    final temp = File('$file.tmp-$pid');
    temp.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(config.toJson()),
      flush: true,
    );
    temp.renameSync(file);
  }

  /// 把编译期默认值展开写入 `sync.json`（PC 首次配置时使用）。
  SyncConfig ensureFile(SyncConfig config) {
    if (!File(file).existsSync()) saveSync(config);
    return load();
  }
}

/// WebDAV 媒体源配置（Android 端通过局域网 WebDAV 直接读取视频，不挂载本地）。
class WebDavConfig {
  const WebDavConfig({
    this.baseUrl = '',
    this.username = '',
    this.password = '',
    this.allowSelfSigned = true,
    this.virtualRoot = '',
  });

  /// WebDAV 地址；不一定是电脑媒体根目录，可通过 [virtualRoot] 指定对应关系。
  final String baseUrl;
  final String username;
  final String password;
  final bool allowSelfSigned;

  /// 可选的电脑端虚拟目录前缀（如 `Z:\动漫`）；留空时自动识别。
  final String virtualRoot;

  bool get isConfigured => baseUrl.trim().isNotEmpty;

  /// 规范化虚拟目录前缀：统一反斜杠/盘符大小写；空串或非法格式返回空串。
  static String normalizeVirtualRoot(String raw) {
    var v = raw.trim().replaceAll('/', '\\');
    if (v.isEmpty) return '';
    while (v.length > 2 && v.endsWith('\\')) {
      if (RegExp(r'^[A-Za-z]:\\$').hasMatch(v)) break;
      v = v.substring(0, v.length - 1);
    }
    final m = RegExp(r'^([A-Za-z]):(.*)$').firstMatch(v);
    if (m == null) return '';
    final drive = m.group(1)!.toUpperCase();
    final rest = m.group(2)!;
    final segs = rest
        .split(RegExp(r'\\+'))
        .where((s) => s.isNotEmpty && s != '.')
        .toList();
    if (segs.any((s) => s == '..')) return '';
    if (segs.isEmpty) return '$drive:\\';
    return '$drive:\\${segs.join('\\')}';
  }

  /// 规范化 WebDAV 地址：去掉首尾空白/零宽字符；缺协议头时补 `http://`
  /// （如 `192.168.1.10:5288/dav` → `http://192.168.1.10:5288/dav`）。
  static String normalizeBaseUrl(String raw) {
    var v = raw.replaceAll(
      RegExp(
        '^[\\s\\u3000\\u200B-\\u200D\\uFEFF]+|[\\s\\u3000\\u200B-\\u200D\\uFEFF]+\$',
      ),
      '',
    );
    if (v.isEmpty) return '';
    final lower = v.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return v;
    }
    if (lower.startsWith('http:/') || lower.startsWith('https:/')) {
      final colon = v.indexOf(':');
      final scheme = lower.startsWith('https') ? 'https' : 'http';
      final rest = v.substring(colon + 1).replaceFirst(RegExp(r'^/+'), '');
      return '$scheme://$rest';
    }
    if (!v.contains('://')) {
      return v.startsWith('//') ? 'http:$v' : 'http://$v';
    }
    return v;
  }

  factory WebDavConfig.fromJson(Map<String, dynamic> json) => WebDavConfig(
    baseUrl: normalizeBaseUrl(
      json['baseUrl'] is String ? json['baseUrl'] as String : '',
    ),
    username: json['username'] is String
        ? (json['username'] as String).trim()
        : '',
    password: json['password'] is String ? json['password'] as String : '',
    allowSelfSigned: json['allowSelfSigned'] is bool
        ? json['allowSelfSigned'] as bool
        : true,
    virtualRoot: normalizeVirtualRoot(
      json['virtualRoot'] is String ? json['virtualRoot'] as String : '',
    ),
  );

  Map<String, dynamic> toJson() => {
    'version': 1,
    'baseUrl': normalizeBaseUrl(baseUrl),
    'username': username,
    'password': password,
    'allowSelfSigned': allowSelfSigned,
    'virtualRoot': normalizeVirtualRoot(virtualRoot),
  };

  WebDavConfig copyWith({
    String? baseUrl,
    String? username,
    String? password,
    bool? allowSelfSigned,
    String? virtualRoot,
  }) => WebDavConfig(
    baseUrl: baseUrl ?? this.baseUrl,
    username: username ?? this.username,
    password: password ?? this.password,
    allowSelfSigned: allowSelfSigned ?? this.allowSelfSigned,
    virtualRoot: virtualRoot ?? this.virtualRoot,
  );
}

class WebDavConfigStore {
  WebDavConfigStore(this.file);

  final String file;

  WebDavConfig load() {
    try {
      final decoded = jsonDecode(File(file).readAsStringSync());
      if (decoded is Map) {
        return WebDavConfig.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return const WebDavConfig();
  }

  void saveSync(WebDavConfig config) {
    final target = File(file);
    target.parent.createSync(recursive: true);
    // 保留多连接列表（connections / activeId），只更新当前生效连接对应的旧版字段。
    Map<String, dynamic> existing = <String, dynamic>{};
    try {
      final decoded = jsonDecode(target.readAsStringSync());
      if (decoded is Map) existing = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    final merged = <String, dynamic>{
      ...existing,
      ...config.toJson(),
      if (existing.containsKey('connections')) 'version': 2,
    };
    final temp = File('$file.tmp-$pid');
    temp.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(merged),
      flush: true,
    );
    temp.renameSync(file);
  }
}

/// 自动识别出的「WebDAV 地址 → 电脑虚拟目录前缀」映射，保存在本地
/// `data/webdav-map.json`，不参与 S3 同步。
class WebDavMappingStore {
  WebDavMappingStore(this.file);

  final String file;

  static String _key(String baseUrl) {
    final normalized = WebDavConfig.normalizeBaseUrl(baseUrl);
    return normalized.replaceFirst(RegExp(r'/+$'), '');
  }

  Map<String, String> _readAll() {
    try {
      final decoded = jsonDecode(File(file).readAsStringSync());
      if (decoded is Map && decoded['mappings'] is Map) {
        final out = <String, String>{};
        (decoded['mappings'] as Map).forEach((key, value) {
          if (key is String && value is String) {
            final norm = WebDavConfig.normalizeVirtualRoot(value);
            if (key.trim().isNotEmpty && norm.isNotEmpty) out[key] = norm;
          }
        });
        return out;
      }
    } catch (_) {}
    return <String, String>{};
  }

  void _writeAll(Map<String, String> mappings) {
    final target = File(file);
    target.parent.createSync(recursive: true);
    final temp = File('$file.tmp-$pid');
    temp.writeAsStringSync(
      const JsonEncoder.withIndent('  ')
          .convert({'version': 1, 'mappings': mappings}),
      flush: true,
    );
    temp.renameSync(file);
  }

  String? read(String baseUrl) {
    final key = _key(baseUrl);
    if (key.isEmpty) return null;
    return _readAll()[key];
  }

  /// 保存映射；空前缀或盘符根（`Z:\`，与旧行为等价）会清除已保存的映射。
  void write(String baseUrl, String virtualRoot) {
    final key = _key(baseUrl);
    if (key.isEmpty) return;
    final normalized = WebDavConfig.normalizeVirtualRoot(virtualRoot);
    final mappings = _readAll();
    final rootOnly = RegExp(r'^[A-Za-z]:\\$').hasMatch(normalized);
    if (normalized.isEmpty || rootOnly) {
      if (mappings.remove(key) != null) _writeAll(mappings);
      return;
    }
    if (mappings[key] == normalized) return;
    mappings[key] = normalized;
    _writeAll(mappings);
  }

  void clear(String baseUrl) => write(baseUrl, '');
}
