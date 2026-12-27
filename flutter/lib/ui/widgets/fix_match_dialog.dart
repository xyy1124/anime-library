import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/models.dart';
import '../../data/network/bangumi_network.dart';
import '../../state/backend_providers.dart';
import '../../state/toast_provider.dart';
import '../../theme/archive_theme.dart';
import 'archive_chip.dart';
import 'archive_controls.dart';
import 'archive_dialog.dart';

/// 修正匹配面板：搜索 Bangumi → 选中条目 → 可选重命名/移动分类 → 应用。
class FixMatchDialog extends ConsumerStatefulWidget {
  const FixMatchDialog({
    super.key,
    required this.show,
    required this.allShows,
    this.onApplied,
  });

  final Show show;
  final List<Show> allShows;

  /// 应用成功后的回调（由详情页负责刷新与延时关闭）。
  final void Function(Map<String, dynamic> result)? onApplied;

  static Future<void> open(
    BuildContext context, {
    required Show show,
    required List<Show> allShows,
    void Function(Map<String, dynamic> result)? onApplied,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => FixMatchDialog(
        show: show,
        allShows: allShows,
        onApplied: onApplied,
      ),
    );
  }

  @override
  ConsumerState<FixMatchDialog> createState() => _FixMatchDialogState();
}

class _FixMatchDialogState extends ConsumerState<FixMatchDialog> {
  late final TextEditingController _query;
  bool _searching = false;
  bool _aiSearching = false;
  String? _aiNote;
  String? _searchError;
  List<Map<String, dynamic>>? _results;
  Map<String, dynamic>? _pick;
  bool _rename = false;
  String _moveRoot = '';
  bool _applying = false;
  String _msg = '';

  @override
  void initState() {
    super.initState();
    final s = widget.show;
    final raw = (s.bgmTitle ?? '').isNotEmpty
        ? s.bgmTitle!
        : ((s.folderTitle ?? '').isNotEmpty ? s.folderTitle! : s.title);
    _query = TextEditingController(
      text: raw.length > 40 ? raw.substring(0, 40) : raw,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _search();
    });
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  List<String> _rootOptions() {
    final roots = <String>[];
    for (final s in widget.allShows) {
      if (s.root.isNotEmpty && !roots.contains(s.root)) roots.add(s.root);
    }
    return roots;
  }

  Future<void> _search() async {
    if (_searching || _aiSearching || _applying) return;
    final q = _query.text.trim();
    if (q.isEmpty) return;
    setState(() {
      _searching = true;
      _searchError = null;
      _aiNote = null;
      _results = null;
      _pick = null;
    });
    try {
      final r = await ref.read(backendProvider).bgmSearch(q);
      if (!mounted) return;
      final listRaw = r.body['list'];
      final list = <Map<String, dynamic>>[];
      if (r.body['ok'] == true && listRaw is List) {
        for (final item in listRaw) {
          if (item is Map) list.add(Map<String, dynamic>.from(item));
        }
      }
      setState(() {
        _searching = false;
        _results = r.body['ok'] == true ? list : null;
        _searchError = r.body['ok'] == true
            ? null
            : '${r.body['error'] ?? '搜索失败'}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _results = null;
        _searchError = '搜索失败：$e';
      });
    }
  }

  Future<void> _aiSearch() async {
    if (_searching || _aiSearching || _applying) return;
    final backend = ref.read(backendProvider);
    if (!backend.ai.enabled) {
      setState(() {
        _searchError = 'AI 未启用，请先到「AI 扫描」页配置并启用';
        _aiNote = null;
        _results = null;
        _pick = null;
      });
      return;
    }
    setState(() {
      _aiSearching = true;
      _searchError = null;
      _aiNote = null;
      _results = null;
      _pick = null;
    });
    try {
      final r = await backend.aiSearchMatch(widget.show.id);
      if (!mounted) return;
      final body = r.body;
      if (body['ok'] != true) {
        setState(() {
          _aiSearching = false;
          _results = null;
          _searchError = '${body['error'] ?? 'AI 搜索失败'}';
        });
        return;
      }
      final listRaw = body['candidates'];
      final list = <Map<String, dynamic>>[];
      if (listRaw is List) {
        for (final item in listRaw) {
          if (item is Map) list.add(Map<String, dynamic>.from(item));
        }
      }
      final ai = body['ai'] is Map ? body['ai'] as Map : const {};
      final reason = '${ai['reason'] ?? ''}'.trim();
      final queries = ai['searchQueries'] is List
          ? (ai['searchQueries'] as List)
                .map((q) => '$q')
                .where((q) => q.isNotEmpty)
                .take(3)
                .toList()
          : const <String>[];
      final conf = ai['confidence'] is num ? ai['confidence'] as num : null;
      final parts = <String>[
        if (reason.isNotEmpty) 'AI 分析：$reason',
        if (queries.isNotEmpty) '建议关键词：${queries.join(' / ')}',
        if (conf != null) '置信度 ${(conf * 100).round()}%',
      ];
      setState(() {
        _aiSearching = false;
        _results = list;
        _aiNote = list.isEmpty
            ? 'AI 联网搜索没有找到 Bangumi 候选，可修改关键词后手动搜索'
            : parts.join(' · ');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _aiSearching = false;
        _results = null;
        _searchError = 'AI 搜索失败：$e';
      });
    }
  }

  void _close() {
    if (_applying) return;
    Navigator.of(context).pop();
  }

  Future<void> _apply() async {
    final pick = _pick;
    if (pick == null || _applying) return;
    setState(() {
      _applying = true;
      _msg = '正在应用…';
    });
    Map<String, dynamic> body;
    try {
      final r = await ref
          .read(backendProvider)
          .fixMatch({
            'showId': widget.show.id,
            'bgmId': pick['bgmId'],
            'rename': _rename,
            'moveRoot': _moveRoot.isEmpty ? null : _moveRoot,
          });
      body = r.body;
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _applying = false;
        _msg = '失败：$e';
      });
      return;
    }
    if (!mounted) return;
    if (body['ok'] != true) {
      setState(() {
        _applying = false;
        _msg = '失败：${body['error'] ?? '未知错误'}';
      });
      return;
    }
    final msgs = <String>[];
    final meta = body['meta'];
    final metaTitle = meta is Map && meta['title'] is String
        ? meta['title'] as String
        : '${pick['title'] ?? ''}';
    msgs.add('已匹配到「$metaTitle」');
    final renamed = body['renamed'];
    if (renamed is Map) {
      msgs.add('文件夹已重命名：${renamed['from']} → ${renamed['to']}');
    }
    if (body['renameError'] is String && (body['renameError'] as String).isNotEmpty) {
      msgs.add('重命名未执行：${body['renameError']}');
    }
    final moved = body['moved'];
    if (moved is Map) msgs.add('已移动到分类「${moved['to']}」');
    if (body['moveError'] is String && (body['moveError'] as String).isNotEmpty) {
      msgs.add('移动未执行：${body['moveError']}');
    }
    setState(() {
      _msg = msgs.join('；');
      _applying = false;
    });
    ref.read(toastProvider.notifier).show('修正完成 ✓');
    widget.onApplied?.call(body);
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 900), () {
        if (mounted) Navigator.of(context).pop();
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final s = widget.show;
    final title = (s.displayTitle?.isNotEmpty ?? false)
        ? s.displayTitle!
        : s.title;
    final roots = _rootOptions();
    // 弹窗不响应遮罩点击，Esc 也会被文本框的 DismissIntent 吞掉，这里显式拦截。
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
      child: ArchiveDialog(
      title: '修正匹配',
      eyebrow: 'Fix Match',
      subtitle: '当前条目：$title',
      width: 840,
      maxHeight: 780,
      onClose: _applying ? null : _close,
      footer: Row(
        children: [
          Expanded(
            child: Text(
              _msg,
              style: texts.bodySmall?.copyWith(
                color: _msg.startsWith('失败')
                    ? archive.danger
                    : (_msg.startsWith('已匹配') ? archive.ok : archive.textDim),
                height: 1.45,
              ),
            ),
          ),
          const SizedBox(width: 12),
          ArchiveButton(
            label: '取消',
            variant: ArchiveButtonVariant.ghost,
            onPressed: _applying ? null : _close,
          ),
          const SizedBox(width: 8),
          ArchiveButton(
            label: _applying ? '正在应用…' : '应用',
            icon: Symbols.check_rounded,
            variant: ArchiveButtonVariant.primary,
            onPressed: _pick == null || _applying ? null : _apply,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _query,
                  autofocus: true,
                  onTapOutside: (_) {},
                  onSubmitted: (_) => _search(),
                  decoration: const InputDecoration(
                    hintText: '输入番名搜索 Bangumi 条目…',
                    prefixIcon: Padding(
                      padding: EdgeInsets.only(left: 12, right: 8),
                      child: Icon(Symbols.search_rounded, size: 18),
                    ),
                    prefixIconConstraints: BoxConstraints(
                      minWidth: 0,
                      minHeight: 0,
                    ),
                  ),
                  style: const TextStyle(fontSize: 13.5),
                ),
              ),
              const SizedBox(width: 8),
              ArchiveButton(
                label: '搜索',
                icon: Symbols.search_rounded,
                onPressed: _searching || _aiSearching || _applying
                    ? null
                    : _search,
              ),
              const SizedBox(width: 8),
              ArchiveButton(
                label: 'AI 联网搜索',
                icon: Symbols.travel_explore_rounded,
                dense: true,
                onPressed: _searching || _aiSearching || _applying
                    ? null
                    : _aiSearch,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            height: 330,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.22),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: archive.line),
            ),
            child: _buildResults(),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              ArchiveCheck(
                value: _rename,
                onTap: _applying
                    ? null
                    : () => setState(() => _rename = !_rename),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _applying
                      ? null
                      : () => setState(() => _rename = !_rename),
                  child: Text(
                    '同时重命名本地文件夹（仅在目录名与番名不一致时改名，进度与元数据自动迁移）',
                    style: texts.bodySmall?.copyWith(color: archive.textDim),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Text('移动分类', style: texts.bodySmall?.copyWith(color: archive.textDim)),
              const SizedBox(width: 10),
              PopupMenuButton<String>(
                enabled: !_applying,
                tooltip: '选择要移动到的分类',
                onSelected: (v) => setState(() => _moveRoot = v),
                itemBuilder: (context) => [
                  const PopupMenuItem(value: '', child: Text('不移动')),
                  for (final r in roots)
                    PopupMenuItem(value: r, child: Text('→ $r')),
                ],
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: archive.lineStrong),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _moveRoot.isEmpty ? '不移动' : '→ $_moveRoot',
                        style: texts.bodyMedium?.copyWith(fontSize: 13),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        Symbols.expand_more_rounded,
                        size: 16,
                        color: archive.textDim,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildResults() {
    final archive = context.archive;
    final texts = context.texts;
    Widget hint(String text) => Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: texts.bodyMedium?.copyWith(color: archive.textDim),
        ),
      ),
    );
    if (_searching) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2.2),
        ),
      );
    }
    if (_aiSearching) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.2),
            ),
            const SizedBox(height: 12),
            Text(
              'AI 正在联网搜索匹配…',
              style: texts.bodySmall?.copyWith(color: archive.textDim),
            ),
          ],
        ),
      );
    }
    Widget body;
    if (_searchError != null) {
      body = hint('$_searchError\n\n可修改关键词后点「搜索」或「AI 联网搜索」重试');
    } else if (_results == null) {
      body = hint('搜索后从结果里选正确的条目，或点「AI 联网搜索」让 AI 联网核实片名');
    } else if (_results!.isEmpty) {
      body = hint('没有结果，换个关键词试试，或点「AI 联网搜索」');
    } else {
      final results = _results!;
      body = ListView.builder(
        padding: const EdgeInsets.all(8),
        itemCount: results.length,
        itemBuilder: (context, i) {
          final item = results[i];
          final selected = identical(_pick, item);
          return _FixResultItem(
            item: item,
            selected: selected,
            onTap: () => setState(() => _pick = item),
          );
        },
      );
    }
    final note = _aiNote;
    if (note == null) return body;
    return Column(
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: archive.tint(0.08),
            border: Border(bottom: BorderSide(color: archive.line)),
          ),
          child: Text(
            note,
            style: texts.bodySmall?.copyWith(
              color: archive.textDim,
              height: 1.4,
            ),
          ),
        ),
        Expanded(child: body),
      ],
    );
  }
}

class _FixResultItem extends StatefulWidget {
  const _FixResultItem({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final Map<String, dynamic> item;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_FixResultItem> createState() => _FixResultItemState();
}

class _FixResultItemState extends State<_FixResultItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final item = widget.item;
    final title = '${item['title'] ?? ''}';
    final nameJp = '${item['nameJp'] ?? ''}';
    final date = '${item['date'] ?? ''}';
    final rating = item['rating'];
    final img = bgmImageDisplayUrl('${item['img'] ?? ''}');
    final sub = [
      if (nameJp.isNotEmpty) nameJp,
      if (date.isNotEmpty) date,
      if (rating != null && '$rating'.isNotEmpty) '★$rating',
    ].join(' · ');
    final selected = widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: selected
                ? archive.tint(0.15)
                : (_hover
                      ? Colors.white.withValues(alpha: 0.05)
                      : Colors.transparent),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? archive.tint(0.6)
                  : (_hover ? archive.line : Colors.transparent),
            ),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 42,
                  height: 60,
                  child: img.isEmpty
                      ? Container(
                          color: const Color(0xFF241F30),
                          child: Icon(
                            Symbols.movie_rounded,
                            size: 18,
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
                              size: 18,
                              color: archive.textFaint,
                            ),
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: texts.titleSmall?.copyWith(color: archive.text),
                    ),
                    if (sub.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: texts.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                selected
                    ? Symbols.check_circle_rounded
                    : Symbols.radio_button_unchecked_rounded,
                size: 20,
                color: selected ? archive.accent : archive.textFaint,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
