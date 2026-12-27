import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:anime_library/data/json_store.dart';
import 'package:anime_library/data/models.dart';
import 'package:anime_library/data/player/danmaku_prefetch.dart';
import 'package:anime_library/data/player/external_mpv_service.dart';
import 'package:anime_library/data/player/mpv_pipe.dart';
import 'package:anime_library/data/player/mpv_window.dart';
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

// ---------------------------------------------------------------------------
// 假命名管道服务器（FFI），用于验证 mpv_pipe 的协议解析。
// ---------------------------------------------------------------------------

typedef _CreateNamedPipeWNative =
    IntPtr Function(
      Pointer<Utf16>,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Pointer<Void>,
    );
typedef _CreateNamedPipeWDart =
    int Function(
      Pointer<Utf16>,
      int,
      int,
      int,
      int,
      int,
      int,
      Pointer<Void>,
    );
typedef _TwoArgNative = Int32 Function(IntPtr, Pointer<Void>);
typedef _TwoArgDart = int Function(int, Pointer<Void>);
typedef _ReadFileNative =
    Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Void>);
typedef _ReadFileDart =
    int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>);
typedef _WriteFileNative =
    Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Void>);
typedef _WriteFileDart =
    int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>);
typedef _OneArgHandleNative = Int32 Function(IntPtr);
typedef _OneArgHandleDart = int Function(int);

void _pipeWrite(_WriteFileDart writeFile, int handle, String text, Pointer<Uint32> written) {
  final payload = utf8.encode(text);
  final ptr = calloc<Uint8>(payload.length);
  try {
    ptr.asTypedList(payload.length).setAll(0, payload);
    writeFile(handle, ptr, payload.length, written, nullptr);
  } finally {
    calloc.free(ptr);
  }
}

void _pipeServerMain(List<Object> args) {
  final ready = args[0] as SendPort;
  final name = args[1] as String;
  final lib = DynamicLibrary.open('kernel32.dll');
  final createNamedPipe = lib.lookupFunction<_CreateNamedPipeWNative, _CreateNamedPipeWDart>(
    'CreateNamedPipeW',
  );
  final connect = lib.lookupFunction<_TwoArgNative, _TwoArgDart>('ConnectNamedPipe');
  final readFile = lib.lookupFunction<_ReadFileNative, _ReadFileDart>('ReadFile');
  final writeFile = lib.lookupFunction<_WriteFileNative, _WriteFileDart>('WriteFile');
  final disconnect = lib.lookupFunction<_OneArgHandleNative, _OneArgHandleDart>(
    'DisconnectNamedPipe',
  );
  final closeHandle = lib.lookupFunction<_OneArgHandleNative, _OneArgHandleDart>('CloseHandle');
  final namePtr = name.toNativeUtf16();
  final handle = createNamedPipe(namePtr, 3, 0, 255, 65536, 65536, 0, nullptr);
  calloc.free(namePtr);
  if (handle == -1 || handle == 0) {
    ready.send(null);
    return;
  }
  ready.send('ready');
  connect(handle, nullptr);
  final state = <String, Object?>{
    'path': r'C:\videos\ep01.mkv',
    'pause': true,
    'time-pos': 12.5,
    'duration': 1440.5,
    'media-title': '第 1 集',
    'pid': 4242,
    'idle-active': false,
  };
  const bufSize = 8192;
  final readBuf = calloc<Uint8>(bufSize);
  final written = calloc<Uint32>();
  final bytesRead = calloc<Uint32>();
  const decoder = Utf8Decoder(allowMalformed: true);
  var pending = '';
  var eventSent = false;
  try {
    while (true) {
      final ok = readFile(handle, readBuf, bufSize, bytesRead, nullptr);
      if (ok == 0) break;
      final n = bytesRead.value;
      if (n == 0) continue;
      pending += decoder.convert(readBuf.asTypedList(n));
      while (true) {
        final idx = pending.indexOf('\n');
        if (idx < 0) break;
        final line = pending.substring(0, idx).trim();
        pending = pending.substring(idx + 1);
        if (line.isEmpty) continue;
        final msg = jsonDecode(line) as Map<String, dynamic>;
        final cmd = msg['command'] as List;
        final rid = msg['request_id'];
        final op = '${cmd[0]}';
        if (!eventSent) {
          eventSent = true;
          // mpv 会在响应之间夹杂事件行；客户端必须忽略它们。
          _pipeWrite(writeFile, handle, '{"event":"file-loaded"}\n', written);
        }
        String out;
        if (op == 'get_property') {
          final key = '${cmd[1]}';
          out = state.containsKey(key)
              ? jsonEncode({'request_id': rid, 'error': 'success', 'data': state[key]})
              : jsonEncode({'request_id': rid, 'error': 'property unavailable'});
        } else if (op == 'set_property') {
          state['${cmd[1]}'] = cmd[2];
          out = jsonEncode({'request_id': rid, 'error': 'success'});
        } else if (op == 'cycle') {
          state['pause'] = !(state['pause'] == true);
          out = jsonEncode({'request_id': rid, 'error': 'success'});
        } else {
          out = jsonEncode({'request_id': rid, 'error': 'success'});
        }
        _pipeWrite(writeFile, handle, '$out\n', written);
      }
    }
  } finally {
    disconnect(handle);
    closeHandle(handle);
    calloc.free(readBuf);
    calloc.free(written);
    calloc.free(bytesRead);
  }
}

Future<String> _startPipeServer(String name) async {
  final port = ReceivePort();
  await Isolate.spawn(_pipeServerMain, [port.sendPort, name]);
  final message = await port.first;
  expect(message, 'ready');
  return name;
}

// ---------------------------------------------------------------------------
// 假 MPV IPC：记录命令并按内存状态回复。
// ---------------------------------------------------------------------------

class _FakeMpv {
  bool connected = false;
  bool idleActive = false;
  final List<List<dynamic>> calls = [];
  final Map<String, Object?> props = {
    'path': r'C:\videos\ep01.mkv',
    'pause': true,
    'time-pos': 12.5,
    'duration': 1440.5,
    'media-title': 'EP01',
    'pid': 4242,
  };
  final Map<String, String> failOn = {};

  Future<List<MpvIpcReply>> run(
    String pipe,
    List<List<dynamic>> commands, {
    int timeoutMs = 700,
  }) async {
    if (!connected) throw MpvPipeException('MPV 未连接', notConnected: true);
    final out = <MpvIpcReply>[];
    for (final c in commands) {
      calls.add(List<dynamic>.of(c));
      final op = '${c[0]}';
      final injected = failOn[op];
      if (injected != null) {
        out.add(MpvIpcReply(ok: false, error: injected));
        continue;
      }
      if (op == 'get_property') {
        final key = '${c[1]}';
        if (key == 'idle-active') {
          out.add(MpvIpcReply(ok: true, data: idleActive));
        } else if (props.containsKey(key)) {
          out.add(MpvIpcReply(ok: true, data: props[key]));
        } else {
          out.add(const MpvIpcReply(ok: false, error: 'property unavailable'));
        }
      } else if (op == 'set_property') {
        props['${c[1]}'] = c[2];
        out.add(const MpvIpcReply(ok: true));
      } else if (op == 'cycle') {
        props['pause'] = !(props['pause'] == true);
        out.add(const MpvIpcReply(ok: true));
      } else {
        out.add(const MpvIpcReply(ok: true));
      }
    }
    return out;
  }
}

class _FakeJob implements DanmakuJobHandle {
  _FakeJob(this.spec);

  final DanmakuJobSpec spec;
  final Completer<void> _exit = Completer<void>();
  bool killed = false;

  @override
  Future<void> get exited => _exit.future;

  @override
  void kill() {
    killed = true;
    if (!_exit.isCompleted) _exit.complete();
  }

  void exit() {
    if (!_exit.isCompleted) _exit.complete();
  }
}

Episode _makeEp(
  int num, {
  String src = 'A',
  String ver = 'WEB',
  String season = 'S1',
}) => Episode(
  kind: 'main',
  num: num,
  src: src,
  ver: ver,
  season: season,
  file: '$src-$ver-$season-$num.mp4',
);

String _expectedDanmakuKey(String video) {
  final normalized = video.replaceAll('\\', '/').replaceAllMapped(
    RegExp('[A-Z]'),
    (m) => m.group(0)!.toLowerCase(),
  );
  return sha256.convert(utf8.encode(normalized)).toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('danmaku target / playlist (port of tests/danmaku.cjs)', () {
    test('resume target, wrapped episode, release, season, OP and extras', () {
      final dir = r'C:\demo';
      final a = _makeEp(1);
      final b = _makeEp(2)..path = p.windows.join(dir, 'wrapped', '2.mp4');
      final c = _makeEp(3);
      final show = Show(
        id: 's',
        title: 't',
        dir: dir,
        episodes: [
          Episode(kind: 'oped', file: 'op.mp4'),
          a,
          _makeEp(2, src: 'B'),
          _makeEp(2, ver: 'BD'),
          _makeEp(2, season: 'S2'),
          b,
          Episode(kind: 'ova', file: 'sp.mp4'),
          c,
        ],
      );
      expect(danmakuTarget(show), same(a));
      show.current = _makeEp(1)..watched = true;
      expect(danmakuTarget(show), same(show.current));
      show.current!.finished = true;
      expect(danmakuTarget(show), same(b));

      String ep(int num) => p.windows.join(dir, 'A-WEB-S1-$num.mp4');
      expect(danmakuPlaylist([show], ep(1)), [ep(1), b.path, ep(3)]);
      expect(danmakuPlaylist([show], b.path), [b.path, ep(3)]);
      expect(danmakuPlaylist([show], p.windows.join(dir, 'op.mp4')), [
        p.windows.join(dir, 'op.mp4'),
      ]);

      show.current = _makeEp(3)..finished = true;
      expect(danmakuTarget(show), isNull);
      expect(
        danmakuTarget(
          Show(
            id: 'x',
            title: 'x',
            dir: dir,
            episodes: [Episode(kind: 'ova')],
          ),
        ),
        isNull,
      );
      expect(danmakuTarget(null), isNull);
    });
  });

  group('DanmakuPrefetcher', () {
    late Directory root;
    late String mpv;
    late String home;
    late String cacheDir;
    late String showDir;
    late Show show;

    // current 为已看未看完的第 2 集 → 预取目标是当前集。
    String videoPath() => p.windows.join(showDir, 'A-WEB-S1-2.mp4');

    setUp(() {
      root = Directory.systemTemp.createTempSync('anime-danmaku-test-');
      mpv = p.windows.join(root.path, 'mpv.exe');
      File(mpv).writeAsStringSync('');
      home = p.windows.join(root.path, 'portable_config');
      cacheDir = p.windows.join(home, 'script-data', 'uosc_danmaku_cache');
      final plugin = p.windows.join(home, 'scripts', 'uosc_danmaku');
      Directory(p.windows.join(plugin, 'modules')).createSync(recursive: true);
      File(p.windows.join(plugin, 'modules', 'library.lua')).writeAsStringSync('');
      showDir = p.windows.join(root.path, 'lib');
      Directory(showDir).createSync();
      File(videoPath()).writeAsStringSync('video');
      show = Show(
        id: 's1',
        title: '测试番',
        dir: showDir,
        episodes: [_makeEp(1), _makeEp(2), _makeEp(3)],
        current: _makeEp(2)..watched = true,
      );
    });

    tearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('skips when disabled, offline, wrong mpv, missing plugin or no target', () async {
      final prefetcher = DanmakuPrefetcher(
        spawn: (_) async => fail('should not spawn'),
      );
      Future<Map<String, dynamic>> run({
        bool enabled = true,
        bool offline = false,
        String? exe,
        Show? s,
      }) => prefetcher.prefetch(
        danmakuPrefetch: enabled,
        mpv: exe ?? mpv,
        offline: offline,
        show: s ?? show,
      );
      expect(await run(enabled: false), {'state': 'skip'});
      expect(await run(offline: true), {'state': 'skip'});
      expect(await run(exe: p.windows.join(root.path, 'vlc.exe')), {
        'state': 'skip',
      });
      expect(
        await run(
          s: Show(
            id: 'o',
            title: 'o',
            dir: showDir,
            episodes: [Episode(kind: 'ova', file: 'sp.mp4')],
          ),
        ),
        {'state': 'skip'},
      );
      Directory(p.windows.join(home, 'scripts')).deleteSync(recursive: true);
      expect(await run(), {'state': 'skip'});
    });

    test('runs a job, accepts the ready answer and reuses the cache', () async {
      final jobs = <_FakeJob>[];
      var now = 1000;
      final prefetcher = DanmakuPrefetcher(
        spawn: (spec) async {
          final job = _FakeJob(spec);
          jobs.add(job);
          return job;
        },
        nowSec: () => now,
      );
      final key = _expectedDanmakuKey(videoPath());
      final future = prefetcher.prefetch(
        danmakuPrefetch: true,
        mpv: mpv,
        offline: false,
        show: show,
      );
      // 第二次调用在 spawn 尚未完成时发出，必须复用同一个任务。
      final duplicate = prefetcher.prefetch(
        danmakuPrefetch: true,
        mpv: mpv,
        offline: false,
        show: show,
      );
      await Future<void>.delayed(Duration.zero);
      expect(jobs, hasLength(1));
      final spec = jobs.single.spec;
      expect(spec.exe, mpv);
      expect(spec.cwd, p.windows.dirname(mpv));
      expect(spec.environment, {'ANIME_LIBRARY_DANMAKU_JOB': key});
      expect(spec.args, contains('--config-dir=$home'));
      expect(spec.args, contains('--script=${p.windows.join(home, 'scripts', 'uosc_danmaku')}'));
      expect(spec.args, contains('--vo=null'));
      expect(spec.args, contains('--ao=null'));
      expect(spec.args, contains('--input-ipc-server='));

      final jobFile = File(p.windows.join(cacheDir, 'library-$key.json'));
      final job = jsonDecode(jobFile.readAsStringSync()) as Map<String, dynamic>;
      expect(job['state'], 'pending');
      expect(job['path'], videoPath());
      expect(job['created'], 1000);
      final token = job['token'] as String;
      expect(token, hasLength(24));

      // 插件结果：先写临时结果文件，进程退出后由预取器改名。
      File(p.windows.join(cacheDir, '7.json')).writeAsStringSync('{"state":"ready"}');
      File('${jobFile.path}.$token').writeAsStringSync(
        jsonEncode({'state': 'ready', 'created': 1000, 'id': 7}),
      );
      jobs.single.exit();
      final result = await future;
      expect(result, {'state': 'ready', 'num': 2});
      expect(await duplicate, {'state': 'ready', 'num': 2});
      expect(File('${jobFile.path}.$token').existsSync(), isFalse);
      final cached = jsonDecode(jobFile.readAsStringSync()) as Map<String, dynamic>;
      expect(cached['state'], 'ready');
      expect(cached['id'], 7);

      now += 100;
      final again = await prefetcher.prefetch(
        danmakuPrefetch: true,
        mpv: mpv,
        offline: false,
        show: show,
      );
      expect(again, {'state': 'ready', 'num': 2});
      expect(jobs, hasLength(1));

      // 超过 20 分钟后重新生成。
      now += 1300;
      final stale = prefetcher.prefetch(
        danmakuPrefetch: true,
        mpv: mpv,
        offline: false,
        show: show,
      );
      await Future<void>.delayed(Duration.zero);
      expect(jobs, hasLength(2));
      final job2 = jsonDecode(jobFile.readAsStringSync()) as Map<String, dynamic>;
      File('${jobFile.path}.${job2['token']}').writeAsStringSync(
        jsonEncode({'state': 'skip'}),
      );
      jobs.last.exit();
      expect(await stale, {'state': 'skip', 'num': 2});
      expect(jobFile.existsSync(), isFalse);
    });

    test('caches miss for 60 seconds and accepts matched', () async {
      final jobs = <_FakeJob>[];
      var now = 5000;
      final prefetcher = DanmakuPrefetcher(
        spawn: (spec) async {
          final job = _FakeJob(spec);
          jobs.add(job);
          return job;
        },
        nowSec: () => now,
      );
      final key = _expectedDanmakuKey(videoPath());
      final jobFile = File(p.windows.join(cacheDir, 'library-$key.json'));

      Future<Map<String, dynamic>> run() => prefetcher.prefetch(
        danmakuPrefetch: true,
        mpv: mpv,
        offline: false,
        show: show,
      );

      final first = run();
      await Future<void>.delayed(Duration.zero);
      final t1 = (jsonDecode(jobFile.readAsStringSync()) as Map)['token'];
      File('${jobFile.path}.$t1').writeAsStringSync(
        jsonEncode({'state': 'miss', 'created': 5000}),
      );
      jobs.last.exit();
      expect(await first, {'state': 'miss', 'num': 2});

      now += 30;
      expect(await run(), {'state': 'miss', 'num': 2});
      expect(jobs, hasLength(1));

      now += 40;
      final second = run();
      await Future<void>.delayed(Duration.zero);
      expect(jobs, hasLength(2));
      final t2 = (jsonDecode(jobFile.readAsStringSync()) as Map)['token'];
      File('${jobFile.path}.$t2').writeAsStringSync(
        jsonEncode({'state': 'matched', 'created': 5070, 'id': 9}),
      );
      jobs.last.exit();
      expect(await second, {'state': 'matched', 'num': 2});
    });

    test('spawn failure cleans up and reports skip', () async {
      final prefetcher = DanmakuPrefetcher(
        spawn: (_) async => throw const ProcessException('mpv', [], 'boom'),
        nowSec: () => 100,
      );
      final result = await prefetcher.prefetch(
        danmakuPrefetch: true,
        mpv: mpv,
        offline: false,
        show: show,
      );
      expect(result, {'state': 'skip', 'num': 2});
      final key = _expectedDanmakuKey(videoPath());
      expect(
        File(p.windows.join(cacheDir, 'library-$key.json')).existsSync(),
        isFalse,
      );
    });
  });

  group('ExternalMpvService', () {
    late Directory root;
    late String mpvExe;
    late _FakeMpv fake;

    String file(String name) => p.windows.join(root.path, 'videos', name);

    setUp(() {
      root = Directory.systemTemp.createTempSync('anime-mpv-test-');
      Directory(p.windows.join(root.path, 'data')).createSync();
      Directory(p.windows.join(root.path, 'mpv')).createSync();
      File(
        p.windows.join(root.path, 'mpv', 'anime_library_bridge.lua'),
      ).writeAsStringSync('');
      mpvExe = p.windows.join(root.path, 'mpv.exe');
      File(mpvExe).writeAsStringSync('');
      fake = _FakeMpv();
    });

    tearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    ExternalMpvService makeService({
      bool reusePlayer = true,
      bool autoNext = true,
      String? mpv,
      MpvWindowOpener? revealWindow,
      MpvProcessSpawn? spawn,
      int Function()? nowMs,
      bool isWindows = true,
    }) => ExternalMpvService(
      root: root.path,
      getConfig: () => PlayerConfig(
        mpv: mpv ?? mpvExe,
        reusePlayer: reusePlayer,
        autoNext: autoNext,
      ),
      pipeRunner: fake.run,
      revealWindow:
          revealWindow ??
          (pid) async => MpvWindowResult(ok: true, shown: true, windowCount: 1),
      spawn: spawn ?? (exe, args, {required cwd}) async {},
      nowMs: nowMs ?? () => 1700000000000,
      isWindows: isWindows,
      playlistTtl: Duration.zero,
      startupRetryDelay: Duration.zero,
    );

    test('base pipe derives from root hash and pipe missing reports offline', () async {
      final svc = makeService();
      expect(
        svc.basePipe,
        r'\\.\pipe\anime-library-' + sha1Hex(root.path).substring(0, 12),
      );
      expect(await svc.status(), {'connected': false});
    });

    test('status reads properties in one batch', () async {
      fake.connected = true;
      final svc = makeService();
      final status = await svc.status();
      expect(status, {
        'connected': true,
        'path': r'C:\videos\ep01.mkv',
        'paused': true,
        'position': 12.5,
        'duration': 1440.5,
        'title': 'EP01',
      });
      fake.props.remove('path');
      final idle = await svc.status();
      expect(idle['connected'], false);
      expect(idle['path'], isNull);
      expect(idle['paused'], true);
      expect(idle['position'], 12.5);
      expect(idle['duration'], 1440.5);
      expect(idle['title'], 'EP01');
      fake.props.clear();
      final empty = await svc.status();
      expect(empty, {
        'connected': false,
        'path': null,
        'paused': null,
        'position': 0,
        'duration': 0,
        'title': '',
      });
    });

    test('play fresh launches mpv with playlist and reveals the window', () async {
      final a = file('01.mkv');
      final b = file('02.mkv');
      final c = file('03.mkv');
      final spawns = <List<Object>>[];
      String? playlistText;
      final pids = <int>[];
      final svc = makeService(
        reusePlayer: false,
        autoNext: true,
        revealWindow: (pid) async {
          pids.add(pid);
          return const MpvWindowResult(ok: true, shown: true, windowCount: 1);
        },
        spawn: (exe, args, {required cwd}) async {
          spawns.add([exe, args, cwd]);
          fake.connected = true;
          final pl = args.firstWhere((s) => s.startsWith('--playlist=')).substring(11);
          playlistText = File(pl).readAsStringSync();
        },
      );
      final result = await svc.play(b, episodes: [a, b, c]);
      expect(result, {
        'ok': true,
        'reused': false,
        'queued': 2,
        'windowShown': true,
      });
      expect(spawns, hasLength(1));
      final exe = spawns.single[0] as String;
      final args = spawns.single[1] as List<String>;
      final cwd = spawns.single[2] as String;
      expect(exe, mpvExe);
      expect(cwd, p.windows.dirname(mpvExe));
      expect(args, contains('--input-ipc-server=${svc.basePipe}-1700000000000'));
      expect(args, contains('--force-window=immediate'));
      expect(args, contains('--window-minimized=no'));
      expect(
        args,
        contains('--script=${p.windows.join(root.path, 'mpv', 'anime_library_bridge.lua')}'),
      );
      final dataDir = p.windows.join(root.path, 'data').replaceAll('\\', '/');
      expect(
        args,
        contains('--script-opts-append=anime_library_bridge-data_dir=$dataDir'),
      );
      expect(args, contains('--script-opts-append=uosc-autoload=no'));
      final playlist = p.windows.join(root.path, 'data', 'play-1700000000000.m3u');
      expect(args, contains('--playlist=$playlist'));
      expect(playlistText, '#EXTM3U\n$b\n$c\n');
      expect(File(playlist).existsSync(), isFalse);
      expect(pids, [4242]);
      // 启动后先探测 idle-active（管道未就绪的尝试不计入成功调用），随后 reveal。
      expect(
        fake.calls,
        [
          ['get_property', 'idle-active'],
          ['set_property', 'force-window', 'yes'],
          ['set_property', 'window-minimized', false],
          ['get_property', 'pid'],
        ],
      );
    });

    test('play queue respects autoNext and unknown files', () async {
      fake.connected = true;
      final svc = makeService(reusePlayer: true, autoNext: false);
      final a = file('a.mkv');
      final b = file('b.mkv');
      final r1 = await svc.play(a, episodes: [a, b]);
      expect(r1['reused'], true);
      expect(r1['queued'], 1);
      expect(fake.calls.where((c) => c[0] == 'loadfile').toList(), [
        ['loadfile', a, 'replace'],
      ]);

      fake.calls.clear();
      final svc2 = makeService(reusePlayer: true, autoNext: true);
      final r2 = await svc2.play('missing.mkv', episodes: [a, b]);
      expect(r2['queued'], 1);
      expect(fake.calls.where((c) => c[0] == 'loadfile').toList(), [
        ['loadfile', 'missing.mkv', 'replace'],
      ]);
    });

    test('reuse path loads file, appends queue and unpauses without spawning', () async {
      fake.connected = true;
      final a = file('01.mkv');
      final b = file('02.mkv');
      final c = file('03.mkv');
      var spawned = false;
      final svc = makeService(
        reusePlayer: true,
        autoNext: true,
        spawn: (exe, args, {required cwd}) async => spawned = true,
      );
      final result = await svc.play(b, episodes: [a, b, c]);
      expect(result, {
        'ok': true,
        'reused': true,
        'queued': 2,
        'windowShown': true,
      });
      expect(spawned, isFalse);
      expect(fake.props['pause'], false);
      expect(fake.calls, [
        ['get_property', 'idle-active'],
        ['loadfile', b, 'replace'],
        ['loadfile', c, 'append'],
        ['set_property', 'pause', false],
        ['set_property', 'force-window', 'yes'],
        ['set_property', 'window-minimized', false],
        ['get_property', 'pid'],
      ]);
    });

    test('reuse falls back to launching when not connected', () async {
      final a = file('01.mkv');
      var spawnCount = 0;
      final svc = makeService(
        reusePlayer: true,
        autoNext: true,
        spawn: (exe, args, {required cwd}) async {
          spawnCount++;
          fake.connected = true;
        },
      );
      final result = await svc.play(a, episodes: [a]);
      expect(result['reused'], false);
      expect(spawnCount, 1);
      expect(svc.pipe, svc.basePipe);
    });

    test('reuse rethrows non-connection errors', () async {
      fake.connected = true;
      fake.failOn['loadfile'] = 'loading failed';
      final svc = makeService(reusePlayer: true);
      await expectLater(
        svc.play(file('01.mkv'), episodes: [file('01.mkv')]),
        throwsA(
          isA<MpvPipeException>()
              .having((e) => e.message, 'message', 'loadfile: loading failed')
              .having((e) => e.notConnected, 'notConnected', false),
        ),
      );
    });

    test('rejects missing mpv and concurrent launches', () async {
      final svc = makeService(mpv: p.windows.join(root.path, 'nope.exe'));
      await expectLater(
        svc.play(file('01.mkv')),
        throwsA(
          isA<ExternalMpvException>().having(
            (e) => e.message,
            'message',
            '请先在「软件设置」中选择 MPV',
          ),
        ),
      );

      final gate = Completer<void>();
      final slow = makeService(
        reusePlayer: false,
        spawn: (exe, args, {required cwd}) async {
          await gate.future;
          fake.connected = true;
        },
      );
      final first = slow.play(file('01.mkv'));
      await Future<void>.delayed(Duration.zero);
      await expectLater(
        slow.play(file('02.mkv')),
        throwsA(
          isA<ExternalMpvException>().having(
            (e) => e.message,
            'message',
            'MPV 正在启动，请稍候',
          ),
        ),
      );
      gate.complete();
      final result = await first;
      expect(result['ok'], true);
    });

    test('reveal warnings when window is not ready or reveal fails', () async {
      final a = file('01.mkv');
      fake.connected = true;
      final hidden = makeService(
        reusePlayer: true,
        revealWindow: (pid) async =>
            const MpvWindowResult(ok: true, shown: false, windowCount: 0),
      );
      final r1 = await hidden.play(a, episodes: [a]);
      expect(r1['windowShown'], false);
      expect(r1['warning'], '播放已启动，窗口尚未就绪；可点「显示 MPV」恢复窗口');

      final failing = makeService(
        reusePlayer: true,
        revealWindow: (pid) async =>
            const MpvWindowResult(ok: false, shown: false, error: '无效的播放器进程'),
      );
      final r2 = await failing.play(a, episodes: [a]);
      expect(r2['windowShown'], false);
      expect(r2['warning'], '播放已启动，显示窗口失败：无效的播放器进程');

      fake.props.remove('pid');
      final broken = makeService(reusePlayer: true);
      final r3 = await broken.play(a, episodes: [a]);
      expect(r3['windowShown'], false);
      expect(
        r3['warning'],
        '播放已启动，显示窗口失败：get_property: property unavailable',
      );
    });

    test('reveal skips window helper on non-Windows', () async {
      fake.connected = true;
      var called = false;
      final svc = makeService(
        isWindows: false,
        revealWindow: (pid) async {
          called = true;
          return const MpvWindowResult(ok: true, shown: true);
        },
      );
      final result = await svc.reveal();
      expect(result, {'ok': true, 'windowShown': true});
      expect(called, isFalse);
    });

    test('control maps actions to mpv commands and validates show', () async {
      fake.connected = true;
      final svc = makeService();
      expect(await svc.control('pause'), {'ok': true});
      expect(fake.props['pause'], false);
      await svc.control('next');
      await svc.control('previous');
      expect(fake.calls, [
        ['cycle', 'pause'],
        ['playlist-next', 'weak'],
        ['playlist-prev', 'weak'],
      ]);
      expect(await svc.control('show'), {'ok': true, 'windowShown': true});

      final hidden = makeService(
        revealWindow: (pid) async =>
            const MpvWindowResult(ok: true, shown: false),
      );
      await expectLater(
        hidden.control('show'),
        throwsA(
          isA<ExternalMpvException>().having(
            (e) => e.message,
            'message',
            'MPV 窗口尚未创建，请稍后再试',
          ),
        ),
      );
      await expectLater(
        svc.control('bogus'),
        throwsA(
          isA<ExternalMpvException>().having(
            (e) => e.message,
            'message',
            '未知播放操作',
          ),
        ),
      );
    });
  });

  group('mpv_pipe / mpv_window (Windows FFI)', () {
    test('missing pipe reports MPV 未连接', () {
      if (!Platform.isWindows) return;
      final name = r'\\.\pipe\anime-library-test-missing-' + sha1Hex('${DateTime.now().microsecondsSinceEpoch}').substring(0, 8);
      expect(
        () => mpvPipeRunSync(name, [
          ['get_property', 'pid'],
        ], timeoutMs: 100),
        throwsA(
          isA<MpvPipeException>()
              .having((e) => e.message, 'message', 'MPV 未连接')
              .having((e) => e.notConnected, 'notConnected', true),
        ),
      );
    });

    test('sync batch ignores events, preserves order and maps errors', () async {
      if (!Platform.isWindows) return;
      final name = r'\\.\pipe\anime-library-test-' +
          sha1Hex('${DateTime.now().microsecondsSinceEpoch}-s').substring(0, 10);
      await _startPipeServer(name);
      final replies = mpvPipeRunSync(name, [
        ['get_property', 'pid'],
        ['set_property', 'pause', false],
        ['get_property', 'pause'],
        ['get_property', 'nope'],
        ['get_property', 'media-title'],
      ]);
      expect(replies, hasLength(5));
      expect(replies[0].ok, true);
      expect(replies[0].data, 4242);
      expect(replies[1].ok, true);
      expect(replies[2].ok, true);
      expect(replies[2].data, false);
      expect(replies[3].ok, false);
      expect(replies[3].error, 'property unavailable');
      expect(replies[4].data, '第 1 集');
    });

    test('async runner works through Isolate.run', () async {
      if (!Platform.isWindows) return;
      final name = r'\\.\pipe\anime-library-test-' +
          sha1Hex('${DateTime.now().microsecondsSinceEpoch}-a').substring(0, 10);
      await _startPipeServer(name);
      final replies = await mpvPipeRun(name, [
        ['get_property', 'duration'],
        ['get_property', 'media-title'],
      ]);
      expect(replies.map((r) => r.data).toList(), [1440.5, '第 1 集']);
    });

    test('window helpers reject invalid pids safely', () {
      if (!Platform.isWindows) return;
      expect(findMpvWindowsSync(0), isEmpty);
      final result = revealMpvWindowSync(999999);
      expect(result.ok, isFalse);
      expect(result.error, '无效的播放器进程');
    });
  });
}
