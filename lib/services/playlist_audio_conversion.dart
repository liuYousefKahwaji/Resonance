import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:metadata_god/metadata_god.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/audio/audio_service.dart';
import '../core/audio/local_audio_tools.dart';
import '../core/audio/playback_preferences.dart';
import '../core/audio/track_audio_renderer.dart';
import '../core/storage/file_service.dart';
import '../platform/desktop/file_associations.dart';
import 'download/native_download_package.dart';
import 'lyrics_service.dart';
import 'metadata_cache_service.dart';
import 'share_track.dart';
import 'track_artwork_service.dart';
import 'track_source_repository.dart';

enum PlaylistAudioFormat { reso, mp3 }

Future<({int converted, int skipped, int failed})> convertPlaylistAudio(
  PlayerHandler handler,
  int number,
  PlaylistAudioFormat format, {
  required void Function(int done, int total) progress,
}) async {
  final files = FileService();
  final tracks = await files.readPlaylistTracks(number);
  final distinct = tracks.toSet();
  final toReso = format == PlaylistAudioFormat.reso;
  final candidates = distinct.where((path) {
    if (Uri.tryParse(path)?.hasAuthority == true) return false;
    final extension = p.extension(path).toLowerCase();
    if (!audioTypes.any((type) => extension == '.$type')) return false;
    final managed = NativeDownloadPackage.manages(path);
    return toReso ? !managed : managed || handler.isEdition(path) || extension != '.mp3';
  }).toList();
  final skipped = distinct.length - candidates.length;
  if (candidates.isEmpty) return (converted: 0, skipped: skipped, failed: 0);

  final prefs = await SharedPreferences.getInstance();
  final configured = prefs.getString('download_directory');
  final parent = configured != null && configured != 'Default App Folder'
      ? configured
      : (await (Platform.isWindows ? getDownloadsDirectory() : getExternalStorageDirectory()))?.path ??
            (await getApplicationDocumentsDirectory()).path;
  final root = await Directory(p.join(parent, 'Converted tracks')).create(recursive: true);
  final batch = await root.createTemp('Playlist $number-');
  final replacements = <String, String>{};
  final sourceIds = <String, String>{};
  var failed = 0;
  const sources = TrackSourceRepository();
  const artwork = TrackArtworkService();

  Future<void> discard(String path) async {
    try {
      await handler.forgetTrack(path);
    } catch (error) {
      debugPrint('Could not clear settings for a discarded conversion: ${error.runtimeType}');
    }
    await sources.removeSourceForTrack(path);
    await MetadataCacheService.remove(path);
    await artwork.forgetTrack(path);
    for (final file in [File(path), File('$path.lyrics.json')]) {
      if (await file.exists()) await file.delete();
    }
  }

  try {
    for (final (index, path) in candidates.indexed) {
      progress(index, candidates.length);
      String? output;
      try {
        final input = File(path);
        final stamp = await input.stat();
        if (stamp.type != FileSystemEntityType.file) throw StateError('The source file is missing.');
        final duration = await handler.originalDurationFor(path);
        if (duration == null || duration <= Duration.zero) throw StateError('Could not read the source duration.');
        final cached = await MetadataCacheService.get(path);
        Metadata? tags;
        try {
          tags = await MetadataGod.readMetadata(file: path);
        } catch (_) {}
        final title = cached?.title ?? tags?.title ?? p.basenameWithoutExtension(path);
        final artist = cached?.artist ?? tags?.artist ?? '';
        final recipe = await handler.savedTrackRecipe(path);
        final lyrics = await const LyricsService().available(path, title, artist, duration);
        final cover = await ShareTrack.cover(path);
        final coverRemoved = cover == null && await artwork.hasOverride(path);
        final source = await sources.getSourceForTrack(path);
        Future<void> copySettings(String target) async {
          output = target;
          await handler.installRecipe(target, recipe);
          await MetadataCacheService.set(target, title, artist, artworkUrl: cached?.artworkUrl);
          if (cover != null) {
            await artwork.saveCover(target, cover);
          } else if (coverRemoved) {
            await artwork.embeddedChanged(target, removed: true);
          }
          if (lyrics != null) await File('$target.lyrics.json').writeAsString(jsonEncode(lyrics.toJson()));
          if (source != null) {
            await sources.saveSource(
              localPath: target,
              youtubeVideoId: source.youtubeVideoId,
              method: source.method,
              createdAt: source.createdAt,
              lastVerifiedAt: source.lastVerifiedAt,
              keepCopies: true,
            );
            sourceIds[path] = source.youtubeVideoId;
          }
        }

        if (toReso) {
          await NativeDownloadPackage.create(
            path,
            title,
            artist,
            source?.youtubeVideoId,
            () {},
            copyTo: batch,
            prepareCopy: copySettings,
            recipe: recipe,
          );
        } else {
          final stem = p.basenameWithoutExtension(path);
          var target = File(p.join(batch.path, '$stem.mp3'));
          for (var suffix = 2; await target.exists(); suffix++) {
            target = File(p.join(batch.path, '$stem ($suffix).mp3'));
          }
          output = target.path;
          final coverFile = File(p.join(batch.path, 'pending-cover.png'));
          try {
            if (cover != null) await coverFile.writeAsBytes(cover);
            if (p.extension(path).toLowerCase() == '.mp3') {
              // Keep the original MP3 bitstream, while embedding current tags.
              await runLocalFfmpeg([
                '-v',
                'error',
                '-nostdin',
                '-xerror',
                '-i',
                path,
                if (cover != null) ...['-i', coverFile.path],
                '-map',
                '0:a:0',
                '-c:a',
                'copy',
                '-metadata',
                'title=$title',
                '-metadata',
                'artist=$artist',
                if (cover != null) ...['-map', '1:v:0', '-c:v', 'mjpeg', '-disposition:v', 'attached_pic'],
                target.path,
              ]);
            } else {
              await renderTrackAudio(
                path,
                target,
                PlaybackAdjustments.neutral,
                displayMetadata: (title: title, artist: artist),
                artworkPath: cover == null ? null : coverFile.path,
              );
            }
          } finally {
            if (await coverFile.exists()) await coverFile.delete();
          }
          if (await target.length() == 0) throw StateError('The converted file is empty.');
          await copySettings(target.path);
        }

        final now = await input.stat();
        if (now.size != stamp.size || now.modified != stamp.modified) {
          throw StateError('The source changed during conversion.');
        }
        replacements[path] = output!;
      } catch (error) {
        debugPrint('Playlist audio conversion failed: ${error.runtimeType}');
        failed++;
        if (output != null) await discard(output!);
      }
    }
    progress(candidates.length, candidates.length);
    if (replacements.isNotEmpty) {
      String replace(String path) => replacements[path] ?? path;
      final expected = {number: tracks};
      final updated = {number: tracks.map(replace).toList()};
      final sort = await files.playlistSortState(number);
      final sortStates = {number: sort.copyWith(addedOrder: sort.addedOrder.map(replace).toList())};

      if (!FileService.isFavoritesPlaylist(number)) {
        final favorites = await files.readPlaylistTracks(FileService.favoritesPlaylistNumber);
        final localFavorites = favorites.where(
          (path) => replacements.containsKey(path) && !sourceIds.containsKey(path),
        );
        if (localFavorites.isNotEmpty) {
          final shared = <String>{};
          for (final other in await files.listPlaylistNumbers()) {
            if (other == number || FileService.isFavoritesPlaylist(other)) continue;
            shared.addAll(await files.readPlaylistTracks(other));
          }
          final favoriteNumber = FileService.favoritesPlaylistNumber;
          expected[favoriteNumber] = favorites;
          updated[favoriteNumber] = [
            for (final path in favorites) ...[
              if (localFavorites.contains(path) && shared.contains(path)) path,
              if (localFavorites.contains(path)) replace(path) else path,
            ],
          ];
        }
      }
      await files.editPlaylistsWithUndo(updated, expected: expected, sortStates: sortStates, preserveOrder: true);
    }
    return (converted: replacements.length, skipped: skipped, failed: failed);
  } catch (_) {
    for (final path in replacements.values) {
      if (await files.findPlaylistContaining(path) == null) await discard(path);
    }
    rethrow;
  } finally {
    // A failed or empty batch may leave the managed audio directory itself.
    final remaining = await batch.list(recursive: true).where((entry) => entry is File).isEmpty;
    if (remaining) await batch.delete(recursive: true);
  }
}
