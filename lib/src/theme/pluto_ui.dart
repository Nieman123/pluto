import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

abstract final class PlutoColors {
  static const background = Color(0xFF100D16);
  static const surface = Color(0xFF21192C);
  static const ink = Color(0xFFF7F2FF);
  static const muted = Color(0xFFC5B8D3);
  static const lilac = Color(0xFFD4B2FF);
  static const orange = Color(0xFFFFB45C);
  static const mint = Color(0xFFB4F4CE);
  static const danger = Color(0xFFFFB4AB);

  /// Text and icons on a lilac, orange or mint fill.
  static const onAccent = Color(0xFF251432);
}

/// One short entrance, never a looping effect. Rebuilds retain the animation's
/// state, and the OS reduced-motion preference renders the final frame directly.
class PlutoEntrance extends StatelessWidget {
  const PlutoEntrance(
      {super.key,
      required this.child,
      this.offset = 14,
      this.delay = Duration.zero});
  final Widget child;
  final double offset;

  /// Staggers items in a list; the entrance itself stays 420ms.
  final Duration delay;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final total = delay + const Duration(milliseconds: 420);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: total,
      curve: Interval(
          delay.inMicroseconds / total.inMicroseconds, 1,
          curve: Curves.easeOutCubic),
      child: child,
      builder: (context, value, child) => Opacity(
        opacity: value,
        child: Transform.translate(
          offset: Offset(0, offset * (1 - value)),
          child: child,
        ),
      ),
    );
  }
}

class PlutoSurface extends StatelessWidget {
  const PlutoSurface(
      {super.key,
      required this.child,
      this.padding = const EdgeInsets.all(22),
      this.orbit = false,
      this.borderColor});
  final Widget child;
  final EdgeInsetsGeometry padding;
  final bool orbit;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: orbit
                ? const [Color(0xFF39244B), Color(0xFF20182D)]
                : const [Color(0xFF241B30), Color(0xFF19141F)],
          ),
          border: Border.all(
              color: borderColor ?? PlutoColors.lilac.withValues(alpha: .2)),
        ),
        child: Stack(children: [
          if (orbit)
            const Positioned.fill(
                child: IgnorePointer(
                    child: CustomPaint(painter: PlutoOrbitPainter()))),
          Padding(padding: padding, child: child),
        ]),
      );
}

/// Thin orbit paths are painted once, without blur filters or animation tickers.
class PlutoOrbitPainter extends CustomPainter {
  const PlutoOrbitPainter();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width * .9, size.height * .32);
    canvas.rotate(-.5);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = PlutoColors.lilac.withValues(alpha: .13);
    for (var i = 0; i < 4; i++) {
      final width = 110.0 + i * 65;
      canvas.drawOval(
          Rect.fromCenter(
              center: Offset.zero, width: width, height: width * .6),
          paint);
    }
    canvas.restore();
    // Keep the decorative planet in the corner, clear of points and progress.
    paint
      ..style = PaintingStyle.fill
      ..color = PlutoColors.orange.withValues(alpha: .8);
    canvas.drawCircle(Offset(size.width - 24, 24), 4, paint);
    // A quiet River Styx motif ties the orbital artwork to Pluto's underworld.
    paint
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = PlutoColors.orange.withValues(alpha: .1);
    for (var i = 0; i < 3; i++) {
      final y = size.height * .78 + i * 8;
      final river = Path()
        ..moveTo(-20, y)
        ..cubicTo(size.width * .28, y - 35, size.width * .58, y + 40,
            size.width + 20, y - 12);
      canvas.drawPath(river, paint);
    }
  }

  @override
  bool shouldRepaint(PlutoOrbitPainter oldDelegate) => false;
}

/// A real InkWell keeps keyboard activation, focus, semantics and touch targets.
class PlutoPressable extends StatefulWidget {
  const PlutoPressable(
      {super.key, required this.child, required this.onTap, this.radius = 24});
  final Widget child;
  final VoidCallback onTap;
  final double radius;
  @override
  State<PlutoPressable> createState() => _PlutoPressableState();
}

class _PlutoPressableState extends State<PlutoPressable> {
  bool _pressed = false;
  @override
  Widget build(BuildContext context) => AnimatedScale(
        scale: _pressed ? .985 : 1,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 110),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(widget.radius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            borderRadius: BorderRadius.circular(widget.radius),
            onHighlightChanged: (value) => setState(() => _pressed = value),
            onTap: () {
              if (!kIsWeb) HapticFeedback.selectionClick();
              widget.onTap();
            },
            child: widget.child,
          ),
        ),
      );
}

/// Equal columns of figures with hairlines between them, so three numbers never
/// wrap into an uneven second row.
class PlutoStats extends StatelessWidget {
  const PlutoStats({super.key, required this.stats});

  /// Label and value, in reading order.
  final List<(String, String)> stats;

  @override
  Widget build(BuildContext context) => IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (int i = 0; i < stats.length; i++) ...[
              if (i > 0)
                VerticalDivider(
                  width: 25,
                  thickness: 1,
                  color: PlutoColors.lilac.withValues(alpha: .2),
                ),
              Expanded(
                child: MergeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(stats[i].$2,
                            style: const TextStyle(
                                fontSize: 22,
                                height: 1.2,
                                fontWeight: FontWeight.w700)),
                      ),
                      const SizedBox(height: 2),
                      Text(stats[i].$1,
                          style: const TextStyle(
                              color: PlutoColors.muted,
                              fontSize: 12.5,
                              height: 1.3)),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      );
}

/// Pluto's mark on plum, for events and rewards without artwork yet.
class PlutoArtPlaceholder extends StatelessWidget {
  const PlutoArtPlaceholder({super.key, this.width, this.height});

  final double? width;
  final double? height;

  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: height,
        color: const Color(0xFF2B2038),
        alignment: Alignment.center,
        child: FractionallySizedBox(
          widthFactor: .62,
          child: Opacity(
            opacity: .75,
            child: Image.asset('assets/experience/pluto-logo-small.webp',
                fit: BoxFit.contain, excludeFromSemantics: true),
          ),
        ),
      );
}

class PlutoTicketDivider extends StatelessWidget {
  const PlutoTicketDivider({super.key});
  @override
  Widget build(BuildContext context) => SizedBox(
        height: 28,
        width: double.infinity,
        child: CustomPaint(painter: _PerforationPainter()),
      );
}

class _PerforationPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = PlutoColors.lilac.withValues(alpha: .3)
      ..strokeWidth = 1;
    for (var x = 0.0; x < size.width; x += 10) {
      canvas.drawLine(Offset(x, size.height / 2),
          Offset(math.min(x + 4, size.width), size.height / 2), paint);
    }
  }

  @override
  bool shouldRepaint(_PerforationPainter oldDelegate) => false;
}

/// Bottom padding for scroll views inside the signed-in shell. The bottom nav
/// floats over content (see SignedInAppShell), and Scaffold reports its height
/// through MediaQuery padding, so the last item can scroll fully clear of it.
double plutoScrollBottomInset(BuildContext context, [double extra = 16]) =>
    MediaQuery.paddingOf(context).bottom + extra;
