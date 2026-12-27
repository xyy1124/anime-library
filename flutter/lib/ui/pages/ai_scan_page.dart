import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/backend_providers.dart';
import '../../state/toast_provider.dart';
import '../../theme/archive_theme.dart';
import '../widgets/archive_chip.dart';
import '../widgets/archive_controls.dart';

class AiScanPage extends ConsumerStatefulWidget {
  const AiScanPage({super.key});

  @override
  ConsumerState<AiScanPage> createState() => _AiScanPageState();
}

class _AiScanPageState extends ConsumerState<AiScanPage> {
  Map<String, dynamic>? _status;
  String? _statusError;
  bool _loading = true;
  Timer? _poll;
  bool _starting = false;

  bool _doClassify = true;
  bool _doResolve = true;

  final TextEditingController _apiKey = TextEditingController();
  final TextEditingController _baseUrl = TextEditingController();
  final TextEditingController _model = TextEditingController();
  bool _enabled = false;
  bool _clearKey = false;
  bool _configFilled = false;
  bool _savingConfig = false;
  String _configMessage = '';
  bool _configError = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh(fillConfig: true);
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _apiKey.dispose();
    _baseUrl.dispose();
    _model.dispose();
    super.dispose();
  }

  void _fillConfig(Map<String, dynamic> data) {
    _apiKey.text = '';
    _clearKey = false;
    _enabled = data['requestedEnabled'] != false;
    _baseUrl.text = '${data['baseUrl'] ?? ''}';
    _model.text = '${data['model'] ?? ''}';
    _configFilled = true;
  }

  void _refresh({bool fillConfig = false}) {
    Map<String, dynamic> data;
    try {
      data = ref.read(backendProvider).aiStatus();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _statusError = '$e';
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      _status = data;
      _loading = false;
      _statusError = null;
      if (fillConfig || !_configFilled) _fillConfig(data);
    });
    _syncPoll(data);
  }

  void _syncPoll(Map<String, dynamic> data) {
    if (data['running'] == true) {
      _poll ??= Timer.periodic(const Duration(milliseconds: 1500), (_) {
        if (!mounted) return;
        _refresh();
      });
    } else {
      _poll?.cancel();
      _poll = null;
    }
  }

  Future<void> _start() async {
    final actions = <String>[
      if (_doClassify) 'classify',
      if (_doResolve) 'resolve',
    ];
    if (actions.isEmpty) {
      ref.read(toastProvider.notifier).show('请至少选择一个 AI 扫描项目');
      return;
    }
    setState(() => _starting = true);
    try {
      final r = ref.read(backendProvider).requestAiScan({'actions': actions});
      if (!r.ok) {
        if (mounted) {
          setState(() => _starting = false);
          ref.read(toastProvider.notifier).show(
            '${r.body['error'] ?? '启动失败'}',
          );
        }
        return;
      }
      if (!mounted) return;
      setState(() => _starting = false);
      ref.read(toastProvider.notifier).show('AI 扫描已开始，可以关闭页面继续浏览');
      _refresh();
    } catch (e) {
      if (!mounted) return;
      setState(() => _starting = false);
      ref.read(toastProvider.notifier).show('启动失败：$e');
    }
  }

  Future<void> _saveConfig() async {
    if (_savingConfig) return;
    setState(() {
      _savingConfig = true;
      _configMessage = '正在保存…';
      _configError = false;
    });
    try {
      final r = ref.read(backendProvider).saveAiSettings({
        'enabled': _enabled,
        'apiKey': _apiKey.text,
        'clearKey': _clearKey,
        'baseUrl': _baseUrl.text,
        'model': _model.text,
      });
      if (!mounted) return;
      if (!r.ok) {
        setState(() {
          _savingConfig = false;
          _configMessage = '${r.body['error'] ?? '保存失败'}';
          _configError = true;
        });
        return;
      }
      final settings = r.body['settings'];
      setState(() {
        _savingConfig = false;
        if (settings is Map) {
          _fillConfig(Map<String, dynamic>.from(settings));
        }
        _configMessage = '已保存，立即生效';
        _configError = false;
      });
      ref.read(toastProvider.notifier).show('AI 配置已保存');
      _refresh();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _savingConfig = false;
        _configMessage = '保存失败：$e';
        _configError = true;
      });
    }
  }

  static String _aiSummary(Map task) {
    final parts = <String>[];
    final result = task['result'];
    if (result is Map) {
      final classify = result['classify'];
      if (classify is Map && classify.isNotEmpty) {
        parts.add(
          '分类检查 ${classify['checked'] ?? 0} 个，修正 ${classify['changed'] ?? 0} 个',
        );
      }
      final resolve = result['resolve'];
      if (resolve is Map && resolve.isNotEmpty) {
        parts.add(
          '分析 ${resolve['analyzed'] ?? 0} 部，匹配 ${resolve['matched'] ?? 0} 部',
        );
      }
    }
    return parts.isEmpty ? '没有需要处理的条目' : parts.join('；');
  }

  static const Map<String, String> _phaseText = {
    'starting': '准备 AI 扫描…',
    'classify': '正在辨别歧义文件…',
    'resolve': '正在分析未匹配番剧并查询 Bangumi…',
  };

  String _taskMessage(Map<String, dynamic> data) {
    final taskRaw = data['task'];
    final task = taskRaw is Map ? taskRaw : const <String, dynamic>{};
    final running = data['running'] == true;
    final busy = data['busy'] == true;
    final enabled = data['enabled'] == true;
    if (running) {
      if (task['running'] == true) {
        final phase = '${task['phase'] ?? ''}';
        return _phaseText[phase] ?? 'AI 正在处理…';
      }
      return '后台 AI 辅助任务正在处理…';
    }
    if (task['error'] != null && '${task['error']}'.isNotEmpty) {
      return '扫描失败：${task['error']}';
    }
    if (task['finishedAt'] != null) {
      final warning = task['warning'];
      final tail = (warning != null && '$warning'.isNotEmpty)
          ? '。部分请求未成功：$warning'
          : '。';
      return '扫描完成：${_aiSummary(task)}$tail';
    }
    if (!enabled) {
      return '现有规则扫描仍可使用。配置并启用 AI 后，可在这里运行辅助扫描。';
    }
    if (busy) {
      return '目录扫描或资料更新进行中，完成后即可运行 AI 扫描。';
    }
    return '准备就绪，可选择项目后开始扫描。';
  }

  String _startHint(Map<String, dynamic> data) {
    if (data['disabledByEnvironment'] == true) {
      return '环境变量 AI_ENABLED=0 正在禁用 AI。';
    }
    if (data['keyConfigured'] != true) return '先在下方 AI 配置中填写密钥。';
    if (data['enabled'] != true) return '先在 AI 配置中勾选启用。';
    if (data['busy'] == true) return '当前任务结束后可再次扫描。';
    return '使用你配置的 AI 服务，结果会缓存。';
  }

  String _keyStatusText(Map<String, dynamic> data) {
    if (data['keyConfigured'] != true) return '尚未配置密钥';
    return data['keySource'] == 'environment' ? '使用本机环境变量中的密钥' : '密钥已保存';
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final status = _status;
    final data = status ?? const <String, dynamic>{};
    final running = data['running'] == true;
    final enabled = data['enabled'] == true;
    final stateLabel = running ? '运行中' : (enabled ? '已启用' : '未启用');

    final narrowPage = MediaQuery.sizeOf(context).width < 700;
    return SingleChildScrollView(
      padding: narrowPage
          ? const EdgeInsets.fromLTRB(14, 16, 14, 36)
          : const EdgeInsets.fromLTRB(36, 24, 36, 48),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1120),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ArchivePageHeader(
                eyebrow: 'Assistant',
                title: 'AI 扫描',
                subtitle: '用 AI 补全未匹配的条目、校正剧集分类与标题规范化',
                trailing: ArchivePill(
                  stateLabel,
                  color: running
                      ? archive.accent
                      : (enabled ? archive.ok : ArchiveColors.textDim),
                ),
              ),
              const SizedBox(height: 22),
              if (_loading && status == null)
                _Panel(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 30),
                    child: Center(
                      child: Text('正在读取 AI 状态…', style: texts.bodyMedium),
                    ),
                  ),
                )
              else if (status == null)
                _Panel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '读取 AI 状态失败：${_statusError ?? '未知错误'}',
                        style: texts.bodyMedium?.copyWith(color: archive.danger),
                      ),
                      const SizedBox(height: 12),
                      ArchiveButton(
                        label: '重试',
                        icon: Symbols.refresh_rounded,
                        dense: true,
                        onPressed: () => _refresh(fillConfig: true),
                      ),
                    ],
                  ),
                )
              else ...[
                _buildStatusPanel(context, data),
                const SizedBox(height: 16),
                _buildActionsPanel(context, data),
                const SizedBox(height: 16),
                _buildConfigPanel(context, data),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatusPanel(BuildContext context, Map<String, dynamic> data) {
    final archive = context.archive;
    final texts = context.texts;
    final running = data['running'] == true;
    final enabled = data['enabled'] == true;
    final cache = data['cache'] is Map ? data['cache'] as Map : const {};
    final lastError = data['lastError'];
    final message = _taskMessage(data);
    final messageColor = running
        ? archive.accent
        : (data['task'] is Map && (data['task'] as Map)['error'] != null
              ? archive.danger
              : archive.textDim);
    List<Widget> buildTiles({required bool expand}) => [
      _StatTile(
        label: '状态',
        value: running ? '运行中' : (enabled ? '已启用' : '未启用'),
        accent: running ? archive.accent : (enabled ? archive.ok : null),
        icon: Symbols.auto_awesome_rounded,
        expand: expand,
      ),
      _StatTile(
        label: '模型',
        value: '${data['model'] ?? '—'}',
        icon: Symbols.memory_rounded,
        expand: expand,
      ),
      _StatTile(
        label: '缓存',
        value:
            '已缓存 ${cache['classify'] ?? 0} 个分类、${cache['titles'] ?? 0} 个片名分析',
        icon: Symbols.cached_rounded,
        expand: expand,
      ),
      _StatTile(
        label: '今日用量',
        value:
            '今日请求 ${data['calls'] ?? 0} 次${(data['webSearchCalls'] is num && (data['webSearchCalls'] as num) > 0) ? '（含免费联网搜索 ${data['webSearchCalls']} 次）' : ''} · 输入 ${data['promptTokens'] ?? 0} / 输出 ${data['completionTokens'] ?? 0} tokens',
        icon: Symbols.bolt_rounded,
        expand: expand,
      ),
    ];
    final refreshButton = ArchiveIconButton(
      icon: Symbols.refresh_rounded,
      tooltip: '刷新 AI 状态',
      onPressed: () => _refresh(),
    );
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final narrow =
                  MediaQuery.sizeOf(context).width < 700 ||
                  constraints.maxWidth < 620;
              if (narrow) {
                final tiles = buildTiles(expand: true);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text('当前状态', style: texts.titleSmall),
                        ),
                        refreshButton,
                      ],
                    ),
                    const SizedBox(height: 6),
                    for (var i = 0; i < tiles.length; i++) ...[
                      tiles[i],
                      if (i != tiles.length - 1) const SizedBox(height: 10),
                    ],
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: buildTiles(expand: false),
                    ),
                  ),
                  const SizedBox(width: 12),
                  refreshButton,
                ],
              );
            },
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.03),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: archive.line),
            ),
            child: Row(
              children: [
                Icon(
                  running
                      ? Symbols.hourglass_top_rounded
                      : Symbols.info_rounded,
                  size: 16,
                  color: messageColor,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    message,
                    style: texts.bodyMedium?.copyWith(color: messageColor),
                  ),
                ),
              ],
            ),
          ),
          if (lastError != null && '$lastError'.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              '最近一次 AI 请求错误：$lastError',
              style: texts.bodySmall?.copyWith(color: archive.warn),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildActionsPanel(BuildContext context, Map<String, dynamic> data) {
    final archive = context.archive;
    final texts = context.texts;
    final enabled = data['enabled'] == true;
    final busy = data['busy'] == true;
    final running = data['running'] == true;
    final canStart = enabled && !busy && !_starting;
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PanelTitle(
            icon: Symbols.rocket_launch_rounded,
            title: '手动扫描',
            subtitle: '选择要执行的项目，后台运行，不会阻塞浏览。',
          ),
          const SizedBox(height: 18),
          _CheckOption(
            title: '修正歧义分类',
            desc: '让 AI 检查文件名无法判断是正片、特典还是 OP/ED 的剧集（最多 120 个文件）。',
            value: _doClassify,
            onTap: () => setState(() => _doClassify = !_doClassify),
          ),
          const SizedBox(height: 12),
          _CheckOption(
            title: '补全未匹配番剧',
            desc: '让 AI 分析尚未匹配 Bangumi 的番剧，并辅助查询 Bangumi（最多 6 部）。',
            value: _doResolve,
            onTap: () => setState(() => _doResolve = !_doResolve),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              ArchiveButton(
                label: running ? 'AI 扫描中…' : (_starting ? '正在启动…' : '开始 AI 扫描'),
                icon: Symbols.auto_awesome_rounded,
                variant: ArchiveButtonVariant.primary,
                onPressed: canStart ? _start : null,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  _startHint(data),
                  style: texts.bodySmall?.copyWith(height: 1.5),
                ),
              ),
            ],
          ),
          if (busy && !running) ...[
            const SizedBox(height: 8),
            Text(
              '目录扫描或资料更新进行中，开始扫描暂不可用。',
              style: texts.bodySmall?.copyWith(color: archive.warn),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildConfigPanel(BuildContext context, Map<String, dynamic> data) {
    final archive = context.archive;
    final texts = context.texts;
    final busy = data['busy'] == true;
    final disabledByEnv = data['disabledByEnvironment'] == true;
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PanelTitle(
            icon: Symbols.tune_rounded,
            title: 'AI 配置',
            subtitle: '密钥只保存在本机 data/ai-config.json；留空会保留已保存的值。',
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('启用 AI 辅助', style: texts.titleSmall),
                    const SizedBox(height: 3),
                    Text(
                      disabledByEnv
                          ? '环境变量 AI_ENABLED=0 正在禁用 AI，即使勾选也不会启用。'
                          : '启用后自动背景任务与手动扫描才会调用 AI。',
                      style: texts.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 20),
              ArchiveSwitch(
                value: _enabled && !disabledByEnv,
                onChanged: disabledByEnv || busy
                    ? null
                    : (v) => setState(() => _enabled = v),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text('API 密钥', style: texts.labelLarge),
          const SizedBox(height: 6),
          TextField(
            controller: _apiKey,
            obscureText: true,
            enabled: !_clearKey && !busy,
            decoration: InputDecoration(
              hintText: data['keyConfigured'] == true
                  ? '密钥已配置，留空不修改'
                  : '填写你的 AI 服务 API 密钥',
            ),
            style: const TextStyle(fontSize: 13.5),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  _keyStatusText(data),
                  style: texts.bodySmall?.copyWith(
                    color: data['keyConfigured'] == true
                        ? archive.ok
                        : archive.textFaint,
                  ),
                ),
              ),
              _MiniCheck(
                label: '移除已保存密钥',
                value: _clearKey,
                onTap: busy
                    ? null
                    : () => setState(() {
                        _clearKey = !_clearKey;
                        if (_clearKey) _apiKey.clear();
                      }),
              ),
            ],
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              final baseUrlField = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('服务地址', style: texts.labelLarge),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _baseUrl,
                    enabled: !busy,
                    decoration: const InputDecoration(
                      hintText: 'https://api.deepseek.com',
                    ),
                    style: const TextStyle(fontSize: 13.5),
                  ),
                ],
              );
              final modelField = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('模型', style: texts.labelLarge),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _model,
                    enabled: !busy,
                    decoration: const InputDecoration(hintText: 'deepseek-flash'),
                    style: const TextStyle(fontSize: 13.5),
                  ),
                ],
              );
              if (MediaQuery.sizeOf(context).width < 700 ||
                  constraints.maxWidth < 520) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    baseUrlField,
                    const SizedBox(height: 12),
                    modelField,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 3, child: baseUrlField),
                  const SizedBox(width: 12),
                  Expanded(flex: 2, child: modelField),
                ],
              );
            },
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              ArchiveButton(
                label: _savingConfig ? '正在保存…' : '保存 AI 配置',
                icon: Symbols.save_rounded,
                onPressed: (_savingConfig || busy) ? null : _saveConfig,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  _configMessage,
                  style: texts.bodySmall?.copyWith(
                    color: _configError ? archive.danger : archive.ok,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 局部组件
// ---------------------------------------------------------------------------

class _Panel extends StatelessWidget {
  const _Panel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 700;
    return ArchiveCard(
      padding: narrow
          ? const EdgeInsets.fromLTRB(16, 16, 16, 18)
          : const EdgeInsets.fromLTRB(22, 20, 22, 22),
      child: child,
    );
  }
}

class _PanelTitle extends StatelessWidget {
  const _PanelTitle({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    return Row(
      children: [
        Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: archive.tint(0.12),
            border: Border.all(color: archive.tint(0.25)),
          ),
          child: Icon(icon, size: 18, color: archive.accent),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: texts.titleLarge),
              const SizedBox(height: 2),
              Text(subtitle, style: texts.bodySmall),
            ],
          ),
        ),
      ],
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.label,
    required this.value,
    required this.icon,
    this.accent,
    this.expand = false,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color? accent;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final color = accent ?? archive.text;
    return Container(
      width: expand ? double.infinity : null,
      constraints: expand ? null : const BoxConstraints(minWidth: 210),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: archive.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 18, color: accent ?? archive.textDim),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: texts.bodySmall?.copyWith(
                    color: archive.textFaint,
                    fontSize: 11.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  softWrap: true,
                  style: texts.titleSmall?.copyWith(color: color, height: 1.35),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CheckOption extends StatelessWidget {
  const _CheckOption({
    required this.title,
    required this.desc,
    required this.value,
    required this.onTap,
  });

  final String title;
  final String desc;
  final bool value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: ArchiveCheck(value: value, onTap: onTap),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: texts.titleSmall?.copyWith(color: archive.text)),
                  const SizedBox(height: 3),
                  Text(desc, style: texts.bodySmall?.copyWith(height: 1.5)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniCheck extends StatelessWidget {
  const _MiniCheck({required this.label, required this.value, required this.onTap});

  final String label;
  final bool value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ArchiveCheck(value: value, onTap: onTap, size: 16),
                const SizedBox(width: 8),
                Text(label, style: context.texts.bodySmall),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
