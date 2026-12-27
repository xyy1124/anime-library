import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/archive_theme.dart';
import 'archive_chip.dart';
import 'archive_controls.dart';
import 'archive_dialog.dart';

const Map<String, String> kAiClassifyKindLabels = {
  'main': '正片',
  'movie': '剧场版',
  'ova': 'OVA · SP · 特典',
  'oped': 'OP / ED',
  'pv': 'PV / CM / 预告',
  'extra': '菜单与扫描件',
};

/// AI 未启用时的提示；返回 true 表示用户选择去 AI 扫描页配置。
Future<bool> showAiClassifyDisabledDialog(
  BuildContext context, {
  required String title,
}) async {
  final go = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final archive = dialogContext.archive;
      final texts = dialogContext.texts;
      return ArchiveDialog(
        title: 'AI 修正歧义分类',
        eyebrow: 'AI Classify',
        subtitle: title,
        width: 540,
        onClose: () => Navigator.of(dialogContext).pop(false),
        footer: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            ArchiveButton(
              label: '取消',
              variant: ArchiveButtonVariant.ghost,
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
            const SizedBox(width: 8),
            ArchiveButton(
              label: '去 AI 扫描页配置',
              icon: Symbols.auto_awesome_rounded,
              variant: ArchiveButtonVariant.primary,
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
        ),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: archive.warn.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: archive.warn.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Icon(Symbols.key_off_rounded, size: 18, color: archive.warn),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '尚未启用 AI。请先在「AI 扫描」页填写 DeepSeek API Key 并启用，再回来对单部番剧做歧义分类。',
                  style: texts.bodyMedium?.copyWith(height: 1.6),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
  return go == true;
}

/// 确认面板：展示歧义文件数量，可勾选「忽略缓存重新判断」。
/// 返回 null（取消）、false（只判断歧义文件）或 true（强制重新判断全部）。
Future<bool?> showAiClassifyConfirmDialog(
  BuildContext context, {
  required String dir,
  required int episodes,
  required int pending,
}) {
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      var force = false;
      return StatefulBuilder(
        builder: (context, setState) {
          final archive = context.archive;
          final texts = context.texts;
          final canStart = force || pending > 0;
          return ArchiveDialog(
            title: 'AI 修正歧义分类',
            eyebrow: 'AI Classify',
            subtitle: '只针对这一部番，结果会缓存并立即更新下方剧集分组',
            width: 580,
            onClose: () => Navigator.of(dialogContext).pop(),
            footer: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                ArchiveButton(
                  label: '取消',
                  variant: ArchiveButtonVariant.ghost,
                  onPressed: () => Navigator.of(dialogContext).pop(),
                ),
                const SizedBox(width: 8),
                ArchiveButton(
                  label: '开始分类',
                  icon: Symbols.auto_awesome_rounded,
                  variant: ArchiveButtonVariant.primary,
                  onPressed: canStart
                      ? () => Navigator.of(dialogContext).pop(force)
                      : null,
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '让 AI 检查按文件名难以判断类型的剧集（正片 / 剧场版 / OVA·特典 / OP·ED / PV / 菜单等），修正剧集分组。',
                  style: texts.bodyMedium?.copyWith(height: 1.65),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: archive.line),
                  ),
                  child: Text(
                    dir,
                    style: archiveMonoStyle(size: 11.5, color: archive.textDim),
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: archive.tint(0.08),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: archive.tint(0.28)),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        pending > 0
                            ? Symbols.auto_awesome_rounded
                            : Symbols.check_circle_rounded,
                        size: 16,
                        color: pending > 0 ? archive.accent : archive.ok,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          pending > 0
                              ? '发现 $pending 个规则拿不准的文件（全番共 $episodes 集）'
                              : '没有发现规则拿不准的文件（全番共 $episodes 集）',
                          style: texts.bodySmall?.copyWith(
                            color: archive.text,
                            height: 1.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: ArchiveCheck(
                        value: force,
                        onTap: () => setState(() => force = !force),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() => force = !force),
                        child: Text(
                          '忽略已有 AI 分类缓存，让 AI 重新判断全部剧集（最多 120 个文件，消耗更多 token；手动指定的分类会保留）',
                          style: texts.bodySmall?.copyWith(
                            color: archive.textDim,
                            height: 1.5,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (!canStart) ...[
                  const SizedBox(height: 8),
                  Text(
                    '想让 AI 复核全部剧集，可勾选上面的选项后再开始。',
                    style: texts.bodySmall?.copyWith(
                      color: archive.textFaint,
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

/// 分类进度弹窗（阻塞操作，完成或失败后由调用方关闭）。
class AiClassifyProgressDialog extends StatelessWidget {
  const AiClassifyProgressDialog({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final texts = context.texts;
    return PopScope(
      canPop: false,
      child: ArchiveDialog(
        title: 'AI 修正歧义分类',
        eyebrow: 'AI Classify',
        subtitle: title,
        width: 440,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 2.4),
              ),
              const SizedBox(height: 16),
              Text('AI 正在判断剧集分类，请稍候…', style: texts.titleSmall),
              const SizedBox(height: 6),
              Text(
                '结果会自动缓存并更新剧集分组',
                style: texts.bodySmall?.copyWith(fontSize: 11.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 分类结果弹窗：列出每个文件的原分类 → AI 分类、置信度与理由。
Future<void> showAiClassifyResultDialog(
  BuildContext context, {
  required String title,
  required Map<String, dynamic> result,
}) {
  final results = [
    for (final r in (result['results'] as List? ?? const []))
      if (r is Map) Map<String, dynamic>.from(r),
  ];
  final pending = (result['pending'] as num?)?.toInt() ?? 0;
  final total = (result['total'] as num?)?.toInt() ?? 0;
  final changed = (result['changed'] as num?)?.toInt() ?? 0;
  final failed = result['failed'] == true;
  final counts = [
    '全番共 $total 集',
    if (pending > 0) 'AI 检查 ${results.length}/$pending 个歧义文件',
    if (changed > 0) '修正 $changed 个',
  ].join('，');
  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final archive = dialogContext.archive;
      final texts = dialogContext.texts;
      return ArchiveDialog(
        title: 'AI 分类结果',
        eyebrow: 'AI Classify',
        subtitle: title,
        width: 680,
        maxHeight: 640,
        onClose: () => Navigator.of(dialogContext).pop(),
        footer: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            ArchiveButton(
              label: '关闭',
              variant: ArchiveButtonVariant.primary,
              onPressed: () => Navigator.of(dialogContext).pop(),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '「$title」：$counts。',
              style: texts.bodySmall?.copyWith(height: 1.55),
            ),
            if (failed) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: archive.danger.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: archive.danger.withValues(alpha: 0.35),
                  ),
                ),
                child: Text(
                  '${result['error'] ?? 'AI 没有返回有效的分类结果，请稍后重试'}',
                  style: texts.bodySmall?.copyWith(
                    color: archive.danger,
                    height: 1.5,
                  ),
                ),
              ),
            ] else if (pending == 0) ...[
              const SizedBox(height: 10),
              Text(
                '没有发现规则拿不准的文件，当前分组由现有规则判断。可在确认面板勾选「重新判断全部剧集」强制让 AI 复核。',
                style: texts.bodySmall?.copyWith(
                  color: archive.textDim,
                  height: 1.55,
                ),
              ),
            ] else ...[
              const SizedBox(height: 10),
              Container(
                constraints: const BoxConstraints(maxHeight: 340),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: archive.line),
                ),
                child: results.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          'AI 没有返回这些文件的分类结果。',
                          style: texts.bodySmall?.copyWith(
                            color: archive.textDim,
                          ),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        itemCount: results.length,
                        separatorBuilder: (_, _) => Divider(
                          height: 1,
                          color: archive.line.withValues(alpha: 0.6),
                        ),
                        itemBuilder: (_, i) => _resultRow(context, results[i]),
                      ),
              ),
              if (changed == 0) ...[
                const SizedBox(height: 8),
                Text(
                  'AI 的分类与现有分组一致，没有需要修正的条目。',
                  style: texts.bodySmall?.copyWith(
                    color: archive.ok,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ],
          ],
        ),
      );
    },
  );
}

Widget _resultRow(BuildContext context, Map<String, dynamic> r) {
  final archive = context.archive;
  final texts = context.texts;
  final name = '${r['name'] ?? ''}';
  final current = '${r['current'] ?? ''}';
  final kind = '${r['kind'] ?? ''}';
  final applied = r['applied'] == true;
  final diff = applied && kind != current;
  final conf = r['confidence'] is num
      ? (r['confidence'] as num).toDouble()
      : 0.0;
  final reason = '${r['reason'] ?? ''}';
  final currentLabel = kAiClassifyKindLabels[current] ?? current;
  final kindLabel = kAiClassifyKindLabels[kind] ?? kind;
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: texts.bodyMedium?.copyWith(
                  fontSize: 13,
                  color: archive.text,
                ),
              ),
              const SizedBox(height: 5),
              if (diff)
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ArchivePill(currentLabel, color: archive.textDim),
                    Icon(
                      Symbols.arrow_forward_rounded,
                      size: 13,
                      color: archive.textFaint,
                    ),
                    ArchivePill(kindLabel, color: archive.accent),
                  ],
                )
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ArchivePill(
                      applied ? kindLabel : currentLabel,
                      color: archive.textDim,
                    ),
                    if (!applied)
                      ArchivePill('置信度不足，未应用', color: archive.warn),
                  ],
                ),
              if (reason.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  'AI：$reason',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: texts.bodySmall?.copyWith(
                    fontSize: 11.5,
                    color: archive.textDim,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 10),
        Text(
          '${(conf * 100).round()}%',
          style: archiveMonoStyle(
            size: 11.5,
            color: applied ? archive.ok : archive.textFaint,
          ),
        ),
      ],
    ),
  );
}
