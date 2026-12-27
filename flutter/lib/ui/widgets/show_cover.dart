import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../state/app_paths_provider.dart';
import '../../theme/archive_theme.dart';

/// 把接口字段 `/covers/<文件名>` 解析为本地封面文件；不合法或缺失时返回 null。
String? coverFileFor(String coversDir, String? cover) {
  if (cover == null || cover.isEmpty) return null;
  var name = cover;
  if (name.startsWith('/covers/')) {
    name = name.substring(8);
  } else if (name.startsWith('covers/')) {
    name = name.substring(7);
  }
  final q = name.indexOf('?');
  if (q >= 0) name = name.substring(0, q);
  try {
    name = Uri.decodeComponent(name);
  } catch (_) {}
  if (name.isEmpty || name.contains('/') || name.contains('\\')) return null;
  return p.join(coversDir, name);
}

const List<List<Color>> kPlaceholderPalettes = [
  [Color(0xFF3B2F63), Color(0xFF1F2547)],
  [Color(0xFF1F3D4D), Color(0xFF16283A)],
  [Color(0xFF4D2B3A), Color(0xFF2A1C2E)],
  [Color(0xFF2B4D3A), Color(0xFF1B2F28)],
  [Color(0xFF4D3F2B), Color(0xFF2E2519)],
  [Color(0xFF2B3A4D), Color(0xFF1A2333)],
];

int _titleHash(String title) {
  var h = 0;
  for (final code in title.codeUnits) {
    h = (h * 31 + code) % 997;
  }
  return h;
}

LinearGradient placeholderGradient(String title) {
  final pair = kPlaceholderPalettes[_titleHash(title) % kPlaceholderPalettes.length];
  return LinearGradient(
    begin: const Alignment(-0.55, -1),
    end: const Alignment(0.55, 1),
    colors: pair,
  );
}

String _initialOf(String title) {
  final t = title.trim();
  if (t.isEmpty) return '番';
  return String.fromCharCode(t.runes.first);
}

/// 无封面时的渐变占位：首字 + 柔和光斑。
class CoverPlaceholder extends StatelessWidget {
  const CoverPlaceholder({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final base = constraints.biggest.shortestSide;
        final fontSize = (base * 0.36).clamp(18.0, 150.0);
        return DecoratedBox(
          decoration: BoxDecoration(gradient: placeholderGradient(title)),
          child: Stack(
            fit: StackFit.expand,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.5, -0.6),
                    radius: 1.1,
                    colors: [
                      Colors.white.withValues(alpha: 0.14),
                      Colors.white.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
              Center(
                child: Text(
                  _initialOf(title),
                  style: TextStyle(
                    fontFamily: ArchiveFonts.serif,
                    fontFamilyFallback: ArchiveFonts.serifFallback,
                    fontSize: fontSize,
                    fontWeight: FontWeight.w700,
                    height: 1,
                    color: Colors.white.withValues(alpha: 0.84),
                    fontVariations: const [FontVariation('wght', 700)],
                    shadows: const [
                      Shadow(
                        color: Color(0x55000000),
                        blurRadius: 18,
                        offset: Offset(0, 6),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 番剧封面：本地文件优先（可降采样解码），缺失/损坏时回退到渐变占位。
class ShowCover extends ConsumerWidget {
  const ShowCover({
    super.key,
    required this.cover,
    required this.title,
    this.fit = BoxFit.cover,
    this.cacheWidth,
  });

  final String? cover;
  final String title;
  final BoxFit fit;
  final int? cacheWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final paths = ref.watch(appPathsProvider);
    final file = coverFileFor(paths.coversDir, cover);
    final placeholder = CoverPlaceholder(title: title);
    if (file == null) return placeholder;
    return Image.file(
      File(file),
      fit: fit,
      filterQuality: FilterQuality.medium,
      cacheWidth: cacheWidth,
      gaplessPlayback: true,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || frame != null) return child;
        return placeholder;
      },
      errorBuilder: (context, error, stackTrace) => placeholder,
    );
  }
}

/// 用封面（或占位渐变）铺满并用深色渐变遮罩的模糊背景（接着看卡片与详情页头图）。
class BlurredCoverBackdrop extends ConsumerWidget {
  const BlurredCoverBackdrop({
    super.key,
    required this.cover,
    required this.title,
    this.blur = 22,
    this.scrim = 0.55,
    this.cacheWidth = 360,
  });

  final String? cover;
  final String title;
  final double blur;
  final double scrim;
  final int cacheWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final paths = ref.watch(appPathsProvider);
    final file = coverFileFor(paths.coversDir, cover);
    final Widget image = file == null
        ? DecoratedBox(
            decoration: BoxDecoration(gradient: placeholderGradient(title)),
          )
        : Image.file(
            File(file),
            fit: BoxFit.cover,
            cacheWidth: cacheWidth,
            filterQuality: FilterQuality.low,
            errorBuilder: (context, error, stackTrace) => DecoratedBox(
              decoration: BoxDecoration(gradient: placeholderGradient(title)),
            ),
          );
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
            child: Transform.scale(scale: 1.18, child: image),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.black.withValues(alpha: scrim * 0.7),
                  Colors.black.withValues(alpha: scrim),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
