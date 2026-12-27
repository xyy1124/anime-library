import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/archive_theme.dart';
import 'archive_chip.dart';

/// 统一的弹窗面板：眉题 + 衬线标题 + 可滚动正文 + 可选底栏。
class ArchiveDialog extends StatelessWidget {
  const ArchiveDialog({
    super.key,
    required this.title,
    required this.child,
    this.eyebrow,
    this.subtitle,
    this.footer,
    this.width = 560,
    this.maxHeight = 720,
    this.onClose,
    this.headerTrailing,
  });

  final String title;
  final String? eyebrow;
  final String? subtitle;
  final Widget child;
  final Widget? footer;
  final double width;
  final double maxHeight;
  final VoidCallback? onClose;
  final Widget? headerTrailing;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final screen = MediaQuery.maybeOf(context)?.size;
    // 手机横屏/矮窗口收紧边距和标题区，把更多高度留给滚动内容。
    final compact =
        screen != null && (screen.height < 520 || screen.width < 420);
    final inset = compact ? 10.0 : 24.0;
    final availableHeight = screen == null
        ? maxHeight
        : (screen.height - inset * 2).clamp(200.0, double.infinity);
    final availableWidth = screen == null
        ? width
        : (screen.width - inset * 2).clamp(200.0, double.infinity);
    final effectiveMaxHeight = compact
        ? availableHeight
        : (maxHeight < availableHeight ? maxHeight : availableHeight);
    final effectiveMaxWidth = width < availableWidth ? width : availableWidth;
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      insetPadding: EdgeInsets.all(inset),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: effectiveMaxWidth,
          maxHeight: effectiveMaxHeight,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF14111A),
            borderRadius: BorderRadius.circular(compact ? 16 : 20),
            border: Border.all(color: archive.lineStrong),
            boxShadow: const [
              BoxShadow(
                color: Color(0x99000000),
                blurRadius: 48,
                offset: Offset(0, 18),
                spreadRadius: -10,
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: compact
                    ? const EdgeInsets.fromLTRB(16, 8, 8, 8)
                    : const EdgeInsets.fromLTRB(24, 20, 16, 16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (eyebrow != null && !compact) ...[
                            Text(
                              eyebrow!.toUpperCase(),
                              style: archiveEyebrowStyle(color: archive.accent),
                            ),
                            const SizedBox(height: 6),
                          ],
                          Text(
                            title,
                            style: compact
                                ? texts.titleLarge
                                : texts.headlineMedium,
                          ),
                          if (subtitle != null && !compact) ...[
                            const SizedBox(height: 4),
                            Text(
                              subtitle!,
                              style: texts.bodySmall?.copyWith(height: 1.5),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (headerTrailing != null) ...[
                      const SizedBox(width: 12),
                      headerTrailing!,
                    ],
                    if (onClose != null) ...[
                      const SizedBox(width: 8),
                      ArchiveIconButton(
                        icon: Symbols.close_rounded,
                        tooltip: '关闭',
                        size: compact ? 32 : 36,
                        iconSize: compact ? 18 : 18,
                        onPressed: onClose,
                      ),
                    ],
                  ],
                ),
              ),
              Divider(height: 1, color: archive.line),
              Flexible(
                child: Padding(
                  padding: compact
                      ? const EdgeInsets.fromLTRB(16, 8, 16, 8)
                      : const EdgeInsets.fromLTRB(24, 18, 24, 18),
                  child: child,
                ),
              ),
              if (footer != null) ...[
                Divider(height: 1, color: archive.line),
                Padding(
                  padding: compact
                      ? const EdgeInsets.fromLTRB(16, 6, 16, 8)
                      : const EdgeInsets.fromLTRB(24, 14, 24, 16),
                  child: footer!,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
