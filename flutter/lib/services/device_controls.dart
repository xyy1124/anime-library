import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 手机系统原生控制：屏幕亮度（Android 窗口亮度）与媒体音量（AudioManager）。
/// 桌面端或插件不可用时返回 null/false，由调用方回退到软件实现。
class DeviceControls {
  static const MethodChannel _channel = MethodChannel(
    'anime_library/device_controls',
  );

  bool get isSupported => !kIsWeb && Platform.isAndroid;

  Future<double?> getBrightness() async {
    if (!isSupported) return null;
    try {
      final value = await _channel.invokeMethod<num>('getBrightness');
      return value?.toDouble().clamp(0.0, 1.0);
    } catch (_) {
      return null;
    }
  }

  Future<bool> setBrightness(double value) async {
    if (!isSupported) return false;
    try {
      await _channel.invokeMethod<void>('setBrightness', {
        'value': value.clamp(0.0, 1.0).toDouble(),
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> resetBrightness() async {
    if (!isSupported) return;
    try {
      await _channel.invokeMethod<void>('resetBrightness');
    } catch (_) {}
  }

  Future<double?> getVolume() async {
    if (!isSupported) return null;
    try {
      final value = await _channel.invokeMethod<num>('getVolume');
      return value?.toDouble().clamp(0.0, 100.0);
    } catch (_) {
      return null;
    }
  }

  /// 设置系统媒体音量，成功返回实际生效的百分比（系统按音量档位取整）。
  Future<double?> setVolume(double percent, {bool showUi = true}) async {
    if (!isSupported) return null;
    try {
      final value = await _channel.invokeMethod<num>('setVolume', {
        'percent': percent.clamp(0.0, 100.0).toDouble(),
        'showUi': showUi,
      });
      return value?.toDouble().clamp(0.0, 100.0);
    } catch (_) {
      return null;
    }
  }
}

final deviceControlsProvider = Provider<DeviceControls>(
  (ref) => DeviceControls(),
);
