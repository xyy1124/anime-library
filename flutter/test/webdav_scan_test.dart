import 'dart:convert';
import 'dart:io';

import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/core/sync_config.dart';
import 'package:anime_library/data/api/backend.dart';
import 'package:anime_library/data/repository/library_repository.dart';
import 'package:anime_library/data/scanning/scanner.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:anime_library/services/media/webdav_client.dart';
import 'package:anime_library/services/media/webdav_scan_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

WebDavEntry _dir(String name) => WebDavEntry(
  name: name,
  isCollection: true,
  url: Uri.parse('http://dav.local/dav/115/'),
);

WebDavEntry _file(String name) => WebDavEntry(
  name: name,
  isCollection: false,
  url: Uri.parse('http://dav.local/dav/115/$name'),
);

class _FakeDavClient extends WebDavClient {
  _FakeDavClient(WebDavConfig config, this.tree) : super(config: config);

  final Map<String, List<WebDavEntry>> tree;
  final List<String> requested = [];

  static String _key(Uri uri) =>
      '/${uri.pathSegments.where((s) => s.isNotEmpty).join('/')}';

  @override
  Future<List<WebDavEntry>> listDirectory(Uri dirUri) async {
    final key = _key(dirUri);
    requested.add(key);
    final entries = tree[key];
    if (entries == null) {
      throw WebDavException('地址不存在', statusCode: 404);
    }
    return entries;
  }
}

Map<String, List<WebDavEntry>> _sampleTree() => {
  '/dav/115': [_dir('正追'), _dir('完结'), _file('说明.txt')],
  '/dav/115/正追': [_dir('番剧甲'), _dir('.hidden')],
  '/dav/115/正追/番剧甲': [
    _file('[Sakurato] 番剧甲 - 01 [1080p].mkv'),
    _file('[Sakurato] 番剧甲 - 02 [1080p].mkv'),
  ],
  '/dav/115/完结': [_dir('番剧乙')],
  '/dav/115/完结/番剧乙': [_file('番剧乙 第01话.mp4')],
};

void main() {
  late Directory temp;
  late String home;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('anime_webdav_scan_');
    home = p.join(temp.path, 'home');
    Directory(p.join(home, 'data')).createSync(recursive: true);
    File(p.join(home, 'data', 'settings.json')).writeAsStringSync(
      jsonEncode({
        'version': 1,
        'roots': <dynamic>[],
        'mpv': '',
        'proxy': '',
        'autoSync': false,
        'bangumiToken': '',
      }),
    );
  });

  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  const cfg = WebDavConfig(baseUrl: 'http://dav.local/dav/115/');

  test('resolveRoots：未配置 WebDAV 与远端读取失败给出明确中文提示', () async {
    final unconfigured = WebDavScanSource(config: const WebDavConfig());
    await expectLater(
      unconfigured.resolveRoots(
        libraryFile: p.join(home, 'data', 'library.json'),
      ),
      throwsA(
        isA<ScanException>().having(
          (e) => e.message,
          'message',
          contains('尚未配置 WebDAV 媒体源'),
        ),
      ),
    );

    final client = _FakeDavClient(cfg, const {});
    final broken = WebDavScanSource(config: cfg, client: client);
    await expectLater(
      broken.resolveRoots(libraryFile: p.join(home, 'data', 'library.json')),
      throwsA(
        isA<ScanException>().having(
          (e) => e.message,
          'message',
          contains('读取 WebDAV 目录失败'),
        ),
      ),
    );
  });

  test('resolveRoots：空文库按 WebDAV 顶层目录建立根并猜测分类', () async {
    final client = _FakeDavClient(cfg, _sampleTree());
    final source = WebDavScanSource(config: cfg, client: client);
    final roots = await source.resolveRoots(
      libraryFile: p.join(home, 'data', 'library.json'),
    );
    expect(roots.map((r) => (r.name, r.path, r.tag)).toSet(), {
      ('正追', r'Z:\正追', '在追'),
      ('完结', r'Z:\完结', '完结'),
    });
    expect(client.requested, ['/dav/115']);
  });

  test('resolveRoots：沿用 S3 文库里的根名称、分类与盘符，并保留未列出的旧根', () async {
    final libFile = p.join(home, 'data', 'library.json');
    File(libFile).writeAsStringSync(
      jsonEncode({
        'shows': [
          {'root': '正追', 'dir': r'E:\正追\旧番', 'tag': '在追'},
          {'root': '已移除', 'dir': r'E:\已移除\旧番2', 'tag': '自定义'},
        ],
      }),
    );
    final client = _FakeDavClient(cfg, _sampleTree());
    final source = WebDavScanSource(config: cfg, client: client);
    final roots = await source.resolveRoots(libraryFile: libFile);
    expect(roots.map((r) => (r.name, r.path, r.tag)).toSet(), {
      ('正追', r'E:\正追', '在追'),
      ('完结', r'E:\完结', '完结'),
      ('已移除', r'E:\已移除', '自定义'),
    });
  });

  test('手机端 WebDAV 扫描：通过 PROPFIND 串行读取目录并写入文库', () async {
    final client = _FakeDavClient(cfg, _sampleTree());
    final source = WebDavScanSource(config: cfg, client: client);
    final paths = AppPaths(home);
    final repo = LibraryRepository(
      paths: paths,
      settings: SettingsService(home, environment: const {}),
      offline: true,
      useIsolate: false,
      ensureProgressFile: false,
      aiEnabled: () => false,
      webDavScanSource: () => source,
    );
    addTearDown(repo.dispose);

    final subdirs = await repo.listScanSubdirs(r'Z:\正追');
    expect(subdirs, ['番剧甲']);

    final raw = await repo.scan(mode: 'deep', clock: () => 1700000000000);
    expect(raw, isNotNull);
    final shows = (raw!['shows'] as List).cast<Map>();
    expect(shows, hasLength(2));
    final byRoot = {
      for (final s in shows) '${s['root']}': s,
    };
    final a = byRoot['正追']!;
    expect(a['title'], '番剧甲');
    expect(a['dir'], r'Z:\正追\番剧甲');
    expect(a['tag'], '在追');
    final episodes = (a['episodes'] as List).cast<Map>();
    expect(episodes, hasLength(2));
    expect(
      episodes.first['path'],
      r'Z:\正追\番剧甲\[Sakurato] 番剧甲 - 01 [1080p].mkv',
    );
    final b = byRoot['完结']!;
    expect(b['title'], '番剧乙');
    expect(b['tag'], '完结');
    expect(client.requested, contains('/dav/115/正追/番剧甲'));
    expect(client.requested, isNot(contains('/dav/115/正追/.hidden')));

    final loaded = await repo.load(force: true);
    expect(loaded.shows.map((s) => s.title).toSet(), {'番剧甲', '番剧乙'});

    // 单部重扫同样可用。
    final again = await repo.scan(
      mode: 'deep',
      dirs: [r'Z:\正追\番剧甲'],
      clock: () => 1700000010000,
    );
    expect(again, isNotNull);
    expect((again!['shows'] as List), hasLength(2));
  });

  test('Backend.requestScan：按 WebDAV 解析出的根目录校验单部重扫', () async {
    final paths = AppPaths(home);
    final settings = SettingsService(home, environment: const {});
    final root = RootConfig(
      id: 'r-zhengzhui',
      name: '正追',
      path: r'Z:\正追',
      tag: '在追',
    );
    final started = <Map<String, dynamic>>[];
    final backend = Backend.create(
      paths: paths,
      settings: settings,
      environment: const {},
      log: (_) {},
      scanRootsProvider: () async => [root],
      startScanHandler: (body) async {
        started.add(body);
      },
    );
    addTearDown(backend.dispose);

    final bad = await backend.requestScan({
      'mode': 'quick',
      'dirs': [r'Z:\其他\番剧'],
    });
    expect(bad.status, 400);
    expect(bad.body['error'], contains('不在允许的根目录'));

    final ok = await backend.requestScan({
      'mode': 'quick',
      'dirs': [r'Z:\正追\番剧甲'],
    });
    expect(ok.status, 200);
    expect(ok.body['started'], true);
    expect(started.single['dirs'], [r'Z:\正追\番剧甲']);
  });
}
