import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'core/platform.dart';
import 'state/embedded_player_provider.dart';
import 'state/sync_providers.dart';
import 'state/ui_prefs_provider.dart';
import 'theme/accents.dart';
import 'theme/archive_theme.dart';
import 'ui/pages/ai_scan_page.dart';
import 'ui/pages/library_page.dart';
import 'ui/pages/player_page.dart';
import 'ui/pages/settings_page.dart';
import 'ui/pages/show_detail_page.dart';
import 'ui/shell/app_shell.dart';
import 'ui/widgets/toast_host.dart';

final appRouterProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      ShellRoute(
        builder: (context, state, child) =>
            AppShell(currentPath: state.uri.path, child: child),
        routes: [
          GoRoute(path: '/', builder: (context, state) => const LibraryPage()),
          GoRoute(path: '/ai', builder: (context, state) => const AiScanPage()),
          GoRoute(
            path: '/settings',
            builder: (context, state) => const SettingsPage(),
          ),
        ],
      ),
      GoRoute(
        path: '/show/:id',
        builder: (context, state) =>
            ShowDetailPage(showId: state.pathParameters['id'] ?? ''),
      ),
      GoRoute(
        path: '/player',
        pageBuilder: (context, state) => NoTransitionPage<void>(
          key: state.pageKey,
          child: const PlayerPage(),
        ),
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

class AnimeLibraryApp extends ConsumerStatefulWidget {
  const AnimeLibraryApp({super.key});

  @override
  ConsumerState<AnimeLibraryApp> createState() => _AnimeLibraryAppState();
}

class _AnimeLibraryAppState extends ConsumerState<AnimeLibraryApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!isMobilePlatform) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      try {
        ref.read(embeddedPlayerProvider.notifier).saveProgressNow();
      } catch (_) {}
      unawaited(
        ref.read(syncControllerProvider.notifier).syncNow(silent: true),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(uiPrefsProvider);
    final accent = accentById(prefs.themeId);
    final router = ref.watch(appRouterProvider);

    return MaterialApp.router(
      title: '番剧库',
      debugShowCheckedModeBanner: false,
      theme: buildArchiveTheme(accent),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      routerConfig: router,
      builder: (context, child) =>
          ToastHost(child: child ?? const SizedBox.shrink()),
    );
  }
}
