import 'package:anime_library/core/app_paths.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('AppPaths.resolve', () {
    test('环境变量优先于 dart-define 与可执行文件位置', () {
      final paths = AppPaths.resolve(
        environment: {'ANIME_LIBRARY_HOME': r'E:\dev-home'},
        defineHomeValue: r'D:\define-home',
        executablePath: r'C:\apps\app\番剧库.exe',
      );
      expect(paths.root, p.normalize(r'E:\dev-home'));
    });

    test('没有环境变量时使用 dart-define', () {
      final paths = AppPaths.resolve(
        environment: const {},
        defineHomeValue: r'D:\define-home',
        executablePath: r'C:\apps\app\番剧库.exe',
      );
      expect(paths.root, p.normalize(r'D:\define-home'));
    });

    test('可执行文件在 <root>/app/ 下时根目录取上一级', () {
      final paths = AppPaths.resolve(
        environment: const {},
        defineHomeValue: '',
        executablePath: p.join(r'D:\My Library', 'app', '番剧库.exe'),
      );
      expect(paths.root, p.normalize(r'D:\My Library'));
      expect(paths.dataDir, p.join(r'D:\My Library', 'data'));
      expect(paths.coversDir, p.join(r'D:\My Library', 'covers'));
      expect(paths.uiPrefsFile, p.join(r'D:\My Library', 'data', 'ui-prefs.json'));
    });

    test('其余情况取可执行文件所在目录', () {
      final paths = AppPaths.resolve(
        environment: const {},
        defineHomeValue: '',
        executablePath: p.join(r'D:\portable', '番剧库.exe'),
      );
      expect(paths.root, p.normalize(r'D:\portable'));
    });
  });
}
