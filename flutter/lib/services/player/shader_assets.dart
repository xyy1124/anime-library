import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show ByteData, rootBundle;
import 'package:path/path.dart' as p;

import '../../core/ui_prefs.dart';

/// 随包内置的 Anime4K 着色器：按需复制到 `<root>/data/shaders/`，再交给 mpv 加载。
/// 片段/计算两套链与 Kazumi 的预设一致。
class ShaderAssets {
  ShaderAssets({
    required this.dir,
    Future<ByteData> Function(String key)? loadAsset,
  }) : _loadAsset = loadAsset ?? rootBundle.load;

  final String dir;
  final Future<ByteData> Function(String key) _loadAsset;

  static const String clampHighlights = 'Anime4K_Clamp_Highlights.glsl';
  static const String restoreS = 'Anime4K_Restore_CNN_S.glsl';
  static const String restoreM = 'Anime4K_Restore_CNN_M.glsl';
  static const String restoreVl = 'Anime4K_Restore_CNN_VL.glsl';
  static const String restoreSCompute = 'Anime4K_Restore_CNN_S_Compute.glsl';
  static const String restoreMCompute = 'Anime4K_Restore_CNN_M_Compute.glsl';
  static const String restoreVlCompute = 'Anime4K_Restore_CNN_VL_Compute.glsl';

  /// 随包提供、会被复制到数据目录的全部着色器。
  static const List<String> bundledFiles = [
    clampHighlights,
    restoreS,
    restoreM,
    restoreVl,
    restoreSCompute,
    restoreMCompute,
    restoreVlCompute,
  ];

  /// 画质档对应的着色器文件链（顺序即 mpv 应用顺序）。
  static List<String> shaderNamesFor(Anime4kMode mode, Anime4kShaderKind kind) {
    switch (mode) {
      case Anime4kMode.off:
        return const [];
      case Anime4kMode.efficiency:
        return kind == Anime4kShaderKind.compute
            ? const [clampHighlights, restoreMCompute, restoreSCompute]
            : const [clampHighlights, restoreM, restoreS];
      case Anime4kMode.quality:
        return kind == Anime4kShaderKind.compute
            ? const [clampHighlights, restoreVlCompute]
            : const [clampHighlights, restoreVl];
    }
  }

  static String assetKey(String fileName) => 'assets/shaders/$fileName';

  Future<void> _ensureFile(String fileName) async {
    final target = File(p.join(dir, fileName));
    final data = await _loadAsset(assetKey(fileName));
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    if (target.existsSync()) {
      try {
        final existing = target.readAsBytesSync();
        if (_bytesEqual(existing, bytes)) return;
      } catch (_) {
        // 读取失败时直接覆盖。
      }
    }
    target.parent.createSync(recursive: true);
    target.writeAsBytesSync(bytes, flush: true);
  }

  /// 确保当前档位所需的着色器已就位，返回它们的绝对路径；关闭档返回空列表。
  Future<List<String>> prepare(Anime4kMode mode, Anime4kShaderKind kind) async {
    final names = shaderNamesFor(mode, kind);
    if (names.isEmpty) return const [];
    for (final name in names) {
      await _ensureFile(name);
    }
    return [for (final name in names) p.join(dir, name)];
  }

  static bool _bytesEqual(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
