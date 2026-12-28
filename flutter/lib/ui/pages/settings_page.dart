import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_paths.dart';
import '../../core/platform.dart';
import '../../core/ui_prefs.dart';
import '../../data/settings/settings_service.dart';
import '../../state/backend_providers.dart';
import '../../state/embedded_player_provider.dart';
import '../../state/library_providers.dart';
import '../../state/media_source_provider.dart';
import '../../state/toast_provider.dart';
import '../../state/ui_prefs_provider.dart';
import '../../theme/accents.dart';
import '../../theme/archive_theme.dart';
import '../widgets/archive_chip.dart';
import '../widgets/archive_controls.dart';
import '../widgets/archive_seal.dart';
import '../widgets/player_settings_dialogs.dart';
import '../widgets/shortcuts_dialog.dart';
import '../widgets/sync_settings_panel.dart';
import '../widgets/webdav_settings_panel.dart';

class _RootDraft {
  _RootDraft({
    required this.id,
    required this.name,
    required this.path,
    required this.tag,
    this.available,
  });

  final String id;
  final TextEditingController name;
  final TextEditingController path;
  final TextEditingController tag;
  final bool? available;

  void dispose() {
    name.dispose();
    path.dispose();
    tag.dispose();
  }
}

class _SettingsSectionDef {
  const _SettingsSectionDef(this.id, this.label, this.icon);

  final String id;
  final String label;
  final IconData icon;
}

const List<_SettingsSectionDef> _desktopSections = [
  _SettingsSectionDef('player', '播放与画质', Symbols.play_circle_rounded),
  _SettingsSectionDef('roots', '媒体目录', Symbols.folder_open_rounded),
  _SettingsSectionDef('sync', '多端同步（S3）', Symbols.cloud_sync_rounded),
  _SettingsSectionDef('network', 'Bangumi 与网络', Symbols.public_rounded),
  _SettingsSectionDef('appearance', '外观', Symbols.palette_rounded),
  _SettingsSectionDef('window', '窗口行为', Symbols.desktop_windows_rounded),
  _SettingsSectionDef('about', '关于与备份', Symbols.info_rounded),
];

const List<_SettingsSectionDef> _mobileSections = [
  _SettingsSectionDef('player', '播放与画质', Symbols.play_circle_rounded),
  _SettingsSectionDef('webdav', 'WebDAV 媒体源', Symbols.dns_rounded),
  _SettingsSectionDef('sync', '多端同步（S3）', Symbols.cloud_sync_rounded),
  _SettingsSectionDef('network', 'Bangumi 与网络', Symbols.public_rounded),
  _SettingsSectionDef('appearance', '外观', Symbols.palette_rounded),
  _SettingsSectionDef('about', '关于与备份', Symbols.info_rounded),
];

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  String _section = 'player';
  bool _saving = false;
  String _message = '';
  bool _messageError = false;

  final TextEditingController _mpv = TextEditingController();
  final TextEditingController _proxy = TextEditingController();
  final TextEditingController _token = TextEditingController();
  final TextEditingController _dandanAccount = TextEditingController();
  final TextEditingController _dandanPassword = TextEditingController();
  bool _reusePlayer = true;
  bool _autoNext = true;
  bool _danmakuPrefetch = true;
  bool _autoSync = true;
  bool _clearToken = false;
  bool _clearDandan = false;
  bool _testingDandan = false;
  bool _mpvOk = false;
  bool _tokenConfigured = false;
  bool _dandanConfigured = false;
  String _appDir = '';
  List<_RootDraft> _roots = [];

  @override
  void initState() {
    super.initState();
    final view = ref.read(settingsServiceProvider).view();
    _applyView(view);
    if (isMobilePlatform) {
      _section = ref.read(webDavConfigProvider).isConfigured
          ? 'player'
          : 'webdav';
    } else if (view['setupNeeded'] == true) {
      _section = 'roots';
    }
  }

  @override
  void dispose() {
    _mpv.dispose();
    _proxy.dispose();
    _token.dispose();
    _dandanAccount.dispose();
    _dandanPassword.dispose();
    for (final r in _roots) {
      r.dispose();
    }
    super.dispose();
  }

  void _applyView(Map<String, dynamic> view) {
    for (final r in _roots) {
      r.dispose();
    }
    _mpv.text = '${view['mpv'] ?? ''}';
    _mpvOk = view['mpvOk'] == true;
    _proxy.text = '${view['proxy'] ?? ''}';
    _reusePlayer = view['reusePlayer'] != false;
    _autoNext = view['autoNext'] != false;
    _danmakuPrefetch = view['danmakuPrefetch'] != false;
    _autoSync = view['autoSync'] != false;
    _tokenConfigured = view['tokenConfigured'] == true;
    _token.text = '';
    _clearToken = false;
    _dandanConfigured = view['dandanConfigured'] == true;
    _dandanAccount.text = '${view['dandanAccount'] ?? ''}';
    _dandanPassword.text = '';
    _clearDandan = false;
    _appDir = '${view['appDir'] ?? ''}';
    final rootsRaw = view['roots'] is List ? view['roots'] as List : const [];
    _roots = [
      for (final item in rootsRaw)
        if (item is Map)
          _RootDraft(
            id: '${item['id'] ?? ''}',
            name: TextEditingController(text: '${item['name'] ?? ''}'),
            path: TextEditingController(text: '${item['path'] ?? ''}'),
            tag: TextEditingController(text: '${item['tag'] ?? ''}'),
            available: item['available'] is bool
                ? item['available'] as bool
                : null,
          ),
    ];
  }

  Future<void> _pickMpv() async {
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(label: 'MPV', extensions: ['exe', 'com']),
        ],
      );
      if (file != null && file.path.isNotEmpty && mounted) {
        setState(() => _mpv.text = file.path);
      }
    } catch (_) {
      if (mounted) {
        ref.read(toastProvider.notifier).show('未能打开文件选择器，可以直接粘贴路径');
      }
    }
  }

  Future<void> _pickRootDir(int index) async {
    try {
      final dir = await getDirectoryPath(confirmButtonText: '选择此目录');
      if (dir != null && dir.isNotEmpty && mounted && index < _roots.length) {
        setState(() => _roots[index].path.text = dir);
      }
    } catch (_) {
      if (mounted) {
        ref.read(toastProvider.notifier).show('未能打开目录选择器，可以直接粘贴路径');
      }
    }
  }

  void _addRoot() {
    setState(() {
      _roots = [
        ..._roots,
        _RootDraft(
          id: '',
          name: TextEditingController(),
          path: TextEditingController(),
          tag: TextEditingController(text: '正剧'),
        ),
      ];
    });
  }

  void _removeRoot(int index) {
    setState(() {
      final removed = _roots.removeAt(index);
      removed.dispose();
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _message = '正在保存…';
      _messageError = false;
    });
    final input = <String, dynamic>{
      'roots': [
        for (final r in _roots)
          {
            'id': r.id,
            'name': r.name.text,
            'path': r.path.text,
            'tag': r.tag.text,
          },
      ],
      'mpv': _mpv.text,
      'proxy': _proxy.text,
      'bangumiToken': _clearToken ? '' : _token.text,
      'clearToken': _clearToken,
      'dandanAccount': _clearDandan ? '' : _dandanAccount.text,
      'dandanPassword': _clearDandan ? '' : _dandanPassword.text,
      'clearDandan': _clearDandan,
      'autoSync': _autoSync,
      'reusePlayer': _reusePlayer,
      'autoNext': _autoNext,
      'danmakuPrefetch': _danmakuPrefetch,
    };
    try {
      final service = ref.read(settingsServiceProvider);
      final result = service.save(input);
      ref.read(backendProvider).onSettingsSaved();
      ref.invalidate(danmakuServiceProvider);
      await ref.read(libraryRepositoryProvider).onSettingsSaved();
      final view = service.view();
      if (!mounted) return;
      setState(() {
        _applyView(view);
        _saving = false;
        _message =
            '已保存${result.migratedShows > 0 ? ' · 已迁移 ${result.migratedShows} 部番剧的路径与进度' : ' · 添加目录后可点「重新扫描」'}';
        _messageError = false;
      });
      ref.read(toastProvider.notifier).show('设置已保存');
    } on SettingsException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _message = e.message;
        _messageError = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _message = '保存失败：$e';
        _messageError = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) =>
          _buildPage(context, constraints.maxWidth),
    );
  }

  Widget _buildPage(BuildContext context, double availableWidth) {
    final prefs = ref.watch(uiPrefsProvider);
    final archive = context.archive;
    final texts = context.texts;
    final mobile = ref.watch(mobileUiProvider);
    final sections = mobile ? _mobileSections : _desktopSections;
    final sectionId = sections.any((s) => s.id == _section)
        ? _section
        : sections.first.id;
    final size = MediaQuery.sizeOf(context);
    // 手机竖屏用紧凑标签页；手机横屏或平板/桌面宽内容区改用侧栏，避免高度被顶部区域吃掉。
    final phone = mobile && size.shortestSide < 600;
    final sideLayout = phone
        ? (size.width > size.height && size.width >= 600)
        : availableWidth >= 760;
    final narrow = !sideLayout;
    final sidebar = Container(
      width: mobile ? 176 : 196,
      decoration: BoxDecoration(
        border: Border(right: BorderSide(color: archive.line)),
      ),
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          14,
          mobile ? 14 : 24,
          14,
          mobile ? 14 : 24,
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
            child: Text('偏好设置', style: archiveEyebrowStyle()),
          ),
          for (final section in sections)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: _SectionNavItem(
                label: section.label,
                icon: section.icon,
                selected: sectionId == section.id,
                onTap: () => setState(() => _section = section.id),
              ),
            ),
          const SizedBox(height: 16),
          if (!mobile)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Text(
                '修改后点右下角「保存设置」。主题色与外观选项即时生效。',
                style: texts.bodySmall?.copyWith(
                  height: 1.55,
                  color: archive.textFaint,
                ),
              ),
            ),
        ],
      ),
    );
    final mobileTabs = Padding(
      padding: EdgeInsets.fromLTRB(12, mobile ? 6 : 4, 12, 2),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final section in sections)
            ArchiveChip(
              label: section.label,
              icon: section.icon,
              selected: sectionId == section.id,
              onTap: () => setState(() => _section = section.id),
            ),
        ],
      ),
    );
    final content = Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: narrow
                ? EdgeInsets.fromLTRB(12, mobile ? 8 : 12, 12, mobile ? 18 : 24)
                : EdgeInsets.fromLTRB(
                    mobile ? 20 : 36,
                    mobile ? 12 : 24,
                    mobile ? 20 : 36,
                    mobile ? 18 : 28,
                  ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 980),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!mobile) ...[
                      const ArchivePageHeader(
                        eyebrow: 'Preferences',
                        title: '设置',
                        subtitle: '播放器、媒体目录、网络与外观偏好',
                      ),
                      SizedBox(height: narrow ? 14 : 22),
                    ],
                    _buildSection(context, prefs, sectionId, mobile),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (!mobile ||
            const {'player', 'roots', 'network', 'window'}.contains(sectionId))
          Container(
            padding: mobile
                ? const EdgeInsets.fromLTRB(12, 6, 12, 8)
                : narrow
                ? const EdgeInsets.fromLTRB(14, 10, 14, 12)
                : const EdgeInsets.fromLTRB(36, 12, 36, 14),
            decoration: BoxDecoration(
              color: const Color(0xFF0C0A10).withValues(alpha: 0.86),
              border: Border(top: BorderSide(color: archive.line)),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 980),
                child: narrow
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_message.isNotEmpty) ...[
                            Text(
                              _message,
                              style: texts.bodySmall?.copyWith(
                                color: _messageError
                                    ? archive.danger
                                    : archive.ok,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          Align(
                            alignment: Alignment.centerRight,
                            child: ArchiveButton(
                              label: _saving ? '正在保存…' : '保存设置',
                              icon: Symbols.save_rounded,
                              variant: ArchiveButtonVariant.primary,
                              onPressed: _saving ? null : _save,
                            ),
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: Text(
                              _message,
                              style: texts.bodySmall?.copyWith(
                                color: _messageError
                                    ? archive.danger
                                    : archive.ok,
                                height: 1.4,
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          ArchiveButton(
                            label: _saving ? '正在保存…' : '保存设置',
                            icon: Symbols.save_rounded,
                            variant: ArchiveButtonVariant.primary,
                            onPressed: _saving ? null : _save,
                          ),
                        ],
                      ),
              ),
            ),
          ),
      ],
    );
    if (!narrow) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          sidebar,
          Expanded(child: content),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!mobile)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Text('偏好设置', style: archiveEyebrowStyle()),
          ),
        mobileTabs,
        Expanded(child: content),
      ],
    );
  }

  Widget _buildSection(
    BuildContext context,
    UiPrefs prefs,
    String id,
    bool mobile,
  ) {
    switch (id) {
      case 'player':
        return _buildPlayerSection(context, prefs, mobile: mobile);
      case 'roots':
        return _buildRootsSection(context);
      case 'webdav':
        return const WebDavSettingsPanel();
      case 'sync':
        return const SyncSettingsPanel();
      case 'network':
        return _buildNetworkSection(context);
      case 'appearance':
        return _buildAppearanceSection(context, prefs);
      case 'window':
        return _buildWindowSection(context, prefs);
      default:
        return _buildAboutSection(context, mobile: mobile);
    }
  }

  Widget _buildPlayerSection(
    BuildContext context,
    UiPrefs prefs, {
    bool mobile = false,
  }) {
    final archive = context.archive;
    final texts = context.texts;
    final prefsNotifier = ref.read(uiPrefsProvider.notifier);
    final playerNotifier = ref.read(embeddedPlayerProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionCard(
          icon: Symbols.play_circle_rounded,
          title: '播放器',
          subtitle: mobile
              ? '安卓端使用内嵌 media_kit 播放器，直接从局域网 WebDAV 串流，不需要安装 MPV。'
              : '选择这台电脑上的 MPV，观看进度随番剧库一起保存。',
          trailing: mobile
              ? null
              : ArchivePill(
                  _mpvOk ? '已就绪' : '待选择',
                  color: _mpvOk ? archive.ok : archive.warn,
                ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!mobile) ...[
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _mpv,
                        decoration: const InputDecoration(
                          hintText: '例如 D:\\Apps\\mpv\\mpv.exe',
                        ),
                        style: const TextStyle(fontSize: 13.5),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ArchiveButton(
                      label: '选择 MPV',
                      icon: Symbols.folder_open_rounded,
                      onPressed: _pickMpv,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '当前配置以 settings.json 为准；修改后保存生效。',
                  style: context.texts.bodySmall,
                ),
                const SizedBox(height: 16),
                _ToggleRow(
                  title: '复用已打开的 MPV',
                  desc: '切换剧集时复用同一个 mpv 窗口；关闭后每次都新开播放器。',
                  value: _reusePlayer,
                  onChanged: (v) => setState(() => _reusePlayer = v),
                ),
                const SizedBox(height: 14),
              ],
              _ToggleRow(
                title: '自动连播同版本正片',
                desc: '按播放队列连续播放同一字幕组、同一季、同一版本的正片。',
                value: _autoNext,
                onChanged: (v) => setState(() => _autoNext = v),
              ),
              if (!mobile) ...[
                const SizedBox(height: 14),
                _ToggleRow(
                  title: '打开详情时预取弹幕',
                  desc: '只预取一集；新番可能向 MPV 配置的弹幕服务器发送片名与集号。',
                  value: _danmakuPrefetch,
                  onChanged: (v) => setState(() => _danmakuPrefetch = v),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        _SectionCard(
          icon: Symbols.hd_rounded,
          title: '内嵌播放器与画质',
          subtitle: mobile ? 'Anime4K 画质档、内嵌 libass 字幕与弹幕；手机端亮度与音量使用系统原生控制。' : 'media_kit + libmpv 内嵌播放，原生 libass 字幕（保留 ASS 特效）、Anime4K 画质档与弹幕；外接 MPV 保留为可选方式。',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!mobile) ...[
                Text('播放方式', style: texts.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final mode in PlayerMode.values)
                      ArchiveChip(
                        label: mode.label,
                        selected: prefs.playerMode == mode,
                        onTap: () => prefsNotifier.setPlayerMode(mode),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  prefs.playerMode == PlayerMode.embedded
                      ? '默认使用内嵌播放器：全局播放、迷你播放条、Anime4K 画质档与弹幕；切换后下一集立即生效。'
                      : '使用外接 mpv-lazy：通过命名管道 IPC 控制，保留脚本生态与详情页弹幕预取。切换后下一次播放生效。',
                  style: texts.bodySmall?.copyWith(height: 1.5),
                ),
                const SizedBox(height: 18),
              ],
              Text('Anime4K 画质档', style: texts.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final mode in Anime4kMode.values)
                    ArchiveChip(
                      label: mode.label,
                      selected: prefs.anime4kMode == mode,
                      onTap: () {
                        prefsNotifier.setAnime4k(mode: mode);
                        unawaited(playerNotifier.applyCurrentShaders());
                      },
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                prefs.anime4kMode.description,
                style: texts.bodySmall?.copyWith(height: 1.5),
              ),
              const SizedBox(height: 14),
              Text('着色器类型', style: texts.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final kind in Anime4kShaderKind.values)
                    ArchiveChip(
                      label: kind.label,
                      selected: prefs.anime4kShader == kind,
                      onTap: () {
                        prefsNotifier.setAnime4k(shader: kind);
                        unawaited(playerNotifier.applyCurrentShaders());
                      },
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                prefs.anime4kShader.description,
                style: texts.bodySmall?.copyWith(height: 1.5),
              ),
              const SizedBox(height: 18),
              _ToggleRow(
                title: '启用内嵌弹幕',
                desc: '内嵌播放时自动按番名匹配弹幕（配置弹弹play账号后优先走账号源，否则主接口与 5dm / Animeko 直连兜底）并缓存到 data/danmaku/；失败时静默降级。',
                value: prefs.danmakuEnabled,
                onChanged: (v) => prefsNotifier.setDanmakuEnabled(v),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  ArchiveButton(
                    label: '字幕样式与特效',
                    icon: Symbols.subtitles_gear_rounded,
                    dense: true,
                    onPressed: () => showPlayerSubtitleSettingsDialog(context),
                  ),
                  ArchiveButton(
                    label: '弹幕样式与屏蔽词',
                    icon: Symbols.tune_rounded,
                    dense: true,
                    onPressed: () => showPlayerDanmakuSettingsDialog(context),
                  ),
                  ArchiveButton(
                    label: '跳过 OP 时长（${prefs.opSkipSeconds} 秒）',
                    icon: Symbols.fast_forward_rounded,
                    dense: true,
                    onPressed: () => showPlayerOpSkipDialog(context),
                  ),
                  ArchiveButton(
                    label: '手势与控制',
                    icon: Symbols.touch_app_rounded,
                    dense: true,
                    onPressed: () => showPlayerGestureSettingsDialog(context),
                  ),
                  ArchiveButton(
                    label: '播放器按钮',
                    icon: Symbols.dashboard_customize_rounded,
                    dense: true,
                    onPressed: () => showPlayerButtonsDialog(context),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        ArchiveCard(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          child: Row(
            children: [
              Icon(
                Symbols.movie_filter_rounded,
                size: 18,
                color: archive.accent,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  mobile
                      ? '手机端手势可逐项开关，亮度/音量使用系统原生控制，底栏按钮可在「播放器按钮」自定义。'
                      : (prefs.playerMode == PlayerMode.embedded
                            ? '当前使用内嵌 media_kit 播放器（同版本连播、Anime4K 画质档、弹幕叠加、自动写入进度）。'
                                  '外部 mpv-lazy 仍可按需切换，详情页弹幕预取仅在外接 MPV 模式使用。'
                            : '当前使用外接 mpv-lazy 播放（命名管道 IPC、同版本连播、详情页弹幕预取、自动写入进度）。'
                                  '切换到内嵌播放器后可启用 Anime4K 画质档与内嵌弹幕。'),
                  style: context.texts.bodySmall?.copyWith(height: 1.55),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildRootsSection(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    return _SectionCard(
      icon: Symbols.folder_open_rounded,
      title: '番剧目录',
      subtitle: '换电脑或盘符后，修改已有行的路径。保存时会迁移库内记录，不移动视频。',
      trailing: ArchiveButton(
        label: '＋ 添加',
        dense: true,
        variant: ArchiveButtonVariant.ghost,
        onPressed: _addRoot,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_roots.isEmpty)
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.025),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: archive.line),
              ),
              child: Text(
                '还没有目录。点击右上角「＋ 添加」，把存放动画的文件夹加进来。',
                style: texts.bodySmall,
              ),
            )
          else
            for (var i = 0; i < _roots.length; i++)
              _buildRootRow(context, i, _roots[i]),
          const SizedBox(height: 6),
          Text(
            '名称、路径和分类必填；路径可以是绝对路径，也可以是相对软件目录的相对路径（如 ../Anime）。',
            style: texts.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _buildRootRow(BuildContext context, int index, _RootDraft root) {
    final archive = context.archive;
    final texts = context.texts;
    final availability = root.available == null
        ? '新目录：填写后保存'
        : (root.available! ? '目录可访问' : '当前未找到目录，缓存仍保留；请检查盘符或挂载');
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.025),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: archive.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                flex: 5,
                child: TextField(
                  controller: root.name,
                  decoration: const InputDecoration(hintText: '目录名称，如我的新番'),
                  style: const TextStyle(fontSize: 13.5),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: root.tag,
                  decoration: const InputDecoration(hintText: '分类'),
                  style: const TextStyle(fontSize: 13.5),
                ),
              ),
              const SizedBox(width: 6),
              ArchiveButton(
                label: '移除',
                dense: true,
                variant: ArchiveButtonVariant.ghost,
                onPressed: () => _removeRoot(index),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: root.path,
                  decoration: const InputDecoration(
                    hintText: '例如 E:\\Anime 或相对路径 ../Anime',
                  ),
                  style: const TextStyle(fontSize: 13.5),
                ),
              ),
              const SizedBox(width: 8),
              ArchiveButton(
                label: '浏览',
                dense: true,
                icon: Symbols.folder_open_rounded,
                onPressed: () => _pickRootDir(index),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            availability,
            style: texts.bodySmall?.copyWith(
              color: root.available == false ? archive.warn : archive.textFaint,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _testDandanLogin() async {
    if (_testingDandan) return;
    final account = _dandanAccount.text.trim();
    final password = _dandanPassword.text;
    if (account.isEmpty || password.trim().isEmpty) {
      ref.read(toastProvider.notifier).show('请先填写弹弹play 账号和密码');
      return;
    }
    setState(() => _testingDandan = true);
    try {
      await ref
          .read(danmakuServiceProvider)
          .verifyDandanLogin(account: account, password: password);
      if (!mounted) return;
      ref.read(toastProvider.notifier).show('弹弹play 登录成功');
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show('弹弹play 登录失败：$e');
    } finally {
      if (mounted) setState(() => _testingDandan = false);
    }
  }

  Widget _buildNetworkSection(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionCard(
          icon: Symbols.cloud_sync_rounded,
          title: 'Bangumi 与网络',
          subtitle: '输入框留空会保留已保存的令牌与弹弹play密码。',
          trailing: ArchivePill(
            _tokenConfigured ? '令牌已保存' : '未配置',
            color: _tokenConfigured ? archive.ok : ArchiveColors.textDim,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Bangumi 访问令牌', style: texts.labelLarge),
              const SizedBox(height: 6),
              TextField(
                controller: _token,
                obscureText: true,
                enabled: !_clearToken,
                decoration: InputDecoration(
                  hintText: _tokenConfigured
                      ? '已保存令牌，留空不修改'
                      : '可选：填写 Bangumi 访问令牌',
                ),
                style: const TextStyle(fontSize: 13.5),
              ),
              const SizedBox(height: 12),
              _ToggleRow(
                title: '移除已保存的令牌',
                desc: _tokenConfigured ? '开启后保存设置将删除文件里保存的令牌。' : '当前没有保存令牌。',
                value: _clearToken,
                onChanged: _tokenConfigured
                    ? (v) => setState(() {
                        _clearToken = v;
                        if (v) _token.clear();
                      })
                    : null,
              ),
              const SizedBox(height: 14),
              _ToggleRow(
                title: '自动同步观看状态',
                desc: '观看进度变化后约 20 秒自动推送到 Bangumi（仅同步已收藏条目，不自动新增）。',
                value: _autoSync,
                onChanged: (v) => setState(() => _autoSync = v),
              ),
              const SizedBox(height: 16),
              Text('本机代理（可留空）', style: texts.labelLarge),
              const SizedBox(height: 6),
              TextField(
                controller: _proxy,
                decoration: const InputDecoration(
                  hintText: 'http://127.0.0.1:7890',
                ),
                style: const TextStyle(fontSize: 13.5),
              ),
              const SizedBox(height: 8),
              Text(
                '访问 Bangumi 时优先使用本机代理；代理不可用时会自动回退到直连镜像。',
                style: texts.bodySmall,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _SectionCard(
          icon: Symbols.forum_rounded,
          title: '弹弹play 账号（可选）',
          subtitle: '配置后优先获取完整弹弹play弹幕；失败时自动回退到主接口与 5dm / Animeko。',
          trailing: ArchivePill(
            _dandanConfigured ? '账号已保存' : '可选',
            color: _dandanConfigured ? archive.ok : ArchiveColors.textDim,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('邮箱 / 用户名', style: texts.labelLarge),
              const SizedBox(height: 6),
              TextField(
                controller: _dandanAccount,
                enabled: !_clearDandan,
                decoration: InputDecoration(
                  hintText: _dandanConfigured
                      ? '已保存账号，留空不修改'
                      : '弹弹play 普通账号（邮箱或用户名）',
                ),
                style: const TextStyle(fontSize: 13.5),
              ),
              const SizedBox(height: 12),
              Text('密码', style: texts.labelLarge),
              const SizedBox(height: 6),
              TextField(
                controller: _dandanPassword,
                obscureText: true,
                enabled: !_clearDandan,
                decoration: InputDecoration(
                  hintText: _dandanConfigured ? '已保存密码，留空不修改' : '弹弹play 密码',
                ),
                style: const TextStyle(fontSize: 13.5),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  ArchiveButton(
                    label: _testingDandan ? '正在测试…' : '测试登录',
                    dense: true,
                    icon: Symbols.login_rounded,
                    onPressed: _testingDandan || _clearDandan
                        ? null
                        : _testDandanLogin,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '通过 NipaPlay 公共中转登录弹弹play；账号和密码只保存在本机 data/settings.json（设置备份会自动去除密码）。',
                      style: texts.bodySmall,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _ToggleRow(
                title: '移除已保存的弹弹play账号',
                desc: _dandanConfigured
                    ? '开启后保存设置将清除本机保存的弹弹play账号和密码。'
                    : '当前没有保存弹弹play账号。',
                value: _clearDandan,
                onChanged: _dandanConfigured
                    ? (v) => setState(() {
                        _clearDandan = v;
                        if (v) {
                          _dandanAccount.clear();
                          _dandanPassword.clear();
                        }
                      })
                    : null,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAppearanceSection(BuildContext context, dynamic prefs) {
    final notifier = ref.read(uiPrefsProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionCard(
          icon: Symbols.palette_rounded,
          title: '主题色',
          subtitle: '切换后立即生效，并保存到 data/ui-prefs.json',
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final accent in kAccentThemes)
                _ThemeTile(
                  accent: accent,
                  selected: accent.id == accentById(prefs.themeId).id,
                  onTap: () => notifier.setTheme(accent.id),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _SectionCard(
          icon: Symbols.text_fields_rounded,
          title: '字体样张',
          subtitle: '衬线标题 + 无衬线正文 + 等宽数字',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('午夜电影资料馆', style: context.texts.displayMedium),
              const SizedBox(height: 10),
              Text(
                '继续观看 第 12 集 · 本地动画媒体库，把每一部收藏都整理得井井有条。',
                style: context.texts.bodyLarge,
              ),
              const SizedBox(height: 10),
              Text(
                'EP 12 · 23:45 / 24:00 · 1080P · HEVC',
                style: archiveMonoStyle(
                  size: 13,
                  color: context.archive.textDim,
                ),
              ),
              const SizedBox(height: 16),
              ArchiveButton(
                label: '查看快捷键',
                icon: Symbols.keyboard_rounded,
                dense: true,
                onPressed: () => showShortcutsHelp(context),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildWindowSection(BuildContext context, dynamic prefs) {
    final notifier = ref.read(uiPrefsProvider.notifier);
    return _SectionCard(
      icon: Symbols.desktop_windows_rounded,
      title: '窗口行为',
      subtitle: '关闭窗口与窗口位置记忆',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('关闭窗口时最小化到托盘', style: context.texts.titleSmall),
                    const SizedBox(height: 4),
                    Text(
                      '开启后点击关闭按钮会隐藏到系统托盘，可从托盘菜单选择「显示主窗口」或「退出」；默认关闭即完全退出应用。',
                      style: context.texts.bodySmall?.copyWith(height: 1.55),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 20),
              ArchiveSwitch(
                value: prefs.closeToTray as bool,
                onChanged: notifier.setCloseToTray,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Divider(height: 1, color: context.archive.line),
          const SizedBox(height: 14),
          Row(
            children: [
              Icon(
                Symbols.info_rounded,
                size: 16,
                color: context.archive.textFaint,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '窗口位置、大小、最大化状态、主题色与上次扫描选项会自动记住，保存在 data/ui-prefs.json。',
                  style: context.texts.bodySmall,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAboutSection(BuildContext context, {bool mobile = false}) {
    final archive = context.archive;
    final texts = context.texts;
    final paths = AppEnv.paths;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionCard(
          icon: Symbols.info_rounded,
          title: '关于与备份',
          subtitle: mobile
              ? '安卓版 · 文库与封面来自 S3 同步，视频通过局域网 WebDAV 播放'
              : '绿色便携版 · 设置、封面和进度都保存在软件文件夹',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const ArchiveSeal(size: 46),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('番剧库 2.0.0', style: texts.titleLarge),
                        const SizedBox(height: 3),
                        Text(
                          mobile
                              ? 'Flutter / Dart 原生重写 · Android 版'
                              : 'Flutter / Dart 原生重写 · Windows 桌面版',
                          style: texts.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              _InfoRow(
                label: '软件目录',
                value: _appDir.isEmpty ? paths.root : _appDir,
              ),
              const SizedBox(height: 8),
              _InfoRow(label: '数据目录', value: paths.dataDir),
              const SizedBox(height: 8),
              _InfoRow(label: '封面目录', value: paths.coversDir),
              const SizedBox(height: 8),
              _InfoRow(label: '偏好文件', value: paths.uiPrefsFile),
              const SizedBox(height: 16),
              Text(
                '搬迁时请复制整个软件文件夹；视频和 MPV 由你另行准备。保存设置时若迁移了目录记录，'
                '会自动把将要改写的文件备份到 data/backups/<时间戳>/ 下。',
                style: texts.bodySmall?.copyWith(height: 1.6),
              ),
              const SizedBox(height: 16),
              if (!mobile)
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    ArchiveButton(
                      label: '打开数据目录',
                      icon: Symbols.folder_open_rounded,
                      dense: true,
                      onPressed: () => _openDir(paths.dataDir),
                    ),
                    ArchiveButton(
                      label: '打开备份目录',
                      icon: Symbols.settings_backup_restore_rounded,
                      dense: true,
                      onPressed: () {
                        try {
                          Directory(paths.backupsDir)
                              .createSync(recursive: true);
                        } catch (_) {}
                        _openDir(paths.backupsDir);
                      },
                    ),
                  ],
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        ArchiveCard(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          child: Row(
            children: [
              Icon(Symbols.security_rounded, size: 18, color: archive.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Bangumi 令牌与 AI 密钥只会保存在本机的 data/ 目录中，界面只显示「已保存 / 已配置」。',
                  style: texts.bodySmall?.copyWith(height: 1.55),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _openDir(String dir) {
    final r = ref.read(backendProvider).openFolder({'dir': dir});
    if (!r.ok) {
      ref.read(toastProvider.notifier).show('${r.body['error'] ?? '无法打开目录'}');
    }
  }
}

// ---------------------------------------------------------------------------
// 通用小部件
// ---------------------------------------------------------------------------

class _SectionNavItem extends StatefulWidget {
  const _SectionNavItem({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SectionNavItem> createState() => _SectionNavItemState();
}

class _SectionNavItemState extends State<_SectionNavItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final selected = widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            gradient: selected
                ? LinearGradient(
                    colors: [archive.tint(0.18), archive.tint(0.035)],
                  )
                : null,
            color: !selected && _hover
                ? Colors.white.withValues(alpha: 0.045)
                : null,
            border: Border.all(
              color: selected
                  ? archive.tint(0.34)
                  : (_hover ? archive.line : Colors.transparent),
            ),
          ),
          child: Row(
            children: [
              Icon(
                widget.icon,
                size: 17,
                color: selected
                    ? archive.accent
                    : (_hover ? archive.text : archive.textDim),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: ArchiveFonts.sans,
                    fontFamilyFallback: ArchiveFonts.sansFallback,
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected
                        ? archive.text
                        : (_hover ? archive.text : archive.textDim),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.child,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final compact = MediaQuery.sizeOf(context).width < 600;
    return ArchiveCard(
      padding: compact
          ? const EdgeInsets.fromLTRB(14, 12, 14, 14)
          : const EdgeInsets.fromLTRB(22, 20, 22, 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: compact ? 30 : 34,
                height: compact ? 30 : 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  color: archive.tint(0.12),
                  border: Border.all(color: archive.tint(0.25)),
                ),
                child: Icon(
                  icon,
                  size: compact ? 16 : 18,
                  color: archive.accent,
                ),
              ),
              SizedBox(width: compact ? 10 : 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: compact ? texts.titleMedium : texts.titleLarge,
                    ),
                    const SizedBox(height: 2),
                    Text(subtitle, style: texts.bodySmall),
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 12), trailing!],
            ],
          ),
          SizedBox(height: compact ? 12 : 18),
          child,
        ],
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.title,
    required this.desc,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String desc;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    return Opacity(
      opacity: enabled ? 1 : 0.55,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: context.texts.titleSmall),
                const SizedBox(height: 3),
                Text(
                  desc,
                  style: context.texts.bodySmall?.copyWith(height: 1.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 20),
          ArchiveSwitch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _ThemeTile extends StatefulWidget {
  const _ThemeTile({
    required this.accent,
    required this.selected,
    required this.onTap,
  });

  final AccentTheme accent;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_ThemeTile> createState() => _ThemeTileState();
}

class _ThemeTileState extends State<_ThemeTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final accent = widget.accent;
    final selected = widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          width: 168,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            gradient: selected
                ? LinearGradient(
                    colors: [
                      accent.accent.withValues(alpha: 0.16),
                      accent.accent2.withValues(alpha: 0.04),
                    ],
                  )
                : null,
            color: selected
                ? null
                : (_hover
                      ? Colors.white.withValues(alpha: 0.05)
                      : Colors.white.withValues(alpha: 0.025)),
            border: Border.all(
              color: selected
                  ? accent.accent.withValues(alpha: 0.7)
                  : (_hover ? archive.lineStrong : archive.line),
            ),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: accent.accent.withValues(alpha: 0.22),
                      blurRadius: 22,
                      offset: const Offset(0, 8),
                      spreadRadius: -8,
                    ),
                  ]
                : null,
          ),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: accent.gradient,
                  boxShadow: [
                    BoxShadow(
                      color: accent.accent.withValues(alpha: 0.4),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                      spreadRadius: -3,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      accent.label,
                      style: texts.titleSmall?.copyWith(color: archive.text),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      accent.id,
                      style: archiveMonoStyle(
                        size: 10.5,
                        color: archive.textFaint,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected)
                Icon(
                  Symbols.check_circle_rounded,
                  size: 18,
                  color: accent.accent,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 96,
          child: Text(
            label,
            style: context.texts.bodySmall?.copyWith(
              color: ArchiveColors.textFaint,
            ),
          ),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: archiveMonoStyle(size: 11.5, color: ArchiveColors.textDim),
          ),
        ),
      ],
    );
  }
}
