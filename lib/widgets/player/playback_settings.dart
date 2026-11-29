import 'package:resonance/widgets/common/resonance_dialog.dart';
import 'package:resonance/l10n/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:audio_service/audio_service.dart';
import 'package:provider/provider.dart';
import 'package:resonance/core/audio/audio_service.dart';
import 'package:resonance/core/audio/playback_preferences.dart';
import 'package:resonance/screens/settings/equalizer_screen.dart';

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

  Future<void> _setPreset(PlaybackRatePreset? preset) async {
    if (preset == null || changingPreset) return;
    setState(() => changingPreset = true);
    try {
      await widget.handler.setPlaybackRatePreset(preset);
    } finally {
      if (mounted) setState(() => changingPreset = false);
    }
  }

  Widget _rateSlider({
    required String label,
    required Key key,
    required double value,
    required bool locked,
    required ValueChanged<double>? onChanged,
  }) {
    final theme = Theme.of(context);
    final number = '${value.toStringAsFixed(locked ? 2 : 1)}x';
    final style = TextStyle(fontWeight: FontWeight.bold, color: locked ? theme.colorScheme.onSurfaceVariant : null);
    return Row(
      children: [
        Text(label, style: style),
        const SizedBox(width: 8),
        Expanded(
          child: Semantics(
            label: label,
            child: Slider(
              key: key,
              value: value.clamp(0.5, 2.0),
              min: 0.5,
              max: 2.0,
              divisions: locked ? null : 15,
              label: number,
              onChanged: onChanged,
            ),
          ),
        ),
        Text(number, style: style, textDirection: TextDirection.ltr),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ResonanceDialog(
      title: Text(context.tr("Playback Settings")),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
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
                      onSelectionChanged: changingScope || changingPreset
                          ? null
                          : (selection) => _setScope(selection.first),
                    ),
                    const SizedBox(height: 7),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      child: Text(
                        scope == PlaybackSettingsScope.global
                            ? context.tr("Use the same speed, pitch, and equalizer for every track.")
                            : context.tr("Remember these settings separately for each track."),
                        key: ValueKey(scope),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              ListenableBuilder(
                listenable: Listenable.merge([
                  widget.handler.playbackRatePresetNotifier,
                  widget.handler.speedNotifier,
                  widget.handler.pitchNotifier,
                ]),
                builder: (context, _) {
                  final handler = widget.handler;
                  final preset = handler.playbackRatePresetNotifier.value;
                  final locked = preset != PlaybackRatePreset.manual;
                  final busy = changingScope || changingPreset;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      InputDecorator(
                        decoration: InputDecoration(labelText: context.tr('Speed and pitch preset')),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<PlaybackRatePreset>(
                            key: const Key('playback-rate-preset'),
                            isDense: true,
                            isExpanded: true,
                            value: preset,
                            onChanged: busy ? null : _setPreset,
                            items: [
                              for (final (value, name) in const [
                                (PlaybackRatePreset.manual, 'Manual'),
                                (PlaybackRatePreset.nightcore, 'Nightcore'),
                                (PlaybackRatePreset.daycore, 'Daycore'),
                              ])
                                DropdownMenuItem(value: value, child: Text(context.tr(name))),
                            ],
                          ),
                        ),
                      ),
                      if (locked)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            context.tr('This preset links and locks speed and pitch.'),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      const SizedBox(height: 8),
                      _rateSlider(
                        label: context.tr('Speed'),
                        key: const Key('playback-speed-slider'),
                        value: handler.speedNotifier.value,
                        locked: locked,
                        onChanged: locked || busy ? null : handler.setSpeed,
                      ),
                      _rateSlider(
                        label: context.tr('Pitch'),
                        key: const Key('playback-pitch-slider'),
                        value: handler.pitchNotifier.value,
                        locked: locked,
                        onChanged: locked || busy ? null : handler.setPitch,
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 20),
              StreamBuilder<MediaItem?>(
                stream: widget.handler.mediaItem,
                initialData: widget.handler.mediaItem.value,
                builder: (context, trackSnapshot) => AnimatedBuilder(
                  animation: Listenable.merge([
                    widget.handler.volumeNotifier,
                    widget.handler.trackVolumePercentNotifier,
                  ]),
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
                              child: Text(
                                context.tr("This track’s volume"),
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
                            IconButton(
                              tooltip: context.tr("Reset track volume"),
                              onPressed: track == null || percent == 0
                                  ? null
                                  : () => widget.handler.setTrackVolumePercent(0),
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
                        Slider(
                          key: const Key('track-volume-slider'),
                          value: percent,
                          min: -100,
                          max: 100,
                          divisions: 200,
                          label: label,
                          onChanged: track == null ? null : (value) => widget.handler.setTrackVolumePercent(value),
                        ),
                        Text(
                          boosted
                              ? context.tr(
                                  "Main volume boost is active. Positive track boosts are paused; reductions still apply.",
                                )
                              : context.tr(
                                  "Saved for this song only. −100% mutes it; +100% matches the maximum volume boost.",
                                ),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 20),
                      ],
                    );
                  },
                ),
              ),
              ValueListenableBuilder<EqualizerSettings>(
                valueListenable: widget.handler.equalizerNotifier,
                builder: (context, equalizer, _) => Semantics(
                  button: true,
                  label: context.tr("Open equalizer, current preset {0}", [context.tr(equalizer.preset.label)]),
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.equalizer_rounded),
                    title: Text(context.tr("Equalizer"), style: TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text(
                      equalizer.enabled ? context.tr(equalizer.preset.label) : context.tr("Off"),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.push<void>(
                        context,
                        MaterialPageRoute<void>(builder: (_) => EqualizerScreen(handler: widget.handler)),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: changingScope || changingPreset
              ? null
              : () async {
                  await widget.handler.resetPlaybackAdjustments();
                  await widget.handler.setTrackVolumePercent(0);
                },
          child: Text(context.tr("Reset")),
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr("Close"))),
      ],
    );
  }
}
