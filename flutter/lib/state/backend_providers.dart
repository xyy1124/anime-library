import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/api/backend.dart';
import 'app_paths_provider.dart';
import 'library_providers.dart';
import 'scan_controller.dart';

void _log(String message) {
  debugPrint('[backend] $message');
}

/// 进程内后端入口（AI、Bangumi、修正匹配等）；扫描回调接到 [scanControllerProvider]。
final Provider<Backend> backendProvider = Provider<Backend>((ref) {
  final backend = Backend.create(
    paths: ref.watch(appPathsProvider),
    settings: ref.watch(settingsServiceProvider),
    environment: Platform.environment,
    log: _log,
    isScanning: () => ref.read(scanControllerProvider).scanning,
    startScanHandler: (body) =>
        ref.read(scanControllerProvider.notifier).startFromBody(body),
    scanRootsProvider: () =>
        ref.read(libraryRepositoryProvider).resolveScanRoots(),
    onLibraryChanged: () {
      unawaited(ref.read(libraryDataProvider.notifier).refresh());
    },
  );
  ref.onDispose(backend.dispose);
  return backend;
});
