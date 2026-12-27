import 'dart:math' as math;
import 'dart:ui' show PointMode;

import 'package:material_ui/material_ui.dart';

/// 全局背景：墨黑渐变 + 强调色光晕 + 极淡目录网格 + 胶片颗粒。
class ArchiveBackdrop extends StatelessWidget {
  const ArchiveBackdrop({
    super.key,
    required this.accent,
    required this.accent2,
    this.child,
  });

  final Color accent;
  final Color accent2;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            painter: _BackdropPainter(accent: accent, accent2: accent2),
            child: const SizedBox.expand(),
          ),
        ),
        ?child,
      ],
    );
  }
}

class _BackdropPainter extends CustomPainter {
  _BackdropPainter({required this.accent, required this.accent2});

  final Color accent;
  final Color accent2;

  static final List<List<Offset>> _grain = () {
    final rnd = math.Random(20261218);
    final buckets = List.generate(3, (_) => <Offset>[]);
    for (var i = 0; i < 960; i++) {
      buckets[i % 3].add(Offset(rnd.nextDouble(), rnd.nextDouble()));
    }
    return buckets;
  }();

  static const List<double> _grainAlpha = [0.045, 0.028, 0.016];
  static const List<double> _grainWidth = [1.6, 1.3, 1.1];

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;

    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF08070B), Color(0xFF07060A), Color(0xFF09070C)],
          stops: [0, 0.55, 1],
        ).createShader(rect),
    );

    final maxDim = math.max(size.width, size.height);
    void glow(Offset center, double radius, Color color, double alpha) {
      final shader = RadialGradient(
        colors: [color.withValues(alpha: alpha), color.withValues(alpha: 0)],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawRect(rect, Paint()..shader = shader);
    }

    glow(Offset(size.width * 0.08, -size.height * 0.12), maxDim * 0.8, accent, 0.14);
    glow(Offset(size.width * 1.02, -size.height * 0.04), maxDim * 0.62, accent2, 0.09);
    glow(Offset(size.width * 0.5, size.height * 1.18), maxDim * 0.62, accent, 0.05);

    final gridPaint = Paint()
      ..strokeWidth = 1
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.white.withValues(alpha: 0.028),
          Colors.white.withValues(alpha: 0),
        ],
        stops: const [0, 0.72],
      ).createShader(rect);
    for (double x = 0; x <= size.width; x += 120) {
      canvas.drawLine(Offset(x + 0.5, 0), Offset(x + 0.5, size.height), gridPaint);
    }

    for (var b = 0; b < _grain.length; b++) {
      final points = <Offset>[
        for (final o in _grain[b]) Offset(o.dx * size.width, o.dy * size.height),
      ];
      final paint = Paint()
        ..color = Colors.white.withValues(alpha: _grainAlpha[b])
        ..strokeWidth = _grainWidth[b]
        ..strokeCap = StrokeCap.round;
      canvas.drawPoints(PointMode.points, points, paint);
    }
  }

  @override
  bool shouldRepaint(_BackdropPainter oldDelegate) =>
      oldDelegate.accent != accent || oldDelegate.accent2 != accent2;
}
