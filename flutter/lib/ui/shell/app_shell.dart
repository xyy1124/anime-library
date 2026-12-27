import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../state/embedded_player_provider.dart';
import '../../state/media_source_provider.dart';
import '../../state/search_focus.dart';
import '../../theme/archive_theme.dart';
import '../pages/ai_scan_page.dart';
import '../pages/library_page.dart';
import '../pages/settings_page.dart';
import '../responsive.dart';
import '../widgets/archive_backdrop.dart';
import '../widgets/shortcuts_dialog.dart';
import 'side_nav.dart';
import 'title_bar.dart';

/// 应用外壳：左侧导航 + 右侧（自绘标题栏 + 页面内容），背景为全局午夜帷幕。
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.currentPath, required this.child});

  final String currentPath;
  final Widget child;

  static String sectionTitleFor(String path) {
    if (path.startsWith('/ai')) return 'AI 扫描';
    if (path.startsWith('/settings')) return '设置';
    return '资料馆';
  }

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  static const List<String> _tabs = ['/', '/ai', '/settings'];

  final FocusNode _focus = FocusNode(debugLabel: 'app-shell');
  late final Set<String> _builtTabs = {_tabFor(widget.currentPath)};

  static String _tabFor(String path) {
    if (path == '/ai' || path.startsWith('/ai/')) return '/ai';
    if (path == '/settings' || path.startsWith('/settings/')) return '/settings';
    return '/';
  }

  @override
  void didUpdateWidget(AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    _builtTabs.add(_tabFor(widget.currentPath));
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _focusSearch() {
    if (widget.currentPath != '/') {
      context.go('/');
      // 页面保活后首页可能仍处于隐藏态，等切到前台这一帧结束后再聚焦。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(searchFocusRequestProvider).request();
      });
      return;
    }
    ref.read(searchFocusRequestProvider).request();
  }

  void _prewarmTab(String path) {
    final tab = _tabFor(path);
    if (_builtTabs.contains(tab)) return;
    setState(() => _builtTabs.add(tab));
  }

  Widget _pageForTab(String tab) {
    switch (tab) {
      case '/ai':
        return const AiScanPage();
      case '/settings':
        return const SettingsPage();
      default:
        return const LibraryPage();
    }
  }

  // 三个主页面懒加载后常驻：不走 ShellRoute 的内层 Navigator，避免每次切页都重建整页并播放过渡动画。
  Widget _buildTabs() {
    final active = _tabFor(widget.currentPath);
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final tab in _tabs)
          Offstage(
            key: ValueKey('shell-tab-$tab'),
            offstage: tab != active,
            child: TickerMode(
              enabled: tab == active,
              child: ExcludeFocus(
                excluding: tab != active,
                child: _builtTabs.contains(tab)
                    ? _pageForTab(tab)
                    : const SizedBox.shrink(),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _openShortcuts() async {
    await showShortcutsHelp(context);
    if (mounted) _focus.requestFocus();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    final ctrl = keyboard.isControlPressed;
    final alt = keyboard.isAltPressed;
    final meta = keyboard.isMetaPressed;
    final key = event.logicalKey;
    if (ctrl && !alt && key == LogicalKeyboardKey.keyK) {
      _focusSearch();
      return KeyEventResult.handled;
    }
    if (!ctrl && !alt && !meta) {
      final ch = event.character;
      if (ch == '/') {
        _focusSearch();
        return KeyEventResult.handled;
      }
      if (ch == '?') {
        _openShortcuts();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final mobile = ref.watch(mobileUiProvider);
    if (mobile) {
      final tablet = isTabletSurface(context);
      if (tablet) {
        return Scaffold(
          backgroundColor: ArchiveColors.bg0,
          body: ArchiveBackdrop(
            accent: archive.accent,
            accent2: archive.accent2,
            child: SafeArea(
              child: Row(
                children: [
                  SideNav(
                    currentPath: widget.currentPath,
                    onDestinationHover: _prewarmTab,
                    pollExternal: false,
                  ),
                  Expanded(child: _buildTabs()),
                ],
              ),
            ),
          ),
        );
      }
      return Scaffold(
        backgroundColor: ArchiveColors.bg0,
        body: ArchiveBackdrop(
          accent: archive.accent,
          accent2: archive.accent2,
          child: SafeArea(
            bottom: false,
            child: Column(
              children: [
                Expanded(child: _buildTabs()),
                const _MobileMiniPlayer(),
                _MobileBottomNav(currentPath: widget.currentPath),
              ],
            ),
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: ArchiveColors.bg0,
      body: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: ArchiveBackdrop(
          accent: archive.accent,
          accent2: archive.accent2,
          child: Row(
            children: [
              SideNav(
                currentPath: widget.currentPath,
                onDestinationHover: _prewarmTab,
              ),
              Expanded(
                child: Column(
                  children: [
                    ArchiveTitleBar(
                      sectionTitle: AppShell.sectionTitleFor(
                        widget.currentPath,
                      ),
                    ),
                    Expanded(child: _buildTabs()),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MobileBottomNav extends StatelessWidget {
  const _MobileBottomNav({required this.currentPath});

  final String currentPath;

  static const List<({String path, String label, IconData icon})> _items = [
    (path: '/', label: '番剧库', icon: Symbols.video_library_rounded),
    (path: '/ai', label: 'AI 扫描', icon: Symbols.auto_awesome_rounded),
    (path: '/settings', label: '设置', icon: Symbols.settings_rounded),
  ];

  bool _selected(String path) =>
      path == '/' ? currentPath == '/' : currentPath.startsWith(path);

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0A090F).withValues(alpha: 0.96),
        border: Border(top: BorderSide(color: archive.line)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 58,
          child: Row(
            children: [
              for (final item in _items)
                Expanded(
                  child: InkWell(
                    onTap: () => context.go(item.path),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          item.icon,
                          size: 23,
                          color: _selected(item.path)
                              ? archive.accent
                              : archive.textFaint,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          item.label,
                          style: TextStyle(
                            fontFamily: ArchiveFonts.sans,
                            fontFamilyFallback: ArchiveFonts.sansFallback,
                            fontSize: 11,
                            fontWeight: _selected(item.path)
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: _selected(item.path)
                                ? archive.accent
                                : archive.textDim,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MobileMiniPlayer extends ConsumerWidget {
  const _MobileMiniPlayer();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(embeddedPlayerProvider);
    if (!state.active) return const SizedBox.shrink();
    final archive = context.archive;
    final notifier = ref.read(embeddedPlayerProvider.notifier);
    final title = state.displayTitle.isNotEmpty ? state.displayTitle : '正在播放';
    final progress = state.duration > Duration.zero
        ? (state.position.inMilliseconds / state.duration.inMilliseconds).clamp(
            0.0,
            1.0,
          )
        : 0.0;
    final ep = state.episodeLabel;
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      decoration: BoxDecoration(
        color: const Color(0xFF15121D).withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: archive.tint(0.4)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(
              children: [
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      try {
                        context.push('/player');
                      } catch (_) {}
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          ep.isEmpty ? title : '$title · $ep',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: ArchiveFonts.sans,
                            fontFamilyFallback: ArchiveFonts.sansFallback,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: archive.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${fmtTime(state.position.inSeconds)} / ${fmtTime(state.duration.inSeconds)}',
                          style: archiveMonoStyle(
                            size: 10,
                            color: archive.textDim,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '上一集',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Symbols.skip_previous_rounded,
                    size: 22,
                    color: state.hasPrevious ? archive.text : archive.textFaint,
                  ),
                  onPressed: state.hasPrevious
                      ? () => unawaited(notifier.previousEpisode())
                      : null,
                ),
                IconButton(
                  tooltip: state.playing ? '暂停' : '播放',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    state.playing
                        ? Symbols.pause_rounded
                        : Symbols.play_arrow_rounded,
                    size: 24,
                    color: archive.accent,
                  ),
                  onPressed: () => unawaited(notifier.togglePlay()),
                ),
                IconButton(
                  tooltip: '下一集',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Symbols.skip_next_rounded,
                    size: 22,
                    color: state.hasNext ? archive.text : archive.textFaint,
                  ),
                  onPressed: state.hasNext
                      ? () => unawaited(notifier.nextEpisode())
                      : null,
                ),
                IconButton(
                  tooltip: '展开播放器',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Symbols.open_in_full_rounded,
                    size: 19,
                    color: archive.textDim,
                  ),
                  onPressed: () {
                    try {
                      context.push('/player');
                    } catch (_) {}
                  },
                ),
              ],
            ),
          ),
          ClipRRect(
            borderRadius: const BorderRadius.vertical(
              bottom: Radius.circular(14),
            ),
            child: SizedBox(
              height: 2,
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: progress.clamp(0.0, 1.0),
                child: DecoratedBox(
                  decoration: BoxDecoration(gradient: archive.gradient),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
