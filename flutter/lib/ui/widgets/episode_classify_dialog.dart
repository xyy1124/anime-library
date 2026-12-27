import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/archive_theme.dart';
import 'ai_classify_dialog.dart';
import 'archive_controls.dart';
import 'archive_dialog.dart';

typedef EpisodeClassifyChoice = ({String action, String? kind});

/// 单集分类面板：手动选择分类，或让 AI 只重新判断这一集，或恢复自动判断。
Future<EpisodeClassifyChoice?> showEpisodeClassifyDialog(
  BuildContext context, {
  required String fileName,
  required String currentKind,
  required bool aiEnabled,
}) {
  return showDialog<EpisodeClassifyChoice>(
    context: context,
    builder: (dialogContext) {
      var selected = currentKind;
      return StatefulBuilder(
        builder: (context, setState) {
          final archive = context.archive;
          final texts = context.texts;
          final currentLabel =
              kAiClassifyKindLabels[currentKind] ?? currentKind;
          return ArchiveDialog(
            title: '修改剧集分类',
            eyebrow: 'Classify',
            subtitle: fileName,
            width: 580,
            maxHeight: 700,
            onClose: () => Navigator.of(dialogContext).pop(),
            footer: Row(
              children: [
                ArchiveButton(
                  key: const ValueKey('episode-classify-clear'),
                  label: '恢复自动判断',
                  variant: ArchiveButtonVariant.ghost,
                  dense: true,
                  onPressed: () => Navigator.of(
                    dialogContext,
                  ).pop((action: 'clear', kind: null)),
                ),
                const Spacer(),
                ArchiveButton(
                  label: '取消',
                  variant: ArchiveButtonVariant.ghost,
                  dense: true,
                  onPressed: () => Navigator.of(dialogContext).pop(),
                ),
                const SizedBox(width: 8),
                ArchiveButton(
                  key: const ValueKey('episode-classify-ai'),
                  label: 'AI 重新判断',
                  icon: Symbols.auto_awesome_rounded,
                  dense: true,
                  onPressed: aiEnabled
                      ? () => Navigator.of(
                          dialogContext,
                        ).pop((action: 'ai', kind: null))
                      : null,
                ),
                const SizedBox(width: 8),
                ArchiveButton(
                  key: const ValueKey('episode-classify-apply'),
                  label: '应用分类',
                  icon: Symbols.check_rounded,
                  variant: ArchiveButtonVariant.primary,
                  dense: true,
                  onPressed: () => Navigator.of(
                    dialogContext,
                  ).pop((action: 'manual', kind: selected)),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text('当前分类', style: texts.bodySmall),
                    const SizedBox(width: 8),
                    ArchivePill(currentLabel, color: archive.accent),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '手动选择后会覆盖按文件名规则或 AI 给出的分类，并立即更新下方剧集分组。'
                  '「恢复自动判断」会清除这一集的手动/AI 分类缓存。',
                  style: texts.bodySmall?.copyWith(height: 1.55),
                ),
                const SizedBox(height: 12),
                Container(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: archive.line),
                  ),
                  child: Column(
                    children: [
                      for (var i = 0;
                          i < kAiClassifyKindLabels.length;
                          i++) ...[
                        if (i > 0)
                          Divider(
                            height: 1,
                            color: archive.line.withValues(alpha: 0.6),
                          ),
                        _KindOption(
                          key: ValueKey(
                            'episode-kind-${kAiClassifyKindLabels.keys.elementAt(i)}',
                          ),
                          label: kAiClassifyKindLabels.values.elementAt(i),
                          selected:
                              selected ==
                              kAiClassifyKindLabels.keys.elementAt(i),
                          onTap: () => setState(
                            () => selected =
                                kAiClassifyKindLabels.keys.elementAt(i),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (!aiEnabled) ...[
                  const SizedBox(height: 10),
                  Text(
                    'AI 未启用：仍可直接手动分类；如需让 AI 重新判断这一集，请先到「AI 扫描」页配置并启用。',
                    style: texts.bodySmall?.copyWith(
                      color: archive.warn,
                      height: 1.5,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      );
    },
  );
}

class _KindOption extends StatefulWidget {
  const _KindOption({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_KindOption> createState() => _KindOptionState();
}

class _KindOptionState extends State<_KindOption> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final selected = widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          color: selected
              ? archive.tint(0.10)
              : (_hover ? Colors.white.withValues(alpha: 0.04) : Colors.transparent),
          child: Row(
            children: [
              Icon(
                selected
                    ? Symbols.radio_button_checked_rounded
                    : Symbols.radio_button_unchecked_rounded,
                size: 18,
                color: selected ? archive.accent : archive.textFaint,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.label,
                  style: texts.bodyMedium?.copyWith(
                    color: selected ? archive.text : archive.textDim,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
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
