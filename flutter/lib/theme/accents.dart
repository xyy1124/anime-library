import 'package:material_ui/material_ui.dart';

/// 配色主题（与旧版网页的 6 套强调色一一对应）。
class AccentTheme {
  const AccentTheme({
    required this.id,
    required this.label,
    required this.accent,
    required this.accent2,
    required this.ink,
  });

  final String id;
  final String label;
  final Color accent;
  final Color accent2;

  /// 强调色底上的文字颜色。
  final Color ink;

  LinearGradient get gradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [accent, accent2],
  );
}

const List<AccentTheme> kAccentThemes = [
  AccentTheme(
    id: 'vermilion',
    label: '朱砂',
    accent: Color(0xFFFF5A3C),
    accent2: Color(0xFFFFB26B),
    ink: Color(0xFF170B07),
  ),
  AccentTheme(
    id: 'violet',
    label: '紫罗兰',
    accent: Color(0xFFA78BFA),
    accent2: Color(0xFF7DD3FC),
    ink: Color(0xFF100B1C),
  ),
  AccentTheme(
    id: 'ocean',
    label: '青碧',
    accent: Color(0xFF3DD6D0),
    accent2: Color(0xFF60A5FA),
    ink: Color(0xFF041618),
  ),
  AccentTheme(
    id: 'sakura',
    label: '樱粉',
    accent: Color(0xFFFF7AA8),
    accent2: Color(0xFFFFB3C7),
    ink: Color(0xFF220812),
  ),
  AccentTheme(
    id: 'amber',
    label: '琥珀',
    accent: Color(0xFFF5B544),
    accent2: Color(0xFFFFD27A),
    ink: Color(0xFF1D1202),
  ),
  AccentTheme(
    id: 'forest',
    label: '森林绿',
    accent: Color(0xFF5FD39A),
    accent2: Color(0xFFA3E635),
    ink: Color(0xFF04170E),
  ),
];

AccentTheme accentById(String? id) {
  if (id == null) return kAccentThemes.first;
  if (id == 'default') return kAccentThemes.first;
  for (final accent in kAccentThemes) {
    if (accent.id == id) return accent;
  }
  return kAccentThemes.first;
}
