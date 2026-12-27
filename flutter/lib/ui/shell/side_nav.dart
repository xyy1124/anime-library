import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../state/embedded_player_provider.dart';
import '../../state/player_providers.dart';
import '../../theme/archive_theme.dart';
import '../widgets/archive_chip.dart';
import '../widgets/archive_controls.dart';
import '../widgets/archive_seal.dart';

class _NavDestination {
  const _NavDestination({
    required this.path,
    required this.label,
    required this.icon,
  });

  final String path;
  final String label;
  final IconData icon;
}

const List<_NavDestination> _destinations = [
  _NavDestination(
    path: '/',
    label: '番剧库',
    icon: Symbols.video_library_rounded,
  ),
  _NavDestination(
    path: '/ai',
    label: 'AI 扫描',
    icon: Symbols.auto_awesome_rounded,
  ),
  _NavDestination(
    path: '/settings',
    label: '设置',
    icon: Symbols.settings_rounded,
  ),
];

class SideNav extends StatelessWidget {
  const SideNav({
    super.key,
    required this.currentPath,
    this.onDestinationHover,
    this.pollExternal = true,
  });

  final String currentPath;
  final ValueChanged<String>? onDestinationHover;

  /// 安卓平板复用侧栏时不轮询桌面端外接 MPV 状态。
  final bool pollExternal;

  static const double width = 232;

  bool _isSelected(String path) {
    if (path == '/') return currentPath == '/';
    return currentPath == path || currentPath.startsWith('$path/');
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: const Color(0xFF0A090F).withValues(alpha: 0.86),
        border: Border(right: BorderSide(color: archive.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 0),
            child: Row(
              children: [
                const ArchiveSeal(size: 38),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '番剧库',
                        style: TextStyle(
                          fontFamily: ArchiveFonts.serif,
                          fontFamilyFallback: ArchiveFonts.serifFallback,
                          fontSize: 19,
                          fontWeight: FontWeight.w600,
                          height: 1.15,
                          color: archive.text,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'MIDNIGHT ARCHIVE',
                        style: TextStyle(
                          fontFamily: ArchiveFonts.sans,
                          fontFamilyFallback: ArchiveFonts.sansFallback,
                          fontSize: 8.5,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1.7,
                          color: archive.textFaint,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 30),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text('资料馆', style: archiveEyebrowStyle()),
          ),
          const SizedBox(height: 10),
          for (final destination in _destinations)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 2, 14, 2),
              child: _NavItem(
                destination: destination,
                selected: _isSelected(destination.path),
                onTap: () => context.go(destination.path),
                onHover: onDestinationHover == null
                    ? null
                    : () => onDestinationHover!(destination.path),
              ),
            ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: MiniPlayerDock(pollExternal: pollExternal),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 18),
            child: Text(
              '版本 2.0.0 · Flutter 原生版',
              style: TextStyle(
                fontFamily: ArchiveFonts.sans,
                fontFamilyFallback: ArchiveFonts.sansFallback,
                fontSize: 11,
                color: archive.textFaint.withValues(alpha: 0.85),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NavItem extends StatefulWidget {
  const _NavItem({
    required this.destination,
    required this.selected,
    required this.onTap,
    this.onHover,
  });

  final _NavDestination destination;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onHover;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final selected = widget.selected;
    final foreground = selected
        ? archive.text
        : (_hover ? archive.text : archive.textDim);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        widget.onHover?.call();
        setState(() => _hover = true);
      },
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOut,
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            gradient: selected
                ? LinearGradient(
                    colors: [
                      archive.tint(0.18),
                      archive.tint(0.035),
                    ],
                  )
                : null,
            color: !selected && _hover
                ? Colors.white.withValues(alpha: 0.045)
                : null,
            border: Border.all(
              color: selected
                  ? archive.tint(0.34)
                  : (_hover ? archive.line : Colors.transparent),
            ),
          ),
          child: Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                width: 3,
                height: selected ? 18 : 6,
                decoration: BoxDecoration(
                  gradient: selected ? archive.gradient : null,
                  color: selected ? null : Colors.transparent,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              const SizedBox(width: 10),
              Icon(
                widget.destination.icon,
                size: 19,
                color: selected ? archive.accent : foreground,
              ),
              const SizedBox(width: 11),
              Text(
                widget.destination.label,
                style: TextStyle(
                  fontFamily: ArchiveFonts.sans,
                  fontFamilyFallback: ArchiveFonts.sansFallback,
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  height: 1.1,
                  color: foreground,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 底部迷你播放条：轮询外接 MPV 状态（每 3 秒），连接后显示当前播放与快捷控制。
class MiniPlayerDock extends ConsumerStatefulWidget {
  const MiniPlayerDock({super.key, this.pollExternal = true});

  final bool pollExternal;

  @override
  ConsumerState<MiniPlayerDock> createState() => _MiniPlayerDockState();
}

class _MiniPlayerDockState extends ConsumerState<MiniPlayerDock> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (!widget.pollExternal) return;
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!ref.read(embeddedPlayerProvider).active) {
        unawaited(ref.read(playerStatusProvider.notifier).poll());
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!ref.read(embeddedPlayerProvider).active) {
        unawaited(ref.read(playerStatusProvider.notifier).poll());
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final embedded = ref.watch(embeddedPlayerProvider);
    if (embedded.active) {
      return _EmbeddedMiniPlayer(state: embedded);
    }
    final status = ref.watch(playerStatusProvider);
    if (!status.connected) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.03),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: archive.line),
        ),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: 0.05),
                border: Border.all(color: archive.line),
              ),
              child: Icon(
                Symbols.play_arrow_rounded,
                size: 18,
                color: archive.textFaint,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '未在播放',
                    style: TextStyle(
                      fontFamily: ArchiveFonts.sans,
                      fontFamilyFallback: ArchiveFonts.sansFallback,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: archive.textDim,
                      height: 1.2,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '播放中会显示在这里',
                    style: TextStyle(
                      fontFamily: ArchiveFonts.sans,
                      fontFamilyFallback: ArchiveFonts.sansFallback,
                      fontSize: 11,
                      color: archive.textFaint,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    final notifier = ref.read(playerStatusProvider.notifier);
    final title = status.title.isNotEmpty
        ? status.title
        : (status.path == null
              ? 'MPV'
              : status.path!.split(RegExp(r'[\\/]')).last);
    final progress = status.duration > 0
        ? (status.position / status.duration).clamp(0.0, 1.0)
        : 0.0;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [archive.tint(0.16), Colors.white.withValues(alpha: 0.03)],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: archive.tint(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: archive.accent,
                  boxShadow: [
                    BoxShadow(
                      color: archive.accent.withValues(alpha: 0.6),
                      blurRadius: 8,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: ArchiveFonts.sans,
                    fontFamilyFallback: ArchiveFonts.sansFallback,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: archive.text,
                    height: 1.2,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${status.paused == true ? '已暂停' : '正在播放'} · ${fmtTime(status.position)} / ${fmtTime(status.duration)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: archiveMonoStyle(size: 10.5, color: archive.textDim),
          ),
          const SizedBox(height: 8),
          ArchiveProgressBar(value: progress, height: 3),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              ArchiveIconButton(
                icon: Symbols.skip_previous_rounded,
                tooltip: '上一集',
                size: 30,
                iconSize: 17,
                onPressed: () => unawaited(notifier.control('previous')),
              ),
              _DockPlayButton(
                paused: status.paused == true,
                onTap: () => unawaited(notifier.control('pause')),
              ),
              ArchiveIconButton(
                icon: Symbols.skip_next_rounded,
                tooltip: '下一集',
                size: 30,
                iconSize: 17,
                onPressed: () => unawaited(notifier.control('next')),
              ),
              ArchiveIconButton(
                icon: Symbols.picture_in_picture_alt_rounded,
                tooltip: '显示 MPV 窗口',
                size: 30,
                iconSize: 17,
                onPressed: () => unawaited(notifier.control('show')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 内嵌播放器收起后的迷你播放条：进度、暂停/上下集与展开播放页。
class _EmbeddedMiniPlayer extends ConsumerWidget {
  const _EmbeddedMiniPlayer({required this.state});

  final EmbeddedPlayerState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final notifier = ref.read(embeddedPlayerProvider.notifier);
    final title = state.displayTitle.isNotEmpty ? state.displayTitle : '正在播放';
    final epLabel = state.episodeLabel;
    final progress = state.duration > Duration.zero
        ? (state.position.inMilliseconds / state.duration.inMilliseconds)
              .clamp(0.0, 1.0)
              .toDouble()
        : 0.0;
    final statusText = state.loading
        ? '正在加载…'
        : state.completed
        ? '已播完'
        : (state.playing ? '正在播放' : '已暂停');
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [archive.tint(0.18), Colors.white.withValues(alpha: 0.03)],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: archive.tint(0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: archive.accent,
                  boxShadow: [
                    BoxShadow(
                      color: archive.accent.withValues(alpha: 0.6),
                      blurRadius: 8,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: ArchiveFonts.sans,
                        fontFamilyFallback: ArchiveFonts.sansFallback,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: archive.text,
                        height: 1.2,
                      ),
                    ),
                    if (epLabel.isNotEmpty) ...[
                      const SizedBox(height: 1),
                      Text(
                        epLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: ArchiveFonts.sans,
                          fontFamilyFallback: ArchiveFonts.sansFallback,
                          fontSize: 10.5,
                          color: archive.textDim,
                          height: 1.2,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '$statusText · ${fmtTime(state.position.inSeconds)} / ${fmtTime(state.duration.inSeconds)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: archiveMonoStyle(size: 10.5, color: archive.textDim),
          ),
          const SizedBox(height: 8),
          ArchiveProgressBar(value: progress, height: 3),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              ArchiveIconButton(
                icon: Symbols.skip_previous_rounded,
                tooltip: '上一集',
                size: 30,
                iconSize: 17,
                onPressed: state.hasPrevious
                    ? () => unawaited(notifier.previousEpisode())
                    : null,
              ),
              _DockPlayButton(
                paused: !state.playing,
                onTap: () => unawaited(notifier.togglePlay()),
              ),
              ArchiveIconButton(
                icon: Symbols.skip_next_rounded,
                tooltip: '下一集',
                size: 30,
                iconSize: 17,
                onPressed: state.hasNext
                    ? () => unawaited(notifier.nextEpisode())
                    : null,
              ),
              ArchiveIconButton(
                icon: Symbols.open_in_full_rounded,
                tooltip: '展开播放器',
                size: 30,
                iconSize: 17,
                onPressed: () {
                  try {
                    context.push('/player');
                  } catch (_) {}
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DockPlayButton extends StatelessWidget {
  const _DockPlayButton({required this.paused, required this.onTap});

  final bool paused;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Tooltip(
      message: paused ? '继续播放' : '暂停',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: archive.gradient,
              boxShadow: [
                BoxShadow(
                  color: archive.accent.withValues(alpha: 0.35),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                  spreadRadius: -3,
                ),
              ],
            ),
            child: Icon(
              paused ? Symbols.play_arrow_rounded : Symbols.pause_rounded,
              size: 18,
              color: archive.accentInk,
            ),
          ),
        ),
      ),
    );
  }
}
