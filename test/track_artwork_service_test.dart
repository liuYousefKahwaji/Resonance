import 'package:image/image.dart' as img;
import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonance/services/track_artwork_service.dart';
import 'package:resonance/services/metadata_cache_service.dart';
import 'package:resonance/services/track_source_repository.dart';
import 'package:resonance/models/track_source_record.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _png(int width, int height) => Uint8List.fromList(img.encodePng(img.Image(width: width, height: height)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late File track;
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await MetadataCacheService.reloadAfterRestore();
    root = await Directory.systemTemp.createTemp('resonance-artwork-');
    track = File('${root.path}/original.webm');
    await track.writeAsBytes([0, 1, 2]);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => root.path,
    );
  });
  tearDown(() async {
    await MetadataCacheService.flush();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    await root.delete(recursive: true);
  });
  test('Original downloads use saved artwork even without embedded metadata', () async {
    await MetadataCacheService.set(track.path, 'Song', 'Artist', artworkUrl: 'https://example.com/art.jpg');
    final resolver = TrackArtworkService(readEmbedded: (_) async => null);
    expect((await resolver.resolve(track.path)).toString(), 'https://example.com/art.jpg');
    expect(await resolver.resolve(track.path, allowRemote: false), isNull);
  });
  test('source mapping recovers cover after metadata cache invalidation', () async {
    await const TrackSourceRepository().saveSource(
      localPath: track.path,
      youtubeVideoId: 'abcdefghijk',
      method: TrackSourceMethod.downloadedByResonance,
    );
    final resolver = TrackArtworkService(readEmbedded: (_) async => throw UnsupportedError('No WebM tags'));
    expect((await resolver.resolve(track.path)).toString(), TrackSourceRepository.thumbnailUrlFor('abcdefghijk'));
  });
  test('same-path embedded edits get new image keys and explicit removal stays removed', () async {
    var image = _png(3, 3);
    final resolver = TrackArtworkService(directory: Directory('${root.path}/covers'), readEmbedded: (_) async => image);
    final first = await resolver.resolve(track.path);
    image = _png(4, 4);
    await resolver.embeddedChanged(track.path);
    final second = await resolver.resolve(track.path);
    expect(first, isNot(second));
    expect(await File.fromUri(second!).readAsBytes(), image);
    await MetadataCacheService.set(track.path, 'Song', 'Artist', artworkUrl: 'https://example.com/stale.jpg');
    await resolver.embeddedChanged(track.path, removed: true);
    expect(await resolver.resolve(track.path), isNull);
  });
  test('cover repair persists without modifying unsupported audio containers', () async {
    final original = await track.readAsBytes();
    final events = <String>[];
    final subscription = TrackArtworkService.changes.listen(events.add);
    addTearDown(subscription.cancel);
    final resolver = TrackArtworkService(directory: Directory('${root.path}/covers'), readEmbedded: (_) async => null);
    final image = Uint8List.fromList([9, 8, 7]);
    await resolver.saveCover(track.path, image);
    final restarted = TrackArtworkService(readEmbedded: (_) async => throw StateError('Must use persisted cover'));
    final uri = await restarted.resolve(track.path, allowRemote: false);
    expect(await File.fromUri(uri!).readAsBytes(), image);
    expect(await track.readAsBytes(), original);
    expect(events, [track.path]);
  });
  test('late embedded reads cannot replace a newer cover repair', () async {
    final pending = Completer<Uint8List?>();
    final started = Completer<void>();
    final resolver = TrackArtworkService(
      directory: Directory('${root.path}/covers'),
      readEmbedded: (_) {
        started.complete();
        return pending.future;
      },
    );
    final old = resolver.resolve(track.path);
    await started.future;
    await resolver.saveCover(track.path, Uint8List.fromList([8, 8, 8]));
    pending.complete(_png(3, 3));
    expect(await old, await resolver.resolve(track.path));
  });
  test('repair falls back from corrupt cached art to the exact mapped video, without search', () async {
    await MetadataCacheService.set(track.path, 'Song', 'Artist', artworkUrl: 'https://example.com/broken.jpg');
    await const TrackSourceRepository().saveSource(
      localPath: track.path,
      youtubeVideoId: 'abcdefghijk',
      method: TrackSourceMethod.downloadedByResonance,
    );
    final resolver = TrackArtworkService(directory: Directory('${root.path}/covers'), readEmbedded: (_) async => null);
    final png = Uint8List.fromList(img.encodePng(img.Image(width: 2, height: 2)));
    final requested = <String>[];
    final result = await resolver.fillMissingCover(
      track.path,
      download: (url) async {
        requested.add(url);
        return requested.length == 1 ? Uint8List.fromList([0, 1, 2]) : png;
      },
      lookup: () async => throw StateError('Mapped video needs no search'),
    );
    expect(result, CoverRepairResult.updated);
    expect(requested, ['https://example.com/broken.jpg', TrackSourceRepository.thumbnailUrlFor('abcdefghijk')]);
    expect(await File.fromUri((await resolver.resolve(track.path))!).readAsBytes(), png);
    expect(await track.readAsBytes(), [0, 1, 2]);
    expect(
      await resolver.fillMissingCover(
        track.path,
        download: (_) async => throw StateError('Already repaired'),
        lookup: () async => throw StateError('Already repaired'),
      ),
      CoverRepairResult.unchanged,
    );
  });
  test('repair searches only when no known thumbnail works', () async {
    final resolver = TrackArtworkService(directory: Directory('${root.path}/covers'), readEmbedded: (_) async => null);
    var searches = 0;
    final png = Uint8List.fromList(img.encodePng(img.Image(width: 2, height: 2)));
    expect(
      await resolver.fillMissingCover(
        track.path,
        download: (_) async => png,
        lookup: () async {
          searches++;
          return 'https://example.com/found.png';
        },
      ),
      CoverRepairResult.updated,
    );
    expect(searches, 1);
  });
  test('batch repair restores embedded covers replaced by earlier repair runs', () async {
    final original = _png(12, 12);
    final widescreen = _png(16, 9);
    Uint8List? embedded;
    final resolver = TrackArtworkService(
      directory: Directory('${root.path}/covers'),
      readEmbedded: (_) async => embedded,
    );
    await const TrackSourceRepository().saveSource(
      localPath: track.path,
      youtubeVideoId: 'abcdefghijk',
      method: TrackSourceMethod.downloadedByResonance,
    );

    Future<Uint8List> download(String url) async {
      expect(url, TrackSourceRepository.thumbnailUrlFor('abcdefghijk'));
      return widescreen;
    }

    expect(await resolver.repairSourceCover(track.path, download: download), CoverRepairResult.updated);
    expect(await File.fromUri((await resolver.resolve(track.path))!).readAsBytes(), widescreen);
    embedded = original;
    TrackArtworkService.notifyChanged(track.path);
    expect(await File.fromUri((await resolver.resolve(track.path))!).readAsBytes(), original);
    expect(await File.fromUri((await resolver.resolveOriginal(track.path))!).readAsBytes(), original);
    Future<Uint8List> noDownload(String _) async => fail('Readable embedded artwork needs no download');
    expect(await resolver.repairSourceCover(track.path, download: noDownload), CoverRepairResult.updated);
    expect(await resolver.repairSourceCover(track.path, download: noDownload), CoverRepairResult.unchanged);
    expect(await File.fromUri((await resolver.resolve(track.path))!).readAsBytes(), original);
    expect(await track.readAsBytes(), [0, 1, 2]);
  });
  test('repair keeps a usable fallback and restores it if the cached bytes are damaged', () async {
    final resolver = TrackArtworkService(
      directory: Directory('${root.path}/covers'),
      readEmbedded: (_) async => Uint8List.fromList([1, 2, 3]),
    );
    await MetadataCacheService.set(track.path, 'Song', 'Artist', artworkUrl: 'https://example.com/source.png');
    final clean = _png(12, 12);
    expect(await resolver.repairSourceCover(track.path, download: (_) async => clean), CoverRepairResult.updated);
    final cover = File.fromUri((await resolver.resolve(track.path))!);
    expect(
      await resolver.repairSourceCover(
        track.path,
        download: (_) async => fail('A readable fallback needs no download'),
      ),
      CoverRepairResult.unchanged,
    );
    await cover.writeAsBytes([1, 2, 3]);
    expect(await resolver.repairSourceCover(track.path, download: (_) async => clean), CoverRepairResult.updated);
    expect(await cover.readAsBytes(), clean);
    expect(await track.readAsBytes(), [0, 1, 2]);
  });
  test('a late batch refresh cannot replace manual art or a deliberate removal', () async {
    final resolver = TrackArtworkService(directory: Directory('${root.path}/covers'), readEmbedded: (_) async => null);
    await MetadataCacheService.set(track.path, 'Song', 'Artist', artworkUrl: 'https://example.com/cover.png');
    final started = Completer<void>();
    final pending = Completer<Uint8List>();
    final repair = resolver.repairSourceCover(
      track.path,
      download: (_) {
        started.complete();
        return pending.future;
      },
    );
    await started.future;
    final chosen = Uint8List.fromList(img.encodePng(img.Image(width: 4, height: 4)));
    await resolver.saveCover(track.path, chosen);
    pending.complete(Uint8List.fromList(img.encodePng(img.Image(width: 8, height: 4))));
    expect(await repair, CoverRepairResult.unchanged);
    expect(await File.fromUri((await resolver.resolve(track.path))!).readAsBytes(), chosen);
    await resolver.embeddedChanged(track.path, removed: true);
    expect(
      await resolver.repairSourceCover(track.path, download: (_) async => fail('Explicit removal')),
      CoverRepairResult.unchanged,
    );
    expect(await resolver.resolve(track.path), isNull);
  });
  test('restore original remembers no cover even after the native writer embeds the first choice', () async {
    Uint8List? embedded;
    final resolver = TrackArtworkService(
      directory: Directory('${root.path}/covers'),
      readEmbedded: (_) async => embedded,
    );
    await resolver.rememberOriginal(track.path);
    embedded = Uint8List.fromList([1, 2, 3]);
    await resolver.saveCover(track.path, embedded);
    expect(await resolver.resolve(track.path), isNotNull);
    expect(await resolver.resolveOriginal(track.path), isNull);
    await resolver.restoreOriginal(track.path);
    expect(await resolver.resolve(track.path), isNull);
    expect(await resolver.hasOverride(track.path), isFalse);
    final restarted = TrackArtworkService(readEmbedded: (_) async => embedded);
    expect(await restarted.resolve(track.path), isNull);
  });
  test('restore original keeps an immutable image before native metadata replaces it', () async {
    final first = _png(3, 3);
    var embedded = first;
    final resolver = TrackArtworkService(
      directory: Directory('${root.path}/covers'),
      readEmbedded: (_) async => embedded,
    );
    await resolver.rememberOriginal(track.path);
    embedded = _png(4, 4);
    await resolver.saveCover(track.path, embedded);
    await resolver.rememberOriginal(track.path); // Later edits must not replace the baseline.
    await resolver.restoreOriginal(track.path);
    expect(await File.fromUri((await resolver.resolve(track.path))!).readAsBytes(), first);
  });
}
