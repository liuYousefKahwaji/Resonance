import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:resonance/app/resonance_motion.dart';
import 'package:resonance/app/theme.dart';
import 'package:resonance/l10n/app_strings.dart';
import 'package:resonance/widgets/common/vice_city_title.dart';

class VersionTapTracker {
  int _tapCount = 0;

  bool registerTap() {
    _tapCount++;
    if (_tapCount < 5) return false;
    _tapCount = 0;
    return true;
  }
}

class IDontKnowPage extends StatefulWidget {
  const IDontKnowPage({super.key, this.onExit});

  final VoidCallback? onExit;

  @override
  State<IDontKnowPage> createState() => _IDontKnowPageState();
}

class _IDontKnowPageState extends State<IDontKnowPage> {
  static const _answers = [
    'Jason left the keys. Lucia left the playlist.',
    'Traffic update. Nobody in Vice City is going anywhere.',
    'Jason says the aux cable is in the glove box. Check the other glove box.',
    'Lucia called in. She wants her song back.',
    'Someone requested silence. We put them on hold.',
    'Jason took the scenic route. Again.',
    'Lucia says whoever touched the EQ owes her a coffee.',
    'The traffic report has been stuck at the same intersection for twenty minutes.',
    'The station manager is a palm tree. It hasn’t signed off on this.',
    'Jason says this knob probably does something.',
    'Lucia says that’s enough radio for one night.',
    'Jason just pulled over. He wants to know who’s touching the dial.',
    'Lucia says you get one more song.',
    'Vice City FM just went off the air.',
  ];

  int _spins = 0;
  Timer? _exitTimer;

  void _tuneRadio() {
    if (_spins == _answers.length - 1) return;
    setState(() => _spins++);
    if (_spins == _answers.length - 1) {
      _exitTimer = Timer(const Duration(seconds: 3), () => widget.onExit?.call());
    }
  }

  @override
  void dispose() {
    _exitTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final city = buildResonanceTheme(
      ResonanceThemeStyle.viceCity,
      Brightness.dark,
      windowsNativeControls: useWindowsNativeControls(context),
    );
    final onAir = _spins < _answers.length - 1;
    final answer = _answers[_spins];
    final motion = resonanceDuration(context, const Duration(milliseconds: 450));
    return Theme(
      data: city,
      child: Scaffold(
        appBar: AppBar(title: Text(context.tr('Radio'))),
        body: DecoratedBox(
          decoration: BoxDecoration(gradient: city.extension<ViceCityTheme>()!.shell),
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const ViceCityTitle('Vice City FM', style: TextStyle(fontSize: 46, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.circle,
                            size: 8,
                            color: onAir ? city.colorScheme.secondary : city.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            context.tr(onAir ? 'On the air' : 'Off the air'),
                            style: city.textTheme.labelLarge?.copyWith(color: city.colorScheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                      const SizedBox(height: 22),
                      Material(
                        color: Colors.transparent,
                        child: Semantics(
                          button: true,
                          label: context.tr('Tune the radio'),
                          child: InkWell(
                            key: const Key('secret-record'),
                            customBorder: const CircleBorder(),
                            onTap: onAir ? _tuneRadio : null,
                            child: AnimatedRotation(
                              turns: _spins * .115,
                              duration: motion,
                              curve: Curves.easeOutCubic,
                              child: SizedBox.square(
                                dimension: 172,
                                child: CustomPaint(
                                  painter: _RadioDial(city.colorScheme),
                                  child: Center(
                                    child: Icon(Icons.radio_rounded, size: 32, color: city.colorScheme.primary),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 22),
                      AnimatedSwitcher(
                        duration: resonanceDuration(context, const Duration(milliseconds: 180)),
                        child: Text(
                          context.tr(answer),
                          key: ValueKey(answer),
                          textAlign: TextAlign.center,
                          style: city.textTheme.titleMedium,
                        ),
                      ),
                      const SizedBox(height: 18),
                      FilledButton.icon(
                        onPressed: onAir ? _tuneRadio : null,
                        icon: const Icon(Icons.tune_rounded),
                        label: Text(context.tr('Tune the radio')),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RadioDial extends CustomPainter {
  const _RadioDial(this.colors);

  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final paint = Paint()..color = colors.surfaceContainerLowest;
    canvas.drawCircle(center, radius - 1, paint);
    final knob = Rect.fromCircle(center: center, radius: radius * .66);
    paint.shader = RadialGradient(
      center: const Alignment(-.3, -.4),
      colors: [colors.surfaceContainerHighest, colors.surfaceContainer],
    ).createShader(knob);
    canvas.drawCircle(center, knob.width / 2, paint);
    paint
      ..shader = null
      ..strokeWidth = 1.4;
    for (var i = 0; i < 48; i++) {
      final angle = i * math.pi / 24;
      final direction = Offset(math.sin(angle), -math.cos(angle));
      paint.color = i == 0 ? colors.primary : colors.outline;
      final inset = i % 4 == 0 ? radius * .15 : radius * .09;
      canvas.drawLine(center + direction * (radius - 9 - inset), center + direction * (radius - 9), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _RadioDial oldDelegate) => oldDelegate.colors != colors;
}
