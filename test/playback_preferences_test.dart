import 'package:flutter_test/flutter_test.dart';
import 'package:resonance/core/audio/playback_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('saved combination presets split into independent settings', () {
    final old = PlaybackAdjustments.fromJson({
      'speed': 1.3,
      'pitch': .9,
      'ratePreset': 'nightcore',
      'soundEffect': 'slowedBassReverb',
      'effectIntensity': .6,
    });
    expect(old.ratePreset, PlaybackRatePreset.daycore);
    expect((old.speed, old.pitch), (.8, .8));
    expect(old.equalizer.preset, EqualizerPreset.bassBoost);
    expect(old.effects.reverb, ReverbMode.hall);
    expect(old.effects.reverbIntensity, .6);

    final combined = old.copyWith(effects: old.effects.copyWith(orbitEnabled: true, orbitSpeed: 1.9));
    expect(PlaybackAdjustments.fromJson(combined.toJson()), combined);
    final dry = combined.copyWith(effects: const SoundEffectsSettings());
    expect(dry.ratePreset, PlaybackRatePreset.daycore);
    expect(dry.equalizer, old.equalizer);
    expect(dry.copyWith(ratePreset: PlaybackRatePreset.manual).speed, 1.3);
    expect(dry.copyWith(ratePreset: PlaybackRatePreset.manual).pitch, .9);
  });

  test('track volume survives reload, URL variants, and concurrent effect saves', () async {
    var store = await PlaybackPreferenceStore.load();
    await Future.wait([
      store.saveTrackVolume('https://youtu.be/volume1', 65),
      store.saveAdjustments(
        'https://www.youtube.com/watch?v=volume1',
        PlaybackAdjustments(speed: 1.3),
        preserveVolume: true,
      ),
      store.saveTrackVolume('https://youtu.be/volume2', -40),
    ]);
    store = await PlaybackPreferenceStore.load();
    expect(store.adjustmentsFor('https://youtu.be/volume1').volumePercent, 65);
    expect(store.adjustmentsFor('https://youtu.be/volume1').speed, 1.3);
    expect(store.adjustmentsFor('https://youtu.be/volume2').volumePercent, -40);
    expect(store.adjustmentsFor('other').volumePercent, 0);
    await store.saveTrackVolume('https://youtu.be/volume1', 0);
    expect(store.adjustmentsFor('https://youtu.be/volume1').speed, 1.3);
    expect(PlaybackAdjustments.fromJson({'volumePercent': 999}).volumePercent, 100);
    expect(PlaybackAdjustments.fromJson({'volumePercent': double.nan}).volumePercent, 0);
  });

  test('track volume matches booster strength without stacking positive boosts', () {
    expect(trackVolumeMultiplier(-100, 1), 0);
    expect(trackVolumeMultiplier(0, 1), 1);
    expect(trackVolumeMultiplier(100, 1), 2);
    expect(trackVolumeMultiplier(50, .8), 1.5);
    expect(trackVolumeMultiplier(100, 1.5), 1);
    expect(trackVolumeMultiplier(-50, 1.5), .5);
  });

  test('stable identity normalizes Windows paths and YouTube URL variants', () {
    expect(
      playbackTrackIdentity(r'C:\Music\Album\..\Track.mp3', isWindowsOverride: true),
      playbackTrackIdentity(r'c:\music\Track.mp3', isWindowsOverride: true),
    );
    expect(
      playbackTrackIdentity('https://youtu.be/abc123?t=90'),
      playbackTrackIdentity('https://www.youtube.com/watch?v=abc123&list=xyz'),
    );
  });

  test('only useful positions in tracks at least ten minutes are resumable', () {
    expect(isResumablePosition(const Duration(minutes: 2), const Duration(minutes: 9, seconds: 59)), isFalse);
    expect(isResumablePosition(const Duration(minutes: 2), const Duration(minutes: 10)), isTrue);
    expect(isResumablePosition(const Duration(minutes: 9, seconds: 58), const Duration(minutes: 10)), isFalse);
  });

  test('position saves replace the previous value and can be cleared', () async {
    final store = await PlaybackPreferenceStore.load();
    await store.savePosition('https://youtu.be/abc123', const Duration(minutes: 2));
    await store.savePosition('https://www.youtube.com/watch?v=abc123', const Duration(minutes: 3));

    expect(store.positionFor('https://youtu.be/abc123'), const Duration(minutes: 3));
    await store.clearPosition('https://youtu.be/abc123');
    expect(store.positionFor('https://www.youtube.com/watch?v=abc123'), isNull);
  });

  test('overlapping position saves retain every successful track update', () async {
    var store = await PlaybackPreferenceStore.load();

    await Future.wait([
      store.savePosition(r'C:\Music\first.mp3', const Duration(minutes: 2)),
      store.savePosition(r'C:\Music\second.mp3', const Duration(minutes: 4)),
    ]);

    store = await PlaybackPreferenceStore.load();
    expect(store.positionFor(r'C:\Music\first.mp3'), const Duration(minutes: 2));
    expect(store.positionFor(r'C:\Music\second.mp3'), const Duration(minutes: 4));
  });

  test('per-track adjustments persist without deleting neutral or global state', () async {
    var store = await PlaybackPreferenceStore.load();
    final equalizer = EqualizerSettings.forPreset(EqualizerPreset.vocal);
    await store.saveAdjustments(
      r'C:\Music\podcast.mp3',
      PlaybackAdjustments(speed: 1.4, pitch: 0.9, equalizer: equalizer),
    );

    store = await PlaybackPreferenceStore.load();
    expect(store.adjustmentsFor(r'c:\music\podcast.mp3').speed, 1.4);
    expect(store.adjustmentsFor(r'c:\music\podcast.mp3').pitch, 0.9);
    expect(store.adjustmentsFor(r'c:\music\podcast.mp3').equalizer, equalizer);
    expect(store.adjustmentsFor(r'C:\Music\new.mp3'), PlaybackAdjustments.neutral);
    await store.clearAdjustments(r'c:\music\podcast.mp3');
    expect(store.adjustmentsFor(r'C:\Music\podcast.mp3'), PlaybackAdjustments.neutral);
  });

  test('per-track adjustments persist a remembered Custom curve behind another preset', () async {
    var store = await PlaybackPreferenceStore.load();
    final equalizer = EqualizerSettings.flat.withBandGain(3, 5).selectPreset(EqualizerPreset.rock);
    await store.saveAdjustments(r'C:\Music\custom.mp3', PlaybackAdjustments(equalizer: equalizer));

    store = await PlaybackPreferenceStore.load();
    final restored = store.adjustmentsFor(r'C:\Music\custom.mp3').equalizer;
    expect(restored.preset, EqualizerPreset.rock);
    expect(restored.selectPreset(EqualizerPreset.custom).gainsDb, [0, 0, 0, 5, 0]);
  });

  test('rate presets persist by track with linked playback and preserve the manual settings', () async {
    const track = 'https://www.youtube.com/watch?v=abcdefghijk';
    var store = await PlaybackPreferenceStore.load();
    final settings = PlaybackAdjustments(speed: 1.4, pitch: 0.9, ratePreset: PlaybackRatePreset.nightcore);
    await store.saveAdjustments(track, settings);
    await store.saveTrackVolume(track, 20);

    store = await PlaybackPreferenceStore.load();
    final restored = store.adjustmentsFor(track);
    expect((restored.ratePreset, restored.speed, restored.pitch), (PlaybackRatePreset.nightcore, 1.25, 1.25));
    expect(restored.volumePercent, 20);
    final slowed = restored.copyWith(ratePreset: PlaybackRatePreset.daycore);
    expect((slowed.speed, slowed.pitch), (.8, .8));
    final manual = slowed.copyWith(ratePreset: PlaybackRatePreset.manual);
    expect((manual.speed, manual.pitch), (1.4, .9));
    expect(store.adjustmentsFor('https://www.youtube.com/watch?v=lmnopqrstuv').ratePreset, PlaybackRatePreset.manual);
  });

  test('v1 bass preferences migrate to a two-band custom equalizer', () async {
    SharedPreferences.setMockInitialValues({
      'per_track_playback_settings_v1': '{"c:\\\\music\\\\old.mp3":{"speed":1.0,"pitch":1.0,"bass":0.6}}',
    });
    final store = await PlaybackPreferenceStore.load();
    final equalizer = store.adjustmentsFor(r'c:\music\old.mp3').equalizer;

    expect(equalizer.preset, EqualizerPreset.custom);
    expect(equalizer.gainsDb[0], 6);
    expect(equalizer.gainsDb[1], closeTo(3.6, 0.0001));
    expect(equalizer.gainsDb.skip(2), everyElement(0));
  });
}
