import 'package:material_ui/material_ui.dart';

import '../../theme/archive_theme.dart';
import 'archive_controls.dart';
import 'archive_dialog.dart';

Future<void> showShortcutsHelp(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (context) => const ShortcutsHelpDialog(),
  );
}

class ShortcutsHelpDialog extends StatelessWidget {
  const ShortcutsHelpDialog({super.key});

  static const List<({List<String> keys, String desc})> _rows = [
    (keys: ['/', 'Ctrl + K'], desc: '聚焦首页搜索框'),
    (keys: ['?'], desc: '打开这份快捷键帮助'),
    (keys: ['Esc'], desc: '关闭弹窗；在详情页返回列表'),
    (keys: ['↑', '↓'], desc: '详情页：在剧集间移动选中项'),
    (keys: ['Enter'], desc: '详情页：播放当前选中的剧集'),
    (keys: ['Tab'], desc: '在输入框与按钮之间切换焦点'),
  ];

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    return ArchiveDialog(
      title: '快捷键',
      eyebrow: 'Keyboard',
      subtitle: '不用鼠标也能快速完成常用操作',
      width: 520,
      onClose: () => Navigator.of(context).pop(),
      footer: Align(
        alignment: Alignment.centerRight,
        child: ArchiveButton(
          label: '知道了',
          variant: ArchiveButtonVariant.primary,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < _rows.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            Row(
              children: [
                SizedBox(
                  width: 150,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final key in _rows[i].keys) _KeyCap(label: key),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    _rows[i].desc,
                    style: texts.bodyMedium?.copyWith(
                      color: archive.text.withValues(alpha: 0.9),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _KeyCap extends StatelessWidget {
  const _KeyCap({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 9),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.055),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: archive.lineStrong),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontFamily: ArchiveFonts.mono,
          fontFamilyFallback: ArchiveFonts.monoFallback,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          height: 1.1,
          color: archive.text,
        ),
      ),
    );
  }
}
