import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/format.dart';
import '../../core/ui_prefs.dart';
import '../../data/models.dart';
import '../../data/player/danmaku_prefetch.dart';
import '../../state/backend_providers.dart';
import '../../state/batch_provider.dart';
import '../../state/embedded_player_provider.dart';
import '../../state/library_filter.dart';
import '../../state/library_providers.dart';
import '../../state/media_source_provider.dart';
import '../../state/player_providers.dart';
import '../../state/scan_controller.dart';
import '../../state/search_focus.dart';
import '../../state/toast_provider.dart';
import '../../state/ui_prefs_provider.dart';
import '../../theme/accents.dart';
import '../../theme/archive_theme.dart';
import '../widgets/archive_chip.dart';
import '../widgets/archive_controls.dart';
import '../widgets/archive_dialog.dart';
import '../widgets/ai_match_dialog.dart';
import '../widgets/archive_seal.dart';
import '../widgets/scan_dialog.dart';
import '../widgets/show_card.dart';
import '../widgets/shortcuts_dialog.dart';

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  final ScrollController _scroll = ScrollController();
  late final TextEditingController _search;
  final FocusNode _searchFocus = FocusNode();
  SearchFocusRequest? _focusRequest;
  final Set<String> _danmakuWarmKeys = {};
  bool _moreFiltersOpen = false;

  @override
  void initState() {
    super.initState();
    _search = TextEditingController(
      text: ref.read(libraryFilterProvider).query,
    );
    _focusRequest = ref.read(searchFocusRequestProvider);
    _focusRequest!.addListener(_onFocusRequested);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _consumeFocusRequest();
    });
  }

  @override
  void dispose() {
    _focusRequest?.removeListener(_onFocusRequested);
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onFocusRequested() {
    if (!mounted) return;
    _consumeFocusRequest();
  }

  void _consumeFocusRequest() {
    final request = _focusRequest;
    if (request == null || !request.consume()) return;
    _searchFocus.requestFocus();
    final text = _search.text;
    if (text.isNotEmpty) {
      _search.selection = TextSelection(
        baseOffset: 0,
        extentOffset: text.length,
      );
    }
  }

  void _openShow(Show show) {
    context.push('/show/${Uri.encodeComponent(show.id)}');
  }

  /// 首页加载后只预热「接着看」第一部当前集的弹幕，命中缓存时几乎零成本；
  /// 用户点播放时在途请求会被玩家复用，避免重复下载。
  void _scheduleDanmakuWarmup(List<Show> continueList) {
    if (continueList.isEmpty) return;
    final prefs = ref.read(uiPrefsProvider);
    if (prefs.playerMode != PlayerMode.embedded || !prefs.danmakuEnabled) {
      return;
    }
    final show = continueList.first;
    final ep = danmakuTarget(show);
    if (ep == null) return;
    final title = danmakuShowTitle(show).trim();
    if (title.isEmpty) return;
    final epTitle = danmakuEpisodeTitle(ep);
    final key = '${show.id}|${ep.num}|$epTitle';
    if (_danmakuWarmKeys.contains(key)) return;
    final settings = ref.read(settingsServiceProvider).load();
    if (!settings.danmakuPrefetch) return;
    _danmakuWarmKeys.add(key);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref
            .read(danmakuServiceProvider)
            .prefetch(
              showTitle: title,
              episodeNumber: ep.num,
              episodeName: epTitle,
              bgmId: show.bgmId,
            ),
      );
    });
  }

  void _playShow(Show show) {
    final cur = show.current;
    if (cur == null) return;
    final episodes = ref.read(libraryDataProvider).value?.shows ?? [show];
    unawaited(playEpisodeFile(ref, episodePath(show, cur), episodes));
  }

  void _cycleTheme() {
    final prefs = ref.read(uiPrefsProvider);
    final current = accentById(prefs.themeId);
    final idx = kAccentThemes.indexWhere((a) => a.id == current.id);
    final next = kAccentThemes[(idx + 1) % kAccentThemes.length];
    ref.read(uiPrefsProvider.notifier).setTheme(next.id);
    ref.read(toastProvider.notifier).show('配色：${next.label}');
  }

  @override
  Widget build(BuildContext context) {
    final filter = ref.watch(libraryFilterProvider);
    final filterNotifier = ref.read(libraryFilterProvider.notifier);
    final async = ref.watch(libraryDataProvider);
    final scan = ref.watch(scanControllerProvider);
    final batch = ref.watch(batchProvider);
    final prefs = ref.watch(uiPrefsProvider);
    final archive = context.archive;
    final mobile = ref.watch(mobileUiProvider);

    final data = async.value;
    final loading = async.isLoading && data == null;
    final loadError = async.hasError && data == null ? async.error : null;
    final shows = data?.shows ?? const <Show>[];
    final unique = uniqueShows(shows);
    final sorted = filteredShows(shows, filter);
    final visible = sorted.take(filter.limit).toList();
    final continueList = continueShows(shows);
    _scheduleDanmakuWarmup(continueList);
    final moreOpen = _moreFiltersOpen || filter.hasExtraFilters;
    final themeInfo = themeChips(unique);

    // 搜索框内容与状态保持同步（例如点击「清除筛选」时）。
    if (_search.text != filter.query) {
      final next = filter.query;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_search.text != next) {
          _search.value = TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: next.length),
          );
        }
      });
    }

    return Stack(
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final narrow = constraints.maxWidth < 700;
            final phone =
                mobile && MediaQuery.sizeOf(context).shortestSide < 600;
            final side = narrow
                ? (phone ? 14.0 : 20.0)
                : (constraints.maxWidth > 1512
                      ? (constraints.maxWidth - 1440) / 2
                      : 36.0);
            return CustomScrollView(
              controller: _scroll,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(side, 22, side, 0),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _Header(
                          data: data,
                          scan: scan,
                          prefs: prefs,
                          narrow: narrow,
                          searchController: _search,
                          searchFocus: _searchFocus,
                          onSearchChanged: filterNotifier.setQuery,
                          onClearSearch: () {
                            _search.clear();
                            filterNotifier.setQuery('');
                          },
                          onCycleTheme: _cycleTheme,
                          onOpenShortcuts: () => showShortcutsHelp(context),
                          onOpenScanDialog: () => ScanDialog.show(context),
                        ),
                        if (scan.scanning) ...[
                          const SizedBox(height: 14),
                          _ScanStrip(scan: scan),
                        ],
                        if (data != null && data.missingRoots.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          _MissingRootsBanner(roots: data.missingRoots),
                        ],
                        if (continueList.isNotEmpty) ...[
                          const SizedBox(height: 26),
                          ArchiveSectionHeading(
                            index: '01',
                            title: '接着看',
                            trailing: Text(
                              '${continueList.length} 部在追',
                              style: context.texts.bodySmall,
                            ),
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            height: 116,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              clipBehavior: Clip.none,
                              itemCount: continueList.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 14),
                              itemBuilder: (context, i) {
                                final s = continueList[i];
                                return ContinueCard(
                                  key: ValueKey('continue-${s.id}'),
                                  show: s,
                                  batchMode: batch.mode,
                                  selected: batch.selected.contains(s.id),
                                  onOpen: () => _openShow(s),
                                  onToggleSelect: () => ref
                                      .read(batchProvider.notifier)
                                      .toggleSelect(s.id),
                                  onPlay: () => _playShow(s),
                                );
                              },
                            ),
                          ),
                        ],
                        const SizedBox(height: 28),
                        ArchiveSectionHeading(
                          index: '02',
                          title: '全部收藏',
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (filter.isDefault)
                                Text(
                                  '共 ${unique.length} 部',
                                  style: context.texts.bodySmall,
                                )
                              else
                                Text(
                                  '筛选出 ${sorted.length} / ${unique.length} 部',
                                  style: context.texts.bodySmall?.copyWith(
                                    color: archive.accent,
                                  ),
                                ),
                              const SizedBox(width: 10),
                              PopupMenuButton<ShowSort>(
                                tooltip: '排序方式',
                                initialValue: filter.sort,
                                onSelected: filterNotifier.setSort,
                                itemBuilder: (context) => [
                                  for (final entry in kSortLabels.entries)
                                    PopupMenuItem(
                                      value: entry.key,
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            filter.sort == entry.key
                                                ? Symbols
                                                      .radio_button_checked_rounded
                                                : Symbols
                                                      .radio_button_unchecked_rounded,
                                            size: 16,
                                            color: filter.sort == entry.key
                                                ? archive.accent
                                                : archive.textFaint,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(entry.value),
                                        ],
                                      ),
                                    ),
                                ],
                                child: Container(
                                  height: 32,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.04),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: archive.line),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Symbols.swap_vert_rounded,
                                        size: 15,
                                        color: archive.textDim,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        kSortLabels[filter.sort]!,
                                        style: context.texts.bodySmall
                                            ?.copyWith(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                              color: archive.text,
                                            ),
                                      ),
                                      const SizedBox(width: 4),
                                      Icon(
                                        Symbols.expand_more_rounded,
                                        size: 15,
                                        color: archive.textDim,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        _FiltersPanel(
                          shows: unique,
                          filter: filter,
                          notifier: filterNotifier,
                          themeInfo: themeInfo,
                          moreOpen: moreOpen,
                          onToggleMore: () =>
                              setState(() => _moreFiltersOpen = !moreOpen),
                        ),
                      ],
                    ),
                  ),
                ),
                ..._buildBody(
                  context: context,
                  side: side,
                  loading: loading,
                  error: loadError,
                  data: data,
                  unique: unique,
                  sorted: sorted,
                  visible: visible,
                  filter: filter,
                  scan: scan,
                  batch: batch,
                  onRetry: () =>
                      ref.read(libraryDataProvider.notifier).refresh(),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(side, 22, side, 60),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      children: [
                        if (!loading &&
                            loadError == null &&
                            sorted.length > visible.length) ...[
                          ArchiveButton(
                            label:
                                '显示更多（还剩 ${sorted.length - visible.length} 部）',
                            icon: Symbols.expand_more_rounded,
                            onPressed: () => ref
                                .read(libraryFilterProvider.notifier)
                                .loadMore(),
                          ),
                          const SizedBox(height: 26),
                        ],
                        Text(
                          '进度来自 mpv 的观看记录 · 点击任意一集将用你的 mpv-lazy 打开（自动续播）',
                          textAlign: TextAlign.center,
                          style: context.texts.bodySmall?.copyWith(
                            color: archive.textFaint,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
        if (batch.mode || batch.busy)
          Positioned(
            left: 24,
            right: 24,
            bottom: 20,
            child: Center(child: _BatchBar(batch: batch)),
          ),
      ],
    );
  }

  List<Widget> _buildBody({
    required BuildContext context,
    required double side,
    required bool loading,
    required Object? error,
    required LibraryData? data,
    required List<Show> unique,
    required List<Show> sorted,
    required List<Show> visible,
    required LibraryFilterState filter,
    required ScanViewState scan,
    required BatchState batch,
    required VoidCallback onRetry,
  }) {
    // 手机/平板封面卡略窄一些，同样宽度能排更多列；桌面端保持原来的 192。
    final minTileWidth = ref.read(mobileUiProvider) ? 150.0 : 192.0;
    if (loading) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, 22, side, 0),
          sliver: SliverLayoutBuilder(
            builder: (context, constraints) => SliverGrid(
              gridDelegate: _gridDelegate(
                constraints.crossAxisExtent,
                minTileWidth,
              ),
              delegate: SliverChildBuilderDelegate(
                (_, _) => const ShowCardSkeleton(),
                childCount: 12,
              ),
            ),
          ),
        ),
      ];
    }
    if (error != null) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, 22, side, 0),
          sliver: SliverToBoxAdapter(
            child: ArchiveCard(
              padding: const EdgeInsets.all(28),
              child: Column(
                children: [
                  Icon(
                    Symbols.error_outline_rounded,
                    size: 34,
                    color: context.archive.danger,
                  ),
                  const SizedBox(height: 12),
                  Text('读取文库失败', style: context.texts.titleLarge),
                  const SizedBox(height: 8),
                  Text(
                    '$error',
                    textAlign: TextAlign.center,
                    style: context.texts.bodySmall?.copyWith(height: 1.6),
                  ),
                  const SizedBox(height: 16),
                  ArchiveButton(
                    label: '重试',
                    icon: Symbols.refresh_rounded,
                    onPressed: onRetry,
                  ),
                ],
              ),
            ),
          ),
        ),
      ];
    }
    if (unique.isEmpty) {
      final neverScanned =
          data == null || data.empty || (data.stats?.shows ?? 0) == 0;
      if (neverScanned && scan.scanning) {
        return [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(side, 22, side, 0),
            sliver: SliverLayoutBuilder(
              builder: (context, constraints) => SliverGrid(
                gridDelegate: _gridDelegate(
                  constraints.crossAxisExtent,
                  minTileWidth,
                ),
                delegate: SliverChildBuilderDelegate(
                  (_, _) => const ShowCardSkeleton(),
                  childCount: 8,
                ),
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(side, 18, side, 0),
            sliver: SliverToBoxAdapter(
              child: Center(
                child: Text(
                  '正在扫描本地目录…（115 网盘首次扫描较慢，完成后自动刷新）',
                  style: context.texts.bodyMedium?.copyWith(
                    color: context.archive.textDim,
                  ),
                ),
              ),
            ),
          ),
        ];
      }
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, 20, side, 0),
          sliver: SliverToBoxAdapter(
            child: neverScanned
                ? _EmptyLibraryCard(scanning: scan.scanning)
                : _NoMatchCard(
                    onClear: () =>
                        ref.read(libraryFilterProvider.notifier).reset(),
                  ),
          ),
        ),
      ];
    }
    if (sorted.isEmpty) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, 20, side, 0),
          sliver: SliverToBoxAdapter(
            child: _NoMatchCard(
              onClear: () => ref.read(libraryFilterProvider.notifier).reset(),
            ),
          ),
        ),
      ];
    }
    return [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(side, 18, side, 0),
        sliver: SliverLayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.crossAxisExtent;
            final n = ((width + 18) / (minTileWidth + 18)).floor().clamp(2, 9);
            final tileWidth = (width - 18 * (n - 1)) / n;
            final extent = tileWidth * 1.5 + 98;
            return SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: n,
                crossAxisSpacing: 18,
                mainAxisSpacing: 24,
                mainAxisExtent: extent,
              ),
              delegate: SliverChildBuilderDelegate((context, i) {
                final s = visible[i];
                return ShowCard(
                  key: ValueKey('card-${s.id}'),
                  show: s,
                  batchMode: batch.mode,
                  selected: batch.selected.contains(s.id),
                  onOpen: () => _openShow(s),
                  onToggleSelect: () =>
                      ref.read(batchProvider.notifier).toggleSelect(s.id),
                  onPlay: () => _playShow(s),
                  onRescan: () => unawaited(
                    requestScanWithToast(ref, {
                      'dirs': [s.dir],
                    }),
                  ),
                );
              }, childCount: visible.length),
            );
          },
        ),
      ),
    ];
  }

  SliverGridDelegate _gridDelegate(double width, double minTileWidth) {
    final n = ((width + 18) / (minTileWidth + 18)).floor().clamp(2, 9);
    final tileWidth = (width - 18 * (n - 1)) / n;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: n,
      crossAxisSpacing: 18,
      mainAxisSpacing: 24,
      mainAxisExtent: tileWidth * 1.5 + 98,
    );
  }
}

// ---------------------------------------------------------------------------
// 顶部栏
// ---------------------------------------------------------------------------

class _Header extends ConsumerWidget {
  const _Header({
    required this.data,
    required this.scan,
    required this.prefs,
    required this.narrow,
    required this.searchController,
    required this.searchFocus,
    required this.onSearchChanged,
    required this.onClearSearch,
    required this.onCycleTheme,
    required this.onOpenShortcuts,
    required this.onOpenScanDialog,
  });

  final LibraryData? data;
  final ScanViewState scan;
  final UiPrefs prefs;
  final bool narrow;
  final TextEditingController searchController;
  final FocusNode searchFocus;
  final ValueChanged<String> onSearchChanged;
  final VoidCallback onClearSearch;
  final VoidCallback onCycleTheme;
  final VoidCallback onOpenShortcuts;
  final VoidCallback onOpenScanDialog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final stats = data?.stats;
    final lastMode = prefs.lastScanMode ?? 'quick';
    final accent = accentById(prefs.themeId);
    final mobile = ref.watch(mobileUiProvider);
    final statsText = scan.scanning
        ? scan.progressLabel
        : '${stats?.shows ?? 0} 部 · ${stats?.episodes ?? 0} 集 · 在追 ${stats?.watching ?? 0}';
    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'MIDNIGHT ARCHIVE',
          style: archiveEyebrowStyle(color: archive.accent),
        ),
        const SizedBox(height: 6),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              '番剧库',
              style: narrow
                  ? context.texts.headlineMedium
                  : context.texts.displaySmall,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                statsText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: ArchiveFonts.sans,
                  fontFamilyFallback: ArchiveFonts.sansFallback,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: scan.scanning ? archive.accent : archive.textDim,
                ),
              ),
            ),
          ],
        ),
      ],
    );
    final chip = _BgmStatusChip(bangumi: data?.bangumi);
    final rescan = _RescanControls(
      scanning: scan.scanning,
      lastMode: lastMode,
      onOpenDialog: onOpenScanDialog,
    );
    final actionButtons = <Widget>[
      if (narrow && mobile) rescan,
      ArchiveIconButton(
        icon: Symbols.palette_rounded,
        tooltip: '切换配色（当前：${accent.label}）',
        onPressed: onCycleTheme,
      ),
      if (!narrow && !mobile)
        ArchiveIconButton(
          icon: Symbols.keyboard_rounded,
          tooltip: '快捷键 (?)',
          onPressed: onOpenShortcuts,
        ),
      const _AiMatchButton(),
      const _BatchToggleButton(),
      if (!(narrow && mobile)) rescan,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (narrow) ...[
          titleBlock,
          const SizedBox(height: 8),
          Align(alignment: Alignment.centerLeft, child: chip),
        ] else
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(child: titleBlock),
              const SizedBox(width: 16),
              chip,
            ],
          ),
        const SizedBox(height: 14),
        if (narrow) ...[
          _SearchBox(
            controller: searchController,
            focusNode: searchFocus,
            onChanged: onSearchChanged,
            onClear: onClearSearch,
            width: double.infinity,
          ),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.start,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: actionButtons,
          ),
        ] else
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              _SearchBox(
                controller: searchController,
                focusNode: searchFocus,
                onChanged: onSearchChanged,
                onClear: onClearSearch,
              ),
              ...actionButtons,
            ],
          ),
      ],
    );
  }
}

class _BgmStatusChip extends ConsumerStatefulWidget {
  const _BgmStatusChip({this.bangumi});

  final BangumiSummary? bangumi;

  @override
  ConsumerState<_BgmStatusChip> createState() => _BgmStatusChipState();
}

class _BgmStatusChipState extends ConsumerState<_BgmStatusChip> {
  bool _busy = false;

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() => _busy = true);
    final toast = ref.read(toastProvider.notifier);
    toast.show('正在同步 Bangumi 收藏…');
    try {
      final r = await ref.read(backendProvider).refreshBangumi();
      if (!mounted) return;
      if (r.body['ok'] == true) {
        toast.show('同步完成，共 ${r.body['total'] ?? 0} 条收藏');
        await ref.read(libraryDataProvider.notifier).refresh();
      } else {
        toast.show('同步失败：${r.body['error'] ?? '未知'}');
      }
    } catch (e) {
      if (mounted) toast.show('同步失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final b = widget.bangumi;
    final synced = b?.username != null && b!.username!.isNotEmpty;
    final label = synced
        ? 'Bangumi · ${b.username} · 收藏 ${b.count}'
        : 'Bangumi 未同步 · 点击同步';
    return Tooltip(
      message: synced ? '点击重新同步 Bangumi 收藏' : '点击同步 Bangumi 收藏（需配置令牌与网络）',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _refresh,
          child: Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(ArchiveRadii.pill),
              border: Border.all(
                color: synced
                    ? archive.ok.withValues(alpha: 0.35)
                    : archive.line,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_busy)
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 1.8),
                  )
                else
                  Icon(
                    Symbols.sync_rounded,
                    size: 14,
                    color: synced ? archive.ok : archive.textFaint,
                  ),
                const SizedBox(width: 7),
                Text(
                  label,
                  style: TextStyle(
                    fontFamily: ArchiveFonts.sans,
                    fontFamilyFallback: ArchiveFonts.sansFallback,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    height: 1.1,
                    color: synced ? archive.text : archive.textDim,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchBox extends StatelessWidget {
  const _SearchBox({
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.onClear,
    this.width = 248,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;
  final double width;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return SizedBox(
      width: width,
      height: 36,
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        onChanged: onChanged,
        textInputAction: TextInputAction.search,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(
          hintText: '搜索番剧…',
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 8,
          ),
          prefixIcon: const Padding(
            padding: EdgeInsets.only(left: 10, right: 6),
            child: Icon(Symbols.search_rounded, size: 16),
          ),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 0,
            minHeight: 0,
          ),
          suffixIcon: controller.text.isNotEmpty
              ? GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onClear,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6, right: 9),
                    child: Icon(
                      Symbols.close_rounded,
                      size: 15,
                      color: archive.textDim,
                    ),
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.only(left: 6, right: 8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: archive.line),
                    ),
                    child: Text(
                      '/',
                      style: TextStyle(
                        fontFamily: ArchiveFonts.mono,
                        fontFamilyFallback: ArchiveFonts.monoFallback,
                        fontSize: 10.5,
                        color: archive.textFaint,
                      ),
                    ),
                  ),
                ),
          suffixIconConstraints: const BoxConstraints(
            minWidth: 0,
            minHeight: 0,
          ),
        ),
      ),
    );
  }
}

class _AiMatchButton extends ConsumerWidget {
  const _AiMatchButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shows = ref.watch(libraryDataProvider).value?.shows ?? const <Show>[];
    final count = aiMatchTargets(shows).length;
    return Tooltip(
      message: 'AI 智能匹配：为未匹配的番剧生成 Bangumi 候选，确认后再应用',
      child: ArchiveButton(
        label: count > 0 ? 'AI 匹配 $count' : 'AI 匹配',
        icon: Symbols.auto_awesome_rounded,
        dense: true,
        variant: ArchiveButtonVariant.secondary,
        onPressed: () => unawaited(AiMatchDialog.open(context, shows: shows)),
      ),
    );
  }
}

class _BatchToggleButton extends ConsumerWidget {
  const _BatchToggleButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final batch = ref.watch(batchProvider);
    return ArchiveButton(
      label: batch.mode ? '选择中…' : '批量修改',
      icon: batch.mode ? Symbols.check_box_rounded : Symbols.checklist_rounded,
      dense: true,
      variant: batch.mode
          ? ArchiveButtonVariant.primary
          : ArchiveButtonVariant.secondary,
      onPressed: () => ref.read(batchProvider.notifier).toggleMode(),
    );
  }
}

class _RescanControls extends ConsumerWidget {
  const _RescanControls({
    required this.scanning,
    required this.lastMode,
    required this.onOpenDialog,
  });

  final bool scanning;
  final String lastMode;
  final VoidCallback onOpenDialog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ArchiveButton(
          label: scanning ? '扫描中…' : '重新扫描',
          icon: Symbols.radar_rounded,
          dense: true,
          variant: ArchiveButtonVariant.primary,
          onPressed: scanning
              ? null
              : () => unawaited(requestScanWithToast(ref, {'mode': lastMode})),
        ),
        const SizedBox(width: 4),
        PopupMenuButton<String>(
          tooltip: '扫描选项',
          onSelected: (value) {
            if (value == 'settings') {
              onOpenDialog();
            } else if (value == 'cleanup') {
              unawaited(_openMissingCleanupDialog(context, ref));
            } else {
              unawaited(requestScanWithToast(ref, {'mode': value}));
            }
          },
          itemBuilder: (context) => [
            for (final entry in kScanModeLabels.entries)
              PopupMenuItem(
                value: entry.key,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      entry.key == lastMode
                          ? Symbols.radio_button_checked_rounded
                          : Symbols.radio_button_unchecked_rounded,
                      size: 16,
                      color: entry.key == lastMode
                          ? archive.accent
                          : archive.textFaint,
                    ),
                    const SizedBox(width: 8),
                    Text(entry.value),
                  ],
                ),
              ),
            const PopupMenuDivider(),
            const PopupMenuItem(
              value: 'settings',
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Symbols.tune_rounded,
                    size: 16,
                    color: ArchiveColors.textDim,
                  ),
                  SizedBox(width: 8),
                  Text('扫描设置…'),
                ],
              ),
            ),
            const PopupMenuItem(
              value: 'cleanup',
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Symbols.delete_sweep_rounded,
                    size: 16,
                    color: ArchiveColors.textDim,
                  ),
                  SizedBox(width: 8),
                  Text('清理失效条目…'),
                ],
              ),
            ),
          ],
          child: Container(
            height: 32,
            width: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: archive.line),
            ),
            child: Icon(
              Symbols.expand_more_rounded,
              size: 18,
              color: archive.textDim,
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 清理失效条目
// ---------------------------------------------------------------------------

Future<void> _openMissingCleanupDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final ids = await showDialog<List<String>>(
    context: context,
    builder: (_) => const _MissingCleanupDialog(),
  );
  if (ids == null || ids.isEmpty || !context.mounted) return;
  final toast = ref.read(toastProvider.notifier);
  try {
    final r = ref.read(backendProvider).removeShows({'ids': ids});
    if (r.body['ok'] != true) {
      toast.show('清理失败：${r.body['error'] ?? '未知错误'}');
      return;
    }
    final removed = r.body['removed'];
    toast.show('已清理 ${removed is num ? removed : ids.length} 个失效条目');
    await ref.read(libraryDataProvider.notifier).forceRefresh();
  } catch (e) {
    toast.show('清理失败：$e');
  }
}

class _MissingCleanupDialog extends ConsumerStatefulWidget {
  const _MissingCleanupDialog();

  @override
  ConsumerState<_MissingCleanupDialog> createState() =>
      _MissingCleanupDialogState();
}

/// 文件夹是否可访问。Windows 会裁掉路径末尾的空格：真实名称以空格结尾的
/// 文件夹用 [Directory.exists] 会得到 false，但列目录能成功，所以再试一次列出。
Future<bool> _dirAccessible(String path) async {
  try {
    if (await Directory(path).exists()) return true;
  } on FileSystemException {
    // 继续尝试列目录。
  }
  try {
    await Directory(path).list(followLinks: false).isEmpty;
    return true;
  } on FileSystemException {
    return false;
  }
}

String _rootOfDir(String dir) {
  final root = p.rootPrefix(dir);
  return root.isEmpty ? dir : root;
}

class _MissingCleanupDialogState extends ConsumerState<_MissingCleanupDialog> {
  bool _checking = true;
  int _missingCards = 0;
  final Map<String, ({String label, int cards})> _entries = {};
  final List<String> _unavailableRoots = [];

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  Future<void> _check() async {
    final shows = ref.read(libraryDataProvider).value?.shows ?? const <Show>[];
    final dirs = <String>{
      for (final s in shows)
        if (s.dir.isNotEmpty) s.dir,
    };
    final roots = <String>{for (final d in dirs) _rootOfDir(d)};
    final rootOk = <String, bool>{};
    await Future.wait([
      for (final r in roots)
        _dirAccessible(r).then((ok) {
          rootOk[r] = ok;
        }),
    ]);
    // 存储位置整盘离线时不把其下的番剧算作失效，避免离线时被一键清空。
    final unavailableRoots = [
      for (final r in roots)
        if (rootOk[r] != true) r,
    ]..sort();
    final missing = <String>{};
    await Future.wait([
      for (final d in dirs)
        if (rootOk[_rootOfDir(d)] == true)
          _dirAccessible(d).then((ok) {
            if (!ok) missing.add(d);
          }),
    ]);
    if (!mounted) return;
    final entries = <String, ({String label, int cards})>{};
    var cards = 0;
    for (final s in shows) {
      if (!missing.contains(s.dir)) continue;
      cards++;
      final rawId = s.id.split('#').first;
      final label = (s.displayTitle?.isNotEmpty ?? false)
          ? s.displayTitle!
          : s.title;
      final prev = entries[rawId];
      entries[rawId] = (
        label: prev?.label ?? label,
        cards: (prev?.cards ?? 0) + 1,
      );
    }
    setState(() {
      _checking = false;
      _missingCards = cards;
      _unavailableRoots
        ..clear()
        ..addAll(unavailableRoots);
      _entries
        ..clear()
        ..addAll(entries);
    });
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final hasMissing = !_checking && _entries.isNotEmpty;
    return ArchiveDialog(
      title: '清理失效条目',
      eyebrow: 'Cleanup Missing',
      subtitle: '检查文库里的番剧文件夹是否仍然存在，可一键移除已不存在的条目',
      width: 580,
      maxHeight: 620,
      onClose: () => Navigator.of(context).pop(null),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          ArchiveButton(
            label: '取消',
            variant: ArchiveButtonVariant.ghost,
            onPressed: () => Navigator.of(context).pop(null),
          ),
          const SizedBox(width: 8),
          ArchiveButton(
            label: _checking
                ? '检查中…'
                : (_entries.isEmpty ? '移除' : '移除 ${_entries.length} 项'),
            icon: Symbols.delete_sweep_rounded,
            variant: ArchiveButtonVariant.danger,
            onPressed: hasMissing
                ? () => Navigator.of(context).pop(_entries.keys.toList())
                : null,
          ),
        ],
      ),
      child: _checking
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 22),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                  Text('正在检查各番剧的文件夹…', style: texts.bodyMedium),
                ],
              ),
            )
          : _entries.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                _unavailableRoots.isEmpty
                    ? '没有发现失效条目：所有番剧的文件夹都能访问。'
                    : '部分存储位置当前无法访问（${_unavailableRoots.join('、')}），其中的番剧未参与检查。\n请确认磁盘或网络位置已连接后重试。',
                style: texts.bodyMedium?.copyWith(
                  color: archive.textDim,
                  height: 1.6,
                ),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '检测到 $_missingCards 个番剧条目的文件夹已不存在（共 ${_entries.length} 个目录）。\n'
                  '移除只影响文库索引与匹配信息，不会删除任何磁盘文件，观看进度也会保留。'
                  '${_unavailableRoots.isEmpty ? '' : '\n注意：${_unavailableRoots.join('、')} 当前无法访问，其中的番剧未计入本次检查。'}',
                  style: texts.bodyMedium?.copyWith(height: 1.65),
                ),
                const SizedBox(height: 12),
                Container(
                  constraints: const BoxConstraints(maxHeight: 210),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: archive.line),
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    itemCount: _entries.length,
                    itemBuilder: (_, i) {
                      final e = _entries.values.elementAt(i);
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Symbols.folder_off_rounded,
                              size: 16,
                              color: archive.warn,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                e.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: texts.bodySmall?.copyWith(
                                  color: archive.text,
                                ),
                              ),
                            ),
                            if (e.cards > 1) ...[
                              const SizedBox(width: 8),
                              Text(
                                '${e.cards} 项',
                                style: archiveMonoStyle(
                                  size: 11,
                                  color: archive.textFaint,
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}

// ---------------------------------------------------------------------------
// 扫描状态条 / 缺失目录提示
// ---------------------------------------------------------------------------

class _ScanStrip extends StatelessWidget {
  const _ScanStrip({required this.scan});

  final ScanViewState scan;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final progress = scan.total > 0
        ? (scan.done / scan.total).clamp(0.0, 1.0)
        : 0.0;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 11, 16, 12),
      decoration: BoxDecoration(
        color: archive.tint(0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: archive.tint(0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Symbols.radar_rounded, size: 16, color: archive.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  scan.progressLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.titleSmall?.copyWith(fontSize: 12.5),
                ),
              ),
              Text(
                scan.total > 0 ? '${(progress * 100).round()}%' : '准备中…',
                style: archiveMonoStyle(size: 11.5, color: archive.accent),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ArchiveProgressBar(
            value: scan.total > 0 ? progress : 0.08,
            height: 4,
          ),
        ],
      ),
    );
  }
}

class _MissingRootsBanner extends StatelessWidget {
  const _MissingRootsBanner({required this.roots});

  final List<String> roots;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: archive.warn.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: archive.warn.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(Symbols.warning_amber_rounded, size: 18, color: archive.warn),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '有 ${roots.length} 个目录当前找不到：${roots.join('、')}。缓存仍保留，请检查盘符或挂载。',
              style: context.texts.bodySmall?.copyWith(
                color: archive.text,
                height: 1.45,
              ),
            ),
          ),
          const SizedBox(width: 10),
          ArchiveButton(
            label: '去设置',
            dense: true,
            variant: ArchiveButtonVariant.ghost,
            onPressed: () => context.go('/settings'),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 筛选面板
// ---------------------------------------------------------------------------

class _FiltersPanel extends StatelessWidget {
  const _FiltersPanel({
    required this.shows,
    required this.filter,
    required this.notifier,
    required this.themeInfo,
    required this.moreOpen,
    required this.onToggleMore,
  });

  final List<Show> shows;
  final LibraryFilterState filter;
  final LibraryFilterNotifier notifier;
  final ({List<ThemeChip> base, List<ThemeChip> all}) themeInfo;
  final bool moreOpen;
  final VoidCallback onToggleMore;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final tags = tagOptions(shows);
    final bgmCountsMap = bgmCounts(shows);
    final bgmTypes = [1, 2, 3, 4, 5];
    final quarters = quarterChips(shows, filter.year);
    final years = yearChips(shows);
    final months = monthChips(shows, filter.year, filter.quarter);
    const limit = 14;
    final shownThemes = filter.themeExpanded
        ? themeInfo.all
        : themeInfo.base.take(limit).toList();
    final themeMore = themeInfo.all.length > limit;
    final summary = activeFilterSummary(shows, filter);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _FilterRow(
          label: '分类',
          children: [
            for (final t in tags)
              ArchiveChip(
                label: t,
                selected: filter.tag == t,
                onTap: () => notifier.setTag(t),
              ),
          ],
        ),
        const SizedBox(height: 10),
        _FilterRow(
          label: '状态',
          children: [
            for (final opt in kStatusOptions)
              ArchiveChip(
                label: opt.label,
                selected: filter.status == opt.value,
                onTap: () => notifier.setStatus(opt.value),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            ArchiveChip(
              label: moreOpen ? '收起筛选' : '更多筛选',
              icon: moreOpen
                  ? Symbols.expand_less_rounded
                  : Symbols.tune_rounded,
              selected: moreOpen || filter.hasExtraFilters,
              onTap: onToggleMore,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: texts.bodySmall?.copyWith(color: archive.accent),
              ),
            ),
            if (!filter.isDefault)
              ArchiveButton(
                label: '清除筛选',
                dense: true,
                variant: ArchiveButtonVariant.ghost,
                onPressed: notifier.reset,
              ),
          ],
        ),
        if (moreOpen) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: archive.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _FilterRow(
                  label: '追番',
                  children: [
                    ArchiveChip(
                      label: '全部',
                      selected: filter.bgm.isEmpty,
                      onTap: () => notifier.setBgm(''),
                    ),
                    for (final t in bgmTypes)
                      if ((bgmCountsMap[t] ?? 0) > 0)
                        ArchiveChip(
                          label: kBgmStateLabels[t]!,
                          count: bgmCountsMap[t],
                          selected: filter.bgm == '$t',
                          onTap: () => notifier.setBgm('$t'),
                        ),
                  ],
                ),
                const SizedBox(height: 10),
                _FilterRow(
                  label: '题材',
                  children: [
                    ArchiveChip(
                      label: '全部',
                      selected: filter.theme.isEmpty,
                      onTap: () => notifier.setTheme(''),
                    ),
                    for (final t in shownThemes)
                      ArchiveChip(
                        label: t.label,
                        count: t.count,
                        selected: filter.theme == t.label,
                        onTap: () => notifier.setTheme(t.label),
                      ),
                    if (themeMore)
                      ArchiveChip(
                        label: filter.themeExpanded
                            ? '收起'
                            : '更多 +${themeInfo.all.length - limit}',
                        icon: filter.themeExpanded
                            ? Symbols.expand_less_rounded
                            : Symbols.expand_more_rounded,
                        onTap: notifier.toggleThemeExpanded,
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                _FilterRow(
                  label: '季度',
                  children: [
                    ArchiveChip(
                      label: '全部',
                      selected: filter.quarter.isEmpty,
                      onTap: () => notifier.setQuarter(''),
                    ),
                    for (final q in quarters)
                      ArchiveChip(
                        label: q.label,
                        count: q.count,
                        selected: filter.quarter == q.value,
                        onTap: () => notifier.setQuarter(q.value),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                _FilterRow(
                  label: '年份',
                  children: [
                    ArchiveChip(
                      label: '全部',
                      selected: filter.year.isEmpty,
                      onTap: () => notifier.setYear(''),
                    ),
                    for (final y in years)
                      ArchiveChip(
                        label: y.label,
                        count: y.count,
                        selected: filter.year == y.value,
                        onTap: () => notifier.setYear(y.value),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                _FilterRow(
                  label: '月份',
                  children: [
                    ArchiveChip(
                      label: '全部',
                      selected: filter.month.isEmpty,
                      onTap: () => notifier.setMonth(''),
                    ),
                    for (final m in months)
                      ArchiveChip(
                        label: m.label,
                        count: m.count,
                        selected: filter.month == m.value,
                        onTap: () => notifier.setMonth(m.value),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _FilterRow extends StatelessWidget {
  const _FilterRow({required this.label, required this.children});

  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 7, right: 12),
          child: SizedBox(
            width: 28,
            child: Text(
              label,
              style: TextStyle(
                fontFamily: ArchiveFonts.sans,
                fontFamilyFallback: ArchiveFonts.sansFallback,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: ArchiveColors.textFaint,
              ),
            ),
          ),
        ),
        Expanded(child: Wrap(spacing: 6, runSpacing: 6, children: children)),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 空态
// ---------------------------------------------------------------------------

class _EmptyLibraryCard extends ConsumerWidget {
  const _EmptyLibraryCard({required this.scanning});

  final bool scanning;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final texts = context.texts;
    final mobile = ref.watch(mobileUiProvider);
    return ArchiveCard(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 44),
      child: Column(
        children: [
          const ArchiveSeal(size: 56),
          const SizedBox(height: 18),
          Text('还没有番剧', style: texts.headlineMedium),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Text(
              mobile
                  ? '在「设置 → WebDAV 媒体源」填好局域网 WebDAV 地址后，点「重新扫描」，即可扫描远程番剧目录并自动匹配封面、剧集与观看进度。'
                  : '把你的动画文件夹加入「媒体目录」，再点「重新扫描」，封面、剧集与观看进度就会出现在这里。',
              textAlign: TextAlign.center,
              style: texts.bodyMedium?.copyWith(
                color: archive.textDim,
                height: 1.65,
              ),
            ),
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              ArchiveButton(
                label: mobile ? '去设置 WebDAV 媒体源' : '去设置媒体目录',
                icon: Symbols.folder_open_rounded,
                variant: ArchiveButtonVariant.primary,
                onPressed: () => context.go('/settings'),
              ),
              ArchiveButton(
                label: '扫描设置…',
                icon: Symbols.tune_rounded,
                onPressed: () => ScanDialog.show(context),
              ),
              ArchiveButton(
                label: scanning ? '扫描中…' : '重新扫描',
                icon: Symbols.radar_rounded,
                onPressed: scanning
                    ? null
                    : () => unawaited(
                        requestScanWithToast(ref, {'mode': 'quick'}),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _NoMatchCard extends StatelessWidget {
  const _NoMatchCard({required this.onClear});

  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    return ArchiveCard(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 46),
      child: Column(
        children: [
          Icon(Symbols.search_off_rounded, size: 34, color: archive.textFaint),
          const SizedBox(height: 12),
          Text('没有匹配的番剧', style: texts.titleLarge),
          const SizedBox(height: 6),
          Text('试试更换关键词，或清除当前的筛选条件。', style: texts.bodySmall),
          const SizedBox(height: 16),
          ArchiveButton(
            label: '清除筛选',
            icon: Symbols.restart_alt_rounded,
            onPressed: onClear,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 批量修改底栏
// ---------------------------------------------------------------------------

class _BatchBar extends ConsumerWidget {
  const _BatchBar({required this.batch});

  final BatchState batch;

  static const List<int> _types = [1, 2, 3, 4, 5, 0];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final notifier = ref.read(batchProvider.notifier);
    final canApply = batch.selected.isNotEmpty && !batch.busy;
    return Container(
      constraints: const BoxConstraints(maxWidth: 980),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF1B1722).withValues(alpha: 0.98),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: archive.tint(0.36)),
        boxShadow: const [
          BoxShadow(
            color: Color(0xB3000000),
            blurRadius: 34,
            offset: Offset(0, 14),
            spreadRadius: -8,
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Symbols.checklist_rounded, size: 18, color: archive.accent),
          const SizedBox(width: 8),
          Text(
            '已选 ${batch.selected.length} 部',
            style: context.texts.titleSmall,
          ),
          const SizedBox(width: 12),
          PopupMenuButton<int>(
            enabled: !batch.busy,
            tooltip: '选择目标状态',
            onSelected: notifier.setType,
            itemBuilder: (context) => [
              for (final t in _types)
                PopupMenuItem(
                  value: t,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        batch.type == t
                            ? Symbols.radio_button_checked_rounded
                            : Symbols.radio_button_unchecked_rounded,
                        size: 16,
                        color: batch.type == t
                            ? archive.accent
                            : archive.textFaint,
                      ),
                      const SizedBox(width: 8),
                      Text(batchStateLabel(t)),
                    ],
                  ),
                ),
            ],
            child: Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: archive.lineStrong),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '设为 ${batchStateLabel(batch.type)}',
                    style: context.texts.bodyMedium?.copyWith(fontSize: 13),
                  ),
                  const SizedBox(width: 5),
                  Icon(
                    Symbols.expand_more_rounded,
                    size: 16,
                    color: archive.textDim,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          ArchiveButton(
            label: batch.busy ? '修改中…' : '应用',
            icon: Symbols.check_rounded,
            dense: true,
            variant: ArchiveButtonVariant.primary,
            onPressed: canApply ? () => unawaited(notifier.apply()) : null,
          ),
          const SizedBox(width: 6),
          ArchiveButton(
            label: batch.busy ? '停止剩余' : '退出',
            dense: true,
            variant: ArchiveButtonVariant.ghost,
            onPressed: () => unawaited(notifier.onCancel()),
          ),
          if (batch.progressText.isNotEmpty) ...[
            const SizedBox(width: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 330),
              child: Text(
                batch.progressText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.texts.bodySmall?.copyWith(
                  color: archive.textDim,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
