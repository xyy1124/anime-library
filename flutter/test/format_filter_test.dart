import 'package:anime_library/core/format.dart';
import 'package:anime_library/data/models.dart';
import 'package:anime_library/state/library_filter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Show mkShow({
  required String id,
  required String title,
  String? displayTitle,
  String? folderTitle,
  String? bgmTitle,
  String tag = '新番',
  String cardSub = '',
  List<dynamic> tags = const [],
  String? airDate,
  String quarter = '',
  String quarterLabel = '',
  int? bgmStatus,
  int? bgmId,
  int? bgmEpStatus,
  double? rating,
  num? matchScore,
  bool needConfirm = false,
  int? primaryCount,
  int? extraCount,
  int watchedCount = 0,
  int finishedCount = 0,
  Episode? current,
  List<Episode> episodes = const [],
}) => Show(
    id: id,
    title: title,
    dir: 'Z:\\Anime\\$title',
    tag: tag,
    root: 'Z:\\Anime',
    epCount: episodes.length,
    watchedCount: watchedCount,
    finishedCount: finishedCount,
    current: current,
    episodes: episodes,
  )
  ..displayTitle = displayTitle
  ..folderTitle = folderTitle
  ..bgmTitle = bgmTitle
  ..cardSub = cardSub
  ..tags = tags
  ..airDate = airDate
  ..quarter = quarter
  ..quarterLabel = quarterLabel
  ..bgmStatus = bgmStatus
  ..bgmId = bgmId
  ..bgmEpStatus = bgmEpStatus
  ..rating = rating
  ..needConfirm = needConfirm
  ..matchScore = matchScore
  ..primaryCount = primaryCount
  ..extraCount = extraCount;

List<Show> sampleShows() => [
  mkShow(
    id: 'a',
    title: '葬送的芙莉莲',
    displayTitle: '葬送的芙莉莲',
    tag: '新番',
    airDate: '2023-10-01',
    quarter: '2023-Q4',
    quarterLabel: '2023 Q4',
    tags: const ['奇幻', '冒险', 'TV', '2023'],
    bgmStatus: 3,
    bgmId: 400602,
    primaryCount: 28,
    watchedCount: 28,
    finishedCount: 28,
  ),
  mkShow(
    id: 'b',
    title: '进击的巨人 最终季',
    displayTitle: '进击的巨人 最终季',
    bgmTitle: '進撃の巨人',
    tag: '旧番',
    airDate: '2021-04-05',
    quarter: '2021-Q2',
    quarterLabel: '2021 Q2',
    tags: const ['奇幻', '动作'],
    bgmStatus: 2,
    bgmId: 123,
    primaryCount: 16,
    watchedCount: 10,
    finishedCount: 9,
    current: Episode(
      file: 'EP10.mp4',
      name: '第10集',
      num: 10,
      percent: 40,
      start: 600,
      duration: 1440,
      watched: true,
    ),
  ),
  mkShow(
    id: 'c',
    title: '未知番剧',
    displayTitle: '未知番剧',
    folderTitle: 'Unknown Folder',
    tag: '旧番',
    airDate: '2019-07-02',
    quarter: '2019-Q3',
    tags: const ['日常', '奇幻'],
    bgmId: null,
    needConfirm: true,
    matchScore: 0.55,
    primaryCount: 12,
    watchedCount: 0,
    finishedCount: 0,
  ),
  mkShow(
    id: 'd',
    title: '新番示例',
    displayTitle: '新番示例',
    tag: '新番',
    airDate: '2025-01-10',
    quarter: '2025-Q1',
    quarterLabel: '2025 Q1',
    tags: const ['日常'],
    bgmStatus: 1,
    bgmId: 555,
    primaryCount: 12,
    watchedCount: 0,
    finishedCount: 0,
  ),
];

void main() {
  group('format.dart', () {
    test('fmtTime：分秒 / 时分秒 / 异常值', () {
      expect(fmtTime(null), '');
      expect(fmtTime(0), '0:00');
      expect(fmtTime(65), '1:05');
      expect(fmtTime(600), '10:00');
      expect(fmtTime(3661), '1:01:01');
      expect(fmtTime(1440.9), '24:00');
      expect(fmtTime(double.nan), '');
      expect(fmtTime(double.infinity), '');
    });

    test('episodeStatusText：已看完 / 百分比 / 仅已看', () {
      expect(episodeStatusText(Episode(finished: true)), '已看完 ✓');
      expect(
        episodeStatusText(
          Episode(start: 600, duration: 1440, percent: 41.6, watched: true),
        ),
        '看到 10:00 / 24:00 · 42%',
      );
      expect(
        episodeStatusText(Episode(start: 95, watched: true)),
        '看到 1:35',
      );
      expect(episodeStatusText(Episode()), '');
    });

    test('progressPercent / progressBadgeText', () {
      final inProgress = mkShow(
        id: 'p',
        title: 'P',
        primaryCount: 12,
        watchedCount: 9,
        finishedCount: 8,
        current: Episode(num: 9, percent: 41.6, watched: true),
      );
      expect(progressPercent(inProgress), closeTo(41.6, 0.001));
      expect(progressBadgeText(inProgress), '看到第 9 集 · 42%');
      final done = mkShow(
        id: 'd',
        title: 'D',
        primaryCount: 12,
        watchedCount: 12,
        finishedCount: 12,
      );
      expect(progressPercent(done), 100);
      expect(progressBadgeText(done), '已看完');
      final plain = mkShow(
        id: 'w',
        title: 'W',
        primaryCount: 12,
        watchedCount: 3,
        finishedCount: 2,
      );
      expect(progressBadgeText(plain), '已看 3 集');
      final none = mkShow(id: 'n', title: 'N', primaryCount: 12);
      expect(progressPercent(none), 0);
      expect(progressBadgeText(none), '');
    });

    test('continueSubText', () {
      final s = mkShow(
        id: 'x',
        title: 'X',
        current: Episode(
          file: 'EP09.mp4',
          name: 'EP09.mp4',
          num: 9,
          percent: 41.6,
          start: 600,
          watched: true,
        ),
      );
      expect(continueSubText(s), '看到第 9 集 · 42% · 10:00');
      final noNum = mkShow(
        id: 'y',
        title: 'Y',
        current: Episode(file: 'movie.mkv', name: '这是一个非常非常非常非常长的剧场版文件名.mkv', watched: true),
      );
      expect(continueSubText(noNum), '看到 这是一个非常非常非常非常长的剧场版文件名');
      expect(continueSubText(mkShow(id: 'z', title: 'Z')), '');
    });

    test('bgmBadgeText / batchStateLabel / scanModeLabel', () {
      expect(bgmBadgeText(mkShow(id: '1', title: 'a', bgmStatus: 3)), '在看');
      expect(bgmBadgeText(mkShow(id: '2', title: 'a', bgmStatus: 5)), '抛弃');
      expect(
        bgmBadgeText(mkShow(id: '3', title: 'a', needConfirm: true)),
        '名字待确认',
      );
      expect(bgmBadgeText(mkShow(id: '4', title: 'a')), '');
      expect(batchStateLabel(0), '取消收藏');
      expect(batchStateLabel(3), '在看');
      expect(batchStateLabel(99), '');
      expect(scanModeLabel('quick'), '快速检查');
      expect(scanModeLabel('smart'), '智能增量');
      expect(scanModeLabel('deep'), '深度重扫');
      expect(scanModeLabel('other'), '扫描');
    });

    test('scanSummaryToast：成功 / 部分完成', () {
      final summary = <String, dynamic>{
        'mode': 'quick',
        'checked': 10,
        'changed': 2,
        'added': 1,
        'removed': 0,
        'ms': 1500,
      };
      expect(
        scanSummaryToast(summary: summary, failed: false),
        '快速检查完成：10 部 · 未变化 7 · 新增 1 · 变化 2 · 移除 0 · 用时 1.5 秒',
      );
      expect(
        scanSummaryToast(summary: summary, failed: true),
        '快速检查部分完成：10 部 · 未变化 7 · 新增 1 · 变化 2 · 移除 0 · 用时 1.5 秒（部分目录读取失败，已保留旧数据）',
      );
    });

    test('isHiddenScanSubdir / formatBytes', () {
      expect(isHiddenScanSubdir('.hidden'), isTrue);
      expect(isHiddenScanSubdir(r'$RECYCLE.BIN'), isTrue);
      expect(isHiddenScanSubdir('Season 1'), isFalse);
      expect(formatBytes(512), '512 B');
      expect(formatBytes(2048), '2.0 KB');
      expect(formatBytes(3 * 1024 * 1024), '3.0 MB');
    });
  });

  group('library_filter.dart', () {
    late List<Show> shows;
    setUp(() => shows = sampleShows());

    test('uniqueShows 只按 id 去重', () {
      final dup = [...shows, mkShow(id: 'a', title: '同 id 副本'), mkShow(id: '', title: '空 id1'), mkShow(id: '', title: '空 id2')];
      final out = uniqueShows(dup);
      expect(out.length, 6);
      expect(out.first.title, '葬送的芙莉莲');
    });

    test('isShowVisible：分类 / 关键词 / 状态 / 更多筛选', () {
      const base = LibraryFilterState();
      expect(isShowVisible(shows[0], base), isTrue);
      // 分类
      expect(isShowVisible(shows[0], base.copyWith(tag: '新番')), isTrue);
      expect(isShowVisible(shows[1], base.copyWith(tag: '新番')), isFalse);
      // 关键词：displayTitle / title / folderTitle / bgmTitle（大小写不敏感）
      expect(isShowVisible(shows[1], base.copyWith(query: '巨人')), isTrue);
      expect(isShowVisible(shows[1], base.copyWith(query: '進撃')), isTrue);
      expect(isShowVisible(shows[2], base.copyWith(query: 'unknown')), isTrue);
      expect(isShowVisible(shows[0], base.copyWith(query: '  芙莉莲 ')), isTrue);
      expect(isShowVisible(shows[0], base.copyWith(query: '巨人')), isFalse);
      // 状态
      expect(isShowVisible(shows[0], base.copyWith(status: 'done')), isTrue);
      expect(isShowVisible(shows[1], base.copyWith(status: 'watching')), isTrue);
      expect(isShowVisible(shows[2], base.copyWith(status: 'unwatched')), isTrue);
      expect(isShowVisible(shows[0], base.copyWith(status: 'nogm')), isFalse);
      expect(isShowVisible(shows[2], base.copyWith(status: 'nogm')), isTrue);
      // 追番状态
      expect(isShowVisible(shows[0], base.copyWith(bgm: '3')), isTrue);
      expect(isShowVisible(shows[1], base.copyWith(bgm: '3')), isFalse);
      // 题材
      expect(isShowVisible(shows[2], base.copyWith(theme: '奇幻')), isTrue);
      expect(isShowVisible(shows[3], base.copyWith(theme: '奇幻')), isFalse);
      // 年份（含 old=2023 及更早）
      expect(isShowVisible(shows[0], base.copyWith(year: '2023')), isTrue);
      expect(isShowVisible(shows[1], base.copyWith(year: 'old')), isTrue);
      expect(isShowVisible(shows[0], base.copyWith(year: 'old')), isTrue);
      expect(isShowVisible(shows[3], base.copyWith(year: 'old')), isFalse);
      expect(isShowVisible(shows[2], base.copyWith(year: 'old')), isTrue);
      // 季度 / 月份
      expect(isShowVisible(shows[1], base.copyWith(quarter: '2021-Q2')), isTrue);
      expect(isShowVisible(shows[0], base.copyWith(quarter: '2021-Q2')), isFalse);
      expect(isShowVisible(shows[0], base.copyWith(year: '2023', month: '10')), isTrue);
      expect(isShowVisible(shows[1], base.copyWith(year: '2023', month: '10')), isFalse);
    });

    test('sortShows：首播新→旧 / 旧→新（缺失排最后）/ 名称数字序', () {
      final desc = sortShows(shows, ShowSort.dateDesc).map((s) => s.id).toList();
      expect(desc, ['d', 'a', 'b', 'c']);
      final asc = sortShows(shows, ShowSort.dateAsc).map((s) => s.id).toList();
      expect(asc, ['c', 'b', 'a', 'd']);
      final missing = [
        mkShow(id: 'none', title: '无日期'),
        mkShow(id: 'y2020', title: '有日期', airDate: '2020-01-01'),
      ];
      expect(
        sortShows(missing, ShowSort.dateDesc).map((s) => s.id).toList(),
        ['y2020', 'none'],
      );
      expect(
        sortShows(missing, ShowSort.dateAsc).map((s) => s.id).toList(),
        ['y2020', 'none'],
      );
      final nums = [
        mkShow(id: 'n10', title: '作品 10', displayTitle: '作品 10'),
        mkShow(id: 'n2', title: '作品 2', displayTitle: '作品 2'),
        mkShow(id: 'n1', title: '作品 1', displayTitle: '作品 1'),
      ];
      expect(
        sortShows(nums, ShowSort.title).map((s) => s.id).toList(),
        ['n1', 'n2', 'n10'],
      );
      // recent 保持输入顺序
      expect(
        sortShows(shows, ShowSort.recent).map((s) => s.id).toList(),
        ['a', 'b', 'c', 'd'],
      );
    });

    test('filteredShows / continueShows', () {
      final out = filteredShows(shows, const LibraryFilterState(tag: '新番'));
      expect(out.map((s) => s.id).toList(), ['a', 'd']);
      final none = filteredShows(shows, const LibraryFilterState(query: '不存在'));
      expect(none, isEmpty);
      final cont = continueShows([
        ...shows,
        mkShow(
          id: 'started',
          title: '刚开始',
          primaryCount: 12,
          watchedCount: 0,
          finishedCount: 0,
          current: Episode(num: 1),
        ),
        mkShow(
          id: 'done',
          title: '已完结',
          primaryCount: 12,
          watchedCount: 12,
          finishedCount: 12,
          current: Episode(num: 12, watched: true),
        ),
      ]);
      expect(cont.map((s) => s.id).toList(), ['b']);
      final many = [
        for (var i = 0; i < 15; i++)
          mkShow(
            id: 'c$i',
            title: 'c$i',
            primaryCount: 12,
            watchedCount: 1,
            finishedCount: 0,
            current: Episode(num: 1, watched: true),
          ),
      ];
      expect(continueShows(many).length, 12);
    });

    test('tagOptions / bgmCounts', () {
      expect(tagOptions(shows), ['全部', '新番', '旧番']);
      expect(tagOptions(const []), ['全部']);
      expect(bgmCounts(shows), {3: 1, 2: 1, 1: 1});
    });

    test('themeChips：排除基础标签与四位年份；base 需 >=5 且长度<=10，all 需 >=2 且长度<=12', () {
      final list = <Show>[];
      // '奇幻' 出现 5 次；'日常' 出现 2 次；'特别长的题材名称超过十个字' 出现 6 次但过长不进 base（也被 all 排除>12 字）
      for (var i = 0; i < 5; i++) {
        list.add(mkShow(id: 't$i', title: 't$i', tags: const ['奇幻', 'TV', '2023', '2023年', '日本']));
      }
      for (var i = 0; i < 2; i++) {
        list.add(mkShow(id: 'u$i', title: 'u$i', tags: const ['日常', '短']));
      }
      for (var i = 0; i < 6; i++) {
        list.add(mkShow(id: 'v$i', title: 'v$i', tags: const ['特别长的题材名称超过十个字']));
      }
      list.add(mkShow(id: 'w', title: 'w', tags: const ['短', '中等长度题材']));
      final info = themeChips(list);
      expect(info.base.map((c) => '${c.label}:${c.count}').toList(), ['奇幻:5']);
      expect(info.all.map((c) => '${c.label}:${c.count}').toList(), [
        '奇幻:5',
        '短:3',
        '日常:2',
      ]);
    });

    test('quarterChips / yearChips / monthChips', () {
      final q = quarterChips(shows, '');
      expect(q.map((c) => '${c.value}|${c.label}|${c.count}').toList(), [
        '2025-Q1|2025 Q1|1',
        '2023-Q4|2023 Q4|1',
        '2021-Q2|2021 Q2|1',
        '2019-Q3|2019-Q3|1',
      ]);
      expect(quarterChips(shows, '2023').map((c) => c.value).toList(), ['2023-Q4']);
      expect(
        quarterChips(shows, 'old').map((c) => c.value).toList(),
        ['2023-Q4', '2021-Q2', '2019-Q3'],
      );

      final years = yearChips(shows);
      expect(years.map((c) => '${c.value}:${c.count}').toList(), [
        '2025:1',
        '2023:1',
        '2021:1',
        '2019:1',
      ]);

      expect(monthChips(shows, '', '').map((c) => c.label).toList(), ['1月', '4月', '7月', '10月']);
      expect(monthChips(shows, '2023', '').map((c) => c.label).toList(), ['10月']);
      expect(monthChips(shows, '2023', '2023-Q4').map((c) => c.label).toList(), ['10月']);
      expect(monthChips(shows, '2023', '2023-Q1'), isEmpty);
      expect(monthChips(shows, 'old', '').map((c) => c.label).toList(), ['4月', '7月', '10月']);
    });

    test('activeFilterSummary', () {
      const base = LibraryFilterState();
      expect(activeFilterSummary(shows, base), '');
      expect(
        activeFilterSummary(shows, base.copyWith(bgm: '3')),
        '已选 追番：在看',
      );
      expect(
        activeFilterSummary(
          shows,
          base.copyWith(
            bgm: '2',
            theme: '奇幻',
            year: '2023',
            quarter: '2023-Q4',
            month: '10',
          ),
        ),
        '已选 追番：看过 · 题材：奇幻 · 2023 年 · 季度：2023 Q4 · 10 月',
      );
      expect(
        activeFilterSummary(shows, base.copyWith(year: 'old')),
        '已选 2023 及更早',
      );
    });

    test('LibraryFilterNotifier：重置 limit、年份清季度月份、reset', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(libraryFilterProvider.notifier);
      expect(container.read(libraryFilterProvider).isDefault, isTrue);

      notifier.loadMore();
      expect(container.read(libraryFilterProvider).limit, kPageSize * 2);
      notifier.setQuery('abc');
      expect(container.read(libraryFilterProvider).limit, kPageSize);

      notifier.setYear('2023');
      notifier.setQuarter('2023-Q4');
      notifier.setMonth('10');
      var st = container.read(libraryFilterProvider);
      expect(st.hasExtraFilters, isTrue);
      expect(st.isDefault, isFalse);
      notifier.setQuarter('2023-Q1');
      st = container.read(libraryFilterProvider);
      expect(st.month, '');
      notifier.setMonth('04');
      notifier.setYear('2024');
      st = container.read(libraryFilterProvider);
      expect(st.quarter, '');
      expect(st.month, '');
      notifier.setYear('2024');
      notifier.setQuarter('2024-Q1');

      notifier.toggleThemeExpanded();
      expect(container.read(libraryFilterProvider).themeExpanded, isTrue);
      notifier.setTheme('奇幻');
      notifier.setBgm('3');
      notifier.setStatus('watching');
      notifier.setSort(ShowSort.title);
      expect(container.read(libraryFilterProvider).sort, ShowSort.title);
      notifier.reset();
      expect(container.read(libraryFilterProvider).isDefault, isTrue);
      expect(container.read(libraryFilterProvider).sort, ShowSort.recent);
      expect(container.read(libraryFilterProvider).limit, kPageSize);
    });
  });

  test('needsMatchConfirm：分数达到自动匹配阈值后不再提示确认', () {
    expect(
      needsMatchConfirm(mkShow(id: 'a', title: 'A', needConfirm: true)),
      isTrue,
    );
    expect(
      needsMatchConfirm(
        mkShow(id: 'b', title: 'B', needConfirm: true, matchScore: 0.6),
      ),
      isTrue,
    );
    expect(
      needsMatchConfirm(
        mkShow(id: 'c', title: 'C', needConfirm: true, matchScore: 0.74),
      ),
      isTrue,
    );
    expect(
      needsMatchConfirm(
        mkShow(id: 'd', title: 'D', needConfirm: true, matchScore: 0.75),
      ),
      isFalse,
    );
    expect(
      needsMatchConfirm(
        mkShow(id: 'e', title: 'E', needConfirm: true, matchScore: 0.84),
      ),
      isFalse,
    );
    expect(
      needsMatchConfirm(
        mkShow(id: 'f', title: 'F', needConfirm: false, matchScore: 0.5),
      ),
      isFalse,
    );
    expect(
      bgmBadgeText(
        mkShow(id: 'g', title: 'G', needConfirm: true, matchScore: 0.84),
      ),
      '',
    );
    expect(
      bgmBadgeText(
        mkShow(id: 'h', title: 'H', needConfirm: true, matchScore: 0.5),
      ),
      '名字待确认',
    );
    // 「未匹配」筛选：历史高分 needConfirm 不算未匹配；低分仍算
    final historical = mkShow(
      id: 'i',
      title: 'I',
      bgmId: 123,
      needConfirm: true,
      matchScore: 0.84,
    );
    final low = mkShow(
      id: 'j',
      title: 'J',
      bgmId: 456,
      needConfirm: true,
      matchScore: 0.6,
    );
    expect(
      isShowVisible(historical, const LibraryFilterState(status: 'nogm')),
      isFalse,
    );
    expect(
      isShowVisible(low, const LibraryFilterState(status: 'nogm')),
      isTrue,
    );
  });
}
