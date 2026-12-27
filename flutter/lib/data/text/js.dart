// 与旧版 JS 行为对齐的小工具。

/// JS 的 `String(v || '')` 语义：null / falsy → ''。
String jstr(Object? v) => v == null ? '' : v.toString();

/// 把 double 归一回 JS 的 number 表示：整数值输出 int（`12.0` → `12`）。
num jsNumber(double v) {
  if (v.isFinite && v == v.truncateToDouble() && v.abs() <= 9007199254740992) {
    return v.toInt();
  }
  return v;
}

/// JS 真值：非空字符串、非零数字。
bool jtruthy(Object? v) {
  if (v == null) return false;
  if (v is bool) return v;
  if (v is num) return v != 0 && !v.isNaN;
  if (v is String) return v.isNotEmpty;
  return true;
}

num? numOrNull(Object? v) => v is num ? v : null;
int? intOrNull(Object? v) => v is num ? v.toInt() : null;
String? strOrNull(Object? v) => v is String ? v : null;
bool truthy(Object? v) => jtruthy(v);

/// JS 里 `obj[key]` 对 Map 的取值（忽略类型不匹配）。
Object? mapGet(Object? map, String key) =>
    map is Map ? map[key] : null;

num maxNum(double a, double b) => a > b ? jsNumber(a) : jsNumber(b);

/// JS 模板字符串里插值数字/字符串的表示：整数值的 double 输出成整数。
String jsNumToString(num n) {
  if (n is int) return '$n';
  if (n.isFinite && n == n.truncateToDouble() && n.abs() <= 9007199254740992) {
    return '${n.toInt()}';
  }
  return '$n';
}

String jsString(Object? v) {
  if (v == null) return 'null';
  if (v is String) return v;
  if (v is num) return jsNumToString(v);
  if (v is bool) return v ? 'true' : 'false';
  return '$v';
}
