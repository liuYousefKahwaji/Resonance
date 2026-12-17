import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import 'package:metadata_god/metadata_god.dart';
import 'package:path/path.dart' as p;
import '../../core/audio/local_audio_tools.dart';
import '../../core/audio/track_audio_edit_store.dart';
import '../lyrics_service.dart';
import '../metadata_cache_service.dart';
import '../reso_package.dart';
import '../share_track.dart';
import '../track_artwork_service.dart';

/// The portable package lives beside a seekable copy used by the audio backend.
abstract final class NativeDownloadPackage {
  static Future<TrackAudioSnapshot> Function(String path)? readSettings;
  static const _folder = '.resonance-audio';
  static final _timers = <String, Timer>{};
  static final _writes = <String, Future<void>>{};

  static bool manages(String path) => p.basename(p.dirname(p.dirname(path))) == _folder;
  static File _descriptor(String path) => File(p.join(p.dirname(path), 'package.json'));

  static Future<File?> archiveFor(String path) async {
    if (!manages(path)) return null;
    final descriptor = _descriptor(path);
    if (!await descriptor.exists()) return null;
    return _package(path, jsonDecode(await descriptor.readAsString()) as Map<String, dynamic>);
  }

  static Future<String> create(
    String path,
    String title,
    String artist,
    String? id,
    void Function() check, {
    String? coverPath,
    Directory? copyTo,
    Future<void> Function(String path)? prepareCopy,
    TrackAudioSnapshot? recipe,
  }) async {
    if (manages(path)) return path;
    final source = File(path);
    final destination = copyTo ?? source.parent;
    final parent = await Directory(p.join(destination.path, _folder)).create(recursive: true);
    final folder = await parent.createTemp('track-');
    final audio = p.join(folder.path, p.basename(path));
    final stem = p.basenameWithoutExtension(path);
    var fileName = '$stem.reso';
    if (await File(p.join(destination.path, fileName)).exists()) {
      final suffix = p.basename(folder.path);
      fileName = '$stem ($suffix).reso';
    }
    final target = File(p.join(destination.path, fileName));
    try {
      await source.copy(audio);
      try {
        final tags = await MetadataGod.readMetadata(file: path);
        title = tags.title ?? title;
        artist = tags.artist ?? artist;
      } catch (_) {}
      await _descriptor(
        audio,
      ).writeAsString(jsonEncode({'file': fileName, 'title': title, 'artist': artist, 'id': id}), flush: true);
      if (coverPath != null) {
        final coverFile = File(coverPath);
        if (await coverFile.exists()) {
          await const TrackArtworkService().saveCover(audio, await coverFile.readAsBytes());
        }
      }
      await prepareCopy?.call(audio);
      await _write(audio, creation: true, recipe: recipe);
      check();
      if (copyTo == null) await source.delete();
      return audio;
    } catch (_) {
      if (await target.exists()) await target.delete();
      await const TrackArtworkService().forgetTrack(audio);
      await folder.delete(recursive: true);
      rethrow;
    }
  }

  static File _package(String path, Map<String, dynamic> details) {
    final name = details['file'] as String;
    if (name != p.basename(name) || p.extension(name).toLowerCase() != '.reso') {
      throw const FormatException('Invalid managed package name.');
    }
    return File(p.join(p.dirname(p.dirname(p.dirname(path))), name));
  }

  static void requestRefresh(String path) {
    if (!manages(path)) return;
    _timers.remove(path)?.cancel();
    _timers[path] = Timer(const Duration(milliseconds: 650), () {
      _timers.remove(path);
      final previous = _writes[path] ?? Future.value();
      final next = previous.then((_) => _write(path)).catchError((Object error) {
        debugPrint('Unable to update downloaded Resonance package: $error');
      });
      _writes[path] = next;
      unawaited(
        next.whenComplete(() {
          if (identical(_writes[path], next)) _writes.remove(path);
        }),
      );
    });
  }

  static Future<void> _write(String path, {bool creation = false, TrackAudioSnapshot? recipe}) async {
    final descriptor = _descriptor(path);
    if (!await descriptor.exists()) return;
    final details = jsonDecode(await descriptor.readAsString()) as Map<String, dynamic>;
    final package = _package(path, details);
    final audio = File(path);
    if (!await audio.exists()) return;
    final cached = await MetadataCacheService.get(path);
    final String title = cached?.title ?? details['title'];
    final String artist = cached?.artist ?? details['artist'];
    final duration = await probeLocalAudioDuration(path);
    if (duration == null) throw StateError('Could not read the downloaded track length.');
    final prefs = recipe ?? (creation ? neutralRecipe : (await readSettings?.call(path)) ?? neutralRecipe);
    final cover = await ShareTrack.cover(path);
    final lyrics = await const LyricsService().available(path, title, artist, duration);
    final output = File(p.join(p.dirname(path), 'pending.reso'));
    try {
      final String? publicId = details['id'];
      await Isolate.run(
        () => ResoPackage.write(
          output,
          audio,
          title,
          artist,
          duration,
          Mix.editable,
          edits: prefs,
          art: cover,
          lyrics: lyrics,
          videoId: publicId,
        ),
      );
      await output.rename(package.path);
    } finally {
      if (await output.exists()) await output.delete();
    }
  }

  static Future<void> remove(String path) async {
    if (!manages(path)) return;
    _timers.remove(path)?.cancel();
    await _writes[path];
    final descriptor = _descriptor(path);
    if (!await descriptor.exists()) return;
    final package = _package(path, jsonDecode(await descriptor.readAsString()) as Map<String, dynamic>);
    if (await package.exists()) await package.delete();
    await descriptor.delete();
  }
}
