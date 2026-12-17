import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:resonance/core/audio/edit_timeline.dart';
import 'package:resonance/core/audio/multi_cut.dart';
import 'package:resonance/core/audio/playback_preferences.dart';
import 'package:resonance/core/audio/track_audio_renderer.dart';
import 'package:resonance/models/lyrics.dart';
import 'package:resonance/services/reso_package.dart';

Duration seconds(int n) => Duration(seconds: n);

EffectRegion region(int start, int end, Map<String, Object> overrides) =>
    EffectRegion(id: '$start', name: 'Region $start', start: seconds(start), end: seconds(end), overrides: overrides);

EditTimeline timeline(List<EffectRegion> regions, {int duration = 60, MultiCut? cut}) => EditTimeline(
  seconds(duration),
  (adjustments: PlaybackAdjustments(regions: regions), cut: cut, range: PlaybackRange.full, position: null),
);

void main() {
  test('Only explicit overrides survive round trip; adjacent regions are permitted', () {
    final a = PlaybackAdjustments(
      speed: 1.25,
      volumePercent: 10,
      effects: const SoundEffectsSettings(reverb: ReverbMode.room),
      regions: [
        region(10, 20, {'reverb': 'off', 'volumePercent': 0.0}),
        region(20, 30, {'pitch': .8}),
      ],
    );
    final restored = PlaybackAdjustments.fromJson(a.toJson());
    expect(restored, a);
    final resolved = restored.regions.first.resolve(restored.copyWith(speed: 1.5, volumePercent: 30));
    expect(resolved.volumePercent, 0);
    expect(resolved.effects.reverb, ReverbMode.off);
    expect(resolved.speed, 1.5);
    expect(EffectRegion.readList([region(0, 10, {}).toJson(), region(9, 12, {}).toJson()]), isEmpty);
  });

  test('Regional rates map source positions, cuts and lyrics', () {
    final regions = [
      region(10, 20, {'speed': 2}),
      region(30, 40, {'speed': .5}),
    ];
    expect(timeline(regions).length, seconds(65));
    final cut = MultiCut(
      sections: [
        PlaybackRange(start: Duration.zero, end: seconds(12)),
        PlaybackRange(start: seconds(16), end: seconds(60)),
      ],
    );
    final edited = timeline(regions, cut: cut);
    expect(edited.length, seconds(63));
    expect(edited.editedPositionAt(seconds(14)), seconds(11));
    expect(edited.sourcePositionAt(seconds(11)), seconds(16));
    final document = LyricsDocument(
      timingQuality: LyricTimingQuality.word,
      source: 'Fixture',
      lines: [
        LyricLine(
          text: 'One two',
          start: seconds(28),
          end: seconds(32),
          words: [
            LyricWord(text: 'One', start: seconds(28), end: seconds(30)),
            LyricWord(text: 'two', start: seconds(30), end: seconds(32)),
          ],
        ),
      ],
    );
    final words = edited.map(document)!.lines.single.words;
    expect(words.last.end - words.last.start, seconds(4));
  });

  test('A portable recipe preserves overrides edited in any order', () {
    final input = timeline([
      region(10, 20, {'volumePercent': 25.0, 'reverb': 'hall', 'pitch': .8, 'orbitEnabled': true}),
    ]).recipe;
    expect(readRecipe(recipeJson(input)), input);
  });

  test('FFmpeg renders regional gain, effects and overlapping cuts', () async {
    final available = await Process.run('ffmpeg', ['-version'], runInShell: true);
    if (available.exitCode != 0) {
      markTestSkipped('FFmpeg unavailable');
      return;
    }
    final temp = await Directory.systemTemp.createTemp('resonance-region-test-');
    addTearDown(() => temp.delete(recursive: true));
    final source = p.join(temp.path, 'tone.wav');
    final output = p.join(temp.path, 'output.wav');
    final tone = await Process.run('ffmpeg', [
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:sample_rate=48000:duration=6',
      source,
    ]);
    expect(tone.exitCode, 0, reason: '${tone.stderr}');
    final mix = timeline(
      [
        region(1, 2, {'volumePercent': 100}),
        region(4, 5, {'reverb': 'hall', 'speed': .5}),
      ],
      duration: 6,
      cut: MultiCut(
        transition: MultiCutTransition.crossfade,
        transitionDuration: const Duration(milliseconds: 500),
        sections: [
          PlaybackRange(start: Duration.zero, end: seconds(2)),
          PlaybackRange(start: seconds(4), end: seconds(6)),
        ],
      ),
    );
    final result = await Process.run(
      'ffmpeg',
      renderTrackAudioArguments(source, output, mix.recipe.adjustments, timeline: mix),
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final decoded = await Process.run('ffmpeg', [
      '-v',
      'error',
      '-i',
      output,
      '-ac',
      '1',
      '-ar',
      '48000',
      '-f',
      's16le',
      'pipe:1',
    ], stdoutEncoding: null);
    expect(decoded.exitCode, 0);
    final samples = ByteData.sublistView(Uint8List.fromList(decoded.stdout as List<int>));
    expect(samples.lengthInBytes / 96000, closeTo(4.5, .005));
    double peak(int offset) => [
      for (var i = offset; i < offset + 2000; i++) samples.getInt16(2 * i, Endian.little).abs(),
    ].reduce((a, b) => a > b ? a : b).toDouble();
    expect(peak(55000) / peak(12000), closeTo(2, .03));

    final first = timeline([
      region(0, 2, {'volumePercent': -75, 'pitch': 1.25}),
    ], duration: 6);
    final settings = first.recipe.adjustments;
    expect(settings.atSourcePosition(seconds(1)).pitch, 1.25);
    expect(settings.atSourcePosition(seconds(1)).volumePercent, -75);
    expect(settings.atSourcePosition(seconds(2)), PlaybackAdjustments.neutral);
    expect(settings.atSourcePosition(seconds(5)), PlaybackAdjustments.neutral);
    final rendered = await Process.run('ffmpeg', renderTrackAudioArguments(source, output, settings, timeline: first));
    expect(rendered.exitCode, 0, reason: rendered.stderr.toString());
    final pcm = await Process.run('ffmpeg', [
      '-v',
      'error',
      '-i',
      output,
      '-ac',
      '1',
      '-ar',
      '48000',
      '-f',
      's16le',
      'pipe:1',
    ], stdoutEncoding: null);
    expect(pcm.exitCode, 0);
    final data = ByteData.sublistView(Uint8List.fromList(pcm.stdout as List<int>));
    (int, int) measure(int second) {
      var crossings = 0;
      var max = 0;
      var previous = 0;
      for (var i = second * 48000; i < second * 48000 + 24000; i++) {
        final value = data.getInt16(i * 2, Endian.little);
        if (value > 0 && previous <= 0) crossings++;
        if (value.abs() > max) max = value.abs();
        previous = value;
      }
      return (max, crossings * 2);
    }

    final intro = measure(1);
    final verse = measure(3);
    expect(intro.$1 / verse.$1, closeTo(.25, .02));
    expect(intro.$2, closeTo(550, 4));
    expect(verse.$2, closeTo(440, 4));
    expect(measure(5).$1, closeTo(verse.$1, 3));
  });
}
