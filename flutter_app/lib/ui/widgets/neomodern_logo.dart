import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Vector brand mark matching `src/lib/Logo.svelte`:
/// an arch with a short vertical inner line inside `viewBox="12 12 40 40"`.
class NeoModernLogo extends StatelessWidget {
  const NeoModernLogo({
    super.key,
    this.size = 20,
    this.color = Colors.white,
    this.accentColor,
  });

  final double size;
  final Color color;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _NeoModernLogoPainter(
          color: color,
          accentColor: accentColor ?? color,
        ),
      ),
    );
  }
}

class _NeoModernLogoPainter extends CustomPainter {
  const _NeoModernLogoPainter({
    required this.color,
    required this.accentColor,
  });

  final Color color;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min(size.width, size.height) / 40.0;
    final archPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7.5 * scale
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    Offset p(double x, double y) => Offset((x - 12.0) * scale, (y - 12.0) * scale);

    final archPath = Path()
      ..moveTo(p(18, 49).dx, p(18, 49).dy)
      ..lineTo(p(18, 30).dx, p(18, 30).dy)
      ..arcTo(
        Rect.fromCircle(center: p(32, 30), radius: 14.0 * scale),
        math.pi,
        math.pi,
        false,
      )
      ..lineTo(p(46, 49).dx, p(46, 49).dy);
    canvas.drawPath(archPath, archPaint);

    final needlePaint = Paint()
      ..color = accentColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7.5 * scale
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    canvas.drawLine(p(32, 33), p(32, 46), needlePaint);
  }

  @override
  bool shouldRepaint(covariant _NeoModernLogoPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.accentColor != accentColor;
  }
}
