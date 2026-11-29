import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:resonance/l10n/app_strings.dart';
import 'package:resonance/widgets/common/vice_city_title.dart';

const _widePhoto = 'assets/themes/vice_city/palms-wide.webp';
const _tallPhoto = 'assets/themes/vice_city/palms-tall.webp';

/// A brief radio sweep from the waterfront to the station ident. The clock
/// follows Resonance's existing intro sound.
class ViceCityOpening extends StatelessWidget {
  const ViceCityOpening({super.key, required this.clock, required this.onDismiss});

  final Animation<double> clock;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final timeline = reduced ? const AlwaysStoppedAnimation(.74) : clock;
    final arabic = Localizations.localeOf(context).languageCode == 'ar';
    return Semantics(
      label: context.tr('Resonance'),
      button: true,
      onTap: onDismiss,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onDismiss,
        child: ColoredBox(
          color: const Color(0xFF16102D),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final height = constraints.maxHeight;
              final portrait = width < 600 || width / height < .9;
              final logoWidth = math.max(0.0, math.min(width - 48, portrait ? 380.0 : width * .55));
              final panel = ClipPath(
                clipper: _StationSlice(timeline, portrait),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.asset(
                      portrait ? _widePhoto : _tallPhoto,
                      fit: BoxFit.cover,
                      alignment: portrait ? const Alignment(0, .46) : const Alignment(.08, -.1),
                      excludeFromSemantics: true,
                    ),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topRight,
                          end: Alignment.bottomLeft,
                          colors: [Color(0x2AFF8BAF), Color(0x203B1052), Color(0xCC100B26)],
                        ),
                      ),
                    ),
                  ],
                ),
              );
              return Stack(
                fit: StackFit.expand,
                children: [
                  ClipRect(
                    child: AnimatedBuilder(
                      animation: timeline,
                      child: Image.asset(
                        portrait ? _tallPhoto : _widePhoto,
                        fit: BoxFit.cover,
                        alignment: portrait ? const Alignment(.07, -.2) : const Alignment(0, -.34),
                        excludeFromSemantics: true,
                      ),
                      builder: (_, child) => Transform.scale(scale: 1.13 - .09 * timeline.value, child: child),
                    ),
                  ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0x3321266B), Color(0x134C174C), Color(0xEE150921)],
                        stops: [0, .39, 1],
                      ),
                    ),
                  ),
                  if (portrait)
                    Positioned(left: 0, right: 0, bottom: 0, height: height * .43, child: panel)
                  else
                    Positioned(top: 0, right: 0, bottom: 0, width: width * .40, child: panel),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.center,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Color(0xCC130A23)],
                      ),
                    ),
                  ),
                  IgnorePointer(
                    child: CustomPaint(
                      painter: _RadioSweep(timeline, portrait: portrait, reduced: reduced),
                    ),
                  ),
                  Align(
                    alignment: portrait ? const Alignment(0, -.36) : const Alignment(-.72, .24),
                    child: AnimatedBuilder(
                      animation: timeline,
                      child: SizedBox(
                        width: logoWidth,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: portrait ? CrossAxisAlignment.center : CrossAxisAlignment.start,
                          children: [
                            const ViceCityTitle(
                              'Vice City FM',
                              style: TextStyle(color: Color(0xFFFFAACD), fontSize: 18, fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(height: 13),
                            if (arabic)
                              Text(
                                context.tr('Resonance'),
                                textScaler: TextScaler.noScaling,
                                style: TextStyle(
                                  color: const Color(0xFFFFD4B1),
                                  fontSize: logoWidth / 5.4,
                                  fontWeight: FontWeight.w900,
                                  decoration: TextDecoration.none,
                                ),
                              )
                            else
                              Image.asset(
                                'assets/themes/vice_city/resonance-wordmark.png',
                                fit: BoxFit.contain,
                                excludeFromSemantics: true,
                              ),
                            const SizedBox(height: 15),
                            SizedBox(
                              width: portrait ? 136 : 196,
                              height: 17,
                              child: CustomPaint(painter: _TuningScale(timeline)),
                            ),
                          ],
                        ),
                      ),
                      builder: (context, child) {
                        final reveal = _beat(timeline.value, .21, .55);
                        final exit = reduced ? 1.0 : 1 - _beat(timeline.value, .91, 1);
                        return Opacity(
                          opacity: reveal * exit,
                          child: Transform.translate(
                            offset: Offset(portrait ? 0 : -28 * (1 - reveal), 22 * (1 - reveal)),
                            child: child,
                          ),
                        );
                      },
                    ),
                  ),
                  PositionedDirectional(
                    bottom: math.max(14, MediaQuery.paddingOf(context).bottom + 8),
                    end: 20,
                    child: TextButton(
                      onPressed: onDismiss,
                      style: TextButton.styleFrom(foregroundColor: const Color(0xFFFFEADD)),
                      child: Text(context.tr('tap to skip')),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

double _beat(double time, double start, double end) =>
    Curves.easeOutCubic.transform(((time - start) / (end - start)).clamp(0.0, 1.0));

class _StationSlice extends CustomClipper<Path> {
  _StationSlice(this.clock, this.portrait) : super(reclip: clock);

  final Animation<double> clock;
  final bool portrait;

  @override
  Path getClip(Size size) {
    final reveal = _beat(clock.value, .12, .48);
    if (portrait) {
      final top = size.height * (1 - reveal);
      return Path()
        ..moveTo(0, top + size.height * .19)
        ..lineTo(size.width, top)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
    }
    final left = size.width * (1 - reveal);
    return Path()
      ..moveTo(left + size.width * .27, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width, size.height)
      ..lineTo(left, size.height)
      ..close();
  }

  @override
  bool shouldReclip(covariant _StationSlice oldClipper) => portrait != oldClipper.portrait || clock != oldClipper.clock;
}

class _RadioSweep extends CustomPainter {
  _RadioSweep(this.clock, {required this.portrait, required this.reduced}) : super(repaint: clock);
  final Animation<double> clock;
  final bool portrait;
  final bool reduced;

  @override
  void paint(Canvas canvas, Size size) {
    final t = clock.value;
    final vertical = size.height;
    final horizontal = size.width;
    final paint = Paint()..strokeWidth = 1.4;
    final reveal = _beat(t, .12, .48);
    final start = portrait
        ? Offset(0, vertical * (1 - .43 * reveal + .43 * .19))
        : Offset(horizontal * (1 - .40 * reveal + .40 * .27), 0);
    final end = portrait
        ? Offset(horizontal, vertical * (1 - .43 * reveal))
        : Offset(horizontal * (1 - .40 * reveal), vertical);
    paint.shader = const LinearGradient(
      colors: [Color(0xFFF885C2), Color(0xAAFFDCA0)],
    ).createShader(Rect.fromPoints(start, end).inflate(1));
    canvas.drawLine(start, end, paint);
    paint.shader = null;

    if (!reduced && t > .03 && t < .53) {
      final sweep = _beat(t, .03, .53);
      final x = -horizontal * .40 + sweep * horizontal * 1.55;
      final ray = Path()
        ..moveTo(x + horizontal * .19, 0)
        ..lineTo(x + horizontal * .34, 0)
        ..lineTo(x + horizontal * .13, vertical)
        ..lineTo(x - horizontal * .02, vertical)
        ..close();
      paint.color = const Color(0xFFE18EED).withValues(alpha: .22 * math.sin(math.pi * sweep));
      canvas.drawPath(ray, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _RadioSweep oldDelegate) =>
      clock != oldDelegate.clock || portrait != oldDelegate.portrait || reduced != oldDelegate.reduced;
}

class _TuningScale extends CustomPainter {
  _TuningScale(this.clock) : super(repaint: clock);
  final Animation<double> clock;

  @override
  void paint(Canvas canvas, Size size) {
    final selected = (_beat(clock.value, .16, .64) * 15).round();
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.5;
    for (var i = 0; i <= 18; i++) {
      final x = 2 + (size.width - 4) * i / 18;
      final length = i == selected ? 16.0 : (i % 3 == 0 ? 10.0 : 5.0);
      paint.color = i == selected ? const Color(0xFFFFC181) : const Color(0x80FFD5EF);
      canvas.drawLine(Offset(x, size.height - length), Offset(x, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _TuningScale oldDelegate) => clock != oldDelegate.clock;
}
