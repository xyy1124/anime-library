// 真实 mpv-lazy 验证脚本（手动运行，不在自动化测试里）：
//   dart run tool/real_mpv_check.dart ["D:\wapp\mpv lazy\mpv-lazy\mpv.exe"]
//
// 在临时目录里复制 mpv.exe + 进度桥 lua，生成测试音频，走 ExternalMpvService 的
// 新建/复用/窗口恢复/IPC 控制全流程，并核对 progress.json 是否由 bridge 写入。
// 会在桌面上短暂打开一个 mpv 窗口，结束后自动关闭。
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:anime_library/data/player/external_mpv_service.dart';
import 'package:path/path.dart' as p;

void check(bool condition, String label) {
  if (!condition) throw StateError('FAIL: $label');
  stdout.writeln('PASS $label');
}

void writeWav(String file, {int seconds = 30, int rate = 8000}) {
  final samples = rate * seconds;
  final dataSize = samples * 2;
  final bytes = BytesBuilder();
  void str(String s) => bytes.add(s.codeUnits);
  void u32(int v) {
    final b = ByteData(4)..setUint32(0, v, Endian.little);
    bytes.add(b.buffer.asUint8List());
  }

  void u16(int v) {
    final b = ByteData(2)..setUint16(0, v, Endian.little);
    bytes.add(b.buffer.asUint8List());
  }

  str('RIFF');
  u32(36 + dataSize);
  str('WAVE');
  str('fmt ');
  u32(16);
  u16(1);
  u16(1);
  u32(rate);
  u32(rate * 2);
  u16(2);
  u16(16);
  str('data');
  u32(dataSize);
  bytes.add(Uint8List(dataSize));
  File(file).writeAsBytesSync(bytes.toBytes());
}

Future<void> until(
  Future<bool> Function() condition,
  String label, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    try {
      if (await condition()) return;
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError('TIMEOUT: $label');
}

Future<void> main(List<String> args) async {
  final mpvSource =
      args.isNotEmpty ? args.first : r'D:\wapp\mpv lazy\mpv-lazy\mpv.exe';
  if (!File(mpvSource).existsSync()) {
    stderr.writeln('找不到 mpv.exe: $mpvSource');
    exit(2);
  }
  final bridgeSource = p.windows.join(Directory.current.path, '..', 'mpv', 'anime_library_bridge.lua');
  final root = Directory.systemTemp.createTempSync('anime-real-mpv-');
  ExternalMpvService? service;
  final home = root.path;
  try {
    final mpvExe = p.windows.join(home, 'mpv.exe');
    File(mpvSource).copySync(mpvExe);
    Directory(p.windows.join(home, 'data')).createSync();
    Directory(p.windows.join(home, 'mpv')).createSync();
    File(bridgeSource).copySync(p.windows.join(home, 'mpv', 'anime_library_bridge.lua'));
    final portable = p.windows.join(home, 'portable_config');
    Directory(portable).createSync();
    File(p.windows.join(portable, 'mpv.conf')).writeAsStringSync(
      'load-scripts=no\nosc=no\nao=null\npause=no\nkeep-open=no\n'
      'save-position-on-quit=no\nsave-watch-history=no\n',
    );
    final videos = p.windows.join(home, 'videos');
    Directory(videos).createSync();
    final first = p.windows.join(videos, 'real-check-01.wav');
    final second = p.windows.join(videos, 'real-check-02.wav');
    final third = p.windows.join(videos, 'real-check-03.wav');
    writeWav(first);
    writeWav(second);
    writeWav(third);

    service = ExternalMpvService(
      root: home,
      getConfig: () => PlayerConfig(
        mpv: mpvExe,
        reusePlayer: true,
        autoNext: true,
      ),
      playlistTtl: const Duration(seconds: 5),
    );

    final fresh = await service.play(second, episodes: [first, second, third]);
    check(fresh['ok'] == true, 'play fresh ok');
    check(fresh['reused'] == false, 'fresh launch is not reused');
    check(fresh['queued'] == 2, 'queue starts at requested episode');
    check(fresh['windowShown'] == true, 'fresh window visible (${fresh['warning'] ?? ''})');
    final pid = await service.command(['get_property', 'pid']);
    check(pid is int && pid > 0, 'mpv pid available');

    await until(
      () async => ((await service!.status())['duration'] ?? 0) > 0,
      'duration loaded',
    );
    var status = await service.status();
    check(status['connected'] == true, 'pipe connected');
    check(status['path'] == second, 'playing requested file');

    await service.control('pause');
    status = await service.status();
    check(status['paused'] == true, 'pause via IPC');
    await service.command(['seek', 12, 'absolute', 'exact']);
    await until(
      () async => ((await service!.status())['position'] ?? 0) >= 11.5,
      'seek applied',
    );
    final before = await service.status();

    // 最小化后用 control('show') 恢复，不得改变文件/暂停状态/进度。
    await service.command(['set_property', 'window-minimized', true]);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final shown = await service.control('show');
    check(shown['windowShown'] == true, 'show restores minimized window');
    final after = await service.status();
    check(after['paused'] == true, 'show keeps pause state');
    check(after['path'] == before['path'], 'show keeps current file');
    check(
      ((after['position'] as num) - (before['position'] as num)).abs() < 0.5,
      'show keeps playback position',
    );

    final reused = await service.play(third, episodes: [first, second, third]);
    check(reused['reused'] == true, 'second play reuses running mpv');
    check(reused['queued'] == 1, 'reuse appends remaining queue');
    check(reused['windowShown'] == true, 'reused window shown');
    final pid2 = await service.command(['get_property', 'pid']);
    check(pid2 == pid, 'same mpv process after reuse');
    await until(
      () async {
        final s = await service!.status();
        return s['connected'] != true || s['path'] == third;
      },
      'reused playback switched to third',
    );

    await service.command(['quit']);
    await until(
      () async => (await service!.status())['connected'] != true,
      'mpv exited',
      timeout: const Duration(seconds: 8),
    );

    final progressFile = File(p.windows.join(home, 'data', 'progress.json'));
    await until(() async => progressFile.existsSync(), 'progress.json written');
    final progressText = progressFile.readAsStringSync();
    check(progressText.contains('real-check-02.wav'), 'progress recorded episode 2');
    check(progressText.contains('real-check-03.wav'), 'progress recorded episode 3');
    final decoded = progressText;
    check(RegExp(r'"d"\s*:\s*3[0-9.]*').hasMatch(decoded), 'progress has duration');
    check(RegExp(r'"p"\s*:\s*\d').hasMatch(decoded), 'progress has position');
    stdout.writeln('ALL REAL MPV CHECKS PASSED');
  } finally {
    try {
      await service?.command(['quit']);
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 300));
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
    exit(0);
  }
}
