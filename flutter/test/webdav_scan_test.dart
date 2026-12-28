import 'dart:convert';
import 'dart:io';

import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/core/sync_config.dart';
import 'package:anime_library/data/api/backend.dart';
import 'package:anime_library/data/repository/library_repository.dart';
import 'package:anime_library/data/scanning/scanner.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:anime_library/services/media/media_source.dart';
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
    final byRoot = {for (final s in shows) '${s['root']}': s};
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

  test('resolveRoots：自动识别电脑目录前缀 Z:\\动漫 并用于扫描与播放映射', () async {
    const cfg = WebDavConfig(baseUrl: 'http://dav.local/dav/115/动漫/');
    final tree = <String, List<WebDavEntry>>{
      '/dav/115/动漫': [_dir('正追'), _dir('完结'), _file('说明.txt')],
      '/dav/115/动漫/正追': [_dir('番剧甲'), _dir('.hidden')],
      '/dav/115/动漫/正追/番剧甲': [
        _file('[Sakurato] 番剧甲 - 01 [1080p].mkv'),
        _file('[Sakurato] 番剧甲 - 02 [1080p].mkv'),
      ],
      '/dav/115/动漫/完结': [_dir('番剧乙')],
      '/dav/115/动漫/完结/番剧乙': [_file('番剧乙 第01话.mp4')],
    };
    final client = _FakeDavClient(cfg, tree);
    final libFile = p.join(home, 'data', 'library.json');
    File(libFile).writeAsStringSync(
      jsonEncode({
        'shows': [
          {'root': '正追', 'dir': r'Z:\动漫\正追\番剧甲', 'tag': '在追'},
          {'root': '完结', 'dir': r'Z:\动漫\完结\番剧乙', 'tag': '完结'},
        ],
      }),
    );
    final paths = AppPaths(home);
    final source = WebDavScanSource(
      config: cfg,
      client: client,
      mappingFile: paths.webDavMapFile,
    );
    final roots = await source.resolveRoots(libraryFile: libFile);
    expect(roots.map((r) => (r.name, r.path, r.tag)).toSet(), {
      ('正追', r'Z:\动漫\正追', '在追'),
      ('完结', r'Z:\动漫\完结', '完结'),
    });
    expect(client.requested, contains('/dav/115/动漫'));
    expect(client.requested, contains('/dav/115/动漫/正追/番剧甲'));
    expect(client.requested.any((r) => r.contains('/动漫/动漫')), isFalse);

    final mapStore = WebDavMappingStore(paths.webDavMapFile);
    expect(mapStore.read(cfg.baseUrl), r'Z:\动漫');
    final media = WebDavMediaSource(
      config: cfg,
      mappingFile: paths.webDavMapFile,
    );
    expect(
      media
          .mapLibraryPath(r'Z:\动漫\正追\番剧甲\[Sakurato] 番剧甲 - 01 [1080p].mkv')
          .pathSegments,
      ['dav', '115', '动漫', '正追', '番剧甲', '[Sakurato] 番剧甲 - 01 [1080p].mkv'],
    );
    expect(media.canOpen(r'Z:\动漫\正追\番剧甲\EP01.mkv'), isTrue);

    // 新的扫描源实例仅凭本地映射也能展开子目录（对应扫描设置里点「展开」）。
    final fresh = WebDavScanSource(
      config: cfg,
      client: client,
      mappingFile: paths.webDavMapFile,
    );
    final entries = await fresh.listDir(r'Z:\动漫\正追');
    expect(
      entries.where((e) => e.directory).map((e) => e.name),
      containsAll(<String>['番剧甲', '.hidden']),
    );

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
    final raw = await repo.scan(mode: 'deep', clock: () => 1700000000000);
    expect(raw, isNotNull);
    final shows = (raw!['shows'] as List).cast<Map>();
    final byRoot = {for (final s in shows) '${s['root']}': s};
    expect(byRoot['正追']!['dir'], r'Z:\动漫\正追\番剧甲');
    expect(byRoot['正追']!['tag'], '在追');
    expect(
      ((byRoot['正追']!['episodes'] as List).first as Map)['path'],
      r'Z:\动漫\正追\番剧甲\[Sakurato] 番剧甲 - 01 [1080p].mkv',
    );
    expect(byRoot['完结']!['dir'], r'Z:\动漫\完结\番剧乙');

    final dirs = await repo.listScanSubdirs(r'Z:\动漫\正追');
    expect(dirs, ['番剧甲']);
  });

  test('resolveRoots：空文库按 WebDAV 地址末段猜前缀 /dav/115/动漫/ → Z:\\动漫', () async {
    const cfg = WebDavConfig(baseUrl: 'http://dav.local/dav/115/动漫/');
    final client = _FakeDavClient(cfg, {
      '/dav/115/动漫': [_dir('正追'), _dir('完结')],
      '/dav/115/动漫/正追': [_dir('番剧甲')],
      '/dav/115/动漫/完结': [_dir('番剧乙')],
    });
    final paths = AppPaths(home);
    final source = WebDavScanSource(
      config: cfg,
      client: client,
      mappingFile: paths.webDavMapFile,
    );
    final roots = await source.resolveRoots(
      libraryFile: p.join(home, 'data', 'library.json'),
    );
    expect(roots.map((r) => (r.name, r.path, r.tag)).toSet(), {
      ('正追', r'Z:\动漫\正追', '在追'),
      ('完结', r'Z:\动漫\完结', '完结'),
    });
    expect(client.requested, ['/dav/115/动漫']);
    expect(WebDavMappingStore(paths.webDavMapFile).read(cfg.baseUrl), r'Z:\动漫');
  });

  test('resolveRoots：手动 virtualRoot 覆盖自动识别', () async {
    const cfg = WebDavConfig(
      baseUrl: 'http://dav.local/dav/115/手动/',
      virtualRoot: r'Z:\动漫',
    );
    final client = _FakeDavClient(cfg, {
      '/dav/115/手动': [_dir('正追'), _dir('完结')],
      '/dav/115/手动/正追': [_dir('番剧甲')],
    });
    final libFile = p.join(home, 'data', 'library.json');
    File(libFile).writeAsStringSync(
      jsonEncode({
        'shows': [
          {'root': '正追', 'dir': r'Z:\动漫\正追\番剧甲', 'tag': '在追'},
        ],
      }),
    );
    final paths = AppPaths(home);
    final source = WebDavScanSource(
      config: cfg,
      client: client,
      mappingFile: paths.webDavMapFile,
    );
    final roots = await source.resolveRoots(libraryFile: libFile);
    expect(roots.map((r) => (r.name, r.path, r.tag)).toSet(), {
      ('正追', r'Z:\动漫\正追', '在追'),
      ('完结', r'Z:\动漫\完结', '完结'),
    });
    expect(client.requested, ['/dav/115/手动']);
    final entries = await source.listDir(r'Z:\动漫\正追');
    expect(entries.map((e) => e.name), ['番剧甲']);
    expect(WebDavMappingStore(paths.webDavMapFile).read(cfg.baseUrl), isNull);
  });

  test('resolveRoots：复用已保存映射，文库变更后重新识别并更新', () async {
    const cfg = WebDavConfig(baseUrl: 'http://dav.local/dav/115/动漫/');
    final client = _FakeDavClient(cfg, {
      '/dav/115/动漫': [_dir('正追')],
      '/dav/115/动漫/正追': [_dir('番剧甲')],
      '/dav/115/动漫/正追/番剧甲': [_file('EP01.mkv')],
    });
    final libFile = p.join(home, 'data', 'library.json');
    File(libFile).writeAsStringSync(
      jsonEncode({
        'shows': [
          {'root': '正追', 'dir': r'Z:\动漫\正追\番剧甲', 'tag': '在追'},
        ],
      }),
    );
    final paths = AppPaths(home);
    WebDavMappingStore(paths.webDavMapFile).write(cfg.baseUrl, r'Z:\旧目录');
    final source = WebDavScanSource(
      config: cfg,
      client: client,
      mappingFile: paths.webDavMapFile,
    );
    await source.resolveRoots(libraryFile: libFile);
    expect(WebDavMappingStore(paths.webDavMapFile).read(cfg.baseUrl), r'Z:\动漫');

    client.requested.clear();
    final second = WebDavScanSource(
      config: cfg,
      client: client,
      mappingFile: paths.webDavMapFile,
    );
    final roots = await second.resolveRoots(libraryFile: libFile);
    expect(roots.single.path, r'Z:\动漫\正追');
    expect(client.requested, ['/dav/115/动漫']);
  });

  test('resolveRoots：电脑根目录正好等于前缀时直接使用该根（番剧直属其下）', () async {
    const cfg = WebDavConfig(baseUrl: 'http://dav.local/dav/115/动漫/');
    final client = _FakeDavClient(cfg, {
      '/dav/115/动漫': [_dir('番剧甲'), _dir('番剧乙')],
      '/dav/115/动漫/番剧甲': [_file('[Sakurato] 番剧甲 - 01 [1080p].mkv')],
      '/dav/115/动漫/番剧乙': [_file('番剧乙 第01话.mp4')],
    });
    final libFile = p.join(home, 'data', 'library.json');
    File(libFile).writeAsStringSync(
      jsonEncode({
        'shows': [
          {'root': '动漫', 'dir': r'Z:\动漫\番剧甲', 'tag': '在追'},
        ],
      }),
    );
    final paths = AppPaths(home);
    final source = WebDavScanSource(
      config: cfg,
      client: client,
      mappingFile: paths.webDavMapFile,
    );
    final roots = await source.resolveRoots(libraryFile: libFile);
    expect(roots.map((r) => (r.name, r.path, r.tag)).toList(), [
      ('动漫', r'Z:\动漫', '在追'),
    ]);
    expect(WebDavMappingStore(paths.webDavMapFile).read(cfg.baseUrl), r'Z:\动漫');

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
    final raw = await repo.scan(mode: 'deep', clock: () => 1700000000000);
    expect(raw, isNotNull);
    final shows = (raw!['shows'] as List).cast<Map>();
    expect(shows.map((s) => s['dir']).toSet(), {r'Z:\动漫\番剧甲', r'Z:\动漫\番剧乙'});
    expect(shows.every((s) => s['root'] == '动漫'), isTrue);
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
