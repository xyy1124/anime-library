import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anime_library/data/network/http_transport.dart';
import 'package:path/path.dart' as p;

/// 脚本化的假传输层：记录每个请求，由 [handler] 决定响应或抛错（模拟网络失败）。
class FakeTransport implements HttpTransport {
  FakeTransport(this.handler);

  final Future<HttpResponse> Function(HttpRequestSpec req) handler;
  final List<HttpRequestSpec> requests = [];

  List<String> get urls => [for (final r in requests) r.url];

  @override
  Future<HttpResponse> send(HttpRequestSpec request) {
    requests.add(request);
    return handler(request);
  }
}

HttpResponse jsonResponse(int status, Object? body) => HttpResponse(
  status: status,
  bytes: Uint8List.fromList(utf8.encode(jsonEncode(body))),
);

HttpResponse textResponse(int status, String text) => HttpResponse(
  status: status,
  bytes: Uint8List.fromList(utf8.encode(text)),
);

HttpResponse bytesResponse(int status, List<int> bytes, {int fill = 0}) {
  final Uint8List data;
  if (bytes.isEmpty && fill > 0) {
    data = Uint8List(fill);
    data.fillRange(0, fill, 1);
  } else {
    data = Uint8List.fromList(bytes);
  }
  return HttpResponse(status: status, bytes: data);
}

/// 网络失败（curl 层面的连接错误 / 超时）。
Future<HttpResponse> networkError(HttpRequestSpec req) async {
  throw HttpTransportException('模拟网络失败：${req.url}');
}

String w(String a, [String? b, String? c, String? d]) {
  var out = a;
  for (final part in [b, c, d]) {
    if (part != null) out = p.windows.join(out, part);
  }
  return out;
}

void putJson(String file, Object? value) {
  final f = File(file);
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(jsonEncode(value));
}

Map<String, dynamic> readJsonMap(String file) =>
    jsonDecode(File(file).readAsStringSync()) as Map<String, dynamic>;

Object? readJsonAny(String file) =>
    jsonDecode(File(file).readAsStringSync());

/// 可手动推进的毫秒时钟（配合会推进时钟的假 delay 使用）。
class FakeClock {
  FakeClock([this.ms = 1000000]);

  int ms;

  int call() => ms;

  void advance(int delta) => ms += delta;
}
