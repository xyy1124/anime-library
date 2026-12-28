import 'dart:convert';
import 'dart:io';

import 'package:anime_library/data/json_store.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../tool/parity_check.dart' show compareJson;
import 'helpers/oracle_runner.dart';

String w(String a, [String? b, String? c, String? d]) {
  var out = a;
  for (final part in [b, c, d]) {
    if (part != null) out = p.windows.join(out, part);
  }
  return out;
}

Map<String, String> envFor(
  String home, {
  Map<String, String> extra = const {},
}) => {
  'ANIME_LIBRARY_HOME': home,
  'BANGUMI_TOKEN': '',
  'ANIME_LIBRARY_PORT': '',
  ...extra,
};

class PortableFixture {
  PortableFixture(this.home);

  final String home;
  String get data => w(home, 'data');
  String get oldRoot => w(home, '旧媒体');
  String get newRoot => w(home, '新媒体');
  String get oldDir => w(oldRoot, '番剧甲');
  String get newDir => w(newRoot, '番剧甲');
  String get oldFile => w(oldDir, '01.mkv');
  String get newFile => w(newDir, '01.mkv');
  String get oldId => sha1Hex(oldDir).substring(0, 12);
  String get newId => sha1Hex(newDir).substring(0, 12);

  static PortableFixture create(Directory base) {
    final fx = PortableFixture(p.windows.normalize(base.path));
    fx.createFiles();
    return fx;
  }

  void put(String name, Object value) {
    final f = File(w(data, name));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(jsonEncode(value));
  }

  Map<String, dynamic> readJson(String name) =>
      jsonDecode(File(w(data, name)).readAsStringSync())
          as Map<String, dynamic>;

  List<int> readBytes(String name) => File(w(data, name)).readAsBytesSync();

  void createFiles() {
    Directory(data).createSync(recursive: true);
    Directory(newDir).createSync(recursive: true);
    File(newFile).writeAsStringSync('test');
    put('settings.json', {
      'mpv': '',
      'bangumiToken': 'test-private-token',
      'proxy': '',
      'autoSync': false,
      'roots': [
        {'id': 'root-a', 'name': '收藏', 'path': oldRoot, 'tag': '正剧'},
      ],
    });
    put('library.json', {
      'generated': 1700000000000,
      'stats': {'shows': 1},
      'shows': [
        {
          'id': oldId,
          'title': '番剧甲',
          'dir': oldDir,
          'root': '收藏',
          'tag': '正剧',
          'episodes': [
            {'path': oldFile, 'file': '01.mkv', 'num': 1},
          ],
        },
      ],
    });
    put('meta.json', {
      oldId: {'title': '番剧甲', 'bgmId': 123456, 'cover': 'saved.jpg'},
      '$oldId#S2': {'title': '第二季'},
    });
    put('progress.json', {
      oldFile: {'d': 1440, 'p': 600, 't': 12345, 'done': false, 'plays': 2},
    });
    put('durations.json', {oldFile: 1440});
  }
}

Map<String, dynamic> portablePayload(
  Map<String, dynamic> view,
  String newRootPath,
) {
  final payload = Map<String, dynamic>.from(view);
  final roots = [
    for (final r in view['roots'] as List) Map<String, dynamic>.from(r as Map),
  ];
  roots[0]['path'] = newRootPath;
  payload['roots'] = roots;
  payload['mpv'] = '';
  payload['proxy'] = '';
  payload['autoSync'] = false;
  payload['reusePlayer'] = true;
  payload['autoNext'] = true;
  return payload;
}

Map<String, dynamic> baseInput({
  List<Map<String, dynamic>>? roots,
  Object? mpv = '',
  Object? proxy = '',
  Object? autoSync = false,
  Object? reusePlayer = true,
  Object? autoNext = true,
  Object? danmakuPrefetch,
  Object? bangumiToken,
  Object? clearToken,
}) => {
  'roots': roots ?? <Map<String, dynamic>>[],
  'mpv': mpv,
  'proxy': proxy,
  'autoSync': autoSync,
  'reusePlayer': reusePlayer,
  'autoNext': autoNext,
  'danmakuPrefetch': ?danmakuPrefetch,
  'bangumiToken': ?bangumiToken,
  'clearToken': ?clearToken,
};

void main() {
  late Directory tempBase;

  setUp(
    () =>
        tempBase = Directory.systemTemp.createTempSync('anime_settings_test_'),
  );
  tearDown(() {
    try {
      tempBase.deleteSync(recursive: true);
    } catch (_) {}
  });

  Directory newHome([String name = 'home']) {
    final d = Directory(w(p.windows.normalize(tempBase.path), name));
    d.createSync(recursive: true);
    return d;
  }

  group('portable.cjs 场景移植', () {
    test('首次运行脱敏；保存时迁移 ID/关联/进度并备份，媒体文件不动', () {
      final fx = PortableFixture.create(newHome());
      final svc = SettingsService(fx.home, environment: envFor(fx.home));

      final settings = svc.view();
      expect(settings['tokenConfigured'], isTrue);
      expect(jsonEncode(settings).contains('test-private-token'), isFalse);
      expect((settings['roots'] as List)[0]['available'], isFalse);
      expect(settings['version'], '1.0.2-portable');
      expect(settings['mpv'], '');
      expect(settings['mpvOk'], isFalse);
      expect(settings['proxy'], '');
      expect(settings['autoSync'], isFalse);
      expect(settings['reusePlayer'], isTrue);
      expect(settings['autoNext'], isTrue);
      expect(settings['danmakuPrefetch'], isTrue);
      expect(settings['appDir'], fx.home);
      expect(settings['setupNeeded'], isTrue);
      expect((settings['roots'] as List)[0]['path'], fx.oldRoot);
      expect((settings['roots'] as List)[0]['tag'], '正剧');

      final payload = portablePayload(settings, fx.newRoot);
      final saved = svc.save(payload);
      expect(saved.migratedShows, 1);
      expect(saved.backup, isNotNull);
      expect(
        RegExp(r'^data[\\/]backups[\\/][^\\/]+$').hasMatch(saved.backup!),
        isTrue,
      );
      expect(
        saved.backup!.startsWith('data${p.windows.separator}backups'),
        isTrue,
      );

      final lib = fx.readJson('library.json');
      final meta = fx.readJson('meta.json');
      final progress = fx.readJson('progress.json');
      final durations = fx.readJson('durations.json');
      final stored = fx.readJson('settings.json');
      final shows = (lib['shows'] as List).cast<Map>();
      expect(shows[0]['id'], fx.newId);
      expect((shows[0]['episodes'] as List)[0]['path'], fx.newFile);
      expect(shows[0]['dir'], fx.newDir);
      expect(shows[0]['root'], '收藏');
      expect(shows[0]['tag'], '正剧');
      expect(meta[fx.newId]['bgmId'], 123456);
      expect(meta['${fx.newId}#S2']['title'], '第二季');
      expect(meta.containsKey(fx.oldId), isFalse);
      expect(progress[fx.newFile]['p'], 600);
      expect(progress.containsKey(fx.oldFile), isFalse);
      expect(durations[fx.newFile], 1440);
      expect(File(fx.newFile).readAsStringSync(), 'test');
      expect(stored['version'], 1);
      expect(stored['bangumiToken'], 'test-private-token');
      expect((stored['roots'] as List)[0]['path'], fx.newRoot);
      expect(stored['autoSync'], false);
      expect(stored['reusePlayer'], true);
      expect(stored['autoNext'], true);
      expect(stored['danmakuPrefetch'], true);

      final backupDir = w(fx.home, saved.backup!);
      for (final name in const [
        'library.json',
        'meta.json',
        'progress.json',
        'durations.json',
        'settings.json',
      ]) {
        expect(File(w(backupDir, name)).existsSync(), isTrue, reason: name);
      }
      final backupLib = jsonDecode(
        File(w(backupDir, 'library.json')).readAsStringSync(),
      ) as Map;
      expect((backupLib['shows'] as List)[0]['id'], fx.oldId);
      final backupSettings = jsonDecode(
        File(w(backupDir, 'settings.json')).readAsStringSync(),
      ) as Map;
      expect(backupSettings['roots'][0]['path'], fx.oldRoot);

      // 重新读取：新路径已可用
      final svc2 = SettingsService(fx.home, environment: envFor(fx.home));
      final view2 = svc2.view();
      expect((view2['roots'] as List)[0]['available'], isTrue);
      expect(view2['mpvOk'], isFalse);
      expect(view2['setupNeeded'], isTrue);
      expect(jsonEncode(view2).contains('test-private-token'), isFalse);

      // 重复目录 → 校验失败且不改动任何文件
      final beforeSettings = fx.readBytes('settings.json');
      final beforeLib = fx.readBytes('library.json');
      expect(
        () => svc2.save({
          ...payload,
          'roots': [
            (payload['roots'] as List)[0],
            (payload['roots'] as List)[0],
          ],
        }),
        throwsA(
          isA<SettingsException>().having(
            (e) => e.message,
            'message',
            '目录名称和路径不能重复',
          ),
        ),
      );
      expect(fx.readBytes('settings.json'), beforeSettings);
      expect(fx.readBytes('library.json'), beforeLib);
    });

    test('load 解析 mpv 相关路径与默认值', () {
      final home = newHome().path;
      final fx = PortableFixture(home);
      fx.createFiles();
      final svc = SettingsService(home, environment: envFor(home));

      var cfg = svc.load();
      expect(cfg.mpv, '');
      final parent = p.windows.dirname(home);
      expect(cfg.progressFile, w(home, 'data', 'progress.json'));
      expect(cfg.durations, w(home, 'data', 'durations.json'));
      expect(
        cfg.legacyProgressFile,
        w(
          parent,
          'portable_config',
          'script-data',
          'anime_library_progress.json',
        ),
      );
      expect(
        cfg.watchHistory,
        w(parent, 'portable_config', 'script-data', 'watch_history.jsonl'),
      );
      expect(
        cfg.watchLater,
        w(parent, 'portable_config', '_cache', 'watch_later'),
      );
      expect(cfg.port, 8788);
      expect(cfg.proxy, '');
      expect(cfg.bangumiToken, 'test-private-token');
      expect(cfg.autoSync, false);
      expect(cfg.reusePlayer, true);
      expect(cfg.autoNext, true);
      expect(cfg.danmakuPrefetch, true);
      expect(cfg.roots.single.path, fx.oldRoot);
      expect(cfg.roots.single.id, 'root-a');

      // 设置 mpv 后：相关路径移到 <mpv 目录>/portable_config
      final mpvDir = w(home, 'mpv');
      Directory(mpvDir).createSync(recursive: true);
      final mpvFile = w(mpvDir, 'mpv.exe');
      File(mpvFile).writeAsStringSync('x');
      final saved = svc.save({...svc.view(), 'mpv': mpvFile});
      expect(saved.migratedShows, 0);
      expect(svc.view()['mpvOk'], isTrue);
      expect(svc.view()['setupNeeded'], isFalse);
      cfg = svc.load();
      expect(cfg.mpv, mpvFile);
      expect(
        cfg.legacyProgressFile,
        w(
          mpvDir,
          'portable_config',
          'script-data',
          'anime_library_progress.json',
        ),
      );
      expect(
        cfg.watchLater,
        w(mpvDir, 'portable_config', '_cache', 'watch_later'),
      );
    });
  });

  group('validate 与视图细节', () {
    test('校验错误信息与规范化', () {
      final home = newHome().path;
      final svc = SettingsService(home, environment: envFor(home));
      expect(
        () => svc.validate(null),
        throwsA(
          isA<SettingsException>().having(
            (e) => e.message,
            'msg',
            '请至少保留目录列表（可以为空）',
          ),
        ),
      );
      expect(
        () => svc.validate({'roots': 'x'}),
        throwsA(
          isA<SettingsException>().having(
            (e) => e.message,
            'msg',
            '请至少保留目录列表（可以为空）',
          ),
        ),
      );
      expect(
        () => svc.validate({
          'roots': [
            for (var i = 0; i < 51; i++) {'name': 'n$i', 'path': 'p$i'},
          ],
        }),
        throwsA(
          isA<SettingsException>().having((e) => e.message, 'msg', '目录数量超过 50'),
        ),
      );
      for (final bad in [
        {'name': '', 'path': 'E:\\x'},
        {'name': 'n', 'path': ' '},
        {'name': 'a\nb', 'path': 'E:\\x'},
        {'name': 'n', 'path': 'E:\\x\u0000y'},
      ]) {
        expect(
          () => svc.validate({
            'roots': [bad],
          }),
          throwsA(
            isA<SettingsException>().having(
              (e) => e.message,
              'msg',
              '每个目录都需要名称和有效路径',
            ),
          ),
          reason: '$bad',
        );
      }
      expect(
        () => svc.validate({
          'roots': [
            {'name': '同名', 'path': 'E:\\a'},
            {'name': '同名', 'path': 'E:\\b'},
          ],
        }),
        throwsA(
          isA<SettingsException>().having(
            (e) => e.message,
            'msg',
            '目录名称和路径不能重复',
          ),
        ),
      );
      expect(
        () => svc.validate({
          'roots': [
            {'name': 'a', 'path': 'E:\\a\\..\\data\\media'},
            {'name': 'b', 'path': 'e:/data/media'},
          ],
        }),
        throwsA(
          isA<SettingsException>().having(
            (e) => e.message,
            'msg',
            '目录名称和路径不能重复',
          ),
        ),
      );
      expect(
        () => svc.validate({
          'roots': [
            {'id': 'dup', 'name': 'a', 'path': 'E:\\a'},
            {'id': 'dup', 'name': 'b', 'path': 'E:\\b'},
          ],
        }),
        throwsA(
          isA<SettingsException>().having((e) => e.message, 'msg', '目录标识重复'),
        ),
      );
      for (final badMpv in [
        'C:\\x\\vlc.exe',
        'C:\\x\\mpv.exe.bak',
        'mpv.exe\nextra',
      ]) {
        expect(
          () => svc.validate(baseInput(mpv: badMpv)),
          throwsA(
            isA<SettingsException>().having(
              (e) => e.message,
              'msg',
              '请选择 mpv.exe 或 mpv.com',
            ),
          ),
          reason: badMpv,
        );
      }
      for (final badProxy in [
        'ftp://127.0.0.1:7890',
        'http://a b',
        '127.0.0.1:7890',
      ]) {
        expect(
          () => svc.validate(baseInput(proxy: badProxy)),
          throwsA(
            isA<SettingsException>().having(
              (e) => e.message,
              'msg',
              '代理应为 http://127.0.0.1:7890 这样的地址，或留空',
            ),
          ),
          reason: badProxy,
        );
      }

      final resolved = svc.validate(
        baseInput(
          roots: [
            {'name': '  收藏  ', 'path': '  media\\a  ', 'tag': '  '},
            {'name': 'B', 'path': 'E:\\b', 'tag': ' 季度 ', 'id': 'custom'},
          ],
          mpv: '  C:\\tools\\MPV.EXE  ',
          proxy: ' https://proxy.local:8080 ',
          autoSync: true,
          reusePlayer: false,
          autoNext: 1,
          danmakuPrefetch: false,
        ),
      );
      final roots = (resolved['roots'] as List).cast<Map>();
      expect(roots[0]['name'], '收藏');
      expect(roots[0]['path'], 'media\\a');
      expect(roots[0]['tag'], '正剧');
      expect(
        roots[0]['id'],
        sha1Hex(svc.resolvePath('media\\a').toLowerCase()).substring(0, 12),
      );
      expect(roots[1], {
        'id': 'custom',
        'name': 'B',
        'path': 'E:\\b',
        'tag': '季度',
      });
      expect(resolved['mpv'], 'C:\\tools\\MPV.EXE');
      expect(resolved['proxy'], 'https://proxy.local:8080');
      expect(resolved['version'], 1);
      expect(resolved['autoSync'], true);
      expect(resolved['reusePlayer'], false);
      expect(resolved['autoNext'], true);
      expect(resolved['danmakuPrefetch'], false);

      // 缺省布尔值：autoSync 等变 false；danmakuPrefetch 回退 raw 再默认 true
      final minimal = svc.validate({'roots': []});
      expect(minimal['autoSync'], false);
      expect(minimal['reusePlayer'], false);
      expect(minimal['autoNext'], false);
      expect(minimal['danmakuPrefetch'], true);
      expect(minimal['proxy'], '');
      expect(minimal['mpv'], '');
    });

    test('令牌只写不读：保留/更新/清除', () {
      final home = newHome().path;
      final fx = PortableFixture(home);
      fx.createFiles();
      final svc = SettingsService(home, environment: envFor(home));
      final base = portablePayload(svc.view(), fx.newRoot);

      // 不传 bangumiToken → 保留原值
      var stored = svc.validate({...base});
      expect(stored['bangumiToken'], 'test-private-token');

      // 空字符串/空白 → 保留
      stored = svc.validate({...base, 'bangumiToken': '   '});
      expect(stored['bangumiToken'], 'test-private-token');

      // 新值 → 覆盖（并 trim）
      stored = svc.validate({...base, 'bangumiToken': '  new-token  '});
      expect(stored['bangumiToken'], 'new-token');

      // clearToken 优先于 bangumiToken
      stored = svc.validate({
        ...base,
        'bangumiToken': 'new-token',
        'clearToken': true,
      });
      expect(stored['bangumiToken'], '');

      final saved = svc.save({...base, 'clearToken': true});
      expect(saved.migratedShows, 1);
      expect(fx.readJson('settings.json').containsKey('bangumiToken'), isTrue);
      expect(fx.readJson('settings.json')['bangumiToken'], '');
      expect(svc.view()['tokenConfigured'], isFalse);
      // 视图和错误信息里都不会出现任何令牌明文
      expect(jsonEncode(svc.view()).contains('new-token'), isFalse);
    });

    test('环境变量覆盖端口与令牌；代理默认值', () {
      final home = newHome().path;
      final fx = PortableFixture(home);
      fx.createFiles();
      final fxRaw = fx.readJson('settings.json');
      fxRaw.remove('proxy');
      fx.put('settings.json', fxRaw);

      final svc = SettingsService(
        home,
        environment: envFor(
          home,
          extra: {'ANIME_LIBRARY_PORT': '9999', 'BANGUMI_TOKEN': 'env-token'},
        ),
      );
      final cfg = svc.load();
      expect(cfg.port, 9999);
      expect(cfg.bangumiToken, 'env-token');
      expect(cfg.proxy, 'http://127.0.0.1:7890');
      expect(svc.view()['tokenConfigured'], isTrue);
      expect(jsonEncode(svc.view()).contains('env-token'), isFalse);

      final svc0 = SettingsService(
        home,
        environment: envFor(home, extra: {'ANIME_LIBRARY_PORT': '0'}),
      );
      expect(svc0.load().port, 0);

      final svcRaw = SettingsService(home, environment: envFor(home));
      expect(svcRaw.load().port, 8788);
      expect(svcRaw.load().bangumiToken, 'test-private-token');
    });

    test('根目录重命名（路径不变）更新条目的 root/tag；移除根目录不迁移', () {
      final home = newHome().path;
      final fx = PortableFixture(home);
      fx.createFiles();
      final svc = SettingsService(home, environment: envFor(home));
      final payload = portablePayload(svc.view(), fx.oldRoot);
      payload['roots'] = [
        {'id': 'root-a', 'name': '新收藏', 'path': fx.oldRoot, 'tag': '在看'},
      ];
      final saved = svc.save(payload);
      expect(saved.migratedShows, 0);
      expect(saved.backup, isNotNull);
      final lib = fx.readJson('library.json');
      final show = (lib['shows'] as List)[0] as Map;
      expect(show['id'], fx.oldId);
      expect(show['dir'], fx.oldDir);
      expect(show['root'], '新收藏');
      expect(show['tag'], '在看');
      expect(fx.readJson('meta.json')[fx.oldId]['bgmId'], 123456);

      // 根目录换成新 id：没有任何映射 → 数据文件不迁移
      final fx2 = PortableFixture.create(
        Directory(w(p.windows.normalize(home), 'second')),
      );
      final svc2 = SettingsService(fx2.home, environment: envFor(fx2.home));
      final libBytesBefore = fx2.readBytes('library.json');
      final payload2 = portablePayload(svc2.view(), fx2.newRoot);
      payload2['roots'] = [
        {'id': 'brand-new', 'name': '收藏', 'path': fx2.newRoot, 'tag': '正剧'},
      ];
      final saved2 = svc2.save(payload2);
      expect(saved2.migratedShows, 0);
      expect(fx2.readBytes('library.json'), libBytesBefore);
      // 备份里只有 settings.json
      final backupDir = w(fx2.home, saved2.backup!);
      final names = Directory(backupDir)
          .listSync()
          .map((e) => p.basename(e.path))
          .toList();
      expect(names, ['settings.json']);
    });

    test('空环境首次保存：无备份、创建 settings.json；偏好布尔值持久化', () {
      final home = newHome().path;
      final svc = SettingsService(home, environment: envFor(home));
      final view0 = svc.view();
      expect(view0['roots'], isEmpty);
      expect(view0['setupNeeded'], isTrue);
      expect(view0['tokenConfigured'], isFalse);
      expect(view0['proxy'], 'http://127.0.0.1:7890');

      final saved = svc.save(baseInput(danmakuPrefetch: false));
      expect(saved.backup, isNull);
      expect(saved.migratedShows, 0);
      final stored = jsonDecode(
        File(w(home, 'data', 'settings.json')).readAsStringSync(),
      ) as Map;
      expect(stored['danmakuPrefetch'], false);
      expect(stored['roots'], isEmpty);
      expect(stored['proxy'], '');

      final view1 = svc.view();
      expect(view1['danmakuPrefetch'], false);
      expect(view1['setupNeeded'], isTrue);
      final svc2 = SettingsService(home, environment: envFor(home));
      expect(svc2.view()['danmakuPrefetch'], false);
      // 后续保存不传 danmakuPrefetch → 继承 raw 的 false
      final next = svc2.validate({'roots': []});
      expect(next['danmakuPrefetch'], false);
    });
  });

  group('与旧版 config.js 逐场景对照', () {
    Map<String, dynamic> snapshotJson(String home) {
      final out = <String, dynamic>{};
      final files = <String, dynamic>{};
      for (final name in const [
        'settings.json',
        'library.json',
        'meta.json',
        'progress.json',
        'durations.json',
      ]) {
        final f = File(w(home, 'data', name));
        if (f.existsSync()) files[name] = jsonDecode(f.readAsStringSync());
      }
      out['files'] = files;
      final backups = <dynamic>[];
      final bdir = Directory(w(home, 'data', 'backups'));
      if (bdir.existsSync()) {
        final dirs = bdir.listSync().whereType<Directory>().toList()
          ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
        for (final d in dirs) {
          final fm = <String, dynamic>{};
          final fs = d.listSync().whereType<File>().toList()
            ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
          for (final f in fs) {
            fm[p.basename(f.path)] = jsonDecode(f.readAsStringSync());
          }
          backups.add(fm);
        }
      }
      out['backups'] = backups;
      return out;
    }

    void compareJsonOrFail(Object? actual, Object? expected, String label) {
      final diffs = <String>[];
      final cnt = compareJson(actual, expected, r'$', diffs);
      expect(cnt, 0, reason: '$label diffs:\n${diffs.join('\n')}');
    }

    Map<String, dynamic> normalizeResult(
      Map<String, dynamic> result,
      String home, {
      bool isSave = false,
    }) {
      final copy = jsonDecode(jsonEncode(result)) as Map<String, dynamic>;
      if (isSave && copy['ok'] == true) {
        final value = copy['value'] as Map;
        if (value['backup'] != null) {
          final backupRel = '${value['backup']}';
          expect(
            RegExp(r'^data[\\/]backups[\\/][^\\/]+$').hasMatch(backupRel),
            isTrue,
            reason: 'backup path: $backupRel',
          );
          expect(Directory(w(home, backupRel)).existsSync(), isTrue);
          value['backup'] = '<backup>';
        }
      }
      return copy;
    }

    /// 在同一个 home 路径上先后跑旧版与 Dart（每次前重置 fixture），
    /// 这样依赖绝对路径的哈希 id 也完全一致。
    Future<void> scenario(
      String name, {
      required void Function(String home) setup,
      required String action,
      Object? Function(String home)? payload,
      bool viewAfter = false,
      Map<String, String> envOverrides = const {},
    }) async {
      final home = p.windows.normalize(newHome(name).path);

      void reset() {
        if (Directory(home).existsSync()) {
          Directory(home).deleteSync(recursive: true);
        }
        Directory(home).createSync(recursive: true);
        setup(home);
      }

      Map<String, dynamic> runLegacyAction() {
        final res = oracleSettingsAction(
          home,
          action,
          action == 'view' ? null : payload?.call(home),
          envOverrides: envOverrides,
        );
        return normalizeResult(res, home, isSave: action == 'save');
      }

      Map<String, dynamic> runDartAction() {
        final svc = SettingsService(
          home,
          environment: envFor(home, extra: envOverrides),
        );
        try {
          if (action == 'view') {
            final view = svc.view();
            // 弹弹play 账号是 Flutter 版新增扩展，旧版 config.js 没有这两个字段。
            view.remove('dandanAccount');
            view.remove('dandanConfigured');
            return {'ok': true, 'value': view};
          }
          final input = (payload?.call(home) as Map?)?.cast<String, dynamic>();
          if (action == 'validate') {
            return {'ok': true, 'value': svc.validate(input)};
          }
          final saved = svc.save(input);
          return normalizeResult(
            {'ok': true, 'value': saved.toJson()},
            home,
            isSave: true,
          );
        } catch (e) {
          return {
            'ok': false,
            'error': e is SettingsException ? e.message : '$e',
          };
        }
      }

      reset();
      final legacyResult = runLegacyAction();
      final legacySnap = snapshotJson(home);
      Map<String, dynamic>? legacyViewAfter;
      if (viewAfter) {
        legacyViewAfter = normalizeResult(
          oracleSettingsAction(home, 'view', null, envOverrides: envOverrides),
          home,
        );
      }

      reset();
      final dartResult = runDartAction();
      final dartSnap = snapshotJson(home);
      Map<String, dynamic>? dartViewAfter;
      if (viewAfter) {
        final viewAfter = SettingsService(
          home,
          environment: envFor(home, extra: envOverrides),
        ).view();
        viewAfter.remove('dandanAccount');
        viewAfter.remove('dandanConfigured');
        dartViewAfter = normalizeResult({'ok': true, 'value': viewAfter}, home);
      }

      compareJsonOrFail(dartResult, legacyResult, '$name result');
      compareJsonOrFail(dartSnap, legacySnap, '$name disk');
      if (viewAfter) {
        compareJsonOrFail(dartViewAfter, legacyViewAfter, '$name viewAfter');
      }
    }

    Map<String, dynamic> fixturePayload(
      String home,
      void Function(Map<String, dynamic> p, String home) tweak,
    ) {
      final svc = SettingsService(home, environment: envFor(home));
      final p0 = portablePayload(svc.view(), w(home, '新媒体'));
      tweak(p0, home);
      return p0;
    }

    void portableSetup(String home) => PortableFixture(home).createFiles();

    test('view（空环境、便携环境、环境变量令牌）', () async {
      await scenario('view-empty', setup: (_) {}, action: 'view');
      await scenario('view-portable', setup: portableSetup, action: 'view');
      await scenario(
        'view-env',
        setup: portableSetup,
        action: 'view',
        envOverrides: {'BANGUMI_TOKEN': 'env-secret'},
      );
    });

    test('validate（合法与非法输入）', () async {
      final cases = <String, Object? Function(String home)>{
        'portable': (h) => fixturePayload(h, (p, home) {}),
        'dup name': (h) => fixturePayload(h, (p, home) {
          p['roots'] = [
            (p['roots'] as List)[0],
            {'id': 'other', 'name': '收藏', 'path': r'E:\other', 'tag': '正剧'},
          ];
        }),
        'dup path': (h) => fixturePayload(h, (p, home) {
          p['roots'] = [
            {'id': 'a', 'name': '甲', 'path': r'E:\x\..\media'},
            {'id': 'b', 'name': '乙', 'path': r'e:/media'},
          ];
        }),
        'dup id': (h) => {
          'roots': [
            {'id': 'same', 'name': 'a', 'path': r'E:\a'},
            {'id': 'same', 'name': 'b', 'path': r'E:\b'},
          ],
        },
        'bad mpv': (h) => fixturePayload(h, (p, home) {
          p['mpv'] = r'C:\x\vlc.exe';
        }),
        'bad proxy': (h) => fixturePayload(h, (p, home) {
          p['proxy'] = 'ftp://x';
        }),
        'no roots': (h) => {'roots': 'x'},
        'empty name': (h) => {
          'roots': [
            {'name': ' ', 'path': r'E:\a'},
          ],
        },
        'newline name': (h) => {
          'roots': [
            {'name': 'a\nb', 'path': r'E:\a'},
          ],
        },
        'too many roots': (h) => {
          'roots': [
            for (var i = 0; i < 51; i++)
              {'id': 'r$i', 'name': 'n$i', 'path': 'p$i'},
          ],
        },
        'danmaku false': (h) => fixturePayload(h, (p, home) {
          p['danmakuPrefetch'] = false;
        }),
        'danmaku omitted': (h) => fixturePayload(h, (p, home) {
          p.remove('danmakuPrefetch');
        }),
        'token trim': (h) => fixturePayload(h, (p, home) {
          p['bangumiToken'] = '  abc  ';
        }),
        'clear token': (h) => fixturePayload(h, (p, home) {
          p['bangumiToken'] = 'abc';
          p['clearToken'] = true;
        }),
        'bools absent': (h) => {'roots': []},
        'relative path': (h) => baseInput(
          roots: [
            {'id': 'rel', 'name': '相对', 'path': r'media\sub', 'tag': ' '},
          ],
          mpv: '',
          proxy: 'http://127.0.0.1:7890',
        ),
      };
      for (final entry in cases.entries) {
        await scenario(
          'validate-${entry.key}',
          setup: portableSetup,
          action: 'validate',
          payload: entry.value,
        );
      }
    });

    test('save（目录迁移、改名、替换根、mpv、首次保存）', () async {
      await scenario(
        'save-relocate',
        setup: portableSetup,
        action: 'save',
        payload: (h) => fixturePayload(h, (p, home) {}),
        viewAfter: true,
      );
      await scenario(
        'save-rename',
        setup: portableSetup,
        action: 'save',
        payload: (h) => fixturePayload(h, (p, home) {
          p['roots'] = [
            {
              'id': 'root-a',
              'name': '新收藏',
              'path': w(home, '旧媒体'),
              'tag': '在看',
            },
          ];
          p['clearToken'] = true;
        }),
        viewAfter: true,
      );
      await scenario(
        'save-replace-root',
        setup: portableSetup,
        action: 'save',
        payload: (h) => fixturePayload(h, (p, home) {
          p['roots'] = [
            {
              'id': 'brand-new',
              'name': '收藏',
              'path': w(home, '新媒体'),
              'tag': '正剧',
            },
          ];
        }),
        viewAfter: true,
      );
      await scenario(
        'save-mpv',
        setup: (h) {
          PortableFixture(h).createFiles();
          Directory(w(h, 'mpv')).createSync(recursive: true);
          File(w(h, 'mpv', 'mpv.exe')).writeAsStringSync('x');
        },
        action: 'save',
        payload: (h) => fixturePayload(h, (p, home) {
          p['mpv'] = w(home, 'mpv', 'mpv.exe');
          p['proxy'] = 'http://127.0.0.1:7890';
        }),
        viewAfter: true,
      );
      await scenario(
        'save-first',
        setup: (_) {},
        action: 'save',
        payload: (h) => baseInput(
          roots: [
            {'id': 'r1', 'name': '目录', 'path': 'media', 'tag': ''},
          ],
          danmakuPrefetch: false,
          bangumiToken: ' abc ',
        ),
        viewAfter: true,
      );
    });
  });
}
