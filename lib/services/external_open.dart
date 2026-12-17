import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;
import 'package:crypto/crypto.dart';
import 'package:metadata_god/metadata_god.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../core/audio/audio_service.dart';
import '../core/audio/local_audio_tools.dart';
import '../core/audio/track_audio_edit_store.dart';
import '../core/storage/file_service.dart';
import '../platform/desktop/file_associations.dart';
import 'metadata_cache_service.dart';
import 'reso_package.dart';
import 'track_artwork_service.dart';

class ExternalTrack {
  final String path, title, artist;
  final TrackAudioSnapshot? recipe;
  final Uri? cover;
  final bool locked;
  ExternalTrack(this.path, this.title, this.artist, this.recipe, this.cover, {this.locked = false});
  // A marker travels with the staged folder across its atomic rename. A crash
  // before appending membership must not leave a half-configured edition.
  static Future<void> recoverImports(PlayerHandler handler) async {
    final root = Directory(p.join((await getApplicationSupportDirectory()).path, 'Saved tracks'));
    if (!await root.exists()) return;
    final files = FileService();
    await for (final folder in root.list(followLinks: false)) {
      if (folder is! Directory) continue;
      final name = p.basename(folder.path);
      if (!RegExp(r'^(incoming-[a-zA-Z0-9]+|(?:reso-edition|audio)-[a-f0-9]{64})$').hasMatch(name)) continue;
      final marker = File(p.join(folder.path, '.pending'));
      if (!await marker.exists()) continue;
      final basename = await marker.readAsString();
      if (!audioTypes.any((ext) => basename == 'track.$ext')) continue;
      final path = p.join(folder.path, basename);
      if (await files.findPlaylistContaining(path) != null) {
        await marker.delete();
        continue;
      }
      await handler.forgetTrack(path);
      await MetadataCacheService.remove(path);
      await const TrackArtworkService().forgetTrack(path);
      await folder.delete(recursive: true);
    }
  }

  static Future<void> cleanup() async {
    final root = Directory(p.join((await getTemporaryDirectory()).path, 'resonance_external_tracks'));
    if (!await root.exists()) return;
    final limit = DateTime.now().subtract(const Duration(hours: 12));
    await for (final item in root.list(followLinks: false)) {
      try {
        if ((await item.stat()).modified.isAfter(limit)) continue;
        if (item is Directory) {
          await for (final child in item.list(followLinks: false)) {
            if (child is File && p.basenameWithoutExtension(child.path) == 'track') {
              await const TrackArtworkService().forgetTrack(child.path);
            }
          }
        }
        await item.delete(recursive: true);
      } catch (_) {}
    }
  }

  static Future<ExternalTrack> prepare(String input, String? display) async {
    if (!p.isAbsolute(input) ||
        input.contains('\x00') ||
        input.startsWith(r'\\') ||
        input.startsWith('//') ||
        input.contains('\n') ||
        input.contains('\r') ||
        await FileSystemEntity.type(input) != FileSystemEntityType.file) {
      throw const FormatException('Choose a local audio file.');
    }
    final file = File(input);
    final size = await file.length();
    checkReso(size > 8 && size <= maxTrackBytes);
    final root = Directory(p.join((await getTemporaryDirectory()).path, 'resonance_external_tracks'));
    await root.create(recursive: true);
    final header = await file.openRead(0, 12.clamp(1, size)).first;
    final package = header[0] == 80 && header[1] == 75;
    final dir = await root.createTemp(package ? 'reso-edition-' : 'listen-');
    try {
      String title = p.basenameWithoutExtension(display ?? input), artist = '';
      TrackAudioSnapshot? recipe;
      Duration? expected;
      File audio;
      bool convertVideo = false;
      bool locked = false;
      if (package) {
        final data = await Isolate.run(() => ResoPackage.read(file, dir));
        audio = data.audio;
        title = data.title;
        artist = data.artist;
        recipe = data.recipe;
        locked = data.mode == Mix.locked;
        expected = data.duration;
      } else {
        final ext = p.extension(input).toLowerCase();
        convertVideo = ext.isNotEmpty && [...videoAudioTypes, 'webm'].contains(ext.substring(1));
        if (ext.isEmpty || (!convertVideo && !audioTypes.contains(ext.substring(1)))) {
          throw const FormatException('Choose a supported audio file or .reso track.');
        }
        audio = convertVideo ? file : await file.copy(p.join(dir.path, 'track$ext'));
      }
      final sig = await audio.openRead(0, 12).first;
      final magic = latin1.decode(sig);
      if (!convertVideo &&
          !['ID3', 'fLaC', 'RIFF', 'OggS', '\x1aE\xdf\xa3'].any(magic.startsWith) &&
          !magic.contains('ftyp') &&
          !(sig.first == 255 && sig.length > 1 && sig[1] >= 224)) {
        throw const FormatException('Unsupported audio data.');
      }
      if (convertVideo) {
        final output = File(p.join(dir.path, 'track.flac'));
        try {
          await runLocalFfmpeg([
            '-v',
            'error',
            '-nostdin',
            '-xerror',
            '-protocol_whitelist',
            'file,pipe',
            '-i',
            file.path,
            '-map',
            '0:a:0',
            '-vn',
            '-map_chapters',
            '-1',
            '-c:a',
            'flac',
            output.path,
          ]);
        } catch (_) {
          throw const FormatException('This video does not have a playable audio track.');
        }
        audio = output;
      }
      await runLocalFfmpeg([
        '-v',
        'error',
        '-nostdin',
        '-protocol_whitelist',
        'file,pipe',
        '-i',
        audio.path,
        '-map',
        '0:a:0',
        '-t',
        '0.05',
        '-f',
        'null',
        '-',
      ]);
      if (package) {
        final actual = await probeLocalAudioDuration(audio.path);
        checkReso(actual != null && (actual - expected!).abs() < const Duration(seconds: 2));
        final art = File(p.join(dir.path, 'cover.png'));
        if (await art.exists()) {
          final buffer = await ui.ImmutableBuffer.fromFilePath(art.path);
          try {
            final descriptor = await ui.ImageDescriptor.encoded(buffer);
            try {
              checkReso(descriptor.width * descriptor.height <= 16000000);
            } finally {
              descriptor.dispose();
            }
          } finally {
            buffer.dispose();
          }
          await const TrackArtworkService().saveCover(audio.path, await art.readAsBytes());
        }
      } else {
        try {
          final meta = await MetadataGod.readMetadata(file: audio.path);
          title = meta.title ?? title;
          artist = meta.artist ?? '';
        } catch (_) {}
      }
      final cover = await const TrackArtworkService().resolve(audio.path, allowRemote: false);
      return ExternalTrack(audio.path, title, artist, recipe, cover, locked: locked);
    } catch (_) {
      await dir.delete(recursive: true);
      rethrow;
    }
  }

  static Future<String> destination(PlayerHandler handler, String path, String title, String artist) async {
    final source = File(path);
    final settings = await handler.shareSnapshot(path);
    final lyrics = File('$path.lyrics.json');
    final art = await const TrackArtworkService().resolve(path, allowRemote: false);
    final key = sha256.convert(
      utf8.encode(
        jsonEncode([
          await digestFile(source),
          title,
          artist,
          recipeJson(settings),
          if (await lyrics.exists()) await digestFile(lyrics),
          if (art?.isScheme('file') == true) await digestFile(File.fromUri(art!)),
        ]),
      ),
    );
    final prefix = handler.isEdition(path) ? 'reso-edition-' : 'audio-';
    final root = await getApplicationSupportDirectory();
    return p.join(root.path, 'Saved tracks', '$prefix$key', p.basename(path));
  }

  static Future<bool> adopt(PlayerHandler handler, String path, String title, String artist, int number) async {
    final files = FileService();
    final target = File(await destination(handler, path, title, artist));
    final created = !await target.exists();
    if (!created && await digestFile(target) != await digestFile(File(path))) {
      throw const FormatException('The saved copy has been edited. Restore it before importing the original again.');
    }
    if (created) {
      await target.parent.parent.create(recursive: true);
      final stage = await target.parent.parent.createTemp('incoming-');
      try {
        await File(p.join(stage.path, '.pending')).writeAsString(p.basename(path), flush: true);
        final copy = await File(path).copy(p.join(stage.path, p.basename(path)));
        checkReso(await digestFile(copy) == await digestFile(File(path)));
        final lyrics = File('$path.lyrics.json');
        if (await lyrics.exists()) await lyrics.copy('${copy.path}.lyrics.json');
        await stage.rename(target.parent.path);
      } catch (_) {
        if (await stage.exists()) await stage.delete(recursive: true);
        rethrow;
      }
    }
    try {
      if (created) {
        await MetadataCacheService.set(target.path, title, artist);
        await MetadataCacheService.flush();
        final art = await const TrackArtworkService().resolve(path, allowRemote: false);
        if (art?.isScheme('file') == true) {
          await const TrackArtworkService().saveCover(target.path, await File.fromUri(art!).readAsBytes());
        }
        await handler.installRecipe(target.path, await handler.shareSnapshot(path));
      }
      if (!(await files.listPlaylistNumbers()).contains(number)) throw StateError('Playlist was removed.');
      final added = await files.appendTrack(number, target.path);
      if (handler.isLockedMix(path)) handler.unlockSavedMix(path, target.path);
      final marker = File(p.join(target.parent.path, '.pending'));
      if (await marker.exists()) await marker.delete();
      return added;
    } catch (_) {
      if (created && await files.findPlaylistContaining(target.path) == null) {
        await handler.forgetTrack(target.path);
        await MetadataCacheService.remove(target.path);
        await const TrackArtworkService().forgetTrack(target.path);
        await target.parent.delete(recursive: true);
      }
      rethrow;
    }
  }
}
