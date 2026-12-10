import 'package:flutter/material.dart';
import 'package:resonance/core/audio/audio_service.dart';
import 'package:resonance/core/audio/playback_preferences.dart';
import 'package:resonance/l10n/app_strings.dart';

class SoundEffectsControls extends StatelessWidget {
  final PlayerHandler handler;

  const SoundEffectsControls({super.key, required this.handler});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([handler.soundEffectsNotifier, handler.soundEffectsAvailableNotifier]),
    builder: (context, _) {
      final effects = handler.soundEffectsNotifier.value;
      final available = handler.soundEffectsAvailableNotifier.value;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(context.tr('Sound Effects'), style: Theme.of(context).textTheme.titleSmall),
          if (!available)
            Text(
              context.tr('Sound effects are unavailable on this output.'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          const SizedBox(height: 12),
          InputDecorator(
            decoration: InputDecoration(labelText: context.tr('Reverb')),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<ReverbMode>(
                isDense: true,
                isExpanded: true,
                value: effects.reverb,
                items: [
                  for (final (mode, name) in const [
                    (ReverbMode.off, 'Off'),
                    (ReverbMode.room, 'Room'),
                    (ReverbMode.hall, 'Hall'),
                  ])
                    DropdownMenuItem(value: mode, child: Text(context.tr(name))),
                ],
                onChanged: (mode) {
                  if (mode != null) handler.setSoundEffects(effects.copyWith(reverb: mode));
                },
              ),
            ),
          ),
          if (effects.reverb != ReverbMode.off)
            _EffectSlider(
              label: 'Reverb intensity',
              value: effects.reverbIntensity,
              onChanged: (value) =>
                  handler.setSoundEffects(handler.soundEffectsNotifier.value.copyWith(reverbIntensity: value)),
            ),
          const SizedBox(height: 12),
          InputDecorator(
            decoration: InputDecoration(labelText: context.tr('Additional effect')),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<AdditionalAudioEffect>(
                isDense: true,
                isExpanded: true,
                value: effects.additionalEffect,
                items: [
                  for (final effect in AdditionalAudioEffect.values)
                    DropdownMenuItem(value: effect, child: Text(context.tr(effect.label))),
                ],
                onChanged: (effect) {
                  if (effect != null) handler.setSoundEffects(effects.copyWith(additionalEffect: effect));
                },
              ),
            ),
          ),
          if (effects.additionalEffect != AdditionalAudioEffect.off)
            _EffectSlider(
              label: effects.additionalEffect == AdditionalAudioEffect.echo ? 'Echo feedback' : 'Intensity',
              value: effects.additionalIntensity,
              onChanged: (value) =>
                  handler.setSoundEffects(handler.soundEffectsNotifier.value.copyWith(additionalIntensity: value)),
            ),
          if (effects.additionalEffect == AdditionalAudioEffect.echo)
            _EffectSlider(
              label: 'Echo delay',
              value: effects.echoDelayMs,
              min: 80,
              max: 600,
              unit: 'ms',
              onChanged: (value) =>
                  handler.setSoundEffects(handler.soundEffectsNotifier.value.copyWith(echoDelayMs: value)),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(context.tr('8D Audio')),
            value: effects.orbitEnabled,
            onChanged: (enabled) => handler.setSoundEffects(effects.copyWith(orbitEnabled: enabled)),
          ),
          if (effects.orbitEnabled) ...[
            _EffectSlider(
              label: '8D intensity',
              value: effects.orbitIntensity,
              onChanged: (value) =>
                  handler.setSoundEffects(handler.soundEffectsNotifier.value.copyWith(orbitIntensity: value)),
            ),
            _EffectSlider(
              label: '8D speed',
              value: effects.orbitSpeed,
              min: .5,
              max: 2.5,
              showMultiplier: true,
              onChanged: (value) =>
                  handler.setSoundEffects(handler.soundEffectsNotifier.value.copyWith(orbitSpeed: value)),
            ),
          ],
        ],
      );
    },
  );
}

class _EffectSlider extends StatefulWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final bool showMultiplier;
  final String? unit;
  final Future<void> Function(double) onChanged;

  const _EffectSlider({
    required this.label,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.showMultiplier = false,
    this.unit,
  });

  @override
  State<_EffectSlider> createState() => _EffectSliderState();
}

class _EffectSliderState extends State<_EffectSlider> {
  double? _preview;

  @override
  Widget build(BuildContext context) {
    final value = _preview ?? widget.value;
    final label = context.tr(widget.label);
    final formatted = widget.unit != null
        ? '${value.round()} ${widget.unit}'
        : widget.showMultiplier
        ? '${value.toStringAsFixed(1)}×'
        : '${(value * 100).round()}%';
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: Text(label)),
            Text(formatted, textDirection: TextDirection.ltr),
          ],
        ),
        Semantics(
          label: label,
          child: Slider(
            value: value,
            min: widget.min,
            max: widget.max,
            divisions: 20,
            label: formatted,
            onChanged: (value) => setState(() => _preview = value),
            onChangeEnd: (value) async {
              try {
                await widget.onChanged(value);
              } finally {
                if (mounted) setState(() => _preview = null);
              }
            },
          ),
        ),
      ],
    );
  }
}
