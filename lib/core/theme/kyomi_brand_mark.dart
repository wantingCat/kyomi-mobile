import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'kyomi_theme.dart';

/// Unified Kyomi (`「▸ 興味」 KYOMI`) brand lockup matching Kyomi Desktop's C1 TopBar
/// and compact `「▸」` squircle mark for the iPad `NavigationRail`.
class KyomiBrandMark extends StatelessWidget {
  final bool compact;
  final double compactSize;
  final bool showWordmark;

  const KyomiBrandMark({
    super.key,
    this.compact = false,
    this.compactSize = 48.0,
    this.showWordmark = true,
  });

  @override
  Widget build(BuildContext context) {
    if (compact) {
      final radius = (compactSize * 0.29).clamp(10.0, 24.0);
      return Container(
        width: compactSize,
        height: compactSize,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF16192B), Color(0xFF090B12)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: const Color(0xFF2A3150), width: 1.0),
          boxShadow: const [
            BoxShadow(
              color: Color(0x40000000),
              blurRadius: 10,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: CustomPaint(
          painter: _CompactBracketPrismPainter(),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF0D101D), Color(0xFF172038)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: const Color(0x477AA2F7),
              width: 1.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '「',
                style: TextStyle(
                  color: Color(0xFFF8FAFC),
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  height: 1.05,
                  fontFamilyFallback: KyomiTheme.japaneseFontFallback,
                ),
              ),
              const SizedBox(width: 2),
              const SizedBox(
                width: 11.5,
                height: 12.5,
                child: CustomPaint(
                  painter: _PlayPrismPainter(),
                ),
              ),
              const SizedBox(width: 5),
              const Text(
                '興味',
                style: TextStyle(
                  color: Color(0xFFF8FAFC),
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.0,
                  height: 1.05,
                  fontFamilyFallback: KyomiTheme.japaneseFontFallback,
                ),
              ),
              const Text(
                '」',
                style: TextStyle(
                  color: Color(0xFFFB7185),
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  height: 1.05,
                  fontFamilyFallback: KyomiTheme.japaneseFontFallback,
                ),
              ),
            ],
          ),
        ),
        if (showWordmark) ...[
          const SizedBox(width: 10),
          const Text(
            'KYOMI',
            style: TextStyle(
              color: Color(0xFF94A3B8),
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.9,
            ),
          ),
        ],
      ],
    );
  }
}

/// Draws a smooth rounded equilateral Play Prism (`▸`) filled with the
/// `#A78BFA -> #7AA2F7 -> #2DD4BF` Tokyo Night gradient.
class _PlayPrismPainter extends CustomPainter {
  const _PlayPrismPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final path = _buildRoundedPlayTriangle(
      p0: Offset(size.width * 0.10, size.height * 0.08),
      p1: Offset(size.width * 0.10, size.height * 0.92),
      p2: Offset(size.width * 0.94, size.height * 0.50),
      cornerRadius: math.min(size.width, size.height) * 0.16,
    );

    final paint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true
      ..shader = const LinearGradient(
        colors: [
          Color(0xFFA78BFA),
          Color(0xFF7AA2F7),
          Color(0xFF2DD4BF),
        ],
        stops: [0.0, 0.52, 1.0],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ).createShader(rect);

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Draws the compact `「▸」` brand mark inside the square/squircle container,
/// matching the master app icon geometry (`#F8FAFC` top-left bracket, gradient
/// rounded play prism, and `#FB7185` bottom-right coral bracket).
class _CompactBracketPrismPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final stroke = (w * 0.068).clamp(2.2, 6.0);
    final cornerR = w * 0.045;

    // 1. Top-left white bracket 「
    final topBracketPaint = Paint()
      ..color = const Color(0xFFF8FAFC)
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    final tlX = w * 0.21;
    final tlY = h * 0.21;
    final tlArm = w * 0.21;
    final topBracket = Path()
      ..moveTo(tlX, tlY + tlArm)
      ..lineTo(tlX, tlY + cornerR)
      ..quadraticBezierTo(tlX, tlY, tlX + cornerR, tlY)
      ..lineTo(tlX + tlArm, tlY);
    canvas.drawPath(topBracket, topBracketPaint);

    // 2. Bottom-right coral bracket 」
    final botBracketPaint = Paint()
      ..color = const Color(0xFFFB7185)
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    final brX = w * 0.79;
    final brY = h * 0.79;
    final brArm = w * 0.21;
    final botBracket = Path()
      ..moveTo(brX - brArm, brY)
      ..lineTo(brX - cornerR, brY)
      ..quadraticBezierTo(brX, brY, brX, brY - cornerR)
      ..lineTo(brX, brY - brArm);
    canvas.drawPath(botBracket, botBracketPaint);

    // 3. Center rounded Play Prism ▸
    final p0 = Offset(w * 0.39, h * 0.32);
    final p1 = Offset(w * 0.39, h * 0.68);
    final p2 = Offset(w * 0.68, h * 0.50);
    final prismPath = _buildRoundedPlayTriangle(
      p0: p0,
      p1: p1,
      p2: p2,
      cornerRadius: w * 0.048,
    );

    final prismRect = Rect.fromLTRB(p0.dx, p0.dy, p2.dx, p1.dy);
    final prismPaint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true
      ..shader = const LinearGradient(
        colors: [
          Color(0xFFA78BFA),
          Color(0xFF7AA2F7),
          Color(0xFF2DD4BF),
        ],
        stops: [0.0, 0.52, 1.0],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ).createShader(prismRect);

    canvas.drawPath(prismPath, prismPaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

Path _buildRoundedPlayTriangle({
  required Offset p0,
  required Offset p1,
  required Offset p2,
  required double cornerRadius,
}) {
  final pts = [p0, p1, p2];
  final path = Path();

  for (int i = 0; i < 3; i++) {
    final prev = pts[(i + 2) % 3];
    final curr = pts[i];
    final next = pts[(i + 1) % 3];

    final vPrev = prev - curr;
    final vNext = next - curr;
    final lenPrev = vPrev.distance;
    final lenNext = vNext.distance;
    final d = math.min(cornerRadius, math.min(lenPrev, lenNext) * 0.35);

    final start = curr + (vPrev / lenPrev) * d;
    final end = curr + (vNext / lenNext) * d;

    if (i == 0) {
      path.moveTo(start.dx, start.dy);
    } else {
      path.lineTo(start.dx, start.dy);
    }
    path.quadraticBezierTo(curr.dx, curr.dy, end.dx, end.dy);
  }

  path.close();
  return path;
}
