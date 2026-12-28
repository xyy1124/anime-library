import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/sync_config.dart';
import '../../core/webdav_connections.dart';
import '../../services/media/webdav_client.dart';
import '../../state/media_source_provider.dart';
import '../../state/toast_provider.dart';
import '../../theme/archive_theme.dart';
import 'archive_controls.dart';

/// 设置页「WebDAV 媒体源」面板：保存多条连接（如家里局域网 / 外出网络），
/// 点一下即可切换当前连接；「编辑连接」表单把主机/IP、端口、路径、协议、
/// 匿名访问与 HTTPS 分开填写，换网时只改主机或切换连接即可。
class WebDavSettingsPanel extends ConsumerStatefulWidget {
  const WebDavSettingsPanel({super.key});

  @override
  ConsumerState<WebDavSettingsPanel> createState() =>
      _WebDavSettingsPanelState();
}

class _WebDavSettingsPanelState extends ConsumerState<WebDavSettingsPanel> {
  bool _testingActive = false;
  String _message = '';
  bool _messageError = false;

  Future<void> _openEditor(WebDavConnection? existing) async {
    final mobile =
        ref.read(mobileUiProvider) || MediaQuery.sizeOf(context).width < 700;
    final _EditorResult? result;
    if (mobile) {
      result = await showModalBottomSheet<_EditorResult>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        barrierColor: Colors.black.withValues(alpha: 0.64),
        builder: (_) => _ConnectionEditorSheet(initial: existing),
      );
    } else {
      result = await showDialog<_EditorResult>(
        context: context,
        builder: (_) => Dialog(
          insetPadding: const EdgeInsets.all(24),
          backgroundColor: Colors.transparent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 470),
            child: _ConnectionEditorSheet(initial: existing, asDialog: true),
          ),
        ),
      );
    }
    if (!mounted || result == null) return;
    final notifier = ref.read(webDavConnectionsProvider.notifier);
    if (result.deleted) {
      if (existing == null) return;
      final wasActive =
          ref.read(webDavConnectionsProvider).activeId == existing.id;
      notifier.remove(existing.id);
      final next = ref.read(webDavConnectionsProvider).active;
      setState(() {
        _message = wasActive && next != null
            ? '已删除「${existing.name}」，当前切换到「${next.name}」'
            : '已删除连接「${existing.name}」';
        _messageError = false;
      });
      return;
    }
    final conn = result.connection!;
    final before = ref.read(webDavConnectionsProvider);
    final isNew = !before.connections.any((c) => c.id == conn.id);
    final wasActive = before.activeId == conn.id;
    notifier.upsert(conn, makeActive: isNew || wasActive);
    ref.read(toastProvider.notifier).show('已保存连接「${conn.name}」');
    setState(() {
      _message = isNew || wasActive
          ? '已保存并切换到「${conn.name}」：${conn.baseUrl}'
          : '已保存连接「${conn.name}」，点一下列表即可切换使用';
      _messageError = false;
    });
  }

  void _tapConnection(WebDavConnection conn) {
    if (ref.read(webDavConnectionsProvider).activeId == conn.id) {
      _openEditor(conn);
      return;
    }
    ref.read(webDavConnectionsProvider.notifier).setActive(conn.id);
    ref.read(toastProvider.notifier).show('已切换到「${conn.name}」');
    setState(() {
      _message = '已切换到「${conn.name}」：${conn.baseUrl}';
      _messageError = false;
    });
  }

  Future<void> _testActive(WebDavConnection conn) async {
    if (_testingActive) return;
    setState(() {
      _testingActive = true;
      _message = '正在连接 ${conn.baseUrl} …';
      _messageError = false;
    });
    try {
      final effective = await WebDavClient(config: conn.toConfig())
          .testConnection();
      if (!mounted) return;
      final uri = Uri.tryParse(effective);
      var updated = conn;
      if (uri != null) {
        final effPath = WebDavConnection.displayPath(uri);
        final effHttps = uri.scheme == 'https';
        final effPort = uri.hasPort ? uri.port : 0;
        if (effPath != conn.path ||
            effHttps != conn.https ||
            effPort != conn.port) {
          updated = conn.copyWith(
            path: effPath,
            https: effHttps,
            port: effPort,
          );
          ref
              .read(webDavConnectionsProvider.notifier)
              .upsert(updated, makeActive: true);
        }
      }
      final changed = updated != conn;
      setState(() {
        _testingActive = false;
        _message = changed
            ? '连接成功（已自动补全地址为 ${updated.baseUrl}）'
            : '连接成功：$effective';
        _messageError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testingActive = false;
        _message = '连接失败：$e';
        _messageError = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final state = ref.watch(webDavConnectionsProvider);
    final active = state.active;
    final configured = active?.isConfigured ?? false;
    return ArchiveCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Symbols.dns_rounded, size: 20, color: archive.accent),
              const SizedBox(width: 10),
              Expanded(child: Text('WebDAV 媒体源', style: texts.titleLarge)),
              ArchivePill(
                configured ? '已配置' : '未配置',
                color: configured ? archive.ok : archive.warn,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '安卓端不挂载本地目录，通过 WebDAV 串流播放。OpenList 装在手机本机时主机填 127.0.0.1'
            '（换网也不变），装在电脑上时填电脑局域网 IP 并保持同一 Wi-Fi；也可以保存多条连接'
            '（例如家里局域网、外出网络），换网时点一下列表里的另一条就能切换。'
            'OpenList 常见端口 5244/5288、路径 /dav/115/。',
            style: texts.bodySmall?.copyWith(height: 1.55),
          ),
          const SizedBox(height: 14),
          if (state.connections.isEmpty)
            const _EmptyConnections()
          else
            for (final conn in state.connections) ...[
              _ConnectionTile(
                conn: conn,
                active: conn.id == state.activeId,
                onTap: () => _tapConnection(conn),
                onEdit: () => _openEditor(conn),
              ),
              const SizedBox(height: 8),
            ],
          const SizedBox(height: 4),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              ArchiveButton(
                key: const ValueKey('webdav-add'),
                label: '添加连接',
                icon: Symbols.add_rounded,
                dense: true,
                variant: state.connections.isEmpty
                    ? ArchiveButtonVariant.primary
                    : ArchiveButtonVariant.secondary,
                onPressed: () => _openEditor(null),
              ),
              if (active != null)
                ArchiveButton(
                  key: const ValueKey('webdav-test-active'),
                  label: _testingActive ? '测试中…' : '测试当前连接',
                  icon: Symbols.wifi_tethering_rounded,
                  dense: true,
                  onPressed: _testingActive ? null : () => _testActive(active),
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
          Text(
            '提示：电脑端需要在「多端同步（S3）」同步一次，手机端同步后即可看到番剧库；'
            '外挂字幕会自动从同目录匹配并加载。',
            style: texts.bodySmall?.copyWith(
              height: 1.5,
              color: archive.textFaint,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyConnections extends StatelessWidget {
  const _EmptyConnections();

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: archive.line),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              Symbols.cloud_rounded,
              size: 20,
              color: archive.textDim,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '还没有保存 WebDAV 连接',
                  style: texts.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '点下方「添加连接」，填写主机/IP、端口、路径与账号即可开始使用。',
                  style: texts.bodySmall?.copyWith(
                    color: archive.textDim,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectionTile extends StatelessWidget {
  const _ConnectionTile({
    required this.conn,
    required this.active,
    required this.onTap,
    required this.onEdit,
  });

  final WebDavConnection conn;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final meta = conn.anonymous
        ? '匿名/访客访问'
        : (conn.username.trim().isEmpty ? '未填写用户名' : conn.username.trim());
    return GestureDetector(
      key: ValueKey('webdav-conn-${conn.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
        decoration: BoxDecoration(
          color: active
              ? archive.accent.withValues(alpha: 0.10)
              : Colors.white.withValues(alpha: 0.035),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: active
                ? archive.accent.withValues(alpha: 0.55)
                : archive.line,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: active
                    ? archive.accent.withValues(alpha: 0.22)
                    : Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(
                conn.https ? Symbols.lock_rounded : Symbols.cloud_rounded,
                size: 19,
                color: active ? archive.accent : archive.textDim,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          conn.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: texts.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (active) ...[
                        const SizedBox(width: 6),
                        ArchivePill(
                          '当前',
                          color: archive.accent,
                          icon: Symbols.check_circle_rounded,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    conn.baseUrl,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: texts.bodySmall?.copyWith(
                      color: archive.textDim,
                      fontFamily: ArchiveFonts.mono,
                      fontFamilyFallback: ArchiveFonts.monoFallback,
                      fontSize: 11.5,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: texts.bodySmall?.copyWith(
                      color: archive.textFaint,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: ValueKey('webdav-edit-${conn.id}'),
              tooltip: '编辑连接',
              icon: Icon(
                Symbols.edit_rounded,
                size: 18,
                color: archive.textDim,
              ),
              onPressed: onEdit,
            ),
          ],
        ),
      ),
    );
  }
}

class _EditorResult {
  const _EditorResult.save(this.connection) : deleted = false;
  const _EditorResult.delete() : connection = null, deleted = true;

  final WebDavConnection? connection;
  final bool deleted;
}

/// 「编辑连接」表单（手机为底部弹出面板，桌面为对话框）。
class _ConnectionEditorSheet extends ConsumerStatefulWidget {
  const _ConnectionEditorSheet({this.initial, this.asDialog = false});

  final WebDavConnection? initial;
  final bool asDialog;

  @override
  ConsumerState<_ConnectionEditorSheet> createState() =>
      _ConnectionEditorSheetState();
}

class _ConnectionEditorSheetState
    extends ConsumerState<_ConnectionEditorSheet> {
  final _name = TextEditingController();
  final _host = TextEditingController();
  final _port = TextEditingController();
  final _path = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _virtualRoot = TextEditingController();

  bool _anonymous = false;
  bool _https = false;
  bool _allowSelfSigned = true;
  bool _showPassword = false;
  bool _testing = false;
  String _message = '';
  bool _messageError = false;

  @override
  void initState() {
    super.initState();
    final c = widget.initial;
    _name.text = c?.name ?? '';
    _host.text = c?.host ?? '';
    _port.text = (c != null && c.port > 0) ? '${c.port}' : '';
    _path.text = c?.path ?? WebDavConnection.defaultPath;
    _username.text = c?.username ?? '';
    _password.text = c?.password ?? '';
    _virtualRoot.text = c?.virtualRoot ?? '';
    _anonymous = c?.anonymous ?? false;
    _https = c?.https ?? false;
    _allowSelfSigned = c?.allowSelfSigned ?? true;
  }

  @override
  void dispose() {
    _name.dispose();
    _host.dispose();
    _port.dispose();
    _path.dispose();
    _username.dispose();
    _password.dispose();
    _virtualRoot.dispose();
    super.dispose();
  }

  /// 兼容把完整地址（如 `http://192.168.1.100:5244/dav/115/`）或 `主机:端口` 粘贴进主机栏。
  void _absorbHostInput() {
    final parsed = WebDavConnection.parseHostField(_host.text);
    if (parsed.host.isNotEmpty) _host.text = parsed.host;
    if (parsed.https != null) _https = parsed.https!;
    if (parsed.port > 0) _port.text = '${parsed.port}';
    if (parsed.path != null && parsed.path!.trim().isNotEmpty) {
      _path.text = parsed.path!.trim();
    }
  }

  WebDavConnection? _buildCandidate() {
    final host = _host.text.trim();
    if (host.isEmpty) {
      setState(() {
        _message = '请填写主机/IP 地址';
        _messageError = true;
      });
      return null;
    }
    var port = 0;
    final portText = _port.text.trim();
    if (portText.isNotEmpty) {
      final parsed = int.tryParse(portText);
      if (parsed == null || parsed < 1 || parsed > 65535) {
        setState(() {
          _message = '端口需为 1–65535 的数字（留空使用默认端口）';
          _messageError = true;
        });
        return null;
      }
      port = parsed;
    }
    var path = _path.text.trim().replaceAll('\\', '/');
    if (path.isEmpty) path = '/';
    if (!path.startsWith('/')) path = '/$path';
    final virtualRaw = _virtualRoot.text.trim();
    final virtual = WebDavConfig.normalizeVirtualRoot(virtualRaw);
    if (virtualRaw.isNotEmpty && virtual.isEmpty) {
      setState(() {
        _message = '对应电脑目录需形如 Z:\\动漫（留空自动识别）';
        _messageError = true;
      });
      return null;
    }
    final name = _name.text.trim();
    final id =
        widget.initial?.id ?? 'c${DateTime.now().microsecondsSinceEpoch}';
    return WebDavConnection(
      id: id,
      name: name.isEmpty ? host : name,
      host: host,
      port: port,
      path: path,
      anonymous: _anonymous,
      username: _username.text.trim(),
      password: _password.text,
      https: _https,
      allowSelfSigned: _allowSelfSigned,
      virtualRoot: virtual,
    );
  }

  Future<void> _test() async {
    if (_testing) return;
    _absorbHostInput();
    final candidate = _buildCandidate();
    if (candidate == null) return;
    setState(() {
      _testing = true;
      _message = '正在连接 ${candidate.baseUrl} …';
      _messageError = false;
    });
    try {
      final effective = await WebDavClient(config: candidate.toConfig())
          .testConnection();
      if (!mounted) return;
      final uri = Uri.tryParse(effective);
      var changed = false;
      if (uri != null) {
        final effHost = uri.host;
        final effHttps = uri.scheme == 'https';
        final effPort = uri.hasPort ? uri.port : 0;
        final effPath = WebDavConnection.displayPath(uri);
        if (effHost != candidate.host) {
          _host.text = effHost;
          changed = true;
        }
        if (effHttps != candidate.https) {
          _https = effHttps;
          changed = true;
        }
        if (effPort != candidate.port) {
          _port.text = effPort > 0 ? '$effPort' : '';
          changed = true;
        }
        if (effPath != candidate.path) {
          _path.text = effPath;
          changed = true;
        }
      }
      setState(() {
        _testing = false;
        _message = changed
            ? '连接成功：$effective（已自动补全地址，请点「保存」）'
            : '连接成功：$effective';
        _messageError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _message = '连接失败：$e';
        _messageError = true;
      });
    }
  }

  void _save() {
    _absorbHostInput();
    final candidate = _buildCandidate();
    if (candidate == null) return;
    Navigator.of(context).pop(_EditorResult.save(candidate));
  }

  Future<void> _delete() async {
    final c = widget.initial;
    if (c == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除连接'),
        content: Text('确定删除「${c.name}」吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      Navigator.of(context).pop(const _EditorResult.delete());
    }
  }

  void _unsupportedProtocol(String name) {
    ref.read(toastProvider.notifier).show('目前仅支持 WebDAV 协议（暂不支持 $name）');
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final isNew = widget.initial == null;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final maxHeight =
        (screenHeight - (widget.asDialog ? 0 : bottomInset)) *
        (widget.asDialog ? 0.86 : 0.94);
    final subtitle = _name.text.trim().isEmpty ? 'WebDAV' : _name.text.trim();

    final sheet = Container(
      key: const ValueKey('webdav-editor'),
      constraints: BoxConstraints(maxHeight: maxHeight),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xFF14111A),
        borderRadius: widget.asDialog
            ? BorderRadius.circular(22)
            : const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(
          color: widget.asDialog
              ? archive.lineStrong
              : Colors.white.withValues(alpha: 0.10),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!widget.asDialog)
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 2),
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: archive.accent.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: archive.accent.withValues(alpha: 0.26),
                            ),
                          ),
                          child: Icon(
                            Symbols.cloud_rounded,
                            color: archive.accent,
                            size: 23,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                isNew ? '添加连接' : '编辑连接',
                                style: texts.titleLarge?.copyWith(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: texts.bodySmall?.copyWith(
                                  color: archive.textDim,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (!isNew)
                          IconButton(
                            key: const ValueKey('webdav-delete'),
                            tooltip: '删除连接',
                            icon: Icon(
                              Symbols.delete_outline_rounded,
                              size: 20,
                              color: archive.danger,
                            ),
                            onPressed: _delete,
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text('协议', style: _groupLabelStyle(archive)),
                    const SizedBox(height: 7),
                    _ProtocolSelector(onUnsupported: _unsupportedProtocol),
                    const SizedBox(height: 12),
                    _EditorSection(
                      child: Column(
                        children: [
                          _FieldBox(
                            fieldKey: const ValueKey('webdav-field-name'),
                            icon: Symbols.edit_rounded,
                            label: '名称',
                            hint: '例如 openlist',
                            controller: _name,
                            onChanged: (_) => setState(() {}),
                          ),
                          const SizedBox(height: 8),
                          _FieldBox(
                            fieldKey: const ValueKey('webdav-field-host'),
                            icon: Symbols.dns_rounded,
                            label: '主机/IP 地址',
                            hint: '本机 OpenList 填 127.0.0.1，电脑填局域网 IP',
                            controller: _host,
                            keyboardType: TextInputType.url,
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: _FieldBox(
                                  fieldKey: const ValueKey('webdav-field-port'),
                                  icon: Symbols.tag_rounded,
                                  label: '端口',
                                  hint: '例如 5244 / 5288',
                                  controller: _port,
                                  keyboardType: TextInputType.number,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _FieldBox(
                                  fieldKey: const ValueKey('webdav-field-path'),
                                  icon: Symbols.folder_rounded,
                                  label: '路径',
                                  hint: '/dav/',
                                  controller: _path,
                                  keyboardType: TextInputType.url,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          _FieldBox(
                            fieldKey: const ValueKey(
                              'webdav-field-virtualroot',
                            ),
                            icon: Symbols.link_rounded,
                            label: '对应电脑目录（可选）',
                            hint: '留空自动识别，如 Z:\\动漫',
                            controller: _virtualRoot,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    _EditorSection(
                      child: Column(
                        children: [
                          _SwitchRow(
                            icon: Symbols.block_rounded,
                            label: '匿名/访客访问',
                            switchKey: const ValueKey(
                              'webdav-switch-anonymous',
                            ),
                            value: _anonymous,
                            onChanged: (v) => setState(() => _anonymous = v),
                          ),
                          if (!_anonymous) ...[
                            const _ThinDivider(),
                            _FieldBox(
                              fieldKey: const ValueKey('webdav-field-username'),
                              icon: Symbols.person_rounded,
                              label: '用户名',
                              hint: 'OpenList / WebDAV 用户名',
                              controller: _username,
                            ),
                            const SizedBox(height: 8),
                            _FieldBox(
                              fieldKey: const ValueKey('webdav-field-password'),
                              icon: Symbols.lock_rounded,
                              label: '密码',
                              hint: 'OpenList / WebDAV 密码',
                              controller: _password,
                              obscure: !_showPassword,
                              suffix: IconButton(
                                key: const ValueKey('webdav-password-eye'),
                                tooltip: _showPassword ? '隐藏密码' : '显示密码',
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 36,
                                  minHeight: 36,
                                ),
                                icon: Icon(
                                  _showPassword
                                      ? Symbols.visibility_off_rounded
                                      : Symbols.visibility_rounded,
                                  size: 18,
                                  color: archive.textDim,
                                ),
                                onPressed: () => setState(
                                  () => _showPassword = !_showPassword,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    _EditorSection(
                      child: Column(
                        children: [
                          _SwitchRow(
                            icon: Symbols.lock_rounded,
                            label: '使用 HTTPS（安全连接）',
                            switchKey: const ValueKey('webdav-switch-https'),
                            value: _https,
                            onChanged: (v) => setState(() => _https = v),
                          ),
                          if (_https) ...[
                            const _ThinDivider(),
                            _SwitchRow(
                              icon: Symbols.verified_user_rounded,
                              label: '允许自签名证书',
                              switchKey: const ValueKey(
                                'webdav-switch-selfsigned',
                              ),
                              value: _allowSelfSigned,
                              onChanged: (v) =>
                                  setState(() => _allowSelfSigned = v),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _PillButton(
                    key: const ValueKey('webdav-test'),
                    label: _testing ? '测试中…' : '测试连接',
                    icon: Symbols.wifi_tethering_rounded,
                    onPressed: _testing ? null : _test,
                  ),
                  if (_message.isNotEmpty) ...[
                    const SizedBox(height: 8),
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
                      Expanded(
                        child: _PillButton(
                          key: const ValueKey('webdav-cancel'),
                          label: '取消',
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: _PillButton(
                          key: const ValueKey('webdav-save'),
                          label: '保存',
                          icon: Symbols.check_rounded,
                          primary: true,
                          onPressed: _save,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    if (widget.asDialog) return sheet;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: sheet,
    );
  }
}

TextStyle _groupLabelStyle(ArchivePalette archive) => TextStyle(
  fontFamily: ArchiveFonts.sans,
  fontFamilyFallback: ArchiveFonts.sansFallback,
  fontSize: 12,
  fontWeight: FontWeight.w600,
  color: archive.textDim,
);

class _EditorSection extends StatelessWidget {
  const _EditorSection({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.045),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: archive.line),
      ),
      child: child,
    );
  }
}

class _ThinDivider extends StatelessWidget {
  const _ThinDivider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
      child: Container(height: 1, color: context.archive.line),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.onChanged,
    this.switchKey,
  });

  final IconData icon;
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;
  final Key? switchKey;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    return Container(
      constraints: const BoxConstraints(minHeight: 50),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 19, color: archive.textDim),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: texts.titleSmall?.copyWith(
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          ArchiveSwitch(key: switchKey, value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _FieldBox extends StatelessWidget {
  const _FieldBox({
    required this.icon,
    required this.label,
    required this.controller,
    this.hint,
    this.keyboardType,
    this.obscure = false,
    this.suffix,
    this.onChanged,
    this.fieldKey,
  });

  final IconData icon;
  final String label;
  final TextEditingController controller;
  final String? hint;
  final TextInputType? keyboardType;
  final bool obscure;
  final Widget? suffix;
  final ValueChanged<String>? onChanged;
  final Key? fieldKey;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final sans = TextStyle(
      fontFamily: ArchiveFonts.sans,
      fontFamilyFallback: ArchiveFonts.sansFallback,
    );
    return Container(
      height: 58,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.30),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: archive.line),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: archive.textDim),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: sans.copyWith(
                    fontSize: 11,
                    height: 1.1,
                    color: archive.textDim,
                  ),
                ),
                const SizedBox(height: 3),
                TextField(
                  key: fieldKey,
                  controller: controller,
                  keyboardType: keyboardType,
                  obscureText: obscure,
                  obscuringCharacter: '•',
                  onChanged: onChanged,
                  cursorColor: archive.accent,
                  style: sans.copyWith(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    height: 1.2,
                    color: archive.text,
                  ),
                  decoration: InputDecoration.collapsed(
                    hintText: hint,
                    hintStyle: sans.copyWith(
                      fontSize: 14,
                      fontWeight: FontWeight.w400,
                      color: archive.textFaint,
                    ),
                  ),
                ),
              ],
            ),
          ),
          ?suffix,
        ],
      ),
    );
  }
}

class _ProtocolSelector extends StatelessWidget {
  const _ProtocolSelector({required this.onUnsupported});

  final void Function(String name) onUnsupported;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.32),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: archive.line),
      ),
      child: Row(
        children: [
          Expanded(
            child: _ProtocolSegment(
              icon: Symbols.folder_rounded,
              label: 'SMB',
              onTap: () => onUnsupported('SMB'),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _ProtocolSegment(
              icon: Symbols.dns_rounded,
              label: 'FTP',
              onTap: () => onUnsupported('FTP'),
            ),
          ),
          const SizedBox(width: 4),
          const Expanded(
            child: _ProtocolSegment(
              icon: Symbols.cloud_rounded,
              label: 'WebDAV',
              selected: true,
            ),
          ),
        ],
      ),
    );
  }
}

class _ProtocolSegment extends StatelessWidget {
  const _ProtocolSegment({
    required this.icon,
    required this.label,
    this.selected = false,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final fg = selected
        ? archive.accentInk
        : (onTap == null ? archive.textFaint : archive.textDim);
    return MouseRegion(
      cursor: onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 40,
          decoration: BoxDecoration(
            color: selected
                ? archive.accent.withValues(alpha: 0.85)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: fg),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontFamily: ArchiveFonts.sans,
                  fontFamilyFallback: ArchiveFonts.sansFallback,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PillButton extends StatefulWidget {
  const _PillButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.primary = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool primary;

  @override
  State<_PillButton> createState() => _PillButtonState();
}

class _PillButtonState extends State<_PillButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final enabled = widget.onPressed != null;
    final fg = widget.primary ? archive.accentInk : archive.text;
    final bg = widget.primary
        ? null
        : Colors.white.withValues(alpha: _hover ? 0.08 : 0.045);
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: MouseRegion(
        cursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.forbidden,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            height: 46,
            decoration: BoxDecoration(
              gradient: widget.primary ? archive.gradient : null,
              color: bg,
              borderRadius: BorderRadius.circular(999),
              border: widget.primary ? null : Border.all(color: archive.line),
              boxShadow: widget.primary && enabled
                  ? [
                      BoxShadow(
                        color: archive.accent.withValues(
                          alpha: _hover ? 0.42 : 0.24,
                        ),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                        spreadRadius: -6,
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.icon != null) ...[
                  Icon(widget.icon, size: 18, color: fg),
                  const SizedBox(width: 6),
                ],
                Text(
                  widget.label,
                  style: TextStyle(
                    fontFamily: ArchiveFonts.sans,
                    fontFamilyFallback: ArchiveFonts.sansFallback,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
