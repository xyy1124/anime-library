import 'package:material_ui/material_ui.dart';

import '../../theme/archive_theme.dart';

/// 基础卡片：实色/半透明底 + 细描边 + 柔和阴影，可悬浮。
class ArchiveCard extends StatefulWidget {
  const ArchiveCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.margin,
    this.radius = ArchiveRadii.lg,
    this.color,
    this.onTap,
    this.hoverable = false,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final double radius;
  final Color? color;
  final VoidCallback? onTap;
  final bool hoverable;

  @override
  State<ArchiveCard> createState() => _ArchiveCardState();
}

class _ArchiveCardState extends State<ArchiveCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final base = widget.color ?? archive.card.withValues(alpha: 0.78);
    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          margin: widget.margin,
          padding: widget.padding,
          decoration: BoxDecoration(
            color: _hover && widget.hoverable ? archive.cardHover : base,
            borderRadius: BorderRadius.circular(widget.radius),
            border: Border.all(
              color: _hover && widget.hoverable
                  ? archive.tint(0.30)
                  : archive.line,
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x52000000),
                blurRadius: 26,
                offset: Offset(0, 12),
                spreadRadius: -12,
              ),
            ],
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

enum ArchiveButtonVariant { primary, secondary, ghost, danger }

class ArchiveButton extends StatefulWidget {
  const ArchiveButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.variant = ArchiveButtonVariant.secondary,
    this.dense = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final ArchiveButtonVariant variant;
  final bool dense;

  @override
  State<ArchiveButton> createState() => _ArchiveButtonState();
}

class _ArchiveButtonState extends State<ArchiveButton> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final enabled = widget.onPressed != null;

    Color fg;
    Color? bg;
    Gradient? gradient;
    Border? border;

    switch (widget.variant) {
      case ArchiveButtonVariant.primary:
        fg = archive.accentInk;
        gradient = archive.gradient;
      case ArchiveButtonVariant.secondary:
        fg = archive.text;
        bg = Colors.white.withValues(alpha: _hover ? 0.085 : 0.05);
        border = Border.all(color: _hover ? archive.lineStrong : archive.line);
      case ArchiveButtonVariant.ghost:
        fg = _hover ? archive.text : archive.textDim;
        bg = _hover ? Colors.white.withValues(alpha: 0.06) : Colors.transparent;
      case ArchiveButtonVariant.danger:
        fg = archive.danger;
        bg = archive.danger.withValues(alpha: _hover ? 0.22 : 0.13);
        border = Border.all(
          color: archive.danger.withValues(alpha: _hover ? 0.65 : 0.42),
        );
    }

    final radius = widget.dense ? 10.0 : 12.0;
    final child = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.icon != null) ...[
          Icon(widget.icon, size: widget.dense ? 16 : 18, color: fg),
          const SizedBox(width: 7),
        ],
        Text(
          widget.label,
          style: TextStyle(
            fontFamily: ArchiveFonts.sans,
            fontFamilyFallback: ArchiveFonts.sansFallback,
            fontSize: widget.dense ? 12.5 : 13.5,
            fontWeight: FontWeight.w600,
            height: 1.1,
            color: fg,
          ),
        ),
      ],
    );

    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: MouseRegion(
        cursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.forbidden,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() {
          _hover = false;
          _pressed = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            height: widget.dense ? 32 : 40,
            padding: EdgeInsets.symmetric(horizontal: widget.dense ? 12 : 16),
            transform: _pressed
                ? Matrix4.translationValues(0, 1, 0)
                : Matrix4.identity(),
            decoration: BoxDecoration(
              gradient: gradient,
              color: bg,
              borderRadius: BorderRadius.circular(radius),
              border: border,
              boxShadow: widget.variant == ArchiveButtonVariant.primary && enabled
                  ? [
                      BoxShadow(
                        color: archive.accent.withValues(alpha: _hover ? 0.45 : 0.26),
                        blurRadius: _hover ? 28 : 18,
                        offset: const Offset(0, 7),
                        spreadRadius: -8,
                      ),
                    ]
                  : null,
            ),
            child: Align(widthFactor: 1, heightFactor: 1, child: child),
          ),
        ),
      ),
    );
  }
}

/// 小标签：状态、来源、题材等。
class ArchivePill extends StatelessWidget {
  const ArchivePill(this.label, {super.key, this.color, this.icon});

  final String label;
  final Color? color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = color ?? context.archive.accent;
    return Container(
      height: 22,
      padding: EdgeInsets.only(left: icon == null ? 8 : 6, right: 8),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(ArchiveRadii.pill),
        border: Border.all(color: c.withValues(alpha: 0.32)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: c),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            style: TextStyle(
              fontFamily: ArchiveFonts.sans,
              fontFamilyFallback: ArchiveFonts.sansFallback,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              height: 1.1,
              color: c,
            ),
          ),
        ],
      ),
    );
  }
}

class ArchiveSwitch extends StatelessWidget {
  const ArchiveSwitch({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final enabled = onChanged != null;
    return Semantics(
      button: true,
      toggled: value,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? () => onChanged!(!value) : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 170),
            curve: Curves.easeOut,
            width: 42,
            height: 24,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(ArchiveRadii.pill),
              gradient: value ? archive.gradient : null,
              color: value ? null : Colors.white.withValues(alpha: 0.09),
              border: Border.all(
                color: value ? Colors.transparent : archive.lineStrong,
              ),
            ),
            child: AnimatedAlign(
              duration: const Duration(milliseconds: 170),
              curve: Curves.easeOut,
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: value
                      ? archive.accentInk.withValues(alpha: 0.92)
                      : archive.textDim,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.3),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ArchiveProgressBar extends StatelessWidget {
  const ArchiveProgressBar({super.key, required this.value, this.height = 4});

  final double value;
  final double height;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final v = value.isNaN ? 0.0 : value.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: SizedBox(
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: Colors.white.withValues(alpha: 0.08)),
            AnimatedFractionallySizedBox(
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic,
              alignment: Alignment.centerLeft,
              widthFactor: v,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: archive.gradient,
                  borderRadius: BorderRadius.circular(height),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 页面标题区：衬线大标题 + 说明文字。
class ArchivePageHeader extends StatelessWidget {
  const ArchivePageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.eyebrow,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final String? eyebrow;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final texts = context.texts;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (eyebrow != null) ...[
                Text(eyebrow!.toUpperCase(), style: archiveEyebrowStyle()),
                const SizedBox(height: 8),
              ],
              Text(title, style: texts.displaySmall),
              if (subtitle != null) ...[
                const SizedBox(height: 6),
                Text(
                  subtitle!,
                  style: texts.bodyMedium?.copyWith(color: ArchiveColors.textDim),
                ),
              ],
            ],
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 16), trailing!],
      ],
    );
  }
}
