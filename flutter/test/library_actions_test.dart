import 'dart:io';

import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/data/api/backend.dart';
import 'package:anime_library/data/json_store.dart';
import 'package:anime_library/data/network/http_transport.dart';
import 'package:anime_library/data/repository/library_repository.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_transport.dart';

class ActionsEnv {
  ActionsEnv({
    required this.home,
    required this.paths,
    required this.settings,
    required this.backend,
    required this.tx,
    required this.clock,
    required this.logs,
    required this.opened,
    required this.rescanned,
  });

  final String home;
  final AppPaths paths;
  final SettingsService settings;
  final Backend backend;
  final FakeTransport tx;
  final FakeClock clock;
  final List<String> logs;
  final List<String> opened;
  final List<String> rescanned;

  String data(String name) => w(home, 'data', name);
  String watchLater(String path) =>
      w(settings.load().watchLater, md5Upper(path));
}

ActionsEnv makeActionsEnv(
  Directory base,
  Future<HttpResponse> Function(HttpRequestSpec) handler, {
  String dir = 'home',
  String proxy = 'http://p:1',
  List<Map<String, dynamic>> Function(String home)? roots,
}) {
  final home = w(base.path, dir);
  Directory(w(home, 'data')).createSync(recursive: true);
  putJson(w(home, 'data', 'settings.json'), {
    'roots': roots == null ? <dynamic>[] : roots(home),
    'mpv': '',
    'proxy': proxy,
    'bangumiToken': 'tok',
    'autoSync': false,
  });
  final logs = <String>[];
  final opened = <String>[];
  final rescanned = <String>[];
  final tx = FakeTransport(handler);
  final clock = FakeClock();
  final paths = AppPaths(home);
  final settings = SettingsService(
    home,
    environment: const {
      'BANGUMI_TOKEN': '',
      'ANIME_LIBRARY_PORT': '',
      'ANIME_LIBRARY_HOME': '',
    },
  );
  final backend = Backend.create(
    paths: paths,
    settings: settings,
    transport: tx,
    environment: const {},
    log: logs.add,
    clock: clock.call,
    openFolderLauncher: opened.add,
  );
  return ActionsEnv(
    home: home,
    paths: paths,
    settings: settings,
    backend: backend,
    tx: tx,
    clock: clock,
    logs: logs,
    opened: opened,
    rescanned: rescanned,
  );
}

Future<HttpResponse> viaProxy(HttpRequestSpec req) async {
  if (req.url == 'https://www.gstatic.com/generate_204') {
    return jsonResponse(204, null);
  }
  if (req.url == 'https://api.bgm.tv/v0/subjects/1') {
    return textResponse(200, '{"id":1}');
  }
  return networkError(req);
}

Map<String, dynamic> epJson(String path, int num) {
  final file = path.split(RegExp(r'[\\/]')).last;
  return {
    'path': path,
    'file': file,
    'name': file,
    'num': num,
  };
}

void main() {
  late Directory base;

  setUp(() {
    base = Directory.systemTemp.createTempSync('anime_actions_test_');
  });

  tearDown(() {
    try {
      base.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('fixMatch：不改名/不移动只更新 meta；改名 + 移动分类并迁移进度、watch_later 与 library 路径', () async {
    const img = 'https://lain.bgm.tv/pic/200.jpg';
    Future<HttpResponse> handler(HttpRequestSpec req) async {
      if (req.url == 'https://api.bgm.tv/v0/subjects/200') {
        expect(req.headers['Authorization'], 'Bearer tok');
        return jsonResponse(200, {
          'id': 200,
          'name': 'NewName',
          'name_cn': '新名字: 副标题',
          'date': '2024-01-01',
          'rating': {'score': 8.5},
          'images': {'large': img},
        });
      }
      if (req.url.startsWith('https://api.bgm.tv/v0/episodes?subject_id=200')) {
        return jsonResponse(200, {
          'total': 2,
          'limit': 200,
          'offset': 0,
          'data': [
            {'type': 0, 'sort': 1, 'ep': 1, 'name': '第一话', 'name_cn': ''},
            {'type': 0, 'sort': 2, 'ep': 2, 'name': '第二话', 'name_cn': ''},
          ],
        });
      }
      if (req.url == img) return bytesResponse(200, const [], fill: 1200);
      return viaProxy(req);
    }

    final env = makeActionsEnv(
      base,
      handler,
      roots: (home) => [
        {'id': 'r1', 'name': '正追', 'path': w(home, 'media', '正追'), 'tag': ''},
        {'id': 'r2', 'name': '完结', 'path': w(home, 'media', '完结'), 'tag': ''},
      ],
    );
    final rootA = w(env.home, 'media', '正追');
    final rootB = w(env.home, 'media', '完结');
    Directory(rootB).createSync(recursive: true);
    final oldDir = w(rootA, '旧名字');
    Directory(oldDir).createSync(recursive: true);
    final ep1 = w(oldDir, '01.mkv');
    final ep2 = w(oldDir, '02.mkv');
    File(ep1).writeAsStringSync('ep1');
    File(ep2).writeAsStringSync('ep2');
    putJson(env.data('library.json'), {
      'shows': [
        {
          'id': 's1',
          'title': '旧名字',
          'dir': oldDir,
          'root': '正追',
          'tag': '',
          'episodes': [epJson(ep1, 1), epJson(ep2, 2)],
        },
      ],
    });
    // watch_later 记录（旧路径 md5）
    File(env.watchLater(ep1))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('wl1');

    // 1) 不勾选改名/移动
    final r1 = await env.backend.fixMatch({'showId': 's1', 'bgmId': 200});
    expect(r1.status, 200);
    expect(r1.body['ok'], true);
    expect(r1.body['renamed'], isNull);
    expect(r1.body['moved'], isNull);
    final m = r1.body['meta'] as Map;
    final cover = '${sha1Hex('s1$img').substring(0, 16)}.jpg';
    expect(m['source'], 'bangumi');
    expect(m['bgmId'], 200);
    expect(m['title'], '新名字: 副标题');
    expect(m['nameJp'], 'NewName');
    expect(m['cover'], cover);
    expect(File(w(env.home, 'covers', cover)).existsSync(), true);
    expect(m['rating'], 8.5);
    expect(m['date'], '2024-01-01');
    expect(m['url'], 'https://bgm.tv/subject/200');
    expect(m['matchScore'], 1);
    expect(m['matchQuery'], '(手动指定)');
    expect(m['needConfirm'], false);
    expect(m['episodes'], [
      {'type': 0, 'sort': 1, 'ep': 1, 'name': '第一话'},
      {'type': 0, 'sort': 2, 'ep': 2, 'name': '第二话'},
    ]);
    expect((readJsonMap(env.data('meta.json'))['s1'] as Map)['bgmId'], 200);
    expect(Directory(oldDir).existsSync(), true);

    // 进度与时长（数据目录内的 JSON，按文件路径作键）
    putJson(env.data('progress.json'), {
      ep1: {'d': 100, 'p': 50, 't': 1700000000, 'done': false, 'plays': 1},
      ep2: {'d': 100, 'p': 20, 't': 1700000001, 'done': false},
      r'Z:\别处\其他.mkv': {'d': 100, 'p': 10, 't': 1, 'done': false},
    });
    putJson(env.data('durations.json'), {ep1: 1440});

    // 2) 改名 + 移动分类
    final r2 = await env.backend.fixMatch({
      'showId': 's1',
      'bgmId': 200,
      'rename': true,
      'moveRoot': '完结',
    });
    expect(r2.body['ok'], true);
    expect(r2.body['renameError'], isNull);
    expect(r2.body['moveError'], isNull);
    expect(r2.body['renamed'], {'from': '旧名字', 'to': '新名字_ 副标题'});
    final finalDir = w(rootB, '新名字_ 副标题');
    expect(r2.body['moved'], {'to': '完结', 'target': finalDir});
    expect(Directory(oldDir).existsSync(), false);
    expect(Directory(w(rootA, '新名字_ 副标题')).existsSync(), false);
    expect(Directory(finalDir).existsSync(), true);
    final newEp1 = w(finalDir, '01.mkv');
    final newEp2 = w(finalDir, '02.mkv');
    expect(File(newEp1).existsSync(), true);
    expect(File(newEp2).existsSync(), true);
    expect(File(newEp1).readAsStringSync(), 'ep1');

    // library.json 路径就地更新
    final lib = readJsonMap(env.data('library.json'));
    final show = (lib['shows'] as List).first as Map;
    expect(show['dir'], finalDir);
    final eps = show['episodes'] as List;
    expect((eps[0] as Map)['path'], newEp1);
    expect((eps[0] as Map)['file'], '01.mkv');
    expect((eps[1] as Map)['path'], newEp2);
    expect((eps[1] as Map)['file'], '02.mkv');

    // watch_later 迁移
    expect(File(env.watchLater(ep1)).existsSync(), false);
    expect(File(env.watchLater(newEp1)).existsSync(), true);
    expect(File(env.watchLater(newEp1)).readAsStringSync(), 'wl1');

    // 动作日志
    final log = readJsonAny(env.data('actions-log.json')) as List;
    expect(log.length, 2);
    expect(log[0]['action'], 'rename');
    expect(log[0]['from'], oldDir);
    expect(log[0]['to'], w(rootA, '新名字_ 副标题'));
    expect(log[1]['action'], 'move');
    expect(log[1]['from'], w(rootA, '新名字_ 副标题'));
    expect(log[1]['to'], finalDir);

    // 目录身份迁移：library 主键 = 新目录哈希、root 更新；meta 主键从 s1 迁到新 id
    final newId = sha1Hex(finalDir).substring(0, 12);
    expect(show['id'], newId);
    expect(show['root'], '完结');
    final metaAfter = readJsonMap(env.data('meta.json'));
    expect(metaAfter.containsKey('s1'), isFalse);
    expect((metaAfter[newId] as Map)['bgmId'], 200);
    expect((metaAfter[newId] as Map)['title'], '新名字: 副标题');
    expect(((metaAfter[newId] as Map)['episodes'] as List).length, 2);

    // 进度与时长键随目录迁移，别处的键不动
    final prog = readJsonMap(env.data('progress.json'));
    expect(prog.containsKey(ep1), isFalse);
    expect((prog[newEp1] as Map)['p'], 50);
    expect((prog[newEp2] as Map)['p'], 20);
    expect((prog[r'Z:\别处\其他.mkv'] as Map)['p'], 10);
    final durs = readJsonMap(env.data('durations.json'));
    expect(durs.containsKey(ep1), isFalse);
    expect(durs[newEp1], 1440);

    // 重新扫描后仍然保持匹配（不会因为目录改名/移动后的新哈希而变成未匹配）
    final repo = LibraryRepository(
      paths: env.paths,
      settings: env.settings,
      offline: true,
      useIsolate: false,
      ensureProgressFile: false,
      aiEnabled: () => false,
    );
    await repo.scan(mode: 'deep');
    final data = await repo.load(force: true);
    final rescanned = data.shows.firstWhere((s) => s.dir == finalDir);
    expect(rescanned.id, newId);
    expect(rescanned.bgmId, 200);
    expect(rescanned.bgmTitle, '新名字: 副标题');
    await repo.dispose();
  });

  test('fixMatch：目标已存在 / 位于扫描根目录 / 未知或缺失分类 / 条目缺失 / 详情失败', () async {
    final env = makeActionsEnv(
      base,
      (req) async => viaProxy(req),
      roots: (home) => [
        {'id': 'r1', 'name': '正追', 'path': w(home, 'media', '正追'), 'tag': ''},
        {'id': 'r2', 'name': '完结', 'path': w(home, 'media', '完结'), 'tag': ''},
        {'id': 'r3', 'name': '缺失', 'path': w(home, 'media', '缺失'), 'tag': ''},
      ],
    );
    final rootA = w(env.home, 'media', '正追');
    final rootB = w(env.home, 'media', '完结');
    Directory(rootB).createSync(recursive: true);
    final showDir = w(rootA, '旧名字');
    Directory(showDir).createSync(recursive: true);
    final rootShowDir = rootA;
    Directory(w(rootA, '新名字')).createSync(recursive: true);
    Directory(w(rootB, '旧名字')).createSync(recursive: true);
    putJson(env.data('library.json'), {
      'shows': [
        {'id': 's1', 'title': '旧名字', 'dir': showDir, 'episodes': <dynamic>[]},
        {'id': 's2', 'title': '根目录里的番', 'dir': rootShowDir, 'episodes': <dynamic>[]},
      ],
    });
    putJson(env.data('meta.json'), {
      's1': {'title': '新名字'},
      's2': {'title': '新名字2'},
    });

    // 目标已存在
    final r1 = await env.backend.fixMatch({
      'showId': 's1',
      'rename': true,
      'moveRoot': '完结',
    });
    expect(r1.body['renameError'], '目标已存在：新名字');
    expect(r1.body['renamed'], isNull);
    expect(r1.body['moveError'], '目标已存在：${w(rootB, '旧名字')}');
    expect(r1.body['moved'], isNull);
    expect(Directory(showDir).existsSync(), true);

    // 位于扫描根目录
    final r2 = await env.backend.fixMatch({'showId': 's2', 'rename': true});
    expect(r2.body['renameError'], '这项不是独立文件夹（位于扫描根目录），未重命名');
    expect(Directory(rootShowDir).existsSync(), true);

    // 移动分类校验
    final unknown = await env.backend.fixMatch({'showId': 's1', 'moveRoot': '不存在'});
    expect(unknown.body['moveError'], '未知的分类目录');
    final missing = await env.backend.fixMatch({'showId': 's1', 'moveRoot': '缺失'});
    expect(missing.body['moveError'], '目标目录不存在：${w(env.home, 'media', '缺失')}');
    final same = await env.backend.fixMatch({'showId': 's1', 'moveRoot': '正追'});
    expect(same.body['moveError'], '已经在这个分类里了');

    // 条目缺失
    final notFound = await env.backend.fixMatch({'showId': 'missing', 'bgmId': 200});
    expect(notFound.body, {'ok': false, 'error': '找不到该条目（可能已重新扫描，请刷新页面）'});

    // 不传 bgmId：不联网，只返回空结果
    final before = env.tx.requests.length;
    final noBgm = await env.backend.fixMatch({'showId': 's2'});
    expect(noBgm.body, {'ok': true, 'renamed': null, 'moved': null, 'meta': null});
    expect(env.tx.requests.length, before);

    // 详情拉取失败
    final fail = await env.backend.fixMatch({'showId': 's1', 'bgmId': 999});
    expect(fail.body, {'ok': false, 'error': '无法获取 Bangumi 条目详情'});
  });

  test('tidySeasons：按季移动到「第一季/第二季」子目录、迁移 watch_later、写日志并触发重扫', () async {
    final env = makeActionsEnv(
      base,
      networkError,
      roots: (home) => [
        {'id': 'r1', 'name': '正追', 'path': w(home, 'media', '正追'), 'tag': ''},
      ],
    );
    final rootA = w(env.home, 'media', '正追');
    final showDir = w(rootA, '混放番');
    Directory(showDir).createSync(recursive: true);
    final s1a = w(showDir, '混放番 第01话.mkv');
    final s1b = w(showDir, '混放番 第02话.mkv');
    final s2a = w(showDir, '混放番 S2 第01话.mkv');
    final s2b = w(showDir, '混放番 S2 第03话.mkv');
    for (final f in [s1a, s1b, s2a, s2b]) {
      File(f).writeAsStringSync(f.split(RegExp(r'[\\/]')).last);
    }
    File(w(showDir, '说明.txt')).writeAsStringSync('ignore');
    final emptyDir = w(rootA, '空的');
    Directory(emptyDir).createSync(recursive: true);
    final singleDir = w(rootA, '单季番');
    Directory(singleDir).createSync(recursive: true);
    final singleFile = w(singleDir, '单季番 第01话.mkv');
    File(singleFile).writeAsStringSync('x');
    putJson(env.data('library.json'), {
      'shows': [
        {'id': 's1', 'title': '混放番', 'dir': showDir, 'episodes': <dynamic>[]},
        {'id': 's2', 'title': '空的', 'dir': emptyDir, 'episodes': <dynamic>[]},
        {'id': 's3', 'title': '单季番', 'dir': singleDir, 'episodes': <dynamic>[]},
      ],
    });
    File(env.watchLater(s1a))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('wl-s1');
    File(env.watchLater(s2a)).writeAsStringSync('wl-s2');

    env.backend.actions.onRescanDir = (dir) async {
      env.rescanned.add(dir);
    };
    final r = await env.backend.tidySeasons({'showId': 's1'});
    expect(r.body['ok'], true);
    expect(r.body['moved'], 4);
    expect(r.body['errors'], isEmpty);
    expect(
      r.body['summary'],
      unorderedEquals(['第一季 2 个', '第二季 2 个']),
    );

    final season1 = w(showDir, '第一季');
    final season2 = w(showDir, '第二季');
    final newS1a = w(season1, '混放番 第01话.mkv');
    expect(File(newS1a).existsSync(), true);
    expect(File(w(season1, '混放番 第02话.mkv')).existsSync(), true);
    final newS2a = w(season2, '混放番 S2 第01话.mkv');
    expect(File(newS2a).existsSync(), true);
    expect(File(w(season2, '混放番 S2 第03话.mkv')).existsSync(), true);
    expect(File(s1a).existsSync(), false);
    expect(File(s2a).existsSync(), false);

    // watch_later 迁移
    expect(File(env.watchLater(s1a)).existsSync(), false);
    expect(File(env.watchLater(newS1a)).existsSync(), true);
    expect(File(env.watchLater(newS1a)).readAsStringSync(), 'wl-s1');
    expect(File(env.watchLater(s2a)).existsSync(), false);
    expect(File(env.watchLater(newS2a)).readAsStringSync(), 'wl-s2');

    // 动作日志
    final log = readJsonAny(env.data('actions-log.json')) as List;
    final last = log.last as Map;
    expect(last['action'], 'tidy-seasons');
    expect(last['dir'], showDir);
    expect(last['moved'], 4);
    expect(last['errors'], isEmpty);

    // 延迟触发定向重扫
    final waitEnd = DateTime.now().add(const Duration(seconds: 4));
    while (env.rescanned.isEmpty && DateTime.now().isBefore(waitEnd)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(env.rescanned, [showDir]);

    // 错误场景
    expect(await env.backend.tidySeasons({'showId': 'missing'}), isA<ApiResult>()
        .having((x) => x.body, 'body', {
          'ok': false,
          'error': '找不到该条目（请刷新页面后重试）',
        }));
    final empty = await env.backend.tidySeasons({'showId': 's2'});
    expect(empty.body, {'ok': false, 'error': '该目录下没有找到视频文件'});
    final single = await env.backend.tidySeasons({'showId': 's3'});
    expect(single.body, {'ok': false, 'error': '没有检测到多个季/版本，无需整理'});
  });

  test('tidySeasons：目标目录已存在同名文件时跳过并记录错误，已在子目录内的文件不重复移动', () async {
    final env = makeActionsEnv(base, networkError);
    final showDir = w(env.home, 'media', 'conflict');
    Directory(showDir).createSync(recursive: true);
    File(w(showDir, 'conflict 第01话.mkv')).writeAsStringSync('a');
    File(w(showDir, 'conflict 第02话.mkv')).writeAsStringSync('b');
    File(w(showDir, 'conflict S2 第01话.mkv')).writeAsStringSync('c');
    // 目标已存在同名文件（且它自己位于「第一季」子目录里）
    final existing = w(showDir, '第一季', 'conflict 第02话.mkv');
    File(existing)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('existing');
    putJson(env.data('library.json'), {
      'shows': [
        {'id': 's1', 'title': 'conflict', 'dir': showDir, 'episodes': <dynamic>[]},
      ],
    });
    final r = await env.backend.tidySeasons({'showId': 's1'});
    expect(r.body['ok'], true);
    expect(r.body['moved'], 2); // 根目录 第01话 + S2 第01话
    expect(r.body['errors'], ['已存在同名文件：第一季/conflict 第02话.mkv']);
    expect(
      r.body['summary'],
      unorderedEquals(['第一季 2 个', '第二季 1 个']),
    );
    expect(File(existing).readAsStringSync(), 'existing');
    expect(File(w(showDir, 'conflict 第02话.mkv')).existsSync(), true); // 冲突文件留在原处
    expect(File(w(showDir, '第一季', 'conflict 第01话.mkv')).existsSync(), true);
    expect(File(w(showDir, '第二季', 'conflict S2 第01话.mkv')).existsSync(), true);
  });

  test('rematch / openFolder：走后台匹配流程与打开目录校验', () async {
    const img = 'https://lain.bgm.tv/pic/100.jpg';
    final list = <Map<String, dynamic>>[
      {
        'id': 100,
        'name': 'Test Show',
        'name_cn': '测试番',
        'air_date': '2024-01-01',
        'rating': {'score': 8.0},
        'images': {'large': img},
      },
    ];
    var searchEmpty = false;
    Future<HttpResponse> handler(HttpRequestSpec req) async {
      if (req.url.startsWith('https://api.bgm.tv/search/subject/')) {
        return jsonResponse(200, {'list': searchEmpty ? <dynamic>[] : list});
      }
      if (req.url == 'https://api.bgm.tv/v0/subjects/100') {
        return jsonResponse(200, {
          'id': 100,
          'name': 'Test Show',
          'name_cn': '测试番',
          'date': '2024-01-01',
          'tags': [
            {'name': '奇幻'},
          ],
          'images': {'large': img},
        });
      }
      if (req.url.startsWith('https://api.bgm.tv/v0/episodes?subject_id=100')) {
        return jsonResponse(200, {
          'total': 1,
          'limit': 200,
          'offset': 0,
          'data': [
            {'type': 0, 'sort': 1, 'ep': 1, 'name': '重配第一话', 'name_cn': ''},
          ],
        });
      }
      if (req.url == img) return bytesResponse(200, const [], fill: 1200);
      return viaProxy(req);
    }

    final env = makeActionsEnv(base, handler);
    final showDir = w(env.home, 'media', '测试番');
    Directory(showDir).createSync(recursive: true);
    putJson(env.data('library.json'), {
      'shows': [
        {
          'id': 's1',
          'title': '测试番',
          'dir': showDir,
          'episodes': [
            {'path': w(showDir, '01.mkv'), 'file': '01.mkv', 'name': '01.mkv', 'num': 1},
            {'path': w(showDir, '02.mkv'), 'file': '02.mkv', 'name': '02.mkv', 'num': 2},
          ],
        },
      ],
    });

    final missing = await env.backend.rematch({'showId': 'missing'});
    expect(missing.status, 404);
    expect(missing.body, {'ok': false, 'error': '找不到条目'});

    final ok = await env.backend.rematch({'showId': 's1'});
    expect(ok.status, 200);
    expect(ok.body['ok'], true);
    expect(ok.body['bgmId'], 100);
    expect(ok.body['title'], '测试番');
    expect(ok.body['tags'], ['奇幻']);
    expect(ok.body['date'], '2024-01-01');
    expect(ok.body['score'], 1.0);
    expect(ok.body['needConfirm'], false);
    expect(ok.body['noresult'], false);
    final rematchedMeta = readJsonMap(env.data('meta.json'))['s1'] as Map;
    expect(rematchedMeta['bgmId'], 100);
    expect(rematchedMeta['episodes'], [
      {'type': 0, 'sort': 1, 'ep': 1, 'name': '重配第一话'},
    ]);

    // 清空后重新匹配但无结果
    searchEmpty = true;
    final noHit = await env.backend.rematch({'showId': 's1', 'clear': true});
    expect(noHit.status, 200);
    expect(noHit.body, {
      'ok': false,
      'bgmId': null,
      'title': null,
      'tags': <dynamic>[],
      'date': null,
      'score': null,
      'needConfirm': false,
      'noresult': false,
    });

    // 无代理 → 走弹弹play 兜底
    final envNo = makeActionsEnv(
      base,
      (req) async {
        if (req.url.startsWith('https://danmaku-api.152468.xyz/')) {
          return jsonResponse(200, {'animes': <dynamic>[]});
        }
        return networkError(req);
      },
      dir: 'home-no',
      proxy: '',
    );
    final dirNo = w(envNo.home, 'media', '测试番');
    Directory(dirNo).createSync(recursive: true);
    putJson(envNo.data('library.json'), {
      'shows': [
        {'id': 's1', 'title': '测试番', 'dir': dirNo, 'episodes': <dynamic>[]},
      ],
    });
    final dandan = await envNo.backend.rematch({'showId': 's1'});
    expect(dandan.status, 200);
    expect(dandan.body['ok'], false);
    expect(dandan.body['noresult'], true);
    expect((readJsonMap(envNo.data('meta.json'))['s1'] as Map)['noresult'], true);

    // openFolder
    final okOpen = env.backend.openFolder({'dir': showDir});
    expect(okOpen.status, 200);
    expect(okOpen.body, {'ok': true});
    expect(env.opened, [showDir]);
    final bad = env.backend.openFolder({'dir': w(env.home, '不存在')});
    expect(bad.status, 400);
    expect(bad.body, {'ok': false});
    expect(env.backend.openFolder(null).status, 400);
    expect(env.opened, [showDir]);
  });

  test('removeShows：按原始/拆分 id 移除条目，重算 stats、备份并清理 meta，保留进度与文件', () async {
    final env = makeActionsEnv(base, (req) async => networkError(req));
    final dirA = w(env.home, 'media', 'A');
    final dirB = w(env.home, 'media', 'B');
    Directory(dirA).createSync(recursive: true);
    Directory(dirB).createSync(recursive: true);
    final epA = w(dirA, 'A 01.mkv');
    File(epA).writeAsStringSync('ep');
    putJson(env.data('library.json'), {
      'shows': [
        {
          'id': 'a',
          'title': 'A',
          'dir': dirA,
          'root': '正追',
          'tag': '',
          'epCount': 2,
          'watchedCount': 1,
          'finishedCount': 0,
          'lastAt': 5,
          'episodes': [epJson(epA, 1), epJson(w(dirA, 'A 02.mkv'), 2)],
        },
        {
          'id': 'b',
          'title': 'B',
          'dir': dirB,
          'root': '完结',
          'tag': '',
          'epCount': 1,
          'watchedCount': 0,
          'finishedCount': 0,
          'lastAt': 0,
          'episodes': [epJson(w(dirB, 'B 01.mkv'), 1)],
        },
      ],
      'missingRoots': <dynamic>[],
    });
    putJson(env.data('meta.json'), {
      'a': {'bgmId': 1, 'title': 'A', 'cover': 'a.jpg'},
      'a#D1': {'bgmId': 2, 'title': 'A 特典'},
      'b': {'bgmId': 3, 'title': 'B'},
    });
    putJson(env.data('progress.json'), {
      epA: {'d': 100, 'p': 10, 't': 5, 'plays': 1},
    });

    // 拆分 id（a#D2）解析并移除原始条目 a 及其全部 meta（a、a#D1）
    final r = env.backend.removeShows({
      'ids': ['a#D2'],
    });
    expect(r.status, 200);
    expect(r.body['ok'], true);
    expect(r.body['removed'], 1);
    expect(r.body['shows'], 1);
    expect(r.body['removedIds'], ['a']);

    final lib = readJsonMap(env.data('library.json'));
    expect((lib['shows'] as List).map((s) => (s as Map)['id']), ['b']);
    expect(lib['stats'], {'shows': 1, 'episodes': 1, 'watching': 0});
    expect(File('${env.data('library.json')}.bak').existsSync(), true);
    final meta = readJsonMap(env.data('meta.json'));
    expect(meta.containsKey('a'), false);
    expect(meta.containsKey('a#D1'), false);
    expect(meta.containsKey('b'), true);
    // 观看进度与磁盘文件保留
    expect((readJsonMap(env.data('progress.json'))[epA] as Map)['p'], 10);
    expect(File(epA).existsSync(), true);

    // 重复移除 / 空参数
    final again = env.backend.removeShows({
      'ids': ['a'],
    });
    expect(again.status, 400);
    expect(again.body['ok'], false);
    final empty = env.backend.removeShows({'ids': <dynamic>[]});
    expect(empty.status, 400);
    expect(empty.body['ok'], false);
  });
}
