import 'package:material_ui/material_ui.dart';

import 'accents.dart';

/// Midnight Archive 2.0 基础色板。
abstract final class ArchiveColors {
  static const Color bg0 = Color(0xFF08070B);
  static const Color bg1 = Color(0xFF0C0A10);
  static const Color panelSolid = Color(0xFF121017);
  static const Color card = Color(0xFF121017);
  static const Color cardHover = Color(0xFF17131E);
  static const Color line = Color(0x13FFFFFF);
  static const Color lineStrong = Color(0x25FFFFFF);
  static const Color text = Color(0xFFF4EFE6);
  static const Color textDim = Color(0xFFA9A2AD);
  static const Color textFaint = Color(0xFF6F6876);
  static const Color ok = Color(0xFF6FE3B0);
  static const Color warn = Color(0xFFFFCF6B);
  static const Color danger = Color(0xFFFF6B6B);
}

abstract final class ArchiveRadii {
  static const double lg = 18;
  static const double md = 11;
  static const double sm = 8;
  static const double pill = 999;
}

abstract final class ArchiveFonts {
  static const String serif = 'NotoSerifSC';
  static const List<String> serifFallback = ['Noto Serif SC', 'SimSun'];
  static const String sans = 'Segoe UI Variable';
  static const List<String> sansFallback = [
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Segoe UI',
    'PingFang SC',
  ];
  static const String mono = 'Cascadia Code';
  static const List<String> monoFallback = ['Consolas', 'Courier New'];
}

/// 随主题变化的语义色，挂在 [ThemeData.extensions] 上。
@immutable
class ArchivePalette extends ThemeExtension<ArchivePalette> {
  const ArchivePalette({
    required this.accent,
    required this.accent2,
    required this.accentInk,
  });

  factory ArchivePalette.fromAccent(AccentTheme accent) => ArchivePalette(
    accent: accent.accent,
    accent2: accent.accent2,
    accentInk: accent.ink,
  );

  final Color accent;
  final Color accent2;
  final Color accentInk;

  Color get ok => ArchiveColors.ok;
  Color get warn => ArchiveColors.warn;
  Color get danger => ArchiveColors.danger;
  Color get text => ArchiveColors.text;
  Color get textDim => ArchiveColors.textDim;
  Color get textFaint => ArchiveColors.textFaint;
  Color get line => ArchiveColors.line;
  Color get lineStrong => ArchiveColors.lineStrong;
  Color get card => ArchiveColors.card;
  Color get cardHover => ArchiveColors.cardHover;
  Color get panelSolid => ArchiveColors.panelSolid;
  Color get bg0 => ArchiveColors.bg0;
  Color get bg1 => ArchiveColors.bg1;

  /// 强调色淡底（用于选中态、徽标底色）。
  Color tint(double alpha) => accent.withValues(alpha: alpha);

  LinearGradient get gradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [accent, accent2],
  );

  @override
  ArchivePalette copyWith({Color? accent, Color? accent2, Color? accentInk}) =>
      ArchivePalette(
        accent: accent ?? this.accent,
        accent2: accent2 ?? this.accent2,
        accentInk: accentInk ?? this.accentInk,
      );

  @override
  ArchivePalette lerp(ArchivePalette? other, double t) {
    if (other == null) return this;
    return ArchivePalette(
      accent: Color.lerp(accent, other.accent, t)!,
      accent2: Color.lerp(accent2, other.accent2, t)!,
      accentInk: Color.lerp(accentInk, other.accentInk, t)!,
    );
  }
}

TextStyle _serif(
  double size,
  FontWeight weight, {
  double? height,
  double? letterSpacing,
  Color color = ArchiveColors.text,
}) => TextStyle(
  fontFamily: ArchiveFonts.serif,
  fontFamilyFallback: ArchiveFonts.serifFallback,
  fontSize: size,
  fontWeight: weight,
  height: height,
  letterSpacing: letterSpacing,
  color: color,
  fontVariations: [FontVariation('wght', weight.value.toDouble())],
);

TextStyle _sans(
  double size,
  FontWeight weight, {
  double? height,
  double? letterSpacing,
  Color color = ArchiveColors.text,
}) => TextStyle(
  fontFamily: ArchiveFonts.sans,
  fontFamilyFallback: ArchiveFonts.sansFallback,
  fontSize: size,
  fontWeight: weight,
  height: height,
  letterSpacing: letterSpacing,
  color: color,
);

TextStyle _mono(
  double size,
  FontWeight weight, {
  double? height,
  double? letterSpacing,
  Color color = ArchiveColors.text,
}) => TextStyle(
  fontFamily: ArchiveFonts.mono,
  fontFamilyFallback: ArchiveFonts.monoFallback,
  fontSize: size,
  fontWeight: weight,
  height: height,
  letterSpacing: letterSpacing,
  color: color,
);

TextTheme buildArchiveTextTheme() {
  return TextTheme(
    displayLarge: _serif(44, FontWeight.w600, height: 1.15, letterSpacing: 0.5),
    displayMedium: _serif(36, FontWeight.w600, height: 1.18),
    displaySmall: _serif(30, FontWeight.w600, height: 1.2),
    headlineLarge: _serif(28, FontWeight.w600, height: 1.22),
    headlineMedium: _serif(23, FontWeight.w600, height: 1.26),
    headlineSmall: _serif(20, FontWeight.w600, height: 1.3),
    titleLarge: _serif(18, FontWeight.w600, height: 1.32),
    titleMedium: _sans(16, FontWeight.w600, height: 1.35),
    titleSmall: _sans(14, FontWeight.w600, height: 1.4),
    bodyLarge: _sans(15, FontWeight.w400, height: 1.55),
    bodyMedium: _sans(14, FontWeight.w400, height: 1.55),
    bodySmall: _sans(12.5, FontWeight.w400, height: 1.5, color: ArchiveColors.textDim),
    labelLarge: _sans(14, FontWeight.w600, letterSpacing: 0.2),
    labelMedium: _sans(12.5, FontWeight.w600, letterSpacing: 0.3),
    labelSmall: _sans(11, FontWeight.w600, letterSpacing: 1.1, color: ArchiveColors.textFaint),
  );
}

/// 等宽数字/代码样式（时长、集数、路径）。
TextStyle archiveMonoStyle({
  double size = 12.5,
  FontWeight weight = FontWeight.w500,
  Color color = ArchiveColors.textDim,
}) => _mono(size, weight, color: color, height: 1.4);

/// 小型大写分节标签。
TextStyle archiveEyebrowStyle({Color color = ArchiveColors.textFaint}) =>
    _sans(11, FontWeight.w700, letterSpacing: 1.6, color: color, height: 1.2);

ThemeData buildArchiveTheme(AccentTheme accent) {
  final palette = ArchivePalette.fromAccent(accent);
  final colorScheme = ColorScheme.dark(
    primary: accent.accent,
    onPrimary: accent.ink,
    secondary: accent.accent2,
    onSecondary: accent.ink,
    surface: ArchiveColors.panelSolid,
    onSurface: ArchiveColors.text,
    error: ArchiveColors.danger,
    onError: Colors.white,
    outline: ArchiveColors.lineStrong,
    outlineVariant: ArchiveColors.line,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: ArchiveColors.bg0,
    canvasColor: ArchiveColors.panelSolid,
    dividerColor: ArchiveColors.line,
    fontFamily: ArchiveFonts.sans,
    fontFamilyFallback: ArchiveFonts.sansFallback,
    textTheme: buildArchiveTextTheme(),
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: Colors.white.withValues(alpha: 0.045),
    focusColor: accent.accent.withValues(alpha: 0.12),
    extensions: [palette],
    iconTheme: const IconThemeData(color: ArchiveColors.textDim, size: 20),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white.withValues(alpha: 0.04),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      hintStyle: _sans(13.5, FontWeight.w400, color: ArchiveColors.textFaint),
      prefixIconColor: ArchiveColors.textFaint,
      suffixIconColor: ArchiveColors.textFaint,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(ArchiveRadii.md),
        borderSide: const BorderSide(color: ArchiveColors.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(ArchiveRadii.md),
        borderSide: const BorderSide(color: ArchiveColors.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(ArchiveRadii.md),
        borderSide: BorderSide(color: accent.accent.withValues(alpha: 0.75)),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 450),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF1B1722),
        borderRadius: BorderRadius.circular(ArchiveRadii.sm),
        border: Border.all(color: ArchiveColors.lineStrong),
      ),
      textStyle: _sans(12, FontWeight.w500, color: ArchiveColors.text),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: const Color(0xFF16121D),
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(ArchiveRadii.md),
        side: const BorderSide(color: ArchiveColors.lineStrong),
      ),
      textStyle: _sans(13.5, FontWeight.w500, color: ArchiveColors.text),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: const Color(0xFF14111A),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(ArchiveRadii.lg),
        side: const BorderSide(color: ArchiveColors.lineStrong),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: accent.accent,
      linearTrackColor: Colors.white.withValues(alpha: 0.08),
      circularTrackColor: Colors.white.withValues(alpha: 0.08),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: WidgetStateProperty.all(7),
      radius: const Radius.circular(4),
      thumbColor: WidgetStateProperty.all(Colors.white.withValues(alpha: 0.16)),
    ),
  );
}

extension ArchiveThemeX on BuildContext {
  ArchivePalette get archive => Theme.of(this).extension<ArchivePalette>()!;
  TextTheme get texts => Theme.of(this).textTheme;
}
