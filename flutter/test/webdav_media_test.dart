import 'dart:convert';
import 'dart:io';

import 'package:anime_library/core/sync_config.dart';
import 'package:anime_library/services/media/media_source.dart';
import 'package:anime_library/services/media/webdav_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeDavClient extends WebDavClient {
  _FakeDavClient(WebDavConfig config) : super(config: config);

  List<WebDavEntry> entries = const [];
  int listCalls = 0;

  @override
  Future<List<WebDavEntry>> listDirectory(Uri dirUri) async {
    listCalls++;
    return entries;
  }
}

void main() {
  group('WebDAV 客户端', () {
    test('解析 PROPFIND multistatus：跳过自身、识别目录与中文名称', () {
      const xml = '''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/dav/%E6%AD%A3%E8%BF%BD/</D:href>
    <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/%E6%AD%A3%E8%BF%BD/%E9%AD%94%E5%A5%B3%E4%B8%8E%E4%BD%BF%E9%AD%94/</D:href>
    <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/%E6%AD%A3%E8%BF%BD/%E9%AD%94%E5%A5%B3%E4%B8%8E%E4%BD%BF%E9%AD%94/%E7%AC%AC01%E8%AF%9D.mkv</D:href>
    <D:propstat><D:prop><D:resourcetype/></D:prop></D:propstat>
  </D:response>
</D:multistatus>''';
      final entries = WebDavClient.parseMultiStatus(
        xml,
        Uri.parse('http://192.168.1.10:5005/dav/%E6%AD%A3%E8%BF%BD/'),
      );
      expect(entries, hasLength(2));
      expect(entries[0].name, '魔女与使魔');
      expect(entries[0].isCollection, isTrue);
      expect(entries[1].name, '第01话.mkv');
      expect(entries[1].isCollection, isFalse);
      expect(entries[1].url.toString(), contains('%E7%AC%AC01%E8%AF%9D.mkv'));
    });

    test('Basic 认证头与空凭据', () {
      final withAuth = WebDavClient(
        config: const WebDavConfig(
          baseUrl: 'http://192.168.1.10:5005',
          username: 'user',
          password: 'pass',
        ),
      );
      expect(withAuth.authHeader, startsWith('Basic '));
      final noAuth = WebDavClient(
        config: const WebDavConfig(baseUrl: 'http://192.168.1.10:5005'),
      );
      expect(noAuth.authHeader, isNull);
    });

    test('WebDAV 地址规范化：缺协议头补 http://、去首尾空白与零宽字符', () {
      expect(
        WebDavConfig.normalizeBaseUrl('192.168.1.10:5288/dav'),
        'http://192.168.1.10:5288/dav',
      );
      expect(
        WebDavConfig.normalizeBaseUrl('  http://192.168.1.10:5288/dav/ \u200B'),
        'http://192.168.1.10:5288/dav/',
      );
      expect(
        WebDavConfig.normalizeBaseUrl('//192.168.1.10/dav'),
        'http://192.168.1.10/dav',
      );
      expect(
        WebDavConfig.normalizeBaseUrl('https://nas.local:5006/dav'),
        'https://nas.local:5006/dav',
      );
      expect(
        WebDavConfig.normalizeBaseUrl('http:/192.168.1.10:5288/dav'),
        'http://192.168.1.10:5288/dav',
      );
      expect(WebDavConfig.normalizeBaseUrl('   '), '');
      final loaded = WebDavConfig.fromJson({
        'baseUrl': ' 192.168.1.10:5288/dav ',
        'username': 'u',
      });
      expect(loaded.baseUrl, 'http://192.168.1.10:5288/dav');
      final saved = WebDavMediaSource(
        config: const WebDavConfig(baseUrl: '192.168.1.10:5005/dav'),
      ).mapLibraryPath(r'Z:\新番\a.mkv');
      expect(
        saved.toString(),
        'http://192.168.1.10:5005/dav/%E6%96%B0%E7%95%AA/a.mkv',
      );
    });

    test('validateBaseUrl：允许手机本机 OpenList 的 127.0.0.1/localhost', () {
      for (final url in [
        'http://127.0.0.1:5224/dav/115/',
        '127.0.0.1:5244/dav/115/',
        'http://localhost:5244/dav/',
        'http://192.168.1.10:5288/dav/115/',
      ]) {
        expect(
          WebDavClient.validateBaseUrl(WebDavConfig(baseUrl: url)),
          isNull,
          reason: url,
        );
      }
      expect(
        WebDavClient.validateBaseUrl(const WebDavConfig(baseUrl: '   ')),
        '未填写 WebDAV 地址',
      );
      expect(
        WebDavClient.validateBaseUrl(const WebDavConfig(baseUrl: 'ftp://x')),
        contains('格式不正确'),
      );
    });

    test('testConnection：OpenList 网页根地址自动补 /dav/，缺协议头可连接', () async {
      final seen = <String>[];
      final expectedAuth = 'Basic ${base64Encode(utf8.encode('admin:pass'))}';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        final auth = req.headers.value('authorization') ?? '';
        seen.add('${req.method} ${req.uri.path}');
        if (req.uri.path != '/dav/') {
          req.response.statusCode = 405;
        } else if (auth != expectedAuth) {
          req.response.statusCode = 401;
        } else {
          req.response.statusCode = 207;
          req.response.headers.set(
            'content-type',
            'application/xml; charset=utf-8',
          );
          req.response.write(
            '<?xml version="1.0" encoding="utf-8"?>'
            '<D:multistatus xmlns:D="DAV:"><D:response>'
            '<D:href>/dav/</D:href><D:propstat><D:prop>'
            '<D:resourcetype><D:collection/></D:resourcetype>'
            '</D:prop></D:propstat></D:response></D:multistatus>',
          );
        }
        await req.response.close();
      });
      final root = 'http://127.0.0.1:${server.port}';
      final c1 = WebDavClient(
        config: WebDavConfig(
          baseUrl: root,
          username: 'admin',
          password: 'pass',
        ),
      );
      expect(await c1.testConnection(), '$root/dav/');

      final c2 = WebDavClient(
        config: WebDavConfig(
          baseUrl: '127.0.0.1:${server.port}/dav',
          username: 'admin',
          password: 'pass',
        ),
      );
      expect(await c2.testConnection(), '$root/dav/');

      final c3 = WebDavClient(
        config: WebDavConfig(baseUrl: root, username: 'admin', password: 'bad'),
      );
      await expectLater(
        c3.testConnection(),
        throwsA(
          isA<WebDavException>()
              .having((e) => e.statusCode, 'status', 401)
              .having((e) => e.message, 'message', contains('用户名或密码错误')),
        ),
      );

      final c4 = WebDavClient(
        config: WebDavConfig(
          baseUrl: '$root/not-dav',
          username: 'admin',
          password: 'pass',
        ),
      );
      await expectLater(
        c4.testConnection(),
        throwsA(
          isA<WebDavException>()
              .having((e) => e.statusCode, 'status', 405)
              .having((e) => e.message, 'message', contains('/dav/')),
        ),
      );
      expect(seen, contains('PROPFIND /dav/'));
    });

    test('PROPFIND 跟随 307 重定向并保留方法与认证头', () async {
      final seen = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((req) async {
        seen.add(
          '${req.method} ${req.uri.path} auth=${req.headers.value('authorization') != null}',
        );
        if (req.uri.path == '/dav/') {
          req.response.statusCode = 307;
          req.response.headers.set('location', '/dav/115/');
        } else if (req.uri.path == '/dav/115/') {
          req.response.statusCode = 207;
          req.response.headers.set('content-type', 'application/xml');
          req.response.write(
            '<D:multistatus xmlns:D="DAV:">'
            '<D:response><D:href>/dav/115/</D:href></D:response>'
            '<D:response><D:href>/dav/115/video.mkv</D:href>'
            '<D:propstat><D:prop><D:resourcetype/></D:prop></D:propstat>'
            '</D:response></D:multistatus>',
          );
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });
      final client = WebDavClient(
        config: WebDavConfig(
          baseUrl: 'http://127.0.0.1:${server.port}/dav/',
          username: 'u',
          password: 'p',
        ),
      );
      expect(
        await client.testConnection(),
        'http://127.0.0.1:${server.port}/dav/115/',
      );
      final entries = await client.listDirectory(
        Uri.parse('http://127.0.0.1:${server.port}/dav/'),
      );
      expect(entries.single.name, 'video.mkv');
      expect(
        seen
            .where((s) => s.startsWith('PROPFIND'))
            .every((s) => s.endsWith('auth=true')),
        isTrue,
      );
    });
  });

  group('WebDAV 媒体源', () {
    const config = WebDavConfig(
      baseUrl: 'http://192.168.1.10:5005/dav/',
      username: 'user',
      password: 'pass',
    );

    test('Windows 文库路径映射为 WebDAV URL（保留中文段编码与基路径）', () async {
      final source = WebDavMediaSource(config: config);
      final uri = source.mapLibraryPath(
        r'Z:\正追\魔女与使魔\[Sakurato] Witch Watch [05][HEVC-10bit 1080p AAC][CHS&CHT].mkv',
      );
      expect(uri.scheme, 'http');
      expect(uri.host, '192.168.1.10');
      expect(uri.port, 5005);
      expect(uri.path.startsWith('/dav/'), isTrue);
      expect(uri.pathSegments, [
        'dav',
        '正追',
        '魔女与使魔',
        '[Sakurato] Witch Watch [05][HEVC-10bit 1080p AAC][CHS&CHT].mkv',
      ]);
      expect(uri.toString(), isNot(contains(' ')));

      final target = await source.resolve(r'Z:\正追\a b.mkv');
      expect(target.remote, isTrue);
      expect(target.uri, contains('/dav/%E6%AD%A3%E8%BF%BD/a%20b.mkv'));
      expect(target.headers['Authorization'], startsWith('Basic '));
      expect(source.canOpen(r'Z:\正追\a.mkv'), isTrue);
    });

    test('未配置时给出明确提示', () {
      final source = WebDavMediaSource(config: const WebDavConfig());
      expect(source.canOpen(r'Z:\a.mkv'), isFalse);
      expect(source.missingReason(r'Z:\a.mkv'), contains('WebDAV'));
    });

    test('虚拟目录前缀：手动配置优先于自动映射文件，路径越界可识别', () {
      final tmp = Directory.systemTemp.createTempSync('anime_webdav_map_');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final mapFile = p.join(tmp.path, 'webdav-map.json');
      const base = 'http://192.168.1.10:5005/dav/115/动漫/';
      expect(WebDavConfig.normalizeVirtualRoot('z:/动漫/'), r'Z:\动漫');
      expect(WebDavConfig.normalizeVirtualRoot(r'Z:\'), r'Z:\');
      expect(WebDavConfig.normalizeVirtualRoot('动漫'), '');
      expect(WebDavConfig.normalizeVirtualRoot(r'Z:\a\..\b'), '');

      final store = WebDavMappingStore(mapFile);
      store.write(base, r'Z:\动漫');
      expect(store.read(base), r'Z:\动漫');
      expect(store.read('http://192.168.1.10:5005/dav/115/动漫'), r'Z:\动漫');
      // 盘符根与旧行为等价，不写入映射。
      store.write(base, r'Z:\');
      expect(store.read(base), isNull);

      store.write(base, r'Z:\动漫');
      final auto = WebDavMediaSource(
        config: const WebDavConfig(baseUrl: base),
        mappingFile: mapFile,
      );
      expect(auto.virtualRoot, r'Z:\动漫');
      final uri = auto.mapLibraryPath(r'Z:\动漫\正追\番剧甲\EP01.mkv');
      expect(uri.pathSegments, ['dav', '115', '动漫', '正追', '番剧甲', 'EP01.mkv']);
      expect(auto.canOpen(r'z:\动漫\正追\番剧甲\EP01.mkv'), isTrue);
      expect(auto.canOpen(r'Z:\其他\番剧甲\EP01.mkv'), isFalse);
      expect(auto.missingReason(r'Z:\其他\番剧甲\EP01.mkv'), contains(r'Z:\动漫'));

      final manual = WebDavMediaSource(
        config: const WebDavConfig(baseUrl: base, virtualRoot: r'Z:\自定义'),
        mappingFile: mapFile,
      );
      expect(manual.virtualRoot, r'Z:\自定义');
      expect(manual.mapLibraryPath(r'Z:\自定义\番剧甲\EP01.mkv').pathSegments, [
        'dav',
        '115',
        '动漫',
        '番剧甲',
        'EP01.mkv',
      ]);

      final explicit = WebDavMediaSource(
        config: const WebDavConfig(baseUrl: base, virtualRoot: r'Z:\自定义'),
        virtualRoot: r'Z:\动漫',
      );
      expect(explicit.virtualRoot, r'Z:\动漫');
      expect(explicit.mapLibraryPath(r'Z:\动漫\番剧甲\EP01.mkv').pathSegments, [
        'dav',
        '115',
        '动漫',
        '番剧甲',
        'EP01.mkv',
      ]);
    });

    test('字幕文件名匹配分级', () {
      const video =
          '[Sakurato] Koori no Jouheki [01][HEVC-10bit 1080P AAC][CHS&CHT].mkv';
      expect(
        WebDavMediaSource.subtitleMatchRank(
          video,
          '[Sakurato] Koori no Jouheki [01][HEVC-10bit 1080P AAC][CHS&CHT].chs.ass',
        ),
        2,
      );
      expect(
        WebDavMediaSource.subtitleMatchRank(video, 'other.mkv.ass'),
        isNull,
      );
      expect(WebDavMediaSource.subtitleMatchRank('EP01.mp4', 'EP01.ass'), 0);
    });

    test('discoverSubtitles 按匹配度排序并只保留同目录字幕', () async {
      final client = _FakeDavClient(config);
      final source = WebDavMediaSource(config: config, client: client);
      final dir = Uri.parse('http://192.168.1.10:5005/dav/%E6%AD%A3%E8%BF%BD/');
      client.entries = [
        WebDavEntry(
          name: 'video.ass',
          isCollection: false,
          url: dir.resolve('video.ass'),
        ),
        WebDavEntry(
          name: 'video.chs.ass',
          isCollection: false,
          url: dir.resolve('video.chs.ass'),
        ),
        WebDavEntry(
          name: 'other.srt',
          isCollection: false,
          url: dir.resolve('other.srt'),
        ),
        WebDavEntry(
          name: 'video.mkv',
          isCollection: false,
          url: dir.resolve('video.mkv'),
        ),
        WebDavEntry(
          name: 'subs',
          isCollection: true,
          url: dir.resolve('subs/'),
        ),
      ];
      final subs = await source.discoverSubtitles(r'Z:\正追\video.mkv');
      expect(subs.map((s) => s.name).toList(), ['video.ass', 'video.chs.ass']);
      expect(client.listCalls, 1);
    });
  });
}
