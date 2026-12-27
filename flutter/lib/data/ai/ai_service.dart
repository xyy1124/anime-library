import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../json_store.dart';
import '../network/http_transport.dart';
import '../progress/progress.dart' show jsToNumber;
import '../text/collation.dart' show stableSort;
import '../text/js.dart';
import 'ai_cache_lookup.dart';
import 'ai_settings.dart';

class AiHttpException implements Exception {
  AiHttpException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class AiTitleAnalysis {
  AiTitleAnalysis({
    required this.seriesTitle,
    required this.specificTitle,
    required this.titleCn,
    required this.titleJp,
    required this.mediaType,
    required this.seasonNo,
    required this.movieNo,
    required this.year,
    required this.searchQueries,
    required this.confidence,
    required this.reason,
  });

  final String seriesTitle;
  final String specificTitle;
  final String titleCn;
  final String titleJp;
  final String mediaType;
  final num seasonNo;
  final num movieNo;
  final num year;
  final List<String> searchQueries;
  final double confidence;
  final String reason;

  factory AiTitleAnalysis.fromMap(Object? raw) {
    final m = raw is Map ? raw : const {};
    return AiTitleAnalysis(
      seriesTitle: jstr(m['series_title']),
      specificTitle: jstr(m['specific_title']),
      titleCn: jstr(m['title_cn']),
      titleJp: jstr(m['title_jp']),
      mediaType: jstr(m['media_type']).isEmpty
          ? 'unknown'
          : jsString(m['media_type']),
      seasonNo: m['season_no'] is num ? m['season_no'] as num : 0,
      movieNo: m['movie_no'] is num ? m['movie_no'] as num : 0,
      year: m['year'] is num ? m['year'] as num : 0,
      searchQueries: m['search_queries'] is List
          ? [for (final q in m['search_queries'] as List) jsString(q)]
          : const [],
      confidence: m['confidence'] is num
          ? (m['confidence'] as num).toDouble()
          : 0,
      reason: jstr(m['reason']),
    );
  }

  /// 传给 `aiAssignShow` 的 info 结构（与旧版 analysis 对象字段一致）。
  Map<String, dynamic> toInfoMap() => {
    'confidence': confidence,
    'reason': reason,
    'media_type': mediaType,
  };
}

class AiWebInfo {
  AiWebInfo({
    required this.titleCn,
    required this.titleJp,
    required this.mediaType,
    required this.seasonNo,
    required this.movieNo,
    required this.year,
    required this.searchQueries,
    required this.confidence,
    required this.reason,
    required this.evidenceUrls,
  });

  final String titleCn;
  final String titleJp;
  final String mediaType;
  final num seasonNo;
  final num movieNo;
  final num year;
  final List<String> searchQueries;
  final double confidence;
  final String reason;
  final List<String> evidenceUrls;

  Map<String, dynamic> toInfoMap() => {
    'confidence': confidence,
    'reason': reason,
    'media_type': mediaType,
    'evidence_urls': evidenceUrls,
  };
}

class AiClassifyResult {
  AiClassifyResult({
    required this.i,
    required this.kind,
    required this.confidence,
    required this.reason,
  });

  final int i;
  final String kind;
  final double confidence;
  final String reason;
}

class AiSearchResult {
  AiSearchResult(this.raw);

  final Map<String, dynamic> raw;

  factory AiSearchResult.fromMap(Object? v) =>
      AiSearchResult(v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{});

  String get title => jstr(raw['title']);
  String get url => jstr(raw['url']);
  String get snippet => jstr(raw['snippet']);
  String get summary => jstr(raw['summary']);
  String get content => jstr(raw['content']);
  Object? get siteName => raw['site_name'];
  Object? get date => raw['date'];
  num get authority => raw['authority'] is num ? raw['authority'] as num : -1;
  num get rerankScore => raw['rerank_score'] is num ? raw['rerank_score'] as num : 0;

  Map<String, dynamic> toJson() => raw;
}

class AiFetchResult {
  AiFetchResult({required this.title, required this.content});

  final String title;
  final String content;

  factory AiFetchResult.fromMap(Object? v) {
    final m = v is Map ? v : const {};
    return AiFetchResult(title: jstr(m['title']), content: jstr(m['content']));
  }

  Map<String, dynamic> toJson() => {'title': title, 'content': content};
}

const List<String> aiClassifyKinds = ['main', 'movie', 'ova', 'oped', 'pv', 'extra'];

double _clamp01(Object? v) {
  final n = jsToNumber(v);
  final x = n.isNaN ? 0.0 : n;
  return x < 0 ? 0.0 : (x > 1 ? 1.0 : x);
}

num _numOrZero(Object? v) {
  final n = jsToNumber(v);
  return (n.isNaN || n == 0) ? 0 : jsNumber(n);
}

String _slice(String s, int n) => s.length > n ? s.substring(0, n) : s;

String _errorText(Object e) {
  if (e is AiHttpException) return e.message;
  if (e is HttpTransportException) return e.message;
  final s = e.toString();
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}

/// DeepSeek AI 辅助层（对话 JSON、搜索/抓取工具、缓存与用量统计）。
///
/// 对应 ai.js：`normalizeTitle / classifyCached / classifyEpisodes /
/// search / fetchPage / extractFromWeb / stats / reloadConfig`。
/// 缓存与用量沿用 `data/ai-cache.json` 和 `data/ai-usage.json`。
class AiService {
  AiService({
    required this.settings,
    required this.transport,
    this.log,
    DateTime Function()? now,
    Future<void> Function(Duration)? delay,
    this.saveDebounce = const Duration(milliseconds: 800),
  }) : now = now ?? DateTime.now,
       delay = delay ?? Future<void>.delayed,
       cacheFile = p.join(settings.dataDir, 'ai-cache.json'),
       usageFile = p.join(settings.dataDir, 'ai-usage.json') {
    cfg = settings.load();
    _loadCache();
    _loadUsage();
  }

  final AiSettingsService settings;
  final HttpTransport transport;
  final String cacheFile;
  final String usageFile;
  final void Function(String message)? log;
  final DateTime Function() now;
  final Future<void> Function(Duration) delay;
  final Duration saveDebounce;

  late AiConfig cfg;
  late Map<String, dynamic> _cache;
  late Map<String, dynamic> _usage;
  Timer? _saveTimer;

  Future<void> _chatChain = Future<void>.value();
  Future<void> _searchChain = Future<void>.value();

  bool get enabled => cfg.enabled;

  /// DeepSeek Chat Completions 的内置服务端联网工具（`deepseek_web_search`）
  /// 仅支持 `deepseek-flash` 模型；其他模型自动回退为普通对话/独立搜索接口。
  bool get supportsBuiltinWebSearch =>
      cfg.model.trim().toLowerCase().startsWith('deepseek-flash');

  void _logLine(String m) => log?.call(m);

  // ---- 缓存与用量 ----

  void _loadCache() {
    final loaded = readJsonFile(cacheFile, null);
    final c = loaded is Map
        ? Map<String, dynamic>.from(loaded)
        : <String, dynamic>{};
    c['version'] = 1;
    for (final k in const ['classify', 'titles', 'search', 'fetch']) {
      final v = c[k];
      c[k] = v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
    }
    _cache = c;
  }

  String _todayKey() =>
      now().toUtc().toIso8601String().substring(0, 10);

  void _loadUsage() {
    final today = _todayKey();
    final saved = readJsonFile(usageFile, null);
    _usage = <String, dynamic>{
      'date': today,
      'chatCalls': 0,
      'searchCalls': 0,
      'fetchCalls': 0,
      'webSearchCalls': 0,
      'webFetchCalls': 0,
      'promptTokens': 0,
      'completionTokens': 0,
      'estimatedCostCny': 0,
      'lastError': null,
    };
    // 跨重启保留当天累计用量（只累计同一天；换日由 rollDay 清零）
    if (saved is Map && saved['date'] == today) {
      for (final k in const [
        'chatCalls',
        'searchCalls',
        'fetchCalls',
        'webSearchCalls',
        'webFetchCalls',
        'promptTokens',
        'completionTokens',
        'estimatedCostCny',
      ]) {
        final v = saved[k];
        _usage[k] = jsNumber(jsToNumber(jtruthy(v) ? v : 0));
      }
    }
  }

  void _scheduleSave() {
    if (_saveTimer != null) return;
    _saveTimer = Timer(saveDebounce, () {
      _saveTimer = null;
      flush();
    });
  }

  /// 立即把缓存与用量写盘（对应 ai.js `flush`）。
  void flush() {
    try {
      Directory(settings.dataDir).createSync(recursive: true);
      final tmp = '$cacheFile.tmp';
      File(tmp).writeAsStringSync(jsonEncode(_cache));
      File(tmp).renameSync(cacheFile);
    } catch (e) {
      _logLine('缓存写入失败：$_errorText(e)');
    }
    try {
      Directory(settings.dataDir).createSync(recursive: true);
      final tmp = '$usageFile.tmp';
      File(tmp).writeAsStringSync(const JsonEncoder.withIndent(' ').convert(_usage));
      File(tmp).renameSync(usageFile);
    } catch (_) {}
  }

  /// 取消待执行的防抖保存并立即落盘（对应进程 exit 时的自动 flush）。
  void dispose() {
    if (_saveTimer != null) {
      _saveTimer!.cancel();
      _saveTimer = null;
      flush();
    }
  }

  void reloadConfig() {
    cfg = settings.load();
  }

  void clearLastError() {
    _usage['lastError'] = null;
  }

  Map<String, dynamic> configInfo() => {
    'model': cfg.model,
    'baseUrl': cfg.baseUrl,
    'maxChatCalls': jsNumber(cfg.maxChatCalls),
    'maxSearchCalls': jsNumber(cfg.maxSearchCalls),
  };

  String _hash(String s) => sha1Hex(s).substring(0, 20);

  num _usageNum(String key) {
    final v = _usage[key];
    return v is num ? v : 0;
  }

  void _rollDay() {
    final d = _todayKey();
    if (d != _usage['date']) {
      _usage['date'] = d;
      _usage['chatCalls'] = 0;
      _usage['searchCalls'] = 0;
      _usage['fetchCalls'] = 0;
      _usage['webSearchCalls'] = 0;
      _usage['webFetchCalls'] = 0;
      _usage['promptTokens'] = 0;
      _usage['completionTokens'] = 0;
      _usage['estimatedCostCny'] = 0;
    }
  }

  bool _isPeak() {
    final bj = now().toUtc().add(const Duration(hours: 8));
    final day = bj.weekday;
    if (day == DateTime.saturday || day == DateTime.sunday) return false;
    final h = bj.hour;
    return (h >= 9 && h < 12) || (h >= 14 && h < 18);
  }

  ({double inMiss, double out}) _priceFor() {
    final pro = RegExp('pro', caseSensitive: false).hasMatch(cfg.model);
    final peak = _isPeak();
    return pro
        ? (inMiss: peak ? 9 : 4.5, out: peak ? 27 : 13.5)
        : (inMiss: peak ? 2 : 1, out: peak ? 8 : 4);
  }

  void addChatUsage(Object? usageRaw) {
    _rollDay();
    _usage['chatCalls'] = (_usageNum('chatCalls')) + 1;
    final u = usageRaw is Map ? usageRaw : const {};
    final pt = jsToNumber(jtruthy(u['prompt_tokens']) ? u['prompt_tokens'] : 0);
    final ct = jsToNumber(
      jtruthy(u['completion_tokens']) ? u['completion_tokens'] : 0,
    );
    final ptSafe = pt.isFinite ? pt : 0.0;
    final ctSafe = ct.isFinite ? ct : 0.0;
    _usage['promptTokens'] = jsNumber(_usageNum('promptTokens').toDouble() + ptSafe);
    _usage['completionTokens'] = jsNumber(
      _usageNum('completionTokens').toDouble() + ctSafe,
    );
    final price = _priceFor();
    _usage['estimatedCostCny'] =
        _usageNum('estimatedCostCny').toDouble() +
        (ptSafe / 1e6) * price.inMiss +
        (ctSafe / 1e6) * price.out;
  }

  /// 统计 Chat Completions 内置服务端联网工具调用次数。
  /// 这些工具不单独计费（只按上方模型 token 计费）。
  void addServerToolUsage(Object? usageRaw) {
    if (usageRaw is! Map) return;
    final stu = usageRaw['server_tool_use'];
    if (stu is! Map) return;
    final ts = jsToNumber(jtruthy(stu['tool_search']) ? stu['tool_search'] : 0);
    if (ts.isFinite && ts > 0) {
      _usage['webSearchCalls'] = jsNumber(_usageNum('webSearchCalls').toDouble() + ts);
    }
    final tf = jsToNumber(jtruthy(stu['tool_fetch']) ? stu['tool_fetch'] : 0);
    if (tf.isFinite && tf > 0) {
      _usage['webFetchCalls'] = jsNumber(_usageNum('webFetchCalls').toDouble() + tf);
    }
  }

  void _trimCache() {
    void cap(String key, int n) {
      final obj = _cache[key] as Map;
      final ks = obj.keys.toList();
      if (ks.length <= n) return;
      final entries = <({String k, double at, bool manual})>[
        for (final k in ks)
          (
            k: jsString(k),
            at: obj[k] is Map && jtruthy((obj[k] as Map)['at'])
                ? jsToNumber((obj[k] as Map)['at'])
                : 0.0,
            manual: obj[k] is Map && (obj[k] as Map)['manual'] == true,
          ),
      ];
      final removable = entries.where((e) => !e.manual).toList();
      stableSort(removable, (a, b) => a.at.compareTo(b.at));
      for (final e in removable.take(ks.length - n)) {
        obj.remove(e.k);
      }
    }

    cap('search', 200);
    cap('fetch', 80);
    cap('titles', 2000);
    cap('classify', 8000);
  }

  // ---- HTTP ----

  Future<Object?> postJSON(String endpoint, Object body) async {
    final timeoutMs = cfg.timeoutMs;
    final timeout = Duration(
      milliseconds: timeoutMs.isFinite && timeoutMs > 0
          ? timeoutMs.round()
          : 45000,
    );
    HttpResponse resp;
    try {
      resp = await transport.send(
        HttpRequestSpec(
          method: 'POST',
          url: cfg.baseUrl + endpoint,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${cfg.apiKey}',
          },
          body: jsonEncode(body),
          timeout: timeout,
        ),
      );
    } catch (e) {
      throw AiHttpException(_errorText(e));
    }
    final text = resp.text;
    Object? json;
    try {
      json = jsonDecode(text);
    } catch (_) {}
    final ok = resp.status >= 200 && resp.status < 300;
    if (!ok) {
      String? msg;
      if (json is Map) {
        final err = json['error'];
        if (err is Map) {
          final m = jtruthy(err['message']) ? err['message'] : err['type'];
          if (jtruthy(m)) msg = jsString(m);
        }
      }
      msg ??= _slice(text, 200);
      if (msg.isEmpty) msg = 'HTTP ${resp.status}';
      throw AiHttpException(msg, statusCode: resp.status);
    }
    if (!jtruthy(json)) {
      throw AiHttpException('响应不是 JSON：${_slice(text, 120)}', statusCode: resp.status);
    }
    return json;
  }

  Object? parseJsonContent(Object? content) {
    var s = jstr(content).trim();
    s = s.replaceFirst(RegExp(r'^```(?:json)?\s*', caseSensitive: false), '');
    s = s.replaceFirst(RegExp(r'\s*```$'), '');
    try {
      return jsonDecode(s);
    } catch (_) {}
    final a = s.indexOf('{');
    final b = s.lastIndexOf('}');
    if (a >= 0 && b > a) {
      try {
        return jsonDecode(s.substring(a, b + 1));
      } catch (_) {}
    }
    return null;
  }

  Future<T> _serialChat<T>(Future<T> Function() fn) {
    final result = _chatChain.then((_) => fn());
    _chatChain = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<T> _serialSearch<T>(Future<T> Function() fn) {
    final result = _searchChain.then((_) => fn());
    _searchChain = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<Map<String, dynamic>?> chatJSON(
    String system,
    String user, [
    int maxTokens = 800,
  ]) => _chatJSON(system, user, maxTokens, webSearch: false);

  /// 与 [chatJSON] 相同，但为 `deepseek-flash` 声明内置服务端工具
  /// `deepseek_web_search`：搜索在服务端完成、不单独计费（仅按模型 token 计费）。
  /// 声明该工具的请求不能同时传 `response_format: json_object`（会返回 400），
  /// 因此改为在提示词中要求只输出 JSON，并在 400 时回退普通 JSON 模式。
  Future<Map<String, dynamic>?> chatJSONWeb(
    String system,
    String user, [
    int maxTokens = 800,
  ]) => _chatJSON(system, user, maxTokens, webSearch: true);

  Future<Map<String, dynamic>?> _chatJSON(
    String system,
    String user,
    int maxTokens, {
    required bool webSearch,
  }) async {
    if (!cfg.enabled) return null;
    if (_usageNum('chatCalls') >= cfg.maxChatCalls) {
      _usage['lastError'] = '已达本轮对话调用上限';
      _logLine('已达本轮对话调用上限，跳过');
      return null;
    }
    return _serialChat(() async {
      var useWeb = webSearch && supportsBuiltinWebSearch;
      List<Map<String, String>> messagesFor({
        required bool web,
        bool strictJson = false,
      }) {
        final String sys;
        if (strictJson) {
          sys =
              '$system${web ? ' 可使用联网搜索核实信息。' : ''} 只输出一个合法 JSON 对象，不要 Markdown、不要解释。';
        } else if (web) {
          sys =
              '$system 如信息不足或不确定，可先使用联网搜索核实；最终只输出一个合法 JSON 对象，不要 Markdown、不要解释。';
        } else {
          sys = system;
        }
        return [
          {'role': 'system', 'content': sys},
          {'role': 'user', 'content': user},
        ];
      }

      Map<String, dynamic> bodyFor(bool web) => {
        'model': cfg.model,
        'messages': messagesFor(web: web),
        if (web)
          'tools': [
            {'type': 'deepseek_web_search'},
          ]
        else
          'response_format': {'type': 'json_object'},
        'thinking': {'type': cfg.thinking ? 'enabled' : 'disabled'},
        'temperature': 0,
        'max_tokens': maxTokens,
        'stream': false,
      };

      var body = bodyFor(useWeb);
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final j = await postJSON('/chat/completions', body);
          final jm = j is Map ? j : const {};
          final choices = jm['choices'];
          Map? msg;
          if (choices is List && choices.isNotEmpty && choices[0] is Map) {
            final m = (choices[0] as Map)['message'];
            if (m is Map) msg = m;
          }
          final usageRaw = jm['usage'] is Map ? jm['usage'] as Map : null;
          addChatUsage(usageRaw);
          addServerToolUsage(usageRaw);
          final rawContent = (msg != null && jtruthy(msg['content']))
              ? msg['content']
              : msg?['reasoning_content'];
          final parsed = parseJsonContent(rawContent ?? '');
          if (parsed != null && jtruthy(parsed)) {
            _scheduleSave();
            return parsed is Map
                ? Map<String, dynamic>.from(parsed)
                : <String, dynamic>{};
          }
          final rawStr = jstr(rawContent);
          _logLine('AI 返回非 JSON：${_slice(rawStr, 140)}');
          body['messages'] = messagesFor(web: useWeb, strictJson: true);
          body['max_tokens'] = maxTokens > 1200 ? maxTokens : 1200;
          _logLine('AI 返回非 JSON，重试一次');
        } catch (e) {
          _usage['lastError'] = _errorText(e);
          _logLine('AI 请求失败：${_usage['lastError']}');
          if (useWeb &&
              e is AiHttpException &&
              e.statusCode == 400 &&
              attempt == 0) {
            useWeb = false;
            body = bodyFor(false);
            _logLine('内置联网搜索不可用，回退普通对话重试');
            continue;
          }
          if (attempt == 1) return null;
          await delay(const Duration(milliseconds: 800));
        }
      }
      return null;
    });
  }

  // ---- 片名分析 ----

  /// 给一条本地条目做片名分析（带缓存）。对应 ai.js `normalizeTitle`。
  /// [webSearch] 为 true 且模型支持时允许内置联网搜索核实片名/季部信息，
  /// 使用独立的缓存键，避免和未联网结果混用。
  Future<AiTitleAnalysis?> normalizeTitle(
    Map<String, dynamic>? ctx, {
    bool webSearch = false,
  }) async {
    if (!cfg.enabled) return null;
    final useWeb = webSearch && supportsBuiltinWebSearch;
    final episodes = (ctx != null && ctx['episodes'] is List)
        ? ctx['episodes'] as List
        : const [];
    final sample = episodes
        .take(4)
        .map((e) {
          final m = e is Map ? e : const {};
          return '${jstr(m['name'])} @ ${jstr(m['dir'])}';
        })
        .join('\n');
    final key =
        '${useWeb ? 'tw' : 't'}:${_hash([
          ctx?['title'] == null ? '' : jsString(ctx!['title']),
          ctx?['series_title'] == null ? '' : jsString(ctx!['series_title']),
          ctx?['sub_title'] == null ? '' : jsString(ctx!['sub_title']),
          sample,
        ].join('|'))}';
    final hit = (_cache['titles'] as Map)[key];
    if (hit is Map &&
        jtruthy(hit['value']) &&
        (now().millisecondsSinceEpoch - jsToNumber(hit['at'])) <
            cfg.cacheTtlMs * 4) {
      return AiTitleAnalysis.fromMap(hit['value']);
    }

    const system = '你是日本动画媒体库的片名分析器。只输出 JSON，不输出解释文字。';
    final exampleLines = <String>[];
    for (var i = 0; i < episodes.length && i < 6; i++) {
      final e = episodes[i];
      final m = e is Map ? e : const {};
      exampleLines.add('${i + 1}. ${jstr(m['name'])} | 目录：${jstr(m['dir'])}');
    }
    final examples = exampleLines.join('\n');
    final user =
        '分析下面这条本地动画条目，给出正式作品名、季/部/剧场版序号，以及可用于 Bangumi 搜索的查询词。\n\n'
        '标题：${jstr(ctx?['title'])}\n'
        '系列名：${jstr(ctx?['series_title'])}\n'
        '副标题/目录：${jstr(ctx?['sub_title'])}\n'
        '内容类型提示：${jstr(ctx?['order_label'])}\n'
        '文件/子目录样例：\n'
        '${examples.isEmpty ? '（无）' : examples}\n\n'
        '输出 JSON，格式：{"series_title":"","specific_title":"","title_cn":"","title_jp":"","media_type":"tv|movie|ova|special|unknown","season_no":0,"movie_no":0,"year":0,"search_queries":[""],"confidence":0.0,"reason":""}\n'
        '规则：search_queries 最多 4 个，优先中文正式名，其次日文名/英文名；不确定的字段用空字符串或 0；不要编造不存在的作品。'
        '${useWeb ? '\n联网核实：本地文件夹名可能含字幕组、画质等噪声或被改写；请联网搜索确认作品正式名称、类型（TV/剧场版/OVA/SP）及季/部/剧场版序号，search_queries 使用能在 Bangumi 搜到该作品的名称。' : ''}';

    final j = useWeb
        ? await chatJSONWeb(system, user, 700)
        : await chatJSON(system, user, 700);
    if (j == null) return null;
    final mediaTypeRaw = j['media_type'];
    final mediaType = const ['tv', 'movie', 'ova', 'special', 'unknown']
            .contains(mediaTypeRaw)
        ? mediaTypeRaw as String
        : 'unknown';
    final value = <String, dynamic>{
      'series_title': jtruthy(j['series_title']) ? jsString(j['series_title']) : '',
      'specific_title': jtruthy(j['specific_title'])
          ? jsString(j['specific_title'])
          : '',
      'title_cn': jtruthy(j['title_cn']) ? jsString(j['title_cn']) : '',
      'title_jp': jtruthy(j['title_jp']) ? jsString(j['title_jp']) : '',
      'media_type': mediaType,
      'season_no': _numOrZero(j['season_no']),
      'movie_no': _numOrZero(j['movie_no']),
      'year': _numOrZero(j['year']),
      'search_queries': j['search_queries'] is List
          ? (j['search_queries'] as List)
                .map((q) => jsString(q))
                .where((q) => q.isNotEmpty)
                .take(4)
                .toList()
          : <String>[],
      'confidence': _clamp01(j['confidence']),
      'reason': jtruthy(j['reason']) ? jsString(j['reason']) : '',
    };
    final queries = value['search_queries'] as List<String>;
    if (queries.isEmpty) {
      for (final q in [
        value['title_cn'] as String,
        value['title_jp'] as String,
        value['specific_title'] as String,
      ]) {
        if (q.isNotEmpty && !queries.contains(q)) queries.add(q);
      }
    }
    (_cache['titles'] as Map)[key] = {
      'value': value,
      'at': now().millisecondsSinceEpoch,
    };
    _trimCache();
    _scheduleSave();
    return AiTitleAnalysis.fromMap(value);
  }

  String _classifyKey(String name, String dir) =>
      'c:${_hash('$name|$dir')}';

  /// 已缓存的 AI 分类（只返回置信度 >= 0.7 的结果，供 classifyEpisode 同步读取）。
  /// 手动指定的分类不受 AI 开关限制，始终生效。
  String? classifyCached(String name, String dir) {
    final classify = _cache['classify'] as Map;
    final manual = aiManualKind(classify, name, dir);
    if (manual != null) return manual;
    if (!cfg.enabled) return null;
    return aiClassifiedKind(classify, name, dir);
  }

  /// 某条剧集是否有手动指定的分类。
  bool isManualClassified(String name, String dir) =>
      aiManualKind(_cache['classify'] as Map, name, dir) != null;

  /// 某条剧集在缓存中的分类信息（含手动/AI 来源）。
  Map<String, dynamic>? classificationInfo(String name, String dir) {
    final hit = (_cache['classify'] as Map)[_classifyKey(name, dir)];
    if (hit is! Map) return null;
    return <String, dynamic>{
      'kind': jstr(hit['kind']),
      'confidence': hit['confidence'],
      'reason': jstr(hit['reason']),
      'manual': hit['manual'] == true,
      'at': hit['at'],
    };
  }

  /// 写入手动指定分类（立即写盘，优先级高于规则与 AI）。
  void setManualKind(String name, String dir, String kind) {
    (_cache['classify'] as Map)[_classifyKey(name, dir)] = <String, dynamic>{
      'kind': kind,
      'confidence': 1,
      'reason': '手动分类',
      'manual': true,
      'at': now().millisecondsSinceEpoch,
    };
    _trimCache();
    flush();
  }

  /// 写入单条 AI 重新分类结果（会覆盖手动指定，立即写盘）。
  void setAiKind(
    String name,
    String dir,
    String kind, {
    required double confidence,
    String reason = '',
  }) {
    (_cache['classify'] as Map)[_classifyKey(name, dir)] = <String, dynamic>{
      'kind': kind,
      'confidence': confidence,
      'reason': reason,
      'at': now().millisecondsSinceEpoch,
    };
    _trimCache();
    flush();
  }

  /// 清除某条剧集的分类缓存（含手动指定/AI 结果），恢复按规则自动判断。
  bool clearClassify(String name, String dir) {
    final classify = _cache['classify'] as Map;
    final key = _classifyKey(name, dir);
    if (!classify.containsKey(key)) return false;
    classify.remove(key);
    flush();
    return true;
  }

  /// 批量判断歧义文件；返回结果并写入缓存。对应 ai.js `classifyEpisodes`。
  /// 默认在模型支持时启用内置联网搜索（免费，仅按 token 计费），
  /// 让模型对不熟悉的作品/特典/剧场版文件联网核实后再分类。
  Future<List<AiClassifyResult>> classifyEpisodes(
    List<Map<String, dynamic>> items, {
    bool dryRun = false,
    bool webSearch = true,
  }) async {
    if (!cfg.enabled || items.isEmpty) return [];
    final useWeb = webSearch && supportsBuiltinWebSearch;
    const system =
        '你是动画文件分类器。kind 只能是 main（正片）、movie（剧场版）、ova（OVA/SP/特典/短剧/总集篇）、oped（片头片尾）、pv（预告/CM）、extra（菜单/扫描件/图集）。只输出 JSON。';
    final lines = <String>[];
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      final promptDir = jtruthy(it['promptDir']) ? it['promptDir'] : it['dir'];
      lines.add('${i + 1}. 文件名：${jstr(it['name'])}；父目录：${jstr(promptDir)}');
    }
    final user =
        '判断下面每个文件的内容类型。\n${lines.join('\n')}\n\n'
        '输出 JSON：{"items":[{"i":1,"kind":"movie","confidence":0.99,"reason":""}]}\n'
        '规则：单个电影文件/名称或目录含 Movie26、剧场版 = movie；含 NCOP/NCED/Creditless = oped；含 预告/CM/PV = pv；含 菜单/Menu/Scans/Booklet/图集 = extra；含 OVA/OAD/SP/特典/总集篇/短篇 = ova；普通集号文件 = main。'
        '${useWeb ? '\n联网核实：遇到不熟悉的作品、特典名、总集篇或剧场版文件，可先联网搜索该作品资料确认文件性质后再判断。' : ''}';
    final maxTokensRaw = 320 + items.length * 90;
    final maxTokens = maxTokensRaw < 2200 ? maxTokensRaw : 2200;
    final j = useWeb
        ? await chatJSONWeb(system, user, maxTokens)
        : await chatJSON(system, user, maxTokens);
    if (j == null || j['items'] is! List) return [];
    final out = <AiClassifyResult>[];
    for (final raw in j['items'] as List) {
      if (raw is! Map) continue;
      final iNum = jsToNumber(raw['i']);
      final idxD = iNum - 1;
      if (!idxD.isFinite || idxD != idxD.truncateToDouble()) continue;
      final idx = idxD.toInt();
      if (idx < 0 || idx >= items.length) continue;
      final it = items[idx];
      final kindRaw = raw['kind'];
      final kind = aiClassifyKinds.contains(kindRaw) ? kindRaw as String : null;
      if (kind == null) continue;
      final confidence = _clamp01(raw['confidence']);
      final reason = jtruthy(raw['reason']) ? jsString(raw['reason']) : '';
      if (!dryRun) {
        (_cache['classify'] as Map)['c:${_hash('${jstr(it['name'])}|${jstr(it['dir'])}')}'] = {
          'kind': kind,
          'confidence': confidence,
          'reason': reason,
          'at': now().millisecondsSinceEpoch,
        };
      }
      out.add(
        AiClassifyResult(
          i: idx + 1,
          kind: kind,
          confidence: confidence,
          reason: reason,
        ),
      );
    }
    if (!dryRun) {
      _trimCache();
      _scheduleSave();
    }
    return out;
  }

  // ---- 搜索 / 抓取 / 网页核对 ----

  /// DeepSeek 官方网页搜索（结果缓存 7 天）。对应 ai.js `search`。
  Future<List<AiSearchResult>> search(
    String query, {
    Object? count = 5,
    bool needContent = false,
  }) async {
    if (!cfg.enabled || query.isEmpty) return [];
    if (_usageNum('searchCalls') >= cfg.maxSearchCalls) {
      _usage['lastError'] = '已达本轮搜索调用上限';
      _logLine('已达本轮搜索调用上限，跳过');
      return [];
    }
    final countNumRaw = count == null ? 0.0 : jsToNumber(count);
    final countBase = (countNumRaw.isNaN || countNumRaw == 0) ? 5.0 : countNumRaw;
    final countClamped = countBase < 1 ? 1.0 : (countBase > 10 ? 10.0 : countBase);
    final countNum = jsNumber(countClamped);
    final nc = needContent;
    final key =
        's:${_hash('$query|${jsNumToString(countNum)}|${nc ? 1 : 0}')}';
    final hit = (_cache['search'] as Map)[key];
    if (hit is Map &&
        hit['results'] is List &&
        (now().millisecondsSinceEpoch - jsToNumber(hit['at'])) <
            cfg.cacheTtlMs) {
      return [for (final r in hit['results'] as List) AiSearchResult.fromMap(r)];
    }

    return _serialSearch(() async {
      try {
        _rollDay();
        _usage['searchCalls'] = _usageNum('searchCalls') + 1;
        _usage['estimatedCostCny'] = _usageNum('estimatedCostCny').toDouble() + 0.005;
        final j = await postJSON('/v1/tools/search', {
          'query': _slice(query, 128),
          'count': countNum,
          'need_content': nc,
        });
        final jm = j is Map ? j : const {};
        final rawResults = jm['results'] is List
            ? jm['results'] as List
            : const [];
        final results = <Map<String, dynamic>>[];
        for (final raw in rawResults) {
          final r = raw is Map ? raw : const {};
          results.add(<String, dynamic>{
            'title': jtruthy(r['title']) ? jsString(r['title']) : '',
            'url': jtruthy(r['url']) ? jsString(r['url']) : '',
            'snippet': jtruthy(r['snippet']) ? jsString(r['snippet']) : '',
            'summary': jtruthy(r['summary']) ? jsString(r['summary']) : '',
            'content': nc
                ? _slice(jtruthy(r['content']) ? jsString(r['content']) : '', 6000)
                : '',
            'site_name': jtruthy(r['site_name']) ? r['site_name'] : null,
            'date': jtruthy(r['date']) ? r['date'] : null,
            'authority': jsNumber(
              jsToNumber(r['authority'] ?? -1),
            ),
            'rerank_score': jsNumber(
              jsToNumber(jtruthy(r['rerank_score']) ? r['rerank_score'] : 0),
            ),
          });
        }
        (_cache['search'] as Map)[key] = {
          'results': results,
          'at': now().millisecondsSinceEpoch,
        };
        _trimCache();
        _scheduleSave();
        return [for (final r in results) AiSearchResult.fromMap(r)];
      } catch (e) {
        _usage['lastError'] = _errorText(e);
        _logLine('AI 搜索失败：${_usage['lastError']}');
        return <AiSearchResult>[];
      }
    });
  }

  /// DeepSeek 官方网页抓取（返回 Markdown）。对应 ai.js `fetchPage`。
  Future<AiFetchResult?> fetchPage(String url) async {
    if (!cfg.enabled || url.isEmpty) return null;
    final key = 'f:${_hash(url)}';
    final hit = (_cache['fetch'] as Map)[key];
    if (hit is Map &&
        jtruthy(hit['value']) &&
        (now().millisecondsSinceEpoch - jsToNumber(hit['at'])) <
            cfg.cacheTtlMs) {
      return AiFetchResult.fromMap(hit['value']);
    }
    return _serialSearch(() async {
      try {
        _rollDay();
        _usage['fetchCalls'] = _usageNum('fetchCalls') + 1;
        _usage['estimatedCostCny'] = _usageNum('estimatedCostCny').toDouble() + 0.005;
        final j = await postJSON('/v1/tools/fetch', {'url': _slice(url, 8192)});
        final jm = j is Map ? j : const {};
        final value = <String, dynamic>{
          'title': jtruthy(jm['title']) ? jsString(jm['title']) : '',
          'content': _slice(
            jtruthy(jm['content']) ? jsString(jm['content']) : '',
            12000,
          ),
        };
        (_cache['fetch'] as Map)[key] = {
          'value': value,
          'at': now().millisecondsSinceEpoch,
        };
        _trimCache();
        _scheduleSave();
        return AiFetchResult.fromMap(value);
      } catch (e) {
        _usage['lastError'] = _errorText(e);
        _logLine('AI 抓取失败：${_usage['lastError']}');
        return null;
      }
    });
  }

  /// 让模型从搜索结果里提取正式片名/类型/季号。对应 ai.js `extractFromWeb`。
  Future<AiWebInfo?> extractFromWeb(
    Map<String, dynamic> ctx,
    List<AiSearchResult> results,
  ) async {
    final items = results.take(5).toList();
    if (!cfg.enabled || items.isEmpty) return null;
    const system = '你是动画资料核对器。只根据给出的网页搜索结果提取信息，只输出 JSON。';
    final blocks = <String>[];
    for (var i = 0; i < items.length; i++) {
      final r = items[i];
      final summary = r.summary.isNotEmpty ? r.summary : r.snippet;
      blocks.add(
        '${i + 1}. ${r.title}\nURL：${r.url}\n摘要：${_slice(summary, 800)}\n'
        '正文：${_slice(r.content, 1200)}',
      );
    }
    final user =
        '本地条目信息：\n'
        '标题：${jstr(ctx['title'])}\n'
        '系列名：${jstr(ctx['series_title'])}\n'
        '副标题：${jstr(ctx['sub_title'])}\n\n'
        '网页搜索结果：\n${blocks.join('\n\n')}\n\n'
        '输出 JSON：{"title_cn":"","title_jp":"","media_type":"tv|movie|ova|special|unknown","season_no":0,"movie_no":0,"year":0,"search_queries":[""],"confidence":0.0,"reason":"","evidence_urls":[""]}\n'
        '规则：只提取网页明确写到的信息；来源冲突或没写清楚就把 confidence 调低；不要编造。';
    final j = await chatJSON(system, user, 700);
    if (j == null) return null;
    final mediaTypeRaw = j['media_type'];
    final mediaType = const ['tv', 'movie', 'ova', 'special', 'unknown']
            .contains(mediaTypeRaw)
        ? mediaTypeRaw as String
        : 'unknown';
    final queries = j['search_queries'] is List
        ? (j['search_queries'] as List)
              .map((q) => jsString(q))
              .where((q) => q.isNotEmpty)
              .take(4)
              .toList()
        : <String>[];
    final titleCn = jtruthy(j['title_cn']) ? jsString(j['title_cn']) : '';
    final titleJp = jtruthy(j['title_jp']) ? jsString(j['title_jp']) : '';
    if (queries.isEmpty) {
      for (final q in [titleCn, titleJp]) {
        if (q.isNotEmpty && !queries.contains(q)) queries.add(q);
      }
    }
    final evidence = j['evidence_urls'] is List
        ? (j['evidence_urls'] as List)
              .map((u) => jsString(u))
              .take(5)
              .toList()
        : <String>[];
    return AiWebInfo(
      titleCn: titleCn,
      titleJp: titleJp,
      mediaType: mediaType,
      seasonNo: _numOrZero(j['season_no']),
      movieNo: _numOrZero(j['movie_no']),
      year: _numOrZero(j['year']),
      searchQueries: queries,
      confidence: _clamp01(j['confidence']),
      reason: jtruthy(j['reason']) ? jsString(j['reason']) : '',
      evidenceUrls: evidence,
    );
  }

  /// 当前用量与缓存统计。对应 ai.js `stats`。
  Map<String, dynamic> stats() {
    final chat = _usageNum('chatCalls');
    final search = _usageNum('searchCalls');
    final fetch = _usageNum('fetchCalls');
    final cost = _usageNum('estimatedCostCny').toDouble();
    final costSafe = cost.isFinite ? cost : 0.0;
    return {
      'enabled': cfg.enabled,
      'model': cfg.model,
      'baseUrl': cfg.baseUrl,
      'calls': jsNumber(chat.toDouble() + search.toDouble() + fetch.toDouble()),
      'chatCalls': chat,
      'searchCalls': search,
      'fetchCalls': fetch,
      'webSearchCalls': _usageNum('webSearchCalls'),
      'webFetchCalls': _usageNum('webFetchCalls'),
      'builtinWebSearch': supportsBuiltinWebSearch,
      'promptTokens': _usageNum('promptTokens'),
      'completionTokens': _usageNum('completionTokens'),
      'estimatedCostCny': jsNumber((costSafe * 10000).roundToDouble() / 10000),
      'cache': {
        'classify': (_cache['classify'] as Map).length,
        'titles': (_cache['titles'] as Map).length,
        'search': (_cache['search'] as Map).length,
        'fetch': (_cache['fetch'] as Map).length,
      },
      'lastError': _usage['lastError'],
    };
  }
}
