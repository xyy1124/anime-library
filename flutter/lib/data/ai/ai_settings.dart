import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../json_store.dart';
import '../progress/progress.dart' show jsToNumber;
import '../text/js.dart';

class AiSettingsException implements Exception {
  AiSettingsException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// AI 配置（`load()` 的结果，对应 ai-settings.js 的 CFG 对象）。
class AiConfig {
  AiConfig({
    required this.apiKey,
    required this.baseUrl,
    required this.model,
    required this.enabled,
    required this.thinking,
    required this.maxChatCalls,
    required this.maxSearchCalls,
    required this.timeoutMs,
    required this.cacheTtlMs,
  });

  final String apiKey;
  final String baseUrl;
  final String model;
  final bool enabled;
  final bool thinking;
  final double maxChatCalls;
  final double maxSearchCalls;
  final double timeoutMs;
  final int cacheTtlMs;
}

/// AI 配置读写（`data/ai-config.json`，界面保存优先，环境变量兜底）。
///
/// 对应 ai-settings.js：密钥只回显是否已配置；显式保存空字符串/clearKey 后
/// 不再回退环境变量；写入使用 `.tmp-<pid>` + rename。
class AiSettingsService {
  AiSettingsService({
    required String dataDir,
    Map<String, String>? environment,
    String? configFile,
  }) : dataDir = dataDir,
       environment = environment ?? Platform.environment,
       configFile = configFile ?? p.join(dataDir, 'ai-config.json');

  final String dataDir;
  final Map<String, String> environment;
  final String configFile;

  Map<String, dynamic> read() {
    final v = readJsonFile(configFile, null);
    return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  }

  AiConfig load() {
    final raw = read();
    final hasKey = raw.containsKey('apiKey');
    final apiKeyRaw = hasKey
        ? raw['apiKey']
        : (environment['DEEPSEEK_API_KEY'] ?? '');
    final apiKey = apiKeyRaw == null ? '' : jsString(apiKeyRaw);
    final envBase = environment['DEEPSEEK_BASE_URL'] ?? '';
    final baseUrlRaw = jtruthy(raw['baseUrl'])
        ? raw['baseUrl']
        : (envBase.isNotEmpty ? envBase : 'https://api.deepseek.com');
    final baseUrl = jsString(baseUrlRaw).replaceFirst(RegExp(r'/+$'), '');
    final envModel = environment['AI_MODEL'] ?? '';
    final modelRaw = jtruthy(raw['model'])
        ? raw['model']
        : (envModel.isNotEmpty ? envModel : 'deepseek-flash');
    final model = jsString(modelRaw);
    final enabled =
        raw['enabled'] != false &&
        environment['AI_ENABLED'] != '0' &&
        apiKey.isNotEmpty;
    final thinking = !raw.containsKey('thinking')
        ? environment['AI_THINKING'] == '1'
        : jtruthy(raw['thinking']);
    final maxChatCalls = jsToNumber(
      jtruthy(raw['maxCalls'])
          ? raw['maxCalls']
          : (jtruthy(environment['AI_MAX_CALLS'])
                ? environment['AI_MAX_CALLS']
                : 80),
    );
    final maxSearchCalls = jsToNumber(
      jtruthy(raw['maxSearch'])
          ? raw['maxSearch']
          : (jtruthy(environment['AI_MAX_SEARCH'])
                ? environment['AI_MAX_SEARCH']
                : 20),
    );
    final timeoutMs = jsToNumber(
      jtruthy(environment['AI_TIMEOUT_MS']) ? environment['AI_TIMEOUT_MS'] : 45000,
    );
    return AiConfig(
      apiKey: apiKey,
      baseUrl: baseUrl,
      model: model,
      enabled: enabled,
      thinking: thinking,
      maxChatCalls: maxChatCalls,
      maxSearchCalls: maxSearchCalls,
      timeoutMs: timeoutMs,
      cacheTtlMs: 7 * 24 * 3600 * 1000,
    );
  }

  Map<String, dynamic> view() {
    final raw = read();
    final cfg = load();
    return {
      'enabled': cfg.enabled,
      'requestedEnabled': raw['enabled'] != false,
      'keyConfigured': cfg.apiKey.isNotEmpty,
      'keySource': cfg.apiKey.isEmpty
          ? 'none'
          : (raw.containsKey('apiKey') ? 'file' : 'environment'),
      'disabledByEnvironment': environment['AI_ENABLED'] == '0',
      'model': cfg.model,
      'baseUrl': cfg.baseUrl,
    };
  }

  /// 保存配置并返回 [view]。校验失败抛 [AiSettingsException]。
  /// 对应 ai-settings.js `save`。
  Map<String, dynamic> save(Map<String, dynamic>? input) {
    final body = input ?? const <String, dynamic>{};
    final next = <String, dynamic>{...read()};
    final enabledInput = body['enabled'];
    if (enabledInput is bool) next['enabled'] = enabledInput;
    final modelInput = body['model'];
    if (modelInput is String) {
      final model = modelInput.trim();
      if (model.isEmpty ||
          model.length > 120 ||
          RegExp(r'[\r\n\u0000]').hasMatch(model)) {
        throw AiSettingsException('请填写有效的模型名称');
      }
      next['model'] = model;
    }
    final baseInput = body['baseUrl'];
    if (baseInput is String) {
      final trimmed = baseInput.trim();
      final uri = Uri.tryParse(trimmed);
      if (uri == null || !uri.hasScheme) {
        throw AiSettingsException('请填写有效的 AI 服务地址');
      }
      final scheme = uri.scheme.toLowerCase();
      if ((scheme != 'http' && scheme != 'https') ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment) {
        throw AiSettingsException('AI 服务地址应为 HTTP(S) 地址，不包含密钥或查询参数');
      }
      if (uri.host.isEmpty) {
        throw AiSettingsException('请填写有效的 AI 服务地址');
      }
      next['baseUrl'] = trimmed.replaceFirst(RegExp(r'/+$'), '');
    }
    if (jtruthy(body['clearKey'])) {
      next['apiKey'] = '';
    } else if (body['apiKey'] is String &&
        (body['apiKey'] as String).trim().isNotEmpty) {
      final key = (body['apiKey'] as String).trim();
      if (RegExp(r'[\r\n\u0000]').hasMatch(key)) {
        throw AiSettingsException('AI 密钥不能包含换行');
      }
      next['apiKey'] = key;
    }
    Directory(dataDir).createSync(recursive: true);
    final temp = '$configFile.tmp-$pid';
    File(temp).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(next));
    File(temp).renameSync(configFile);
    return view();
  }
}
