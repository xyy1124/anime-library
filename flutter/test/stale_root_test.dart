import 'dart:convert';
import 'dart:io';

import 'package:anime_library/data/library/pipeline.dart';
import 'package:anime_library/data/models.dart';
import 'package:anime_library/data/progress/progress.dart';
import 'package:anime_library/data/scanning/scanner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String _w(String a, [String? b, String? c, String? d]) {
  var out = a;
  for (final part in [b, c, d]) {
    if (part != null) out = p.windows.join(out, part);
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('anime_stale_root_'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('mergeVersionShows 合并同一系列时不为完全相同的相对文件重复加集', () {
    Show show(String dir, String root, String folder) => Show(
      id: p.basename(dir),
      title: '感谢对战。 ～大小姐才不玩格斗游戏～',
      dir: dir,
      root: root,
      episodes: [
        Episode(
          path: _w(dir, folder, 'S01E01.mkv'),
          file: _w(folder, 'S01E01.mkv'),
          name: 'S01E01.mkv',
          num: 1,
        ),
        Episode(
          path: _w(dir, folder, 'S01E02.mkv'),
          file: _w(folder, 'S01E02.mkv'),
          name: 'S01E02.mkv',
          num: 2,
        ),
      ],
    );

    final merged = mergeVersionShows([
      show(r'Z:\正追\感谢对战', '正追', 'Nix-Raws'),
      show(r'Z:\26 年 7 月\感谢对战', '26 年 7 月', 'Nix-Raws'),
    ]);
    expect(merged.length, 1);
    expect(merged.single.episodes.length, 2);

    final withOtherVersion = mergeVersionShows([
      show(r'Z:\正追\感谢对战', '正追', 'Nix-Raws'),
      show(r'Z:\正追\感谢对战 另一个版本', '正追', 'ANi'),
    ]);
    expect(withOtherVersion.single.episodes.length, 4);
  });

  test('buildLibraryResponse 只保留当前根目录的条目', () {
    final libFile = _w(tmp.path, 'data', 'library.json');
    Directory(p.dirname(libFile)).createSync(recursive: true);
    final currentDir = r'Z:\正追\感谢对战';
    final staleDir = r'Z:\26 年 7 月\感谢对战';
    final lib = {
      'generated': 1,
      'missingRoots': <String>[],
      'shows': [
        Show(
          id: 'cur',
          title: '感谢对战',
          dir: currentDir,
          root: '正追',
          episodes: [
            Episode(
              path: _w(currentDir, 'EP01.mkv'),
              file: 'EP01.mkv',
              name: 'EP01.mkv',
              num: 1,
            ),
          ],
        ).toDiskJson(),
        Show(
          id: 'old',
          title: '旧根目录残留',
          dir: staleDir,
          root: '26 年 7 月',
          episodes: [
            Episode(
              path: _w(staleDir, 'EP01.mkv'),
              file: 'EP01.mkv',
              name: 'EP01.mkv',
              num: 1,
            ),
          ],
        ).toDiskJson(),
      ],
    };
    File(libFile).writeAsStringSync(jsonEncode(lib));
    final ctx = ProgressContext(
      tracker: const {},
      durations: const {},
      history: const {},
      wlSet: const {},
      watchLaterDir: _w(tmp.path, 'wl'),
    );

    final data = buildLibraryResponseFromFiles(
      libFile: libFile,
      metaFile: _w(tmp.path, 'data', 'meta.json'),
      collectionsFile: _w(tmp.path, 'data', 'bangumi-collections.json'),
      ctx: ctx,
      configuredRoots: const ['正追', '完结'],
    );
    expect(data.shows.map((s) => s.id).toList(), ['cur']);
    expect(data.stats!.shows, 1);
    expect(data.stats!.episodes, 1);

    // 未配置根目录列表时保持原行为（不主动过滤）
    final unfiltered = buildLibraryResponseFromFiles(
      libFile: libFile,
      metaFile: _w(tmp.path, 'data', 'meta.json'),
      collectionsFile: _w(tmp.path, 'data', 'bangumi-collections.json'),
      ctx: ctx,
    );
    expect(unfiltered.shows.length, 2);
  });

  test('writeLib 写回时清除已移除根目录的旧条目', () {
    final libFile = _w(tmp.path, 'data', 'library.json');
    Directory(p.dirname(libFile)).createSync(recursive: true);
    final scanner = LibraryScanner(
      roots: [
        RootConfig(id: 'a', name: '正追', path: r'Z:\正追', tag: '在追'),
        RootConfig(id: 'b', name: '完结', path: r'Z:\完结', tag: '完结'),
      ],
      libFile: libFile,
      progressPaths: ProgressPaths(
        legacyProgressFile: _w(tmp.path, 'none1.json'),
        progressFile: _w(tmp.path, 'none2.json'),
        legacyDurations: _w(tmp.path, 'none3.json'),
        durations: _w(tmp.path, 'none4.json'),
        watchHistory: _w(tmp.path, 'none5.jsonl'),
        watchLater: _w(tmp.path, 'nonewl'),
      ),
      clock: () => 1,
    );
    final oldA = Show(
      id: 'a1',
      title: '新A',
      dir: r'Z:\正追\新A',
      root: '正追',
      episodes: [Episode(file: '1.mkv', name: '1.mkv')],
    );
    final oldStale = Show(
      id: 'x1',
      title: '旧根残留',
      dir: r'Z:\26 年 7 月\旧根残留',
      root: '26 年 7 月',
      episodes: [Episode(file: '1.mkv', name: '1.mkv')],
    );
    final oldB = Show(
      id: 'b1',
      title: '完结B',
      dir: r'Z:\完结\完结B',
      root: '完结',
      episodes: [Episode(file: '1.mkv', name: '1.mkv')],
    );
    File(libFile).writeAsStringSync(
      jsonEncode({
        'shows': [oldA.toDiskJson(), oldStale.toDiskJson(), oldB.toDiskJson()],
      }),
    );

    final fresh = Show(
      id: 'a2',
      title: '新A',
      dir: r'Z:\正追\新A',
      root: '正追',
      episodes: [Episode(file: '2.mkv', name: '2.mkv')],
    );
    final written = scanner.writeLib(
      [fresh],
      (roots: ['正追'], dirs: const []),
      const [],
    );
    final ids = (written['shows'] as List)
        .map((s) => (s as Map)['id'])
        .toList();
    expect(ids, ['a2', 'b1']);
    expect((written['stats'] as Map)['shows'], 2);
  });
}
