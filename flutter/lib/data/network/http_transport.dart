import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

/// 单次 HTTP 请求（对应旧版 `runCurl` 的参数集合）。
class HttpRequestSpec {
  HttpRequestSpec({
    required this.method,
    required this.url,
    this.headers = const {},
    this.body,
    this.proxy,
    this.timeout = const Duration(seconds: 30),
    this.followRedirects = true,
  });

  final String method;
  final String url;
  final Map<String, String> headers;
  final String? body;

  /// 代理地址（如 `http://127.0.0.1:7890`）；null 表示直连（`--noproxy *`）。
  final String? proxy;
  final Duration timeout;
  final bool followRedirects;
}

class HttpResponse {
  HttpResponse({
    required this.status,
    required this.bytes,
    this.headers = const {},
  });

  final int status;
  final Uint8List bytes;
  final Map<String, String> headers;

  String get text => utf8.decode(bytes, allowMalformed: true);
}

/// 网络传输抽象：生产环境用 [DioHttpTransport]，测试可注入脚本化的假实现。
abstract class HttpTransport {
  Future<HttpResponse> send(HttpRequestSpec request);
}

class HttpTransportException implements Exception {
  HttpTransportException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 基于 dio 的传输层：按代理地址缓存 Dio 实例（直连 / 各代理端口各一个），
/// 统一返回字节与状态码，不因非 2xx 抛异常（对齐 curl `-s` 行为）。
class DioHttpTransport implements HttpTransport {
  DioHttpTransport({this.connectTimeout = const Duration(seconds: 10)});

  final Duration connectTimeout;
  final Map<String, Dio> _clients = {};

  Dio _dioFor(String? proxy) {
    final key = proxy ?? '';
    return _clients.putIfAbsent(key, () {
      final dio = Dio(
        BaseOptions(
          connectTimeout: connectTimeout,
          responseType: ResponseType.bytes,
          validateStatus: (_) => true,
          followRedirects: true,
          maxRedirects: 5,
        ),
      );
      dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () {
          final client = HttpClient();
          client.connectionTimeout = connectTimeout;
          if (proxy != null && proxy.isNotEmpty) {
            final rule = _proxyRule(proxy);
            if (rule != null) client.findProxy = (_) => rule;
          } else {
            client.findProxy = (_) => 'DIRECT';
          }
          return client;
        },
      );
      return dio;
    });
  }

  static String? _proxyRule(String proxy) {
    final uri = Uri.tryParse(proxy);
    if (uri == null || uri.host.isEmpty) return null;
    var port = uri.port;
    if (port == 0) port = uri.scheme == 'https' ? 443 : 80;
    return 'PROXY ${uri.host}:$port';
  }

  @override
  Future<HttpResponse> send(HttpRequestSpec request) async {
    final dio = _dioFor(request.proxy);
    try {
      final res = await dio
          .request<List<int>>(
            request.url,
            data: request.body,
            options: Options(
              method: request.method,
              headers: request.headers,
              responseType: ResponseType.bytes,
              followRedirects: request.followRedirects,
              validateStatus: (_) => true,
            ),
          )
          .timeout(request.timeout);
      final data = res.data;
      final bytes = data == null
          ? Uint8List(0)
          : Uint8List.fromList(data);
      final headers = <String, String>{};
      res.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join(', ');
      });
      return HttpResponse(
        status: res.statusCode ?? 0,
        bytes: bytes,
        headers: headers,
      );
    } on TimeoutException {
      throw HttpTransportException('请求超时：${request.url}');
    } on DioException catch (e) {
      throw HttpTransportException(_dioMessage(e));
    } on SocketException catch (e) {
      throw HttpTransportException(e.message);
    }
  }

  static String _dioMessage(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return '请求超时';
      case DioExceptionType.connectionError:
        return '连接失败：${e.message ?? e.error ?? ''}';
      default:
        return e.message ?? e.error?.toString() ?? '网络错误';
    }
  }

  void close() {
    for (final dio in _clients.values) {
      try {
        dio.close(force: true);
      } catch (_) {}
    }
    _clients.clear();
  }
}
