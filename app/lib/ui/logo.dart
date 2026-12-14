import 'package:flutter/material.dart';

/// The Swoopsy mark: a video card swooping in on three speed lines, with a
/// little sparkle, on a cyan-to-blue tile.
///
/// The same painter draws the in-app mark and the launcher icons
/// (see test_screens/icon_test.dart), so the two never drift apart.
class StashLogo extends StatelessWidget {
  const StashLogo({super.key, this.size = 36});
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Swoopsy',
    image: true,
    child: CustomPaint(size: Size.square(size), painter: const StashLogoPainter()),
  );
}

class StashLogoPainter extends CustomPainter {
  const StashLogoPainter({this.background = true, this.cornerRadius = 0.26, this.glyphScale = 1});

  /// Draw the gradient tile behind the glyph.
  final bool background;

  /// Corner radius of the tile as a fraction of its side; 0 for a full square.
  final double cornerRadius;

  /// Shrinks the glyph, e.g. to fit an adaptive icon's safe zone.
  final double glyphScale;

  static const top = Color(0xFF2EE6D6);
  static const middle = Color(0xFF1E9BFF);
  static const bottom = Color(0xFF3D5BFF);
  static const ink = Color(0xFF2C7BFF);
  static const sparkle = Color(0xFFFFE55C);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    if (background) {
      final paint = Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [top, middle, bottom],
          stops: [0, 0.55, 1],
        ).createShader(rect);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(size.shortestSide * cornerRadius)), paint);
    }

    // The glyph is drawn on a 100 x 100 grid centred on the tile.
    final u = size.shortestSide * glyphScale / 100;
    canvas.save();
    canvas.translate(rect.center.dx - 50 * u, rect.center.dy - 50 * u);
    canvas.scale(u);

    void trail(Offset a, Offset c1, Offset c2, Offset b, double width, double opacity) {
      canvas.drawPath(
        Path()
          ..moveTo(a.dx, a.dy)
          ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, b.dx, b.dy),
        Paint()
          ..color = Colors.white.withValues(alpha: opacity)
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round,
      );
    }

    trail(const Offset(12, 22), const Offset(34, 18), const Offset(50, 30), const Offset(56, 52), 6, 0.35);
    trail(const Offset(14, 36), const Offset(30, 34), const Offset(42, 42), const Offset(48, 56), 5, 0.55);
    trail(const Offset(18, 50), const Offset(28, 50), const Offset(36, 54), const Offset(40, 62), 4, 0.8);

    // The video card, tilted as it lands.
    canvas.save();
    canvas.translate(63, 64);
    canvas.rotate(-0.1745);
    canvas.translate(-63, -64);
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(40, 46, 46, 36), const Radius.circular(10)),
      Paint()..color = Colors.white,
    );
    final tri = Path()
      ..moveTo(57, 55)
      ..quadraticBezierTo(57, 52, 60, 53.5)
      ..lineTo(72, 61)
      ..quadraticBezierTo(74.5, 64, 72, 67)
      ..lineTo(60, 74.5)
      ..quadraticBezierTo(57, 76, 57, 73)
      ..close();
    canvas.drawPath(tri, Paint()..color = ink);
    canvas.restore();

    // Sparkle.
    canvas.drawCircle(const Offset(84, 28), 4, Paint()..color = sparkle);
    canvas.drawCircle(const Offset(76, 18), 2.4, Paint()..color = sparkle.withValues(alpha: 0.85));
    canvas.restore();
  }

  @override
  bool shouldRepaint(StashLogoPainter old) =>
      old.background != background || old.cornerRadius != cornerRadius || old.glyphScale != glyphScale;
}
