import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

String sha1Hex(String s) => sha1.convert(utf8.encode(s)).toString();

String md5Upper(String s) => md5.convert(utf8.encode(s)).toString().toUpperCase();

/// 读取 JSON 文件；文件缺失或内容损坏时返回 [fallback]（对应 server.js `readJson`）。
Object? readJsonFile(String file, [Object? fallback]) {
  try {
    return jsonDecode(File(file).readAsStringSync());
  } catch (_) {
    return fallback;
  }
}

int _jsonWriteSeq = 0;

/// `JSON.stringify(obj, null, 1)` 等价输出。
String stringifyJsonPretty(Object? obj) => const JsonEncoder.withIndent(' ').convert(obj);

/// 原子写 JSON（唯一临时文件名 + rename）。对应 server.js `writeJson`。
/// [mergeExisting] 为 true 时模拟 meta.json 的合并语义：
/// 先与磁盘现有对象合并，值为 null 的条目作为删除标记。
void writeJsonFile(String file, Object? obj, {bool mergeExisting = false}) {
  if (mergeExisting) {
    try {
      final cur = jsonDecode(File(file).readAsStringSync());
      if (obj is Map && cur is Map) {
        final merged = <dynamic, dynamic>{...cur, ...obj};
        for (final entry in obj.entries) {
          if (entry.value == null) merged.remove(entry.key);
        }
        obj = merged;
      }
    } catch (_) {}
    if (obj is Map) {
      for (final key in obj.keys.toList()) {
        if (obj[key] == null) obj.remove(key);
      }
    }
  }
  final tmp = '$file.$pid.${++_jsonWriteSeq}.tmp';
  File(tmp).writeAsStringSync(stringifyJsonPretty(obj));
  File(tmp).renameSync(file);
}

/// 动作日志（actions-log.json），保留最近 500 条。对应 server.js `appendLog`。
void appendActionLog(String logFile, Map<String, dynamic> entry, {int Function()? clock}) {
  final list = readJsonFile(logFile, <dynamic>[]);
  final arr = list is List ? List<dynamic>.of(list) : <dynamic>[];
  final now = (clock ?? _defaultNow)();
  arr.add({'at': now, ...entry});
  final out = arr.length > 500 ? arr.sublist(arr.length - 500) : arr;
  writeJsonFile(logFile, out);
}

int _defaultNow() => DateTime.now().millisecondsSinceEpoch;

/// Node `path.extname(f).toLowerCase()`。
String extLower(String name) => p.windows.extension(name).toLowerCase();
