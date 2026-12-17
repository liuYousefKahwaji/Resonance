import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../core/audio/multi_cut.dart';
import '../core/audio/playback_preferences.dart';
import '../core/audio/track_audio_edit_store.dart';
import '../models/lyrics.dart';

const maxTrackBytes = 512 * 1024 * 1024;
final TrackAudioSnapshot neutralRecipe = (
  adjustments: PlaybackAdjustments.neutral,
  range: PlaybackRange.full,
  cut: null,
  position: null,
);

enum Mix {
  original,
  rendered,
  editable,
  locked;

  bool get hasRecipe => this == editable || this == locked;
}

void checkReso(bool ok) {
  if (!ok) throw const FormatException('Invalid or damaged Resonance track.');
}

Map<String, Object?> recipeJson(TrackAudioSnapshot s) => {
  'version': 1,
  'adjustments': s.adjustments.toJson(),
  'range': s.range.toJson(),
  'cut': s.cut?.toJson(),
};
TrackAudioSnapshot readRecipe(Map map) {
  checkReso(map['version'] == 1 && PlaybackRange.validJson(map['range']) && map['adjustments'] is Map);
  final cut = MultiCut.fromJson(map['cut']);
  final range = PlaybackRange.fromJson(map['range']);
  final settings = PlaybackAdjustments.fromJson(map['adjustments']);
  checkReso(
    settings.speed.isFinite &&
        settings.speed >= 0.25 &&
        settings.speed <= 4 &&
        settings.pitch.isFinite &&
        settings.pitch >= 0.25 &&
        settings.pitch <= 4 &&
        settings.volumePercent.abs() <= 100,
  );
  checkReso(
    (map['cut'] == null || cut != null && range.isFull) &&
        jsonEncode(settings.toJson()) == jsonEncode(map['adjustments']),
  );
  return (adjustments: settings, range: range, cut: cut, position: null);
}

Future<String> digestFile(File f) async => (await sha256.bind(f.openRead()).first).toString();

// v1 deliberately accepts only the canonical stored ZIP subset. No general
// extraction, inflation, path resolution, attributes, extras or descriptors.
class ResoPackage {
  static const _limits = {'manifest.json': 65536, 'edits.json': 65536, 'lyrics.json': 2097152, 'cover.png': 12582912};
  static final _audio = RegExp(r'^audio/track\.(mp3|wav|flac|m4a|ogg|opus|webm|aac)$');
  static int _limit(String name) => _limits[name] ?? (_audio.hasMatch(name) ? maxTrackBytes : 0);
  static Uint8List _header(String name, int size, int crc, [int? offset]) {
    final central = offset != null;
    final n = central ? 46 : 30;
    final b = ByteData(n + name.length);
    void short(int i, int v) => b.setUint16(i, v, Endian.little);
    void long(int i, int v) => b.setUint32(i, v, Endian.little);
    long(0, central ? 0x02014b50 : 0x04034b50);
    short(4, 20);
    final d = central ? 2 : 0;
    short(4 + d, 20);
    short(12 + d, 33);
    long(14 + d, crc);
    long(18 + d, size);
    long(22 + d, size);
    short(26 + d, name.length);
    if (central) long(42, offset);
    return b.buffer.asUint8List()..setAll(n, ascii.encode(name));
  }

  static Uint8List _end(int count, int size, int offset) {
    final b = ByteData(22)
      ..setUint32(0, 0x06054b50, Endian.little)
      ..setUint16(8, count, Endian.little)
      ..setUint16(10, count, Endian.little)
      ..setUint32(12, size, Endian.little)
      ..setUint32(16, offset, Endian.little);
    return b.buffer.asUint8List();
  }

  static Future<void> write(
    File destination,
    File audio,
    String title,
    String artist,
    Duration duration,
    Mix mix, {
    TrackAudioSnapshot? edits,
    LyricsDocument? lyrics,
    Uint8List? art,
    String? videoId,
  }) async {
    final parent = await destination.parent.createTemp('package-');
    final track = 'audio/track${p.extension(audio.path).toLowerCase()}';
    final entries = {track: audio};
    Future<void> add(String key, Object data) async {
      entries[key] = await File(
        p.join(parent.path, key),
      ).writeAsBytes(data is Uint8List ? data : utf8.encode(jsonEncode(data)));
    }

    final out = await destination.open(mode: FileMode.write);
    try {
      if (lyrics != null) await add('lyrics.json', lyrics.toJson());
      if (art != null) await add('cover.png', art);
      if (mix.hasRecipe) await add('edits.json', recipeJson(edits!));
      final inventory = <Map<String, Object>>[];
      final central = BytesBuilder();
      Future<void> entry(String name, File file) async {
        final size = await file.length();
        checkReso(size > 0 && size <= _limit(name) && await out.position() + size + 1024 <= maxTrackBytes);
        int crc = 0;
        final offset = await out.position();
        await out.writeFrom(_header(name, size, 0));
        final hash = await sha256
            .bind(
              file.openRead().asyncMap((bytes) async {
                crc = getCrc32(bytes, crc);
                await out.writeFrom(bytes);
                return bytes;
              }),
            )
            .first;
        final end = await out.position();
        checkReso(end == offset + 30 + name.length + size);
        await out.setPosition(offset);
        await out.writeFrom(_header(name, size, crc));
        await out.setPosition(end);
        central.add(_header(name, size, crc, offset));
        inventory.add({'name': name, 'bytes': size, 'sha256': hash.toString()});
      }

      for (final e in entries.entries) {
        await entry(e.key, e.value);
      }
      await add('manifest.json', {
        'format': 'resonance.track',
        'version': {'major': 1, 'minor': 0},
        'requires': [if (mix.hasRecipe && edits!.adjustments.regions.isNotEmpty) 'effect-regions'],
        'mode': mix.name,
        'track': {'title': title, 'artist': artist},
        'durationUs': duration.inMicroseconds,
        if (videoId != null) 'youtubeId': videoId,
        'timeline': mix == Mix.rendered ? 'rendered' : 'source',
        'entries': inventory,
      });
      await entry('manifest.json', entries['manifest.json']!);
      final pos = await out.position();
      await out.writeFrom(central.toBytes());
      await out.writeFrom(_end(entries.length, central.length, pos));
    } finally {
      await out.close();
      await parent.delete(recursive: true);
    }
  }

  static Future<({File audio, String title, String artist, TrackAudioSnapshot recipe, Duration duration, Mix mode})>
  read(File source, Directory dir) async {
    final input = await source.open();
    final entries = <String, File>{};
    final central = BytesBuilder();
    try {
      final length = await input.length();
      checkReso(length <= maxTrackBytes);
      while (!entries.containsKey('manifest.json')) {
        final offset = await input.position();
        checkReso(entries.length < 5 && offset + 30 < length);
        final header = await input.read(30);
        final b = ByteData.sublistView(header);
        final size = b.getUint32(18, Endian.little);
        final crc = b.getUint32(14, Endian.little);
        final nameSize = b.getUint16(26, Endian.little);
        checkReso(nameSize <= 32 && size > 0 && offset + 30 + nameSize + size < length);
        final name = ascii.decode(await input.read(nameSize));
        checkReso(
          !entries.containsKey(name) && size <= _limit(name) && _equal(header, _header(name, size, crc).sublist(0, 30)),
        );
        central.add(_header(name, size, crc, offset));
        final file = File(p.join(dir.path, p.basename(name)));
        entries[name] = file;
        final sink = await file.open(mode: FileMode.write);
        int sum = 0;
        try {
          for (int remaining = size; remaining > 0;) {
            final data = await input.read(remaining.clamp(1, 65536));
            checkReso(data.isNotEmpty);
            sum = getCrc32(data, sum);
            await sink.writeFrom(data);
            remaining -= data.length;
          }
        } finally {
          await sink.close();
        }
        checkReso(crc == sum);
      }
      final tail = await input.position();
      checkReso(
        length == tail + central.length + 22 &&
            _equal(await input.read(central.length), central.toBytes()) &&
            _equal(await input.read(22), _end(entries.length, central.length, tail)),
      );
      Future<Map<String, dynamic>> json(String name) async {
        final s = await entries[name]!.readAsString();
        int depth = 0;
        bool quoted = false, escaped = false;
        for (final code in s.codeUnits) {
          if (escaped) {
            escaped = false;
            continue;
          }
          if (quoted && code == 92) {
            escaped = true;
            continue;
          }
          if (code == 34) {
            quoted = !quoted;
            continue;
          }
          if (!quoted && (code == 91 || code == 123)) checkReso(++depth <= 20);
          if (!quoted && (code == 93 || code == 125)) checkReso(--depth >= 0);
        }
        final object = jsonDecode(s) as Map<String, dynamic>;
        checkReso(jsonEncode(object) == s);
        return object;
      }

      final m = await json('manifest.json');
      checkReso(m['format'] == 'resonance.track');
      if (m['version']['major'] != 1 || (m['requires'] as List).any((feature) => feature != 'effect-regions')) {
        throw const FormatException('Update Resonance to open this track.');
      }
      final mode = Mix.values.byName(m['mode']);
      checkReso(
        (mode.hasRecipe) == entries.containsKey('edits.json') &&
            m['timeline'] == (mode == Mix.rendered ? 'rendered' : 'source'),
      );
      final remaining = entries.keys.toSet()..remove('manifest.json');
      for (final row in m['entries']) {
        final name = row['name'];
        checkReso(remaining.remove(name));
        final file = entries[name]!;
        checkReso(row['bytes'] == await file.length() && row['sha256'] == await digestFile(file));
      }
      checkReso(remaining.isEmpty && entries.keys.where(_audio.hasMatch).length == 1);
      final audio = entries[entries.keys.firstWhere(_audio.hasMatch)]!;
      final duration = Duration(microseconds: m['durationUs'] as int);
      final String title = m['track']['title'], artist = m['track']['artist'];
      checkReso(duration > Duration.zero && duration.inDays < 2 && title.length <= 1024 && artist.length <= 1024);
      final recipe = mode.hasRecipe ? readRecipe(await json('edits.json')) : neutralRecipe;
      checkReso((m['requires'] as List).contains('effect-regions') == recipe.adjustments.regions.isNotEmpty);
      checkReso(
        (recipe.cut?.sections.last.end ?? recipe.range.end ?? duration) <= duration &&
            recipe.range.start < duration &&
            recipe.adjustments.regions.every((region) => region.end <= duration),
      );
      if (entries.containsKey('lyrics.json')) {
        final lyrics = LyricsDocument.fromJson(await json('lyrics.json'));
        checkReso(lyrics.lines.length <= 15000);
        Duration last = Duration.zero;
        for (final line in lyrics.lines) {
          final start = line.start ?? last, end = line.end ?? duration;
          checkReso(
            line.text.length <= 4096 &&
                start >= last &&
                end >= start &&
                end <= duration + const Duration(seconds: 1) &&
                line.words.length <= 512,
          );
          last = start;
          for (final w in line.words) {
            checkReso(w.start >= start && w.end >= w.start && w.end <= end && w.text.length < 1024);
          }
        }
        await entries['lyrics.json']!.rename('${audio.path}.lyrics.json');
      }
      return (audio: audio, title: title, artist: artist, recipe: recipe, duration: duration, mode: mode);
    } finally {
      await input.close();
    }
  }

  static bool _equal(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
