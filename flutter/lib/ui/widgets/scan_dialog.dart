import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/format.dart';
import '../../core/ui_prefs.dart';
import '../../data/settings/settings_service.dart';
import '../../state/library_providers.dart';
import '../../state/scan_controller.dart';
import '../../state/toast_provider.dart';
import '../../state/ui_prefs_provider.dart';
import '../../theme/archive_theme.dart';
import 'archive_chip.dart';
import 'archive_controls.dart';
import 'archive_dialog.dart';

/// 扫描设置对话框：模式选择 + 根目录/番剧子目录勾选（父子互斥）。
class ScanDialog extends ConsumerStatefulWidget {
  const ScanDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (_) => const ScanDialog(),
    );
  }

  @override
  ConsumerState<ScanDialog> createState() => _ScanDialogState();
}

class _ScanDialogState extends ConsumerState<ScanDialog> {
  String _mode = 'quick';
  List<SettingsRoot> _roots = const [];
  final Set<String> _selectedRoots = {};
  final Set<String> _selectedDirs = {};
  final Set<String> _expanded = {};
  final Map<String, List<String>> _children = {};
  final Map<String, String> _childErrors = {};
  final Set<String> _loading = {};
  bool _loadingRoots = false;
  String? _rootsError;

  static const _modes = ['quick', 'smart', 'deep'];
  static const _hint =
      '快速检查：只读根目录，已有缓存的番剧直接复用，只完整扫描新增/改名的番剧目录，秒级完成；'
      '智能增量：只核对缓存过期的番剧目录，未变化的直接复用，日常推荐；'
      '深度重扫：逐个番剧重新核对目录内容（子目录仅在缓存过期或变化时重新递归），最准但最慢。'
      '只想扫某几部时，展开根目录后勾选番剧。';
  static const _compactHint =
      '快速：只扫新增/改名番剧，最快；智能：只核对过期缓存，推荐；深度：逐部重新核对，最准。'
      '展开根目录可只扫某几部。';

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(uiPrefsProvider);
    if (prefs.lastScanMode != null && _modes.contains(prefs.lastScanMode)) {
      _mode = prefs.lastScanMode!;
    }
    if (ref.read(libraryRepositoryProvider).usesWebDavScan) {
      _loadingRoots = true;
      unawaited(_loadWebDavRoots());
    } else {
      _roots = ref.read(settingsServiceProvider).load().roots;
      _selectInitialRoots(prefs);
    }
  }

  void _selectInitialRoots(UiPrefs prefs) {
    final names = _roots.map((r) => r.name).toSet();
    _selectedRoots.clear();
    _selectedDirs.clear();
    if (prefs.scanRoots == null) {
      _selectedRoots.addAll(names);
    } else {
      _selectedRoots.addAll(prefs.scanRoots!.where(names.contains));
    }
    for (final d in prefs.scanDirs) {
      for (final r in _roots) {
        if (_isUnder(r.path, d) && !_selectedRoots.contains(r.name)) {
          _selectedDirs.add(d);
        }
      }
    }
  }

  Future<void> _loadWebDavRoots() async {
    try {
      final roots = await ref
          .read(libraryRepositoryProvider)
          .resolveScanRoots();
      if (!mounted) return;
      final prefs = ref.read(uiPrefsProvider);
      setState(() {
        _roots = [
          for (final r in roots)
            SettingsRoot(
              id: r.id,
              name: r.name,
              path: r.path,
              rawPath: r.path,
              tag: r.tag,
            ),
        ];
        _selectInitialRoots(prefs);
        _loadingRoots = false;
        _rootsError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _roots = const [];
        _selectedRoots.clear();
        _selectedDirs.clear();
        _loadingRoots = false;
        _rootsError = '$e';
      });
    }
  }

  void _retryWebDavRoots() {
    setState(() {
      _loadingRoots = true;
      _rootsError = null;
    });
    unawaited(_loadWebDavRoots());
  }

  static String _childPath(String rootPath, String name) {
    final base = rootPath.replaceFirst(RegExp(r'[\\/]+$'), '');
    return p.windows.join(base, name);
  }

  static bool _isUnder(String rootPath, String dir) {
    final base = p.windows.normalize(rootPath).toLowerCase();
    final d = p.windows.normalize(dir).toLowerCase();
    return d.startsWith('$base\\');
  }

  void _toggleRoot(SettingsRoot root) {
    setState(() {
      if (!_selectedRoots.remove(root.name)) {
        _selectedRoots.add(root.name);
        _selectedDirs.removeWhere((d) => _isUnder(root.path, d));
      }
    });
  }

  void _toggleChild(SettingsRoot root, String name) {
    setState(() {
      final dir = _childPath(root.path, name);
      if (_selectedRoots.contains(root.name)) {
        _selectedRoots.remove(root.name);
        final all = _children[root.id] ?? const <String>[];
        for (final n in all) {
          final d = _childPath(root.path, n);
          if (d != dir) _selectedDirs.add(d);
        }
      } else if (!_selectedDirs.remove(dir)) {
        _selectedDirs.add(dir);
      }
    });
  }

  Future<void> _toggleExpand(SettingsRoot root) async {
    if (_expanded.contains(root.id)) {
      setState(() => _expanded.remove(root.id));
      return;
    }
    setState(() => _expanded.add(root.id));
    if (_children.containsKey(root.id) || _loading.contains(root.id)) return;
    setState(() => _loading.add(root.id));
    try {
      final names = await ref
          .read(libraryRepositoryProvider)
          .listScanSubdirs(root.path);
      if (!mounted) return;
      setState(() {
        _children[root.id] = names;
        _loading.remove(root.id);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _childErrors[root.id] = '$e';
        _loading.remove(root.id);
      });
    }
  }

  Future<void> _start() async {
    final roots = [
      for (final r in _roots)
        if (_selectedRoots.contains(r.name)) r.name,
    ];
    final dirs = _selectedDirs.toList();
    if (roots.isEmpty && dirs.isEmpty) {
      ref.read(uiPrefsProvider.notifier).setLastScanMode(_mode);
      ref.read(toastProvider.notifier).show('请至少选择一个扫描目标');
      return;
    }
    final ok = await requestScanWithToast(ref, {
      'mode': _mode,
      'roots': roots,
      'dirs': dirs,
    }, rememberPrefs: true);
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final webDav = ref.read(libraryRepositoryProvider).usesWebDavScan;
    final compact = MediaQuery.sizeOf(context).width < 560;
    final canStart =
        !_loadingRoots &&
        _rootsError == null &&
        (_selectedRoots.isNotEmpty || _selectedDirs.isNotEmpty);
    final countText =
        '已选 ${_selectedRoots.length} 个根目录、${_selectedDirs.length} 个番剧目录';
    final cancelButton = ArchiveButton(
      label: '取消',
      variant: ArchiveButtonVariant.ghost,
      onPressed: () => Navigator.of(context).pop(),
    );
    final startButton = ArchiveButton(
      label: '开始扫描',
      icon: Symbols.radar_rounded,
      variant: ArchiveButtonVariant.primary,
      onPressed: canStart ? () => unawaited(_start()) : null,
    );
    final footer = compact
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(countText, style: texts.bodySmall),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: cancelButton),
                  const SizedBox(width: 8),
                  Expanded(flex: 2, child: startButton),
                ],
              ),
            ],
          )
        : Row(
            children: [
              Expanded(child: Text(countText, style: texts.bodySmall)),
              const SizedBox(width: 12),
              cancelButton,
              const SizedBox(width: 8),
              startButton,
            ],
          );
    return ArchiveDialog(
      title: '扫描设置',
      eyebrow: 'Scan Settings',
      subtitle: '选择扫描模式和要扫描的目录；只勾选番剧时应展开根目录',
      width: 680,
      maxHeight: 760,
      onClose: () => Navigator.of(context).pop(),
      footer: footer,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final mode in _modes)
                  ArchiveChip(
                    label: kScanModeLabels[mode]!,
                    selected: _mode == mode,
                    icon: mode == 'quick'
                        ? Symbols.bolt_rounded
                        : (mode == 'smart'
                              ? Symbols.auto_mode_rounded
                              : Symbols.radar_rounded),
                    onTap: () => setState(() => _mode = mode),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              compact ? _compactHint : _hint,
              style: texts.bodySmall?.copyWith(height: compact ? 1.5 : 1.6),
            ),
            const SizedBox(height: 16),
            if (_loadingRoots)
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.03),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: archive.line),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: archive.accent,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '正在读取 WebDAV 目录…',
                        style: texts.bodyMedium?.copyWith(
                          color: archive.textDim,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else if (_rootsError != null)
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: archive.danger.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: archive.danger.withValues(alpha: 0.3),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '读取 WebDAV 目录失败：$_rootsError',
                      style: texts.bodyMedium?.copyWith(color: archive.danger),
                    ),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: ArchiveButton(
                        label: '重试',
                        icon: Symbols.refresh_rounded,
                        dense: true,
                        onPressed: _retryWebDavRoots,
                      ),
                    ),
                  ],
                ),
              )
            else if (_roots.isEmpty)
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.03),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: archive.line),
                ),
                child: Text(
                  webDav
                      ? '当前 WebDAV 根目录下没有可扫描的番剧文件夹，请检查「设置 → WebDAV 媒体源」是否指向存放番剧的媒体根目录。'
                      : '尚未配置番剧目录。请先到「设置 → 媒体目录」添加要扫描的文件夹。',
                  style: texts.bodyMedium?.copyWith(color: archive.textDim),
                ),
              )
            else
              for (final root in _roots) _buildRoot(root),
          ],
        ),
      ),
    );
  }

  Widget _buildRoot(SettingsRoot root) {
    final archive = context.archive;
    final texts = context.texts;
    final compact = MediaQuery.sizeOf(context).width < 560;
    final selected = _selectedRoots.contains(root.name);
    final expanded = _expanded.contains(root.id);
    final indeterminate =
        !selected && _selectedDirs.any((d) => _isUnder(root.path, d));
    final pathText = Text(
      root.path,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: archiveMonoStyle(size: 11, color: archive.textFaint),
    );
    final titleRow = Row(
      children: [
        ArchiveCheck(
          value: selected,
          indeterminate: indeterminate,
          onTap: () => _toggleRoot(root),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            root.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: texts.titleSmall?.copyWith(color: archive.text),
          ),
        ),
        const SizedBox(width: 8),
        ArchivePill(root.tag.isEmpty ? '正剧' : root.tag),
        if (!compact) ...[const SizedBox(width: 8), Expanded(child: pathText)],
      ],
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.025),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selected || indeterminate ? archive.tint(0.35) : archive.line,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _toggleRoot(root),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                    child: compact
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              titleRow,
                              const SizedBox(height: 6),
                              Padding(
                                padding: const EdgeInsets.only(left: 30),
                                child: pathText,
                              ),
                            ],
                          )
                        : titleRow,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ArchiveButton(
                  label: expanded ? '收起' : '展开',
                  dense: true,
                  variant: ArchiveButtonVariant.ghost,
                  onPressed: () => _toggleExpand(root),
                ),
              ),
            ],
          ),
          if (expanded)
            Padding(
              padding: compact
                  ? const EdgeInsets.fromLTRB(28, 0, 10, 10)
                  : const EdgeInsets.fromLTRB(40, 0, 14, 10),
              child: _buildChildren(root, selected),
            ),
        ],
      ),
    );
  }

  Widget _buildChildren(SettingsRoot root, bool rootSelected) {
    final archive = context.archive;
    final texts = context.texts;
    if (_loading.contains(root.id)) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text('读取子目录…', style: texts.bodySmall),
      );
    }
    final error = _childErrors[root.id];
    if (error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(
          '读取失败：$error',
          style: texts.bodySmall?.copyWith(color: archive.danger),
        ),
      );
    }
    final names = _children[root.id] ?? const <String>[];
    if (names.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text('没有子目录，可勾选根目录扫描直属文件', style: texts.bodySmall),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final name in names)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _toggleChild(root, name),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  ArchiveCheck(
                    value:
                        rootSelected ||
                        _selectedDirs.contains(_childPath(root.path, name)),
                    onTap: () => _toggleChild(root, name),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: texts.bodyMedium?.copyWith(
                        fontSize: 13,
                        color: archive.text.withValues(alpha: 0.86),
                      ),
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
