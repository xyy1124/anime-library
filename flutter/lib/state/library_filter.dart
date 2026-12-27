import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/format.dart';
import '../data/models.dart';
import '../data/text/collation.dart';

enum ShowSort { recent, dateDesc, dateAsc, title }

const Map<ShowSort, String> kSortLabels = {
  ShowSort.recent: '最近观看',
  ShowSort.dateDesc: '首播：新 → 旧',
  ShowSort.dateAsc: '首播：旧 → 新',
  ShowSort.title: '按名称',
};

const int kPageSize = 80;

class LibraryFilterState {
  const LibraryFilterState({
    this.query = '',
    this.tag = '全部',
    this.status = 'all',
    this.bgm = '',
    this.theme = '',
    this.year = '',
    this.quarter = '',
    this.month = '',
    this.sort = ShowSort.recent,
    this.themeExpanded = false,
    this.limit = kPageSize,
  });

  final String query;
  final String tag;
  final String status;
  final String bgm;
  final String theme;
  final String year;
  final String quarter;
  final String month;
  final ShowSort sort;
  final bool themeExpanded;
  final int limit;

  bool get hasExtraFilters =>
      bgm.isNotEmpty ||
      theme.isNotEmpty ||
      year.isNotEmpty ||
      quarter.isNotEmpty ||
      month.isNotEmpty;

  bool get isDefault =>
      query.trim().isEmpty &&
      tag == '全部' &&
      status == 'all' &&
      !hasExtraFilters;

  LibraryFilterState copyWith({
    String? query,
    String? tag,
    String? status,
    String? bgm,
    String? theme,
    String? year,
    String? quarter,
    String? month,
    ShowSort? sort,
    bool? themeExpanded,
    int? limit,
  }) => LibraryFilterState(
    query: query ?? this.query,
    tag: tag ?? this.tag,
    status: status ?? this.status,
    bgm: bgm ?? this.bgm,
    theme: theme ?? this.theme,
    year: year ?? this.year,
    quarter: quarter ?? this.quarter,
    month: month ?? this.month,
    sort: sort ?? this.sort,
    themeExpanded: themeExpanded ?? this.themeExpanded,
    limit: limit ?? this.limit,
  );
}

final libraryFilterProvider =
    NotifierProvider<LibraryFilterNotifier, LibraryFilterState>(
      LibraryFilterNotifier.new,
    );

class LibraryFilterNotifier extends Notifier<LibraryFilterState> {
  @override
  LibraryFilterState build() => const LibraryFilterState();

  void setQuery(String raw) {
    state = state.copyWith(query: raw, limit: kPageSize);
  }

  void setTag(String value) =>
      state = state.copyWith(tag: value, limit: kPageSize);

  void setStatus(String value) =>
      state = state.copyWith(status: value, limit: kPageSize);

  void setBgm(String value) =>
      state = state.copyWith(bgm: value, limit: kPageSize);

  void setTheme(String value) =>
      state = state.copyWith(theme: value, limit: kPageSize);

  void setYear(String value) => state = state.copyWith(
    year: value,
    quarter: '',
    month: '',
    limit: kPageSize,
  );

  void setQuarter(String value) =>
      state = state.copyWith(quarter: value, month: '', limit: kPageSize);

  void setMonth(String value) =>
      state = state.copyWith(month: value, limit: kPageSize);

  void setSort(ShowSort value) =>
      state = state.copyWith(sort: value, limit: kPageSize);

  void toggleThemeExpanded() =>
      state = state.copyWith(themeExpanded: !state.themeExpanded);

  void loadMore() => state = state.copyWith(limit: state.limit + kPageSize);

  void reset() => state = const LibraryFilterState();
}

String _title(Show s) {
  final d = s.displayTitle;
  return (d != null && d.isNotEmpty) ? d : s.title;
}

String? _yearOf(Show s) {
  final d = s.airDate;
  if (d == null || d.length < 4) return null;
  return d.substring(0, 4);
}

String? _monthOf(Show s) {
  final d = s.airDate;
  if (d == null || d.length < 7) return null;
  return d.substring(5, 7);
}

String _bgmKey(Show s) {
  final st = s.bgmStatus;
  if (st == null || st == 0) return '';
  return '$st';
}

/// 只按 id 去重；同标题/同目录的不同版本是合法条目（旧版 `uniqueShows`）。
List<Show> uniqueShows(Iterable<Show> shows) {
  final seen = <String>{};
  final out = <Show>[];
  for (final s in shows) {
    final id = s.id;
    if (id.isNotEmpty) {
      if (seen.contains(id)) continue;
      seen.add(id);
    }
    out.add(s);
  }
  return out;
}

/// 旧版 `visibleShows`：分类 / 关键词 / 题材 / 年份 / 季度 / 月份 / 追番状态 / 观看状态。
bool isShowVisible(Show s, LibraryFilterState f) {
  if (f.tag != '全部' && s.tag != f.tag) return false;
  final q = f.query.trim().toLowerCase();
  if (q.isNotEmpty) {
    final hay = [
      s.displayTitle ?? '',
      s.title,
      s.folderTitle ?? '',
      s.bgmTitle ?? '',
    ].where((x) => x.isNotEmpty).join(' ').toLowerCase();
    if (!hay.contains(q)) return false;
  }
  if (f.theme.isNotEmpty && !s.tags.contains(f.theme)) return false;
  if (f.year == 'old') {
    final y = _yearOf(s);
    if (y == null || int.parse(y) > 2023) return false;
  } else if (f.year.isNotEmpty) {
    if (_yearOf(s) != f.year) return false;
  }
  if (f.quarter.isNotEmpty && s.quarter != f.quarter) return false;
  if (f.month.isNotEmpty && _monthOf(s) != f.month) return false;
  if (f.bgm.isNotEmpty && _bgmKey(s) != f.bgm) return false;
  final pc = s.primaryCount;
  switch (f.status) {
    case 'watching':
      return s.watchedCount > 0 && pc != null && s.finishedCount < pc;
    case 'unwatched':
      return s.watchedCount == 0;
    case 'done':
      return pc != null && pc > 0 && s.finishedCount == pc;
    case 'nogm':
      return s.bgmId == null || s.bgmId == 0 || needsMatchConfirm(s);
    default:
      return true;
  }
}

/// 旧版 `sortShows`（稳定排序，与 JS 一致）。
List<Show> sortShows(Iterable<Show> shows, ShowSort sort) {
  final arr = List<Show>.of(shows);
  switch (sort) {
    case ShowSort.recent:
      break;
    case ShowSort.dateDesc:
      stableSort(arr, (a, b) {
        final da = (a.airDate ?? '').isEmpty ? '0000' : a.airDate!;
        final db = (b.airDate ?? '').isEmpty ? '0000' : b.airDate!;
        return db.compareTo(da);
      });
    case ShowSort.dateAsc:
      stableSort(arr, (a, b) {
        final da = (a.airDate ?? '').isEmpty ? '9999' : a.airDate!;
        final db = (b.airDate ?? '').isEmpty ? '9999' : b.airDate!;
        return da.compareTo(db);
      });
    case ShowSort.title:
      stableSort(
        arr,
        (a, b) => ZhNumericCollator.compare(_title(a), _title(b)),
      );
  }
  return arr;
}

/// 当前筛选 + 排序后的完整结果（未截断到 [LibraryFilterState.limit]）。
List<Show> filteredShows(List<Show> shows, LibraryFilterState f) =>
    uniqueShows(sortShows(shows.where((s) => isShowVisible(s, f)), f.sort));

/// 首页「接着看」：最近在追且未看完的前 12 部。
List<Show> continueShows(List<Show> shows) => uniqueShows(
  shows.where((x) {
    final pc = x.primaryCount;
    return x.current != null &&
        x.watchedCount > 0 &&
        pc != null &&
        x.finishedCount < pc;
  }),
).take(12).toList();

List<String> tagOptions(List<Show> shows) {
  final tags = <String>{};
  for (final s in shows) {
    if (s.tag.isNotEmpty) tags.add(s.tag);
  }
  return ['全部', ...tags];
}

const List<({String value, String label})> kStatusOptions = [
  (value: 'all', label: '不限'),
  (value: 'watching', label: '在看的'),
  (value: 'unwatched', label: '没看过的'),
  (value: 'done', label: '看完的'),
  (value: 'nogm', label: '未匹配'),
];

Map<int, int> bgmCounts(List<Show> shows) {
  final counts = <int, int>{};
  for (final s in shows) {
    final st = s.bgmStatus;
    if (st != null && st != 0) counts[st] = (counts[st] ?? 0) + 1;
  }
  return counts;
}

class ThemeChip {
  const ThemeChip(this.label, this.count);

  final String label;
  final int count;
}

const Set<String> _skipThemes = {'TV', '日本', '动画', '连载', 'WEB', 'OVA'};
final RegExp _fourDigitYear = RegExp(r'^\d{4}$');
final RegExp _fourDigitYearCn = RegExp(r'^\d{4}年');

({List<ThemeChip> base, List<ThemeChip> all}) themeChips(List<Show> shows) {
  final freq = <String, int>{};
  for (final s in shows) {
    for (final raw in s.tags) {
      final t = '$raw';
      freq[t] = (freq[t] ?? 0) + 1;
    }
  }
  bool skip(String t) =>
      _skipThemes.contains(t) ||
      _fourDigitYear.hasMatch(t) ||
      _fourDigitYearCn.hasMatch(t);
  final entries = freq.entries.where((e) => !skip(e.key)).toList();
  final base = entries
      .where((e) => e.value >= 5 && e.key.length <= 10)
      .map((e) => ThemeChip(e.key, e.value))
      .toList();
  final all = entries
      .where((e) => e.value >= 2 && e.key.length <= 12)
      .map((e) => ThemeChip(e.key, e.value))
      .toList();
  stableSort(base, (a, b) => b.count.compareTo(a.count));
  stableSort(all, (a, b) => b.count.compareTo(a.count));
  return (base: base, all: all);
}

class FilterChipOption {
  const FilterChipOption(this.value, this.label, this.count);

  final String value;
  final String label;
  final int count;
}

List<FilterChipOption> quarterChips(List<Show> shows, String year) {
  final counts = <String, int>{};
  final labels = <String, String>{};
  for (final s in shows) {
    if (s.quarter.isNotEmpty) {
      counts[s.quarter] = (counts[s.quarter] ?? 0) + 1;
      if (s.quarterLabel.isNotEmpty) labels[s.quarter] = s.quarterLabel;
    }
  }
  var items = counts.entries.toList();
  if (year == 'old') {
    items = items
        .where((e) => int.parse(e.key.substring(0, 4)) <= 2023)
        .toList();
  } else if (year.isNotEmpty) {
    items = items.where((e) => e.key.startsWith(year)).toList();
  }
  stableSort(items, (a, b) => b.key.compareTo(a.key));
  return [
    for (final e in items)
      FilterChipOption(e.key, labels[e.key] ?? e.key, e.value),
  ];
}

List<FilterChipOption> yearChips(List<Show> shows) {
  final counts = <String, int>{};
  for (final s in shows) {
    final y = _yearOf(s);
    if (y != null) counts[y] = (counts[y] ?? 0) + 1;
  }
  final items = counts.entries.toList();
  stableSort(items, (a, b) => b.key.compareTo(a.key));
  return [for (final e in items) FilterChipOption(e.key, e.key, e.value)];
}

List<FilterChipOption> monthChips(
  List<Show> shows,
  String year,
  String quarter,
) {
  Iterable<Show> yearFiltered;
  if (year.isEmpty) {
    yearFiltered = shows;
  } else if (year == 'old') {
    yearFiltered = shows.where((s) {
      final y = _yearOf(s);
      return y != null && int.parse(y) <= 2023;
    });
  } else {
    yearFiltered = shows.where((s) => _yearOf(s) == year);
  }
  final base = quarter.isEmpty
      ? yearFiltered
      : yearFiltered.where((s) => s.quarter == quarter);
  final counts = <String, int>{};
  for (final s in base) {
    final m = _monthOf(s);
    if (m != null) counts[m] = (counts[m] ?? 0) + 1;
  }
  final items = counts.entries.toList();
  stableSort(items, (a, b) => a.key.compareTo(b.key));
  return [
    for (final e in items)
      FilterChipOption(e.key, '${int.parse(e.key)}月', e.value),
  ];
}

/// 已启用的「更多筛选」条件摘要（旧版 `updateActiveFilters`）。
String activeFilterSummary(List<Show> shows, LibraryFilterState f) {
  final bits = <String>[];
  if (f.bgm.isNotEmpty) {
    final label = kBgmLabel[f.bgm] ?? f.bgm;
    bits.add('追番：$label');
  }
  if (f.theme.isNotEmpty) bits.add('题材：${f.theme}');
  if (f.year == 'old') {
    bits.add('2023 及更早');
  } else if (f.year.isNotEmpty) {
    bits.add('${f.year} 年');
  }
  if (f.quarter.isNotEmpty) {
    var label = f.quarter;
    for (final s in shows) {
      if (s.quarter == f.quarter && s.quarterLabel.isNotEmpty) {
        label = s.quarterLabel;
        break;
      }
    }
    bits.add('季度：$label');
  }
  if (f.month.isNotEmpty) bits.add('${int.parse(f.month)} 月');
  return bits.isEmpty ? '' : '已选 ${bits.join(' · ')}';
}

const Map<String, String> kBgmLabel = {
  '1': '想看',
  '2': '看过',
  '3': '在看',
  '4': '搁置',
  '5': '抛弃',
};
