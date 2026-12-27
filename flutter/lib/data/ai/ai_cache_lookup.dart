import '../json_store.dart';
import '../progress/progress.dart' show jsToNumber;
import '../text/js.dart';

String _classifyKeyOf(String name, String dir) =>
    'c:${sha1Hex('$name|$dir').substring(0, 20)}';

/// 手动指定的分类覆盖（忽略 AI 开关与置信度，优先级最高）。
String? aiManualKind(
  Map<dynamic, dynamic> classify,
  String name,
  String dir,
) {
  final hit = classify[_classifyKeyOf(name, dir)];
  if (hit is! Map || hit['manual'] != true) return null;
  final kind = hit['kind'];
  if (!jtruthy(kind)) return null;
  return jsString(kind);
}

/// 从 `ai-cache.json` 的 classify 表里查询已缓存的 AI 分类结果（置信度 >= 0.7）。
///
/// 与 ai.js `classifyCached` 等价，但不依赖网络/服务实例，可在后台 Isolate 中
/// 直接基于磁盘缓存重建文库分类时使用。手动指定的条目不受置信度限制。
String? aiClassifiedKind(
  Map<dynamic, dynamic> classify,
  String name,
  String dir,
) {
  final hit = classify[_classifyKeyOf(name, dir)];
  if (hit is! Map) return null;
  final kind = hit['kind'];
  if (!jtruthy(kind)) return null;
  if (hit['manual'] == true) return jsString(kind);
  if (jsToNumber(hit['confidence']) < 0.7) return null;
  return jsString(kind);
}
