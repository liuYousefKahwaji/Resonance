import 'dart:io';
import 'dart:ui' as ui;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:resonance/core/storage/file_service.dart';
import 'package:resonance/services/external_open.dart';
import 'package:resonance/services/download/native_download_package.dart';
import 'package:resonance/services/lyrics_service.dart';
import 'package:resonance/services/playlist_audio_conversion.dart';
import 'package:resonance/services/track_source_repository.dart';
import 'package:resonance/models/track_source_record.dart';
import 'package:resonance/core/audio/track_audio_renderer.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:resonance/core/audio/audio_service.dart';
import 'package:resonance/core/audio/local_audio_tools.dart';
import 'package:resonance/services/share_video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:archive/archive.dart';
import 'package:resonance/core/audio/multi_cut.dart';
import 'package:resonance/core/audio/playback_preferences.dart';
import 'package:resonance/core/audio/track_audio_edit_store.dart';
import 'package:resonance/models/lyrics.dart';
import 'package:resonance/services/reso_package.dart';
import 'package:resonance/services/share_track.dart';

class _Handler extends Fake implements PlayerHandler {
  final recipes = <String, TrackAudioSnapshot>{};

  @override
  bool isLockedMix(String path) => false;
  @override
  bool isEdition(String path) => p.basename(p.dirname(path)).startsWith('reso-edition-');
  @override
  Future<TrackAudioSnapshot> shareSnapshot(String path) async => neutralRecipe;
  @override
  Future<void> installRecipe(String path, TrackAudioSnapshot settings) async {
    recipes[path] = settings;
  }

  @override
  Future<Duration?> originalDurationFor(String path) => probeLocalAudioDuration(path);
  @override
  Future<TrackAudioSnapshot> savedTrackRecipe(String path) async => recipes[path] ?? neutralRecipe;
}

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String> getApplicationDocumentsPath() async => root;
  @override
  Future<String> getApplicationSupportPath() async => root;
  @override
  Future<String> getTemporaryPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Temporary preferences never leak into a new session', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await PlaybackPreferenceStore.load();
    prefs.markTemporary('temporary.mp3');
    await prefs.saveAdjustments('temporary.mp3', PlaybackAdjustments(speed: 1.2));
    await prefs.saveRange('temporary.mp3', const PlaybackRange(start: Duration(seconds: 20)));
    await prefs.saveAdjustments('saved.mp3', PlaybackAdjustments(speed: .9));
    expect(prefs.adjustmentsFor('temporary.mp3').speed, 1.2);
    final restored = await PlaybackPreferenceStore.load();
    expect(restored.adjustmentsFor('temporary.mp3').speed, 1);
    expect(restored.rangeFor('temporary.mp3').isFull, true);
    expect(restored.adjustmentsFor('saved.mp3').speed, .9);
  });
  test('Received track outlives its attachment and two playlists reuse the same copy', () async {
    final root = await Directory.systemTemp.createTemp('received-track-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    SharedPreferences.setMockInitialValues({});
    addTearDown(() async {
      PathProviderPlatform.instance = previous;
      await root.delete(recursive: true);
    });
    final source = File(p.join(root.path, 'hello.wav'));
    await runLocalFfmpeg(['-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=440:d=1', source.path]);
    final audio = File(p.join(root.path, 'song.mp3'));
    await renderTrackAudio(
      source.path,
      audio,
      PlaybackAdjustments.neutral,
      cancellation: ExportCancellation(),
      privateExport: true,
    );
    final raw = await ExternalTrack.prepare(audio.path, 'hello.mp3');
    expect(raw.title, 'hello');
    final file = File(p.join(root.path, 'from-chat.reso'));
    const words = LyricsDocument(
      lines: [LyricLine(text: 'Hello', start: Duration.zero)],
      timingQuality: LyricTimingQuality.line,
      source: 'fixture',
    );
    await ResoPackage.write(file, audio, 'Hello', 'Artist', const Duration(seconds: 1), Mix.rendered, lyrics: words);
    final opened = await ExternalTrack.prepare(file.path, null);
    final files = FileService();
    final second = await files.createNextPlaylist(activate: false);
    expect(await files.getActivePlaylistNumber(), 1);
    expect(await files.readPlaylistTracks(1), isEmpty);
    Future<bool> add(int n) => ExternalTrack.adopt(_Handler(), opened.path, opened.title, opened.artist, n);
    expect(await add(1), true);
    expect(await add(1), false);
    expect(await add(second), true);
    await file.delete();
    await File(opened.path).parent.delete(recursive: true);
    final saved = (await files.readPlaylistTracks(1)).single;
    expect(await files.readPlaylistTracks(second), [saved]);
    expect(await digestFile(File(saved)), await digestFile(audio));
    expect(
      (await const LyricsService().fetch(trackId: saved, title: 'Hello', artist: 'Artist'))!.lines.first.text,
      'Hello',
    );
  }, skip: !Platform.isWindows);
  test('A local MP4 opens as audio and a new download can be reopened from its RESO package', () async {
    final root = await Directory.systemTemp.createTemp('resonance-video-open-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    SharedPreferences.setMockInitialValues({});
    addTearDown(() async {
      PathProviderPlatform.instance = previous;
      await root.delete(recursive: true);
    });
    final video = File(p.join(root.path, 'video.mp4'));
    await runLocalFfmpeg([
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'color=blue:s=64x64:r=20:d=1',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=220:d=1',
      '-c:v',
      'libx264',
      '-c:a',
      'aac',
      '-shortest',
      video.path,
    ]);
    final originalVideo = await digestFile(video);
    final opened = await ExternalTrack.prepare(video.path, null);
    expect(p.extension(opened.path), '.flac');
    expect(await digestFile(video), originalVideo);
    final source = await File(opened.path).copy(p.join(root.path, 'download.flac'));
    final path = await NativeDownloadPackage.create(source.path, 'Song', 'Artist', null, () {});
    expect(NativeDownloadPackage.manages(path), true);
    expect(await source.exists(), false);
    final shared = await ExternalTrack.prepare(p.join(root.path, 'download.reso'), null);
    expect(shared.title, 'Song');
    expect(shared.artist, 'Artist');
    expect(await digestFile(File(shared.path)), await digestFile(File(path)));
  }, skip: !Platform.isWindows);

  test('Playlist conversion round-trips local audio and leaves streams and other playlists intact', () async {
    final root = await Directory.systemTemp.createTemp('playlist-conversion-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    SharedPreferences.setMockInitialValues({'download_directory': root.path});
    addTearDown(() async {
      PathProviderPlatform.instance = previous;
      await root.delete(recursive: true);
    });
    final source = File(p.join(root.path, 'song.wav'));
    await runLocalFfmpeg(['-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=440:d=1', source.path]);
    const stream = 'https://www.youtube.com/watch?v=bbbbbbbbbbb';
    const sources = TrackSourceRepository();
    await sources.saveSource(
      localPath: source.path,
      youtubeVideoId: 'aaaaaaaaaaa',
      method: TrackSourceMethod.downloadedByResonance,
    );
    final files = FileService();
    await files.replacePlaylistTracks(1, [source.path, stream, source.path]);
    final second = await files.createNextPlaylist(activate: false);
    await files.replacePlaylistTracks(second, [source.path]);
    final handler = _Handler();
    await handler.installRecipe(source.path, (
      adjustments: PlaybackAdjustments(volumePercent: 50),
      range: const PlaybackRange(start: Duration(milliseconds: 200)),
      cut: null,
      position: null,
    ));
    Future<({int converted, int skipped, int failed})> convert(PlaylistAudioFormat format) =>
        convertPlaylistAudio(handler, 1, format, progress: (_, _) {});
    expect(await convert(PlaylistAudioFormat.reso), (converted: 1, skipped: 1, failed: 0));
    final paths = await files.readPlaylistTracks(1);
    expect(paths, [paths.first, stream, paths.first]);
    expect(NativeDownloadPackage.manages(paths.first), isTrue);
    expect(await digestFile(File(paths.first)), await digestFile(source));
    final portable = p.join(p.dirname(p.dirname(p.dirname(paths.first))), 'song.reso');
    final opened = await ExternalTrack.prepare(portable, null);
    expect(opened.title, 'song');
    expect(opened.recipe?.range.start, const Duration(milliseconds: 200));
    expect(opened.recipe?.adjustments.volumePercent, 50);
    expect(await convert(PlaylistAudioFormat.mp3), (converted: 1, skipped: 1, failed: 0));
    final normal = await files.readPlaylistTracks(1);
    expect(normal, [normal.first, stream, normal.first]);
    expect(p.extension(normal.first), '.mp3');
    expect((await probeLocalAudioDuration(normal.first))!.inMilliseconds, closeTo(1000, 100));
    expect((await handler.savedTrackRecipe(normal.first)).adjustments.volumePercent, 50);
    expect((await sources.getSourceForTrack(normal.first))?.youtubeVideoId, 'aaaaaaaaaaa');
    expect((await sources.getSourceForTrack(source.path))?.youtubeVideoId, 'aaaaaaaaaaa');
    expect(await files.readPlaylistTracks(second), [source.path]);
    expect(await source.exists(), isTrue);
  }, skip: !Platform.isWindows);

  test('Video lyric overlay stays clear of the heading and audio bars', () async {
    const canvasSize = Size(320, 320);
    final song = ShareTrack(
      _Handler(),
      '',
      'Example',
      'Artist',
      neutralRecipe,
      const Duration(seconds: 5),
      await File('missing').stat(),
      null,
      null,
    );
    final lyrics = LyricsDocument(
      lines: [
        for (var n = 0; n < 5; n++)
          LyricLine(
            text: 'Lyrics that wrap to a second and possibly a third line',
            start: Duration(seconds: n),
          ),
      ],
      timingQuality: LyricTimingQuality.line,
      source: 'fixture',
    );
    for (final style in [SceneStyle.both, SceneStyle.lyrics]) {
      Future<List<int>> pixels(LyricsDocument? doc) async {
        final scene = VideoScene(song, null, style, doc, Colors.purple, canvasSize);
        final recorder = ui.PictureRecorder();
        scene.paint(Canvas(recorder), const Duration(milliseconds: 2010), background: false);
        final picture = recorder.endRecording();
        final image = await picture.toImage(320, 320);
        final bytes = (await image.toByteData())!.buffer.asUint8List();
        image.dispose();
        picture.dispose();
        return bytes;
      }

      final overlay = await pixels(lyrics);
      final baseline = await pixels(null);
      final top = style == SceneStyle.both ? 186 : 80;
      expect(overlay.sublist(0, top * 320 * 4), orderedEquals(baseline.sublist(0, top * 320 * 4)));
      expect(overlay.sublist(274 * 320 * 4), orderedEquals(baseline.sublist(274 * 320 * 4)));
      expect(overlay, isNot(orderedEquals(baseline)));
    }
  });

  const lyrics = LyricsDocument(
    lines: [
      LyricLine(
        text: 'Stay here',
        start: Duration(seconds: 55),
        end: Duration(seconds: 57),
        words: [
          LyricWord(text: 'Stay', start: Duration(seconds: 55), end: Duration(seconds: 56)),
          LyricWord(text: 'here', start: Duration(seconds: 56), end: Duration(seconds: 57)),
        ],
      ),
    ],
    timingQuality: LyricTimingQuality.word,
    source: 'Test',
  );
  test('Studio converts source, edit and clip positions across a crossfade', () {
    const second = Duration(seconds: 1);
    final recipe = (
      adjustments: PlaybackAdjustments(speed: 1.25),
      range: PlaybackRange.full,
      cut: MultiCut(
        sections: const [
          PlaybackRange(start: Duration(seconds: 10), end: Duration(seconds: 40)),
          PlaybackRange(start: Duration(seconds: 60), end: Duration(seconds: 90)),
        ],
        transition: MultiCutTransition.crossfade,
        transitionDuration: second * 2,
      ),
      position: null as Duration?,
    );
    final timeline = EditTimeline(second * 100, recipe);
    final word = timeline.editedPositionAt(second * 70);
    expect(timeline.length, const Duration(milliseconds: 46400));
    expect(word, const Duration(milliseconds: 30400));
    expect(timeline.sourcePositionAt(word), second * 70);
    expect(word - second * 28, const Duration(milliseconds: 2400));
  });
  TrackAudioSnapshot recipe(MultiCutTransition join) => (
    adjustments: PlaybackAdjustments(
      speed: 1.25,
      effects: const SoundEffectsSettings(orbitEnabled: true, additionalEffect: AdditionalAudioEffect.echo),
    ),
    range: PlaybackRange.full,
    position: null,
    cut: MultiCut(
      sections: const [
        PlaybackRange(start: Duration(seconds: 10), end: Duration(seconds: 30)),
        PlaybackRange(start: Duration(seconds: 50), end: Duration(seconds: 70)),
      ],
      transition: join,
      transitionDuration: const Duration(seconds: 2),
    ),
  );
  for (final join in MultiCutTransition.values) {
    test('Word timings and duration after $join and speed', () {
      final map = EditTimeline(const Duration(seconds: 90), recipe(join));
      final overlap = join == MultiCutTransition.crossfade;
      expect(map.length.inMilliseconds, overlap ? 30400 : 32000);
      final line = map.map(lyrics)!.lines.single;
      expect(line.start!.inMilliseconds, overlap ? 18400 : 20000);
      expect(line.words.last.start.inMilliseconds, overlap ? 19200 : 20800);
      expect(line.text, 'Stay here');
    });
  }
  test('Trimmed editions never include hidden plain lyrics', () {
    final map = EditTimeline(const Duration(seconds: 90), recipe(MultiCutTransition.crossfade));
    expect(
      map.map(
        const LyricsDocument(
          lines: [LyricLine(text: 'hidden')],
          timingQuality: LyricTimingQuality.plain,
          source: '',
        ),
      ),
      isNull,
    );
  });
  test('Windows video renders a lyric interval with audio and moving word highlights', () async {
    final root = await Directory.systemTemp.createTemp('clip-smoke-');
    addTearDown(() => root.delete(recursive: true));
    final source = p.join(root.path, 'sound.flac');
    await runLocalFfmpeg(['-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=440:d=3', source]);
    final song = ShareTrack(
      _Handler(),
      source,
      'Example',
      'Artist',
      neutralRecipe,
      const Duration(seconds: 3),
      await File(source).stat(),
      null,
      lyrics,
    );
    const words = LyricsDocument(
      lines: [
        LyricLine(
          text: 'Hello world',
          start: Duration.zero,
          end: Duration(seconds: 2),
          words: [
            LyricWord(text: 'Hello', start: Duration.zero, end: Duration(seconds: 1)),
            LyricWord(text: 'world', start: Duration(seconds: 1), end: Duration(seconds: 2)),
          ],
        ),
      ],
      timingQuality: LyricTimingQuality.word,
      source: 'fixture',
    );
    final scene = VideoScene(song, null, SceneStyle.both, words, Colors.purple, const Size(320, 320));
    final out = await VideoExport().run(
      scene,
      source,
      Duration.zero,
      const Duration(seconds: 2),
      (progress) {},
      destination: File(p.join(root.path, 'clip.mp4')),
    );
    await runLocalFfmpeg(['-v', 'error', '-i', out.path, '-map', '0:v:0', '-map', '0:a:0', '-f', 'null', '-']);
    expect((await probeLocalAudioDuration(out.path))!.inMilliseconds, closeTo(2000, 100));
  }, skip: !Platform.isWindows);
  for (final mix in Mix.values) {
    test('RESO $mix round-trip, independent ZIP decoder and damaged byte', () async {
      final root = await Directory.systemTemp.createTemp('reso-test-');
      addTearDown(() => root.delete(recursive: true));
      final audio = await File(p.join(root.path, 'input.mp3')).writeAsBytes(List.generate(190000, (i) => i % 256));
      final archive = File(p.join(root.path, 'song.reso'));
      final edits = recipe(MultiCutTransition.crossfade);
      await ResoPackage.write(
        archive,
        audio,
        'أغنية',
        'A',
        const Duration(seconds: 90),
        mix,
        lyrics: lyrics,
        edits: edits,
      );
      final bytes = await archive.readAsBytes();
      final zip = ZipDecoder().decodeBytes(bytes, verify: true);
      expect(zip.findFile('audio/track.mp3')!.content, await audio.readAsBytes());
      expect(zip.findFile('edits.json') != null, mix.hasRecipe);
      final opened = await ResoPackage.read(archive, await root.createTemp());
      expect(opened.mode, mix);
      expect(opened.title, 'أغنية');
      expect(opened.recipe.adjustments.speed, mix.hasRecipe ? 1.25 : 1);
      expect(await digestFile(opened.audio), await digestFile(audio));
      bytes[77] ^= 1;
      await archive.writeAsBytes(bytes);
      await expectLater(ResoPackage.read(archive, await root.createTemp()), throwsFormatException);
    });
  }
}
