import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

/// 是否为移动端（Android / iOS）。
bool get isMobilePlatform => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

bool get isAndroidPlatform => !kIsWeb && Platform.isAndroid;

bool get isDesktopPlatform =>
    !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
