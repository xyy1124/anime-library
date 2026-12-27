import 'dart:ffi';

import 'package:ffi/ffi.dart';

typedef _UcolOpenNative = Pointer<Void> Function(Pointer<Utf8>, Pointer<Int32>);
typedef _UcolOpenDart = Pointer<Void> Function(Pointer<Utf8>, Pointer<Int32>);
typedef _UcolSetAttrNative = Void Function(
  Pointer<Void>,
  Int32,
  Int32,
  Pointer<Int32>,
);
typedef _UcolSetAttrDart = void Function(Pointer<Void>, int, int, Pointer<Int32>);
typedef _UcolStrCollNative = Int32 Function(
  Pointer<Void>,
  Pointer<Uint16>,
  Int32,
  Pointer<Uint16>,
  Int32,
);
typedef _UcolStrCollDart = int Function(
  Pointer<Void>,
  Pointer<Uint16>,
  int,
  Pointer<Uint16>,
  int,
);

/// 与 Node `String.prototype.localeCompare(other, 'zh-CN', { numeric: true })`
/// 对齐的排序比较器：直接调用 Windows 自带的 ICU（`icu.dll`，zh-CN + numeric）。
/// ICU 不可用时退回「数字段按数值比较 + 码元比较」的近似实现。
class ZhNumericCollator {
  ZhNumericCollator._();

  static bool _initTried = false;
  static Pointer<Void>? _collator;
  static _UcolStrCollDart? _strColl;

  // ICU ucol.h: UCOL_NUMERIC_COLLATION = 7，UCOL_ON = 17。
  static const int _attrNumericCollation = 7;
  static const int _on = 17;

  static void _ensure() {
    if (_initTried) return;
    _initTried = true;
    try {
      final lib = DynamicLibrary.open('icu.dll');
      final open = lib.lookupFunction<_UcolOpenNative, _UcolOpenDart>('ucol_open');
      final setAttr = lib.lookupFunction<_UcolSetAttrNative, _UcolSetAttrDart>(
        'ucol_setAttribute',
      );
      final strColl = lib.lookupFunction<_UcolStrCollNative, _UcolStrCollDart>(
        'ucol_strcoll',
      );
      final status = calloc<Int32>()..value = 0;
      final locale = 'zh-CN'.toNativeUtf8();
      final collator = open(locale, status);
      malloc.free(locale);
      if (collator == nullptr) {
        calloc.free(status);
        return;
      }
      // status 为负数是警告（如回退到根排序规则），排序器仍可用。
      setAttr(collator, _attrNumericCollation, _on, status);
      calloc.free(status);
      _collator = collator;
      _strColl = strColl;
    } catch (_) {
      // 非 Windows 或系统缺少 icu.dll。
    }
  }

  /// 返回 <0 / 0 / >0。
  static int compare(String a, String b) {
    if (identical(a, b) || a == b) return 0;
    _ensure();
    final collator = _collator;
    final strColl = _strColl;
    if (collator == null || strColl == null) return _fallback(a, b);
    final pa = a.toNativeUtf16();
    final pb = b.toNativeUtf16();
    final r = strColl(
      collator,
      pa.cast<Uint16>(),
      a.length,
      pb.cast<Uint16>(),
      b.length,
    );
    malloc.free(pa);
    malloc.free(pb);
    return r == 0 ? 0 : (r < 0 ? -1 : 1);
  }

  static int _fallback(String a, String b) {
    final ra = _chunks(a);
    final rb = _chunks(b);
    final n = ra.length < rb.length ? ra.length : rb.length;
    for (var i = 0; i < n; i++) {
      final x = ra[i];
      final y = rb[i];
      final xNum = x.codeUnitAt(0) >= 0x30 && x.codeUnitAt(0) <= 0x39;
      final yNum = y.codeUnitAt(0) >= 0x30 && y.codeUnitAt(0) <= 0x39;
      int c;
      if (xNum && yNum) {
        final bx = _stripZeros(x);
        final by = _stripZeros(y);
        if (bx.length != by.length) {
          c = bx.length - by.length;
        } else {
          c = bx.compareTo(by);
        }
        if (c == 0) c = x.length - y.length;
      } else {
        c = x.toLowerCase().compareTo(y.toLowerCase());
      }
      if (c != 0) return c;
    }
    final c = a.length - b.length;
    return c == 0 ? a.compareTo(b) : c;
  }

  static String _stripZeros(String digits) {
    var i = 0;
    while (i < digits.length - 1 && digits.codeUnitAt(i) == 0x30) {
      i++;
    }
    return digits.substring(i);
  }

  static List<String> _chunks(String s) {
    final out = <String>[];
    final buffer = StringBuffer();
    var digit = false;
    void flush() {
      if (buffer.isNotEmpty) {
        out.add(buffer.toString());
        buffer.clear();
      }
    }

    for (final rune in s.runes) {
      final ch = String.fromCharCode(rune);
      final isDigit = rune >= 0x30 && rune <= 0x39;
      if (buffer.isNotEmpty && isDigit != digit) flush();
      digit = isDigit;
      buffer.write(ch);
    }
    flush();
    return out;
  }
}

/// 稳定排序：JS 的 Array.prototype.sort 是稳定的，Dart 的 List.sort 不是。
void stableSort<T>(List<T> list, int Function(T a, T b) compare) {
  if (list.length < 2) return;
  final order = List<int>.generate(list.length, (i) => i);
  order.sort((i, j) {
    final c = compare(list[i], list[j]);
    return c != 0 ? c : i.compareTo(j);
  });
  final copy = List<T>.of(list);
  for (var i = 0; i < order.length; i++) {
    list[i] = copy[order[i]];
  }
}
