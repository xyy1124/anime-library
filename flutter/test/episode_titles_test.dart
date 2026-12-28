import 'package:anime_library/data/bangumi/episode_titles.dart';
import 'package:anime_library/data/library/pipeline.dart';
import 'package:anime_library/data/matching/episode_rules.dart';
import 'package:anime_library/data/models.dart';
import 'package:anime_library/data/network/bangumi_network.dart';
import 'package:anime_library/data/progress/progress.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_transport.dart';

Episode _ep(String file, {String kind = 'main', num? num}) => Episode(
  path: file,
  file: file,
  name: file,
  num: num,
  kind: kind,
);

Map<String, dynamic> _bgm(
  int type,
  num sort, {
  num? ep,
  String name = '',
  String nameCn = '',
}) => {
  'type': type,
  'sort': sort,
  'ep': ep,
  'name': name,
  'name_cn': nameCn,
};

void main() {
  test('applyBangumiEpisodeTitles：正片/多版本/OVA/OPED/PV 映射；其它类型按集号匹配', () {
    final show = Show(
      id: 's1',
      title: '测试番',
      dir: '',
      episodes: [
        _ep('EP01 BD.mkv', num: 1),
        _ep('EP01 WEB.mkv', num: 1),
        _ep('EP02.mkv', num: 2),
        _ep('EP03.mkv', num: 3),
        _ep('OVA 01.mkv', kind: 'ova', num: 1),
        _ep('NCOP01.mkv', kind: 'oped', num: 1),
        _ep('NCED_01.mkv', kind: 'oped', num: 1),
        _ep('PV01.mkv', kind: 'pv'),
        _ep('Menu01.mkv', kind: 'extra'),
      ],
    );
    applyBangumiEpisodeTitles(show, [
      _bgm(0, 1, ep: 1, name: 'Ep1 JP', nameCn: '第一话'),
      _bgm(0, 2, ep: 2, name: 'Ep2 JP', nameCn: '第二话'),
      _bgm(0, 3, ep: 3, name: '第3話'),
      _bgm(1, 1, ep: 0, nameCn: '特别篇 其一'),
      _bgm(2, 1, nameCn: 'OP1 无字幕'),
      _bgm(3, 1, nameCn: 'ED1 无字幕'),
      _bgm(4, 1, nameCn: '预告 PV1'),
      _bgm(6, 1, nameCn: '菜单'),
    ]);

    final titles = [
      for (final e in show.episodes) e.bangumiTitle,
    ];
    expect(titles, [
      '第一话',
      '第一话',
      '第二话',
      '第3話',
      '特别篇 其一',
      'OP1 无字幕',
      'ED1 无字幕',
      '预告 PV1',
      null,
    ]);

    // 取消映射 / 无数据时清理旧标题
    applyBangumiEpisodeTitles(show, const []);
    expect(show.episodes.every((e) => e.bangumiTitle == null), true);
  });

  test('applyBangumiEpisodeTitles：本篇优先 ep（sort 可能是跨季累计编号）', () {
    final show = Show(
      id: 's2',
      title: '小市民系列 第二季',
      dir: '',
      episodes: [
        _ep('01.mkv', num: 1),
        _ep('02.mkv', num: 2),
      ],
    );
    applyBangumiEpisodeTitles(show, [
      _bgm(0, 11, ep: 1, nameCn: '温暖的冬天（前篇）'),
      _bgm(0, 12, ep: 2, nameCn: '温暖的冬天（后篇）'),
    ]);
    expect(show.episodes.map((e) => e.bangumiTitle).toList(), [
      '温暖的冬天（前篇）',
      '温暖的冬天（后篇）',
    ]);
  });

  test('applyBangumiEpisodeTitles：本地集号整体平移（13-24 对齐 1-12）', () {
    final eps = <Episode>[
      for (var i = 13; i <= 24; i++) _ep('EP$i.mkv', num: i),
    ];
    final show = Show(id: 's3', title: '两季合集', dir: '', episodes: eps);
    applyBangumiEpisodeTitles(show, [
      for (var i = 1; i <= 12; i++) _bgm(0, i, ep: i, nameCn: '第$i话'),
    ]);
    expect(show.episodes.first.bangumiTitle, '第1话');
    expect(show.episodes.last.bangumiTitle, '第12话');
  });

  test('applyBangumiEpisodeTitles：共享条目的章节子目录按标题关键词切出对应剧集', () {
    final pool = <Map<String, dynamic>>[
      _bgm(0, 1, ep: 1, nameCn: '猫物语（白） 第1话'),
      _bgm(0, 2, ep: 2, nameCn: '猫物语（白） 第2话'),
      _bgm(0, 3, ep: 3, nameCn: '倾物语 第1话'),
      _bgm(0, 4, ep: 4, nameCn: '倾物语 第2话'),
      _bgm(0, 5, ep: 5, nameCn: '鬼物语 第1话'),
    ];
    final show = Show(
      id: 'series#D5',
      title: '物语系列 倾物语',
      dir: '',
      episodes: [
        _ep('Kabukimonogatari[01].mkv', num: 1),
        _ep('Kabukimonogatari[02].mkv', num: 2),
      ],
    )
      ..subdirSplit = true
      ..seriesTitle = '物语系列'
      ..subTitle = '倾物语';
    applyBangumiEpisodeTitles(show, pool);
    expect(show.episodes.map((e) => e.bangumiTitle).toList(), [
      '倾物语 第1话',
      '倾物语 第2话',
    ]);

    // 不相关子目录不会套用切片
    final other = Show(
      id: 'series#D1',
      title: '物语系列 化物语',
      dir: '',
      episodes: [
        _ep('Bakemonogatari[01].mkv', num: 1),
      ],
    )
      ..subdirSplit = true
      ..seriesTitle = '物语系列'
      ..subTitle = '化物语';
    applyBangumiEpisodeTitles(other, pool);
    expect(other.episodes.single.bangumiTitle, '猫物语（白） 第1话');
  });

  test('applyBangumiEpisodeTitles：纯 OVA 条目本篇为 type 0 时回退映射', () {
    final show = Show(
      id: 'ova',
      title: 'OVA 番',
      dir: '',
      episodes: [
        _ep('OVA01.mkv', kind: 'ova', num: 1),
        _ep('OVA02.mkv', kind: 'ova', num: 2),
      ],
    );
    applyBangumiEpisodeTitles(show, [
      _bgm(0, 1, ep: 1, nameCn: 'OVA 第一话'),
      _bgm(0, 2, ep: 2, nameCn: 'OVA 第二话'),
    ]);
    expect(show.episodes.map((e) => e.bangumiTitle).toList(), [
      'OVA 第一话',
      'OVA 第二话',
    ]);
  });

  test('fetchBangumiEpisodes：翻页、规范化标题并缓存成功结果；失败返回 null', () async {
    final tx = FakeTransport((req) async {
      if (req.url == 'https://www.gstatic.com/generate_204') {
        return jsonResponse(204, null);
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/1') {
        return jsonResponse(200, {'id': 1});
      }
      if (req.url.startsWith(
        'https://api.bgm.tv/v0/episodes?subject_id=700',
      )) {
        if (req.url.endsWith('offset=0')) {
          return jsonResponse(200, {
            'total': 201,
            'limit': 200,
            'offset': 0,
            'data': [
              for (var i = 1; i <= 200; i++)
                {
                  'type': 0,
                  'sort': i,
                  'ep': i,
                  'name': 'EP$i',
                  'name_cn': i == 1 ? '第一话' : '',
                },
            ],
          });
        }
        return jsonResponse(200, {
          'total': 201,
          'limit': 200,
          'offset': 200,
          'data': [
            {'type': 0, 'sort': 201, 'ep': 201, 'name': '第201話', 'name_cn': ''},
          ],
        });
      }
      if (req.url.startsWith(
        'https://api.bgm.tv/v0/episodes?subject_id=701',
      )) {
        return jsonResponse(404, {'error': 'not found'});
      }
      return networkError(req);
    });
    final net = BangumiNetwork(
      transport: tx,
      coversDir: '',
      proxy: 'http://p:1',
      token: 'tok',
      clock: FakeClock().call,
    );
    final cache = <String, List<Map<String, dynamic>>>{};
    final list = await fetchBangumiEpisodes(net, 700, cache: cache);
    expect(list, isNotNull);
    expect(list!.length, 201);
    expect(list.first, {'type': 0, 'sort': 1, 'ep': 1, 'name': '第一话'});
    expect(list[1], {'type': 0, 'sort': 2, 'ep': 2, 'name': 'EP2'});
    expect(list.last['name'], '第201話');
    final epReqs = tx.urls.where((u) => u.contains('/v0/episodes')).length;
    expect(epReqs, 2);

    // 命中缓存
    final again = await fetchBangumiEpisodes(net, '700', cache: cache);
    expect(again, same(list));
    expect(tx.urls.where((u) => u.contains('/v0/episodes')).length, 2);

    // 失败不写入缓存
    final badCache = <String, List<Map<String, dynamic>>>{};
    expect(await fetchBangumiEpisodes(net, 701, cache: badCache), isNull);
    expect(badCache.containsKey('701'), false);
  });

  test('extractNum 识别日文「第N話」，classifyEpisode 识别语音剧为 OVA/SP', () {
    expect(
      extractNum(
        '[DAY][女神のカフェテラス][第1話 「ファミリア」][BDrip][1080P][X264 FLAC].mkv',
      ),
      1,
    );
    expect(extractNum('第12話.mp4'), 12);
    expect(extractNum('第 5 集.mp4'), 5);
    expect(
      classifyEpisode(
        '[DAY][女神のカフェテラス][ボイスドラマ #1 幕澤桜花 喫茶店編][BDrip][1080P][X264 FLAC].mkv',
        r'Z:\正追\女神咖啡厅',
      ),
      'ova',
    );
    expect(
      classifyEpisode(
        '[DAY][女神のカフェテラス][第1話 「ファミリア」][BDrip][1080P][X264 FLAC].mkv',
        r'Z:\正追\女神咖啡厅',
      ),
      'main',
    );
    expect(classifyEpisode('Voice Drama 01.mkv', r'Z:\x'), 'ova');
  });

  test('日文「第N話」+ 语音剧混排：旧文库回填集号后标题按集号对齐，语音剧不乱套标题', () {
    const showDir = r'Z:\正追\女神咖啡厅';
    const folder = r'[DAY][女神のカフェテラス][BDrip][1080P][X264 FLAC]';
    Episode makeEp(String sub, String name) {
      final rel = '$folder\\$sub\\$name';
      return Episode(path: '$showDir\\$rel', file: rel, name: name, num: null);
    }

    final episodes = <Episode>[
      for (var i = 1; i <= 12; i++)
        makeEp(
          'S1\\Vol.${((i - 1) ~/ 3) + 1}',
          '[DAY][女神のカフェテラス][第$i話 「タイトル$i」][BDrip][1080P][X264 FLAC].mkv',
        ),
      for (var i = 1; i <= 10; i++)
        makeEp(
          'S1\\Vol.${((i - 1) ~/ 3) + 1}',
          '[DAY][女神のカフェテラス][ボイスドラマ #$i 役名 喫茶店編][BDrip][1080P][X264 FLAC].mkv',
        ),
    ];
    final ctx = ProgressContext(
      tracker: const {},
      durations: const {},
      history: const {},
      wlSet: const {},
      watchLaterDir: r'Z:\wl',
    );
    final lib = buildLibraryResponse(
      rawLib: LibraryData(
        shows: [
          Show(
            id: 'nouveau',
            title: '女神咖啡厅',
            dir: showDir,
            root: '正追',
            episodes: episodes,
          ),
        ],
      ),
      ctx: ctx,
      meta: {
        'nouveau': {
          'title': '女神咖啡厅',
          'bgmId': 398943,
          'episodes': [
            for (var i = 1; i <= 12; i++)
              {'type': 0, 'sort': i, 'ep': i, 'name': '标题$i'},
            {'type': 1, 'sort': 0, 'ep': 0, 'name': '放送直前特番'},
          ],
        },
      },
      collectionsMap: const {},
    );

    expect(lib.shows, hasLength(1));
    final show = lib.shows.single;
    final main = show.episodes.where((e) => e.kind == 'main').toList()
      ..sort((a, b) => (a.num ?? 0).compareTo(b.num ?? 0));
    expect(main.map((e) => e.num).toList(), [for (var i = 1; i <= 12; i++) i]);
    expect(
      main.map((e) => e.bangumiTitle).toList(),
      [for (var i = 1; i <= 12; i++) '标题$i'],
    );

    final ovas = show.episodes.where((e) => e.kind == 'ova').toList();
    expect(ovas, hasLength(10));
    // 10 个无集号语音剧不能按顺序套到仅有的 1 个 SP 标题上。
    expect(ovas.every((e) => e.bangumiTitle == null), isTrue);
    expect(show.primaryCount, 12);
    expect(show.extraCount, 10);
  });
}
