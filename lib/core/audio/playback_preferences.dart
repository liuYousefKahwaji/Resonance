import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'equalizer_settings.dart';
export 'equalizer_settings.dart';
import 'playback_range.dart';
export 'playback_range.dart';
import 'multi_cut.dart';

enum PlaybackSettingsScope { global, perTrack }

enum ReverbMode { off, room, hall }

enum AdditionalAudioEffect {
  off('Off'),
  tape('Tape'),
  vinyl('Vinyl'),
  echo('Echo'),
  chorus('Stereo Chorus'),
  radio('Lo-fi Radio'),
  nightListening('Night Listening');

  const AdditionalAudioEffect(this.label);
  final String label;
}

@immutable
class SoundEffectsSettings {
  const SoundEffectsSettings({
    this.reverb = ReverbMode.off,
    this.reverbIntensity = .45,
    this.orbitEnabled = false,
    this.orbitIntensity = .45,
    this.orbitSpeed = 1,
    this.additionalEffect = AdditionalAudioEffect.off,
    this.additionalIntensity = .45,
    this.echoDelayMs = 280,
  });

  final ReverbMode reverb;
  final double reverbIntensity;
  final bool orbitEnabled;
  final double orbitIntensity;

  /// Multiplier for one 8D cycle every 5.6 seconds at normal speed.
  final double orbitSpeed;
  final AdditionalAudioEffect additionalEffect;
  final double additionalIntensity;
  final double echoDelayMs;

  bool get hasReverb => reverb != ReverbMode.off && reverbIntensity > 0;
  bool get hasOrbit => orbitEnabled && orbitIntensity > 0;
  bool get hasAdditionalEffect => additionalEffect != AdditionalAudioEffect.off && additionalIntensity > 0;
  bool get isActive => hasReverb || hasOrbit || hasAdditionalEffect;

  SoundEffectsSettings copyWith({
    ReverbMode? reverb,
    double? reverbIntensity,
    bool? orbitEnabled,
    double? orbitIntensity,
    double? orbitSpeed,
    AdditionalAudioEffect? additionalEffect,
    double? additionalIntensity,
    double? echoDelayMs,
  }) => SoundEffectsSettings(
    reverb: reverb ?? this.reverb,
    reverbIntensity: reverbIntensity ?? this.reverbIntensity,
    orbitEnabled: orbitEnabled ?? this.orbitEnabled,
    orbitIntensity: orbitIntensity ?? this.orbitIntensity,
    orbitSpeed: orbitSpeed ?? this.orbitSpeed,
    additionalEffect: additionalEffect ?? this.additionalEffect,
    additionalIntensity: additionalIntensity ?? this.additionalIntensity,
    echoDelayMs: echoDelayMs ?? this.echoDelayMs,
  );

  Map<String, Object> toJson() => {
    'reverb': reverb.name,
    'reverbIntensity': reverbIntensity,
    'orbitEnabled': orbitEnabled,
    'orbitIntensity': orbitIntensity,
    'orbitSpeed': orbitSpeed,
    'additionalEffect': additionalEffect.name,
    'additionalIntensity': additionalIntensity,
    'echoDelayMs': echoDelayMs,
  };

  factory SoundEffectsSettings.fromJson(Map value) => SoundEffectsSettings(
    reverb: ReverbMode.values.where((mode) => mode.name == value['reverb']).firstOrNull ?? ReverbMode.off,
    reverbIntensity: _effectValue(value['reverbIntensity'], .45, 0, 1),
    orbitEnabled: value['orbitEnabled'] == true,
    orbitIntensity: _effectValue(value['orbitIntensity'], .45, 0, 1),
    orbitSpeed: _effectValue(value['orbitSpeed'], 1, .5, 2.5),
    additionalEffect:
        AdditionalAudioEffect.values.where((effect) => effect.name == value['additionalEffect']).firstOrNull ??
        AdditionalAudioEffect.off,
    additionalIntensity: _effectValue(value['additionalIntensity'], .45, 0, 1),
    echoDelayMs: _effectValue(value['echoDelayMs'], 280, 80, 600),
  );

  static double _effectValue(Object? value, double fallback, double min, double max) =>
      value is num && value.isFinite ? value.toDouble().clamp(min, max) : fallback;

  @override
  bool operator ==(Object other) =>
      other is SoundEffectsSettings &&
      reverb == other.reverb &&
      reverbIntensity == other.reverbIntensity &&
      orbitEnabled == other.orbitEnabled &&
      orbitIntensity == other.orbitIntensity &&
      orbitSpeed == other.orbitSpeed &&
      additionalEffect == other.additionalEffect &&
      additionalIntensity == other.additionalIntensity &&
      echoDelayMs == other.echoDelayMs;

  @override
  int get hashCode => Object.hash(
    reverb,
    reverbIntensity,
    orbitEnabled,
    orbitIntensity,
    orbitSpeed,
    additionalEffect,
    additionalIntensity,
    echoDelayMs,
  );
}

/// Speed and pitch follow the same playback rate, like speeding up or slowing
/// down a recording. Manual values stay available when the preset is cleared.
enum PlaybackRatePreset {
  manual,
  nightcore(1.25),
  daycore(0.8);

  const PlaybackRatePreset([this.rate]);
  final double? rate;

  static PlaybackRatePreset fromStorage(Object? value) =>
      values.firstWhere((preset) => preset.name == value, orElse: () => manual);
}

@immutable
class PlaybackAdjustments {
  final double manualSpeed;
  final double manualPitch;
  final PlaybackRatePreset ratePreset;
  final EqualizerSettings equalizer;
  final double volumePercent;
  final SoundEffectsSettings effects;

  PlaybackAdjustments({
    double speed = 1.0,
    double pitch = 1.0,
    this.ratePreset = PlaybackRatePreset.manual,
    this.volumePercent = 0,
    this.effects = const SoundEffectsSettings(),
    EqualizerSettings? equalizer,
  }) : manualSpeed = speed,
       manualPitch = pitch,
       equalizer = equalizer ?? EqualizerSettings.flat;

  double get speed => ratePreset.rate ?? manualSpeed;
  double get pitch => ratePreset.rate ?? manualPitch;

  static final neutral = PlaybackAdjustments();

  PlaybackAdjustments copyWith({
    double? speed,
    double? pitch,
    PlaybackRatePreset? ratePreset,
    double? volumePercent,
    EqualizerSettings? equalizer,
    SoundEffectsSettings? effects,
  }) => PlaybackAdjustments(
    speed: speed ?? manualSpeed,
    pitch: pitch ?? manualPitch,
    ratePreset: ratePreset ?? this.ratePreset,
    equalizer: equalizer ?? this.equalizer,
    volumePercent: volumePercent ?? this.volumePercent,
    effects: effects ?? this.effects,
  );

  Map<String, Object?> toJson() => {
    'speed': manualSpeed,
    'pitch': manualPitch,
    if (ratePreset != PlaybackRatePreset.manual) 'ratePreset': ratePreset.name,
    if (effects != const SoundEffectsSettings()) 'soundEffects': effects.toJson(),
    'equalizer': equalizer.toJson(),
    'volumePercent': volumePercent,
  };

  factory PlaybackAdjustments.fromJson(Object? value) {
    if (value is! Map) return neutral;
    final speed = (value['speed'] as num?)?.toDouble() ?? 1.0;
    final pitch = (value['pitch'] as num?)?.toDouble() ?? 1.0;
    var equalizer = value.containsKey('equalizer')
        ? EqualizerSettings.fromJson(value['equalizer'])
        : EqualizerSettings.fromLegacyBass((value['bass'] as num?)?.toDouble() ?? 0);
    final volume = value['volumePercent'] is num ? (value['volumePercent'] as num).toDouble() : 0.0;
    final savedEffects = value['soundEffects'];
    final legacyEffect = savedEffects is Map ? null : value['soundEffect'];
    final slowed = legacyEffect == 'slowedReverb' || legacyEffect == 'slowedBassReverb';
    final intensity = SoundEffectsSettings._effectValue(value['effectIntensity'], .45, 0, 1);
    final effects = savedEffects is Map
        ? SoundEffectsSettings.fromJson(savedEffects)
        : SoundEffectsSettings(
            reverb: switch (legacyEffect) {
              'room' => ReverbMode.room,
              'hall' || 'slowedReverb' || 'slowedBassReverb' => ReverbMode.hall,
              _ => ReverbMode.off,
            },
            reverbIntensity: legacyEffect == 'eightD' ? .45 : intensity,
            orbitEnabled: legacyEffect == 'eightD',
            orbitIntensity: legacyEffect == 'eightD' ? intensity : .45,
          );
    if (legacyEffect == 'slowedBassReverb' && intensity > 0 && !equalizer.isActive) {
      equalizer = equalizer.selectPreset(EqualizerPreset.bassBoost).copyWith(enabled: true);
    }
    return PlaybackAdjustments(
      speed: speed.clamp(0.5, 2.0),
      pitch: pitch.clamp(0.5, 2.0),
      ratePreset: slowed ? PlaybackRatePreset.daycore : PlaybackRatePreset.fromStorage(value['ratePreset']),
      effects: effects,
      equalizer: equalizer,
      volumePercent: volume.isFinite ? volume.clamp(-100, 100) : 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaybackAdjustments &&
          manualSpeed == other.manualSpeed &&
          manualPitch == other.manualPitch &&
          ratePreset == other.ratePreset &&
          effects == other.effects &&
          equalizer == other.equalizer &&
          volumePercent == other.volumePercent;

  @override
  int get hashCode => Object.hash(manualSpeed, manualPitch, ratePreset, equalizer, volumePercent, effects);
}

/// Positive trims use the same 1–2x range as the main volume booster, without
/// stacking two boosts. Reductions still work while the main booster is active.
double trackVolumeMultiplier(double percent, double mainVolume) {
  final trim = percent.isFinite ? percent.clamp(-100.0, 100.0) : 0.0;
  return mainVolume > 1.0 && trim > 0 ? 1.0 : 1.0 + trim / 100.0;
}

/// Returns a stable identity for preference data shared by local and streamed
/// tracks. YouTube identities deliberately ignore presentation URL variants.
String playbackTrackIdentity(String source, {bool? isWindowsOverride}) {
  final uri = Uri.tryParse(source);
  if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
    final host = uri.host.toLowerCase();
    if (host == 'youtu.be' && uri.pathSegments.isNotEmpty) {
      return 'youtube:${uri.pathSegments.first}';
    }
    if (host == 'youtube.com' || host.endsWith('.youtube.com')) {
      final videoId = uri.queryParameters['v'];
      if (videoId != null && videoId.isNotEmpty) return 'youtube:$videoId';
      final segments = uri.pathSegments;
      final marker = segments.indexWhere((segment) => segment == 'shorts' || segment == 'embed' || segment == 'live');
      if (marker >= 0 && marker + 1 < segments.length) return 'youtube:${segments[marker + 1]}';
    }
    return uri.replace(fragment: '').toString();
  }

  final normalized = p.normalize(p.absolute(source));
  return (isWindowsOverride ?? Platform.isWindows) ? normalized.toLowerCase() : normalized;
}

bool isLongFormTrack(Duration? duration) => duration != null && duration >= const Duration(minutes: 10);

bool isResumablePosition(Duration position, Duration duration) {
  if (!isLongFormTrack(duration) || position <= Duration.zero) return false;
  return position < duration - const Duration(seconds: 5);
}

class PlaybackPreferenceStore {
  static const _positionsKey = 'long_track_positions_v1';
  static const _adjustmentsKey = 'per_track_playback_settings_v2';
  static const _legacyAdjustmentsKey = 'per_track_playback_settings_v1';
  static const _maximumEntries = 512;
  static const rangesKey = 'per_track_playback_ranges_v1';

  final SharedPreferences _preferences;
  Map<String, Object> _ranges;
  Future<void> _rangeWriteQueue = Future<void>.value();
  Map<String, int> _positions;
  Map<String, PlaybackAdjustments> _adjustments;
  Future<void> _positionWriteQueue = Future<void>.value();
  Future<void> _adjustmentWriteQueue = Future<void>.value();

  PlaybackPreferenceStore._(this._preferences, this._positions, this._adjustments, this._ranges);

  static Future<PlaybackPreferenceStore> load({SharedPreferences? preferences}) async {
    final prefs = preferences ?? await SharedPreferences.getInstance();
    return PlaybackPreferenceStore._(
      prefs,
      _decodePositions(prefs.getString(_positionsKey)),
      _decodeAdjustments(prefs.getString(_adjustmentsKey) ?? prefs.getString(_legacyAdjustmentsKey)),
      _decodeRanges(prefs.getString(rangesKey)),
    );
  }

  PlaybackRange rangeFor(String source) => switch (_ranges[playbackTrackIdentity(source)]) {
    final PlaybackRange range => range,
    _ => PlaybackRange.full,
  };

  MultiCut? multiCutFor(String source) => switch (_ranges[playbackTrackIdentity(source)]) {
    final MultiCut cut => cut,
    _ => null,
  };

  Future<bool> saveRange(String source, PlaybackRange range) {
    if (source.startsWith('http://') || source.startsWith('https://')) {
      return Future.error(ArgumentError('Playback ranges require a local file.'));
    }
    if (range.bounded(null) != range) return Future.error(ArgumentError('Invalid playback range.'));
    return _saveEdit(source, range.isFull ? null : range);
  }

  Future<bool> saveMultiCut(String source, MultiCut cut) {
    if (source.startsWith('http://') || source.startsWith('https://')) {
      return Future.error(ArgumentError('Multi-Cut requires a local file.'));
    }
    return _saveEdit(source, cut);
  }

  Future<bool> _saveEdit(String source, Object? edit) {
    final operation = _rangeWriteQueue.then((_) async {
      final updated = Map<String, Object>.from(_ranges);
      final identity = playbackTrackIdentity(source);
      if (edit == null) {
        updated.remove(identity);
      } else {
        updated[identity] = edit;
      }
      final written = await _preferences.setString(
        rangesKey,
        jsonEncode({
          for (final entry in updated.entries)
            entry.key: switch (entry.value) {
              final PlaybackRange range => range.toJson(),
              final MultiCut cut => cut.toJson(),
              _ => throw StateError('Unrecognized playback edit'),
            },
        }),
      );
      if (written) _ranges = updated;
      return written;
    });
    _rangeWriteQueue = operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return operation;
  }

  static Map<String, Object> _decodeRanges(String? encoded) {
    try {
      final decoded = jsonDecode(encoded ?? '{}');
      if (decoded is! Map) return {};
      final ranges = <String, Object>{};
      for (final entry in decoded.entries) {
        if (entry.key is! String) continue;
        final edit =
            MultiCut.fromJson(entry.value) ??
            (PlaybackRange.validJson(entry.value) ? PlaybackRange.fromJson(entry.value) : null);
        if (edit != null) ranges[entry.key as String] = edit;
      }
      return ranges;
    } catch (_) {
      return {};
    }
  }

  Duration? positionFor(String source) {
    final milliseconds = _positions[playbackTrackIdentity(source)];
    return milliseconds == null ? null : Duration(milliseconds: milliseconds);
  }

  PlaybackAdjustments adjustmentsFor(String source) =>
      _adjustments[playbackTrackIdentity(source)] ?? PlaybackAdjustments.neutral;

  Future<bool> savePosition(String source, Duration position) {
    final identity = playbackTrackIdentity(source);
    return _enqueuePositionWrite(() async {
      final updated = Map<String, int>.from(_positions);
      updated[identity] = position.inMilliseconds;
      _trimOldest(updated);
      final written = await _preferences.setString(_positionsKey, jsonEncode(updated));
      if (written) _positions = updated;
      return written;
    });
  }

  Future<bool> clearPosition(String source) {
    final identity = playbackTrackIdentity(source);
    return _enqueuePositionWrite(() async {
      if (!_positions.containsKey(identity)) return true;
      final updated = Map<String, int>.from(_positions)..remove(identity);
      final written = await _preferences.setString(_positionsKey, jsonEncode(updated));
      if (written) _positions = updated;
      return written;
    });
  }

  Future<bool> saveAdjustments(String source, PlaybackAdjustments adjustments, {bool preserveVolume = false}) {
    final identity = playbackTrackIdentity(source);
    return _enqueueAdjustmentWrite(() async {
      final updated = Map<String, PlaybackAdjustments>.from(_adjustments);
      updated[identity] = preserveVolume
          ? adjustments.copyWith(volumePercent: adjustmentsFor(source).volumePercent)
          : adjustments;
      _trimOldest(updated);
      final encoded = <String, Object?>{for (final entry in updated.entries) entry.key: entry.value.toJson()};
      final written = await _preferences.setString(_adjustmentsKey, jsonEncode(encoded));
      if (written) _adjustments = updated;
      return written;
    });
  }

  Future<bool> saveTrackVolume(String source, double percent) {
    final identity = playbackTrackIdentity(source);
    return _enqueueAdjustmentWrite(() async {
      final updated = Map<String, PlaybackAdjustments>.from(_adjustments);
      updated[identity] = adjustmentsFor(source).copyWith(volumePercent: percent.clamp(-100, 100));
      _trimOldest(updated);
      final written = await _preferences.setString(
        _adjustmentsKey,
        jsonEncode({for (final entry in updated.entries) entry.key: entry.value.toJson()}),
      );
      if (written) _adjustments = updated;
      return written;
    });
  }

  Future<bool> clearAdjustments(String source) {
    final identity = playbackTrackIdentity(source);
    return _enqueueAdjustmentWrite(() async {
      if (!_adjustments.containsKey(identity)) return true;
      final updated = Map<String, PlaybackAdjustments>.from(_adjustments)..remove(identity);
      final encoded = <String, Object?>{for (final entry in updated.entries) entry.key: entry.value.toJson()};
      final written = await _preferences.setString(_adjustmentsKey, jsonEncode(encoded));
      if (written) _adjustments = updated;
      return written;
    });
  }

  Future<bool> _enqueuePositionWrite(Future<bool> Function() write) {
    final operation = _positionWriteQueue.then((_) => write());
    _positionWriteQueue = operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return operation;
  }

  Future<bool> _enqueueAdjustmentWrite(Future<bool> Function() write) {
    final operation = _adjustmentWriteQueue.then((_) => write());
    _adjustmentWriteQueue = operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return operation;
  }

  static Map<String, int> _decodePositions(String? encoded) {
    if (encoded == null || encoded.isEmpty) return {};
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! Map) return {};
      return <String, int>{
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is num && (entry.value as num) >= 0)
            entry.key as String: (entry.value as num).round(),
      };
    } catch (_) {
      return {};
    }
  }

  static Map<String, PlaybackAdjustments> _decodeAdjustments(String? encoded) {
    if (encoded == null || encoded.isEmpty) return {};
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! Map) return {};
      return <String, PlaybackAdjustments>{
        for (final entry in decoded.entries)
          if (entry.key is String) entry.key as String: PlaybackAdjustments.fromJson(entry.value),
      };
    } catch (_) {
      return {};
    }
  }

  static void _trimOldest<T>(Map<String, T> values) {
    while (values.length > _maximumEntries) {
      values.remove(values.keys.first);
    }
  }
}
