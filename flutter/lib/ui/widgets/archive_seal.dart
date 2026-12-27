import 'package:material_ui/material_ui.dart';

import '../../theme/archive_theme.dart';

/// 品牌印章：强调色渐变圆角方块 + 衬线「番」字。
class ArchiveSeal extends StatelessWidget {
  const ArchiveSeal({super.key, this.size = 38});

  final double size;

  @override
  Widget build(BuildContext context) {
    final archive = context.archive;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.3),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [archive.accent, archive.accent2],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
        boxShadow: [
          BoxShadow(
            color: archive.accent.withValues(alpha: 0.32),
            blurRadius: size * 0.55,
            offset: Offset(0, size * 0.16),
            spreadRadius: -size * 0.12,
          ),
        ],
      ),
      child: Text(
        '番',
        style: TextStyle(
          fontFamily: ArchiveFonts.serif,
          fontFamilyFallback: ArchiveFonts.serifFallback,
          fontSize: size * 0.52,
          height: 1,
          fontWeight: FontWeight.w700,
          color: archive.accentInk,
          fontVariations: const [FontVariation('wght', 700)],
        ),
      ),
    );
  }
}
