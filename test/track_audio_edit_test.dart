import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:resonance/core/audio/local_audio_tools.dart';
import 'package:resonance/core/audio/playback_preferences.dart';
import 'package:resonance/core/audio/track_audio_edit_store.dart';
import 'package:resonance/core/audio/track_audio_renderer.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('render keeps the chosen WebM tags and bakes the track gain', () async {
    final dir = await Directory.systemTemp.createTemp('resonance-edited-track-');
    addTearDown(() => dir.delete(recursive: true));
    final dry = File('${dir.path}/source.webm');
    final wet = File('${dir.path}/edited.webm');
    final ffmpeg = await localFfmpegBinary();
    await runLocalFfmpeg([
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:d=1',
      '-c:a',
      'libopus',
      '-metadata:s:a:0',
      'title=Old title',
      dry.path,
    ]);
    await renderTrackAudio(
      dry.path,
      wet,
      PlaybackAdjustments(volumePercent: 50),
      displayMetadata: (title: 'Chosen title', artist: 'Chosen artist'),
    );
    final probed = await Process.run(ffmpeg, ['-hide_banner', '-i', wet.path]);
    expect(probed.stderr, contains('Chosen title'));
    expect(probed.stderr, contains('Chosen artist'));

    Future<int> peak(File audio) async {
      final decoded = await Process.run(ffmpeg, [
        '-v',
        'error',
        '-i',
        audio.path,
        '-ac',
        '1',
        '-f',
        's16le',
        '-',
      ], stdoutEncoding: null);
      expect(decoded.exitCode, 0);
      final bytes = ByteData.sublistView(Uint8List.fromList(decoded.stdout as List<int>));
      var maximum = 0;
      for (int i = 0; i + 1 < bytes.lengthInBytes; i += 2) {
        final amplitude = bytes.getInt16(i, Endian.little).abs();
        if (amplitude > maximum) maximum = amplitude;
      }
      return maximum;
    }

    final neutral = File('${dir.path}/neutral.webm');
    await renderTrackAudio(dry.path, neutral, PlaybackAdjustments.neutral);
    expect(await peak(wet) / await peak(neutral), closeTo(1.5, .08));
  }, skip: !Platform.isWindows);

  test('all effect presets render decodable audio with a trimmed timeline', () async {
    final directory = await Directory.systemTemp.createTemp('resonance-audio-');
    addTearDown(() => directory.delete(recursive: true));
    final source = File('${directory.path}/source.wav');
    await runLocalFfmpeg(['-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=440:d=2.4', source.path]);
    final sourceBytes = await source.readAsBytes();
    for (final effect in AdditionalAudioEffect.values.skip(1)) {
      final output = File('${directory.path}/${effect.name}.mp3');
      await renderTrackAudio(
        source.path,
        output,
        PlaybackAdjustments(
          speed: 1.25,
          pitch: .9,
          volumePercent: 10,
          equalizer: EqualizerSettings.forPreset(EqualizerPreset.bassBoost),
          effects: SoundEffectsSettings(
            reverb: ReverbMode.room,
            orbitEnabled: true,
            additionalEffect: effect,
            additionalIntensity: .7,
          ),
        ),
        range: const PlaybackRange(start: Duration(milliseconds: 400), end: Duration(milliseconds: 1900)),
      );
      final duration = await probeLocalAudioDuration(output.path);
      expect(duration?.inMilliseconds, inInclusiveRange(1100, 1350), reason: effect.label);
    }
    expect(await source.readAsBytes(), sourceBytes);
  }, skip: !Platform.isWindows);

  test('applying and undoing swaps the file and its playback state together', () async {
    SharedPreferences.setMockInitialValues({});
    final directory = await Directory.systemTemp.createTemp('resonance-audio-edit-');
    addTearDown(() => directory.delete(recursive: true));
    final undoStore = TrackAudioEditStore(Directory('${directory.path}/undo'));
    final preferences = await PlaybackPreferenceStore.load();
    final original = await File('${directory.path}/track.mp3').writeAsString('original');
    final output = await File('${directory.path}/prepared.mp3').writeAsString('processed copy');
    final old = (
      adjustments: PlaybackAdjustments(speed: 1.25),
      range: const PlaybackRange(start: Duration(seconds: 1), end: Duration(seconds: 6)),
      cut: null,
      position: const Duration(seconds: 5),
    );
    await restoreTrackAudioSnapshot(preferences, original.path, old);
    final neutral = (adjustments: PlaybackAdjustments.neutral, range: PlaybackRange.full, cut: null, position: null);
    await undoStore.replace(
      path: original.path,
      output: output,
      current: old,
      replacement: neutral,
      store: preferences,
    );
    expect(trackAudioSnapshot(preferences, original.path), neutral);
    expect(await original.readAsString(), 'processed copy');
    final undo = (await undoStore.undoSource(original.path))!;
    final copy = await undo.audio.copy(output.path);
    await undoStore.replace(
      path: original.path,
      output: copy,
      current: neutral,
      replacement: undo.snapshot,
      store: preferences,
      undo: true,
    );
    expect(trackAudioSnapshot(preferences, original.path), old);
    expect(await original.readAsString(), 'original');
    expect(await undoStore.canUndo(original.path), isFalse);
  });
}
