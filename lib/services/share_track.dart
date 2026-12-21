import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:path/path.dart' as p;
import 'package:metadata_god/metadata_god.dart';
import '../core/audio/audio_service.dart';
import '../core/audio/edit_timeline.dart';
export '../core/audio/edit_timeline.dart';
import '../core/audio/local_audio_tools.dart';
import '../core/audio/track_audio_edit_store.dart';
import '../models/lyrics.dart';
import 'metadata_cache_service.dart';
import 'lyrics_service.dart';
import 'track_artwork_service.dart';
import 'track_file_sharing.dart';
import 'reso_package.dart';

class ShareTrack {
  final PlayerHandler handler;
  final String path, title, artist;
  final TrackAudioSnapshot snapshot;
  final Duration duration;
  final cancellation = ExportCancellation();
  final FileStat stamp;
  final Uint8List? art;
  LyricsDocument? lyrics;
  ShareTrack(
    this.handler,
    this.path,
    this.title,
    this.artist,
    this.snapshot,
    this.duration,
    this.stamp,
    this.art,
    this.lyrics,
  );
  static Future<ShareTrack> load(
    PlayerHandler handler,
    String path,
    String title, {
    bool loadPresentation = true,
  }) async {
    final stat = await File(path).stat();
    final saved = await MetadataCacheService.get(path);
    final active = handler.mediaItem.value;
    String artist = saved?.artist ?? (active?.id == path ? active?.artist : null) ?? '';
    if (artist.isEmpty) {
      try {
        artist = (await MetadataGod.readMetadata(file: path)).artist ?? '';
      } catch (_) {}
    }
    final duration = await handler.originalDurationFor(path);
    if (duration == null || duration <= Duration.zero) throw const FormatException('Could not read the song length.');
    final profile = await handler.shareSnapshot(path);
    final art = loadPresentation ? await cover(path) : null;
    final lyrics = loadPresentation ? await const LyricsService().available(path, title, artist, duration) : null;
    return ShareTrack(handler, path, title, artist, profile, duration, stat, art, lyrics);
  }

  static Future<Uint8List?> cover(String path) async {
    try {
      final uri = await const TrackArtworkService().resolve(path, allowRemote: false);
      if (uri == null || !uri.isScheme('file')) return null;
      final buffer = await ui.ImmutableBuffer.fromFilePath(uri.toFilePath());
      final codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (w, h) {
          final ratio = (1600 / (w > h ? w : h)).clamp(0.0, 1.0);
          return ui.TargetImageSize(width: (w * ratio).round(), height: (h * ratio).round());
        },
      );
      try {
        final frame = await codec.getNextFrame();
        try {
          return (await frame.image.toByteData(format: ui.ImageByteFormat.png))?.buffer.asUint8List();
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  Future<void> verify() async {
    final now = await File(path).stat();
    if (stamp.size != now.size || stamp.modified != now.modified) {
      throw StateError('The source changed. Reopen Share track.');
    }
  }

  Future<File> export({required bool package, required Mix mix, required bool includeLyrics}) async {
    await verify();
    final file = await prepareTrackShareFile(title, package ? '.reso' : '.mp3');
    final original = File(path);
    final edited = mix == Mix.rendered;
    try {
      if (!package) {
        if (!edited && p.extension(path).toLowerCase() == '.mp3') {
          await original.copy(file.path);
        } else {
          await handler.renderShare(path, file, edited ? snapshot : neutralRecipe, cancellation: cancellation);
        }
      } else {
        final audio = edited ? File(p.join(file.parent.path, 'mix.mp3')) : original;
        try {
          if (edited) await handler.renderShare(path, audio, snapshot, cancellation: cancellation);
          final targetDuration = edited
              ? await probeLocalAudioDuration(audio.path) ?? EditTimeline(duration, snapshot).length
              : duration;
          final doc = includeLyrics ? EditTimeline(duration, edited ? snapshot : neutralRecipe).map(lyrics) : null;
          cancellation.check();
          await _write(file, audio, title, artist, targetDuration, mix, snapshot, doc, art);
        } finally {
          if (edited && await audio.exists()) await audio.delete();
        }
      }
      cancellation.check();
      await verify();
      return file;
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
    }
  }

  static Future<void> _write(
    File dest,
    File audio,
    String title,
    String artist,
    Duration duration,
    Mix mix,
    TrackAudioSnapshot recipe,
    LyricsDocument? lyrics,
    Uint8List? art,
  ) => Isolate.run(
    () => ResoPackage.write(dest, audio, title, artist, duration, mix, edits: recipe, lyrics: lyrics, art: art),
  );
  String get summary {
    final a = snapshot.adjustments;
    return [
      if (snapshot.cut != null) 'Multi-Cut' else if (!snapshot.range.isFull) 'Trim',
      if (a.regions.isNotEmpty) '${a.regions.length} regions',
      if (a.speed != 1) '${a.speed.toStringAsFixed(2)}×',
      if (a.pitch != 1) 'Pitch',
      if (a.volumePercent != 0) 'Volume',
      if (a.equalizer.isActive) 'EQ',
      if (a.effects.reverb.index != 0) a.effects.reverb.name,
      if (a.effects.orbitEnabled) '8D',
      if (a.effects.additionalEffect.index != 0) a.effects.additionalEffect.label,
    ].join(' · ');
  }
}
