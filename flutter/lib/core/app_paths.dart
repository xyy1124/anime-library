import 'dart:io';

import 'package:path/path.dart' as p;

/// 数据根目录解析与标准路径。
///
/// 根目录结构沿用旧版：`<root>/data/*.json`、`<root>/covers/`、`<root>/mpv/`。
class AppPaths {
  const AppPaths(this.root);

  final String root;

  String get dataDir => p.join(root, 'data');
  String get coversDir => p.join(root, 'covers');
  String get backupsDir => p.join(dataDir, 'backups');

  String get uiPrefsFile => p.join(dataDir, 'ui-prefs.json');
  String get syncFile => p.join(dataDir, 'sync.json');
  String get webDavFile => p.join(dataDir, 'webdav.json');
  String get webDavMapFile => p.join(dataDir, 'webdav-map.json');
  String get settingsFile => p.join(dataDir, 'settings.json');
  String get libraryFile => p.join(dataDir, 'library.json');
  String get metaFile => p.join(dataDir, 'meta.json');
  String get progressFile => p.join(dataDir, 'progress.json');
  String get durationsFile => p.join(dataDir, 'durations.json');
  String get groupsFile => p.join(dataDir, 'groups.json');
  String get collectionsFile => p.join(dataDir, 'bangumi-collections.json');
  String get aiConfigFile => p.join(dataDir, 'ai-config.json');
  String get aiCacheFile => p.join(dataDir, 'ai-cache.json');
  String get aiUsageFile => p.join(dataDir, 'ai-usage.json');
  String get actionsLogFile => p.join(dataDir, 'actions-log.json');
  String get shadersDir => p.join(dataDir, 'shaders');
  String get danmakuDir => p.join(dataDir, 'danmaku');
  String get screenshotsDir => p.join(root, 'screenshots');

  static const String defineHome = String.fromEnvironment('ANIME_LIBRARY_HOME');

  /// 解析顺序：
  /// 1. 环境变量 `ANIME_LIBRARY_HOME`
  /// 2. 编译期 `--dart-define=ANIME_LIBRARY_HOME=...`
  /// 3. 可执行文件位于 `<root>/app/` 时取 `<root>`（发布布局）
  /// 4. 可执行文件所在目录
  static AppPaths resolve({
    Map<String, String>? environment,
    String? defineHomeValue,
    String? executablePath,
  }) {
    final env = (environment ?? Platform.environment)['ANIME_LIBRARY_HOME']
        ?.trim();
    if (env != null && env.isNotEmpty) {
      return AppPaths(p.normalize(p.absolute(env)));
    }
    final define = (defineHomeValue ?? defineHome).trim();
    if (define.isNotEmpty) {
      return AppPaths(p.normalize(p.absolute(define)));
    }
    final exe = executablePath ?? Platform.resolvedExecutable;
    final exeDir = p.dirname(exe);
    if (p.basename(exeDir).toLowerCase() == 'app') {
      return AppPaths(p.dirname(exeDir));
    }
    return AppPaths(exeDir);
  }
}

/// 进程级全局路径（main 中初始化；测试通过 Provider 覆盖）。
class AppEnv {
  AppEnv._();

  static AppPaths? _paths;

  static AppPaths get paths =>
      _paths ?? (throw StateError('AppEnv.paths 尚未初始化'));

  static set paths(AppPaths value) => _paths = value;
}
