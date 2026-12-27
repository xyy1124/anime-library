import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anime_library/app.dart';
import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/data/api/backend.dart';
import 'package:anime_library/data/network/http_transport.dart';
import 'package:anime_library/data/player/external_mpv_service.dart';
import 'package:anime_library/data/player/mpv_pipe.dart';
import 'package:anime_library/data/player/mpv_window.dart';
import 'package:anime_library/data/repository/library_repository.dart';
import 'package:anime_library/data/scanning/scanner.dart' show RootConfig;
import 'package:anime_library/services/window_service.dart';
import 'package:anime_library/state/app_paths_provider.dart';
import 'package:anime_library/state/backend_providers.dart';
import 'package:anime_library/state/library_providers.dart';
import 'package:anime_library/state/player_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'fake_transport.dart';

/// 1×1 透明 PNG（用于封面文件，避免 Image.file 解码失败）。
final List<int> kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

/// 一集磁盘 JSON（library.json 的 episodes 元素）。
Map<String, dynamic> epJson(
  String dir,
  String file, {
  num? num,
  String? name,
}) => {
  'path': p.windows.join(dir, file),
  'file': file,
  'name': name ?? file,
  'num': num,
  'start': 0,
  'duration': 0,
  'percent': null,
  'watched': false,
  'finished': false,
  'at': null,
  'plays': 0,
  'source': null,
};

/// 临时数据根目录 + 标准测试文库夹具。
class TestHome {
  TestHome(this.dir)
    : rootA = p.join(dir.path, 'Anime', '新番'),
      rootB = p.join(dir.path, 'Anime', '旧番');

  final Directory dir;
  final String rootA;
  final String rootB;

  String get frierenDir => p.join(rootA, '葬送的芙莉莲');
  String get attackDir => p.join(rootB, '进击的巨人 最终季');
  String get unknownDir => p.join(rootB, '未识别的日常番');
  String get newShowDir => p.join(rootA, '新番示例 第二季');

  AppPaths get paths => AppPaths(dir.path);

  static TestHome create() {
    final d = Directory.systemTemp.createTempSync('anime_lib_ui_');
    final home = TestHome(d);
    Directory(home.paths.dataDir).createSync(recursive: true);
    Directory(home.paths.coversDir).createSync(recursive: true);
    return home;
  }

  Future<void> dispose() async {
    for (var i = 0; i < 8; i++) {
      if (!dir.existsSync()) return;
      try {
        dir.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        // Windows 上仓库的文件监听句柄释放稍有延迟，稍等重试。
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
    }
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  }

  void writeJsonFile(String path, Object? value) => putJson(path, value);

  void writeCover(String name) {
    final f = File(p.join(paths.coversDir, name));
    f.writeAsBytesSync(kTinyPng);
  }

  void touchVideo(String dir, String file) {
    final f = File(p.windows.join(dir, file));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync('video');
  }

  /// 写入 4 部番剧的标准文库、元数据、收藏与进度：
  /// - frieren：新番，12 正片 + 1 OVA，看到第 9 集（41.67%），Bangumi 在看
  /// - attack：旧番，4 正片，看到第 3 集（35.7%），Bangumi 看过
  /// - unknown：旧番，2 正片未看，未匹配且名字待确认
  /// - newshow：新番，12 正片未看，Bangumi 想看（2025 年 1 月）
  void seedStandard({
    Map<String, Object?> settingsExtra = const {},
    bool settingsRoots = true,
    String? mpvPath,
  }) {
    final frierenEps = <Map<String, dynamic>>[
      for (var i = 1; i <= 12; i++)
        epJson(frierenDir, 'EP${i.toString().padLeft(2, '0')}.mp4', num: i),
      epJson(frierenDir, 'Show OVA 01.mkv', num: 1, name: 'OVA 01.mkv'),
    ];
    final attackEps = <Map<String, dynamic>>[
      for (var i = 1; i <= 4; i++)
        epJson(attackDir, 'EP${i.toString().padLeft(2, '0')}.mp4', num: i),
    ];
    final unknownEps = <Map<String, dynamic>>[
      epJson(unknownDir, 'EP01.mp4', num: 1),
      epJson(unknownDir, 'EP02.mp4', num: 2),
    ];
    final newShowEps = <Map<String, dynamic>>[
      for (var i = 1; i <= 12; i++)
        epJson(newShowDir, 'EP${i.toString().padLeft(2, '0')}.mp4', num: i),
    ];
    final shows = [
      {
        'id': 'frieren',
        'title': '葬送的芙莉莲',
        'dir': frierenDir,
        'tag': '新番',
        'root': rootA,
        'epCount': 13,
        'watchedCount': 9,
        'finishedCount': 8,
        'lastAt': 0,
        'current': null,
        'episodes': frierenEps,
      },
      {
        'id': 'attack',
        'title': '进击的巨人 最终季',
        'dir': attackDir,
        'tag': '旧番',
        'root': rootB,
        'epCount': 4,
        'watchedCount': 3,
        'finishedCount': 2,
        'lastAt': 0,
        'current': null,
        'episodes': attackEps,
      },
      {
        'id': 'unknown',
        'title': '未识别的日常番',
        'dir': unknownDir,
        'tag': '旧番',
        'root': rootB,
        'epCount': 2,
        'watchedCount': 0,
        'finishedCount': 0,
        'lastAt': 0,
        'current': null,
        'episodes': unknownEps,
      },
      {
        'id': 'newshow',
        'title': '新番示例 第二季',
        'dir': newShowDir,
        'tag': '新番',
        'root': rootA,
        'epCount': 12,
        'watchedCount': 0,
        'finishedCount': 0,
        'lastAt': 0,
        'current': null,
        'episodes': newShowEps,
      },
    ];
    void writeVideos(String dir, List<Map<String, dynamic>> eps) {
      for (final ep in eps) {
        touchVideo(dir, ep['file'] as String);
      }
    }

    writeVideos(frierenDir, frierenEps);
    writeVideos(attackDir, attackEps);
    writeVideos(unknownDir, unknownEps);
    writeVideos(newShowDir, newShowEps);
    writeCover('frieren.jpg');
    writeCover('attack.jpg');
    writeCover('newshow.jpg');

    writeJsonFile(paths.libraryFile, {
      'generated': 1700000000000,
      'missingRoots': <String>[],
      'stats': {
        'shows': shows.length,
        'episodes': 31,
        'watching': 2,
      },
      'shows': shows,
    });
    writeJsonFile(paths.metaFile, {
      'frieren': {
        'source': 'bangumi',
        'bgmId': 400602,
        'title': '葬送的芙莉莲',
        'cover': 'frieren.jpg',
        'rating': 9.4,
        'date': '2023-09-29',
        'url': 'https://bgm.tv/subject/400602',
        'tags': ['奇幻', '冒险', '治愈', 'TV', '2023'],
        'needConfirm': false,
      },
      'attack': {
        'source': 'bangumi',
        'bgmId': 123,
        'title': '进击的巨人 最终季',
        'cover': 'attack.jpg',
        'rating': 9.1,
        'date': '2021-04-05',
        'url': 'https://bgm.tv/subject/123',
        'tags': ['奇幻', '动作'],
        'needConfirm': false,
      },
      'unknown': {
        'folderTitle': '未识别的日常番',
        'matchScore': 0.62,
        'needConfirm': true,
        'tags': <String>[],
      },
      'newshow': {
        'source': 'bangumi',
        'bgmId': 555,
        'title': '新番示例 第二季',
        'cover': 'newshow.jpg',
        'date': '2025-01-10',
        'tags': ['日常', '奇幻'],
        'needConfirm': false,
      },
    });
    writeJsonFile(paths.collectionsFile, {
      'username': 'tester',
      'fetched': 1700000000000,
      'map': {
        '400602': {'type': 3},
        '123': {'type': 2},
        '555': {'type': 1},
      },
    });
    final tracker = <String, dynamic>{};
    for (var i = 1; i <= 8; i++) {
      tracker[p.windows.join(frierenDir, 'EP${i.toString().padLeft(2, '0')}.mp4')] = {
        'd': 1440,
        'p': 1440,
        't': 1700000000 + i,
        'done': true,
        'plays': 1,
      };
    }
    tracker[p.windows.join(frierenDir, 'EP09.mp4')] = {
      'd': 1440,
      'p': 600,
      't': 1800000000,
      'plays': 1,
    };
    for (var i = 1; i <= 2; i++) {
      tracker[p.windows.join(attackDir, 'EP${i.toString().padLeft(2, '0')}.mp4')] = {
        'd': 1400,
        'p': 1400,
        't': 1700000100 + i,
        'done': true,
        'plays': 1,
      };
    }
    tracker[p.windows.join(attackDir, 'EP03.mp4')] = {
      'd': 1400,
      'p': 500,
      't': 1700000500,
      'plays': 1,
    };
    writeJsonFile(paths.progressFile, tracker);
    writeSettings(
      {
        'mpv': mpvPath ?? '',
        'proxy': '',
        if (settingsRoots)
          'roots': [
            {'id': 'rA', 'name': '新番', 'path': rootA, 'tag': '新番'},
            {'id': 'rB', 'name': '旧番', 'path': rootB, 'tag': '旧番'},
          ],
        ...settingsExtra,
      },
    );
  }

  void writeSettings(Map<String, Object?> settings) =>
      writeJsonFile(paths.settingsFile, settings);

  void writeAiConfig(Map<String, Object?> config) =>
      writeJsonFile(paths.aiConfigFile, config);

  void writeAiUsage(Map<String, Object?> usage) =>
      writeJsonFile(paths.aiUsageFile, usage);

  void writeAiCache(Map<String, Object?> cache) =>
      writeJsonFile(paths.aiCacheFile, cache);

  void writeUiPrefs(Map<String, Object?> prefs) =>
      writeJsonFile(paths.uiPrefsFile, prefs);
}

/// 可控的外接 MPV 假实现（记录 IPC 命令，按 [props] 回答属性查询）。
class FakeMpv {
  FakeMpv({Map<String, Object?>? props, PlayerConfig? config})
    : props = {...?props},
      config =
          config ??
          const PlayerConfig(mpv: '', reusePlayer: true, autoNext: true);

  final Map<String, Object?> props;
  PlayerConfig config;
  final List<List<dynamic>> commands = [];
  final List<({String exe, List<String> args})> spawns = [];
  bool offline = false;

  ExternalMpvService service(String root) => ExternalMpvService(
    root: root,
    getConfig: () => config,
    pipeRunner: _run,
    revealWindow: (_) async => const MpvWindowResult(ok: true, shown: true),
    spawn: (exe, args, {required cwd}) async {
      spawns.add((exe: exe, args: args));
    },
    isWindows: false,
    startupRetryDelay: const Duration(milliseconds: 1),
  );

  Future<List<MpvIpcReply>> _run(
    String pipe,
    List<List<dynamic>> cmds, {
    int timeoutMs = 700,
  }) async {
    final replies = <MpvIpcReply>[];
    for (final c in cmds) {
      commands.add(c);
      if (offline && c.isNotEmpty && '${c.first}' == 'get_property') {
        throw MpvPipeException('MPV 未连接', notConnected: true);
      }
      if (c.isNotEmpty && '${c.first}' == 'get_property') {
        final prop = '${c[1]}';
        if (props.containsKey(prop)) {
          replies.add(MpvIpcReply(ok: true, data: props[prop]));
        } else {
          replies.add(const MpvIpcReply(ok: false, error: 'property unavailable'));
        }
      } else {
        replies.add(const MpvIpcReply(ok: true));
      }
    }
    return replies;
  }
}

class AppHarness {
  AppHarness({
    required this.home,
    required this.container,
    required this.mpv,
    required this.transport,
  });

  final TestHome home;
  final ProviderContainer container;
  final FakeMpv mpv;
  final HttpTransport transport;
}

/// 启动完整应用（真实路由 + Riverpod 容器），数据层走同步仓库与假网络/假 MPV。
Future<AppHarness> pumpTestApp(
  WidgetTester tester,
  TestHome home, {
  FakeMpv? mpv,
  HttpTransport? transport,
  LibraryRepository Function(Ref ref)? repositoryFactory,
  Future<List<RootConfig>> Function()? scanRootsProvider,
  Future<void> Function(Map<String, dynamic> body)? startScanHandler,
  List<Override> overrides = const [],
  Size surface = const Size(1600, 1100),
  bool settle = true,
}) async {
  tester.view.physicalSize = surface;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  AppEnv.paths = home.paths;
  // 既有测试默认沿用外接 MPV；内嵌播放器测试在启动前显式写入 ui-prefs。
  if (!File(home.paths.uiPrefsFile).existsSync()) {
    home.writeUiPrefs({'playerMode': 'external'});
  }
  final fakeMpv = mpv ?? FakeMpv();
  final tx =
      transport ??
      FakeTransport(
        (req) async => throw HttpTransportException('测试离线：${req.url}'),
      );
  final container = ProviderContainer(
    overrides: [
      windowServiceProvider.overrideWithValue(WindowService()),
      libraryRepositoryProvider.overrideWith((ref) {
        final repo =
            repositoryFactory?.call(ref) ??
            LibraryRepository(
              paths: ref.watch(appPathsProvider),
              settings: ref.watch(settingsServiceProvider),
              useIsolate: false,
              offline: true,
              ensureProgressFile: false,
              aiEnabled: () => false,
            );
        ref.onDispose(() => unawaited(repo.dispose()));
        return repo;
      }),
      externalMpvServiceProvider.overrideWithValue(
        fakeMpv.service(home.dir.path),
      ),
      backendProvider.overrideWith((ref) {
        final b = Backend.create(
          paths: ref.watch(appPathsProvider),
          settings: ref.watch(settingsServiceProvider),
          transport: tx,
          environment: const {},
          log: (_) {},
          scanRootsProvider: scanRootsProvider,
          startScanHandler: startScanHandler,
          onLibraryChanged: () =>
              unawaited(ref.read(libraryDataProvider.notifier).refresh()),
        );
        ref.onDispose(b.dispose);
        return b;
      }),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const AnimeLibraryApp(),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }
  return AppHarness(
    home: home,
    container: container,
    mpv: fakeMpv,
    transport: tx,
  );
}

/// 卸载整棵树以释放各页面的周期定时器（测试结尾调用）。
Future<void> disposeApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

/// 等待有限的若干帧（不依赖 pumpAndSettle，适用于有持续动画/轮询的场景）。
Future<void> pumpFrames(
  WidgetTester tester, [
  int count = 6,
  Duration step = const Duration(milliseconds: 60),
]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}
