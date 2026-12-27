import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// flutter test 的工作目录是包根目录。
String get packageRoot => Directory.current.path;

String get oracleScript => p.join(packageRoot, 'tool', 'legacy_oracle.cjs');

String get settingsOracleScript =>
    p.join(packageRoot, 'tool', 'legacy_settings_oracle.cjs');

/// legacy 根目录（anime-library/legacy-node/，含 server.js、config.js）。
String get legacyRootDir =>
    p.normalize(p.join(packageRoot, '..', 'legacy-node'));

/// 在指定 home 上用旧版 config.js 执行一个设置动作，返回 `{ok, value}` / `{ok, error}`。
Map<String, dynamic> oracleSettingsAction(
  String home,
  String action,
  Object? payload, {
  Map<String, String> envOverrides = const {},
}) {
  final tmp = Directory.systemTemp.createTempSync('anime_oracle_settings_');
  try {
    final outFile = p.join(tmp.path, 'out.json');
    final args = <String>[settingsOracleScript, legacyRootDir, action];
    if (action == 'view') {
      args.add(outFile);
    } else {
      final inFile = p.join(tmp.path, 'in.json');
      File(inFile).writeAsStringSync(jsonEncode(payload));
      args.addAll([inFile, outFile]);
    }
    final environment = <String, String>{
      'ANIME_LIBRARY_HOME': home,
      'BANGUMI_TOKEN': '',
      'ANIME_LIBRARY_PORT': '',
      ...envOverrides,
    };
    final r = Process.runSync(
      'node',
      args,
      environment: environment,
    );
    if (!File(outFile).existsSync()) {
      throw StateError(
        'settings oracle failed (${r.exitCode}): ${r.stdout}\n${r.stderr}',
      );
    }
    return Map<String, dynamic>.from(
      jsonDecode(File(outFile).readAsStringSync()) as Map,
    );
  } finally {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// 调用 Node oracle 的 eval 模式，返回与 calls 一一对应的 `{value}` / `{error}`。
List<Object?> oracleEval(String home, List<Map<String, dynamic>> calls) {
  final tmp = Directory.systemTemp.createTempSync('anime_oracle_eval_');
  try {
    final inFile = p.join(tmp.path, 'calls.json');
    final outFile = p.join(tmp.path, 'out.json');
    File(inFile).writeAsStringSync(jsonEncode({'calls': calls}));
    final r = Process.runSync('node', [
      oracleScript,
      'eval',
      home,
      inFile,
      outFile,
    ]);
    if (r.exitCode != 0) {
      throw StateError(
        'oracle eval failed (${r.exitCode}): ${r.stdout}\n${r.stderr}',
      );
    }
    final data = jsonDecode(File(outFile).readAsStringSync()) as Map;
    return (data['results'] as List).cast<Object?>();
  } finally {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// 调用 Node oracle 的 library 模式，返回 `/api/library` 响应对象。
Object? oracleLibrary(String home, String outFile) {
  final r = Process.runSync('node', [oracleScript, 'library', home, outFile]);
  if (r.exitCode != 0) {
    throw StateError(
      'oracle library failed (${r.exitCode}): ${r.stdout}\n${r.stderr}',
    );
  }
  return jsonDecode(File(outFile).readAsStringSync());
}

/// 调用 Node oracle 的 scan 模式（会改写 home/data/library.json），返回 `/api/library` 响应对象。
Object? oracleScan(String home, Object? opts, String outFile) {
  final r = Process.runSync('node', [
    oracleScript,
    'scan',
    home,
    opts == null ? '-' : jsonEncode(opts),
    outFile,
  ]);
  if (r.exitCode != 0) {
    throw StateError(
      'oracle scan failed (${r.exitCode}): ${r.stdout}\n${r.stderr}',
    );
  }
  return jsonDecode(File(outFile).readAsStringSync());
}

void copyDirSync(Directory src, Directory dst) {
  dst.createSync(recursive: true);
  for (final entity in src.listSync(followLinks: false)) {
    final name = p.windows.basename(entity.path);
    final target = p.windows.join(dst.path, name);
    if (entity is Directory) {
      copyDirSync(entity, Directory(target));
    } else if (entity is File) {
      entity.copySync(target);
    }
  }
}
