import 'dart:io';

import 'package:anime_library/data/matching/episode_rules.dart';
import 'package:anime_library/data/matching/title_match.dart';
import 'package:anime_library/data/library/pipeline.dart';
import 'package:anime_library/data/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool/parity_check.dart' show compareJson;
import 'helpers/oracle_runner.dart';

Show showFromJson(Map<String, dynamic> j) {
  final s = Show.fromJson(j);
  if (j['subTitle'] is String) {
    s.subTitle = j['subTitle'] as String;
    s.subTitlePresent = true;
  }
  if (j['seriesTitle'] is String) s.seriesTitle = j['seriesTitle'] as String;
  if (j['orderLabel'] is String) s.orderLabel = j['orderLabel'] as String;
  if (j['airDate'] is String) s.airDate = j['airDate'] as String;
  final eps = j['episodes'];
  if (eps is List) {
    for (var i = 0; i < eps.length && i < s.episodes.length; i++) {
      final e = eps[i];
      if (e is Map && e['kind'] is String) {
        s.episodes[i].kind = e['kind'] as String;
      }
    }
  }
  return s;
}

List<BgmSubjectRef> refsFromJson(Object? raw) => [
  for (final x in (raw as List))
    BgmSubjectRef.fromJson(Map<String, dynamic>.from(x as Map)),
];

Map<String, dynamic>? _refJson(BgmSubjectRef? x) => x == null
    ? null
    : {'id': x.id, 'name': x.name, 'name_cn': x.nameCn};

void main() {
  late Directory home;

  setUpAll(() {
    home = Directory.systemTemp.createTempSync('anime_parity_fn_');
  });

  tearDownAll(() {
    try {
      home.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('纯函数与旧版 Node 实现逐项一致', () {
    final calls = <Map<String, dynamic>>[];
    final checks = <({String label, Object? Function() run})>[];

    void add(
      String fn,
      List<Object?> args,
      Object? Function() run, [
      String? label,
    ]) {
      calls.add({'fn': fn, 'args': args});
      checks.add((label: label ?? '$fn(${args.map((a) => '$a').join(', ')})', run: run));
    }

    // ---- extractNum ----
    const epNames = [
      '[Sakurato] 番剧甲 - 01 [1080p][CHS].mkv',
      '[Nekomoe kissaten][Yuru Camp][01][1080p].mp4',
      'Title S02E05.mkv',
      'Title S2E12v2.mkv',
      'Season 2 - 12v2.mkv',
      'Show Season 3 Episode 12.mkv',
      '第12话.mkv',
      '第 5 集.mp4',
      '第3回 [x].mkv',
      'EP13.mkv',
      'EP.14 [x].mkv',
      '[12.5][v2].mkv',
      'Name - 4.5v2.mkv',
      'Show_2024_01.mkv',
      'Show - 1000.mkv',
      'Show - 2000.mkv',
      '[VCB-Studio] K-ON! [05][Hi10P].mkv',
      'OVA 01.mkv',
      'S1E1.mkv',
      '[Group][Title][1080P][12][CHS].mkv',
      '无集号.mkv',
      'Title - 0.mkv',
      'Title - 001 [1080].mkv',
      'Title [01v2].mkv',
      'Title [S04][08][WEB-DL].mkv',
      'Title - 07 [Baha][WEB-DL][1080p].mkv',
      '【动漫国字幕组】★10月新番[某番][01][1080P][简体].mp4',
      '某番 第12集.mp4',
    ];
    for (final name in epNames) {
      add('extractNum', [name], () => extractNum(name));
    }

    // ---- classifyEpisode ----
    const classifyPairs = [
      ['[Group] Show - 01.mkv', r'E:\anime\Show'],
      ['NCOP1.mkv', r'E:\x'],
      ['NCED.mkv', r'E:\x'],
      ['[Menu].mkv', r'E:\x'],
      ['menu01.mkv', r'E:\x'],
      ['PV1.mkv', r'E:\x'],
      ['Teaser 2.mp4', r'E:\x'],
      ['预告片.mp4', r'E:\x'],
      ['剧场版 某某.mkv', r'E:\x'],
      ['[Group] 某番 剧场版 [1080p].mkv', r'E:\x'],
      ['OVA 01.mkv', r'E:\x'],
      ['[Group] Show OVA.mkv', r'E:\x'],
      ['[Group] Show - 03.mkv', r'E:\x\特典'],
      ['01.mkv', r'E:\anime\[Group] Show [特典]'],
      ['[VCB-Studio] Title [01][Ma10p_1080p][x265_flac].mkv', r'E:\x'],
      ['SPs 01.mkv', r'E:\x'],
      ['specials.mkv', r'E:\x'],
      ['Title - 12 Special.mkv', r'E:\x'],
      ['abc-12345.mkv', r'E:\x'],
      ['ABC12345.MP4', r'E:\x'],
      ['Movie.mkv', r'E:\x'],
      ['Show Movie 01.mkv', r'E:\x'],
      ['Title [02][1080p].mkv', r'E:\anime\剧场版 某番'],
      ['Title [02][1080p].mkv', r'E:\anime\[Group] Show [OVA]'],
      ['credits.mkv', r'E:\x'],
      ['Creditless OP.mkv', r'E:\x'],
      ['[Group] Show 特别篇 01.mkv', r'E:\x'],
      ['[Group] Show 总集篇.mkv', r'E:\x'],
      ['[Group] Show Recap.mkv', r'E:\x'],
      ['[Group] Show - 05 [x265].mkv', r'E:\x'],
      ['[Group] Show 第2季 - 05.mkv', r'E:\x'],
      ['[Group][Show][01][BIG5][1080P].mkv', r'E:\x'],
      ['[Group] Show - S2 - 01.mkv', r'E:\x'],
      ['Trailer.mkv', r'E:\x'],
      ['CM1.mkv', r'E:\x'],
      ['[Group] Show - 08 END.mkv', r'E:\x'],
      ['Show OP1.mkv', r'E:\x'],
      ['Show ED2.mkv', r'E:\x'],
    ];
    for (final pair in classifyPairs) {
      add(
        'classifyEpisode',
        [pair[0], pair[1]],
        () => classifyEpisode(pair[0], pair[1]),
      );
    }

    // ---- detectVersion ----
    const versionPairs = [
      ['[Group] Show - 01 [BDRip 1080p].mkv', r'E:\x'],
      ['[Group] Show - 01 [1080p].mkv', r'E:\x\Movie [BD]'],
      ['Show [WEB-DL][1080p].mkv', r'E:\x'],
      ['Show_AMZN_WEB.mkv', r'E:\x'],
      ['Show CR WEB.mkv', r'E:\x'],
      ['Show HDTV.mkv', r'E:\x'],
      ['Show TVRip.mkv', r'E:\x'],
      ['Show Blu-ray.mkv', r'E:\x'],
      ['Show BDMV.mkv', r'E:\x'],
      ['Show - 01.mkv', r'E:\x'],
      ['Show [Baha][1080p].mkv', r'E:\x'],
    ];
    for (final pair in versionPairs) {
      add(
        'detectVersion',
        [pair[0], pair[1]],
        () => detectVersion(pair[0], pair[1]),
      );
    }

    // ---- sourceLabel ----
    const srcFiles = [
      '[Sakurato] Title - 01.mkv',
      '[Airota][K-ON!][S2][01][BD].mkv',
      r'E:\[Nekomoe kissaten] 第2季\[Nekomoe kissaten] Title - 01.mkv',
      '[ANi] Title - 01 [1080P].mkv',
      '[2024] Title.mkv',
      '[1080p] Title.mkv',
      'Title - 01.mkv',
      '[Group] Title 第10话.mkv',
      '[Group] 第3季 01.mkv',
      '[Group] Title [x2 承].mkv',
      '[Group] Title ×2 转.mkv',
      '[Group] Title 2nd Season - 01.mkv',
      '[Group] Title S2 - 01.mkv',
      '[Group] Title Season 2.mkv',
      '[Group] Title [12.5][S1].mkv',
      '[VCB-Studio] Title [S2] [01][Ma10p].mkv',
      '[VCB-Studio] Title [第二季] [01].mkv',
      '[VCB-Studio] 剧场版 Title [BD].mkv',
      r'E:\anime\[VCB-Studio] 某番\[VCB-Studio] 某番 - 01 [Ma10p_1080p].mkv',
      '[Group] Title 3rd Season 01.mkv',
      '[123] Title 2.mkv',
      '[A] Title.mkv',
      '[Group] Title [S12].mkv',
      '[Group] Title Season 02.mkv',
      '[Group] Title ×2.mkv',
      '[Group] Title x2 Ketsu.mkv',
    ];
    for (final f in srcFiles) {
      add('sourceLabel', [f], () {
        final l = sourceLabel(f);
        return l == null ? null : {'raw': l.raw, 'season': l.season};
      });
    }

    // ---- cleanTitle ----
    const dirNames = [
      '[VCB-Studio] 辉夜大小姐想让我告白 [01-12][BDRip 1080p]',
      '[Airota][K-ON!][BDrip_1080P][x264-Hi10P_FLAC]',
      '[Group] [1080p]',
      '【Group】Name（sub）1080p',
      'Title.2024.1080p.WEB-DL',
      'Title 01-12',
      '名侦探柯南 剧场版',
      '  leading and trailing  ',
      '[Group] Show [01-12][HEVC][10bit][CHS][CHT][MP4]',
      '某番 (TV) 1080p',
      '【动漫国字幕组】★10月新番[某番][1080P]',
      'ノンテロップ OP',
      '[Subs] Title [v2]',
    ];
    for (final d in dirNames) {
      add('cleanTitle', [d], () => cleanTitle(d));
    }

    // ---- 相似度工具 ----
    const strPairs = [
      ['こんにちは世界', 'こんにちは世界'],
      ['こんにちは世界', 'こんにちは世界！'],
      ['Fate/stay night', 'Fate stay night [Unlimited Blade Works]'],
      ['进击的巨人 最终季', '进击的巨人'],
      ['进击的巨人', '进击的巨人 最终季'],
      ['Spy x Family', 'SPY×FAMILY'],
      ['鬼灭之刃', '鬼滅の刃'],
      ['Steins;Gate', 'Steins Gate 0'],
      ['abc', 'xyz'],
      ['', 'abc'],
      ['a', 'b'],
      ['孤独摇滚！', '孤独摇滚'],
      ['辉夜大小姐想让我告白', '辉夜大小姐想让我告白～天才们的恋爱头脑战～'],
      [null, 'abc'],
    ];
    for (final pair in strPairs) {
      if (pair[0] != null) {
        add('levenshtein', pair, () => levenshtein(pair[0] as String, pair[1] as String));
        add('longestCommonSubstring', pair, () => longestCommonSubstring(pair[0] as String, pair[1] as String));
      }
      add('similarity', pair, () => similarity(pair[0], pair[1]));
    }

    // ---- buildQueries ----
    const queryTitles = [
      '某番 (TV+劇場版) 全12話',
      '鬼灭之刃 无限列车篇 (等更好的字幕)',
      '辉夜大小姐想让我告白～天才们的恋爱头脑战～ 第三季',
      'Re:从零开始的异世界生活 第二季 合集',
      '无职转生～到了异世界就拿出真本事～ 第2季 特典 CDx25 Scans',
      '短',
      'ABC',
      '【字幕组】某科学的超电磁炮T 未完待续',
      'SPY×FAMILY Season 2',
      'Title (2024) [BDRip]',
    ];
    for (final t in queryTitles) {
      add('buildQueries', [t], () => buildQueries(t));
    }

    // ---- seasonOf ----
    const seasonTitles = [
      '某番 第二季',
      '某番 第2部',
      '某番 第 12 季',
      '某番 Season 2',
      '某番 S2',
      '某番 s10',
      '某番 3',
      '某番 3rd Season',
      '某番 第0季',
      '某番 第十一季',
      '某番',
      '',
      '某番 第二部',
      '某番 Season 10',
    ];
    for (final t in seasonTitles) {
      add('seasonOf', [t], () => seasonOf(t));
    }

    // ---- normKeepBang / normPlain ----
    const normStrings = [
      'Ｆａｔｅ／ｓｔａｙ　ｎｉｇｈｔ',
      'ｶﾀｶﾅ テスト',
      'Fate/stay night [Unlimited Blade Works]',
      'ＳＰＹ×ＦＡＭＩＬＹ',
      '  空白  ',
      'K-ON!',
      '進撃の巨人',
      'Title：Sub title！',
      '',
    ];
    for (final s in normStrings) {
      add('normKeepBang', [s], () => normKeepBang(s));
      add('normPlain', [s], () => normPlain(s));
    }

    // ---- pickBest / moviePickBest ----
    final candidates = [
      {'id': 1, 'name': 'Yuru Camp', 'name_cn': '摇曳露营'},
      {'id': 2, 'name': 'Yuru Camp△ Season 2', 'name_cn': '摇曳露营△ 第二季'},
      {'id': 3, 'name': 'Yuru Camp△ Season 3', 'name_cn': '摇曳露营△ 第三季'},
      {'id': 4, 'name': 'Heya Camp△', 'name_cn': '房间露营△'},
      {'id': 5, 'name': 'Yuru Camp Movie', 'name_cn': '摇曳露营△ 剧场版'},
    ];
    final pickQueries = [
      '摇曳露营',
      '摇曳露营 第二季',
      '摇曳露营△ 第三季',
      '房间露营',
      '摇曳露营 剧场版',
      'Yuru Camp',
      '完全无关的标题',
    ];
    for (final q in pickQueries) {
      add('pickBest', [q, candidates], () {
        final r = pickBest(q, refsFromJson(candidates));
        return {'pick': _refJson(r.pick), 'score': r.score};
      });
    }

    final movieCandidates = [
      {'id': 11, 'name': 'Meitantei Conan: Halloween no Hanayome', 'name_cn': '名侦探柯南 万圣节的新娘'},
      {'id': 12, 'name': 'Lupin III vs. Detective Conan', 'name_cn': '鲁邦三世VS名侦探柯南'},
      {'id': 13, 'name': 'Detective Conan Movie 25', 'name_cn': '名侦探柯南 剧场版 万圣节的新娘'},
      {'id': 14, 'name': 'Kaguya-sama wa Kokurasetai', 'name_cn': '辉夜大小姐想让我告白'},
      {'id': 15, 'name': 'Kaguya-sama Movie', 'name_cn': '辉夜大小姐想让我告白 -初吻不会结束- 剧场版'},
      {'id': 16, 'name': 'Gekijouban Yuru Camp', 'name_cn': '电影 摇曳露营△'},
    ];
    final movieQueries = [
      '万圣节的新娘',
      '名侦探柯南 万圣节的新娘',
      '鲁邦三世VS名侦探柯南',
      '辉夜大小姐想让我告白',
      '初吻不会结束',
      '摇曳露营 剧场版',
      '不存在的电影',
    ];
    for (final q in movieQueries) {
      add('moviePickBest', [q, movieCandidates], () {
        final r = moviePickBest(q, refsFromJson(movieCandidates));
        return r == null ? null : {'x': _refJson(r.x), 'score': r.score};
      });
    }

    // ---- releaseTitleCandidates / fileSearchTitle / quarterForShow ----
    final shows = <Map<String, dynamic>>[
      {
        'id': 's1',
        'title': '名侦探柯南 万圣节的新娘',
        'seriesTitle': '名侦探柯南 万圣节的新娘',
        'subTitle': '[4K_SDR][DBD-Raws][名侦探柯南][剧场版][25][万圣节的新娘][2160P][BDRemux][简体外挂][TrueHD][MKV]',
        'episodes': [
          {
            'name': '[4K_SDR][DBD-Raws][名侦探柯南][剧场版][25][万圣节的新娘][2160P][BDRemux][简体外挂][TrueHD][MKV].mkv',
            'file': '[4K_SDR][DBD-Raws][名侦探柯南][剧场版][25][万圣节的新娘][2160P][BDRemux][简体外挂][TrueHD][MKV].mkv',
            'kind': 'main',
          },
        ],
      },
      {
        'id': 's2',
        'title': 'Yuru Camp',
        'seriesTitle': 'Yuru Camp',
        'subTitle': '',
        'episodes': [
          {
            'name': '[Nekomoe kissaten][Yuru Camp][01][1080p][CHS].mp4',
            'file': '第一季/[Nekomoe kissaten][Yuru Camp][01][1080p][CHS].mp4',
            'kind': 'main',
          },
          {
            'name': '[Nekomoe kissaten][Yuru Camp][02][1080p][CHS].mp4',
            'file': '第一季/[Nekomoe kissaten][Yuru Camp][02][1080p][CHS].mp4',
            'kind': 'main',
          },
          {
            'name': '[VCB-Studio][Yuru Camp][NCOP][1080p].mkv',
            'file': '特典/[VCB-Studio][Yuru Camp][NCOP][1080p].mkv',
            'kind': 'oped',
          },
        ],
      },
      {
        'id': 's3',
        'title': '某番',
        'seriesTitle': '某番',
        'subTitle': null,
        'episodes': [
          {
            'name': '[Sakurato] 某番 - 01 [WebRip 1080p HEVC-10bit AAC].mkv',
            'file': '[Sakurato] 某番 - 01 [WebRip 1080p HEVC-10bit AAC].mkv',
            'kind': 'main',
          },
          {
            'name': '[Sakurato] 某番 - 02 [WebRip 1080p HEVC-10bit AAC].mkv',
            'file': '第二季/[Sakurato] 某番 - 02 [WebRip 1080p HEVC-10bit AAC].mkv',
            'kind': 'main',
          },
        ],
      },
      {
        'id': 's4',
        'title': '无标题',
        'episodes': [
          {'name': 'Title 01.mkv', 'file': 'Title 01.mkv', 'kind': 'main'},
          {'name': 'Title 02.mkv', 'file': 'Title 02.mkv', 'kind': 'main'},
        ],
      },
    ];
    for (final s in shows) {
      add('releaseTitleCandidates', [s], () => releaseTitleCandidates(showFromJson(s)));
      add('fileSearchTitle', [s], () => fileSearchTitleOf(showFromJson(s)));
    }

    final quarterShows = [
      {'id': 'q1', 'title': '某番', 'dir': r'Z:\完结\某番', 'root': '完结', 'airDate': '2025-04-06'},
      {'id': 'q2', 'title': '某番', 'dir': r'Z:\完结\26年四月\某番', 'root': '完结', 'airDate': ''},
      {'id': 'q3', 'title': '某番', 'dir': r'Z:\26 年 7 月\某番', 'root': '正追'},
      {'id': 'q4', 'title': '某番 24年十月', 'dir': r'Z:\完结\某番', 'root': '完结'},
      {'id': 'q5', 'title': '某番', 'dir': r'Z:\完结\2024年1月新番\某番', 'root': '完结'},
      {'id': 'q6', 'title': '某番', 'dir': r'Z:\完结\23年春季\某番', 'root': '完结'},
      {'id': 'q7', 'title': '某番', 'dir': r'Z:\完结\某番', 'root': '完结', 'airDate': '2025-13-01'},
      {'id': 'q8', 'title': '某番', 'dir': r'Z:\完结\2024年十二月\某番', 'root': '完结'},
      {'id': 'q9', 'title': '某番', 'dir': r'Z:\完结\某番', 'root': '26年七月'},
      {'id': 'q10', 'title': '某番', 'dir': r'Z:\完结\某番', 'root': '完结', 'airDate': '2025-12-31'},
      {'id': 'q11', 'title': '某番', 'dir': r'Z:\完结\19年十月\某番', 'root': '完结'},
    ];
    for (final s in quarterShows) {
      add('quarterForShow', [s], () {
        final q = quarterForShow(showFromJson(s));
        return {'quarter': q.quarter, 'quarterLabel': q.quarterLabel};
      });
    }

    final results = oracleEval(home.path, calls);
    expect(results.length, calls.length);
    final diffs = <String>[];
    for (var i = 0; i < calls.length; i++) {
      final r = results[i];
      if (r is Map && r.containsKey('error')) {
        diffs.add('${checks[i].label}: oracle error ${r['error']}');
        continue;
      }
      final expected = (r as Map)['value'];
      Object? actual;
      try {
        actual = checks[i].run();
      } catch (e) {
        diffs.add('${checks[i].label}: dart threw $e');
        continue;
      }
      final d = <String>[];
      final cnt = compareJson(actual, expected, '\$', d);
      if (cnt > 0) {
        diffs.add('${checks[i].label}: ${d.join('; ')}');
      }
    }
    expect(diffs, isEmpty, reason: diffs.take(40).join('\n'));
    // ignore: avoid_print
    print('parity functions: ${calls.length} calls OK');
  });
}
