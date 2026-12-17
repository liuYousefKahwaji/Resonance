import '../../screens/studio/studio_screen.dart';
import '../../screens/studio/playback_presets.dart';
import 'package:resonance/core/audio/track_audio_renderer.dart';
import 'package:resonance/widgets/player/track_audio_actions.dart';
import 'package:resonance/widgets/common/resonance_dialog.dart';
import 'package:resonance/l10n/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:audio_service/audio_service.dart';
import 'package:provider/provider.dart';
import 'package:resonance/core/audio/audio_service.dart';
import 'package:resonance/core/audio/playback_preferences.dart';
import 'package:resonance/screens/settings/equalizer_screen.dart';
import 'package:resonance/widgets/player/sound_effects_controls.dart';

class PlaybackSettings extends StatelessWidget {
  const PlaybackSettings({super.key});

  @override
  Widget build(BuildContext context) {
    final handler = Provider.of<PlayerHandler>(context);
    return IconButton(
      icon: const Icon(Icons.tune_rounded),
      tooltip: context.tr("Playback Settings"),
      onPressed: () => showPlaybackSettings(context, handler: handler),
    );
  }
}

Future<void> showPlaybackSettings(BuildContext context, {PlayerHandler? handler}) => showResonanceDialog<void>(
  context: context,
  builder: (_) => _PlaybackSettingsDialog(handler: handler ?? context.read<PlayerHandler>()),
);

class _PlaybackSettingsDialog extends StatefulWidget {
  final PlayerHandler handler;
  const _PlaybackSettingsDialog({required this.handler});

  @override
  State<_PlaybackSettingsDialog> createState() => _PlaybackSettingsDialogState();
}

class _PlaybackSettingsDialogState extends State<_PlaybackSettingsDialog> {
  bool changingScope = false;
  bool changingPreset = false;

  Future<void> _setScope(PlaybackSettingsScope scope) async {
    if (changingScope || scope == widget.handler.playbackSettingsScopeNotifier.value) return;
    setState(() => changingScope = true);
    try {
      await widget.handler.setPlaybackSettingsScope(scope);
    } finally {
      if (mounted) setState(() => changingScope = false);
    }
  }

  Future<void> _applyPreset(Future<void> Function() apply) async {
    if (changingPreset) return;
    setState(() => changingPreset = true);
    try {
      await apply();
    } finally {
      if (mounted) setState(() => changingPreset = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final locked = widget.handler.temporaryMix && widget.handler.currentMixLocked;
    final busy = changingScope || changingPreset || locked;
    return ResonanceDialog(
      title: Text(context.tr('Playback Settings')),
      content: SizedBox(
        width: 376,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!locked)
                PlaybackPresetBar(
                  adjustments: widget.handler.presetAdjustments,
                  handler: widget.handler,
                  onApply: (value) => _applyPreset(() => widget.handler.applyCurrentPreset(value)),
                ),
              if (!locked)
                if (widget.handler.mediaItem.value case final track?)
                  ListTile(
                    leading: const Icon(Icons.graphic_eq),
                    title: Text(context.tr('Open in Studio')),
                    onTap: () => openStudio(context, widget.handler, track.id, track.title),
                  ),
              ..._presetControls(busy),
              const Divider(height: 28),
              if (locked) Text(context.tr('Add this track to a playlist to customize its sound.')),
              IgnorePointer(ignoring: locked, child: _trackVolume()),
              _applyEffectsAction(),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr('Close'))),
        FilledButton.tonalIcon(
          onPressed: (busy && !locked)
              ? null
              : () => Navigator.of(
                  context,
                ).push<void>(MaterialPageRoute<void>(builder: (_) => _ManualPlaybackPage(handler: widget.handler))),
          icon: const Icon(Icons.tune_rounded, size: 18),
          label: Text(context.tr('Manual controls')),
        ),
      ],
    );
  }

  Widget _applyEffectsAction() => ValueListenableBuilder<PlaybackSettingsScope>(
    valueListenable: widget.handler.playbackSettingsScopeNotifier,
    builder: (context, scope, _) {
      if (scope != PlaybackSettingsScope.perTrack && !widget.handler.temporaryMix) return const SizedBox.shrink();
      return StreamBuilder<MediaItem?>(
        stream: widget.handler.mediaItem,
        initialData: widget.handler.mediaItem.value,
        builder: (context, snapshot) {
          final track = snapshot.data;
          if (track == null ||
              widget.handler.isExternal(track.id) ||
              Uri.tryParse(track.id)?.hasAuthority == true ||
              trackAudioCodec(track.id) == null) {
            return const SizedBox.shrink();
          }
          return Padding(
            padding: const EdgeInsets.only(top: 12),
            child: OutlinedButton.icon(
              onPressed: () =>
                  showTrackAudioAction(context, widget.handler, track.id, track.title, TrackAudioAction.apply),
              icon: const Icon(Icons.save_outlined),
              label: Text(context.tr('Apply effects to file')),
            ),
          );
        },
      );
    },
  );

  List<Widget> _presetControls(bool busy) {
    final handler = widget.handler;
    return [
      if (handler.temporaryMix) ...[
        Text(
          context.tr(handler.isEdition(handler.mediaItem.value!.id) ? 'Resonance track' : 'Preview settings'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (handler.canResetSenderMix)
          TextButton.icon(
            onPressed: busy ? null : () => _applyPreset(handler.resetSenderMix),
            icon: const Icon(Icons.restore),
            label: Text(context.tr('Reset to sender’s mix')),
          ),
      ] else
        ValueListenableBuilder<PlaybackSettingsScope>(
          valueListenable: widget.handler.playbackSettingsScopeNotifier,
          builder: (context, scope, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                context.tr("Apply settings to"),
                style: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              SegmentedButton<PlaybackSettingsScope>(
                key: const Key('playback-scope-selector'),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment<PlaybackSettingsScope>(
                    value: PlaybackSettingsScope.global,
                    label: Text(context.tr("All tracks")),
                    icon: Icon(Icons.library_music_rounded),
                  ),
                  ButtonSegment<PlaybackSettingsScope>(
                    value: PlaybackSettingsScope.perTrack,
                    label: Text(context.tr("Per track")),
                    icon: Icon(Icons.music_note_rounded),
                  ),
                ],
                selected: {scope},
                onSelectionChanged: changingScope || changingPreset ? null : (selection) => _setScope(selection.first),
              ),
              const SizedBox(height: 7),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: Text(
                  scope == PlaybackSettingsScope.global
                      ? context.tr("Use the same playback adjustments for every track.")
                      : context.tr("Remember these settings separately for each track."),
                  key: ValueKey(scope),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
      const SizedBox(height: 18),
      ValueListenableBuilder(
        valueListenable: handler.playbackRatePresetNotifier,
        builder: (context, preset, _) => _presetPicker<PlaybackRatePreset>(
          key: const Key('playback-rate-preset'),
          label: 'Speed and pitch',
          value: preset,
          options: {
            PlaybackRatePreset.manual: 'Manual',
            PlaybackRatePreset.nightcore: 'Nightcore',
            PlaybackRatePreset.daycore: 'Daycore',
          },
          onChanged: busy ? null : (preset) => _applyPreset(() => handler.setPlaybackRatePreset(preset!)),
        ),
      ),
      const SizedBox(height: 12),
      ValueListenableBuilder(
        valueListenable: handler.equalizerNotifier,
        builder: (context, eq, _) => _presetPicker<EqualizerPreset>(
          key: const Key('playback-eq-preset'),
          label: 'Equalizer',
          value: eq.enabled ? eq.preset : null,
          options: {
            for (final preset in EqualizerPreset.values)
              if (preset != EqualizerPreset.custom || eq.hasRememberedCustom || eq.preset == preset)
                preset: preset.label,
          },
          offLabel: 'Off',
          onChanged: busy
              ? null
              : (preset) => _applyPreset(
                  () => handler.setEqualizer(
                    preset == null ? eq.copyWith(enabled: false) : eq.selectPreset(preset).copyWith(enabled: true),
                  ),
                ),
        ),
      ),
      const SizedBox(height: 12),
      ListenableBuilder(
        listenable: Listenable.merge([handler.soundEffectsNotifier, handler.soundEffectsAvailableNotifier]),
        builder: (context, _) {
          final effects = handler.soundEffectsNotifier.value;
          final basePreset = switch ((effects.reverb, effects.orbitEnabled)) {
            (ReverbMode.off, false) => 'off',
            (ReverbMode.off, true) => 'orbit',
            (_, true) => 'combined',
            (ReverbMode.room, false) => 'room',
            (ReverbMode.hall, false) => 'hall',
          };
          final added = effects.additionalEffect != AdditionalAudioEffect.off;
          final preset = added ? (basePreset == 'off' ? effects.additionalEffect.name : 'custom') : basePreset;
          return _presetPicker<String>(
            key: const Key('playback-sound-effects'),
            label: 'Sound Effects',
            value: preset,
            helper: handler.soundEffectsAvailableNotifier.value
                ? null
                : 'Sound effects are unavailable on this output.',
            options: {
              'off': 'Off',
              if (preset == 'combined')
                'combined': effects.reverb == ReverbMode.room ? 'Room + 8D Audio' : 'Hall + 8D Audio',
              if (preset == 'custom') 'custom': 'Custom',
              'room': 'Room',
              'hall': 'Hall',
              'orbit': '8D Audio',
              for (final effect in AdditionalAudioEffect.values.skip(1)) effect.name: effect.label,
            },
            onChanged: busy
                ? null
                : (selected) {
                    if (selected == null || selected == 'combined' || selected == 'custom') return;
                    final reverb = switch (selected) {
                      'room' => ReverbMode.room,
                      'hall' => ReverbMode.hall,
                      _ => ReverbMode.off,
                    };
                    final additional = AdditionalAudioEffect.values
                        .where((effect) => effect.name == selected)
                        .firstOrNull;
                    _applyPreset(
                      () => handler.setSoundEffects(
                        effects.copyWith(
                          reverb: reverb,
                          orbitEnabled: selected == 'orbit',
                          additionalEffect: additional ?? AdditionalAudioEffect.off,
                        ),
                      ),
                    );
                  },
          );
        },
      ),
    ];
  }

  Widget _presetPicker<T extends Object>({
    required Key key,
    required String label,
    required T? value,
    required Map<T, String> options,
    String? offLabel,
    String? helper,
    required ValueChanged<T?>? onChanged,
  }) => InputDecorator(
    decoration: InputDecoration(labelText: context.tr(label), helperText: helper == null ? null : context.tr(helper)),
    child: DropdownButtonHideUnderline(
      child: DropdownButton<T>(
        key: key,
        isDense: true,
        isExpanded: true,
        value: value,
        hint: offLabel == null ? null : Text(context.tr(offLabel)),
        onChanged: onChanged,
        items: [
          if (offLabel != null) DropdownMenuItem<T>(child: Text(context.tr(offLabel))),
          for (final entry in options.entries)
            DropdownMenuItem(
              value: entry.key,
              child: Text(context.tr(entry.value), overflow: TextOverflow.ellipsis),
            ),
        ],
      ),
    ),
  );

  Widget _trackVolume() => StreamBuilder<MediaItem?>(
    stream: widget.handler.mediaItem,
    initialData: widget.handler.mediaItem.value,
    builder: (context, trackSnapshot) => AnimatedBuilder(
      animation: Listenable.merge([widget.handler.volumeNotifier, widget.handler.trackVolumePercentNotifier]),
      builder: (context, _) {
        final track = trackSnapshot.data;
        final percent = widget.handler.trackVolumePercentNotifier.value;
        final boosted = widget.handler.volumeNotifier.value > 1;
        final label = '${percent > 0 ? '+' : ''}${percent.round()}%';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(context.tr("This track’s volume"), style: TextStyle(fontWeight: FontWeight.bold)),
                ),
                Text(
                  label,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                  textDirection: TextDirection.ltr,
                ),
                IconButton(
                  tooltip: context.tr("Reset track volume"),
                  onPressed: track == null || percent == 0 ? null : () => widget.handler.setTrackVolumePercent(0),
                  icon: const Icon(Icons.restart_alt_rounded, size: 18),
                ),
              ],
            ),
            Text(
              track?.title ?? context.tr("Play a track to adjust its volume."),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            _SteppedSlider(
              sliderKey: const Key('track-volume-slider'),
              label: 'This track’s volume',
              decreaseLabel: 'Decrease track volume',
              increaseLabel: 'Increase track volume',
              formattedValue: label,
              value: percent,
              min: -100,
              max: 100,
              divisions: 200,
              step: 5,
              onChanged: track == null ? null : widget.handler.setTrackVolumePercent,
            ),
            Text(
              boosted
                  ? context.tr("Main volume boost is active. Positive track boosts are paused; reductions still apply.")
                  : context.tr("Saved for this song only. −100% mutes it; +100% matches the maximum volume boost."),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        );
      },
    ),
  );
}

class _ManualPlaybackPage extends StatefulWidget {
  const _ManualPlaybackPage({required this.handler});

  final PlayerHandler handler;

  @override
  State<_ManualPlaybackPage> createState() => _ManualPlaybackPageState();
}

class _ManualPlaybackPageState extends State<_ManualPlaybackPage> {
  bool _applying = false;

  Future<void> _apply(Future<void> Function() adjust) async {
    if (_applying) return;
    setState(() => _applying = true);
    try {
      await adjust();
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.tr('Manual controls')),
      actions: [
        Padding(
          padding: const EdgeInsetsDirectional.only(end: 12),
          child: TextButton(
            onPressed: _applying || (widget.handler.temporaryMix && widget.handler.currentMixLocked)
                ? null
                : () => _apply(widget.handler.resetPlaybackAdjustments),
            child: Text(context.tr('Reset')),
          ),
        ),
      ],
    ),
    body: SafeArea(
      child: IgnorePointer(
        ignoring: widget.handler.temporaryMix && widget.handler.currentMixLocked,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 860;
            final playback = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _rateControls(),
                const SizedBox(height: 24),
                EqualizerControls(handler: widget.handler, showPresets: false),
              ],
            );
            final effects = SoundEffectsControls(handler: widget.handler);
            return SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(wide ? 32 : 16, 24, wide ? 32 : 16, 32),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1240),
                  child: wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 6, child: playback),
                            const SizedBox(width: 40),
                            Expanded(flex: 4, child: effects),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [playback, const Divider(height: 36), effects],
                        ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );

  Widget _rateControls() {
    final handler = widget.handler;
    return ListenableBuilder(
      listenable: Listenable.merge([handler.playbackRatePresetNotifier, handler.speedNotifier, handler.pitchNotifier]),
      builder: (context, _) {
        final locked = handler.playbackRatePresetNotifier.value != PlaybackRatePreset.manual;
        final enabled = !locked && !_applying;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.tr('Speed and pitch'), style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            _rateControl(
              label: 'Speed',
              key: const Key('playback-speed-slider'),
              value: handler.speedNotifier.value,
              locked: locked,
              decreaseLabel: 'Decrease speed',
              increaseLabel: 'Increase speed',
              onChanged: enabled ? handler.setSpeed : null,
            ),
            _rateControl(
              label: 'Pitch',
              key: const Key('playback-pitch-slider'),
              value: handler.pitchNotifier.value,
              locked: locked,
              decreaseLabel: 'Decrease pitch',
              increaseLabel: 'Increase pitch',
              onChanged: enabled ? handler.setPitch : null,
            ),
            if (locked)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: _applying
                      ? null
                      : () => _apply(() => handler.setPlaybackRatePreset(PlaybackRatePreset.manual)),
                  child: Text(context.tr('Use manual speed and pitch')),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _rateControl({
    required String label,
    required Key key,
    required double value,
    required bool locked,
    required String decreaseLabel,
    required String increaseLabel,
    required ValueChanged<double>? onChanged,
  }) {
    final formatted = '${value.toStringAsFixed(locked ? 2 : 1)}x';
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: Text(context.tr(label))),
            Text(formatted, textDirection: TextDirection.ltr),
          ],
        ),
        _SteppedSlider(
          sliderKey: key,
          label: label,
          decreaseLabel: decreaseLabel,
          increaseLabel: increaseLabel,
          formattedValue: formatted,
          value: value.clamp(0.5, 2.0),
          min: 0.5,
          max: 2.0,
          divisions: locked ? null : 15,
          step: 0.1,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _SteppedSlider extends StatelessWidget {
  const _SteppedSlider({
    required this.sliderKey,
    required this.label,
    required this.decreaseLabel,
    required this.increaseLabel,
    required this.formattedValue,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.step,
    required this.onChanged,
  });

  final Key sliderKey;
  final String label;
  final String decreaseLabel;
  final String increaseLabel;
  final String formattedValue;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final double step;
  final ValueChanged<double>? onChanged;

  void _changeBy(double delta) =>
      onChanged?.call(((value + delta) * 100).roundToDouble().clamp(min * 100, max * 100) / 100);

  @override
  Widget build(BuildContext context) => Row(
    children: [
      IconButton(
        tooltip: context.tr(decreaseLabel),
        onPressed: onChanged == null || value <= min ? null : () => _changeBy(-step),
        icon: const Icon(Icons.remove_rounded, size: 20),
      ),
      Expanded(
        child: Semantics(
          label: context.tr(label),
          child: Slider(
            key: sliderKey,
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            label: formattedValue,
            onChanged: onChanged,
          ),
        ),
      ),
      IconButton(
        tooltip: context.tr(increaseLabel),
        onPressed: onChanged == null || value >= max ? null : () => _changeBy(step),
        icon: const Icon(Icons.add_rounded, size: 20),
      ),
    ],
  );
}
