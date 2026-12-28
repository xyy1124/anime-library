import 'dart:convert';
import 'dart:io';

import 'package:anime_library/core/sync_config.dart';
import 'package:anime_library/core/webdav_connections.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('WebDavConnection', () {
    test('baseUrl：主机/端口/路径/HTTPS 组合与默认端口', () {
      const c = WebDavConnection(
        id: '1',
        name: 'openlist',
        host: '192.168.1.100',
        port: 5244,
        path: '/dav/115/',
        username: 'admin',
        password: 'secret',
      );
      expect(c.baseUrl, 'http://192.168.1.100:5244/dav/115/');
      expect(c.toConfig().baseUrl, c.baseUrl);
      expect(c.toConfig().username, 'admin');
      expect(c.toConfig().password, 'secret');

      const noPort = WebDavConnection(
        id: '2',
        name: 'nas',
        host: '192.168.1.10',
      );
      expect(noPort.baseUrl, 'http://192.168.1.10/dav/');

      const httpsDefault = WebDavConnection(
        id: '3',
        name: 'nas',
        host: 'nas.example',
        port: 443,
        path: 'webdav/115',
        https: true,
      );
      expect(httpsDefault.baseUrl, 'https://nas.example/webdav/115');

      const root = WebDavConnection(
        id: '4',
        name: 'root',
        host: 'nas.lan',
        port: 5005,
        path: '',
      );
      expect(root.baseUrl, 'http://nas.lan:5005/');
    });

    test('匿名访问时不向媒体源传递用户名与密码', () {
      const c = WebDavConnection(
        id: '1',
        name: 'guest',
        host: 'nas.lan',
        port: 5005,
        anonymous: true,
        username: 'admin',
        password: 'secret',
      );
      final cfg = c.toConfig();
      expect(cfg.username, isEmpty);
      expect(cfg.password, isEmpty);
      expect(cfg.isConfigured, isTrue);
    });

    test('parseHostField：从主机栏粘贴的完整地址/主机:端口自动拆分', () {
      final full = WebDavConnection.parseHostField(
        'http://192.168.1.100:5244/dav/115/',
      );
      expect(full.host, '192.168.1.100');
      expect(full.port, 5244);
      expect(full.path, '/dav/115/');
      expect(full.https, isFalse);

      final httpsHost = WebDavConnection.parseHostField(
        'https://nas.example/dav/',
      );
      expect(httpsHost.host, 'nas.example');
      expect(httpsHost.port, 0);
      expect(httpsHost.path, '/dav/');
      expect(httpsHost.https, isTrue);

      final hostPort = WebDavConnection.parseHostField('192.168.1.200:5288');
      expect(hostPort.host, '192.168.1.200');
      expect(hostPort.port, 5288);
      expect(hostPort.path, isNull);
      expect(hostPort.https, isNull);

      final hostPath = WebDavConnection.parseHostField(
        '192.168.1.200/dav/115/',
      );
      expect(hostPath.host, '192.168.1.200');
      expect(hostPath.path, '/dav/115/');

      final plain = WebDavConnection.parseHostField('192.168.1.200');
      expect(plain.host, '192.168.1.200');
      expect(plain.port, 0);
      expect(plain.path, isNull);

      final ipv6 = WebDavConnection.parseHostField('[fe80::1]:5244');
      expect(ipv6.host, '[fe80::1]');
      expect(ipv6.port, 5244);
    });

    test('JSON 往返与非法端口兜底', () {
      const c = WebDavConnection(
        id: 'c1',
        name: 'openlist',
        host: '192.168.1.100',
        port: 5244,
        path: '/dav/115/',
        username: 'admin',
        password: 'pw',
        https: true,
        allowSelfSigned: false,
      );
      final back = WebDavConnection.fromJson(
        jsonDecode(jsonEncode(c.toJson())) as Map<String, dynamic>,
      );
      expect(back.id, 'c1');
      expect(back.name, 'openlist');
      expect(back.host, '192.168.1.100');
      expect(back.port, 5244);
      expect(back.path, '/dav/115/');
      expect(back.username, 'admin');
      expect(back.password, 'pw');
      expect(back.https, isTrue);
      expect(back.allowSelfSigned, isFalse);

      final bad = WebDavConnection.fromJson({
        'id': 'x',
        'host': 'h',
        'port': 99999,
        'path': '',
      });
      expect(bad.port, 0);
      expect(bad.path, '/dav/');
    });

    test('virtualRoot：规范化、JSON 往返与旧配置迁移', () {
      const c = WebDavConnection(
        id: 'c1',
        name: 'openlist',
        host: '192.168.1.200',
        port: 5288,
        path: '/dav/115/动漫/',
        virtualRoot: r'z:/动漫/',
      );
      expect(c.toConfig().virtualRoot, r'Z:\动漫');
      final back = WebDavConnection.fromJson(
        jsonDecode(jsonEncode(c.toJson())) as Map<String, dynamic>,
      );
      expect(back.virtualRoot, r'Z:\动漫');
      expect(c.copyWith(virtualRoot: '').virtualRoot, '');
      final migrated = WebDavConnection.fromConfig(
        const WebDavConfig(
          baseUrl: 'http://192.168.1.200:5288/dav/115/动漫/',
          virtualRoot: r'Z:\动漫',
        ),
        id: 'default',
      );
      expect(migrated.virtualRoot, r'Z:\动漫');
      expect(
        WebDavConnection.fromJson({'id': 'x', 'host': 'h'}).virtualRoot,
        '',
      );
      expect(
        WebDavConnection.fromJson({
          'id': 'x',
          'host': 'h',
          'virtualRoot': 'bad',
        }).virtualRoot,
        '',
      );
    });
  });

  group('WebDavConnectionsStore', () {
    late Directory tmp;
    late String file;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('anime_webdav_conn_');
      file = p.join(tmp.path, 'webdav.json');
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('旧版单地址 webdav.json 自动迁移为一条「默认连接」', () {
      File(file).writeAsStringSync(
        jsonEncode({
          'version': 1,
          'baseUrl': 'http://192.168.1.200:5288/dav/115/动漫',
          'username': 'admin',
          'password': 'pw',
          'allowSelfSigned': true,
        }),
      );
      final store = WebDavConnectionsStore(file);
      expect(store.hasConnectionsFormat(), isFalse);
      final state = store.load();
      expect(state.connections, hasLength(1));
      final conn = state.connections.single;
      expect(conn.id, 'default');
      expect(conn.name, '默认连接');
      expect(conn.host, '192.168.1.200');
      expect(conn.port, 5288);
      expect(conn.path, '/dav/115/动漫');
      expect(conn.https, isFalse);
      expect(conn.anonymous, isFalse);
      expect(conn.username, 'admin');
      expect(conn.password, 'pw');
      expect(state.activeId, 'default');
      expect(conn.baseUrl, 'http://192.168.1.200:5288/dav/115/动漫');

      store.save(state);
      expect(store.hasConnectionsFormat(), isTrue);
      // 旧版读取路径仍能看到当前生效连接的 baseUrl。
      expect(
        WebDavConfigStore(file).load().baseUrl,
        'http://192.168.1.200:5288/dav/115/动漫',
      );
    });

    test('多连接保存、切换 activeId 与旧字段同步', () {
      final store = WebDavConnectionsStore(file);
      const lan = WebDavConnection(
        id: 'lan',
        name: '家里',
        host: '192.168.1.200',
        port: 5288,
        path: '/dav/115/动漫/',
        username: 'admin',
        password: 'pw1',
      );
      const remote = WebDavConnection(
        id: 'remote',
        name: '外出',
        host: '192.168.1.100',
        port: 5244,
        path: '/dav/115/',
        username: 'admin',
        password: 'pw2',
      );
      store.save(
        const WebDavConnectionsState(
          connections: [lan, remote],
          activeId: 'lan',
        ),
      );
      expect(
        WebDavConfigStore(file).load().baseUrl,
        'http://192.168.1.200:5288/dav/115/动漫/',
      );

      // 一键切换到外出连接
      store.save(
        const WebDavConnectionsState(
          connections: [lan, remote],
          activeId: 'remote',
        ),
      );
      final reloaded = store.load();
      expect(reloaded.connections, hasLength(2));
      expect(reloaded.activeId, 'remote');
      expect(reloaded.active?.name, '外出');
      expect(reloaded.active?.baseUrl, 'http://192.168.1.100:5244/dav/115/');
      expect(
        WebDavConfigStore(file).load().baseUrl,
        'http://192.168.1.100:5244/dav/115/',
      );

      // 旧版 saveSync 只更新当前字段，不丢多连接列表与 activeId。
      WebDavConfigStore(file).saveSync(
        const WebDavConfig(
          baseUrl: 'http://192.168.1.2:5005/dav/',
          username: '',
          password: '',
          allowSelfSigned: true,
          virtualRoot: r'Z:\动漫',
        ),
      );
      final map =
          jsonDecode(File(file).readAsStringSync()) as Map<String, dynamic>;
      expect(map['version'], 2);
      expect(map['activeId'], 'remote');
      expect((map['connections'] as List), hasLength(2));
      expect(map['baseUrl'], 'http://192.168.1.2:5005/dav/');
      expect(map['virtualRoot'], r'Z:\动漫');
      expect(WebDavConfigStore(file).load().virtualRoot, r'Z:\动漫');
    });

    test('多连接保存并保留各连接的 virtualRoot', () {
      final store = WebDavConnectionsStore(file);
      const lan = WebDavConnection(
        id: 'lan',
        name: '家里',
        host: '192.168.1.200',
        port: 5288,
        path: '/dav/115/动漫/',
        virtualRoot: r'Z:\动漫',
      );
      const remote = WebDavConnection(
        id: 'remote',
        name: '外出',
        host: '192.168.1.100',
        port: 5244,
        path: '/dav/115/',
      );
      store.save(
        const WebDavConnectionsState(
          connections: [lan, remote],
          activeId: 'lan',
        ),
      );
      final reloaded = store.load();
      expect(reloaded.connections.first.virtualRoot, r'Z:\动漫');
      expect(reloaded.connections.last.virtualRoot, '');
      expect(WebDavConfigStore(file).load().virtualRoot, r'Z:\动漫');
      store.save(
        const WebDavConnectionsState(
          connections: [lan, remote],
          activeId: 'remote',
        ),
      );
      expect(WebDavConfigStore(file).load().virtualRoot, '');
    });

    test('旧版匿名配置（无用户名密码）迁移为匿名访问', () {
      File(file).writeAsStringSync(
        jsonEncode({
          'baseUrl': 'http://192.168.1.10:5005/dav/',
          'username': '',
          'password': '',
        }),
      );
      final state = WebDavConnectionsStore(file).load();
      expect(state.connections.single.anonymous, isTrue);
      expect(state.active?.toConfig().username, isEmpty);
    });

    test('空文件与损坏内容返回空列表', () {
      final store = WebDavConnectionsStore(file);
      expect(store.load().connections, isEmpty);
      File(file).writeAsStringSync('{broken');
      expect(store.load().connections, isEmpty);
    });
  });
}
