import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../core/ui_prefs.dart';
import '../../state/embedded_player_provider.dart';
import '../../state/ui_prefs_provider.dart';
import '../../theme/archive_theme.dart';
import 'archive_chip.dart';
import 'archive_controls.dart';
import 'archive_dialog.dart';

SliderThemeData playerSliderTheme(ArchivePalette archive) => SliderThemeData(
  trackHeight: 8,
  activeTrackColor: archive.accent,
  inactiveTrackColor: Colors.white.withValues(alpha: 0.22),
  thumbColor: archive.accent,
  overlayColor: archive.accent.withValues(alpha: 0.18),
  thumbShape: const RoundSliderThumbShape(
    enabledThumbRadius: 9.5,
    disabledThumbRadius: 9.5,
    elevation: 2,
    pressedElevation: 5,
  ),
  overlayShape: const RoundSliderOverlayShape(overlayRadius: 22),
);

Future<void> showPlayerQualityDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _QualityDialog());

class _QualityDialog extends ConsumerWidget {
  const _QualityDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final texts = context.texts;
    final prefs = ref.watch(uiPrefsProvider);
    final prefsNotifier = ref.read(uiPrefsProvider.notifier);

    void apply({Anime4kMode? mode, Anime4kShaderKind? shader}) {
      prefsNotifier.setAnime4k(mode: mode, shader: shader);
      unawaited(
        ref.read(embeddedPlayerProvider.notifier).applyCurrentShaders(),
      );
    }

    return ArchiveDialog(
      eyebrow: 'ANIME4K',
      title: '画质与超分',
      subtitle: '随包内置 Anime4K 着色器；切换后立即应用到当前播放，不重启播放器。',
      width: 560,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          ArchiveButton(
            label: '完成',
            variant: ArchiveButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('画质档', style: texts.titleSmall),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final mode in Anime4kMode.values)
                  ArchiveChip(
                    label: mode.label,
                    selected: prefs.anime4kMode == mode,
                    onTap: () => apply(mode: mode),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              prefs.anime4kMode.description,
              style: texts.bodySmall?.copyWith(height: 1.5),
            ),
            const SizedBox(height: 20),
            Text('着色器类型', style: texts.titleSmall),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final kind in Anime4kShaderKind.values)
                  ArchiveChip(
                    label: kind.label,
                    selected: prefs.anime4kShader == kind,
                    onTap: () => apply(shader: kind),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              prefs.anime4kShader.description,
              style: texts.bodySmall?.copyWith(height: 1.5),
            ),
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: archive.tint(0.06),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: archive.tint(0.22)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Symbols.info_rounded, size: 16, color: archive.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '效率档使用 S/M 模型，质量档使用 VL 模型（更吃显卡）。'
                      '首次启用某个档位时显卡需要编译着色器，可能短暂停顿 1–3 秒，之后切换会更快。'
                      '若仍持续掉帧，请优先切到「效率档」；双显卡笔记本可在 Windows 图形设置中把本程序设为「高性能」。',
                      style: texts.bodySmall?.copyWith(height: 1.55),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showPlayerSpeedDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _SpeedDialog());

class _SpeedDialog extends ConsumerWidget {
  const _SpeedDialog();

  static const List<double> _speeds = [
    0.25,
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
    2.5,
    3.0,
    3.5,
    4.0,
  ];

  static String _label(double speed) {
    final oneDecimal = ((speed * 10) - (speed * 10).round()).abs() < 1e-9;
    return '${speed.toStringAsFixed(oneDecimal ? 1 : 2)}×';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final texts = context.texts;
    final rate = ref.watch(embeddedPlayerProvider.select((s) => s.rate));
    final notifier = ref.read(embeddedPlayerProvider.notifier);
    return ArchiveDialog(
      eyebrow: 'PLAYBACK SPEED',
      title: '播放倍速',
      width: 460,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          ArchiveButton(
            label: '完成',
            variant: ArchiveButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('选择播放速度（0.25–4×）', style: texts.bodySmall),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final speed in _speeds)
                ArchiveChip(
                  label: _label(speed),
                  selected: (rate - speed).abs() < 0.001,
                  onTap: () => unawaited(notifier.setRate(speed)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> showPlayerTracksDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _TracksDialog());

class _TracksDialog extends ConsumerWidget {
  const _TracksDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final texts = context.texts;
    final state = ref.watch(embeddedPlayerProvider);
    final notifier = ref.read(embeddedPlayerProvider.notifier);
    final delayMs = state.subtitleDelay.inMilliseconds;

    return ArchiveDialog(
      eyebrow: 'TRACKS',
      title: '音轨与字幕',
      subtitle: '切换音轨/字幕轨，微调字幕延迟（mpv sub-delay）。',
      width: 580,
      maxHeight: 640,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          ArchiveButton(
            label: '完成',
            variant: ArchiveButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('音轨', style: texts.titleSmall),
            const SizedBox(height: 10),
            if (state.audioTracks.isEmpty)
              Text('当前没有可选音轨', style: texts.bodySmall)
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final t in state.audioTracks)
                    ArchiveChip(
                      label: t.displayName,
                      selected: state.currentAudioId == t.id,
                      onTap: () => unawaited(notifier.setAudioTrack(t.id)),
                    ),
                ],
              ),
            const SizedBox(height: 20),
            Text('字幕', style: texts.titleSmall),
            const SizedBox(height: 10),
            if (state.subtitleTracks.isEmpty)
              Text('当前没有可选字幕轨', style: texts.bodySmall)
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final t in state.subtitleTracks)
                    ArchiveChip(
                      label: t.displayName,
                      selected: state.currentSubtitleId == t.id,
                      onTap: () => unawaited(notifier.setSubtitleTrack(t.id)),
                    ),
                ],
              ),
            const SizedBox(height: 20),
            Text('字幕延迟', style: texts.titleSmall),
            const SizedBox(height: 10),
            Row(
              children: [
                ArchiveButton(
                  label: '−0.1s',
                  dense: true,
                  onPressed: () => unawaited(
                    notifier.setSubtitleDelay(
                      state.subtitleDelay - const Duration(milliseconds: 100),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  constraints: const BoxConstraints(minWidth: 84),
                  alignment: Alignment.center,
                  child: Text(
                    '${delayMs >= 0 ? '+' : ''}${(delayMs / 1000).toStringAsFixed(1)} s',
                    style: archiveMonoStyle(size: 13),
                  ),
                ),
                const SizedBox(width: 8),
                ArchiveButton(
                  label: '+0.1s',
                  dense: true,
                  onPressed: () => unawaited(
                    notifier.setSubtitleDelay(
                      state.subtitleDelay + const Duration(milliseconds: 100),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ArchiveButton(
                  label: '归零',
                  dense: true,
                  variant: ArchiveButtonVariant.ghost,
                  onPressed: delayMs == 0
                      ? null
                      : () =>
                            unawaited(notifier.setSubtitleDelay(Duration.zero)),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Align(
              alignment: Alignment.centerLeft,
              child: ArchiveButton(
                label: '字幕样式与特效…',
                icon: Symbols.subtitles_gear_rounded,
                dense: true,
                onPressed: () => showPlayerSubtitleSettingsDialog(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showPlayerSubtitleSettingsDialog(BuildContext context) =>
    showDialog<void>(
      context: context,
      builder: (_) => const _SubtitleSettingsDialog(),
    );

class _SubtitleFontOption {
  const _SubtitleFontOption(this.family, this.label);
  final String family;
  final String label;
}

class _SubtitleColorOption {
  const _SubtitleColorOption(this.hex, this.label);
  final String hex;
  final String label;
  Color get color => Color(0xFF000000 | int.parse(hex, radix: 16));
}

const List<_SubtitleFontOption> _kSubtitleFonts = [
  _SubtitleFontOption('LXGW WenKai Mono', '霞鹜文楷 Mono'),
  _SubtitleFontOption('Microsoft YaHei', '微软雅黑'),
  _SubtitleFontOption('SimHei', '黑体'),
  _SubtitleFontOption('SimSun', '宋体'),
  _SubtitleFontOption('KaiTi', '楷体'),
];

const List<_SubtitleColorOption> _kSubtitleColors = [
  _SubtitleColorOption('FFD766', '暖金（mpv-lazy 默认）'),
  _SubtitleColorOption('FFFFFF', '纯白'),
  _SubtitleColorOption('FFF275', '明黄'),
  _SubtitleColorOption('7CF5FF', '冰蓝'),
  _SubtitleColorOption('FF8FA3', '樱粉'),
  _SubtitleColorOption('B8F27C', '青柠'),
  _SubtitleColorOption('FFB86B', '琥珀'),
  _SubtitleColorOption('E6D6FF', '淡紫'),
];

const List<_SubtitleColorOption> _kSubtitleOutlineColors = [
  _SubtitleColorOption('000000', '黑色'),
  _SubtitleColorOption('FFFFFF', '白色'),
  _SubtitleColorOption('3B2A1A', '深棕'),
  _SubtitleColorOption('1A2B4A', '深蓝'),
];

class _ColorSwatches extends StatelessWidget {
  const _ColorSwatches({
    required this.groupKey,
    required this.options,
    required this.selectedHex,
    required this.onSelected,
  });

  final String groupKey;
  final List<_SubtitleColorOption> options;
  final String selectedHex;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final option in options)
          Tooltip(
            message: option.label,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: ValueKey('$groupKey-${option.hex}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => onSelected(option.hex),
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: option.color,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selectedHex == option.hex
                          ? archive.accent
                          : Colors.white.withValues(alpha: 0.28),
                      width: selectedHex == option.hex ? 3 : 1,
                    ),
                    boxShadow: selectedHex == option.hex
                        ? [
                            BoxShadow(
                              color: archive.accent.withValues(alpha: 0.35),
                              blurRadius: 8,
                            ),
                          ]
                        : null,
                  ),
                  child: selectedHex == option.hex
                      ? Icon(
                          Symbols.check_rounded,
                          size: 17,
                          color:
                              option.hex == 'FFFFFF' ||
                                  option.hex == 'FFD766' ||
                                  option.hex == 'FFF275' ||
                                  option.hex == '7CF5FF' ||
                                  option.hex == 'FF8FA3' ||
                                  option.hex == 'B8F27C' ||
                                  option.hex == 'FFB86B' ||
                                  option.hex == 'E6D6FF'
                              ? Colors.black87
                              : Colors.white,
                        )
                      : null,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _SubtitleSettingsDialog extends ConsumerStatefulWidget {
  const _SubtitleSettingsDialog();

  @override
  ConsumerState<_SubtitleSettingsDialog> createState() =>
      _SubtitleSettingsDialogState();
}

class _SubtitleSettingsDialogState
    extends ConsumerState<_SubtitleSettingsDialog> {
  late String _font;
  late double _fontSize;
  late double _scale;
  late String _color;
  late double _outlineSize;
  late String _outlineColor;
  late double _blur;
  late int _marginY;
  late bool _overrideAss;
  late String _autoLoad;

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(uiPrefsProvider);
    _font = prefs.subtitleFont;
    _fontSize = prefs.subtitleFontSize;
    _scale = prefs.subtitleScale;
    _color = prefs.subtitleColor;
    _outlineSize = prefs.subtitleOutlineSize;
    _outlineColor = prefs.subtitleOutlineColor;
    _blur = prefs.subtitleBlur;
    _marginY = prefs.subtitleMarginY;
    _overrideAss = prefs.subtitleOverrideAss;
    _autoLoad = prefs.subtitleAutoLoad;
  }

  void _apply() {
    final font = _font.trim().isEmpty ? UiPrefs.defaultSubtitleFont : _font;
    ref
        .read(uiPrefsProvider.notifier)
        .setSubtitleStyle(
          font: font,
          fontSize: _fontSize,
          scale: _scale,
          color: _color,
          outlineSize: _outlineSize,
          outlineColor: _outlineColor,
          blur: _blur,
          marginY: _marginY,
          overrideAss: _overrideAss,
          autoLoad: _autoLoad,
        );
  }

  void _resetDefaults() {
    setState(() {
      _font = UiPrefs.defaultSubtitleFont;
      _fontSize = 55;
      _scale = 1;
      _color = UiPrefs.defaultSubtitleColor;
      _outlineSize = 4;
      _outlineColor = '000000';
      _blur = 1;
      _marginY = 8;
      _overrideAss = false;
      _autoLoad = 'fuzzy';
    });
    _apply();
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    return ArchiveDialog(
      eyebrow: 'SUBTITLES',
      title: '字幕样式与特效',
      subtitle:
          '字幕由 libmpv 原生 libass 渲染：默认保留 ASS 特效字幕的字体、位置、动画、卡拉OK与 AA 特效；'
          '下方样式对普通字幕生效，开启“覆盖 ASS 样式”后才会强制改写特效字幕。',
      width: 620,
      maxHeight: 780,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        children: [
          ArchiveButton(
            label: '恢复 mpv 默认',
            dense: true,
            variant: ArchiveButtonVariant.ghost,
            onPressed: _resetDefaults,
          ),
          const Spacer(),
          ArchiveButton(
            label: '完成',
            variant: ArchiveButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _playerSwitchRow(
              context,
              title: '覆盖 ASS 特效字幕样式',
              desc:
                  '默认关闭：完整显示字幕组自带的字体、字号、位置、动画、卡拉OK与 AA 等特效（与 mpv-lazy 一致）。'
                  '开启后强制使用下方字体、字号、颜色与描边。',
              value: _overrideAss,
              switchKey: const ValueKey('subtitle-ass-override-switch'),
              onChanged: (v) {
                setState(() => _overrideAss = v);
                _apply();
              },
            ),
            const SizedBox(height: 12),
            Divider(height: 1, color: archive.line),
            const SizedBox(height: 14),
            Text('字体', style: texts.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final font in _kSubtitleFonts)
                  ArchiveChip(
                    label: font.label,
                    selected: _font == font.family,
                    onTap: () {
                      setState(() => _font = font.family);
                      _apply();
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            _playerSliderRow(
              context,
              label: '字号',
              valueText: '${_fontSize.round()}',
              value: _fontSize,
              min: 20,
              max: 120,
              divisions: 100,
              onChanged: (v) => setState(() => _fontSize = v),
              onChangeEnd: (_) => _apply(),
            ),
            _playerSliderRow(
              context,
              label: '字幕缩放',
              valueText: '${_scale.toStringAsFixed(2)}×',
              value: _scale,
              min: 0.5,
              max: 2.0,
              divisions: 30,
              onChanged: (v) => setState(() => _scale = v),
              onChangeEnd: (_) => _apply(),
            ),
            Text('字幕颜色', style: texts.titleSmall),
            const SizedBox(height: 8),
            _ColorSwatches(
              groupKey: 'subtitle-color',
              options: _kSubtitleColors,
              selectedHex: _color,
              onSelected: (hex) {
                setState(() => _color = hex);
                _apply();
              },
            ),
            const SizedBox(height: 14),
            _playerSliderRow(
              context,
              label: '描边粗细',
              valueText: _outlineSize.toStringAsFixed(1),
              value: _outlineSize,
              min: 0,
              max: 10,
              divisions: 20,
              onChanged: (v) => setState(() => _outlineSize = v),
              onChangeEnd: (_) => _apply(),
            ),
            Text('描边颜色', style: texts.titleSmall),
            const SizedBox(height: 8),
            _ColorSwatches(
              groupKey: 'subtitle-outline',
              options: _kSubtitleOutlineColors,
              selectedHex: _outlineColor,
              onSelected: (hex) {
                setState(() => _outlineColor = hex);
                _apply();
              },
            ),
            const SizedBox(height: 10),
            _playerSliderRow(
              context,
              label: '描边模糊',
              valueText: _blur.toStringAsFixed(1),
              value: _blur,
              min: 0,
              max: 10,
              divisions: 20,
              onChanged: (v) => setState(() => _blur = v),
              onChangeEnd: (_) => _apply(),
            ),
            _playerSliderRow(
              context,
              label: '底部垂直边距（越大字幕越靠上）',
              valueText: '$_marginY',
              value: _marginY.toDouble(),
              min: 0,
              max: 120,
              divisions: 120,
              onChanged: (v) => setState(() => _marginY = v.round()),
              onChangeEnd: (_) => _apply(),
            ),
            const SizedBox(height: 4),
            Divider(height: 1, color: archive.line),
            const SizedBox(height: 14),
            Text('自动加载外挂字幕', style: texts.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ArchiveChip(
                  label: '模糊匹配（推荐）',
                  selected: _autoLoad == 'fuzzy',
                  onTap: () {
                    setState(() => _autoLoad = 'fuzzy');
                    _apply();
                  },
                ),
                ArchiveChip(
                  label: '仅同名字幕',
                  selected: _autoLoad == 'exact',
                  onTap: () {
                    setState(() => _autoLoad = 'exact');
                    _apply();
                  },
                ),
                ArchiveChip(
                  label: '关闭',
                  selected: _autoLoad == 'no',
                  onTap: () {
                    setState(() => _autoLoad = 'no');
                    _apply();
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '外挂字幕会搜索视频同目录以及 sub/、subtitles/ 子目录；旧 GBK/BIG5 字幕按 GB18030 兼容读取。',
              style: texts.bodySmall?.copyWith(height: 1.5),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _playerSwitchRow(
  BuildContext context, {
  required String title,
  required String desc,
  required bool value,
  required ValueChanged<bool> onChanged,
  Key? switchKey,
}) {
  final texts = context.texts;
  return Row(
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: texts.titleSmall),
            const SizedBox(height: 3),
            Text(desc, style: texts.bodySmall?.copyWith(height: 1.45)),
          ],
        ),
      ),
      const SizedBox(width: 12),
      ArchiveSwitch(key: switchKey, value: value, onChanged: onChanged),
    ],
  );
}

Widget _playerSliderRow(
  BuildContext context, {
  required String label,
  required String valueText,
  required double value,
  required double min,
  required double max,
  int? divisions,
  ValueChanged<double>? onChanged,
  ValueChanged<double>? onChangeEnd,
  Key? sliderKey,
  String? hint,
}) {
  final archive = context.archive;
  final texts = context.texts;
  final compact = MediaQuery.sizeOf(context).shortestSide < 600;
  final enabled = onChanged != null;
  final step = (divisions != null && divisions > 0)
      ? (max - min) / divisions
      : (max - min) / 20.0;

  void nudge(int direction) {
    if (!enabled) return;
    var next = (value + step * direction).clamp(min, max).toDouble();
    if (divisions != null && divisions > 0) {
      final steps = ((next - min) / (max - min) * divisions).round();
      next = (min + steps * (max - min) / divisions).clamp(min, max).toDouble();
    }
    onChanged(next);
    onChangeEnd?.call(next);
  }

  final slider = SliderTheme(
    data: playerSliderTheme(archive),
    child: Slider(
      key: sliderKey,
      value: value.clamp(min, max).toDouble(),
      min: min,
      max: max,
      divisions: divisions,
      onChanged: onChanged,
      onChangeEnd: onChangeEnd,
    ),
  );

  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(label, style: texts.titleSmall)),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: archive.line),
              ),
              child: Text(valueText, style: archiveMonoStyle(size: 12)),
            ),
          ],
        ),
        if (compact)
          Row(
            children: [
              ArchiveIconButton(
                icon: Symbols.remove_rounded,
                tooltip: '减小$label',
                size: 40,
                iconSize: 20,
                onPressed: enabled ? () => nudge(-1) : null,
              ),
              Expanded(child: slider),
              ArchiveIconButton(
                icon: Symbols.add_rounded,
                tooltip: '增大$label',
                size: 40,
                iconSize: 20,
                onPressed: enabled ? () => nudge(1) : null,
              ),
            ],
          )
        else
          slider,
        if (hint != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              hint,
              style: texts.bodySmall?.copyWith(
                color: archive.textDim,
                height: 1.4,
              ),
            ),
          ),
      ],
    ),
  );
}

Future<void> showPlayerDanmakuSettingsDialog(BuildContext context) =>
    showDialog<void>(
      context: context,
      builder: (_) => const _DanmakuSettingsDialog(),
    );

class _DanmakuSettingsDialog extends ConsumerStatefulWidget {
  const _DanmakuSettingsDialog();

  @override
  ConsumerState<_DanmakuSettingsDialog> createState() =>
      _DanmakuSettingsDialogState();
}

class _DanmakuSettingsDialogState
    extends ConsumerState<_DanmakuSettingsDialog> {
  static const List<(String, int)> _weightOptions = [
    ('细体', 2),
    ('常规', 3),
    ('中等', 4),
    ('半粗', 5),
    ('粗体', 6),
    ('特粗', 8),
  ];

  late bool _enabled;
  late double _opacity;
  late double _fontSize;
  late double _area;
  late double _speed;
  late double _staticDuration;
  late double _lineHeight;
  late bool _stroke;
  late double _strokeWidth;
  late int _fontWeight;
  late bool _scroll;
  late bool _top;
  late bool _bottom;
  late bool _special;
  late bool _followSpeed;
  late bool _massive;
  late bool _safeArea;
  late double _timeOffset;
  late double _marginTop;
  late double _marginBottom;
  late final TextEditingController _words;
  late final TextEditingController _regex;

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(uiPrefsProvider);
    _enabled = prefs.danmakuEnabled;
    _opacity = prefs.danmakuOpacity;
    _fontSize = prefs.danmakuFontSize;
    _area = prefs.danmakuArea;
    _speed = prefs.danmakuSpeed;
    _staticDuration = prefs.danmakuStaticDuration;
    _lineHeight = prefs.danmakuLineHeight;
    _stroke = prefs.danmakuStroke;
    _strokeWidth = prefs.danmakuStrokeWidth;
    _fontWeight = prefs.danmakuFontWeight;
    _scroll = prefs.danmakuScroll;
    _top = prefs.danmakuTop;
    _bottom = prefs.danmakuBottom;
    _special = prefs.danmakuSpecial;
    _followSpeed = prefs.danmakuFollowSpeed;
    _massive = prefs.danmakuMassive;
    _safeArea = prefs.danmakuSafeArea;
    _timeOffset = prefs.danmakuTimeOffset;
    _marginTop = prefs.danmakuMarginTop;
    _marginBottom = prefs.danmakuMarginBottom;
    _words = TextEditingController(text: prefs.danmakuBlockWords.join('\n'));
    _regex = TextEditingController(text: prefs.danmakuBlockRegex.join('\n'));
  }

  @override
  void dispose() {
    _words.dispose();
    _regex.dispose();
    super.dispose();
  }

  static List<String> _splitLines(String text) => text
      .split(RegExp(r'[\n,，;；]+'))
      .map((w) => w.trim())
      .where((w) => w.isNotEmpty)
      .toList();

  void _save() {
    ref
        .read(uiPrefsProvider.notifier)
        .setDanmakuStyle(
          enabled: _enabled,
          opacity: _opacity,
          fontSize: _fontSize,
          area: _area,
          speed: _speed,
          blockWords: _splitLines(_words.text),
          blockRegex: _splitLines(_regex.text),
          scroll: _scroll,
          top: _top,
          bottom: _bottom,
          special: _special,
          stroke: _stroke,
          strokeWidth: _strokeWidth,
          fontWeight: _fontWeight,
          lineHeight: _lineHeight,
          staticDuration: _staticDuration,
          followSpeed: _followSpeed,
          massive: _massive,
          safeArea: _safeArea,
          timeOffset: _timeOffset,
          marginTop: _marginTop,
          marginBottom: _marginBottom,
        );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    final playerState = ref.watch(embeddedPlayerProvider);
    final statusText = switch (playerState.danmakuStatus) {
      'ready' => '本集已加载 ${playerState.danmaku.length} 条弹幕',
      'loading' => '正在加载本集弹幕…',
      'empty' => playerState.danmakuMessage ?? '本集暂无弹幕',
      'error' => '弹幕暂不可用：${playerState.danmakuMessage ?? '网络异常'}',
      'disabled' => '弹幕已关闭',
      _ => '打开剧集后自动加载弹幕',
    };
    return ArchiveDialog(
      eyebrow: 'DANMAKU',
      title: '弹幕设置',
      subtitle: '配置弹弹play账号后优先获取完整弹弹play弹幕；未配置或失败时使用主接口与 5dm / Animeko 直连兜底，结果缓存在本地 data/danmaku/。',
      width: 640,
      maxHeight: 780,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        children: [
          Expanded(
            child: Text(
              statusText,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: texts.bodySmall?.copyWith(
                color: playerState.danmakuStatus == 'error'
                    ? archive.warn
                    : archive.textFaint,
              ),
            ),
          ),
          const SizedBox(width: 12),
          ArchiveButton(
            label: '取消',
            variant: ArchiveButtonVariant.ghost,
            onPressed: () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: 8),
          ArchiveButton(
            label: '保存',
            variant: ArchiveButtonVariant.primary,
            onPressed: _save,
          ),
        ],
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _playerSwitchRow(
              context,
              title: '启用弹幕',
              desc: '关闭后仅隐藏弹幕层，不影响弹幕缓存与播放。',
              value: _enabled,
              switchKey: const ValueKey('danmaku-enabled-switch'),
              onChanged: (v) => setState(() => _enabled = v),
            ),
            const SizedBox(height: 12),
            Divider(height: 1, color: archive.line),
            const SizedBox(height: 14),
            Text('弹幕类型', style: texts.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ArchiveChip(
                  label: '滚动',
                  selected: _scroll,
                  onTap: () => setState(() => _scroll = !_scroll),
                ),
                ArchiveChip(
                  label: '顶部',
                  selected: _top,
                  onTap: () => setState(() => _top = !_top),
                ),
                ArchiveChip(
                  label: '底部',
                  selected: _bottom,
                  onTap: () => setState(() => _bottom = !_bottom),
                ),
                ArchiveChip(
                  label: '特殊特效',
                  selected: _special,
                  onTap: () => setState(() => _special = !_special),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text('外观', style: texts.titleSmall),
            const SizedBox(height: 6),
            _playerSliderRow(
              context,
              label: '透明度',
              valueText: '${(_opacity * 100).round()}%',
              value: _opacity,
              min: 0.1,
              max: 1.0,
              divisions: 18,
              onChanged: (v) => setState(() => _opacity = v),
            ),
            _playerSliderRow(
              context,
              label: '字号',
              valueText: '${_fontSize.round()}',
              value: _fontSize,
              min: 10,
              max: 48,
              divisions: 38,
              onChanged: (v) => setState(() => _fontSize = v),
            ),
            _playerSliderRow(
              context,
              label: '每行间距',
              valueText: '${_lineHeight.toStringAsFixed(1)}×',
              value: _lineHeight,
              min: 1.0,
              max: 3.0,
              divisions: 20,
              sliderKey: const ValueKey('danmaku-line-height'),
              hint: '控制弹幕每一行占用的垂直间距，数值越大行与行越宽松。',
              onChanged: (v) => setState(() => _lineHeight = v),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final preset in const [
                  (1.2, '紧凑'),
                  (1.5, '标准'),
                  (1.8, '宽松'),
                  (2.2, '很宽'),
                ])
                  ArchiveChip(
                    key: ValueKey(
                      'danmaku-line-preset-${(preset.$1 * 10).round()}',
                    ),
                    label: '${preset.$2} ${preset.$1.toStringAsFixed(1)}×',
                    selected: (_lineHeight - preset.$1).abs() < 0.01,
                    onTap: () => setState(() => _lineHeight = preset.$1),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Text('字重', style: texts.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final option in _weightOptions)
                  ArchiveChip(
                    label: option.$1,
                    selected: _fontWeight == option.$2,
                    onTap: () => setState(() => _fontWeight = option.$2),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            _playerSwitchRow(
              context,
              title: '弹幕描边',
              desc: '给弹幕文字加黑色描边，在亮色画面上更清晰。',
              value: _stroke,
              switchKey: const ValueKey('danmaku-stroke-switch'),
              onChanged: (v) => setState(() => _stroke = v),
            ),
            _playerSliderRow(
              context,
              label: '描边粗细',
              valueText: _stroke ? _strokeWidth.toStringAsFixed(1) : '关闭',
              value: _strokeWidth,
              min: 0.5,
              max: 5.0,
              divisions: 45,
              onChanged: _stroke
                  ? (v) => setState(() => _strokeWidth = v)
                  : null,
            ),
            _playerSliderRow(
              context,
              label: '显示区域',
              valueText: '${(_area * 100).round()}%',
              value: _area,
              min: 0.1,
              max: 1.0,
              divisions: 18,
              onChanged: (v) => setState(() => _area = v),
            ),
            const SizedBox(height: 4),
            Text('边距', style: texts.titleSmall),
            const SizedBox(height: 2),
            Text(
              '整体留出画面顶部/底部的空白区域，避免弹幕被顶栏或字幕挡住。',
              style: texts.bodySmall?.copyWith(height: 1.45),
            ),
            const SizedBox(height: 8),
            _playerSliderRow(
              context,
              label: '顶部边距',
              valueText: '${_marginTop.round()} px',
              value: _marginTop,
              min: 0,
              max: 300,
              divisions: 60,
              sliderKey: const ValueKey('danmaku-margin-top'),
              onChanged: (v) => setState(() => _marginTop = v),
            ),
            _playerSliderRow(
              context,
              label: '底部边距',
              valueText: '${_marginBottom.round()} px',
              value: _marginBottom,
              min: 0,
              max: 300,
              divisions: 60,
              sliderKey: const ValueKey('danmaku-margin-bottom'),
              onChanged: (v) => setState(() => _marginBottom = v),
            ),
            const SizedBox(height: 4),
            Divider(height: 1, color: archive.line),
            const SizedBox(height: 14),
            Text('运动与时间', style: texts.titleSmall),
            const SizedBox(height: 6),
            _playerSliderRow(
              context,
              label: '滚动时长（越小越快）',
              valueText: '${_speed.toStringAsFixed(1)} s',
              value: _speed,
              min: 2,
              max: 20,
              divisions: 36,
              onChanged: (v) => setState(() => _speed = v),
            ),
            _playerSliderRow(
              context,
              label: '顶部/底部停留时长',
              valueText: '${_staticDuration.toStringAsFixed(1)} s',
              value: _staticDuration,
              min: 1,
              max: 15,
              divisions: 28,
              onChanged: (v) => setState(() => _staticDuration = v),
            ),
            _playerSliderRow(
              context,
              label: '时间校准（正数延后）',
              valueText:
                  '${_timeOffset >= 0 ? '+' : ''}${_timeOffset.toStringAsFixed(1)} s',
              value: _timeOffset,
              min: -10,
              max: 10,
              divisions: 40,
              onChanged: (v) => setState(() => _timeOffset = v),
            ),
            _playerSwitchRow(
              context,
              title: '跟随视频倍速',
              desc: '倍速播放时弹幕滚动与停留时间同步缩放，保持与画面同步。',
              value: _followSpeed,
              switchKey: const ValueKey('danmaku-follow-speed-switch'),
              onChanged: (v) => setState(() => _followSpeed = v),
            ),
            const SizedBox(height: 10),
            _playerSwitchRow(
              context,
              title: '海量弹幕模式',
              desc: '弹幕轨道占满时允许叠加显示，适合高密度弹幕场景。',
              value: _massive,
              switchKey: const ValueKey('danmaku-massive-switch'),
              onChanged: (v) => setState(() => _massive = v),
            ),
            const SizedBox(height: 10),
            _playerSwitchRow(
              context,
              title: '为底部字幕预留空间',
              desc: '底部固定弹幕避开字幕区域，避免与字幕重叠。',
              value: _safeArea,
              switchKey: const ValueKey('danmaku-safe-area-switch'),
              onChanged: (v) => setState(() => _safeArea = v),
            ),
            const SizedBox(height: 12),
            Divider(height: 1, color: archive.line),
            const SizedBox(height: 14),
            Text('屏蔽规则', style: texts.titleSmall),
            const SizedBox(height: 8),
            Text('屏蔽词：包含关键词的弹幕会被隐藏；每行一个，或用逗号分隔。', style: texts.bodySmall),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('danmaku-block-words'),
              controller: _words,
              maxLines: 3,
              style: const TextStyle(fontSize: 13.5),
              decoration: const InputDecoration(hintText: '例如：剧透\n广告'),
            ),
            const SizedBox(height: 12),
            Text('正则屏蔽：每行一条正则表达式（忽略大小写），非法表达式会被忽略。', style: texts.bodySmall),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('danmaku-block-regex'),
              controller: _regex,
              maxLines: 2,
              style: const TextStyle(fontSize: 13.5),
              decoration: const InputDecoration(
                hintText: '例如：^\\[.*\\]\$ 或 广告|刷屏',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showPlayerOpSkipDialog(BuildContext context) => showDialog<void>(
  context: context,
  builder: (_) => const _OpSkipSettingsDialog(),
);

class _OpSkipSettingsDialog extends ConsumerStatefulWidget {
  const _OpSkipSettingsDialog();

  @override
  ConsumerState<_OpSkipSettingsDialog> createState() =>
      _OpSkipSettingsDialogState();
}

class _OpSkipSettingsDialogState extends ConsumerState<_OpSkipSettingsDialog> {
  static const List<int> _presets = [60, 75, 90, 105, 120, 150];

  late int _seconds;

  @override
  void initState() {
    super.initState();
    _seconds = ref.read(uiPrefsProvider).opSkipSeconds;
  }

  void _save() {
    ref.read(uiPrefsProvider.notifier).setOpSkipSeconds(_seconds);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final texts = context.texts;
    return ArchiveDialog(
      eyebrow: 'SKIP INTRO',
      title: '跳过 OP 设置',
      subtitle: '点击播放页「跳 OP」按钮时，从当前播放位置向后跳过设置的时长。',
      width: 520,
      maxHeight: 560,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          ArchiveButton(
            label: '取消',
            variant: ArchiveButtonVariant.ghost,
            onPressed: () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: 8),
          ArchiveButton(
            label: '保存',
            variant: ArchiveButtonVariant.primary,
            onPressed: _save,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('跳过时长', style: texts.titleSmall)),
              Text(
                '${fmtTime(_seconds)} · $_seconds 秒',
                style: archiveMonoStyle(size: 13, color: archive.accent),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SliderTheme(
            data: playerSliderTheme(archive),
            child: Slider(
              key: const ValueKey('op-skip-slider'),
              value: _seconds.clamp(5, 600).toDouble(),
              min: 5,
              max: 600,
              divisions: 119,
              onChanged: (v) => setState(() => _seconds = v.round()),
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final preset in _presets)
                ArchiveChip(
                  label: '$preset 秒',
                  selected: _seconds == preset,
                  onTap: () => setState(() => _seconds = preset),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '范围 5–600 秒，每 5 秒一档。也可以直接在播放页右键「跳 OP」按钮打开此面板。',
            style: texts.bodySmall?.copyWith(height: 1.5),
          ),
        ],
      ),
    );
  }
}

Future<void> showPlayerChaptersDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _ChaptersDialog());

class _ChaptersDialog extends ConsumerWidget {
  const _ChaptersDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final texts = context.texts;
    final state = ref.watch(embeddedPlayerProvider);
    final chapters = state.chapters;
    final position = state.position;
    var currentIndex = -1;
    for (var i = 0; i < chapters.length; i++) {
      if (chapters[i].start <= position) {
        currentIndex = i;
      } else {
        break;
      }
    }
    return ArchiveDialog(
      eyebrow: 'CHAPTERS',
      title: '章节',
      subtitle: chapters.isEmpty
          ? '当前视频没有内嵌章节。'
          : '共 ${chapters.length} 个章节 · 点击任意章节可精准跳转到起始位置',
      width: 560,
      maxHeight: 640,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          ArchiveButton(
            label: '关闭',
            variant: ArchiveButtonVariant.ghost,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: chapters.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Text(
                '这个视频文件没有章节信息。带章节的 MKV/MP4 会自动在进度条上显示分段，并在这里列出可跳转的章节。',
                style: texts.bodySmall?.copyWith(height: 1.6),
              ),
            )
          : ListView.builder(
              shrinkWrap: true,
              itemCount: chapters.length,
              itemBuilder: (context, index) {
                final chapter = chapters[index];
                return _ChapterTile(
                  index: index,
                  title: chapter.displayTitle,
                  start: chapter.start,
                  current: index == currentIndex,
                  onTap: () {
                    unawaited(
                      ref
                          .read(embeddedPlayerProvider.notifier)
                          .seek(chapter.start),
                    );
                    Navigator.of(context).pop();
                  },
                );
              },
            ),
    );
  }
}

class _ChapterTile extends StatefulWidget {
  const _ChapterTile({
    required this.index,
    required this.title,
    required this.start,
    required this.current,
    required this.onTap,
  });

  final int index;
  final String title;
  final Duration start;
  final bool current;
  final VoidCallback onTap;

  @override
  State<_ChapterTile> createState() => _ChapterTileState();
}

class _ChapterTileState extends State<_ChapterTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    final current = widget.current;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            gradient: current
                ? LinearGradient(
                    colors: [archive.tint(0.22), archive.tint(0.05)],
                  )
                : null,
            color: current
                ? null
                : (_hover
                      ? Colors.white.withValues(alpha: 0.06)
                      : Colors.white.withValues(alpha: 0.025)),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: current
                  ? archive.tint(0.4)
                  : Colors.white.withValues(alpha: 0.07),
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 30,
                child: Text(
                  '#${(widget.index + 1).toString().padLeft(2, '0')}',
                  style: archiveMonoStyle(
                    size: 11,
                    color: current ? archive.accent : archive.textFaint,
                  ),
                ),
              ),
              _ChapterTime(time: widget.start),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: ArchiveFonts.sans,
                    fontFamilyFallback: ArchiveFonts.sansFallback,
                    fontSize: 13.5,
                    fontWeight: current ? FontWeight.w600 : FontWeight.w500,
                    color: current ? archive.text : archive.textDim,
                  ),
                ),
              ),
              if (current) ...[
                const SizedBox(width: 8),
                ArchivePill('播放中', icon: Symbols.graphic_eq_rounded),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ChapterTime extends StatelessWidget {
  const _ChapterTime({required this.time});

  final Duration time;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Text(
      fmtTime(time.inSeconds),
      style: archiveMonoStyle(size: 11.5, color: archive.textDim),
    );
  }
}

Future<void> showPlayerGestureSettingsDialog(BuildContext context) =>
    showDialog<void>(
      context: context,
      builder: (_) => const _GestureSettingsDialog(),
    );

class _GestureSettingsDialog extends ConsumerWidget {
  const _GestureSettingsDialog();

  static const List<int> _seekPresets = [5, 10, 15];
  static const List<int> _areaPresets = [25, 30, 35];
  static const List<double> _holdPresets = [2.0, 3.0, 4.0];
  static const List<int> _swipePresets = [90, 180, 300];

  static String _rateLabel(double value) => '${value.toStringAsFixed(1)}×';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final texts = context.texts;
    final prefs = ref.watch(uiPrefsProvider);
    final notifier = ref.read(uiPrefsProvider.notifier);

    Widget heading(String title, String hint) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: texts.titleSmall),
          const SizedBox(height: 2),
          Text(
            hint,
            style: texts.bodySmall?.copyWith(
              color: archive.textDim,
              height: 1.4,
            ),
          ),
        ],
      ),
    );

    Widget switchRow(
      String label,
      String subtitle,
      bool value,
      ValueChanged<bool> onChanged, {
      Key? switchKey,
    }) => Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: archive.line),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: texts.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: texts.bodySmall?.copyWith(color: archive.textDim),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          ArchiveSwitch(key: switchKey, value: value, onChanged: onChanged),
        ],
      ),
    );

    return ArchiveDialog(
      eyebrow: 'GESTURES',
      title: '手势与控制',
      subtitle: '按习惯调整播放页触摸手势；修改立即生效并保存到偏好设置。',
      width: 580,
      maxHeight: 660,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          ArchiveButton(
            label: '完成',
            variant: ArchiveButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            heading('双击快进秒数', '双击左侧/右侧跳转；连点可累加（例如 10 秒档连点 3 下 = 共 20 秒）。'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in _seekPresets)
                  ArchiveChip(
                    key: ValueKey('gesture-seek-$s'),
                    label: '$s 秒',
                    selected: prefs.doubleTapSeekSeconds == s,
                    onTap: () =>
                        notifier.setPlayerGestures(doubleTapSeekSeconds: s),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            heading('双击判定区域', '屏幕两侧各占多大比例算「快进/快退区」，中间为双击暂停。'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final p in _areaPresets)
                  ArchiveChip(
                    key: ValueKey('gesture-area-$p'),
                    label: '$p%',
                    selected: prefs.doubleTapAreaPercent == p,
                    onTap: () =>
                        notifier.setPlayerGestures(doubleTapAreaPercent: p),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            heading('长按临时倍速', '长按画面立即切换到该倍速；按住时上下拖动可继续连续调速，松手恢复。'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final r in _holdPresets)
                  ArchiveChip(
                    key: ValueKey('gesture-hold-${r.toStringAsFixed(0)}'),
                    label: _rateLabel(r),
                    selected: (prefs.holdSpeedRate - r).abs() < 0.01,
                    onTap: () => notifier.setPlayerGestures(holdSpeedRate: r),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            heading('横滑调进度一屏时长', '在画面上左右拖动，划满一屏宽度对应的跳转秒数。'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in _swipePresets)
                  ArchiveChip(
                    key: ValueKey('gesture-swipe-$s'),
                    label: '$s 秒',
                    selected: prefs.gestureSeekSwipeSeconds == s,
                    onTap: () =>
                        notifier.setPlayerGestures(gestureSeekSwipeSeconds: s),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            heading('手势开关', '按需开关每一项；关闭后对应手势不会触发，硬件音量键与底栏控制不受影响。'),
            switchRow(
              '双击/连点左右快进快退',
              '在左/右判定区双击或连续点击跳转进度',
              prefs.gestureDoubleTapSeek,
              (v) => notifier.setPlayerGestures(gestureDoubleTapSeek: v),
              switchKey: const ValueKey('gesture-switch-dtap-seek'),
            ),
            switchRow(
              '双击中间暂停/继续',
              '在屏幕中间区域双击切换播放与暂停',
              prefs.gestureDoubleTapPlay,
              (v) => notifier.setPlayerGestures(gestureDoubleTapPlay: v),
              switchKey: const ValueKey('gesture-switch-dtap-play'),
            ),
            switchRow(
              '横向滑动调进度',
              '左右拖动预览并跳转进度（松手生效）',
              prefs.gestureSwipeSeek,
              (v) => notifier.setPlayerGestures(gestureSwipeSeek: v),
              switchKey: const ValueKey('gesture-switch-swipe'),
            ),
            switchRow(
              '左半屏上下滑调亮度',
              '调用手机系统窗口原生亮度，不再叠加软件黑色遮罩',
              prefs.gestureBrightness,
              (v) => notifier.setPlayerGestures(gestureBrightness: v),
              switchKey: const ValueKey('gesture-switch-brightness'),
            ),
            switchRow(
              '右半屏上下滑调音量',
              '调用手机系统媒体音量（显示系统音量条）',
              prefs.gestureVolume,
              (v) => notifier.setPlayerGestures(gestureVolume: v),
              switchKey: const ValueKey('gesture-switch-volume'),
            ),
            switchRow(
              '交换音量/亮度左右位置',
              '默认左亮度、右音量；开启后左音量、右亮度',
              prefs.gestureSwapVolumeBrightness,
              (v) => notifier.setPlayerGestures(gestureSwapVolumeBrightness: v),
              switchKey: const ValueKey('gesture-switch-swap'),
            ),
            switchRow(
              '双指缩放画面',
              '在画面上双指捏合缩放画面，可在「画面缩放」中重置',
              prefs.gesturePinchZoom,
              (v) => notifier.setPlayerGestures(gesturePinchZoom: v),
              switchKey: const ValueKey('gesture-switch-pinch'),
            ),
            switchRow(
              '长按临时变速',
              '长按画面加速，按住上下拖动调速，松手恢复原倍速',
              prefs.gestureLongPressSpeed,
              (v) => notifier.setPlayerGestures(gestureLongPressSpeed: v),
              switchKey: const ValueKey('gesture-switch-hold'),
            ),
            switchRow(
              '显示手势提示',
              '进度、亮度、缩放操作时显示提示；关闭后只保留功能反馈',
              prefs.showGestureFeedback,
              (v) => notifier.setPlayerGestures(showGestureFeedback: v),
              switchKey: const ValueKey('gesture-switch-feedback'),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showPlayerButtonsDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _ButtonsDialog());

class _ButtonsDialog extends ConsumerWidget {
  const _ButtonsDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final texts = context.texts;
    final prefs = ref.watch(uiPrefsProvider);
    final notifier = ref.read(uiPrefsProvider.notifier);
    return ArchiveDialog(
      eyebrow: 'BUTTONS',
      title: '播放器按钮',
      subtitle: '选择手机播放页底栏显示的功能按钮；「更多」固定保留，其他按钮可自由开关。',
      width: 580,
      maxHeight: 580,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        children: [
          ArchiveButton(
            label: '恢复默认',
            variant: ArchiveButtonVariant.ghost,
            dense: true,
            onPressed: notifier.resetMobilePlayerButtons,
          ),
          const Spacer(),
          ArchiveButton(
            label: '完成',
            variant: ArchiveButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '已启用 ${prefs.mobilePlayerButtons.length} 项 · 点击下方按钮切换显示（底栏从左到右按列表顺序排列）',
              style: texts.bodySmall?.copyWith(
                color: archive.textDim,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final button in MobilePlayerButton.values)
                  Builder(
                    builder: (_) {
                      final enabled = prefs.mobilePlayerButtons.contains(
                        button.id,
                      );
                      final fixed = button == MobilePlayerButton.more;
                      return ArchiveChip(
                        key: ValueKey('player-button-chip-${button.id}'),
                        label: fixed ? '${button.label}（固定）' : button.label,
                        selected: enabled || fixed,
                        onTap: fixed
                            ? null
                            : () => notifier.setMobilePlayerButton(
                                button.id,
                                !enabled,
                              ),
                      );
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showPlayerAspectDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _AspectDialog());

class _AspectDialog extends ConsumerWidget {
  const _AspectDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(uiPrefsProvider);
    final notifier = ref.read(uiPrefsProvider.notifier);
    return ArchiveDialog(
      eyebrow: 'ASPECT RATIO',
      title: '画面比例',
      subtitle: '调整画面在屏幕上的填充方式（mpv 属性，切换即时生效）。',
      width: 500,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          ArchiveButton(
            label: '完成',
            variant: ArchiveButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final aspect in PlayerVideoAspect.values)
            ArchiveChip(
              key: ValueKey('aspect-${aspect.id}'),
              label: aspect.label,
              selected: prefs.playerAspect == aspect,
              onTap: () => notifier.setPlayerAspect(aspect),
            ),
        ],
      ),
    );
  }
}

Future<void> showPlayerZoomDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _ZoomDialog());

class _ZoomDialog extends ConsumerWidget {
  const _ZoomDialog();

  static const List<int> _presets = [100, 125, 150, 200, 250, 300];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archive = context.archive;
    final texts = context.texts;
    final zoom = ref.watch(embeddedPlayerProvider.select((s) => s.videoZoom));
    final notifier = ref.read(embeddedPlayerProvider.notifier);
    return ArchiveDialog(
      eyebrow: 'VIDEO ZOOM',
      title: '画面缩放',
      subtitle: '放大画面（100%–300%），也可在播放画面双指捏合缩放。',
      width: 480,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        children: [
          ArchiveButton(
            label: '重置',
            variant: ArchiveButtonVariant.ghost,
            dense: true,
            onPressed: () => unawaited(notifier.resetVideoZoom()),
          ),
          const Spacer(),
          ArchiveButton(
            label: '完成',
            variant: ArchiveButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('当前缩放', style: texts.bodySmall),
              const Spacer(),
              Text(
                '${(zoom * 100).round()}%',
                style: archiveMonoStyle(size: 13, color: archive.text),
              ),
            ],
          ),
          SliderTheme(
            data: playerSliderTheme(archive),
            child: Slider(
              value: zoom.clamp(1.0, 3.0).toDouble(),
              min: 1.0,
              max: 3.0,
              onChanged: (v) => unawaited(notifier.setVideoZoom(v)),
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in _presets)
                ArchiveChip(
                  key: ValueKey('zoom-$p'),
                  label: '$p%',
                  selected: ((zoom - p / 100).abs() < 0.005),
                  onTap: () => unawaited(notifier.setVideoZoom(p / 100)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> showPlayerOrientationDialog(BuildContext context) =>
    showDialog<void>(
      context: context,
      builder: (_) => const _OrientationDialog(),
    );

class _OrientationDialog extends ConsumerWidget {
  const _OrientationDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final texts = context.texts;
    final prefs = ref.watch(uiPrefsProvider);
    final notifier = ref.read(uiPrefsProvider.notifier);
    return ArchiveDialog(
      eyebrow: 'ORIENTATION',
      title: '屏幕方向',
      subtitle: '手机播放页的屏幕方向；退出播放页后恢复系统自动旋转。',
      width: 460,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          ArchiveButton(
            label: '完成',
            variant: ArchiveButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final mode in PlayerOrientationMode.values)
                ArchiveChip(
                  key: ValueKey('orientation-${mode.id}'),
                  label: mode.label,
                  selected: prefs.playerOrientation == mode,
                  onTap: () => notifier.setPlayerOrientation(mode),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '「自动旋转」会跟随手机方向传感器；「横屏」「竖屏」会锁定对应方向。',
            style: texts.bodySmall?.copyWith(height: 1.5),
          ),
        ],
      ),
    );
  }
}

Future<void> showPlayerRepeatDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _RepeatDialog());

class _RepeatDialog extends ConsumerWidget {
  const _RepeatDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final texts = context.texts;
    final prefs = ref.watch(uiPrefsProvider);
    final notifier = ref.read(uiPrefsProvider.notifier);
    return ArchiveDialog(
      eyebrow: 'PLAY ORDER',
      title: '循环与随机播放',
      subtitle: '单集循环会重复当前集；列表循环播完最后一集后回到第一集。',
      width: 480,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          ArchiveButton(
            label: '完成',
            variant: ArchiveButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('循环方式', style: texts.titleSmall),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final mode in PlayerRepeatMode.values)
                ArchiveChip(
                  key: ValueKey('repeat-${mode.id}'),
                  label: mode.label,
                  selected: prefs.playerRepeatMode == mode,
                  onTap: () => notifier.setPlayerRepeatMode(mode),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.03),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: context.archive.line),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '随机播放',
                        style: texts.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '自动连播与下一集在播放队列中随机选择',
                        style: texts.bodySmall?.copyWith(
                          color: context.archive.textDim,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                ArchiveSwitch(
                  key: const ValueKey('repeat-shuffle-switch'),
                  value: prefs.playerShuffle,
                  onChanged: notifier.setPlayerShuffle,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Future<int?> showPlayerSleepTimerDialog(BuildContext context) =>
    showDialog<int>(
      context: context,
      builder: (_) => const _SleepTimerDialog(),
    );

class _SleepTimerDialog extends StatelessWidget {
  const _SleepTimerDialog();

  static const List<int> _presets = [15, 30, 45, 60];

  @override
  Widget build(BuildContext context) {
    final texts = context.texts;
    return ArchiveDialog(
      eyebrow: 'SLEEP TIMER',
      title: '定时关闭',
      subtitle: '到达设定时间后自动暂停当前播放。',
      width: 460,
      onClose: () => Navigator.of(context).pop(),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          ArchiveButton(
            label: '取消',
            variant: ArchiveButtonVariant.ghost,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final minutes in _presets)
                ArchiveChip(
                  key: ValueKey('sleep-$minutes'),
                  label: '$minutes 分钟',
                  onTap: () => Navigator.of(context).pop(minutes),
                ),
              ArchiveChip(
                key: const ValueKey('sleep-off'),
                label: '关闭定时',
                onTap: () => Navigator.of(context).pop(0),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '定时只在本次播放页内有效，退出播放页会取消定时；重新设置会覆盖之前的定时。',
            style: texts.bodySmall?.copyWith(height: 1.5),
          ),
        ],
      ),
    );
  }
}
