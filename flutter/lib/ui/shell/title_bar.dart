import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import '../../services/window_service.dart';
import '../../theme/archive_theme.dart';

/// 自绘标题栏：左侧可拖拽区域（双击最大化/右键系统菜单），右侧窗口按钮。
class ArchiveTitleBar extends ConsumerWidget {
  const ArchiveTitleBar({super.key, required this.sectionTitle});

  final String sectionTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final windowService = ref.read(windowServiceProvider);

    return SizedBox(
      height: 40,
      child: Row(
        children: [
          Expanded(
            child: DragToMoveArea(
              child: Container(
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.only(left: 24),
                child: Text(
                  '番剧库  ·  $sectionTitle',
                  style: TextStyle(
                    fontFamily: ArchiveFonts.sans,
                    fontFamilyFallback: ArchiveFonts.sansFallback,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0.4,
                    color: archive.textFaint,
                  ),
                ),
              ),
            ),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: windowService.isMaximized,
            builder: (context, maximized, _) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _CaptionButton(
                  icon: Symbols.remove_rounded,
                  tooltip: '最小化',
                  onTap: windowService.minimize,
                ),
                _CaptionButton(
                  icon: maximized
                      ? Symbols.filter_none_rounded
                      : Symbols.crop_square_rounded,
                  tooltip: maximized ? '还原' : '最大化',
                  onTap: windowService.toggleMaximize,
                ),
                _CaptionButton(
                  icon: Symbols.close_rounded,
                  tooltip: '关闭',
                  onTap: windowService.requestClose,
                  danger: true,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CaptionButton extends StatefulWidget {
  const _CaptionButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool danger;

  @override
  State<_CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<_CaptionButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final background = _hover
        ? (widget.danger ? const Color(0xFFE81123) : Colors.white.withValues(alpha: 0.08))
        : Colors.transparent;
    final foreground = _hover && widget.danger ? Colors.white : archive.textDim;

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 46,
            height: 40,
            color: background,
            alignment: Alignment.center,
            child: Icon(widget.icon, size: 16, color: foreground),
          ),
        ),
      ),
    );
  }
}
