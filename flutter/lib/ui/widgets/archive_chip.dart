import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/archive_theme.dart';

/// 筛选芯片：可选中的胶囊标签，可带数量角标。
class ArchiveChip extends StatefulWidget {
  const ArchiveChip({
    super.key,
    required this.label,
    this.count,
    this.selected = false,
    this.onTap,
    this.icon,
    this.accent,
  });

  final String label;
  final int? count;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? icon;
  final Color? accent;

  @override
  State<ArchiveChip> createState() => _ArchiveChipState();
}

class _ArchiveChipState extends State<ArchiveChip> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final color = widget.accent ?? archive.accent;
    final selected = widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: selected
                ? color.withValues(alpha: 0.18)
                : (_hover
                      ? Colors.white.withValues(alpha: 0.075)
                      : Colors.white.withValues(alpha: 0.035)),
            borderRadius: BorderRadius.circular(ArchiveRadii.pill),
            border: Border.all(
              color: selected
                  ? color.withValues(alpha: 0.55)
                  : (_hover ? archive.lineStrong : archive.line),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.icon != null) ...[
                Icon(
                  widget.icon,
                  size: 14,
                  color: selected ? color : archive.textDim,
                ),
                const SizedBox(width: 5),
              ],
              Text(
                widget.label,
                style: TextStyle(
                  fontFamily: ArchiveFonts.sans,
                  fontFamilyFallback: ArchiveFonts.sansFallback,
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  height: 1.1,
                  color: selected ? archive.text : archive.textDim,
                ),
              ),
              if (widget.count != null) ...[
                const SizedBox(width: 5),
                Text(
                  '${widget.count}',
                  style: TextStyle(
                    fontFamily: ArchiveFonts.mono,
                    fontFamilyFallback: ArchiveFonts.monoFallback,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                    height: 1.1,
                    color: selected
                        ? color.withValues(alpha: 0.95)
                        : archive.textFaint,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 轻量图标按钮（顶栏/工具栏用）。
class ArchiveIconButton extends StatefulWidget {
  const ArchiveIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
    this.active = false,
    this.size = 36,
    this.iconSize = 18,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;
  final double size;
  final double iconSize;

  @override
  State<ArchiveIconButton> createState() => _ArchiveIconButtonState();
}

class _ArchiveIconButtonState extends State<ArchiveIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final enabled = widget.onPressed != null;
    final active = widget.active;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: widget.size,
            height: widget.size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active
                  ? archive.tint(0.18)
                  : (_hover && enabled
                        ? Colors.white.withValues(alpha: 0.075)
                        : Colors.transparent),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: active
                    ? archive.tint(0.45)
                    : (_hover && enabled ? archive.line : Colors.transparent),
              ),
            ),
            child: Icon(
              widget.icon,
              size: widget.iconSize,
              color: active
                  ? archive.accent
                  : (enabled
                        ? (_hover ? archive.text : archive.textDim)
                        : archive.textFaint),
            ),
          ),
        ),
      ),
    );
  }
}

/// 带序号的分节标题（01 接着看 / 02 全部收藏）。
class ArchiveSectionHeading extends StatelessWidget {
  const ArchiveSectionHeading({
    super.key,
    required this.index,
    required this.title,
    this.trailing,
  });

  final String index;
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          index,
          style: TextStyle(
            fontFamily: ArchiveFonts.mono,
            fontFamilyFallback: ArchiveFonts.monoFallback,
            fontSize: 12,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.2,
            color: archive.accent,
          ),
        ),
        const SizedBox(width: 10),
        Text(title, style: context.texts.headlineMedium),
        const Spacer(),
        if (trailing != null) ?trailing,
      ],
    );
  }
}

/// 自定义复选框：圆角方框 + 渐变勾选态（支持半选）。
class ArchiveCheck extends StatelessWidget {
  const ArchiveCheck({
    super.key,
    required this.value,
    this.indeterminate = false,
    this.onTap,
    this.size = 18,
  });

  final bool value;
  final bool indeterminate;
  final VoidCallback? onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final active = value || indeterminate;
    return MouseRegion(
      cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(size * 0.3),
            gradient: value ? archive.gradient : null,
            color: value
                ? null
                : (indeterminate
                      ? archive.tint(0.22)
                      : Colors.white.withValues(alpha: 0.04)),
            border: Border.all(
              color: active ? archive.accent : archive.lineStrong,
              width: 1.4,
            ),
          ),
          child: Icon(
            indeterminate ? Symbols.remove_rounded : Symbols.check_rounded,
            size: size * 0.78,
            color: value ? archive.accentInk : archive.accent,
          ),
        ),
      ),
    );
  }
}
