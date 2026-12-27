import 'dart:convert';
import 'dart:io';

import 'package:anime_library/core/sync_config.dart';
import 'package:anime_library/data/repository/library_repository.dart';
import 'package:anime_library/data/settings/settings_service.dart';
import 'package:anime_library/services/media/webdav_client.dart';
import 'package:anime_library/services/media/webdav_scan_source.dart';
import 'package:anime_library/state/library_providers.dart';
import 'package:anime_library/state/media_source_provider.dart';
import 'package:anime_library/state/scan_controller.dart';
import 'package:anime_library/ui/widgets/archive_controls.dart';
import 'package:anime_library/ui/widgets/scan_dialog.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/app_harness.dart';

WebDavEntry _dir(String name) => WebDavEntry(
  name: name,
  isCollection: true,
  url: Uri.parse('http://dav.local/dav/115/'),
);

WebDavEntry _file(String name) => WebDavEntry(
  name: name,
  isCollection: false,
  url: Uri.parse('http://dav.local/dav/115/$name'),
);

class _FakeWebDavClient extends WebDavClient {
  _FakeWebDavClient(WebDavConfig config, this.tree) : super(config: config);

  final Map<String, List<WebDavEntry>> tree;

  @override
  Future<List<WebDavEntry>> listDirectory(Uri dirUri) async {
    final key = '/${dirUri.pathSegments.where((s) => s.isNotEmpty).join('/')}';
    final entries = tree[key];
    if (entries == null) {
      throw WebDavException('地址不存在', statusCode: 404);
    }
    return entries;
  }
}

void main() {
  testWidgets('手机端扫描设置：从 WebDAV 读取根目录并可扫描入库', (tester) async {
    final home = TestHome.create();
    home.seedStandard();
    // 清空本地文库，模拟全新手机只配置了 WebDAV 媒体源。
    File(home.paths.libraryFile).deleteSync();

    const cfg = WebDavConfig(baseUrl: 'http://dav.local/dav/115/');
    final client = _FakeWebDavClient(cfg, {
      '/dav/115': [_dir('正追'), _dir('完结')],
      '/dav/115/正追': [_dir('番剧甲'), _dir('.hidden')],
      '/dav/115/正追/番剧甲': [
        _file('[Sakurato] 番剧甲 - 01 [1080p].mkv'),
        _file('[Sakurato] 番剧甲 - 02 [1080p].mkv'),
      ],
      '/dav/115/完结': [_dir('番剧乙')],
      '/dav/115/完结/番剧乙': [_file('番剧乙 第01话.mp4')],
    });
    final source = WebDavScanSource(config: cfg, client: client);
    final repo = LibraryRepository(
      paths: home.paths,
      settings: SettingsService(home.dir.path, environment: const {}),
      useIsolate: false,
      offline: true,
      ensureProgressFile: false,
      aiEnabled: () => false,
      webDavScanSource: () => source,
    );
    final overrides = <Override>[mobileUiProvider.overrideWithValue(true)];

    late AppHarness app;
    app = await pumpTestApp(
      tester,
      home,
      surface: const Size(800, 900),
      repositoryFactory: (_) => repo,
      scanRootsProvider: () =>
          source.resolveRoots(libraryFile: home.paths.libraryFile),
      startScanHandler: (body) => app.container
          .read(scanControllerProvider.notifier)
          .startFromBody(body),
      overrides: overrides,
    );
    addTearDown(() async {
      await disposeApp(tester);
      await home.dispose();
    });

    expect(find.text('还没有番剧'), findsOneWidget);
    await tester.tap(find.text('扫描设置…'));
    await tester.pumpAndSettle();

    final dialog = find.byType(ScanDialog);
    expect(dialog, findsOneWidget);
    expect(
      find.descendant(of: dialog, matching: find.text('正追')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('完结')),
      findsWidgets,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('正追')),
      findsOneWidget,
    );
    expect(find.text('已选 2 个根目录、0 个番剧目录'), findsOneWidget);

    final expandButtons = find.widgetWithText(ArchiveButton, '展开');
    expect(expandButtons, findsNWidgets(2));
    await tester.tap(expandButtons.at(1));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: dialog, matching: find.text('番剧甲')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('.hidden')),
      findsNothing,
    );

    await tester.tap(find.widgetWithText(ArchiveButton, '开始扫描'));
    await tester.pumpAndSettle();
    expect(find.byType(ScanDialog), findsNothing);

    Map<String, dynamic>? saved;
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (!File(home.paths.libraryFile).existsSync()) continue;
      final raw = jsonDecode(
        File(home.paths.libraryFile).readAsStringSync(),
      );
      if (raw is Map && raw['shows'] is List && (raw['shows'] as List).length == 2) {
        saved = Map<String, dynamic>.from(raw);
        break;
      }
    }
    expect(saved, isNotNull, reason: 'WebDAV 扫描应写入 2 部番剧');
    final shows = (saved!['shows'] as List).cast<Map>();
    expect(shows.map((s) => s['title']).toSet(), {'番剧甲', '番剧乙'});
    expect(shows.map((s) => s['root']).toSet(), {'正追', '完结'});
    expect(
      shows.firstWhere((s) => s['root'] == '正追')['dir'],
      r'Z:\正追\番剧甲',
    );

    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if ((app.container.read(libraryDataProvider).value?.shows.length ?? 0) ==
          2) {
        break;
      }
    }
    expect(app.container.read(libraryDataProvider).value?.shows.length, 2);
    expect(find.text('还没有番剧'), findsNothing);
    expect(find.text('番剧甲'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
