import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'core/app_paths.dart';
import 'core/platform.dart';
import 'services/single_instance.dart';
import 'services/window_service.dart';
import 'state/embedded_player_provider.dart';
import 'state/library_providers.dart';
import 'state/startup.dart';
import 'state/ui_prefs_provider.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (isMobilePlatform) {
    final support = await getApplicationSupportDirectory();
    AppEnv.paths = AppPaths(p.join(support.path));
  } else {
    AppEnv.paths = AppPaths.resolve();
  }
  MediaKit.ensureInitialized();

  if (isMobilePlatform) {
    final container = ProviderContainer();
    unawaited(container.read(libraryRepositoryProvider).startWatching());
    runApp(
      UncontrolledProviderScope(
        container: container,
        child: const AnimeLibraryApp(),
      ),
    );
    runStartupTasks(container);
    return;
  }

  if (!SingleInstance.acquire()) {
    SingleInstance.focusExisting();
    exit(0);
  }

  final windowService = WindowService();
  final container = ProviderContainer(
    overrides: [windowServiceProvider.overrideWithValue(windowService)],
  );

  final prefs = container.read(uiPrefsProvider);
  await windowService.init(
    prefs: prefs,
    onSaveGeometry: (bounds, maximized) => container
        .read(uiPrefsProvider.notifier)
        .setWindowGeometry(bounds, maximized: maximized),
    closeToTray: () => container.read(uiPrefsProvider).closeToTray,
  );
  container.listen(uiPrefsProvider, (previous, next) {
    if ((previous?.closeToTray ?? false) != next.closeToTray) {
      unawaited(windowService.updateCloseToTray(next.closeToTray));
    }
  });

  // 退出前同步落盘内嵌播放器进度。
  windowService.setBeforeExit(() {
    container.read(embeddedPlayerProvider.notifier).flushForExit();
  });

  // 启动即监听进度/文库文件变化（事件驱动的静默刷新；不阻塞首帧）。
  unawaited(container.read(libraryRepositoryProvider).startWatching());

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const AnimeLibraryApp(),
    ),
  );

  runStartupTasks(container);
}
