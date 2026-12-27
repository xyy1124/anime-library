import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../../core/format.dart';
import '../../core/ui_prefs.dart';
import '../../data/models.dart';
import '../../data/player/danmaku_prefetch.dart';
import '../../data/text/collation.dart';
import '../../state/backend_providers.dart';
import '../../state/embedded_player_provider.dart';
import '../../state/library_providers.dart';
import '../../state/media_source_provider.dart';
import '../../state/player_providers.dart';
import '../../state/scan_controller.dart';
import '../../state/toast_provider.dart';
import '../../state/ui_prefs_provider.dart';
import '../../theme/archive_theme.dart';
import '../responsive.dart';
import '../shell/title_bar.dart';
import '../widgets/archive_chip.dart';
import '../widgets/archive_controls.dart';
import '../widgets/archive_dialog.dart';
import '../widgets/ai_classify_dialog.dart';
import '../widgets/episode_classify_dialog.dart';
import '../widgets/fix_match_dialog.dart';
import '../widgets/show_cover.dart';

const List<({String kind, String label})> _kKindOrder = [
  (kind: 'main', label: '正片'),
  (kind: 'movie', label: '剧场版'),
  (kind: 'ova', label: 'OVA · SP · 特典'),
  (kind: 'oped', label: 'OP / ED'),
  (kind: 'pv', label: 'PV / CM / 预告'),
  (kind: 'extra', label: '菜单与扫描件'),
];

const Map<String, String> _kKindTag = {
  'movie': '剧场',
  'ova': 'SP',
  'oped': 'OP',
  'pv': 'PV',
  'extra': '菜单',
};

const Map<String, String> _kSeasonCn = {
  'S1': '第一季',
  'S2': '第二季',
  'S3': '第三季',
  'S4': '第四季',
  'S5': '第五季',
  'S6': '第六季',
};

class _EpItem {
  const _EpItem(this.ep, this.index);

  final Episode ep;
  final int index;
}

class _EpSegment {
  _EpSegment(this.key);

  final String key;
  final List<_EpItem> items = [];
}

class ShowDetailPage extends ConsumerStatefulWidget {
  const ShowDetailPage({super.key, required this.showId});

  final String showId;

  @override
  ConsumerState<ShowDetailPage> createState() => _ShowDetailPageState();
}

class _ShowDetailPageState extends ConsumerState<ShowDetailPage> {
  final ScrollController _scroll = ScrollController();
  final FocusNode _focus = FocusNode(debugLabel: 'show-detail');
  final Set<String> _collapsed = {'ova', 'oped', 'pv', 'extra'};
  final Map<String, GlobalKey> _epKeys = {};

  Show? _lastShow;
  List<Show> _lastShows = const [];
  String? _selectionInitializedFor;
  String? _selectedEpPath;
  bool _closing = false;
  Timer? _closeTimer;

  // 弹幕预取徽章状态
  String? _danmakuFor;
  String? _danmakuText;
  Color? _danmakuColor;
  bool _danmakuVisible = false;
  int _danmakuSeq = 0;
  Timer? _danmakuDebounce;
  Timer? _danmakuPending;

  @override
  void dispose() {
    _closeTimer?.cancel();
    _danmakuDebounce?.cancel();
    _danmakuPending?.cancel();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // 数据与导航
  // ---------------------------------------------------------------------------

  Show? _findShow(List<Show> shows) {
    for (final s in shows) {
      if (s.id == widget.showId) return s;
    }
    return null;
  }

  void _goBack() {
    if (_closing) return;
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    } else {
      context.go('/');
    }
  }

  List<Episode> _orderedEpisodes(Show show, String kind) {
    final items = _grouped(show)[kind];
    if (items == null) return const [];
    return [for (final it in items) it.ep];
  }

  List<Episode> _navEpisodes(Show show) {
    final out = <Episode>[];
    for (final g in _kKindOrder) {
      if (_collapsed.contains(g.kind)) continue;
      out.addAll(_orderedEpisodes(show, g.kind));
    }
    return out;
  }

  void _moveSelection(int delta) {
    final show = _lastShow;
    if (show == null) return;
    final list = _navEpisodes(show);
    if (list.isEmpty) return;
    final paths = [for (final e in list) episodePath(show, e)];
    var idx = _selectedEpPath == null ? -1 : paths.indexOf(_selectedEpPath!);
    if (idx < 0) {
      idx = delta > 0 ? 0 : paths.length - 1;
    } else {
      idx = (idx + delta).clamp(0, paths.length - 1);
    }
    setState(() => _selectedEpPath = paths[idx]);
    final path = paths[idx];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _epKeys[path]?.currentContext;
      if (ctx != null && mounted) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.35,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _playSelected() {
    final show = _lastShow;
    if (show == null) return;
    final path = _selectedEpPath;
    if (path != null) {
      unawaited(_playPath(show, path));
    } else {
      _playContinue(show);
    }
  }

  Future<void> _playPath(Show show, String path) async {
    final shows = _lastShows.isNotEmpty ? _lastShows : <Show>[show];
    await playEpisodeFile(ref, path, shows);
  }

  Episode? _continueTarget(Show show) {
    final cur = show.current;
    if (cur != null) return cur;
    for (final e in show.episodes) {
      if (e.kind == 'main') return e;
    }
    return show.episodes.isEmpty ? null : show.episodes.first;
  }

  void _playContinue(Show show) {
    final target = _continueTarget(show);
    if (target == null) return;
    unawaited(_playPath(show, episodePath(show, target)));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      _goBack();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveSelection(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _moveSelection(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _playSelected();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ---------------------------------------------------------------------------
  // 弹幕预取
  // ---------------------------------------------------------------------------

  void _scheduleDanmaku(Show show) {
    if (_danmakuFor == show.id) return;
    _danmakuFor = show.id;
    _danmakuDebounce?.cancel();
    _danmakuPending?.cancel();
    final seq = ++_danmakuSeq;
    if (_danmakuVisible) {
      _danmakuVisible = false;
      _danmakuText = null;
    }
    _danmakuDebounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || seq != _danmakuSeq) return;
      final prefs = ref.read(uiPrefsProvider);
      if (prefs.playerMode == PlayerMode.embedded) {
        _prefetchEmbeddedDanmaku(show, seq, prefs);
        return;
      }
      _danmakuPending = Timer(const Duration(milliseconds: 220), () {
        if (!mounted || seq != _danmakuSeq) return;
        setState(() {
          _danmakuVisible = true;
          _danmakuText = '弹幕预取中…';
          _danmakuColor = context.archive.accent;
        });
      });
      unawaited(() async {
        try {
          final settings = ref.read(settingsServiceProvider).load();
          final repo = ref.read(libraryRepositoryProvider);
          final result = await ref
              .read(danmakuPrefetcherProvider)
              .prefetch(
                danmakuPrefetch: settings.danmakuPrefetch,
                mpv: settings.mpv,
                offline: repo.offline,
                show: show,
              );
          if (!mounted || seq != _danmakuSeq) return;
          final num = result['num'];
          final label = num == null ? '' : '第 $num 集';
          final state = result['state'];
          setState(() {
            if (state == 'ready') {
              _danmakuText = '$label弹幕已缓存';
              _danmakuColor = context.archive.ok;
              _danmakuVisible = true;
            } else if (state == 'miss' || state == 'matched') {
              _danmakuText = '$label弹幕将在播放时加载';
              _danmakuColor = ArchiveColors.textDim;
              _danmakuVisible = true;
            } else {
              _danmakuVisible = false;
              _danmakuText = null;
            }
          });
        } catch (_) {
          if (!mounted || seq != _danmakuSeq) return;
          setState(() {
            _danmakuVisible = false;
            _danmakuText = null;
          });
        } finally {
          _danmakuPending?.cancel();
        }
      }());
    });
  }

  /// 内嵌模式：打开详情时按当前/下一集预取弹幕到 data/danmaku/ 缓存；失败静默。
  void _prefetchEmbeddedDanmaku(Show show, int seq, UiPrefs prefs) {
    if (!prefs.danmakuEnabled) return;
    final target = danmakuTarget(show);
    if (target == null) return;
    final num = target.num;
    final label = num == null ? '' : '第 $num 集';
    _danmakuPending = Timer(const Duration(milliseconds: 220), () {
      if (!mounted || seq != _danmakuSeq) return;
      setState(() {
        _danmakuVisible = true;
        _danmakuText = '弹幕预取中…';
        _danmakuColor = context.archive.accent;
      });
    });
    unawaited(() async {
      try {
        final bgm = (show.bgmTitle ?? '').trim();
        final display = (show.displayTitle ?? '').trim();
        final title = bgm.isNotEmpty
            ? bgm
            : (display.isNotEmpty ? display : show.title);
        final epTitle = (target.bangumiTitle ?? '').trim().isNotEmpty
            ? target.bangumiTitle!.trim()
            : (target.name.trim().isNotEmpty
                  ? target.name.trim()
                  : target.file);
        final result = await ref
            .read(danmakuServiceProvider)
            .fetch(
              showTitle: title,
              episodeNumber: target.num,
              episodeName: epTitle,
            );
        if (!mounted || seq != _danmakuSeq) return;
        setState(() {
          if (result.ok && result.comments.isNotEmpty) {
            _danmakuText = '$label弹幕已缓存';
            _danmakuColor = context.archive.ok;
            _danmakuVisible = true;
          } else {
            _danmakuVisible = false;
            _danmakuText = null;
          }
        });
      } catch (_) {
        if (!mounted || seq != _danmakuSeq) return;
        setState(() {
          _danmakuVisible = false;
          _danmakuText = null;
        });
      } finally {
        _danmakuPending?.cancel();
      }
    }());
  }

  // ---------------------------------------------------------------------------
  // 操作
  // ---------------------------------------------------------------------------

  Future<void> _openFix(Show show) async {
    final shows = _lastShows.isNotEmpty ? _lastShows : <Show>[show];
    await FixMatchDialog.open(
      context,
      show: show,
      allShows: shows,
      onApplied: (_) {
        _closing = true;
        unawaited(() async {
          try {
            await ref.read(libraryDataProvider.notifier).forceRefresh();
          } catch (_) {}
          if (!mounted) return;
          _closeTimer?.cancel();
          _closeTimer = Timer(const Duration(milliseconds: 1000), () {
            if (mounted) context.go('/');
          });
        }());
      },
    );
    if (mounted) _focus.requestFocus();
  }

  Future<void> _pushBangumi(Show show) async {
    final toast = ref.read(toastProvider.notifier);
    toast.show('正在推送进度到 Bangumi…');
    try {
      final r = await ref.read(backendProvider).pushBangumi({
        'showId': show.id,
      });
      if (!mounted) return;
      final b = r.body;
      if (b['ok'] == true) {
        if (b['skipped'] == true) {
          toast.show('${b['msg'] ?? '无需同步'}');
        } else {
          final updated = b['updated'];
          final typeLabel = b['typeLabel'];
          final epStatus = updated is Map ? updated['ep_status'] : null;
          toast.show(
            '已同步到 Bangumi${typeLabel != null ? '（$typeLabel）' : ''}'
            '${epStatus != null ? '，进度 $epStatus 话' : ''}',
          );
        }
        await ref.read(libraryDataProvider.notifier).refresh();
      } else {
        toast.show('推送失败：${b['error'] ?? '未知'}');
      }
    } catch (e) {
      if (mounted) toast.show('推送失败：$e');
    }
  }

  Future<void> _setBgmState(Show show, int type) async {
    final toast = ref.read(toastProvider.notifier);
    toast.show('正在设置 Bangumi 状态…');
    try {
      final r = await ref.read(backendProvider).setBangumiState({
        'showId': show.id,
        'type': type,
      });
      if (!mounted) return;
      if (r.body['ok'] == true) {
        toast.show('已设为：${r.body['label'] ?? batchStateLabel(type)}');
        await ref.read(libraryDataProvider.notifier).refresh();
      } else {
        toast.show('设置失败：${r.body['error'] ?? '未知错误'}');
      }
    } catch (e) {
      if (mounted) toast.show('设置失败：$e');
    }
  }

  Future<void> _tidySeasons(Show show) async {
    final archive = context.archive;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ArchiveDialog(
        title: '按季整理',
        eyebrow: 'Tidy Seasons',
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
              label: '确认整理',
              icon: Symbols.drive_file_move_rounded,
              variant: ArchiveButtonVariant.primary,
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '将把该目录里按季混放的文件移动到各自的子文件夹（例：第一季/、第二季/），\n观看进度会自动跟随迁移。\n\n确定执行吗？',
              style: context.texts.bodyMedium?.copyWith(height: 1.7),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: archive.line),
              ),
              child: Text(
                show.dir,
                style: archiveMonoStyle(size: 11.5, color: archive.textDim),
              ),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    final toast = ref.read(toastProvider.notifier);
    toast.show('正在整理文件…');
    try {
      final r = await ref.read(backendProvider).tidySeasons({
        'showId': show.id,
      });
      if (!mounted) return;
      final b = r.body;
      if (b['ok'] == true) {
        final summary = b['summary'] is List
            ? (b['summary'] as List).join('、')
            : '${b['summary'] ?? ''}';
        final errors = b['errors'] is List ? b['errors'] as List : const [];
        toast.show(
          '整理完成：$summary${errors.isNotEmpty ? '（${errors.length} 个问题）' : ''}',
        );
        _closing = true;
        context.go('/');
        unawaited(
          Future<void>.delayed(const Duration(milliseconds: 1500), () async {
            try {
              await ref.read(libraryDataProvider.notifier).forceRefresh();
            } catch (_) {}
          }),
        );
      } else {
        toast.show('整理失败：${b['error'] ?? '未知错误'}');
      }
    } catch (e) {
      if (mounted) toast.show('整理失败：$e');
    }
  }

  Future<void> _aiClassifyShow(Show show) async {
    final backend = ref.read(backendProvider);
    final toast = ref.read(toastProvider.notifier);
    final display = _titleOf(show);
    if (!backend.ai.enabled) {
      final go = await showAiClassifyDisabledDialog(context, title: display);
      if (go && mounted) context.go('/ai');
      return;
    }
    final preview = backend.aiClassifyShowPreview(show.id);
    if (preview['ok'] != true) {
      toast.show('${preview['error'] ?? '无法分析该条目'}');
      return;
    }
    final total = preview['episodes'] is num
        ? (preview['episodes'] as num).toInt()
        : show.episodes.length;
    final pending = preview['pending'] is num
        ? (preview['pending'] as num).toInt()
        : 0;
    final force = await showAiClassifyConfirmDialog(
      context,
      dir: show.dir,
      episodes: total,
      pending: pending,
    );
    if (force == null || !mounted) return;
    final nav = Navigator.of(context, rootNavigator: true);
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => AiClassifyProgressDialog(title: display),
      ),
    );
    Map<String, dynamic> result;
    try {
      final r = await backend.aiClassifyShow(show.id, force: force);
      result = Map<String, dynamic>.from(r.body);
      if (result['ok'] != true) {
        result = {
          'ok': false,
          'error': result['error'] ?? 'AI 分类失败（${r.status}）',
        };
      }
    } catch (e) {
      result = {'ok': false, 'error': '$e'};
    }
    if (!mounted) return;
    nav.pop();
    if (result['ok'] != true) {
      toast.show('AI 分类失败：${result['error'] ?? '未知错误'}');
      return;
    }
    try {
      await ref.read(libraryDataProvider.notifier).forceRefresh();
    } catch (_) {}
    if (!mounted) return;
    final changed = result['changed'] is num
        ? (result['changed'] as num).toInt()
        : 0;
    final failed = result['failed'] == true;
    if (!failed) {
      toast.show(changed > 0 ? 'AI 分类完成：修正 $changed 个' : 'AI 分类完成：无需修正');
    }
    await showAiClassifyResultDialog(context, title: display, result: result);
  }

  Future<void> _refreshAfterClassify() async {
    try {
      await ref.read(libraryDataProvider.notifier).forceRefresh();
    } catch (_) {}
  }

  Future<void> _openEpisodeClassify(Show show, Episode ep) async {
    final backend = ref.read(backendProvider);
    final toast = ref.read(toastProvider.notifier);
    final path = episodePath(show, ep);
    final fileName = ep.name.isNotEmpty ? ep.name : p.windows.basename(ep.file);
    final choice = await showEpisodeClassifyDialog(
      context,
      fileName: fileName,
      currentKind: ep.kind,
      aiEnabled: backend.ai.enabled,
    );
    if (choice == null || !mounted) return;
    final action = choice.action;
    if (action == 'manual') {
      final kind = choice.kind ?? ep.kind;
      final label = kAiClassifyKindLabels[kind] ?? kind;
      final r = backend.setEpisodeKind({
        'showId': show.id,
        'path': path,
        'kind': kind,
      });
      if (r.body['ok'] != true) {
        toast.show('修改分类失败：${r.body['error'] ?? '未知错误'}');
        return;
      }
      await _refreshAfterClassify();
      if (!mounted) return;
      toast.show('已将「$fileName」分类为「$label」');
      return;
    }
    if (action == 'clear') {
      final r = backend.clearEpisodeKind({'showId': show.id, 'path': path});
      if (r.body['ok'] != true) {
        toast.show('恢复自动判断失败：${r.body['error'] ?? '未知错误'}');
        return;
      }
      await _refreshAfterClassify();
      if (!mounted) return;
      toast.show('已恢复「$fileName」为自动判断');
      return;
    }
    if (action == 'ai') {
      final nav = Navigator.of(context, rootNavigator: true);
      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => AiClassifyProgressDialog(title: fileName),
        ),
      );
      Map<String, dynamic> res;
      try {
        final r = await backend.aiReclassifyEpisode({
          'showId': show.id,
          'path': path,
        });
        res = Map<String, dynamic>.from(r.body);
        if (res['ok'] != true && res['error'] == null) {
          res = {'ok': false, 'error': 'AI 重新分类失败（${r.status}）'};
        }
      } catch (e) {
        res = {'ok': false, 'error': '$e'};
      }
      if (!mounted) return;
      nav.pop();
      if (res['ok'] != true) {
        toast.show('AI 重新分类失败：${res['error'] ?? '未知错误'}');
        return;
      }
      await _refreshAfterClassify();
      if (!mounted) return;
      final applied = res['applied'] == true;
      final kind = '${res['kind'] ?? ep.kind}';
      final label = kAiClassifyKindLabels[kind] ?? kind;
      final conf = res['confidence'] is num
          ? (res['confidence'] as num).toDouble()
          : 0.0;
      if (!applied) {
        toast.show('AI 置信度不足（${(conf * 100).round()}%），未修改分类');
      } else if (res['changed'] == true) {
        toast.show('AI 已将「$fileName」重新分类为「$label」');
      } else {
        toast.show('AI 判断「$fileName」仍为「$label」');
      }
    }
  }

  Future<void> _removeShow(Show show) async {
    final archive = context.archive;
    final rawId = show.id.split('#').first;
    final siblings = _lastShows
        .where((s) => s.id.split('#').first == rawId)
        .length;
    final display = (show.displayTitle?.isNotEmpty ?? false)
        ? show.displayTitle!
        : show.title;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ArchiveDialog(
        title: '从文库移除',
        eyebrow: 'Remove From Library',
        width: 520,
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
              label: '移除',
              icon: Symbols.delete_outline_rounded,
              variant: ArchiveButtonVariant.danger,
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '将把「$display」从文库中移除${siblings > 1 ? '（同一文件夹下的 $siblings 个条目会一并移除）' : ''}。\n\n'
              '只移除文库索引与匹配信息，不会删除磁盘上的任何文件，观看进度也会保留。',
              style: context.texts.bodyMedium?.copyWith(height: 1.7),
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
                show.dir,
                style: archiveMonoStyle(size: 11.5, color: archive.textDim),
              ),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    final toast = ref.read(toastProvider.notifier);
    try {
      final r = ref.read(backendProvider).removeShows({
        'ids': [show.id],
      });
      if (r.body['ok'] != true) {
        toast.show('移除失败：${r.body['error'] ?? '未知错误'}');
        return;
      }
      final removed = r.body['removed'];
      toast.show(
        '已从文库移除${removed is num && removed > 1 ? ' $removed 个条目' : ''}',
      );
      _closing = true;
      final notifier = ref.read(libraryDataProvider.notifier);
      context.go('/');
      unawaited(notifier.forceRefresh());
    } catch (e) {
      if (mounted) toast.show('移除失败：$e');
    }
  }

  void _openFolder(Show show) {
    final r = ref.read(backendProvider).openFolder({'dir': show.dir});
    if (!r.ok) {
      ref.read(toastProvider.notifier).show('${r.body['error'] ?? '无法打开文件夹'}');
    }
  }

  Future<void> _openBangumiUrl(String rawUrl) async {
    var url = rawUrl.trim();
    if (url.startsWith('//')) url = 'https:$url';
    final uri = Uri.tryParse(url);
    var ok = false;
    if (uri != null && uri.hasScheme) {
      try {
        ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (_) {
        ok = false;
      }
    }
    if (!ok && mounted) {
      ref.read(toastProvider.notifier).show('无法打开浏览器：$rawUrl');
    }
  }

  // ---------------------------------------------------------------------------
  // 剧集分组
  // ---------------------------------------------------------------------------

  Map<String, List<_EpItem>> _grouped(Show show) {
    final groups = <String, List<_EpItem>>{};
    for (var i = 0; i < show.episodes.length; i++) {
      final ep = show.episodes[i];
      groups.putIfAbsent(ep.kind, () => []).add(_EpItem(ep, i));
    }
    final seenNums = <num>{};
    var hasDupNum = false;
    final srcSet = <String>{};
    for (final e in show.episodes) {
      if (e.kind != 'main') continue;
      if (e.num != null) {
        if (!seenNums.add(e.num!)) hasDupNum = true;
      }
      if (e.src != null && e.src!.isNotEmpty) srcSet.add(e.src!);
    }
    final multiSrc = srcSet.length > 1;
    if (hasDupNum || multiSrc) {
      int cmp(_EpItem a, _EpItem b) {
        final ea = a.ep;
        final eb = b.ep;
        final sa = (ea.src ?? '').isEmpty ? '~~' : ea.src!;
        final sb = (eb.src ?? '').isEmpty ? '~~' : eb.src!;
        if (sa != sb) return ZhNumericCollator.compare(sa, sb);
        final na = ea.num ?? 9999;
        final nb = eb.num ?? 9999;
        if (na != nb) return na.compareTo(nb);
        return ZhNumericCollator.compare(ea.file, eb.file);
      }

      for (final list in groups.values) {
        stableSort(list, cmp);
      }
    }
    return groups;
  }

  // ---------------------------------------------------------------------------
  // 构建
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final mobile = ref.watch(mobileUiProvider);
    final async = ref.watch(libraryDataProvider);
    final latest = async.value?.shows;
    if (latest != null) _lastShows = latest;
    Show? show = latest != null ? _findShow(latest) : null;
    show ??= _findShow(_lastShows);
    if (show == null && (_closing || async.isLoading)) show = _lastShow;
    if (show != null) {
      _lastShow = show;
      if (_selectionInitializedFor != show.id) {
        _selectionInitializedFor = show.id;
        final target = _continueTarget(show);
        _selectedEpPath = target == null ? null : episodePath(show, target);
      }
    }

    Widget content;
    if (show == null) {
      content = async.isLoading
          ? const _DetailLoading()
          : const _DetailNotFound();
    } else {
      content = _buildDetail(context, show);
      _scheduleDanmaku(show);
    }

    return Scaffold(
      backgroundColor: ArchiveColors.bg0,
      body: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const Positioned.fill(child: ColoredBox(color: ArchiveColors.bg0)),
            if (show != null)
              Positioned.fill(
                child: BlurredCoverBackdrop(
                  cover: show.cover,
                  title: _titleOf(show),
                  blur: 46,
                  scrim: 0.62,
                  cacheWidth: 420,
                ),
              ),
            if (show != null)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.30),
                        ArchiveColors.bg0.withValues(alpha: 0.78),
                        ArchiveColors.bg0,
                      ],
                      stops: const [0, 0.48, 1],
                    ),
                  ),
                ),
              ),
            Column(
              children: [
                if (mobile)
                  SafeArea(
                    bottom: false,
                    child: Row(
                      children: [
                        const SizedBox(width: 6),
                        ArchiveIconButton(
                          icon: Symbols.arrow_back_rounded,
                          tooltip: '返回列表',
                          onPressed: _goBack,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '番剧详情',
                          style: TextStyle(
                            fontFamily: ArchiveFonts.sans,
                            fontFamilyFallback: ArchiveFonts.sansFallback,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: context.archive.textDim,
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  Row(
                    children: [
                      const SizedBox(width: 10),
                      ArchiveIconButton(
                        icon: Symbols.arrow_back_rounded,
                        tooltip: '返回列表 (Esc)',
                        onPressed: _goBack,
                      ),
                      const Expanded(
                        child: ArchiveTitleBar(sectionTitle: '详情'),
                      ),
                    ],
                  ),
                Expanded(child: content),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _titleOf(Show show) {
    final d = show.displayTitle;
    return (d != null && d.isNotEmpty) ? d : show.title;
  }

  /// 已有季度徽章时不再重复展示形如「2025年4月」的月份标签。
  List<String> _displayTags(Show show) {
    final monthTag = RegExp(r'^\d{4}年\d{1,2}月$');
    return show.tags
        .map((t) => '$t')
        .where((t) => t != show.quarterLabel && !monthTag.hasMatch(t))
        .take(10)
        .toList();
  }

  Widget _buildDetail(BuildContext context, Show show) {
    final title = _titleOf(show);
    final bgmSuffix =
        (show.bgmTitle != null &&
            show.bgmTitle!.isNotEmpty &&
            show.bgmTitle != title &&
            !title.contains(show.bgmTitle!) &&
            !show.bgmTitle!.contains(title))
        ? '（${show.bgmTitle}）'
        : '';
    final primary = show.primaryCount ?? 0;
    final extra = show.extraCount ?? 0;
    final rating = show.rating;
    final counts =
        '$primary 集${extra > 0 ? ' + $extra 个特典' : ''} · 已看 ${show.watchedCount} 集';
    final tail =
        '${show.tag.isNotEmpty ? ' · ${show.tag}' : ''}${rating != null ? ' · Bangumi ★$rating' : ''}';
    final subText = [
      if (show.cardSub.isNotEmpty) show.cardSub,
      '$counts$tail',
    ].join(' · ');
    final target = _continueTarget(show);
    final continueLabel = show.current != null
        ? (show.current!.num != null ? '继续观看 第 ${show.current!.num} 集' : '继续观看')
        : (target != null && target.kind == 'main' && target.num != null
              ? '开始观看 第 ${target.num} 集'
              : '播放');
    final archive = context.archive;
    final mobile = ref.watch(mobileUiProvider);
    final screen = MediaQuery.sizeOf(context);
    final phone = mobile && screen.width < kPhoneWidthBreakpoint;
    final groups = _grouped(show);
    final multiSrc =
        show.episodes
            .where(
              (e) => e.kind == 'main' && e.src != null && e.src!.isNotEmpty,
            )
            .map((e) => e.src!)
            .toSet()
            .length >
        1;
    final tidyVisible =
        show.canTidySeasons == true &&
        !RegExp(r'(第[一二三四五六七八九十]季|[Ss]\d|\d(?:nd|rd|th)\s*[Ss]eason)')
            .hasMatch(show.dir);

    if (phone) {
      return _buildPhoneDetail(
        context,
        show,
        title: title,
        bgmSuffix: bgmSuffix,
        subText: subText,
        continueLabel: continueLabel,
        target: target,
        groups: groups,
        multiSrc: multiSrc,
        tidyVisible: tidyVisible,
      );
    }

    final compactHeight = mobile && screen.height < 500;
    final posterWidth = compactHeight ? 136.0 : (mobile ? 180.0 : 224.0);

    return SingleChildScrollView(
      controller: _scroll,
      padding: mobile
          ? (compactHeight
                ? const EdgeInsets.fromLTRB(24, 8, 24, 56)
                : const EdgeInsets.fromLTRB(28, 12, 28, 64))
          : const EdgeInsets.fromLTRB(40, 14, 40, 72),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ---- 头图区 ----
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    key: const ValueKey('detail-poster'),
                    width: posterWidth,
                    child: AspectRatio(
                      aspectRatio: 2 / 3,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x99000000),
                              blurRadius: 40,
                              offset: Offset(0, 18),
                              spreadRadius: -10,
                            ),
                          ],
                        ),
                        child: Hero(
                          tag: 'show-cover-${show.id}',
                          child: Material(
                            color: Colors.transparent,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(16),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.14),
                                  ),
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: ShowCover(
                                  cover: show.cover,
                                  title: title,
                                  cacheWidth: mobile ? 360 : 480,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: mobile ? 24 : 32),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (show.tag.isNotEmpty) ArchivePill(show.tag),
                            if (show.bgmStatusLabel != null &&
                                show.bgmStatusLabel!.isNotEmpty)
                              ArchivePill(
                                'Bangumi：${show.bgmStatusLabel}',
                                color: _bgmPillColor(context, show),
                              ),
                            if (show.quarterLabel.isNotEmpty)
                              ArchivePill(
                                show.quarterLabel,
                                color: ArchiveColors.textDim,
                              ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Flexible(
                              child: Text(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: mobile
                                    ? (compactHeight
                                          ? context.texts.headlineMedium
                                          : context.texts.headlineLarge)
                                    : context.texts.displayMedium,
                              ),
                            ),
                            if (bgmSuffix.isNotEmpty)
                              Flexible(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 260,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.only(left: 8),
                                    child: Text(
                                      bgmSuffix,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: context.texts.titleLarge?.copyWith(
                                        color: archive.textDim,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          subText,
                          style: context.texts.bodyMedium?.copyWith(
                            color: archive.textDim,
                            height: 1.6,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 7,
                          runSpacing: 7,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (_danmakuVisible && _danmakuText != null)
                              ArchivePill(
                                _danmakuText!,
                                color: _danmakuColor ?? archive.accent,
                                icon: Symbols.subtitles_rounded,
                              ),
                            if (show.bgmStatusLabel == null ||
                                show.bgmStatusLabel!.isEmpty) ...[
                              if (show.bgmId != null)
                                const ArchivePill(
                                  'Bangumi：未收藏',
                                  color: ArchiveColors.textDim,
                                )
                              else
                                ArchivePill(
                                  '未匹配到 Bangumi 条目，可点「修正匹配」搜索指定',
                                  color: archive.warn,
                                  icon: Symbols.info_rounded,
                                ),
                            ],
                            if (needsMatchConfirm(show))
                              ArchivePill(
                                '自动匹配相似度 ${((show.matchScore ?? 0) * 100).round()}%，请确认',
                                color: archive.warn,
                                icon: Symbols.help_rounded,
                              ),
                            for (final t in _displayTags(show))
                              ArchivePill(t, color: ArchiveColors.textDim),
                          ],
                        ),
                        const SizedBox(height: 22),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            ArchiveButton(
                              label: continueLabel,
                              icon: Symbols.play_arrow_rounded,
                              variant: ArchiveButtonVariant.primary,
                              onPressed: target == null
                                  ? null
                                  : () => _playContinue(show),
                            ),
                            if (!mobile)
                              ArchiveButton(
                                label: '修正匹配',
                                icon: Symbols.auto_fix_high_rounded,
                                onPressed: () => unawaited(_openFix(show)),
                              ),
                            _moreMenu(show, tidyVisible: tidyVisible),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 30),
              // ---- 剧集区 ----
              if (show.episodes.isEmpty)
                ArchiveCard(
                  padding: const EdgeInsets.all(28),
                  child: Center(
                    child: Text(
                      '这个条目下没有找到视频文件。',
                      style: context.texts.bodyMedium,
                    ),
                  ),
                )
              else
                for (final g in _kKindOrder)
                  if ((groups[g.kind] ?? const []).isNotEmpty)
                    _buildGroup(
                      context,
                      show: show,
                      kind: g.kind,
                      label: g.label,
                      items: groups[g.kind]!,
                      multiSrc: multiSrc,
                      compact: false,
                    ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _moreMenu(Show show, {required bool tidyVisible}) {
    final mobile = ref.watch(mobileUiProvider);
    return _MoreMenu(
      show: show,
      tidyVisible: tidyVisible,
      localOps: !mobile,
      onPush: () => unawaited(_pushBangumi(show)),
      onSetBgm: (type) => unawaited(_setBgmState(show, type)),
      onOpenBangumi: show.bgmUrl == null
          ? null
          : () => unawaited(_openBangumiUrl(show.bgmUrl!)),
      onRescan: () => unawaited(
        requestScanWithToast(ref, {
          'dirs': [show.dir],
        }),
      ),
      onOpenFolder: () => _openFolder(show),
      onAiClassify: () => unawaited(_aiClassifyShow(show)),
      onTidy: tidyVisible ? () => unawaited(_tidySeasons(show)) : null,
      onRemove: () => unawaited(_removeShow(show)),
    );
  }

  Widget _buildPhoneDetail(
    BuildContext context,
    Show show, {
    required String title,
    required String bgmSuffix,
    required String subText,
    required String continueLabel,
    required Episode? target,
    required Map<String, List<_EpItem>> groups,
    required bool multiSrc,
    required bool tidyVisible,
  }) {
    final archive = context.archive;
    final texts = context.texts;
    final size = MediaQuery.sizeOf(context);
    final posterWidth = size.height < 480 ? 88.0 : 108.0;
    final statusPills = <Widget>[
      if (show.tag.isNotEmpty) ArchivePill(show.tag),
      if (show.bgmStatusLabel != null && show.bgmStatusLabel!.isNotEmpty)
        ArchivePill(
          'Bangumi：${show.bgmStatusLabel}',
          color: _bgmPillColor(context, show),
        ),
      if (show.quarterLabel.isNotEmpty)
        ArchivePill(show.quarterLabel, color: ArchiveColors.textDim),
    ];
    final extraPills = <Widget>[
      if (_danmakuVisible && _danmakuText != null)
        ArchivePill(
          _danmakuText!,
          color: _danmakuColor ?? archive.accent,
          icon: Symbols.subtitles_rounded,
        ),
      if (show.bgmStatusLabel == null || show.bgmStatusLabel!.isEmpty) ...[
        if (show.bgmId != null)
          const ArchivePill(
            'Bangumi：未收藏',
            color: ArchiveColors.textDim,
          )
        else
          ArchivePill(
            '未匹配到 Bangumi 条目，可点「修正匹配」搜索指定',
            color: archive.warn,
            icon: Symbols.info_rounded,
          ),
      ],
      if (needsMatchConfirm(show))
        ArchivePill(
          '自动匹配相似度 ${((show.matchScore ?? 0) * 100).round()}%，请确认',
          color: archive.warn,
          icon: Symbols.help_rounded,
        ),
      for (final t in _displayTags(show))
        ArchivePill(t, color: ArchiveColors.textDim),
    ];
    return SingleChildScrollView(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ---- 手机头图区：封面 + 核心信息；标签与操作占满整行 ----
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    key: const ValueKey('detail-poster'),
                    width: posterWidth,
                    child: AspectRatio(
                      aspectRatio: 2 / 3,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x99000000),
                              blurRadius: 40,
                              offset: Offset(0, 18),
                              spreadRadius: -10,
                            ),
                          ],
                        ),
                        child: Hero(
                          tag: 'show-cover-${show.id}',
                          child: Material(
                            color: Colors.transparent,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(16),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.14),
                                  ),
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: ShowCover(
                                  cover: show.cover,
                                  title: title,
                                  cacheWidth: 240,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (statusPills.isNotEmpty)
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: statusPills,
                          ),
                        const SizedBox(height: 10),
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: texts.headlineMedium,
                        ),
                        if (bgmSuffix.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            bgmSuffix,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: texts.bodyMedium?.copyWith(
                              color: archive.textDim,
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        Text(
                          subText,
                          style: texts.bodySmall?.copyWith(
                            color: archive.textDim,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (extraPills.isNotEmpty) ...[
                const SizedBox(height: 14),
                Wrap(
                  spacing: 7,
                  runSpacing: 7,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: extraPills,
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: ArchiveButton(
                      label: continueLabel,
                      icon: Symbols.play_arrow_rounded,
                      variant: ArchiveButtonVariant.primary,
                      onPressed: target == null
                          ? null
                          : () => _playContinue(show),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _moreMenu(show, tidyVisible: tidyVisible),
                ],
              ),
              const SizedBox(height: 22),
              // ---- 剧集区 ----
              if (show.episodes.isEmpty)
                ArchiveCard(
                  padding: const EdgeInsets.all(28),
                  child: Center(
                    child: Text(
                      '这个条目下没有找到视频文件。',
                      style: texts.bodyMedium,
                    ),
                  ),
                )
              else
                for (final g in _kKindOrder)
                  if ((groups[g.kind] ?? const []).isNotEmpty)
                    _buildGroup(
                      context,
                      show: show,
                      kind: g.kind,
                      label: g.label,
                      items: groups[g.kind]!,
                      multiSrc: multiSrc,
                      compact: true,
                    ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGroup(
    BuildContext context, {
    required Show show,
    required String kind,
    required String label,
    required List<_EpItem> items,
    required bool multiSrc,
    required bool compact,
  }) {
    final archive = context.archive;
    final expanded = !_collapsed.contains(kind);
    final segments = <_EpSegment>[];
    if (multiSrc && (kind == 'main' || kind == 'movie')) {
      for (final it in items) {
        final ep = it.ep;
        final src = (ep.srcCn != null && ep.srcCn!.isNotEmpty)
            ? ep.srcCn!
            : ((ep.src != null && ep.src!.isNotEmpty) ? ep.src! : '其他来源');
        final seasonCn = _kSeasonCn[ep.season];
        final key = '$src${seasonCn != null ? ' · $seasonCn' : ''}';
        if (segments.isEmpty || segments.last.key != key) {
          segments.add(_EpSegment(key));
        }
        segments.last.items.add(it);
      }
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() {
              if (expanded) {
                _collapsed.add(kind);
              } else {
                _collapsed.remove(kind);
              }
            }),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.03),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: archive.line),
              ),
              child: Row(
                children: [
                  Icon(
                    expanded
                        ? Symbols.expand_more_rounded
                        : Symbols.chevron_right_rounded,
                    size: 20,
                    color: archive.accent,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    label,
                    style: TextStyle(
                      fontFamily: ArchiveFonts.serif,
                      fontFamilyFallback: ArchiveFonts.serifFallback,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      height: 1.2,
                      color: archive.text,
                      fontVariations: const [FontVariation('wght', 600)],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '${items.length} 个',
                    style: archiveMonoStyle(size: 12, color: archive.textFaint),
                  ),
                  const Spacer(),
                  Text(expanded ? '收起' : '展开', style: context.texts.bodySmall),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            const SizedBox(height: 8),
            if (segments.isNotEmpty)
              for (final seg in segments) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
                  child: Row(
                    children: [
                      Container(
                        width: 3,
                        height: 14,
                        decoration: BoxDecoration(
                          gradient: archive.gradient,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        seg.key,
                        style: context.texts.titleSmall?.copyWith(
                          color: archive.accent,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${seg.items.length} 个',
                        style: archiveMonoStyle(
                          size: 11.5,
                          color: archive.textFaint,
                        ),
                      ),
                    ],
                  ),
                ),
                _buildEpisodeList(context, show, seg.items, multiSrc, compact),
              ]
            else
              _buildEpisodeList(context, show, items, multiSrc, compact),
          ],
        ],
      ),
    );
  }

  /// 平板/桌面宽屏时剧集分两列展示，手机单列。
  Widget _buildEpisodeList(
    BuildContext context,
    Show show,
    List<_EpItem> items,
    bool multiSrc,
    bool compact,
  ) {
    if (items.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final twoCols =
            !compact && constraints.maxWidth >= 900 && items.length > 1;
        if (!twoCols) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final it in items)
                _buildEpisodeRow(context, show, it, multiSrc, compact: compact),
            ],
          );
        }
        final width = (constraints.maxWidth - 12) / 2;
        return Wrap(
          spacing: 12,
          runSpacing: 0,
          children: [
            for (final it in items)
              SizedBox(
                width: width,
                child: _buildEpisodeRow(
                  context,
                  show,
                  it,
                  multiSrc,
                  compact: false,
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildEpisodeRow(
    BuildContext context,
    Show show,
    _EpItem item,
    bool multiSrc, {
    required bool compact,
  }) {
    final ep = item.ep;
    final path = episodePath(show, ep);
    final key = _epKeys.putIfAbsent(path, () => GlobalKey());
    final isMain = ep.kind == 'main';
    final numLabel = isMain
        ? (ep.num != null ? '${ep.num}' : '·')
        : (_kKindTag[ep.kind] ?? '·');
    final label = isMain && ep.num != null ? '第 ${ep.num} 集' : '';
    final srcPart = multiSrc && isMain && (ep.src?.isNotEmpty ?? false)
        ? ep.src!
        : '';
    final statusText = episodeStatusText(ep);
    final displayName = ep.name.isNotEmpty
        ? ep.name
        : p.windows.basename(ep.file.replaceAll('/', '\\'));
    final bgmTitle = (ep.bangumiTitle ?? '').trim();
    final hasBgmTitle = bgmTitle.isNotEmpty && bgmTitle != displayName.trim();
    final primaryName = hasBgmTitle ? bgmTitle : displayName;
    final statusLine = [
      label,
      if (hasBgmTitle) displayName,
      srcPart,
      statusText,
    ].where((x) => x.isNotEmpty).join(' · ');
    final extMatch = RegExp(
      r'\.([a-z0-9]+)$',
      caseSensitive: false,
    ).firstMatch(displayName);
    final ext = extMatch?.group(1)?.toUpperCase();
    final selected = _selectedEpPath == path;
    return _EpisodeRow(
      key: key,
      ep: ep,
      numLabel: numLabel,
      isMain: isMain,
      displayName: primaryName,
      statusLine: statusLine,
      ext: ext,
      selected: selected,
      compact: compact,
      onPlay: () => unawaited(_playPath(show, path)),
      onClassify: () => unawaited(_openEpisodeClassify(show, ep)),
    );
  }
}

Color _bgmPillColor(BuildContext context, Show show) {
  final archive = context.archive;
  switch (show.bgmStatus) {
    case 1:
      return const Color(0xFF86C8FF);
    case 2:
      return archive.ok;
    case 3:
      return archive.accent;
    case 4:
      return archive.warn;
    case 5:
      return archive.danger;
    default:
      return archive.accent;
  }
}

class _MoreMenu extends StatelessWidget {
  const _MoreMenu({
    required this.show,
    required this.tidyVisible,
    this.localOps = true,
    required this.onPush,
    required this.onSetBgm,
    required this.onOpenBangumi,
    required this.onRescan,
    required this.onOpenFolder,
    required this.onAiClassify,
    required this.onTidy,
    required this.onRemove,
  });

  final Show show;
  final bool tidyVisible;

  /// 手机端不挂载本地目录，隐藏依赖本地文件/磁盘的操作。
  final bool localOps;
  final VoidCallback onPush;
  final ValueChanged<int> onSetBgm;
  final VoidCallback? onOpenBangumi;
  final VoidCallback onRescan;
  final VoidCallback onOpenFolder;
  final VoidCallback onAiClassify;
  final VoidCallback? onTidy;
  final VoidCallback onRemove;

  static const List<int> _states = [3, 2, 1, 4, 5, 0];

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    PopupMenuItem<String> item(
      String value,
      IconData icon,
      String label, {
      Color? color,
    }) => PopupMenuItem<String>(
      value: value,
      height: 38,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 17, color: color ?? archive.textDim),
          const SizedBox(width: 10),
          Text(label, style: color == null ? null : TextStyle(color: color)),
        ],
      ),
    );

    return PopupMenuButton<String>(
      tooltip: '更多操作',
      onSelected: (value) {
        if (value == 'sync') {
          onPush();
        } else if (value.startsWith('bgm:')) {
          final type = int.tryParse(value.substring(4));
          if (type != null) onSetBgm(type);
        } else if (value == 'bgmLink') {
          onOpenBangumi?.call();
        } else if (value == 'rescan') {
          onRescan();
        } else if (value == 'folder') {
          onOpenFolder();
        } else if (value == 'aiClassify') {
          onAiClassify();
        } else if (value == 'tidy') {
          onTidy?.call();
        } else if (value == 'remove') {
          onRemove();
        }
      },
      itemBuilder: (context) => [
        item('sync', Symbols.cloud_upload_rounded, '同步到 Bangumi'),
        const PopupMenuDivider(height: 10),
        for (final t in _states)
          PopupMenuItem<String>(
            value: 'bgm:$t',
            height: 36,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  show.bgmStatus == t
                      ? Symbols.radio_button_checked_rounded
                      : Symbols.radio_button_unchecked_rounded,
                  size: 15,
                  color: show.bgmStatus == t
                      ? archive.accent
                      : archive.textFaint,
                ),
                const SizedBox(width: 10),
                Text(t == 0 ? '取消收藏' : 'Bangumi 状态：${kBgmStateLabels[t]}'),
              ],
            ),
          ),
        if (onOpenBangumi != null) ...[
          const PopupMenuDivider(height: 10),
          item('bgmLink', Symbols.open_in_new_rounded, '在 Bangumi 打开'),
        ],
        const PopupMenuDivider(height: 10),
        if (localOps) ...[
          item('rescan', Symbols.refresh_rounded, '重扫这一部'),
          item('folder', Symbols.folder_open_rounded, '打开文件夹'),
        ],
        item('aiClassify', Symbols.auto_awesome_rounded, 'AI 修正歧义分类…'),
        if (localOps && tidyVisible && onTidy != null)
          item('tidy', Symbols.drive_file_move_rounded, '按季整理'),
        if (localOps) ...[
          const PopupMenuDivider(height: 10),
          item(
            'remove',
            Symbols.delete_outline_rounded,
            '从文库移除…',
            color: archive.danger,
          ),
        ],
      ],
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: archive.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('更多', style: texts.labelLarge?.copyWith(color: archive.text)),
            const SizedBox(width: 4),
            Icon(Symbols.expand_more_rounded, size: 17, color: archive.textDim),
          ],
        ),
      ),
    );
  }
}

class _EpisodeRow extends StatefulWidget {
  const _EpisodeRow({
    super.key,
    required this.ep,
    required this.numLabel,
    required this.isMain,
    required this.displayName,
    required this.statusLine,
    required this.ext,
    required this.selected,
    required this.compact,
    required this.onPlay,
    required this.onClassify,
  });

  final Episode ep;
  final String numLabel;
  final bool isMain;
  final String displayName;
  final String statusLine;
  final String? ext;
  final bool selected;
  final bool compact;
  final VoidCallback onPlay;
  final VoidCallback onClassify;

  @override
  State<_EpisodeRow> createState() => _EpisodeRowState();
}

class _EpisodeRowState extends State<_EpisodeRow> {
  bool _hover = false;

  Color _verColor(BuildContext context, String ver) {
    final archive = context.archive;
    switch (ver.toUpperCase()) {
      case 'BD':
        return archive.accent;
      case 'WEB':
        return const Color(0xFF86C8FF);
      default:
        return ArchiveColors.textDim;
    }
  }

  Widget _numBadge(BuildContext context, Episode ep) {
    final archive = context.archive;
    final compact = widget.compact;
    return Container(
      width: compact ? 40 : 44,
      height: compact ? 32 : 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: widget.isMain
            ? Colors.white.withValues(alpha: 0.06)
            : archive.tint(0.10),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: archive.line),
      ),
      child: Text(
        widget.numLabel,
        style: archiveMonoStyle(
          size: widget.isMain ? (compact ? 12.5 : 13) : 11.5,
          weight: FontWeight.w600,
          color: widget.isMain ? archive.text : archive.accent,
        ),
      ),
    );
  }

  TextStyle _titleStyle(BuildContext context, Episode ep) {
    final archive = context.archive;
    final compact = widget.compact;
    return TextStyle(
      fontFamily: ArchiveFonts.sans,
      fontFamilyFallback: ArchiveFonts.sansFallback,
      fontSize: compact ? 14 : 13.5,
      fontWeight: compact ? FontWeight.w600 : FontWeight.w500,
      height: 1.3,
      color: ep.watched
          ? archive.text.withValues(alpha: 0.72)
          : archive.text,
    );
  }

  Widget _statusText(BuildContext context, Episode ep) {
    final archive = context.archive;
    return Text(
      widget.statusLine,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontFamily: ArchiveFonts.sans,
        fontFamilyFallback: ArchiveFonts.sansFallback,
        fontSize: 11.5,
        height: 1.3,
        color: ep.finished ? archive.ok : archive.textFaint,
      ),
    );
  }

  // 手机单列：标题行突出标题与播放按钮；状态、格式与分类入口放第二行，留出更多文字宽度。
  Widget _buildCompactBody(BuildContext context, Episode ep, String? ver) {
    final selected = widget.selected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            _numBadge(context, ep),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                widget.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _titleStyle(context, ep),
              ),
            ),
            const SizedBox(width: 6),
            ArchiveButton(
              label: '播放',
              icon: Symbols.play_arrow_rounded,
              dense: true,
              variant: selected
                  ? ArchiveButtonVariant.primary
                  : ArchiveButtonVariant.secondary,
              onPressed: widget.onPlay,
            ),
          ],
        ),
        const SizedBox(height: 3),
        Row(
          children: [
            Expanded(
              child: widget.statusLine.isEmpty
                  ? const SizedBox.shrink()
                  : _statusText(context, ep),
            ),
            if (ver != null && ver.isNotEmpty) ...[
              ArchivePill(ver, color: _verColor(context, ver)),
              const SizedBox(width: 5),
            ],
            if (widget.ext != null) ...[
              ArchivePill(widget.ext!, color: ArchiveColors.textDim),
              const SizedBox(width: 4),
            ],
            ArchiveIconButton(
              icon: Symbols.category_rounded,
              tooltip: '修改分类 / AI 重新判断',
              size: 32,
              iconSize: 16,
              onPressed: widget.onClassify,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildWideBody(BuildContext context, Episode ep, String? ver) {
    final selected = widget.selected;
    return Row(
      children: [
        _numBadge(context, ep),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _titleStyle(context, ep),
              ),
              if (widget.statusLine.isNotEmpty) ...[
                const SizedBox(height: 2),
                _statusText(context, ep),
              ],
            ],
          ),
        ),
        const SizedBox(width: 10),
        if (ver != null && ver.isNotEmpty) ...[
          ArchivePill(ver, color: _verColor(context, ver)),
          const SizedBox(width: 6),
        ],
        if (widget.ext != null) ...[
          ArchivePill(widget.ext!, color: ArchiveColors.textDim),
          const SizedBox(width: 8),
        ],
        ArchiveIconButton(
          icon: Symbols.category_rounded,
          tooltip: '修改分类 / AI 重新判断',
          size: 30,
          iconSize: 16,
          onPressed: widget.onClassify,
        ),
        const SizedBox(width: 4),
        ArchiveButton(
          label: '播放',
          icon: Symbols.play_arrow_rounded,
          dense: true,
          variant: selected
              ? ArchiveButtonVariant.primary
              : ArchiveButtonVariant.secondary,
          onPressed: widget.onPlay,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final ep = widget.ep;
    final selected = widget.selected;
    final ver = ep.ver;
    final compact = widget.compact;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPlay,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          margin: const EdgeInsets.only(bottom: 6),
          padding: compact
              ? const EdgeInsets.fromLTRB(10, 8, 8, 8)
              : const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: selected
                ? archive.tint(0.12)
                : (_hover
                      ? Colors.white.withValues(alpha: 0.055)
                      : Colors.white.withValues(alpha: 0.025)),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? archive.tint(0.6)
                  : (_hover ? archive.lineStrong : archive.line),
            ),
          ),
          child: compact
              ? _buildCompactBody(context, ep, ver)
              : _buildWideBody(context, ep, ver),
        ),
      ),
    );
  }
}

class _DetailLoading extends StatelessWidget {
  const _DetailLoading();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: SizedBox(
        width: 26,
        height: 26,
        child: CircularProgressIndicator(strokeWidth: 2.4),
      ),
    );
  }
}

class _DetailNotFound extends StatelessWidget {
  const _DetailNotFound();

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Symbols.search_off_rounded, size: 38, color: archive.textFaint),
          const SizedBox(height: 14),
          Text('找不到该条目', style: context.texts.headlineSmall),
          const SizedBox(height: 8),
          Text('它可能已被移除、重命名或重扫后换了条目。', style: context.texts.bodySmall),
          const SizedBox(height: 18),
          ArchiveButton(
            label: '返回列表',
            icon: Symbols.arrow_back_rounded,
            variant: ArchiveButtonVariant.primary,
            onPressed: () => context.go('/'),
          ),
        ],
      ),
    );
  }
}
