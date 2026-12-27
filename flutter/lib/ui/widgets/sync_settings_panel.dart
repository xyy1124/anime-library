import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform.dart';
import '../../core/sync_config.dart';
import '../../state/media_source_provider.dart';
import '../../state/sync_providers.dart';
import '../../state/toast_provider.dart';
import '../../theme/archive_theme.dart';
import 'archive_chip.dart';
import 'archive_controls.dart';

/// 设置页「多端同步（S3）」面板。
class SyncSettingsPanel extends ConsumerStatefulWidget {
  const SyncSettingsPanel({super.key});

  @override
  ConsumerState<SyncSettingsPanel> createState() => _SyncSettingsPanelState();
}

class _SyncSettingsPanelState extends ConsumerState<SyncSettingsPanel> {
  final _endpoint = TextEditingController();
  final _region = TextEditingController();
  final _bucket = TextEditingController();
  final _prefix = TextEditingController();
  final _accessKey = TextEditingController();
  final _secretKey = TextEditingController();
  final _timeout = TextEditingController();
  final _concurrency = TextEditingController();
  final _proxy = TextEditingController();
  bool _enabled = true;
  bool _autoSync = true;
  bool _tlsVerifySkip = true;
  String _addressing = 'virtual';
  bool _showSecret = false;
  bool _testing = false;
  String _message = '';
  bool _messageError = false;

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  @override
  void dispose() {
    _endpoint.dispose();
    _region.dispose();
    _bucket.dispose();
    _prefix.dispose();
    _accessKey.dispose();
    _secretKey.dispose();
    _timeout.dispose();
    _concurrency.dispose();
    _proxy.dispose();
    super.dispose();
  }

  void _loadConfig() {
    final cfg = ref.read(syncConfigStoreProvider).load();
    _endpoint.text = cfg.endpoint;
    _region.text = cfg.region;
    _bucket.text = cfg.bucket;
    _prefix.text = cfg.prefix;
    _accessKey.text = cfg.accessKey;
    _secretKey.text = cfg.secretKey;
    _timeout.text = '${cfg.timeoutSec}';
    _concurrency.text = '${cfg.concurrency}';
    _proxy.text = cfg.proxy;
    _enabled = cfg.enabled;
    _autoSync = cfg.autoSync;
    _tlsVerifySkip = cfg.tlsVerifySkip;
    _addressing = cfg.addressing;
    _showSecret = false;
  }

  SyncConfig _draft() => SyncConfig.fromJson({
    'enabled': _enabled,
    'autoSync': _autoSync,
    'endpoint': _endpoint.text,
    'region': _region.text,
    'bucket': _bucket.text,
    'prefix': _prefix.text,
    'accessKey': _accessKey.text,
    'secretKey': _secretKey.text,
    'addressing': _addressing,
    'tlsVerifySkip': _tlsVerifySkip,
    'timeoutSec': _timeout.text,
    'concurrency': _concurrency.text,
    'proxy': _proxy.text,
  });

  Future<void> _testConnection() async {
    if (_testing) return;
    setState(() {
      _testing = true;
      _message = '正在连接存储桶…';
      _messageError = false;
    });
    final error = await ref
        .read(syncControllerProvider.notifier)
        .testConnection(_draft());
    if (!mounted) return;
    setState(() {
      _testing = false;
      _message = error == null ? '连接成功：存储桶与密钥可用' : '连接失败：$error';
      _messageError = error != null;
    });
  }

  void _save({bool syncNow = false}) {
    final draft = _draft();
    ref.read(syncConfigStoreProvider).saveSync(draft);
    ref.read(syncControllerProvider.notifier).restartAuto();
    ref.read(toastProvider.notifier).show('S3 同步配置已保存');
    if (syncNow) {
      unawaited(ref.read(syncControllerProvider.notifier).syncNow());
    } else {
      setState(() {
        _message = draft.isConfigured ? '已保存，自动同步按配置生效' : '已保存（尚未填写完整）';
        _messageError = false;
      });
    }
  }

  static String _fmtTime(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final mobile = ref.watch(mobileUiProvider);
    final status = ref.watch(syncControllerProvider);
    final roleLabel = isMobilePlatform ? '手机端' : '电脑端';
    final configured = _draft().isConfigured;
    final statusText = status.syncing
        ? '正在同步…'
        : (status.error != null && status.error!.isNotEmpty
              ? '上次同步失败：${status.error}'
              : (status.lastSyncAt != null
                    ? '上次同步 ${_fmtTime(status.lastSyncAt!)} · ${status.lastResult?.summary ?? ''}'
                    : (configured ? '尚未同步' : '未配置')));

    Widget field(
      String label,
      TextEditingController controller, {
      bool obscure = false,
      bool numeric = false,
      String? hint,
      Widget? suffix,
    }) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: texts.labelLarge),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          obscureText: obscure,
          keyboardType: numeric ? TextInputType.number : null,
          decoration: InputDecoration(hintText: hint, suffixIcon: suffix),
          style: const TextStyle(fontSize: 13.5),
        ),
      ],
    );

    final fields = <Widget>[
      field(
        'Endpoint',
        _endpoint,
        hint: 'http://oss-cn-shanghai.aliyuncs.com/',
      ),
      field('Region', _region, hint: 'cn-shanghai'),
      field('Bucket', _bucket, hint: '存储桶名称'),
      field(
        '对象前缀',
        _prefix,
        hint: 'anime-library',
        suffix: Tooltip(
          message: '所有同步文件都会放在该前缀下，不会影响存储桶里的其它资料',
          child: Icon(Symbols.info_rounded, size: 17, color: archive.textFaint),
        ),
      ),
      field('Access Key', _accessKey, hint: 'AccessKey ID'),
      field(
        'Secret Key',
        _secretKey,
        obscure: !_showSecret,
        hint: 'AccessKey Secret',
        suffix: IconButton(
          tooltip: _showSecret ? '隐藏密钥' : '显示密钥',
          icon: Icon(
            _showSecret
                ? Symbols.visibility_off_rounded
                : Symbols.visibility_rounded,
            size: 18,
          ),
          onPressed: () => setState(() => _showSecret = !_showSecret),
        ),
      ),
      field('超时（秒）', _timeout, numeric: true, hint: '60'),
      field('并发数', _concurrency, numeric: true, hint: '8'),
      field('HTTP 代理（可留空）', _proxy, hint: 'http://127.0.0.1:7890'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ArchiveCard(
          padding: EdgeInsets.all(mobile ? 16 : 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Symbols.cloud_sync_rounded,
                    size: 20,
                    color: archive.accent,
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text('多端同步（S3）', style: texts.titleLarge)),
                  ArchivePill(
                    '$roleLabel · ${configured ? '已配置' : '未配置'}',
                    color: configured ? archive.ok : archive.warn,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                isMobilePlatform
                    ? '手机端会从 S3 拉取电脑端上传的文库、元数据与封面，并把本机观看进度与时长合并回传。所有数据只保存在 anime-library 前缀下。'
                    : '电脑端会把文库、元数据与封面上传到 S3，并拉取远端进度与手机端合并；手机端只需填写同一套配置即可。',
                style: texts.bodySmall?.copyWith(height: 1.55),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('寻址方式', style: texts.labelLarge),
                  ArchiveChip(
                    label: 'Virtual-hosted-style',
                    selected: _addressing == 'virtual',
                    onTap: () => setState(() => _addressing = 'virtual'),
                  ),
                  ArchiveChip(
                    label: 'Path-style',
                    selected: _addressing == 'path',
                    onTap: () => setState(() => _addressing = 'path'),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              LayoutBuilder(
                builder: (context, constraints) {
                  final twoCols = constraints.maxWidth >= 640;
                  if (!twoCols) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < fields.length; i++) ...[
                          if (i > 0) const SizedBox(height: 12),
                          fields[i],
                        ],
                      ],
                    );
                  }
                  final width = (constraints.maxWidth - 14) / 2;
                  return Wrap(
                    spacing: 14,
                    runSpacing: 12,
                    children: [
                      for (final f in fields) SizedBox(width: width, child: f),
                    ],
                  );
                },
              ),
              const SizedBox(height: 14),
              _SyncToggleRow(
                title: '启用 S3 同步',
                desc: '关闭后不自动同步，也不允许手动同步。',
                value: _enabled,
                onChanged: (v) => setState(() => _enabled = v),
              ),
              const SizedBox(height: 8),
              _SyncToggleRow(
                title: '自动同步',
                desc: '启动后同步一次；之后每 90 秒以及观看进度变化后自动合并。',
                value: _autoSync,
                onChanged: (v) => setState(() => _autoSync = v),
              ),
              const SizedBox(height: 8),
              _SyncToggleRow(
                title: '跳过 TLS 证书校验',
                desc: '仅在使用自签名 HTTPS 端点时需要；HTTP 端点不受影响。',
                value: _tlsVerifySkip,
                onChanged: (v) => setState(() => _tlsVerifySkip = v),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ArchiveButton(
                    label: _testing ? '测试中…' : '测试连接',
                    icon: Symbols.wifi_tethering_rounded,
                    dense: true,
                    onPressed: _testing ? null : _testConnection,
                  ),
                  ArchiveButton(
                    label: '保存配置',
                    icon: Symbols.save_rounded,
                    dense: true,
                    onPressed: () => _save(),
                  ),
                  ArchiveButton(
                    label: status.syncing ? '同步中…' : '立即同步',
                    icon: Symbols.sync_rounded,
                    dense: true,
                    variant: ArchiveButtonVariant.primary,
                    onPressed: status.syncing
                        ? null
                        : () => _save(syncNow: true),
                  ),
                ],
              ),
              if (_message.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  _message,
                  style: texts.bodySmall?.copyWith(
                    color: _messageError ? archive.danger : archive.ok,
                    height: 1.4,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  if (status.syncing)
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: archive.accent,
                      ),
                    ),
                  if (status.syncing) const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      statusText,
                      style: texts.bodySmall?.copyWith(
                        color: status.error != null && status.error!.isNotEmpty
                            ? archive.warn
                            : archive.textDim,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SyncToggleRow extends StatelessWidget {
  const _SyncToggleRow({
    required this.title,
    required this.desc,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String desc;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final texts = context.texts;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: texts.titleSmall),
              const SizedBox(height: 2),
              Text(desc, style: texts.bodySmall?.copyWith(height: 1.45)),
            ],
          ),
        ),
        const SizedBox(width: 12),
        ArchiveSwitch(value: value, onChanged: onChanged),
      ],
    );
  }
}
