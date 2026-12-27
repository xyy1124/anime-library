import 'dart:async';
import 'dart:io';

import '../../core/app_paths.dart';
import '../actions/library_actions.dart';
import '../ai/ai_passes.dart';
import '../ai/ai_service.dart';
import '../ai/ai_settings.dart';
import '../bangumi/bangumi_match_service.dart';
import '../bangumi/collections_service.dart';
import '../library/library_store.dart';
import '../matching/title_match.dart';
import '../network/bangumi_network.dart';
import '../network/http_transport.dart';
import '../progress/progress.dart' show jsToNumber;
import '../scanning/scanner.dart';
import '../settings/settings_service.dart';
import '../text/js.dart';

/// 进程内操作结果（对应旧版 HTTP 路由的状态码 + JSON 响应体）。
class ApiResult {
  const ApiResult(this.status, this.body);

  final int status;
  final Map<String, dynamic> body;

  bool get ok => status >= 200 && status < 300;
}

String _errText(Object e) {
  final s = e.toString();
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}

/// 进程内后端入口：把旧版 HTTP API 的实现收拢成强类型方法（无端口、无 HTTP 服务）。
///
/// 对应 server.js 路由中 `/api/ai/*`、`/api/scan`、`/api/bangumi/*`、`/api/bgm-search`、
/// `/api/match-debug`、`/api/fix`、`/api/tidy-seasons`、`/api/rematch`、`/api/open-folder`、
/// `/api/match-splits`。接口校验（Origin 来源检查）随 HTTP 服务一起退役。
class Backend {
  Backend._({
    required this.paths,
    required this.settings,
    required this.environment,
    required this.aiSettings,
    required this.ai,
    required this.net,
    required this.store,
    required this.match,
    required this.collections,
    required this.actions,
    required this.aiPasses,
    required this.transport,
    required this.log,
    required this.clock,
    required this.isScanning,
    required this.startScanHandler,
    required this.scanRootsProvider,
  });

  factory Backend.create({
    required AppPaths paths,
    required SettingsService settings,
    HttpTransport? transport,
    Map<String, String>? environment,
    void Function(String message)? log,
    DateTime Function()? now,
    int Function()? clock,
    Future<void> Function(Duration)? delay,
    NetworkConfig? networkConfig,
    Duration aiSaveDebounce = const Duration(milliseconds: 800),
    void Function(String message)? aiLog,
    bool Function()? isScanning,
    Future<void> Function(Map<String, dynamic> body)? startScanHandler,
    Future<List<RootConfig>> Function()? scanRootsProvider,
    void Function()? onLibraryChanged,
    void Function(String dir)? openFolderLauncher,
  }) {
    final env = environment ?? Platform.environment;
    final tx = transport ?? DioHttpTransport();
    final clockFn = clock ?? () => DateTime.now().millisecondsSinceEpoch;
    final delayFn = delay ?? Future<void>.delayed;
    final cfg = settings.load();
    final net = BangumiNetwork(
      transport: tx,
      coversDir: paths.coversDir,
      config: networkConfig,
      proxy: cfg.proxy,
      token: cfg.bangumiToken,
      log: log,
      clock: clockFn,
    );
    final aiSettings = AiSettingsService(
      dataDir: paths.dataDir,
      environment: env,
      configFile: paths.aiConfigFile,
    );
    final ai = AiService(
      settings: aiSettings,
      transport: tx,
      log: aiLog ?? log,
      now: now,
      delay: delayFn,
      saveDebounce: aiSaveDebounce,
    );
    final store = LibraryStore(
      paths: paths,
      settings: settings,
      aiClassifyCached: ai.classifyCached,
      log: log,
    );
    final match = BangumiMatchService(
      net: net,
      store: store,
      log: log,
      delay: delayFn,
      clock: clockFn,
      environment: env,
    );
    final collections = CollectionsService(
      net: net,
      store: store,
      paths: paths,
      log: log,
      clock: clockFn,
      delay: delayFn,
    );
    final actions = LibraryActions(
      net: net,
      store: store,
      paths: paths,
      settings: settings,
      log: log,
      clock: clockFn,
      openFolderLauncher: openFolderLauncher,
    );
    final aiPasses = AiPassRunner(
      ai: ai,
      match: match,
      net: net,
      store: store,
      paths: paths,
      log: log,
      delay: delayFn,
      clock: clockFn,
    );

    void changed(Map<String, dynamic> payload) {
      onLibraryChanged?.call();
    }

    match.aiResolveHook = (lib, meta, filter, limit) =>
        aiPasses.aiResolveUnmatched(lib, meta, filter: filter, limit: limit);
    match.aiEnabledHook = () => ai.enabled;
    match.onLibraryChanged = changed;
    aiPasses.onLibraryChanged = changed;
    actions.onRescanDir = (dir) async {
      final handler = startScanHandler;
      if (handler != null) await handler({'dirs': [dir]});
    };

    return Backend._(
      paths: paths,
      settings: settings,
      environment: env,
      aiSettings: aiSettings,
      ai: ai,
      net: net,
      store: store,
      match: match,
      collections: collections,
      actions: actions,
      aiPasses: aiPasses,
      transport: tx,
      log: log,
      clock: clockFn,
      isScanning: isScanning,
      startScanHandler: startScanHandler,
      scanRootsProvider: scanRootsProvider,
    );
  }

  final AppPaths paths;
  final SettingsService settings;
  final Map<String, String> environment;
  final AiSettingsService aiSettings;
  final AiService ai;
  final BangumiNetwork net;
  final LibraryStore store;
  final BangumiMatchService match;
  final CollectionsService collections;
  final LibraryActions actions;
  final AiPassRunner aiPasses;
  final HttpTransport transport;
  final void Function(String message)? log;
  final int Function() clock;
  final bool Function()? isScanning;
  final Future<void> Function(Map<String, dynamic> body)? startScanHandler;

  /// 解析当前可用扫描根（桌面端默认 settings.json；手机端由 WebDAV 动态解析）。
  final Future<List<RootConfig>> Function()? scanRootsProvider;

  /// 对应全局 `aiTask`（手动 AI 扫描的进度状态机）。
  Map<String, dynamic> _aiTask = {
    'running': false,
    'phase': 'idle',
    'startedAt': null,
    'finishedAt': null,
    'result': null,
    'error': null,
    'warning': null,
  };

  int _now() => clock();

  /// 设置保存后刷新网络层使用的代理与令牌。
  void onSettingsSaved() {
    final cfg = settings.load();
    net.updateSettings(proxy: cfg.proxy, token: cfg.bangumiToken);
  }

  void dispose() {
    ai.dispose();
    final tx = transport;
    if (tx is DioHttpTransport) tx.close();
  }

  // ---- AI ----

  bool get aiBusy =>
      (isScanning?.call() ?? false) ||
      match.coverRunning ||
      _aiTask['running'] == true ||
      aiPasses.resolveRunning ||
      aiPasses.classifyRunning;

  Map<String, dynamic> _taskSnapshot() {
    final result = _aiTask['result'];
    return {
      ..._aiTask,
      'result': result is Map
          ? Map<String, dynamic>.from(result)
          : result,
    };
  }

  /// 对应 `/api/ai/status`。
  Map<String, dynamic> aiStatus() {
    final taskRunning =
        _aiTask['running'] == true ||
        aiPasses.resolveRunning ||
        aiPasses.classifyRunning;
    return {
      ...ai.stats(),
      ...aiSettings.view(),
      'running': taskRunning,
      'busy': aiBusy,
      'task': _taskSnapshot(),
    };
  }

  Future<void> _runManualAI(List<String> actions) async {
    final task = _aiTask;
    try {
      ai.clearLastError();
      if (actions.contains('classify')) {
        task['phase'] = 'classify';
        (task['result'] as Map<String, dynamic>)['classify'] = await aiPasses
            .aiClassifyPass();
      }
      if (actions.contains('resolve')) {
        task['phase'] = 'resolve';
        final lib = store.loadEnriched();
        final meta = store.readMeta();
        (task['result'] as Map<String, dynamic>)['resolve'] = await aiPasses
            .aiResolveUnmatched(lib, meta, limit: 6);
      }
      task['warning'] = ai.stats()['lastError'];
      task['phase'] = 'done';
    } catch (e) {
      task['error'] = _errText(e);
      task['phase'] = 'error';
    } finally {
      task['running'] = false;
      task['finishedAt'] = _now();
      match.onLibraryChanged?.call({'at': _now(), 'ai': 'manual'});
    }
  }

  /// 对应 `GET /api/ai/settings`。
  Map<String, dynamic> getAiSettings() => aiSettings.view();

  /// 对应 `POST /api/ai/settings`。
  ApiResult saveAiSettings(Map<String, dynamic>? body) {
    if (aiBusy) {
      return const ApiResult(409, {
        'ok': false,
        'error': '扫描或资料更新中，请完成后再修改 AI 设置',
      });
    }
    try {
      final view = aiSettings.save(body);
      ai.reloadConfig();
      return ApiResult(200, {'ok': true, 'settings': view});
    } on AiSettingsException catch (e) {
      return ApiResult(400, {'ok': false, 'error': e.message});
    }
  }

  /// 对应 `POST /api/ai/scan`。
  ApiResult requestAiScan(Map<String, dynamic>? body) {
    if (!ai.enabled) {
      return const ApiResult(400, {
        'ok': false,
        'error': 'AI 尚未启用，请在 AI 设置中填写密钥并启用',
      });
    }
    if (aiBusy) {
      return const ApiResult(409, {'ok': false, 'error': '已有扫描或资料更新任务，请稍候'});
    }
    final rawActions = body != null && body['actions'] is List
        ? body['actions'] as List
        : const ['classify', 'resolve'];
    final actions = <Object?>[];
    for (final a in rawActions) {
      if (!actions.contains(a)) actions.add(a);
    }
    if (actions.isEmpty ||
        actions.any((a) => a != 'classify' && a != 'resolve')) {
      return const ApiResult(400, {'ok': false, 'error': '请选择有效的 AI 扫描项目'});
    }
    _aiTask = {
      'running': true,
      'phase': 'starting',
      'startedAt': _now(),
      'finishedAt': null,
      'result': <String, dynamic>{},
      'error': null,
      'warning': null,
    };
    final list = actions.cast<String>();
    Future<void>.microtask(() => _runManualAI(list));
    return const ApiResult(200, {'ok': true, 'started': true});
  }

  /// 详情页「更多 → AI 修正歧义分类」的预览（不发请求、不写缓存）。
  Map<String, dynamic> aiClassifyShowPreview(Object? showId) =>
      aiPasses.classifyShowPreview(showId);

  /// 单部番剧的 AI 歧义分类（详情页「更多」）。
  Future<ApiResult> aiClassifyShow(
    Object? showIdRaw, {
    bool force = false,
  }) async {
    if (!ai.enabled) {
      return const ApiResult(200, {
        'ok': false,
        'error': 'AI 未启用，请先到「AI 扫描」页配置并启用',
      });
    }
    if (isScanning?.call() == true) {
      return const ApiResult(409, {'ok': false, 'error': '目录扫描进行中，请稍候'});
    }
    if (_aiTask['running'] == true || aiPasses.resolveRunning) {
      return const ApiResult(409, {'ok': false, 'error': '其他 AI 任务进行中，请稍候'});
    }
    final showId = jsString(showIdRaw).trim();
    if (showId.isEmpty) {
      return const ApiResult(400, {'ok': false, 'error': '缺少条目 ID'});
    }
    try {
      final res = await aiPasses.aiClassifyShow(showId, force: force);
      return ApiResult(200, res);
    } catch (e) {
      return ApiResult(200, {'ok': false, 'error': _errText(e)});
    }
  }

  /// 手动指定某一集的内容分类（正片/剧场版/OVA/OPED/PV/其他），不要求启用 AI。
  ApiResult setEpisodeKind(Map<String, dynamic>? body) {
    final b = body ?? const <String, dynamic>{};
    final r = aiPasses.setEpisodeKind(b['showId'], b['path'], b['kind']);
    return ApiResult(r['ok'] == true ? 200 : 400, r);
  }

  /// 清除某一集的手动/AI 分类缓存，恢复自动判断。
  ApiResult clearEpisodeKind(Map<String, dynamic>? body) {
    final b = body ?? const <String, dynamic>{};
    final r = aiPasses.clearEpisodeKind(b['showId'], b['path']);
    return ApiResult(r['ok'] == true ? 200 : 400, r);
  }

  /// 让 AI 单独重新判断某一集。
  Future<ApiResult> aiReclassifyEpisode(Map<String, dynamic>? body) async {
    if (!ai.enabled) {
      return const ApiResult(200, {
        'ok': false,
        'error': 'AI 未启用，请先到「AI 扫描」页配置并启用',
      });
    }
    if (isScanning?.call() == true) {
      return const ApiResult(409, {'ok': false, 'error': '目录扫描进行中，请稍候'});
    }
    if (_aiTask['running'] == true || aiPasses.resolveRunning) {
      return const ApiResult(409, {'ok': false, 'error': '其他 AI 任务进行中，请稍候'});
    }
    final b = body ?? const <String, dynamic>{};
    try {
      final r = await aiPasses.aiReclassifyEpisode(b['showId'], b['path']);
      return ApiResult(200, r);
    } catch (e) {
      return ApiResult(200, {'ok': false, 'error': _errText(e)});
    }
  }

  /// 修正匹配面板的「AI 联网搜索」：联网核实片名并返回 Bangumi 候选。
  Future<ApiResult> aiSearchMatch(Object? showIdRaw) async {
    if (!ai.enabled) {
      return const ApiResult(200, {
        'ok': false,
        'error': 'AI 未启用，请先到「AI 扫描」页配置并启用',
      });
    }
    if (isScanning?.call() == true) {
      return const ApiResult(409, {'ok': false, 'error': '目录扫描进行中，请稍候'});
    }
    if (_aiTask['running'] == true ||
        aiPasses.resolveRunning ||
        aiPasses.classifyRunning) {
      return const ApiResult(409, {'ok': false, 'error': '其他 AI 任务进行中，请稍候'});
    }
    final showId = jsString(showIdRaw).trim();
    if (showId.isEmpty) {
      return const ApiResult(400, {'ok': false, 'error': '缺少条目 ID'});
    }
    final show = store.findShowAny(showId);
    if (show == null) {
      return const ApiResult(404, {
        'ok': false,
        'error': '找不到该条目（可能已重新扫描，请刷新页面）',
      });
    }
    try {
      final res = await aiPasses.aiSearchShow(show);
      return ApiResult(200, res);
    } catch (e) {
      return ApiResult(200, {'ok': false, 'error': _errText(e)});
    }
  }

  /// 对应 `POST /api/ai/resolve`。
  ApiResult requestAiResolve(Map<String, dynamic>? body) {
    if (!ai.enabled) {
      return const ApiResult(400, {'ok': false, 'error': 'AI 尚未启用'});
    }
    if (aiBusy) {
      return const ApiResult(409, {'ok': false, 'error': '扫描或资料更新中，请稍候'});
    }
    final b = body ?? const <String, dynamic>{};
    final lib = store.loadEnriched();
    final meta = store.readMeta();
    final filter = jtruthy(b['filter']) ? jsString(b['filter']) : '';
    final limRaw = jsToNumber(jtruthy(b['limit']) ? b['limit'] : 0);
    final limit = (limRaw.isFinite && limRaw != 0) ? limRaw.toInt() : 6;
    final dryRun = jtruthy(b['dryRun']);
    unawaited(
      aiPasses
          .aiResolveUnmatched(lib, meta, filter: filter, limit: limit, dryRun: dryRun)
          .catchError((Object e) {
            log?.call('[AI] 分析失败：${_errText(e)}');
            return <String, dynamic>{'ok': false};
          }),
    );
    return ApiResult(200, {'ok': true, 'started': true, 'ai': ai.stats()});
  }

  /// 对应 `POST /api/ai/classify`。
  ApiResult requestAiClassify(Map<String, dynamic>? body) {
    if (!ai.enabled) {
      return const ApiResult(400, {'ok': false, 'error': 'AI 尚未启用'});
    }
    if (aiBusy) {
      return const ApiResult(409, {'ok': false, 'error': '扫描或资料更新中，请稍候'});
    }
    final b = body ?? const <String, dynamic>{};
    final limRaw = jsToNumber(jtruthy(b['limit']) ? b['limit'] : 0);
    final limit = (limRaw.isFinite && limRaw != 0) ? limRaw.toInt() : 120;
    unawaited(
      aiPasses
          .aiClassifyPass(
            limit: limit,
            force: jtruthy(b['force']),
            dryRun: jtruthy(b['dryRun']),
          )
          .catchError((Object e) {
            log?.call('[AI] 分类失败：${_errText(e)}');
            return <String, dynamic>{'ok': false};
          }),
    );
    return ApiResult(200, {'ok': true, 'started': true, 'ai': ai.stats()});
  }

  // ---- 扫描（互斥校验；实际扫描由仓库回调执行）----

  /// 对应 `POST /api/scan` 的排队/互斥与参数校验。
  Future<ApiResult> requestScan(Map<String, dynamic>? body) async {
    if (_aiTask['running'] == true ||
        aiPasses.resolveRunning ||
        aiPasses.classifyRunning) {
      return const ApiResult(409, {'ok': false, 'error': 'AI 扫描中，请稍候'});
    }
    if (isScanning?.call() == true) {
      return const ApiResult(409, {'ok': false, 'error': '正在扫描中'});
    }
    final b = body ?? const <String, dynamic>{};
    try {
      final cfg = settings.load();
      final roots = scanRootsProvider != null
          ? await scanRootsProvider!()
          : [for (final r in cfg.roots) r.toRootConfig()];
      final scanner = LibraryScanner(
        roots: roots,
        libFile: paths.libraryFile,
        progressPaths: cfg.progressPaths(),
      );
      scanner.scanOptions(mode: b['mode'], roots: b['roots'], dirs: b['dirs']);
    } on ScanException catch (e) {
      return ApiResult(400, {'ok': false, 'error': e.message});
    } catch (e) {
      return ApiResult(400, {'ok': false, 'error': '扫描失败：${_errText(e)}'});
    }
    final handler = startScanHandler;
    if (handler != null) {
      unawaited(
        handler(Map<String, dynamic>.from(b)).catchError((Object e) {
          log?.call('扫描启动失败：${_errText(e)}');
        }),
      );
    }
    return ApiResult(200, {
      'ok': true,
      'started': true,
      'running': isScanning?.call() ?? false,
    });
  }

  // ---- Bangumi ----

  Future<ApiResult> refreshBangumi() async =>
      ApiResult(200, await collections.fetchCollections());

  ApiResult startMatchSplits(Map<String, dynamic>? body) {
    final b = body ?? const <String, dynamic>{};
    final limRaw = jsToNumber(jtruthy(b['limit']) ? b['limit'] : 0);
    final limit = limRaw.isFinite ? limRaw.toInt() : 0;
    final filter = jtruthy(b['filter']) ? jsString(b['filter']) : '';
    unawaited(
      match
          .matchSplitShows(limit: limit, filter: filter)
          .catchError((Object e) {
            log?.call('拆分条目匹配失败：${_errText(e)}');
            return <String, dynamic>{'ok': false};
          }),
    );
    return const ApiResult(200, {'ok': true, 'started': true});
  }

  Future<ApiResult> pushBangumi(Map<String, dynamic>? body) async {
    final show = store.findShowAny(body?['showId']);
    if (show == null) {
      return const ApiResult(404, {'ok': false, 'error': '找不到该条目'});
    }
    final meta = store.readMeta();
    return ApiResult(200, await collections.pushShowToBangumi(show, meta));
  }

  Future<ApiResult> setBangumiState(Map<String, dynamic>? body) async {
    final show = store.findShowAny(body?['showId']);
    if (show == null) {
      return const ApiResult(404, {'ok': false, 'error': '找不到该条目'});
    }
    final meta = store.readMeta();
    return ApiResult(200, await collections.setBgmState(show, meta, body?['type']));
  }

  Future<ApiResult> bangumiBatchState(Map<String, dynamic>? body) async {
    final r = await collections.startBgmBatch(
      body?['showIds'],
      body?['type'],
    );
    return ApiResult(jtruthy(r['ok']) ? 200 : 400, r);
  }

  Map<String, dynamic> bangumiBatchStatus() => collections.batchStatus();

  ApiResult bangumiBatchCancel() => ApiResult(200, collections.batchCancel());

  Future<ApiResult> autoSyncBangumi() async =>
      ApiResult(200, await collections.autoSyncBangumi());

  /// 对应 `GET /api/bgm-search?q=...`。
  Future<ApiResult> bgmSearch(String? qRaw) async {
    final q = qRaw ?? '';
    if (q.isEmpty) {
      return const ApiResult(400, {'ok': false, 'error': '缺少关键词'});
    }
    final outcome = await net.searchSubjects(q);
    if (!outcome.networkOk) {
      return const ApiResult(200, {
        'ok': false,
        'error': 'Bangumi 搜索失败：网络不可用（已尝试本地代理与直连镜像），请检查网络后重试',
        'list': <dynamic>[],
      });
    }
    return ApiResult(200, {
      'ok': true,
      'list': [
        for (final x in outcome.list)
          BangumiMatchService.searchResultItem(x),
      ],
    });
  }

  /// 对应 `GET /api/match-debug?q=...&title=...`。
  Future<ApiResult> matchDebug(String? qRaw, String? titleRaw) async {
    final q = qRaw ?? '';
    final title = (titleRaw != null && titleRaw.isNotEmpty) ? titleRaw : q;
    final list = await net.splitBgmSearch(q);
    final refs = [for (final m in list) BgmSubjectRef.fromJson(m)];
    final best = pickBest(title, refs);
    final pickIdx = best.pick == null ? -1 : refs.indexOf(best.pick!);
    return ApiResult(200, {
      'q': q,
      'title': title,
      'count': list.length,
      'score': best.score,
      'pick': pickIdx >= 0
          ? {
              'id': list[pickIdx]['id'],
              'name': list[pickIdx]['name'],
              'name_cn': list[pickIdx]['name_cn'],
            }
          : null,
      'candidates': [
        for (final x in list.take(6))
          {'id': x['id'], 'name': x['name'], 'name_cn': x['name_cn']},
      ],
    });
  }

  // ---- 修正匹配 / 整理 / 打开目录 ----

  /// 对应 `POST /api/fix`。
  Future<ApiResult> fixMatch(Map<String, dynamic>? body) async {
    final b = body ?? const <String, dynamic>{};
    final r = await actions.fixMatch(
      b['showId'],
      b['bgmId'],
      jtruthy(b['rename']),
      jtruthy(b['moveRoot']) ? jsString(b['moveRoot']) : null,
    );
    return ApiResult(200, r);
  }

  /// 对应 `POST /api/tidy-seasons`。
  Future<ApiResult> tidySeasons(Map<String, dynamic>? body) async {
    final r = await actions.tidySeasons(body?['showId']);
    return ApiResult(200, r);
  }

  /// 对应 `POST /api/rematch`。
  Future<ApiResult> rematch(Map<String, dynamic>? body) async {
    final b = body ?? const <String, dynamic>{};
    final show = store.findShowAny(b['showId']);
    if (show == null) {
      return const ApiResult(404, {'ok': false, 'error': '找不到条目'});
    }
    final meta = store.readMeta();
    store.trackMeta(meta);
    final mk = show.id;
    if (jtruthy(b['clear'])) meta.remove(mk);
    if (await net.detectBgmHost() != null) {
      await match.fetchFromBangumi(show, meta);
    } else {
      await match.fetchFromDanmaku(show, meta);
    }
    store.writeMeta(meta);
    final entry = meta[mk] is Map
        ? meta[mk] as Map
        : (jtruthy(show.metaKey) && meta[show.metaKey] is Map
              ? meta[show.metaKey] as Map
              : const {});
    return ApiResult(200, {
      'ok': jtruthy(entry['bgmId']),
      'bgmId': jtruthy(entry['bgmId']) ? entry['bgmId'] : null,
      'title': jtruthy(entry['title']) ? entry['title'] : null,
      'tags': jtruthy(entry['tags']) ? entry['tags'] : <dynamic>[],
      'date': jtruthy(entry['date']) ? entry['date'] : null,
      'score': entry['matchScore'],
      'needConfirm': jtruthy(entry['needConfirm']),
      'noresult': jtruthy(entry['noresult']),
    });
  }

  /// 从文库移除条目（仅移除索引与匹配信息，不删除磁盘文件与观看进度）。
  ApiResult removeShows(Map<String, dynamic>? body) {
    final raw = body?['ids'];
    final ids = raw is List ? raw : const <dynamic>[];
    final r = actions.removeShows(ids);
    return ApiResult(jtruthy(r['ok']) ? 200 : 400, r);
  }

  /// 对应 `POST /api/open-folder`。
  ApiResult openFolder(Map<String, dynamic>? body) {
    final r = actions.openFolder(body);
    return ApiResult(jtruthy(r['ok']) ? 200 : 400, r);
  }
}
