import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:xml/xml.dart';

import '../../core/sync_config.dart';

class S3Exception implements Exception {
  S3Exception(this.message, {this.statusCode, this.code});

  final String message;
  final int? statusCode;
  final String? code;

  @override
  String toString() {
    final parts = <String>[
      if (statusCode != null) 'HTTP $statusCode',
      if (code != null && code!.isNotEmpty) code!,
      message,
    ];
    return parts.join(' · ');
  }
}

class S3Object {
  const S3Object({
    required this.key,
    required this.size,
    this.etag = '',
    this.lastModified = '',
  });

  final String key;
  final int size;
  final String etag;
  final String lastModified;
}

/// AWS Signature Version 4 工具（纯函数，便于单元测试）。
class S3Signer {
  S3Signer._();

  static String uriEncode(String value, {bool encodeSlash = true}) {
    final bytes = utf8.encode(value);
    final sb = StringBuffer();
    for (final b in bytes) {
      final c = b;
      final unreserved =
          (c >= 0x41 && c <= 0x5A) ||
          (c >= 0x61 && c <= 0x7A) ||
          (c >= 0x30 && c <= 0x39) ||
          c == 0x2D ||
          c == 0x5F ||
          c == 0x2E ||
          c == 0x7E;
      if (unreserved) {
        sb.writeCharCode(c);
      } else if (c == 0x2F && !encodeSlash) {
        sb.write('/');
      } else {
        sb.write('%${c.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      }
    }
    return sb.toString();
  }

  static String sha256Hex(List<int> data) => sha256.convert(data).toString();

  static List<int> _hmac(List<int> key, String data) =>
      Hmac(sha256, key).convert(utf8.encode(data)).bytes;

  static String buildCanonicalQuery(Map<String, String> query) {
    if (query.isEmpty) return '';
    final pairs =
        <MapEntry<String, String>>[
          for (final e in query.entries)
            MapEntry(uriEncode(e.key), uriEncode(e.value)),
        ]..sort((a, b) {
          final k = a.key.compareTo(b.key);
          return k != 0 ? k : a.value.compareTo(b.value);
        });
    return pairs.map((e) => '${e.key}=${e.value}').join('&');
  }

  static String buildCanonicalRequest({
    required String method,
    required String canonicalUri,
    required String canonicalQuery,
    required Map<String, String> headers,
    required String payloadHash,
  }) {
    final lower = <String, String>{
      for (final e in headers.entries)
        e.key.toLowerCase(): e.value.trim().replaceAll(RegExp(r'\s+'), ' '),
    };
    final names = lower.keys.toList()..sort();
    final canonicalHeaders = names
        .map((name) => '$name:${lower[name]}\n')
        .join();
    final signedHeaders = names.join(';');
    return [
      method.toUpperCase(),
      canonicalUri,
      canonicalQuery,
      canonicalHeaders,
      signedHeaders,
      payloadHash,
    ].join('\n');
  }

  static String buildAuthorization({
    required String method,
    required String canonicalUri,
    required String canonicalQuery,
    required Map<String, String> headers,
    required List<int> payload,
    required String accessKey,
    required String secretKey,
    required String region,
    required String service,
    required DateTime nowUtc,
  }) {
    final amzDate = S3Signer.amzDate(nowUtc);
    final date = amzDate.substring(0, 8);
    final payloadHash = sha256Hex(payload);
    final allHeaders = <String, String>{
      ...headers,
      'x-amz-content-sha256': payloadHash,
      'x-amz-date': amzDate,
    };
    final lowerNames = allHeaders.keys.map((k) => k.toLowerCase()).toList()
      ..sort();
    final signedHeaders = lowerNames.join(';');
    final canonicalRequest = buildCanonicalRequest(
      method: method,
      canonicalUri: canonicalUri,
      canonicalQuery: canonicalQuery,
      headers: allHeaders,
      payloadHash: payloadHash,
    );
    final scope = '$date/$region/$service/aws4_request';
    final stringToSign = [
      'AWS4-HMAC-SHA256',
      amzDate,
      scope,
      sha256Hex(utf8.encode(canonicalRequest)),
    ].join('\n');
    final kDate = _hmac(utf8.encode('AWS4$secretKey'), date);
    final kRegion = _hmac(kDate, region);
    final kService = _hmac(kRegion, service);
    final kSigning = _hmac(kService, 'aws4_request');
    final signature = Hmac(
      sha256,
      kSigning,
    ).convert(utf8.encode(stringToSign)).toString();
    return 'AWS4-HMAC-SHA256 '
        'Credential=$accessKey/$scope, '
        'SignedHeaders=$signedHeaders, '
        'Signature=$signature';
  }

  static String amzDate(DateTime time) {
    final u = time.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${u.year.toString().padLeft(4, '0')}${two(u.month)}${two(u.day)}'
        'T${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
  }
}

/// S3 操作抽象（生产实现 [S3Client]，测试可注入假实现）。
abstract class S3Api {
  Future<List<S3Object>> listObjects(String prefix);
  Future<Uint8List?> getObject(String key);
  Future<String?> headEtag(String key);
  Future<void> putObject(
    String key,
    List<int> bytes, {
    String contentType = 'application/octet-stream',
  });
  Future<void> deleteObject(String key);
  Future<void> testConnection();
  void close();
}

/// 轻量 S3 兼容客户端（SigV4，支持 Virtual-hosted / Path-style）。
///
/// 对阿里云 OSS 等 S3 兼容服务提供 list/get/put/head/delete，
/// 只访问 `SyncConfig.prefix` 下的对象，不触碰同一存储桶里的其它数据。
class S3Client implements S3Api {
  S3Client({required this.config, Dio? dio, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now,
      _dio = dio ?? _buildDio(config),
      _ownsDio = dio == null;

  final SyncConfig config;
  final DateTime Function() _clock;
  final Dio _dio;
  final bool _ownsDio;

  static Dio _buildDio(SyncConfig config) {
    final timeout = Duration(seconds: config.timeoutSec.clamp(5, 600));
    final dio = Dio(
      BaseOptions(
        connectTimeout: timeout,
        receiveTimeout: timeout,
        sendTimeout: timeout,
        responseType: ResponseType.bytes,
        validateStatus: (_) => true,
        followRedirects: true,
        maxRedirects: 5,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        client.connectionTimeout = timeout;
        final proxy = config.proxy.trim();
        if (proxy.isNotEmpty) {
          final uri = Uri.tryParse(proxy);
          if (uri != null && uri.host.isNotEmpty) {
            var port = uri.port;
            if (port == 0) port = uri.scheme == 'https' ? 443 : 80;
            client.findProxy = (_) => 'PROXY ${uri.host}:$port';
          }
        } else {
          client.findProxy = (_) => 'DIRECT';
        }
        if (config.tlsVerifySkip) {
          client.badCertificateCallback = (_, _, _) => true;
        }
        return client;
      },
    );
    return dio;
  }

  Uri _endpointUri() {
    var raw = config.endpoint.trim();
    if (raw.isEmpty) throw S3Exception('未填写 Endpoint');
    if (!raw.contains('://')) raw = 'http://$raw';
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty) {
      throw S3Exception('Endpoint 格式不正确');
    }
    return uri;
  }

  ({String url, String canonicalUri, String hostHeader}) _target(
    String key,
    Map<String, String> query,
  ) {
    final endpoint = _endpointUri();
    final bucket = config.bucket.trim();
    if (bucket.isEmpty) throw S3Exception('未填写 Bucket');
    final virtual = config.usesVirtualHostedStyle;
    final baseSegments = endpoint.pathSegments
        .where((s) => s.isNotEmpty)
        .toList();
    final keySegments = key
        .split('/')
        .where((s) => s.isNotEmpty)
        .map((s) => S3Signer.uriEncode(s))
        .toList();
    final segments = virtual
        ? [...baseSegments.map(S3Signer.uriEncode), ...keySegments]
        : [
            S3Signer.uriEncode(bucket),
            ...baseSegments.map(S3Signer.uriEncode),
            ...keySegments,
          ];
    final canonicalUri = segments.isEmpty ? '/' : '/${segments.join('/')}';
    final hostPart = endpoint.hasPort
        ? '${endpoint.host}:${endpoint.port}'
        : endpoint.host;
    final hostHeader = virtual ? '$bucket.$hostPart' : hostPart;
    final canonicalQuery = S3Signer.buildCanonicalQuery(query);
    final url =
        '${endpoint.scheme}://$hostHeader$canonicalUri'
        '${canonicalQuery.isEmpty ? '' : '?$canonicalQuery'}';
    return (url: url, canonicalUri: canonicalUri, hostHeader: hostHeader);
  }

  Future<Response<List<int>>> _send({
    required String method,
    required String key,
    Map<String, String> query = const {},
    List<int> body = const [],
    Map<String, String> headers = const {},
    bool allowStatus = false,
  }) async {
    final t = _target(key, query);
    final signHeaders = <String, String>{'host': t.hostHeader, ...headers};
    final now = _clock().toUtc();
    final amzDate = S3Signer.amzDate(now);
    final auth = S3Signer.buildAuthorization(
      method: method,
      canonicalUri: t.canonicalUri,
      canonicalQuery: S3Signer.buildCanonicalQuery(query),
      headers: signHeaders,
      payload: body,
      accessKey: config.accessKey.trim(),
      secretKey: config.secretKey.trim(),
      region: config.region.trim().isEmpty ? 'us-east-1' : config.region.trim(),
      service: 's3',
      nowUtc: now,
    );
    final requestHeaders = <String, String>{
      ...headers,
      // 关闭透明 gzip：否则 OSS 对较大对象的 HEAD/GET 返回 content-encoding: gzip
      // 并省略 ETag，导致无法用 ETag 跳过未变化的元数据文件。
      'accept-encoding': 'identity',
      'Authorization': auth,
      'x-amz-content-sha256': S3Signer.sha256Hex(body),
      'x-amz-date': amzDate,
    };
    // 避免 Dio 覆盖 Host 头（部分 S3 服务需要显式的 bucket.host）。
    requestHeaders['Host'] = t.hostHeader;
    try {
      final res = await _dio.request<List<int>>(
        t.url,
        data: body.isEmpty ? null : Uint8List.fromList(body),
        options: Options(
          method: method,
          headers: requestHeaders,
          responseType: ResponseType.bytes,
          validateStatus: (_) => true,
        ),
      );
      final status = res.statusCode ?? 0;
      if (!allowStatus && (status < 200 || status >= 300)) {
        throw _errorFrom(status, res.data);
      }
      return res;
    } on S3Exception {
      rethrow;
    } on TimeoutException {
      throw S3Exception('请求超时');
    } on DioException catch (e) {
      final inner = e.error;
      if (inner is SocketException) {
        throw S3Exception('连接失败：${inner.message}');
      }
      throw S3Exception('网络错误：${e.message ?? e.type.name}');
    } on SocketException catch (e) {
      throw S3Exception('连接失败：${e.message}');
    }
  }

  S3Exception _errorFrom(int status, List<int>? bytes) {
    String? code;
    String? message;
    if (bytes != null && bytes.isNotEmpty) {
      try {
        final text = utf8.decode(bytes, allowMalformed: true);
        final doc = XmlDocument.parse(text);
        code = doc.findAllElements('Code').firstOrNull?.innerText.trim();
        message = doc.findAllElements('Message').firstOrNull?.innerText.trim();
      } catch (_) {
        final text = utf8.decode(bytes, allowMalformed: true).trim();
        if (text.isNotEmpty && text.length < 300) message = text;
      }
    }
    final fallback = switch (status) {
      401 || 403 => '鉴权失败，请检查 Access Key / Secret Key 与权限',
      404 => '对象或存储桶不存在',
      _ => '请求失败',
    };
    return S3Exception(
      (message == null || message.isEmpty) ? fallback : message,
      statusCode: status,
      code: code,
    );
  }

  /// 列出指定前缀下的全部对象（自动翻页）。
  @override
  Future<List<S3Object>> listObjects(String prefix) async {
    final out = <S3Object>[];
    String? token;
    do {
      final query = <String, String>{
        'list-type': '2',
        'max-keys': '1000',
        'prefix': prefix,
        'continuation-token': ?token,
      };
      final res = await _send(method: 'GET', key: '', query: query);
      final text = utf8.decode(res.data ?? const [], allowMalformed: true);
      XmlDocument doc;
      try {
        doc = XmlDocument.parse(text);
      } catch (_) {
        throw S3Exception('无法解析对象列表响应', statusCode: res.statusCode);
      }
      final root = doc.rootElement;
      String? child(XmlElement parent, String name) {
        for (final e in parent.childElements) {
          if (e.name.local == name) return e.innerText.trim();
        }
        return null;
      }

      for (final contents in root.childElements) {
        if (contents.name.local != 'Contents') continue;
        final key = child(contents, 'Key');
        if (key == null || key.isEmpty) continue;
        out.add(
          S3Object(
            key: key,
            size: int.tryParse(child(contents, 'Size') ?? '') ?? 0,
            etag: (child(contents, 'ETag') ?? '').replaceAll('"', ''),
            lastModified: child(contents, 'LastModified') ?? '',
          ),
        );
      }
      final truncated =
          (child(root, 'IsTruncated') ?? '').toLowerCase() == 'true';
      final next = child(root, 'NextContinuationToken');
      token = truncated && next != null && next.isNotEmpty ? next : null;
    } while (token != null);
    return out;
  }

  @override
  Future<Uint8List?> getObject(String key) async {
    final res = await _send(method: 'GET', key: key, allowStatus: true);
    final status = res.statusCode ?? 0;
    if (status == 404) return null;
    if (status < 200 || status >= 300) {
      throw _errorFrom(status, res.data);
    }
    return Uint8List.fromList(res.data ?? const []);
  }

  Future<Uint8List?> headObject(String key) async {
    final res = await _send(method: 'HEAD', key: key, allowStatus: true);
    final status = res.statusCode ?? 0;
    if (status == 404) return null;
    if (status < 200 || status >= 300) {
      throw _errorFrom(status, res.data);
    }
    return Uint8List(0);
  }

  @override
  Future<String?> headEtag(String key) async {
    final res = await _send(method: 'HEAD', key: key, allowStatus: true);
    final status = res.statusCode ?? 0;
    if (status == 404) return null;
    if (status < 200 || status >= 300) {
      throw _errorFrom(status, res.data);
    }
    return res.headers.value('etag')?.replaceAll('"', '').trim().toLowerCase();
  }

  @override
  Future<void> putObject(
    String key,
    List<int> bytes, {
    String contentType = 'application/octet-stream',
  }) async {
    final res = await _send(
      method: 'PUT',
      key: key,
      body: bytes,
      headers: {'content-type': contentType},
    );
    final status = res.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw _errorFrom(status, res.data);
    }
  }

  Future<void> putJson(String key, Object value) {
    final bytes = utf8.encode(jsonEncode(value));
    return putObject(
      key,
      bytes,
      contentType: 'application/json; charset=utf-8',
    );
  }

  @override
  Future<void> deleteObject(String key) async {
    final res = await _send(method: 'DELETE', key: key, allowStatus: true);
    final status = res.statusCode ?? 0;
    if (status == 404) return;
    if (status < 200 || status >= 300) {
      throw _errorFrom(status, res.data);
    }
  }

  /// 测试连接：仅列出当前前缀下的 1 个对象，不写入任何数据。
  @override
  Future<void> testConnection() async {
    final query = <String, String>{
      'list-type': '2',
      'max-keys': '1',
      'prefix': config.normalizedPrefix.isEmpty
          ? ''
          : '${config.normalizedPrefix}/',
    };
    final res = await _send(method: 'GET', key: '', query: query);
    final status = res.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw _errorFrom(status, res.data);
    }
  }

  @override
  void close() {
    if (_ownsDio) _dio.close(force: true);
  }
}
