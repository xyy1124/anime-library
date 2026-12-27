import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../json_store.dart';
import 'mpv_pipe.dart';
import 'mpv_window.dart';

class PlayerConfig {
  const PlayerConfig({
    required this.mpv,
    required this.reusePlayer,
    required this.autoNext,
  });

  final String mpv;
  final bool reusePlayer;
  final bool autoNext;
}

typedef PlayerConfigReader = PlayerConfig Function();

typedef MpvIpcRunner =
    Future<List<MpvIpcReply>> Function(
      String pipe,
      List<List<dynamic>> commands, {
      int timeoutMs,
    });

typedef MpvWindowOpener = Future<MpvWindowResult> Function(int pid);

typedef MpvProcessSpawn =
    Future<void> Function(String exe, List<String> args, {required String cwd});

/// 外部播放器调用失败（统一携带可直接展示给用户的中文消息）。
class ExternalMpvException implements Exception {
  ExternalMpvException(this.message, {this.notConnected = false});

  final String message;
  final bool notConnected;

  @override
  String toString() => message;
}

Future<void> _defaultSpawn(
  String exe,
  List<String> args, {
  required String cwd,
}) async {
  // detached：MPV 是用户可见的播放器，不隐藏窗口、不随本进程退出。
  await Process.start(
    exe,
    args,
    workingDirectory: cwd,
    mode: ProcessStartMode.detached,
  );
}

String _errorMessage(Object error) {
  if (error is MpvPipeException) return error.message;
  if (error is ExternalMpvException) return error.message;
  return error.toString();
}

/// 外接 mpv-lazy 播放服务。移植自旧版 `player.js`：
/// Windows 命名管道 JSON IPC（[mpvPipeRun]）替代 Node net.connect，
/// 窗口恢复（[revealMpvWindow]）替代 `PlayerWindow.exe --show`。
class ExternalMpvService {
  ExternalMpvService({
    required this.root,
    required this.getConfig,
    MpvIpcRunner? pipeRunner,
    MpvWindowOpener? revealWindow,
    MpvProcessSpawn? spawn,
    int Function()? nowMs,
    bool? isWindows,
    this.playlistTtl = const Duration(seconds: 60),
    this.startupRetryDelay = const Duration(milliseconds: 100),
  }) : _run = pipeRunner ?? mpvPipeRun,
       _revealWindow = revealWindow ?? revealMpvWindow,
       _spawn = spawn ?? _defaultSpawn,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch),
       _isWindows = isWindows ?? Platform.isWindows,
       basePipe = r'\\.\pipe\anime-library-' + sha1Hex(root).substring(0, 12);

  final String root;
  final PlayerConfigReader getConfig;
  final MpvIpcRunner _run;
  final MpvWindowOpener _revealWindow;
  final MpvProcessSpawn _spawn;
  final int Function() _nowMs;
  final bool _isWindows;
  final Duration playlistTtl;
  final Duration startupRetryDelay;
  final String basePipe;

  String _pipe = '';
  bool _launching = false;

  String get pipe => _pipe.isEmpty ? basePipe : _pipe;

  Future<Object?> _command(
    List<dynamic> command, {
    int timeoutMs = 700,
  }) async {
    final replies = await _run(pipe, [command], timeoutMs: timeoutMs);
    if (replies.isEmpty) {
      throw MpvPipeException('MPV 未连接', notConnected: true);
    }
    final reply = replies.first;
    if (!reply.ok) {
      throw MpvPipeException('${command.first}: ${reply.error}');
    }
    return reply.data;
  }

  /// 对外暴露的单条命令调用（调试/测试用）。
  Future<Object?> command(
    List<dynamic> command, {
    int timeoutMs = 700,
  }) => _command(command, timeoutMs: timeoutMs);

  static bool _truthy(Object? value) {
    if (value == null || value == false) return false;
    if (value is num) return value != 0;
    if (value is String) return value.isNotEmpty;
    return true;
  }

  Future<Map<String, dynamic>> status() async {
    try {
      final replies = await _run(pipe, const [
        ['get_property', 'path'],
        ['get_property', 'pause'],
        ['get_property', 'time-pos'],
        ['get_property', 'duration'],
        ['get_property', 'media-title'],
      ], timeoutMs: 700);
      Object? val(int i) =>
          i < replies.length && replies[i].ok ? replies[i].data : null;
      final pathValue = val(0);
      final position = val(2);
      final duration = val(3);
      final title = val(4);
      return {
        'connected': _truthy(pathValue),
        'path': pathValue,
        'paused': val(1),
        'position': _truthy(position) ? position : 0,
        'duration': _truthy(duration) ? duration : 0,
        'title': _truthy(title) ? title : '',
      };
    } catch (_) {
      return {'connected': false};
    }
  }

  Future<Map<String, dynamic>> reveal() async {
    try {
      await _command(['set_property', 'force-window', 'yes']);
    } catch (_) {}
    try {
      await _command(['set_property', 'window-minimized', false]);
    } catch (_) {}
    final pidRaw = await _command(['get_property', 'pid']);
    if (!_isWindows) return {'ok': true, 'windowShown': true};
    final pid = pidRaw is num
        ? pidRaw.toInt()
        : int.tryParse('${pidRaw ?? ''}') ?? 0;
    final result = await _revealWindow(pid);
    if (!result.ok) {
      throw ExternalMpvException(result.error ?? '未能恢复 MPV 窗口');
    }
    return {'ok': true, 'windowShown': result.shown};
  }

  Future<Map<String, dynamic>> revealAfterPlay() async {
    try {
      final result = await reveal();
      final shown = result['windowShown'] == true;
      return {
        'windowShown': shown,
        if (!shown) 'warning': '播放已启动，窗口尚未就绪；可点「显示 MPV」恢复窗口',
      };
    } catch (error) {
      return {
        'windowShown': false,
        'warning': '播放已启动，显示窗口失败：${_errorMessage(error)}',
      };
    }
  }

  Future<Map<String, dynamic>> play(
    String file, {
    List<String> episodes = const [],
  }) async {
    final config = getConfig();
    if (config.mpv.isEmpty || !File(config.mpv).existsSync()) {
      throw ExternalMpvException('请先在「软件设置」中选择 MPV');
    }
    if (_launching) throw ExternalMpvException('MPV 正在启动，请稍候');
    List<String> queue;
    if (config.autoNext && episodes.isNotEmpty) {
      final index = episodes.indexOf(file);
      queue = index < 0 ? <String>[] : episodes.sublist(index);
    } else {
      queue = <String>[file];
    }
    if (queue.isEmpty || queue.first != file) queue = <String>[file];
    if (config.reusePlayer) {
      try {
        await _command(['get_property', 'idle-active']);
        await _command(['loadfile', file, 'replace']);
        for (final next in queue.skip(1)) {
          await _command(['loadfile', next, 'append']);
        }
        await _command(['set_property', 'pause', false]);
        return {
          'ok': true,
          'reused': true,
          'queued': queue.length,
          ...await revealAfterPlay(),
        };
      } on MpvPipeException catch (e) {
        if (!e.notConnected) rethrow;
      } on ExternalMpvException catch (e) {
        if (!e.notConnected) rethrow;
      }
    }
    _launching = true;
    try {
      if (!config.reusePlayer) _pipe = '$basePipe-${_nowMs()}';
      final playlist = p.windows.join(root, 'data', 'play-${_nowMs()}.m3u');
      Directory(p.windows.dirname(playlist)).createSync(recursive: true);
      File(playlist).writeAsStringSync('#EXTM3U\n${queue.join('\n')}\n');
      final args = [
        '--input-ipc-server=$pipe',
        '--force-window=immediate',
        '--window-minimized=no',
        '--script=${p.windows.join(root, 'mpv', 'anime_library_bridge.lua')}',
        '--script-opts-append=anime_library_bridge-data_dir=${p.windows.join(root, 'data').replaceAll('\\', '/')}',
        '--script-opts-append=uosc-autoload=no',
        '--playlist=$playlist',
      ];
      try {
        await _spawn(config.mpv, args, cwd: p.windows.dirname(config.mpv));
      } on ProcessException catch (e) {
        throw ExternalMpvException('无法启动 MPV：${e.message}');
      }
      for (var attempt = 0; attempt < 20; attempt++) {
        try {
          await _command(['get_property', 'idle-active'], timeoutMs: 300);
          break;
        } catch (_) {
          await Future<void>.delayed(startupRetryDelay);
        }
      }
      if (playlistTtl == Duration.zero) {
        _removeFile(playlist);
      } else {
        Timer(playlistTtl, () => _removeFile(playlist));
      }
      return {
        'ok': true,
        'reused': false,
        'queued': queue.length,
        ...await revealAfterPlay(),
      };
    } finally {
      _launching = false;
    }
  }

  Future<Map<String, dynamic>> control(String action) async {
    if (action == 'show') {
      final result = await reveal();
      if (result['windowShown'] != true) {
        throw ExternalMpvException('MPV 窗口尚未创建，请稍后再试');
      }
      return result;
    }
    const commands = <String, List<String>>{
      'pause': ['cycle', 'pause'],
      'next': ['playlist-next', 'weak'],
      'previous': ['playlist-prev', 'weak'],
    };
    final cmd = commands[action];
    if (cmd == null) throw ExternalMpvException('未知播放操作');
    await _command(cmd);
    return {'ok': true};
  }
}

void _removeFile(String file) {
  try {
    File(file).deleteSync();
  } catch (_) {}
}
