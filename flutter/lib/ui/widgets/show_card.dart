import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/models.dart';
import '../../theme/archive_theme.dart';
import 'archive_controls.dart';
import 'show_cover.dart';

Color _bgmColor(BuildContext context, Show show) {
  final archive = context.archive;
  switch (show.bgmStatus) {
    case 1:
      return const Color(0xFF86C8FF);
    case 2:
      return archive.ok;
    case 3:
      return archive.accent;
    case 4:
      return archive.warn;
    case 5:
      return archive.danger;
    default:
      return needsMatchConfirm(show) ? archive.warn : archive.accent;
  }
}

/// 卡片上的圆角小徽章（深色半透明底，保证在任何封面颜色上都可读）。
class _CoverBadge extends StatelessWidget {
  const _CoverBadge({required this.text, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? const Color(0xFFF4EFE6);
    return Container(
      height: 22,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(ArchiveRadii.pill),
        border: Border.all(color: c.withValues(alpha: 0.35)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontFamily: ArchiveFonts.sans,
          fontFamilyFallback: ArchiveFonts.sansFallback,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          height: 1.1,
          color: c,
        ),
      ),
    );
  }
}

class _CheckBubble extends StatelessWidget {
  const _CheckBubble({required this.selected, this.big = false});

  final bool selected;
  final bool big;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final size = big ? 26.0 : 24.0;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: selected ? archive.gradient : null,
        color: selected ? null : Colors.black.withValues(alpha: 0.58),
        border: Border.all(
          color: selected ? Colors.transparent : Colors.white.withValues(alpha: 0.55),
        ),
      ),
      child: Icon(
        Symbols.check_rounded,
        size: big ? 16 : 14,
        color: selected ? archive.accentInk : Colors.transparent,
      ),
    );
  }
}

/// 全部收藏网格中的番剧卡片。
class ShowCard extends StatefulWidget {
  const ShowCard({
    super.key,
    required this.show,
    required this.batchMode,
    required this.selected,
    required this.onOpen,
    required this.onToggleSelect,
    this.onPlay,
    this.onRescan,
  });

  final Show show;
  final bool batchMode;
  final bool selected;
  final VoidCallback onOpen;
  final VoidCallback onToggleSelect;
  final VoidCallback? onPlay;
  final VoidCallback? onRescan;

  @override
  State<ShowCard> createState() => _ShowCardState();
}

class _ShowCardState extends State<ShowCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final s = widget.show;
    final title = (s.displayTitle?.isNotEmpty ?? false) ? s.displayTitle! : s.title;
    final progress = progressBadgeText(s);
    final bgm = bgmBadgeText(s);
    final pct = progressPercent(s).clamp(0.0, 100.0) / 100.0;
    final primary = s.primaryCount ?? 0;
    final extra = s.extraCount ?? 0;
    final rating = s.rating;
    final metaLeft =
        '$primary 集${extra > 0 ? ' +$extra' : ''}${rating != null ? ' · ★$rating' : ''}';
    final air = s.airDate;
    final metaRight = (air != null && air.length >= 7)
        ? air.substring(0, 7)
        : (s.quarterLabel.isNotEmpty ? s.quarterLabel : s.tag);
    final coverRadius = BorderRadius.circular(14);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.batchMode ? widget.onToggleSelect : widget.onOpen,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          curve: Curves.easeOut,
          transform: Matrix4.translationValues(0, _hover && !widget.batchMode ? -3 : 0, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 2 / 3,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AnimatedScale(
                      duration: const Duration(milliseconds: 180),
                      scale: _hover && !widget.batchMode ? 1.025 : 1.0,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: coverRadius,
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: _hover ? 0.55 : 0.38,
                              ),
                              blurRadius: _hover ? 26 : 18,
                              offset: Offset(0, _hover ? 12 : 8),
                              spreadRadius: -8,
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: coverRadius,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Hero(
                                tag: 'show-cover-${s.id}',
                                child: Material(
                                  color: Colors.transparent,
                                  child: ShowCover(
                                    cover: s.cover,
                                    title: title,
                                    cacheWidth: 360,
                                  ),
                                ),
                              ),
                              // 细描边 + 底部压暗，让徽章更清晰。
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: coverRadius,
                                  border: Border.all(
                                    color: widget.selected
                                        ? archive.accent
                                        : (_hover
                                              ? archive.tint(0.55)
                                              : Colors.white.withValues(alpha: 0.10)),
                                    width: widget.selected ? 2 : 1,
                                  ),
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      Colors.black.withValues(alpha: 0.18),
                                      Colors.transparent,
                                      Colors.black.withValues(alpha: 0.30),
                                    ],
                                    stops: const [0, 0.35, 1],
                                  ),
                                ),
                              ),
                              if (widget.batchMode)
                                Positioned(
                                  left: 8,
                                  top: 8,
                                  child: _CheckBubble(selected: widget.selected),
                                )
                              else if (widget.onPlay != null)
                                Center(
                                  child: IgnorePointer(
                                    ignoring: !_hover,
                                    child: AnimatedOpacity(
                                      duration: const Duration(milliseconds: 160),
                                      opacity: _hover ? 1 : 0,
                                      child: _HoverPlayButton(onTap: widget.onPlay!),
                                    ),
                                  ),
                                ),
                              if (progress.isNotEmpty)
                                Positioned(
                                  left: 8,
                                  bottom: 8,
                                  child: _CoverBadge(
                                    text: progress,
                                    color: primary > 0 && s.finishedCount == primary
                                        ? archive.ok
                                        : null,
                                  ),
                                ),
                              if (bgm.isNotEmpty)
                                Positioned(
                                  right: 8,
                                  bottom: 8,
                                  child: _CoverBadge(
                                    text: bgm,
                                    color: _bgmColor(context, s),
                                  ),
                                ),
                              if (widget.onRescan != null && !widget.batchMode)
                                Positioned(
                                  right: 6,
                                  top: 6,
                                  child: AnimatedOpacity(
                                    duration: const Duration(milliseconds: 150),
                                    opacity: _hover ? 1 : 0,
                                    child: Tooltip(
                                      message: '智能重扫这一部',
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: widget.onRescan,
                                        child: Container(
                                          width: 28,
                                          height: 28,
                                          alignment: Alignment.center,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: Colors.black.withValues(alpha: 0.6),
                                            border: Border.all(
                                              color: Colors.white.withValues(alpha: 0.2),
                                            ),
                                          ),
                                          child: const Icon(
                                            Symbols.refresh_rounded,
                                            size: 15,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 9),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: ArchiveFonts.sans,
                  fontFamilyFallback: ArchiveFonts.sansFallback,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                  color: widget.selected ? archive.accent : archive.text,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                s.cardSub.isNotEmpty ? s.cardSub : ' ',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: ArchiveFonts.sans,
                  fontFamilyFallback: ArchiveFonts.sansFallback,
                  fontSize: 12,
                  height: 1.3,
                  color: archive.textDim,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      metaLeft,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: ArchiveFonts.sans,
                        fontFamilyFallback: ArchiveFonts.sansFallback,
                        fontSize: 11.5,
                        height: 1.2,
                        color: archive.textFaint,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    metaRight,
                    maxLines: 1,
                    style: TextStyle(
                      fontFamily: ArchiveFonts.sans,
                      fontFamilyFallback: ArchiveFonts.sansFallback,
                      fontSize: 11.5,
                      height: 1.2,
                      color: archive.textFaint,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 7),
              ArchiveProgressBar(value: pct, height: 3.5),
            ],
          ),
        ),
      ),
    );
  }
}

class _HoverPlayButton extends StatefulWidget {
  const _HoverPlayButton({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_HoverPlayButton> createState() => _HoverPlayButtonState();
}

class _HoverPlayButtonState extends State<_HoverPlayButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedScale(
          duration: const Duration(milliseconds: 140),
          scale: _hover ? 1.08 : 1.0,
          child: Container(
            width: 46,
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: archive.gradient,
              boxShadow: [
                BoxShadow(
                  color: archive.accent.withValues(alpha: 0.45),
                  blurRadius: 20,
                  offset: const Offset(0, 6),
                  spreadRadius: -4,
                ),
              ],
            ),
            child: Icon(
              Symbols.play_arrow_rounded,
              size: 26,
              color: archive.accentInk,
            ),
          ),
        ),
      ),
    );
  }
}

/// 首页「接着看」横向卡片：模糊封面背景 + 小封面 + 进度 + 播放按钮。
class ContinueCard extends StatefulWidget {
  const ContinueCard({
    super.key,
    required this.show,
    required this.batchMode,
    required this.selected,
    required this.onOpen,
    required this.onToggleSelect,
    this.onPlay,
  });

  final Show show;
  final bool batchMode;
  final bool selected;
  final VoidCallback onOpen;
  final VoidCallback onToggleSelect;
  final VoidCallback? onPlay;

  @override
  State<ContinueCard> createState() => _ContinueCardState();
}

class _ContinueCardState extends State<ContinueCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final s = widget.show;
    final title = (s.displayTitle?.isNotEmpty ?? false) ? s.displayTitle! : s.title;
    final pct = progressPercent(s).clamp(0.0, 100.0) / 100.0;
    final radius = BorderRadius.circular(16);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.batchMode ? widget.onToggleSelect : widget.onOpen,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          curve: Curves.easeOut,
          width: 316,
          height: 112,
          transform: Matrix4.translationValues(0, _hover ? -2 : 0, 0),
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: widget.selected
                  ? archive.accent
                  : (_hover ? archive.tint(0.6) : archive.lineStrong),
              width: widget.selected ? 2 : 1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: _hover ? 0.55 : 0.36),
                blurRadius: _hover ? 26 : 18,
                offset: const Offset(0, 10),
                spreadRadius: -8,
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: Stack(
              fit: StackFit.expand,
              children: [
                BlurredCoverBackdrop(
                  cover: s.cover,
                  title: title,
                  blur: 20,
                  scrim: 0.52,
                  cacheWidth: 280,
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(9),
                        child: SizedBox(
                          width: 58,
                          height: 86,
                          child: ShowCover(
                            cover: s.cover,
                            title: title,
                            cacheWidth: 180,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: ArchiveFonts.serif,
                                fontFamilyFallback: ArchiveFonts.serifFallback,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                                height: 1.28,
                                color: archive.text,
                                fontVariations: const [
                                  FontVariation('wght', 600),
                                ],
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              continueSubText(s),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: ArchiveFonts.sans,
                                fontFamilyFallback: ArchiveFonts.sansFallback,
                                fontSize: 11.5,
                                height: 1.2,
                                color: archive.text.withValues(alpha: 0.78),
                              ),
                            ),
                            const SizedBox(height: 10),
                            ArchiveProgressBar(value: pct, height: 4),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (widget.batchMode)
                        _CheckBubble(selected: widget.selected, big: true)
                      else if (widget.onPlay != null)
                        _ContinuePlayButton(onTap: widget.onPlay!),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ContinuePlayButton extends StatefulWidget {
  const _ContinuePlayButton({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_ContinuePlayButton> createState() => _ContinuePlayButtonState();
}

class _ContinuePlayButtonState extends State<_ContinuePlayButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Tooltip(
      message: '继续观看',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: _hover ? archive.gradient : null,
              color: _hover ? null : Colors.white.withValues(alpha: 0.14),
              border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
            ),
            child: Icon(
              Symbols.play_arrow_rounded,
              size: 20,
              color: _hover ? archive.accentInk : archive.text,
            ),
          ),
        ),
      ),
    );
  }
}

/// 加载中的骨架卡片（轻微呼吸动画）。
class ShowCardSkeleton extends StatefulWidget {
  const ShowCardSkeleton({super.key});

  @override
  State<ShowCardSkeleton> createState() => _ShowCardSkeletonState();
}

class _ShowCardSkeletonState extends State<ShowCardSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = Curves.easeInOut.transform(_controller.value);
        final base = Colors.white.withValues(alpha: 0.035 + 0.045 * t);
        Widget box(double w, double h, {double radius = 6}) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: base,
            borderRadius: BorderRadius.circular(radius),
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 2 / 3,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: base,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: archive.line),
                ),
              ),
            ),
            const SizedBox(height: 10),
            box(120, 13),
            const SizedBox(height: 8),
            box(84, 11),
            const SizedBox(height: 8),
            box(double.infinity, 8),
            const SizedBox(height: 8),
            box(double.infinity, 3.5, radius: 2),
          ],
        );
      },
    );
  }
}
