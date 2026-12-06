import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:resonance/core/audio/multi_cut.dart';
import 'package:resonance/core/audio/multi_cut_renderer.dart';
import 'package:resonance/core/audio/playback_range.dart';

const _sections = [
  PlaybackRange(start: Duration.zero, end: Duration(seconds: 2)),
  PlaybackRange(start: Duration(seconds: 3), end: Duration(seconds: 5)),
];
const _transition = Duration(milliseconds: 500);
const _rate = 8000;

void main() {
  test('Crossfade overlaps two sections and switches the displayed source at the midpoint', () {
    final cut = MultiCut(
      sections: _sections,
      transition: MultiCutTransition.crossfade,
      transitionDuration: _transition,
    );
    expect(cut.duration, const Duration(milliseconds: 3500));
    expect(cut.sourcePositionAt(const Duration(milliseconds: 1600)), const Duration(milliseconds: 1600));
    expect(cut.sourcePositionAt(const Duration(milliseconds: 1750)), const Duration(milliseconds: 3250));
    expect(cut.sourcePositionAt(cut.duration), const Duration(seconds: 5));
    expect(cut.editedPositionAt(const Duration(milliseconds: 2600)), const Duration(milliseconds: 1500));
    expect(cut.editedPositionAt(const Duration(milliseconds: 3250)), const Duration(milliseconds: 1750));
  });

  test('Fade out and in preserves duration and limits fades around a short section', () {
    final cut = MultiCut(
      sections: [
        ..._sections,
        const PlaybackRange(start: Duration(seconds: 10), end: Duration(milliseconds: 10400)),
      ],
      transition: MultiCutTransition.fadeOutIn,
      transitionDuration: _transition,
    );
    expect(cut.duration, const Duration(milliseconds: 4400));
    expect(cut.transitionAt(0), _transition);
    expect(cut.transitionAt(1), const Duration(milliseconds: 200));
    expect(cut.sourcePositionAt(const Duration(seconds: 2)), const Duration(seconds: 3));
    expect(cut.editedPositionAt(const Duration(milliseconds: 2500)), const Duration(seconds: 2));
    expect(cut.bounded(const Duration(milliseconds: 10200))?.duration, const Duration(milliseconds: 4200));
    expect(cut.bounded(const Duration(milliseconds: 2500)), isNull);
  });

  test('saved edits round trip and reject overlapping or open-ended sections', () {
    final cut = MultiCut(
      sections: [
        const PlaybackRange(start: Duration(microseconds: 123), end: Duration(seconds: 2)),
        _sections[1],
      ],
      transition: MultiCutTransition.crossfade,
      transitionDuration: const Duration(microseconds: 321123),
    );
    final json = cut.toJson();
    expect(MultiCut.fromJson(json), cut);
    expect(MultiCut.fromJson({...json, 'transition': 'unknown'}), isNull);
    expect(MultiCut.fromJson({...json, 'transitionUs': -1}), isNull);
    expect(
      MultiCut.fromJson({
        ...json,
        'sections': [
          {'startUs': 0, 'endUs': 2000000},
          {'startUs': 1900000, 'endUs': 3000000},
        ],
      }),
      isNull,
    );
    expect(
      MultiCut.fromJson({
        ...json,
        'sections': [
          {'startUs': 0, 'endUs': 2000000},
          {'startUs': 2200000, 'endUs': null},
        ],
      }),
      isNull,
    );
  });

  final ffmpeg = File(p.join('assets', 'bin', 'ffmpeg.exe')).absolute;
  test(
    'bundled FFmpeg renders three distinct join behaviors and leaves the source unchanged',
    () async {
      final directory = await Directory.systemTemp.createTemp('resonance-multi-cut-');
      final renderer = MultiCutRenderer(Directory(p.join(directory.path, 'cache')));
      addTearDown(() async {
        await renderer.close();
        await directory.delete(recursive: true);
      });
      final source = File(p.join(directory.path, 'source fixture.wav'));
      final input = _wavFixture();
      await source.writeAsBytes(input);

      for (final transition in MultiCutTransition.values) {
        final cut = MultiCut(sections: _sections, transition: transition, transitionDuration: _transition);
        final [rendered, sameRequest] = await Future.wait([
          renderer.render(source.path, cut),
          renderer.render(source.path, cut),
        ]);
        expect(sameRequest.path, rendered.path);
        expect((await renderer.render(source.path, cut)).path, rendered.path);
        final result = await Process.run(ffmpeg.path, [
          '-v',
          'error',
          '-i',
          rendered.path,
          '-f',
          's16le',
          'pipe:1',
        ], stdoutEncoding: null);
        expect(result.exitCode, 0, reason: result.stderr.toString());
        final data = ByteData.sublistView(Uint8List.fromList(result.stdout as List<int>));
        expect(data.lengthInBytes, cut.duration.inMilliseconds * _rate * 2 ~/ 1000);
        int sample(int milliseconds) => data.getInt16(milliseconds * _rate * 2 ~/ 1000, Endian.little);
        expect(sample(1000), 12000);
        expect(sample(3000), -8000);
        switch (transition) {
          case MultiCutTransition.hardCut:
            expect(sample(1999), 12000);
            expect(sample(2000), -8000);
          case MultiCutTransition.crossfade:
            expect(sample(1750), closeTo(2000, 10), reason: 'both sections contribute during the overlap');
          case MultiCutTransition.fadeOutIn:
            expect(sample(1750), closeTo(6000, 10));
            expect(sample(2000), closeTo(0, 10), reason: 'there is no overlap at the boundary');
            expect(sample(2250), closeTo(-4000, 10));
        }
      }
      expect(await source.readAsBytes(), input);
    },
    skip: !Platform.isWindows || !ffmpeg.existsSync(),
  );
}

Uint8List _wavFixture() {
  const sampleCount = _rate * 5;
  const dataSize = sampleCount * 2;
  final bytes = Uint8List(44 + dataSize);
  final header = ByteData.sublistView(bytes);
  bytes.setRange(0, 4, 'RIFF'.codeUnits);
  header.setUint32(4, 36 + dataSize, Endian.little);
  bytes.setRange(8, 16, 'WAVEfmt '.codeUnits);
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little);
  header.setUint16(22, 1, Endian.little);
  header.setUint32(24, _rate, Endian.little);
  header.setUint32(28, _rate * 2, Endian.little);
  header.setUint16(32, 2, Endian.little);
  header.setUint16(34, 16, Endian.little);
  bytes.setRange(36, 40, 'data'.codeUnits);
  header.setUint32(40, dataSize, Endian.little);
  for (var index = 0; index < sampleCount; index++) {
    final second = index ~/ _rate;
    final amplitude = second < 2 ? 12000 : (second < 3 ? 22000 : -8000);
    header.setInt16(44 + index * 2, amplitude, Endian.little);
  }
  return bytes;
}
