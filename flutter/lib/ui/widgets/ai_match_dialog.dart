import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../data/models.dart';
import '../../data/network/bangumi_network.dart';
import '../../state/backend_providers.dart';
import '../../state/library_providers.dart';
import '../../state/toast_provider.dart';
import '../../theme/archive_theme.dart';
import 'archive_chip.dart';
import 'archive_controls.dart';
import 'archive_dialog.dart';

/// 未匹配的番剧（AI 智能匹配的处理对象）。
List<Show> aiMatchTargets(List<Show> shows) => [
  for (final s in shows)
    if (s.bgmId == null || s.bgmId == 0) s,
];

String _showLabel(Show s) =>
    (s.displayTitle?.isNotEmpty ?? false) ? s.displayTitle! : s.title;

/// AI 智能匹配面板：分析未匹配番剧 → 展示 Bangumi 候选 → 用户统一确认后逐部应用。
class AiMatchDialog extends ConsumerStatefulWidget {
  const AiMatchDialog({super.key, required this.shows});

  final List<Show> shows;

  static Future<void> open(BuildContext context, {required List<Show> shows}) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AiMatchDialog(shows: shows),
    );
  }

  @override
  ConsumerState<AiMatchDialog> createState() => _AiMatchDialogState();
}

enum _Phase { intro, analyzing, review, applying, done }

class _ProposalRow {
  _ProposalRow(this.proposal)
    : candidates = [
        for (final c in (proposal['candidates'] as List? ?? const []))
          if (c is Map) Map<String, dynamic>.from(c),
      ];

  final Map<String, dynamic> proposal;
  final List<Map<String, dynamic>> candidates;
  bool accepted = true;
  int chosen = 0;

  String get showId => '${proposal['showId'] ?? ''}';
  String get title => '${proposal['title'] ?? ''}';
  Map<String, dynamic>? get chosenCandidate =>
      chosen >= 0 && chosen < candidates.length ? candidates[chosen] : null;
}

class _AiMatchDialogState extends ConsumerState<AiMatchDialog> {
  _Phase _phase = _Phase.intro;
  late final List<Show> _targets = aiMatchTargets(widget.shows);

  int _done = 0;
  int _total = 0;
  String _current = '';
  bool _cancelRequested = false;
  String? _error;

  List<_ProposalRow> _rows = [];
  List<Map<String, dynamic>> _skipped = [];

  bool _rename = false;
  int _applyDone = 0;
  int _applyTotal = 0;
  int _applyOk = 0;
  final List<String> _applyErrors = [];

  Future<void> _analyze() async {
    if (_targets.isEmpty) return;
    setState(() {
      _phase = _Phase.analyzing;
      _done = 0;
      _total = _targets.length;
      _current = '';
      _cancelRequested = false;
      _error = null;
      _rows = [];
      _skipped = [];
    });
    try {
      final res = await ref
          .read(backendProvider)
          .aiPasses
          .aiProposeMatches(
            _targets,
            onProgress: (done, total, current) {
              if (!mounted || _phase != _Phase.analyzing) return;
              setState(() {
                _done = done;
                _total = total;
                _current = current;
              });
            },
            cancelled: () => _cancelRequested,
          );
      if (!mounted) return;
      if (res['ok'] != true) {
        setState(() {
          _phase = _Phase.intro;
          _error = '${res['error'] ?? 'AI 匹配失败'}';
        });
        return;
      }
      final rows = <_ProposalRow>[];
      for (final p in (res['proposals'] as List? ?? const [])) {
        if (p is! Map) continue;
        final row = _ProposalRow(Map<String, dynamic>.from(p));
        if (row.candidates.isNotEmpty) rows.add(row);
      }
      final skipped = [
        for (final s in (res['skipped'] as List? ?? const []))
          if (s is Map) Map<String, dynamic>.from(s),
      ];
      setState(() {
        _rows = rows;
        _skipped = skipped;
        _phase = _Phase.review;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.intro;
        _error = 'AI 匹配失败：$e';
      });
    }
  }

  Future<void> _apply() async {
    final chosen = [
      for (final r in _rows)
        if (r.accepted && r.chosenCandidate != null) r,
    ];
    if (chosen.isEmpty) return;
    setState(() {
      _phase = _Phase.applying;
      _applyTotal = chosen.length;
      _applyDone = 0;
      _applyOk = 0;
      _current = '';
      _applyErrors.clear();
    });
    final backend = ref.read(backendProvider);
    for (final r in chosen) {
      if (!mounted) return;
      setState(() => _current = r.title);
      final c = r.chosenCandidate!;
      try {
        final res = await backend.fixMatch({
          'showId': r.showId,
          'bgmId': c['bgmId'],
          'rename': _rename,
          'moveRoot': null,
        });
        if (res.body['ok'] == true) {
          _applyOk++;
          final warns = [
            res.body['renameError'],
            res.body['moveError'],
          ].whereType<String>().where((e) => e.isNotEmpty).toList();
          if (warns.isNotEmpty) {
            _applyErrors.add('${r.title}：${warns.join('；')}');
          }
        } else {
          _applyErrors.add('${r.title}：${res.body['error'] ?? '应用失败'}');
        }
      } catch (e) {
        _applyErrors.add('${r.title}：$e');
      }
      _applyDone++;
      if (mounted) setState(() {});
    }
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .show(
          _applyErrors.isEmpty
              ? '已应用 $_applyOk 部匹配'
              : '已应用 $_applyOk 部匹配，${_applyErrors.length} 条提示',
        );
    try {
      await ref.read(libraryDataProvider.notifier).forceRefresh();
    } catch (_) {}
    if (!mounted) return;
    if (_applyErrors.isEmpty) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _phase = _Phase.done;
        _current = '';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final aiEnabled = ref.read(backendProvider).ai.enabled;
    final busy = _phase == _Phase.analyzing || _phase == _Phase.applying;
    return PopScope(
      canPop: !busy,
      child: ArchiveDialog(
        title: 'AI 智能匹配',
        eyebrow: 'AI Match',
        subtitle: 'AI 分析片名并检索 Bangumi，结果由你统一确认后再应用',
        width: 860,
        maxHeight: 820,
        onClose: busy ? null : () => Navigator.of(context).pop(),
        footer: _buildFooter(context, archive, texts, aiEnabled),
        child: switch (_phase) {
          _Phase.intro => _buildIntro(context, archive, texts, aiEnabled),
          _Phase.analyzing => _buildAnalyzing(context, archive, texts),
          _Phase.review => _buildReview(context, archive, texts),
          _Phase.applying => _buildApplying(context, archive, texts),
          _Phase.done => _buildDone(context, archive, texts),
        },
      ),
    );
  }

  Widget _buildFooter(
    BuildContext context,
    ArchivePalette archive,
    TextTheme texts,
    bool aiEnabled,
  ) {
    switch (_phase) {
      case _Phase.intro:
        return Row(
          children: [
            Expanded(
              child: Text(
                _error ?? '',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: texts.bodySmall?.copyWith(color: archive.danger),
              ),
            ),
            const SizedBox(width: 12),
            ArchiveButton(
              label: '取消',
              variant: ArchiveButtonVariant.ghost,
              onPressed: () => Navigator.of(context).pop(),
            ),
            const SizedBox(width: 8),
            ArchiveButton(
              label: '开始 AI 匹配（${_targets.length} 部）',
              icon: Symbols.auto_awesome_rounded,
              variant: ArchiveButtonVariant.primary,
              onPressed: aiEnabled && _targets.isNotEmpty ? _analyze : null,
            ),
          ],
        );
      case _Phase.analyzing:
        return Row(
          children: [
            Expanded(
              child: Text(
                _total > 0 ? '已分析 $_done / $_total 部' : '正在准备…',
                style: texts.bodySmall?.copyWith(color: archive.textDim),
              ),
            ),
            const SizedBox(width: 12),
            ArchiveButton(
              label: _cancelRequested ? '正在停止…' : '停止',
              icon: Symbols.stop_circle_rounded,
              variant: ArchiveButtonVariant.ghost,
              onPressed: _cancelRequested
                  ? null
                  : () => setState(() => _cancelRequested = true),
            ),
          ],
        );
      case _Phase.review:
        final selected = _rows.where((r) => r.accepted).length;
        if (_rows.isEmpty) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              ArchiveButton(
                label: '关闭',
                variant: ArchiveButtonVariant.ghost,
                onPressed: () => Navigator.of(context).pop(),
              ),
              const SizedBox(width: 8),
              ArchiveButton(
                label: '重新分析',
                icon: Symbols.refresh_rounded,
                variant: ArchiveButtonVariant.primary,
                onPressed: _analyze,
              ),
            ],
          );
        }
        return Row(
          children: [
            Expanded(
              child: Text(
                '已选 $selected / 共 ${_rows.length} 部',
                style: texts.bodySmall?.copyWith(color: archive.textDim),
              ),
            ),
            const SizedBox(width: 12),
            ArchiveButton(
              label: '取消',
              variant: ArchiveButtonVariant.ghost,
              onPressed: () => Navigator.of(context).pop(),
            ),
            const SizedBox(width: 8),
            ArchiveButton(
              label: '应用所选（$selected 部）',
              icon: Symbols.check_rounded,
              variant: ArchiveButtonVariant.primary,
              onPressed: selected == 0 ? null : _apply,
            ),
          ],
        );
      case _Phase.applying:
        return Row(
          children: [
            Expanded(
              child: Text(
                '正在应用 $_applyDone / $_applyTotal${_current.isEmpty ? '' : '：$_current'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: texts.bodySmall?.copyWith(color: archive.textDim),
              ),
            ),
            const SizedBox(width: 12),
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        );
      case _Phase.done:
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            ArchiveButton(
              label: '关闭',
              variant: ArchiveButtonVariant.primary,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        );
    }
  }

  Widget _buildIntro(
    BuildContext context,
    ArchivePalette archive,
    TextTheme texts,
    bool aiEnabled,
  ) {
    if (!aiEnabled) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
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
                    '尚未启用 AI。请先在「AI 扫描」页填写 DeepSeek API Key 并启用，再回来使用智能匹配。',
                    style: texts.bodyMedium?.copyWith(height: 1.6),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: ArchiveButton(
              label: '去 AI 扫描页配置',
              icon: Symbols.auto_awesome_rounded,
              onPressed: () {
                Navigator.of(context).pop();
                context.go('/ai');
              },
            ),
          ),
        ],
      );
    }
    if (_targets.isEmpty) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('当前没有未匹配的番剧', style: texts.titleSmall),
          const SizedBox(height: 8),
          Text(
            '文库里的番剧都已经有 Bangumi 匹配了。如果某部番匹配错了，可以在它的详情页用「修正匹配」手动改。',
            style: texts.bodyMedium?.copyWith(color: archive.textDim, height: 1.6),
          ),
        ],
      );
    }
    Widget bullet(String s) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Container(
              width: 4,
              height: 4,
              decoration: BoxDecoration(
                color: archive.accent,
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              s,
              style: texts.bodySmall?.copyWith(height: 1.6, fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
    final preview = _targets.take(8).toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: archive.tint(0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: archive.tint(0.28)),
          ),
          child: Row(
            children: [
              Icon(Symbols.auto_awesome_rounded, size: 18, color: archive.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '共有 ${_targets.length} 部番剧尚未匹配 Bangumi 信息',
                  style: texts.titleSmall?.copyWith(color: archive.text),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        bullet('AI 会先理解番名与文件夹名，再在 Bangumi 搜索候选；必要时联网搜索补充。'),
        bullet('AI 只生成候选、不会自动写入；下一步你可以逐条勾选或改选备选结果，确认后才应用。'),
        bullet('会调用已配置的 AI 接口，条目较多时会消耗一定 token；中途可以随时停止。'),
        const SizedBox(height: 8),
        Text(
          '待匹配的番剧${_targets.length > preview.length ? '（前 ${preview.length} 部）' : ''}',
          style: texts.bodySmall?.copyWith(color: archive.textDim),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final s in preview)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: archive.line),
                ),
                child: Text(
                  _showLabel(s),
                  style: texts.bodySmall?.copyWith(fontSize: 11.5, color: archive.text),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildAnalyzing(
    BuildContext context,
    ArchivePalette archive,
    TextTheme texts,
  ) {
    final pct = _total > 0 ? (_done / _total).clamp(0.0, 1.0) : null;
    final currentIndex = _total > 0 ? (_done + 1).clamp(1, _total) : 0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 22),
        const SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
        const SizedBox(height: 16),
        Text(
          _cancelRequested ? '正在停止…' : '正在分析第 $currentIndex / $_total 部',
          style: texts.titleSmall,
        ),
        const SizedBox(height: 6),
        Text(
          _current,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: texts.bodySmall?.copyWith(color: archive.textDim),
        ),
        const SizedBox(height: 4),
        Text(
          'AI 正在识别片名并检索 Bangumi，请稍候…',
          style: texts.bodySmall?.copyWith(color: archive.textFaint, fontSize: 11.5),
        ),
        const SizedBox(height: 18),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: pct,
            minHeight: 4,
            backgroundColor: Colors.white.withValues(alpha: 0.07),
            color: archive.accent,
          ),
        ),
        const SizedBox(height: 22),
      ],
    );
  }

  Widget _buildReview(
    BuildContext context,
    ArchivePalette archive,
    TextTheme texts,
  ) {
    final totalUnmatched = _rows.length + _skipped.length;
    final summary = StringBuffer(
      'AI 给出 ${_rows.length} 部番剧的候选',
    );
    if (totalUnmatched > _rows.length) {
      summary.write(
        '（${_skipped.length} 部没有找到候选，可在详情页用「修正匹配」手动搜索）',
      );
    }
    summary.write('。勾选要应用的条目，也可以改选备选结果。');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          summary.toString(),
          style: texts.bodySmall?.copyWith(height: 1.55),
        ),
        if (_skipped.any(
          (s) => '${s['reason'] ?? ''}'.contains('网络不可用'),
        )) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: archive.warn.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: archive.warn.withValues(alpha: 0.35)),
            ),
            child: Row(
              children: [
                Icon(Symbols.wifi_off_rounded, size: 16, color: archive.warn),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '部分条目没能搜索 Bangumi：网络不可用（已尝试本地代理与直连镜像）。请检查网络后点「重新分析」。',
                    style: texts.bodySmall?.copyWith(
                      color: archive.text,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            ArchiveCheck(
              value: _rename,
              onTap: () => setState(() => _rename = !_rename),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _rename = !_rename),
                child: Text(
                  '同时把本地文件夹重命名为官方名称（移动或重扫后仍保持匹配，进度与元数据一起迁移）',
                  style: texts.bodySmall?.copyWith(color: archive.textDim),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          constraints: const BoxConstraints(maxHeight: 430),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.22),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: archive.line),
          ),
          child: _rows.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(18),
                  child: Text(
                    'AI 没有找到可用的候选。可以重新分析，或在番剧详情页用「修正匹配」手动搜索。',
                    style: texts.bodyMedium?.copyWith(
                      color: archive.textDim,
                      height: 1.6,
                    ),
                  ),
                )
              : ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  itemCount: _rows.length,
                  separatorBuilder: (_, _) => Divider(
                    height: 1,
                    color: archive.line.withValues(alpha: 0.6),
                  ),
                  itemBuilder: (context, i) => _proposalCard(context, _rows[i]),
                ),
        ),
        if (_skipped.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            '没有找到候选：${_skipped.take(6).map((s) => '${s['title'] ?? ''}').join('、')}'
            '${_skipped.length > 6 ? ' 等 ${_skipped.length} 部' : ''}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: texts.bodySmall?.copyWith(
              color: archive.textFaint,
              fontSize: 11.5,
            ),
          ),
        ],
      ],
    );
  }

  Widget _proposalCard(BuildContext context, _ProposalRow row) {
    final archive = context.archive;
    final texts = context.texts;
    final ai = row.proposal['ai'];
    final reason = ai is Map && ai['reason'] is String
        ? ai['reason'] as String
        : '';
    final dir = '${row.proposal['dir'] ?? ''}';
    final folder = dir.isEmpty ? '' : p.windows.basename(dir);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: ArchiveCheck(
              value: row.accepted,
              onTap: () => setState(() => row.accepted = !row.accepted),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        row.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: texts.titleSmall?.copyWith(
                          color: row.accepted ? archive.text : archive.textDim,
                        ),
                      ),
                    ),
                    if (folder.isNotEmpty && folder != row.title) ...[
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          folder,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: texts.bodySmall?.copyWith(
                            fontSize: 11,
                            color: archive.textFaint,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                for (var i = 0; i < row.candidates.length; i++)
                  _candidateTile(
                    context,
                    row,
                    i,
                    reason: i == 0 && row.accepted ? reason : '',
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _candidateTile(
    BuildContext context,
    _ProposalRow row,
    int idx, {
    required String reason,
  }) {
    final archive = context.archive;
    final texts = context.texts;
    final c = row.candidates[idx];
    final selected = row.accepted && row.chosen == idx;
    final title = '${c['title'] ?? ''}';
    final nameJp = '${c['nameJp'] ?? ''}';
    final date = '${c['date'] ?? ''}';
    final rating = c['rating'];
    final img = bgmImageDisplayUrl('${c['img'] ?? ''}');
    final scoreRaw = c['score'];
    final score = scoreRaw is num ? scoreRaw.toDouble() : 0.0;
    final sub = [
      if (nameJp.isNotEmpty) nameJp,
      if (date.isNotEmpty) date,
      if (rating != null && '$rating'.isNotEmpty) '★$rating',
    ].join(' · ');
    final isTop = idx == 0;
    final cover = ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: 36,
        height: 52,
        child: img.isEmpty
            ? Container(
                color: const Color(0xFF241F30),
                child: Icon(
                  Symbols.movie_rounded,
                  size: 16,
                  color: archive.textFaint,
                ),
              )
            : Image.network(
                img,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Container(
                  color: const Color(0xFF241F30),
                  child: Icon(
                    Symbols.movie_rounded,
                    size: 16,
                    color: archive.textFaint,
                  ),
                ),
              ),
      ),
    );
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() {
          row.chosen = idx;
          row.accepted = true;
        }),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: selected ? archive.tint(0.13) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? archive.tint(0.55) : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Icon(
                selected
                    ? Symbols.radio_button_checked_rounded
                    : Symbols.radio_button_unchecked_rounded,
                size: 18,
                color: selected ? archive.accent : archive.textFaint,
              ),
              const SizedBox(width: 8),
              cover,
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: texts.titleSmall?.copyWith(
                              fontSize: 13.5,
                              color: selected
                                  ? archive.text
                                  : archive.text.withValues(alpha: 0.86),
                            ),
                          ),
                        ),
                        if (isTop) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: archive.tint(0.16),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: archive.tint(0.4),
                              ),
                            ),
                            child: Text(
                              'AI 推荐',
                              style: TextStyle(
                                fontFamily: ArchiveFonts.sans,
                                fontFamilyFallback: ArchiveFonts.sansFallback,
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: archive.accent,
                                height: 1.2,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (sub.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: texts.bodySmall?.copyWith(
                          fontSize: 11.5,
                          color: archive.textDim,
                        ),
                      ),
                    ],
                    if (reason.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        'AI：$reason',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: texts.bodySmall?.copyWith(
                          fontSize: 11.5,
                          color: archive.accent.withValues(alpha: 0.85),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${(score * 100).round()}%',
                style: TextStyle(
                  fontFamily: ArchiveFonts.mono,
                  fontFamilyFallback: ArchiveFonts.monoFallback,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: score >= 0.75
                      ? archive.ok
                      : (score >= 0.6 ? archive.warn : archive.textDim),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildApplying(
    BuildContext context,
    ArchivePalette archive,
    TextTheme texts,
  ) {
    final pct = _applyTotal > 0 ? (_applyDone / _applyTotal).clamp(0.0, 1.0) : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 22),
        const SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
        const SizedBox(height: 16),
        Text('正在应用匹配 $_applyDone / $_applyTotal', style: texts.titleSmall),
        const SizedBox(height: 6),
        Text(
          _current,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: texts.bodySmall?.copyWith(color: archive.textDim),
        ),
        const SizedBox(height: 4),
        Text(
          '正在逐部获取 Bangumi 详情并下载封面…',
          style: texts.bodySmall?.copyWith(color: archive.textFaint, fontSize: 11.5),
        ),
        const SizedBox(height: 18),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: pct,
            minHeight: 4,
            backgroundColor: Colors.white.withValues(alpha: 0.07),
            color: archive.accent,
          ),
        ),
        const SizedBox(height: 22),
      ],
    );
  }

  Widget _buildDone(
    BuildContext context,
    ArchivePalette archive,
    TextTheme texts,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('已应用 $_applyOk 部匹配', style: texts.titleSmall),
        const SizedBox(height: 6),
        Text(
          '以下条目有提示（匹配已写入，但重命名/移动未完成或其他问题）：',
          style: texts.bodySmall?.copyWith(color: archive.textDim, height: 1.5),
        ),
        const SizedBox(height: 10),
        Container(
          constraints: const BoxConstraints(maxHeight: 260),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: archive.warn.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: archive.warn.withValues(alpha: 0.3)),
          ),
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: _applyErrors.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (_, i) => Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Symbols.info_rounded, size: 15, color: archive.warn),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _applyErrors[i],
                    style: texts.bodySmall?.copyWith(height: 1.5),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
