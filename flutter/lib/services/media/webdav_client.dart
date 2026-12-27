import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:xml/xml.dart';

import '../../core/sync_config.dart';

class WebDavException implements Exception {
  WebDavException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() =>
      statusCode == null ? message : 'WebDAV HTTP $statusCode · $message';
}

class WebDavEntry {
  const WebDavEntry({
    required this.name,
    required this.isCollection,
    required this.url,
  });

  final String name;
  final bool isCollection;
  final Uri url;
}

class _DavResponse {
  const _DavResponse(this.status, this.body, this.uri);

  final int status;
  final String body;
  final Uri uri;
}

/// 局域网 WebDAV 客户端：Basic 认证 + PROPFIND 列目录。
///
/// 兼容 OpenList / AList 等常见服务：
/// - 地址缺少 `http://` 时自动补全；
/// - 只填了网页根地址（如 `http://IP:5288`）时，测试连接会自动尝试 `/dav/`、`/webdav/`；
/// - 手动跟随 301/302/307/308 重定向并保留 PROPFIND 方法与认证头。
class WebDavClient {
  WebDavClient({
    required this.config,
    Dio? dio,
    this.timeout = const Duration(seconds: 15),
  }) : _dio = dio ?? _buildDio(config, timeout);

  final WebDavConfig config;
  final Duration timeout;
  final Dio _dio;

  static Dio _buildDio(WebDavConfig config, Duration timeout) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: timeout,
        receiveTimeout: timeout,
        sendTimeout: timeout,
        responseType: ResponseType.plain,
        validateStatus: (_) => true,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.connectionTimeout = timeout;
        client.findProxy = (_) => 'DIRECT';
        if (config.allowSelfSigned) {
          client.badCertificateCallback = (_, _, _) => true;
        }
        return client;
      },
    );
    return dio;
  }

  String? get authHeader {
    if (config.username.isEmpty && config.password.isEmpty) return null;
    final token = base64Encode(
      utf8.encode('${config.username}:${config.password}'),
    );
    return 'Basic $token';
  }

  Map<String, String> _headers({int depth = 1}) => {
    'Depth': '$depth',
    'Content-Type': 'application/xml; charset=utf-8',
    'Authorization': ?authHeader,
  };

  static const String _propfindBody =
      '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>';

  /// 校验（并规范化）WebDAV 地址；返回 null 表示可用，否则返回给用户看的原因。
  static String? validateBaseUrl(WebDavConfig config) {
    final raw = WebDavConfig.normalizeBaseUrl(config.baseUrl);
    if (raw.isEmpty) return '未填写 WebDAV 地址';
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return 'WebDAV 地址格式不正确（示例：http://127.0.0.1:5244/dav/ 或 http://192.168.1.10:5288/dav/）';
    }
    return null;
  }

  Future<_DavResponse> _propfind(Uri uri, {required int depth}) async {
    var current = _dirUri(uri);
    for (var hop = 0; hop <= 3; hop++) {
      Response<String> res;
      try {
        res = await _dio.request<String>(
          current.toString(),
          data: _propfindBody,
          options: Options(
            method: 'PROPFIND',
            headers: _headers(depth: depth),
            followRedirects: false,
            validateStatus: (_) => true,
          ),
        );
      } on DioException catch (e) {
        throw WebDavException(
          _messageFor(e, current),
          statusCode: e.response?.statusCode,
        );
      } on SocketException catch (e) {
        throw WebDavException('无法连接 WebDAV：${e.message}');
      } on HandshakeException catch (e) {
        throw WebDavException('HTTPS 握手失败：${e.message}');
      }
      final status = res.statusCode ?? 0;
      if (const {301, 302, 303, 307, 308}.contains(status)) {
        final loc = res.headers.value('location')?.trim();
        if (loc != null && loc.isNotEmpty) {
          Uri next;
          try {
            next = current.resolve(loc);
          } catch (_) {
            next = current;
          }
          final sameOrigin =
              next.scheme == current.scheme &&
              next.host == current.host &&
              next.port == current.port;
          if (sameOrigin && next != current) {
            current = _dirUri(next);
            continue;
          }
        }
      }
      return _DavResponse(status, res.data ?? '', current);
    }
    throw WebDavException('重定向次数过多', statusCode: 310);
  }

  Future<List<WebDavEntry>> listDirectory(Uri dirUri) async {
    final res = await _propfind(dirUri, depth: 1);
    if (res.status < 200 || res.status >= 300) {
      throw WebDavException(_statusText(res.status), statusCode: res.status);
    }
    return parseMultiStatus(res.body, res.uri);
  }

  /// 测试连接；成功时返回实际可用的 WebDAV 基地址（已补全协议头与 `/dav/`）。
  Future<String> testConnection() async {
    final invalid = validateBaseUrl(config);
    if (invalid != null) throw WebDavException(invalid);
    final uri = Uri.parse(WebDavConfig.normalizeBaseUrl(config.baseUrl));
    final direct = _dirUri(uri);
    final first = await _propfind(direct, depth: 0);
    if (_davSuccess(first)) return first.uri.toString();

    // OpenList / AList 网页根地址：自动尝试其 WebDAV 入口。
    if (direct.path == '/' || direct.path.isEmpty) {
      WebDavException? authError;
      WebDavException? otherError;
      for (final suffix in const ['dav/', 'webdav/']) {
        final candidate = direct.resolve(suffix);
        _DavResponse res;
        try {
          res = await _propfind(candidate, depth: 0);
        } on WebDavException catch (e) {
          if (e.statusCode == null) rethrow;
          otherError ??= e;
          continue;
        }
        if (_davSuccess(res)) return res.uri.toString();
        final err = WebDavException(
          _statusText(res.status),
          statusCode: res.status,
        );
        if (res.status == 401 || res.status == 403) {
          authError ??= err;
        } else {
          otherError ??= err;
        }
      }
      if (authError != null) throw authError;
      if (otherError != null) throw otherError;
    }

    if (first.status < 200 || first.status >= 300) {
      throw WebDavException(_statusText(first.status), statusCode: first.status);
    }
    throw WebDavException(
      '该地址不是 WebDAV 入口（OpenList 请使用 http://电脑IP:端口/dav/）',
      statusCode: first.status,
    );
  }

  static bool _davSuccess(_DavResponse res) {
    if (res.status < 200 || res.status >= 300) return false;
    if (res.status == 207) return true;
    final body = res.body.trim();
    if (body.isEmpty) return true;
    return body.toLowerCase().contains('multistatus');
  }

  static Uri _dirUri(Uri uri) {
    if (uri.path.endsWith('/')) return uri;
    return uri.replace(path: '${uri.path}/');
  }

  static String _messageFor(DioException e, Uri uri) {
    final err = e.error;
    if (err is HandshakeException) {
      return 'HTTPS 握手失败：若服务器为 HTTP 地址，请把地址改为 http:// 开头';
    }
    final target = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return '连接超时（$target）：请确认端口正确；OpenList 在手机本机时主机填 127.0.0.1，'
            '在电脑上时手机需与电脑在同一 Wi-Fi 并填电脑局域网 IP';
      case DioExceptionType.connectionError:
        return '无法连接 $target：请确认 OpenList 已启动且端口正确；'
            'OpenList 在手机本机时主机填 127.0.0.1，在电脑上时需同一 Wi-Fi 并填电脑局域网 IP';
      case DioExceptionType.badCertificate:
        return 'HTTPS 证书校验失败（可在设置中开启「允许自签名证书」）';
      default:
        final detail = (e.message ?? err?.toString() ?? '').trim();
        return detail.isEmpty ? '网络错误（$target）' : '网络错误（$target）：$detail';
    }
  }

  static String _statusText(int status) => switch (status) {
    400 => '请求被拒绝（请确认地址为 WebDAV 入口，OpenList 通常为 /dav/）',
    401 => '用户名或密码错误（OpenList 请填写登录账号，并确认该账号允许 WebDAV 访问）',
    403 => '没有访问权限（请在 OpenList 用户权限中允许该账号访问 WebDAV 或该目录）',
    404 => '地址不存在（OpenList 的 WebDAV 入口通常为 http://电脑IP:端口/dav/，后接媒体目录）',
    405 => '该地址不是 WebDAV 入口（OpenList 请使用 http://电脑IP:端口/dav/）',
    >= 500 => 'WebDAV 服务器内部错误（HTTP $status）',
    _ => '请求失败（HTTP $status）',
  };

  /// 解析 PROPFIND 的 multistatus XML，返回目录内条目（不含目录自身）。
  static List<WebDavEntry> parseMultiStatus(String xmlText, Uri base) {
    final out = <WebDavEntry>[];
    if (xmlText.trim().isEmpty) return out;
    XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlText);
    } catch (_) {
      return out;
    }
    final basePath = _normalizePath(base.path);
    for (final resp in doc.descendants.whereType<XmlElement>()) {
      if (resp.name.local != 'response') continue;
      String? href;
      var isCollection = false;
      for (final child in resp.descendants.whereType<XmlElement>()) {
        if (child.name.local == 'href' && href == null) {
          href = child.innerText.trim();
        }
        if (child.name.local == 'collection') {
          isCollection = true;
        }
      }
      if (href == null || href.isEmpty) continue;
      Uri resolved;
      try {
        resolved = base.resolve(href);
      } catch (_) {
        continue;
      }
      final path = _normalizePath(resolved.path);
      if (path == basePath) continue;
      final segments = resolved.pathSegments
          .where((s) => s.isNotEmpty)
          .toList();
      if (segments.isEmpty) continue;
      final name = segments.last;
      if (name.isEmpty) continue;
      out.add(
        WebDavEntry(name: name, isCollection: isCollection, url: resolved),
      );
    }
    return out;
  }

  static String _normalizePath(String path) {
    var p = path;
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    return p;
  }
}
