import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anime_library/core/app_paths.dart';
import 'package:anime_library/core/ui_prefs.dart';
import 'package:anime_library/data/api/backend.dart';
import 'package:anime_library/data/models.dart';
import 'package:anime_library/data/network/http_transport.dart';
import 'package:anime_library/data/player/danmaku_service.dart';
import 'package:anime_library/data/player/playback_progress.dart';
import 'package:anime_library/data/progress/progress.dart';
import 'package:anime_library/data/repository/library_repository.dart';
import 'package:anime_library/services/device_controls.dart';
import 'package:anime_library/services/player/shader_assets.dart';
import 'package:anime_library/state/app_paths_provider.dart';
import 'package:anime_library/state/backend_providers.dart';
import 'package:anime_library/state/embedded_player_provider.dart';
import 'package:anime_library/state/library_providers.dart';
import 'package:anime_library/state/media_source_provider.dart';
import 'package:anime_library/state/ui_prefs_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'helpers/app_harness.dart';
import 'helpers/fake_player_engine.dart';
import 'helpers/fake_transport.dart';

ShaderAssets _fakeShaderAssets(String dir) => ShaderAssets(
  dir: dir,
  loadAsset: (key) async {
    final bytes = Uint8List.fromList(utf8.encode('// $key'));
    return ByteData.sublistView(bytes);
  },
);

Future<void> _settle([int turns = 30]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _PlayerEnv {
  _PlayerEnv({
    required this.home,
    required this.engine,
    required this.transport,
    required this.container,
    required this.shows,
  });

  final TestHome home;
  final FakePlayerEngine engine;
  final FakeTransport transport;
  final ProviderContainer container;
  final List<Show> shows;

  EmbeddedPlayerNotifier get player =>
      container.read(embeddedPlayerProvider.notifier);

  EmbeddedPlayerState get state => container.read(embeddedPlayerProvider);

  Future<void> dispose() async {
    container.dispose();
    await Future<void>.delayed(Duration.zero);
    await engine.dispose();
    await home.dispose();
  }
}

Future<_PlayerEnv> _createEnv({
  Map<String, Object?> prefs = const {},
  Map<String, Object?> settingsExtra = const {},
  Future<HttpResponse> Function(HttpRequestSpec)? handler,
  Duration progressInterval = const Duration(minutes: 10),
  bool mobile = false,
  FakeDeviceControls? deviceControls,
}) async {
  final engine = FakePlayerEngine();
  final transport = FakeTransport(
    handler ?? (req) async => throw HttpTransportException('测试离线：${req.url}'),
  );
  final home = TestHome.create();
  home.seedStandard(settingsExtra: settingsExtra);
  home.writeUiPrefs({
    'playerMode': 'embedded',
    'danmakuEnabled': false,
    ...prefs,
  });
  AppEnv.paths = home.paths;
  final container = ProviderContainer(
    overrides: [
      playerEngineProvider.overrideWithValue(engine),
      shaderAssetsProvider.overrideWithValue(
        _fakeShaderAssets(p.join(home.paths.shadersDir)),
      ),
      playerProgressIntervalProvider.overrideWithValue(progressInterval),
      if (mobile) mobileUiProvider.overrideWithValue(true),
      if (deviceControls != null)
        deviceControlsProvider.overrideWithValue(deviceControls),
      backendProvider.overrideWith((ref) {
        final backend = Backend.create(
          paths: ref.watch(appPathsProvider),
          settings: ref.watch(settingsServiceProvider),
          transport: transport,
          environment: const {},
          log: (_) {},
        );
        ref.onDispose(backend.dispose);
        return backend;
      }),
    ],
  );
  final repo = LibraryRepository(
    paths: home.paths,
    settings: container.read(settingsServiceProvider),
    useIsolate: false,
    offline: true,
    ensureProgressFile: false,
    aiEnabled: () => false,
  );
  final library = await repo.load();
  await repo.dispose();
  return _PlayerEnv(
    home: home,
    engine: engine,
    transport: transport,
    container: container,
    shows: library.shows,
  );
}

Map<String, dynamic> _readProgress(TestHome home) {
  final raw = jsonDecode(File(home.paths.progressFile).readAsStringSync());
  return Map<String, dynamic>.from(raw as Map);
}

void main() {
  group('播放进度读写（progress.json 对齐 bridge.lua）', () {
    late Directory tempDir;
    late ProgressPaths paths;
    late PlaybackProgressStore store;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('anime_player_progress_');
      paths = ProgressPaths(
        legacyProgressFile: p.join(tempDir.path, 'legacy-progress.json'),
        progressFile: p.join(tempDir.path, 'progress.json'),
        legacyDurations: p.join(tempDir.path, 'legacy-durations.json'),
        durations: p.join(tempDir.path, 'durations.json'),
        watchHistory: p.join(tempDir.path, 'watch_history.jsonl'),
        watchLater: p.join(tempDir.path, 'watch_later'),
      );
      store = PlaybackProgressStore(paths: paths, nowSec: () => 2000);
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('续播位置：未看完且 p>3 返回 p，已看完或过短返回 null', () {
      File(paths.progressFile).writeAsStringSync(
        jsonEncode({
          r'C:\a.mp4': {'d': 100, 'p': 40, 't': 1000, 'plays': 1},
          r'C:\done.mp4': {'d': 100, 'p': 95, 't': 1000, 'plays': 1},
          r'C:\short.mp4': {'d': 100, 'p': 2, 't': 1000, 'plays': 1},
          r'C:\exact.mp4': {'d': 100, 'p': 3, 't': 1000, 'plays': 1},
          r'C:\doneflag.mp4': {'d': 100, 'p': 10, 't': 1000, 'done': true},
        }),
      );
      expect(store.resumePositionFor(r'C:\a.mp4'), const Duration(seconds: 40));
      expect(store.resumePositionFor(r'C:\done.mp4'), isNull);
      expect(store.resumePositionFor(r'C:\short.mp4'), isNull);
      expect(store.resumePositionFor(r'C:\exact.mp4'), isNull);
      expect(store.resumePositionFor(r'C:\doneflag.mp4'), isNull);
      expect(store.resumePositionFor(r'C:\unknown.mp4'), isNull);
    });

    test('record 合并磁盘条目、done 粘滞、结束才递增 plays', () {
      File(paths.progressFile).writeAsStringSync(
        jsonEncode({
          r'C:\a.mp4': {'d': 100, 'p': 40, 't': 1000, 'plays': 1},
          r'C:\other.mp4': {'d': 200, 'p': 20, 't': 900, 'done': false},
        }),
      );
      final milestone = store.record(
        file: r'C:\a.mp4',
        position: 50.123456,
        duration: 100,
        finalize: false,
      );
      expect(milestone, isNotNull);
      expect(milestone!['p'], closeTo(50.123, 0.0001));
      expect(milestone['d'], 100);
      expect(milestone['t'], 2000);
      expect(milestone['done'], isFalse);
      expect(milestone['plays'], 1);

      final data = _readProgressFrom(paths.progressFile);
      expect(data[r'C:\other.mp4'], isNotNull);

      final done = store.record(
        file: r'C:\a.mp4',
        position: 90,
        duration: 100,
        finalize: true,
        countPlay: true,
      );
      expect(done!['done'], isTrue);
      expect(done['plays'], 2);
      expect(store.resumePositionFor(r'C:\a.mp4'), isNull);

      // done 保持为真：即使之后从头看也算已看完。
      final replay = store.record(
        file: r'C:\a.mp4',
        position: 10,
        duration: 100,
        finalize: false,
      );
      expect(replay!['done'], isTrue);
      expect(replay['plays'], 2);

      // 新条目：只有 finalize + countPlay 才 +1。
      final b1 = store.record(
        file: r'C:\b.mp4',
        position: 30,
        duration: 120,
        finalize: true,
        countPlay: true,
      );
      expect(b1!['plays'], 1);
      expect(b1['done'], isFalse);
      final b2 = store.record(
        file: r'C:\b.mp4',
        position: 40,
        duration: 120,
        finalize: true,
        countPlay: false,
      );
      expect(b2!['plays'], 1);
      expect(store.resumePositionFor(r'C:\b.mp4'), const Duration(seconds: 40));
    });

    test('时长无效时跳过写入', () {
      final r = store.record(
        file: r'C:\a.mp4',
        position: 10,
        duration: 0,
        finalize: true,
      );
      expect(r, isNull);
      expect(File(paths.progressFile).existsSync(), isFalse);
    });
  });

  group('Anime4K 着色器资产', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('anime_shader_assets_');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('按 Kazumi 预设返回片段/计算链并复制到数据目录，内容变化时覆盖', () async {
      var version = 'v1';
      final assets = ShaderAssets(
        dir: p.join(tempDir.path, 'shaders'),
        loadAsset: (key) async {
          final bytes = Uint8List.fromList(utf8.encode('$version:$key'));
          return ByteData.sublistView(bytes);
        },
      );

      expect(
        ShaderAssets.shaderNamesFor(
          Anime4kMode.off,
          Anime4kShaderKind.fragment,
        ),
        isEmpty,
      );
      expect(
        (await assets.prepare(Anime4kMode.off, Anime4kShaderKind.fragment)),
        isEmpty,
      );

      final effFragment = await assets.prepare(
        Anime4kMode.efficiency,
        Anime4kShaderKind.fragment,
      );
      expect(effFragment.map(p.basename).toList(), [
        'Anime4K_Clamp_Highlights.glsl',
        'Anime4K_Restore_CNN_M.glsl',
        'Anime4K_Restore_CNN_S.glsl',
      ]);
      for (final file in effFragment) {
        expect(File(file).existsSync(), isTrue);
        expect(File(file).readAsStringSync(), startsWith('v1:assets/shaders/'));
      }

      final qCompute = await assets.prepare(
        Anime4kMode.quality,
        Anime4kShaderKind.compute,
      );
      expect(qCompute.map(p.basename).toList(), [
        'Anime4K_Clamp_Highlights.glsl',
        'Anime4K_Restore_CNN_VL_Compute.glsl',
      ]);
      final clampFile = File(qCompute.first);
      expect(clampFile.readAsStringSync(), contains('Clamp_Highlights.glsl'));

      version = 'v2';
      await assets.prepare(Anime4kMode.quality, Anime4kShaderKind.compute);
      expect(clampFile.readAsStringSync(), startsWith('v2:'));
    });
  });

  group('弹幕服务（dandanplay 兼容接口 + 缓存 + 屏蔽词）', () {
    late Directory tempDir;
    late FakeTransport transport;
    late bool offline;
    var now = 1700000000000;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('anime_danmaku_test_');
      offline = false;
      now = 1700000000000;
      transport = FakeTransport((req) async {
        if (offline) throw HttpTransportException('网络不可用');
        final url = req.url;
        if (url.contains('/api/v2/search/anime')) {
          if (url.contains(Uri.encodeQueryComponent('不存在'))) {
            return jsonResponse(200, {'animes': [], 'success': true});
          }
          return jsonResponse(200, {
            'animes': [
              {'animeId': 1, 'bangumiId': 77, 'animeTitle': '葬送的芙莉莲'},
              {'animeId': 2, 'bangumiId': 78, 'animeTitle': '完全不同的番'},
            ],
            'success': true,
          });
        }
        if (url.endsWith('/api/v2/bangumi/77')) {
          return jsonResponse(200, {
            'bangumi': {
              'episodes': [
                {'episodeId': 901, 'episodeNumber': '9', 'episodeTitle': '第9话'},
                {
                  'episodeId': 910,
                  'episodeNumber': '10',
                  'episodeTitle': '第10话',
                },
              ],
            },
          });
        }
        if (url.contains('/api/v2/comment/901')) {
          return jsonResponse(200, {
            'count': 3,
            'comments': [
              {'p': '12.5,1,16777215,abc', 'm': '普通弹幕'},
              {'p': '3,5,16711680,abc', 'm': '顶部红字'},
              {'p': '8.2,4,255,abc', 'm': '底部'},
              {'p': 'bad', 'm': '忽略'},
            ],
          });
        }
        if (url.contains('/api/v2/comment/910')) {
          return jsonResponse(200, {
            'count': 1,
            'comments': [
              {'p': '1,1,16777215,abc', 'm': '第 10 集弹幕'},
            ],
          });
        }
        return jsonResponse(404, {'error': 'not found'});
      });
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    DanmakuService makeService() => DanmakuService(
      transport: transport,
      cacheDir: p.join(tempDir.path, 'data', 'danmaku'),
      proxy: '',
      nowMs: () => now,
    );

    test('搜索 → 剧集匹配 → 解析弹幕并写缓存；二次读取走缓存', () async {
      final service = makeService();
      final result = await service.fetch(
        showTitle: '葬送的芙莉莲',
        episodeNumber: 9,
        episodeName: 'EP09.mp4',
      );
      expect(result.ok, isTrue);
      expect(result.fromCache, isFalse);
      expect(result.animeTitle, '葬送的芙莉莲');
      expect(result.episodeTitle, '第9话');
      expect(result.comments.map((c) => c.text).toList(), [
        '顶部红字',
        '底部',
        '普通弹幕',
      ]);
      expect(result.comments.map((c) => c.mode).toList(), [5, 4, 1]);
      expect(result.comments.first.time, 3);
      expect(result.comments.last.color, 16777215);

      expect(
        transport.urls.first,
        'https://danmaku-api.152468.xyz/api/v2/search/anime?keyword=${Uri.encodeQueryComponent('葬送的芙莉莲')}',
      );
      expect(
        transport.urls.any((u) => u.endsWith('/api/v2/bangumi/77')),
        isTrue,
      );
      expect(
        transport.urls.any(
          (u) => u.contains('/api/v2/comment/901?withRelated=true&chConvert=1'),
        ),
        isTrue,
      );
      final cacheFiles = Directory(p.join(tempDir.path, 'data', 'danmaku'))
          .listSync()
          .whereType<File>()
          .toList();
      expect(cacheFiles, hasLength(1));

      final requestCount = transport.requests.length;
      final cached = await service.fetch(
        showTitle: '葬送的芙莉莲',
        episodeNumber: 9,
        episodeName: 'EP09.mp4',
      );
      expect(cached.ok, isTrue);
      expect(cached.fromCache, isTrue);
      expect(cached.comments, hasLength(3));
      expect(transport.requests.length, requestCount);

      // 第 10 集：按 episodeNumber 匹配到另一集。
      final ep10 = await service.fetch(showTitle: '葬送的芙莉莲', episodeNumber: 10);
      expect(ep10.ok, isTrue);
      expect(ep10.comments.single.text, '第 10 集弹幕');
      expect(
        transport.urls.any((u) => u.contains('/api/v2/comment/910')),
        isTrue,
      );
    });

    test('缓存过期后网络失败回退旧缓存；无缓存时静默失败', () async {
      final service = makeService();
      final first = await service.fetch(showTitle: '葬送的芙莉莲', episodeNumber: 9);
      expect(first.ok, isTrue);
      now += const Duration(days: 8).inMilliseconds;
      offline = true;
      final fallback = await service.fetch(
        showTitle: '葬送的芙莉莲',
        episodeNumber: 9,
      );
      expect(fallback.ok, isTrue);
      expect(fallback.fromCache, isTrue);
      expect(fallback.comments, hasLength(3));
      expect(fallback.message, contains('缓存'));

      final noCache = await service.fetch(
        showTitle: '葬送的芙莉莲',
        episodeNumber: 10,
      );
      expect(noCache.ok, isFalse);
      expect(noCache.message, isNotEmpty);
    });

    test('匹配失败/剧集缺失返回空结果而非异常，屏蔽词忽略大小写', () async {
      final service = makeService();
      final weak = await service.fetch(showTitle: '完全不存在的番名XYZ');
      expect(weak.ok, isTrue);
      expect(weak.comments, isEmpty);
      expect(weak.message, isNotNull);

      final missingEp = await service.fetch(
        showTitle: '葬送的芙莉莲',
        episodeNumber: 99,
      );
      expect(missingEp.ok, isTrue);
      expect(missingEp.comments, isEmpty);
      expect(missingEp.message, '未找到对应剧集');

      const comments = [
        DanmakuComment(time: 1, mode: 1, color: 1, text: '前方高能 Spam'),
        DanmakuComment(time: 2, mode: 1, color: 1, text: '正常弹幕'),
      ];
      final filtered = filterDanmakuComments(comments, ['spam', '  ']);
      expect(filtered.map((c) => c.text).toList(), ['正常弹幕']);
      expect(filterDanmakuComments(comments, const []), hasLength(2));

      const more = [
        DanmakuComment(time: 1, mode: 1, color: 0xFFFFFF, text: '[广告] 买买买'),
        DanmakuComment(time: 2, mode: 1, color: 0xFFFFFF, text: '233333'),
        DanmakuComment(time: 3, mode: 7, color: 0xFFFFFF, text: '[]'),
      ];
      final regexFiltered = filterDanmakuComments(
        more,
        const [],
        blockRegex: [r'^\[.*\]$', '广告'],
      );
      expect(regexFiltered.map((c) => c.text).toList(), ['233333']);
      // 非法正则（单独的 [）静默忽略，不影响其它规则。
      expect(
        filterDanmakuComments(
          more,
          const [],
          blockRegex: ['['],
        ).map((c) => c.text),
        ['[广告] 买买买', '233333', '[]'],
      );
      expect(
        filterDanmakuComments(
          more,
          const [],
          blockRegex: [r'^广告'],
        ).map((c) => c.text),
        ['[广告] 买买买', '233333', '[]'],
      );
    });
  });

  group('内嵌播放控制器', () {
    test('打开 EP09：按进度续播、生成同版本连播队列', () async {
      final env = await _createEnv();
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      final ok = await env.player.openFile(file: ep09, shows: env.shows);
      expect(ok, isTrue);
      final s = env.state;
      expect(s.active, isTrue);
      expect(s.loading, isFalse);
      expect(s.playing, isTrue);
      expect(s.showTitle, '葬送的芙莉莲');
      expect(s.episodeNum, 9);
      expect(s.episodeLabel, '第 9 集');
      expect(s.queue, hasLength(12));
      expect(s.queueIndex, 8);
      expect(s.queue.first, p.windows.join(env.home.frierenDir, 'EP01.mp4'));
      expect(s.queue[8], ep09);
      expect(s.hasPrevious, isTrue);
      expect(s.hasNext, isTrue);
      expect(env.engine.opened.single, ep09);
      expect(env.engine.openStarts.single, const Duration(minutes: 10));
      expect(env.engine.openPlays.single, isTrue);
      expect(env.engine.volumes.single, 100);
      expect(env.engine.rates.single, 1.0);
      expect(s.audioTracks.map((t) => t.id), ['auto', 'no', '1', '2']);
      expect(s.currentAudioId, 'auto');
    });

    test('直接打开中间集时队列包含前集，可切到上一集', () async {
      final env = await _createEnv();
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      final ep10 = p.windows.join(env.home.frierenDir, 'EP10.mp4');
      final ok = await env.player.openFile(file: ep10, shows: env.shows);
      expect(ok, isTrue);
      expect(env.state.queueIndex, 9);
      expect(env.state.hasPrevious, isTrue);
      expect(env.state.episodeNum, 10);
      await env.player.previousEpisode();
      await _settle(20);
      expect(env.engine.opened, [ep10, ep09]);
      expect(env.state.file, ep09);
      expect(env.state.queueIndex, 8);
      expect(env.state.episodeNum, 9);
      expect(env.state.episodeLabel, '第 9 集');
    });

    test('周期写进度、退出 finalize 递增 plays 且合并其他条目', () async {
      final env = await _createEnv(
        progressInterval: const Duration(milliseconds: 40),
      );
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      await env.player.openFile(file: ep09, shows: env.shows);
      env.engine.emitDuration(const Duration(seconds: 1440));
      env.engine.emitPosition(const Duration(seconds: 605));
      await _settle(4);
      await Future<void>.delayed(const Duration(milliseconds: 110));
      var item = _readProgress(env.home)[ep09] as Map;
      expect(item['p'], closeTo(605, 0.01));
      expect(item['d'], 1440);
      expect(item['plays'], 1);
      expect(
        _readProgress(env.home)
            .containsKey(p.windows.join(env.home.frierenDir, 'EP08.mp4')),
        isTrue,
      );

      env.engine.emitPosition(const Duration(seconds: 640));
      await _settle(4);
      env.player.flushForExit();
      item = _readProgress(env.home)[ep09] as Map;
      expect(item['p'], closeTo(640, 0.01));
      expect(item['plays'], 2);
      expect(item['done'], isFalse);
      env.player.flushForExit();
      item = _readProgress(env.home)[ep09] as Map;
      expect(item['plays'], 2);
    });

    test('播放完成自动连播下一集并更新集号/标题；fini 写前集 done', () async {
      final env = await _createEnv();
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      final ep10 = p.windows.join(env.home.frierenDir, 'EP10.mp4');
      await env.player.openFile(file: ep09, shows: env.shows);
      env.engine.emitDuration(const Duration(seconds: 1440));
      env.engine.emitPosition(const Duration(seconds: 1440));
      await _settle(4);
      env.engine.emitCompleted(true);
      await _settle(80);
      expect(env.engine.opened, [ep09, ep10]);
      expect(env.state.file, ep10);
      expect(env.state.queueIndex, 9);
      expect(env.state.episodeNum, 10);
      expect(env.state.episodeLabel, '第 10 集');
      expect(env.state.showTitle, '葬送的芙莉莲');
      final ep09Item = _readProgress(env.home)[ep09] as Map;
      expect(ep09Item['done'], isTrue);
      expect(ep09Item['plays'], 2);
    });

    test('关闭自动连播时播完不切集，标记已完成', () async {
      final env = await _createEnv(settingsExtra: {'autoNext': false});
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      await env.player.openFile(file: ep09, shows: env.shows);
      expect(env.state.queue, [ep09]);
      env.engine.emitDuration(const Duration(seconds: 1440));
      env.engine.emitPosition(const Duration(seconds: 1440));
      await _settle(4);
      env.engine.emitCompleted(true);
      await _settle(60);
      expect(env.engine.opened, [ep09]);
      expect(env.state.completed, isTrue);
      expect(env.state.playing, isFalse);
    });

    test('切下一集与停止都会 finalize 上一集进度', () async {
      final env = await _createEnv();
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      final ep10 = p.windows.join(env.home.frierenDir, 'EP10.mp4');
      await env.player.openFile(file: ep09, shows: env.shows);
      env.engine.emitDuration(const Duration(seconds: 1440));
      env.engine.emitPosition(const Duration(seconds: 700));
      await _settle(4);
      await env.player.nextEpisode();
      await _settle(20);
      expect(env.state.file, ep10);
      expect(env.state.queueIndex, 9);
      expect(env.state.episodeNum, 10);
      final ep09Item = _readProgress(env.home)[ep09] as Map;
      expect(ep09Item['p'], closeTo(700, 0.01));
      expect(ep09Item['plays'], 2);

      env.engine.emitDuration(const Duration(seconds: 1440));
      env.engine.emitPosition(const Duration(seconds: 100));
      await _settle(4);
      await env.player.stop();
      expect(env.state.active, isFalse);
      expect(env.engine.stopped, isTrue);
      final ep10Item = _readProgress(env.home)[ep10] as Map;
      expect(ep10Item['p'], closeTo(100, 0.01));
      expect(ep10Item['plays'], 1);
    });

    test('画质档：启动时应用所选着色器链，运行时切换按新偏好重设', () async {
      final env = await _createEnv(
        prefs: {'anime4kMode': 'quality', 'anime4kShader': 'compute'},
      );
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      await env.player.openFile(file: ep09, shows: env.shows);
      expect(env.engine.lastShaders.map(p.basename).toList(), [
        'Anime4K_Clamp_Highlights.glsl',
        'Anime4K_Restore_CNN_VL_Compute.glsl',
      ]);
      for (final path in env.engine.lastShaders) {
        expect(p.isWithin(env.home.paths.shadersDir, path), isTrue);
        expect(File(path).existsSync(), isTrue);
      }

      env.container
          .read(uiPrefsProvider.notifier)
          .setAnime4k(
            mode: Anime4kMode.efficiency,
            shader: Anime4kShaderKind.fragment,
          );
      await _settle(10);
      await env.player.applyCurrentShaders();
      expect(env.engine.lastShaders.map(p.basename).toList(), [
        'Anime4K_Clamp_Highlights.glsl',
        'Anime4K_Restore_CNN_M.glsl',
        'Anime4K_Restore_CNN_S.glsl',
      ]);
      for (final path in env.engine.lastShaders) {
        expect(File(path).existsSync(), isTrue);
      }

      env.container
          .read(uiPrefsProvider.notifier)
          .setAnime4k(mode: Anime4kMode.off);
      await _settle(10);
      await env.player.applyCurrentShaders();
      expect(env.engine.lastShaders, isEmpty);
      expect(env.engine.shaderHistory.length, greaterThanOrEqualTo(3));
    });

    test('音量记忆：恢复上次音量，修改后写入偏好并在退出时立即落盘', () async {
      final env = await _createEnv(
        prefs: {'danmakuEnabled': false, 'playerVolume': 42},
      );
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      expect(env.state.volume, 42);
      expect(env.player.engine, isNull);
      await env.player.openFile(file: ep09, shows: env.shows);
      expect(env.engine.volumes.last, 42);

      await env.player.setVolume(65);
      // 短暂防抖后写入 ui-prefs.json。
      await Future<void>.delayed(const Duration(milliseconds: 320));
      expect(env.container.read(uiPrefsProvider).playerVolume, 65);
      final store = UiPrefsStore(env.home.paths.uiPrefsFile);
      expect(store.load().playerVolume, 65);

      // 静音不覆盖记忆音量，取消静音恢复上次音量。
      await env.player.setVolume(0);
      await Future<void>.delayed(const Duration(milliseconds: 320));
      expect(store.load().playerVolume, 65);
      await env.player.toggleMute();
      expect(env.state.volume, 65);

      // 修改后立即退出：flushForExit 不等防抖直接落盘。
      await env.player.setVolume(30);
      env.player.flushForExit();
      expect(store.load().playerVolume, 30);
      expect(env.container.read(uiPrefsProvider).playerVolume, 30);
    });

    test('自动拉取弹幕、缓存结果；离线时仍可播放并静默降级', () async {
      final env = await _createEnv(
        prefs: {'danmakuEnabled': true},
        handler: (req) async {
          final url = req.url;
          if (url.contains('/api/v2/search/anime')) {
            return jsonResponse(200, {
              'animes': [
                {'animeId': 1, 'bangumiId': 77, 'animeTitle': '葬送的芙莉莲'},
              ],
            });
          }
          if (url.endsWith('/api/v2/bangumi/77')) {
            return jsonResponse(200, {
              'bangumi': {
                'episodes': [
                  {
                    'episodeId': 901,
                    'episodeNumber': '9',
                    'episodeTitle': '第9话',
                  },
                ],
              },
            });
          }
          if (url.contains('/api/v2/comment/901')) {
            return jsonResponse(200, {
              'comments': [
                {'p': '1,1,16777215,abc', 'm': '第一条'},
                {'p': '2,5,16711680,abc', 'm': '第二条'},
              ],
            });
          }
          return jsonResponse(404, {});
        },
      );
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      final ok = await env.player.openFile(file: ep09, shows: env.shows);
      expect(ok, isTrue);
      await _settle(40);
      final s = env.state;
      expect(s.danmakuStatus, 'ready');
      expect(s.danmaku.map((c) => c.text).toList(), ['第一条', '第二条']);
      expect(s.danmakuAnimeTitle, '葬送的芙莉莲');
      expect(s.danmakuEpisodeTitle, '第9话');
      final cacheDir = Directory(env.home.paths.danmakuDir);
      expect(cacheDir.existsSync(), isTrue);
      expect(cacheDir.listSync().whereType<File>(), hasLength(1));

      // 关闭弹幕偏好后再打开新的一集：播放不受影响，状态静默。
      env.container.read(uiPrefsProvider.notifier).setDanmakuEnabled(false);
      await _settle(4);
      expect(env.state.danmakuStatus, 'disabled');
    });

    test('弹幕接口失败不影响播放', () async {
      final env = await _createEnv(prefs: {'danmakuEnabled': true});
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      final ok = await env.player.openFile(file: ep09, shows: env.shows);
      expect(ok, isTrue);
      await _settle(30);
      expect(env.state.active, isTrue);
      expect(env.state.playing, isTrue);
      expect(env.state.danmakuStatus, 'error');
      expect(env.state.danmaku, isEmpty);
    });

    test('音轨/字幕轨/字幕延迟/音量/静音/倍速/跳转/截图', () async {
      final env = await _createEnv(prefs: {'danmakuEnabled': false});
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      await env.player.openFile(file: ep09, shows: env.shows);
      env.engine.emitDuration(const Duration(seconds: 1440));
      await _settle(4);

      await env.player.setAudioTrack('1');
      expect(env.engine.selectedAudio, ['1']);
      expect(env.state.currentAudioId, '1');

      await env.player.setSubtitleTrack('1');
      expect(env.engine.selectedSubtitles, ['1']);
      expect(env.state.currentSubtitleId, '1');

      await env.player.setSubtitleDelay(const Duration(milliseconds: 150));
      expect(env.engine.subtitleDelays.last, const Duration(milliseconds: 150));
      expect(env.state.subtitleDelay, const Duration(milliseconds: 150));

      await env.player.setVolume(45);
      expect(env.engine.volumes.last, 45);
      await env.player.toggleMute();
      expect(env.state.volume, 0);
      expect(env.engine.volumes.last, 0);
      await env.player.toggleMute();
      expect(env.state.volume, 45);
      expect(env.engine.volumes.last, 45);

      await env.player.setRate(1.5);
      expect(env.state.rate, 1.5);
      expect(env.engine.rates.last, 1.5);

      await env.player.seek(const Duration(seconds: 120));
      expect(env.engine.seeks.last, const Duration(seconds: 120));
      expect(env.state.position, const Duration(seconds: 120));

      final shot = await env.player.takeScreenshot();
      expect(shot, isNotNull);
      expect(p.isWithin(env.home.paths.screenshotsDir, shot!), isTrue);
      expect(File(shot).readAsBytesSync(), [1, 2, 3, 4]);
    });

    test('字幕样式偏好：打开前与运行中修改都会同步到引擎', () async {
      final env = await _createEnv(prefs: {'danmakuEnabled': false});
      addTearDown(env.dispose);
      env.container
          .read(uiPrefsProvider.notifier)
          .setSubtitleStyle(
            font: 'SimHei',
            fontSize: 72,
            scale: 1.25,
            color: '#00ff00',
            outlineSize: 5.5,
            outlineColor: '3b2a1a',
            blur: 2,
            marginY: 24,
            overrideAss: true,
            autoLoad: 'exact',
          );
      await _settle(4);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      final ok = await env.player.openFile(file: ep09, shows: env.shows);
      expect(ok, isTrue);
      await _settle(4);
      final applied = env.engine.lastSubtitleConfig!;
      expect(applied.font, 'SimHei');
      expect(applied.fontSize, 72);
      expect(applied.scale, 1.25);
      expect(applied.color, '00FF00');
      expect(applied.outlineSize, 5.5);
      expect(applied.outlineColor, '3B2A1A');
      expect(applied.blur, 2);
      expect(applied.marginY, 24);
      expect(applied.overrideAssStyle, isTrue);
      expect(applied.autoLoad, 'exact');

      final before = env.engine.subtitleConfigs.length;
      env.container
          .read(uiPrefsProvider.notifier)
          .setSubtitleStyle(color: 'GGGGGG', autoLoad: 'bogus');
      await _settle(4);
      // 非法颜色/自动加载模式被忽略，不会改变现有配置。
      expect(env.engine.subtitleConfigs.length, before);

      env.container
          .read(uiPrefsProvider.notifier)
          .setSubtitleStyle(font: 'Microsoft YaHei', overrideAss: false);
      await _settle(6);
      expect(env.engine.lastSubtitleConfig!.font, 'Microsoft YaHei');
      expect(env.engine.lastSubtitleConfig!.overrideAssStyle, isFalse);
      expect(env.engine.subtitleConfigs.length, greaterThan(before));
      final raw = jsonDecode(
        File(env.home.paths.uiPrefsFile).readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(raw['subtitleFont'], 'Microsoft YaHei');
      expect(raw['subtitleColor'], '00FF00');
      expect(raw['subtitleOverrideAss'], false);
    });

    test('引擎打开失败时返回 false 并记录错误', () async {
      final env = await _createEnv();
      addTearDown(env.dispose);
      env.engine.failOpen = true;
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      final ok = await env.player.openFile(file: ep09, shows: env.shows);
      expect(ok, isFalse);
      expect(env.state.active, isFalse);
      expect(env.state.error, contains('注入的打开失败'));
    });

    test('循环模式：单集循环重播当前集，列表循环在末集回到首集', () async {
      final env = await _createEnv(prefs: {'playerRepeatMode': 'one'});
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      await env.player.openFile(file: ep09, shows: env.shows);
      env.engine.emitDuration(const Duration(seconds: 1440));
      env.engine.emitPosition(const Duration(seconds: 1440));
      await _settle(4);
      env.engine.emitCompleted(true);
      await _settle(40);
      expect(env.engine.opened, [ep09]);
      expect(env.engine.seeks.last, Duration.zero);
      expect(env.state.active, isTrue);
      expect(env.state.playing, isTrue);
      expect(env.state.completed, isFalse);

      final envAll = await _createEnv(prefs: {'playerRepeatMode': 'all'});
      addTearDown(envAll.dispose);
      final ep12 = p.windows.join(envAll.home.frierenDir, 'EP12.mp4');
      final ep01 = p.windows.join(envAll.home.frierenDir, 'EP01.mp4');
      await envAll.player.openFile(file: ep12, shows: envAll.shows);
      expect(envAll.state.queueIndex, 11);
      envAll.engine.emitDuration(const Duration(seconds: 1440));
      envAll.engine.emitPosition(const Duration(seconds: 1440));
      await _settle(4);
      envAll.engine.emitCompleted(true);
      await _settle(80);
      expect(envAll.engine.opened, [ep12, ep01]);
      expect(envAll.state.queueIndex, 0);
      expect(envAll.state.episodeNum, 1);
    });

    test('随机播放：自动连播选其他集，上一集沿历史返回', () async {
      final env = await _createEnv(prefs: {'playerShuffle': true});
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      await env.player.openFile(file: ep09, shows: env.shows);
      env.engine.emitDuration(const Duration(seconds: 1440));
      env.engine.emitPosition(const Duration(seconds: 1440));
      await _settle(4);
      env.engine.emitCompleted(true);
      await _settle(80);
      expect(env.engine.opened, hasLength(2));
      expect(env.engine.opened.first, ep09);
      expect(env.engine.opened.last, isNot(ep09));
      expect(env.state.queueIndex, isNot(8));
      final pickedIndex = env.state.queueIndex;

      await env.player.previousEpisode();
      await _settle(40);
      expect(env.engine.opened.last, ep09);
      expect(env.state.queueIndex, 8);
      expect(env.state.queueIndex, isNot(pickedIndex));
    });

    test('画面比例与缩放：写入 mpv 属性并随新集重置缩放', () async {
      final env = await _createEnv(prefs: {'danmakuEnabled': false});
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      final ep10 = p.windows.join(env.home.frierenDir, 'EP10.mp4');
      await env.player.openFile(file: ep09, shows: env.shows);
      await _settle(10);
      expect(env.engine.properties['keepaspect'], 'yes');
      expect(env.engine.properties['panscan'], '0');
      expect(env.engine.properties['video-aspect-override'], '-1');
      expect(env.engine.properties['video-zoom'], '0.0000');

      await env.player.setVideoZoom(2.0);
      expect(env.state.videoZoom, 2.0);
      expect(env.engine.properties['video-zoom'], '1.0000');

      final prefsNotifier = env.container.read(uiPrefsProvider.notifier);
      prefsNotifier.setPlayerAspect(PlayerVideoAspect.crop);
      await _settle(10);
      expect(env.engine.properties['keepaspect'], 'yes');
      expect(env.engine.properties['panscan'], '1.0');
      expect(env.engine.properties['video-aspect-override'], '-1');
      expect(env.engine.properties['video-zoom'], '1.0000');

      prefsNotifier.setPlayerAspect(PlayerVideoAspect.r16x9);
      await _settle(10);
      expect(env.engine.properties['panscan'], '0');
      expect(env.engine.properties['video-aspect-override'], '16:9');

      prefsNotifier.setPlayerAspect(PlayerVideoAspect.stretch);
      await _settle(10);
      expect(env.engine.properties['keepaspect'], 'no');
      expect(env.engine.properties['video-aspect-override'], '-1');

      prefsNotifier.setPlayerAspect(PlayerVideoAspect.fit);
      await _settle(10);
      expect(env.engine.properties['keepaspect'], 'yes');

      await env.player.resetVideoZoom();
      expect(env.state.videoZoom, 1.0);
      expect(env.engine.properties['video-zoom'], '0.0000');

      // 新一集重置画面缩放，但保留画面比例偏好。
      await env.player.setVideoZoom(1.5);
      await env.player.openFile(file: ep10, shows: env.shows);
      await _settle(10);
      expect(env.state.videoZoom, 1.0);
      expect(env.engine.properties['video-zoom'], '0.0000');
      expect(env.engine.properties['keepaspect'], 'yes');
    });

    test('手机端原生音量：系统媒体音量与引擎满音量联动，不写软件音量偏好', () async {
      final controls = FakeDeviceControls(volume: 60);
      final env = await _createEnv(
        prefs: {'danmakuEnabled': false, 'playerVolume': 35},
        mobile: true,
        deviceControls: controls,
      );
      addTearDown(env.dispose);
      final ep09 = p.windows.join(env.home.frierenDir, 'EP09.mp4');
      await env.player.openFile(file: ep09, shows: env.shows);
      await _settle(10);
      expect(env.state.volume, 60);
      expect(env.engine.volumes, [100]);

      await env.player.setVolume(40);
      expect(controls.volumeSets.last.percent, 40);
      expect(controls.volumeSets.last.showUi, isTrue);
      expect(env.state.volume, 40);
      expect(env.engine.volumes.last, 100);
      expect(env.container.read(uiPrefsProvider).playerVolume, 35);

      await env.player.toggleMute();
      expect(env.state.volume, 0);
      expect(controls.volumeSets.last.percent, 0);
      expect(env.engine.volumes.last, 100);
      await env.player.toggleMute();
      expect(env.state.volume, 40);
      expect(controls.volumeSets.last.percent, 40);
      expect(env.engine.volumes.every((v) => v == 100), isTrue);
    });
  });

  test('UiPrefs 新字段持久化与默认值', () {
    final dir = Directory.systemTemp.createTempSync('anime_prefs_phase5_');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final store = UiPrefsStore(p.join(dir.path, 'ui-prefs.json'));
    expect(store.load().playerMode, PlayerMode.embedded);
    expect(store.load().anime4kMode, Anime4kMode.off);
    expect(store.load().danmakuEnabled, isTrue);
    expect(store.load().danmakuOpacity, 0.85);
    expect(store.load().opSkipSeconds, 90);
    expect(store.load().playerVolume, 100.0);

    // 字幕与弹幕扩展字段的默认值
    final defaults = store.load();
    expect(defaults.danmakuScroll, isTrue);
    expect(defaults.danmakuTop, isTrue);
    expect(defaults.danmakuBottom, isTrue);
    expect(defaults.danmakuSpecial, isTrue);
    expect(defaults.danmakuStroke, isTrue);
    expect(defaults.danmakuStrokeWidth, 1.8);
    expect(defaults.danmakuFontWeight, 5);
    expect(defaults.danmakuLineHeight, 1.5);
    expect(defaults.danmakuStaticDuration, 5.0);
    expect(defaults.danmakuFollowSpeed, isTrue);
    expect(defaults.danmakuMassive, isFalse);
    expect(defaults.danmakuSafeArea, isTrue);
    expect(defaults.danmakuTimeOffset, 0.0);
    expect(defaults.danmakuMarginTop, 0.0);
    expect(defaults.danmakuMarginBottom, 0.0);
    expect(defaults.danmakuBlockRegex, isEmpty);
    expect(defaults.subtitleFont, 'LXGW WenKai Mono');
    expect(defaults.subtitleFontSize, 55.0);
    expect(defaults.subtitleScale, 1.0);
    expect(defaults.subtitleColor, 'FFD766');
    expect(defaults.subtitleOutlineSize, 4.0);
    expect(defaults.subtitleOutlineColor, '000000');
    expect(defaults.subtitleBlur, 1.0);
    expect(defaults.subtitleMarginY, 8);
    expect(defaults.subtitleOverrideAss, isFalse);
    expect(defaults.subtitleAutoLoad, 'fuzzy');

    final saved = store.load().copyWith(
      playerMode: PlayerMode.external,
      anime4kMode: Anime4kMode.quality,
      anime4kShader: Anime4kShaderKind.compute,
      opSkipSeconds: 120,
      playerVolume: 62.5,
      danmakuEnabled: false,
      danmakuOpacity: 0.6,
      danmakuFontSize: 24,
      danmakuArea: 0.5,
      danmakuSpeed: 7,
      danmakuBlockWords: const ['剧透', '广告'],
      danmakuBlockRegex: const [r'^\[', '广告|刷屏'],
      danmakuScroll: false,
      danmakuTop: false,
      danmakuBottom: false,
      danmakuSpecial: false,
      danmakuStroke: false,
      danmakuStrokeWidth: 3.2,
      danmakuFontWeight: 7,
      danmakuLineHeight: 2.1,
      danmakuStaticDuration: 8.5,
      danmakuFollowSpeed: false,
      danmakuMassive: true,
      danmakuSafeArea: false,
      danmakuTimeOffset: 1.5,
      danmakuMarginTop: 36,
      danmakuMarginBottom: 72,
      subtitleFont: 'Microsoft YaHei',
      subtitleFontSize: 64,
      subtitleScale: 1.1,
      subtitleColor: 'FFFFFF',
      subtitleOutlineSize: 2.5,
      subtitleOutlineColor: '3B2A1A',
      subtitleBlur: 2.5,
      subtitleMarginY: 18,
      subtitleOverrideAss: true,
      subtitleAutoLoad: 'exact',
    );
    store.saveSync(saved);
    final loaded = store.load();
    expect(loaded.playerMode, PlayerMode.external);
    expect(loaded.anime4kMode, Anime4kMode.quality);
    expect(loaded.anime4kShader, Anime4kShaderKind.compute);
    expect(loaded.opSkipSeconds, 120);
    expect(loaded.playerVolume, 62.5);
    expect(loaded.danmakuEnabled, isFalse);
    expect(loaded.danmakuOpacity, 0.6);
    expect(loaded.danmakuFontSize, 24);
    expect(loaded.danmakuArea, 0.5);
    expect(loaded.danmakuSpeed, 7);
    expect(loaded.danmakuBlockWords, ['剧透', '广告']);
    expect(loaded.danmakuBlockRegex, [r'^\[', '广告|刷屏']);
    expect(loaded.danmakuScroll, isFalse);
    expect(loaded.danmakuTop, isFalse);
    expect(loaded.danmakuBottom, isFalse);
    expect(loaded.danmakuSpecial, isFalse);
    expect(loaded.danmakuStroke, isFalse);
    expect(loaded.danmakuStrokeWidth, 3.2);
    expect(loaded.danmakuFontWeight, 7);
    expect(loaded.danmakuLineHeight, 2.1);
    expect(loaded.danmakuStaticDuration, 8.5);
    expect(loaded.danmakuFollowSpeed, isFalse);
    expect(loaded.danmakuMassive, isTrue);
    expect(loaded.danmakuSafeArea, isFalse);
    expect(loaded.danmakuTimeOffset, 1.5);
    expect(loaded.danmakuMarginTop, 36);
    expect(loaded.danmakuMarginBottom, 72);
    expect(loaded.subtitleFont, 'Microsoft YaHei');
    expect(loaded.subtitleFontSize, 64);
    expect(loaded.subtitleScale, 1.1);
    expect(loaded.subtitleColor, 'FFFFFF');
    expect(loaded.subtitleOutlineSize, 2.5);
    expect(loaded.subtitleOutlineColor, '3B2A1A');
    expect(loaded.subtitleBlur, 2.5);
    expect(loaded.subtitleMarginY, 18);
    expect(loaded.subtitleOverrideAss, isTrue);
    expect(loaded.subtitleAutoLoad, 'exact');
  });
}

Map<String, dynamic> _readProgressFrom(String file) {
  return Map<String, dynamic>.from(
    jsonDecode(File(file).readAsStringSync()) as Map,
  );
}
