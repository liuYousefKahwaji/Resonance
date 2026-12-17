import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/lyrics.dart';

/// User-authored library data is independent of the provider and tag caches.
abstract final class StudioLibraryData {
  static String key(String path) =>
      sha256.convert(utf8.encode(Platform.isWindows ? p.normalize(path).toLowerCase() : p.normalize(path))).toString();

  static const metadataStorageKey = 'studio_metadata_v1';
  static const lyricsStorageKey = 'studio_lyrics_v1';
  static const _undoStorageKey = 'studio_lyrics_undo_v1';
  static Future<void> _writes = Future.value();
  static final _cache = <String, ({String raw, Map<String, dynamic> data})>{};

  static String _pathKey(String path) => Platform.isWindows ? p.normalize(path).toLowerCase() : p.normalize(path);

  static Map<String, dynamic> _read(SharedPreferences prefs, String name) {
    final raw = prefs.getString(name) ?? '{}';
    final cached = _cache[name];
    if (cached?.raw == raw) return cached!.data;
    try {
      final data = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      _cache[name] = (raw: raw, data: data);
      return data;
    } catch (_) {
      return {};
    }
  }

  static Future<void> _write(String storage, String path, Object? value) {
    final operation = _writes.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      final map = Map<String, dynamic>.of(_read(prefs, storage));
      if (value == null) {
        if (map.remove(_pathKey(path)) == null) return;
      } else {
        map[_pathKey(path)] = value;
      }
      final raw = jsonEncode(map);
      if (!await prefs.setString(storage, raw)) throw StateError('Could not save Studio data.');
      _cache[storage] = (raw: raw, data: map);
    });
    _writes = operation.catchError((Object _) {});
    return operation;
  }

  static Future<Map<String, dynamic>?> metadata(String path) async {
    final raw = _read(await SharedPreferences.getInstance(), metadataStorageKey)[_pathKey(path)];
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  static Future<void> saveMetadata(
    String path, {
    required String title,
    required String artist,
    String? album,
    String? year,
    String? sourceDigest,
  }) => _write(metadataStorageKey, path, {
    'title': title,
    'artist': artist,
    'album': album,
    'year': year,
    'digest': sourceDigest,
  });

  static Future<LyricsDocument?> lyrics(String path) async {
    final raw = _read(await SharedPreferences.getInstance(), lyricsStorageKey)[_pathKey(path)];
    return raw is Map ? LyricsDocument.fromJson(Map<String, dynamic>.from(raw)) : null;
  }

  static Future<void> saveLyrics(String path, LyricsDocument? value) => _write(lyricsStorageKey, path, value?.toJson());

  static Future<LyricsDocument?> lyricsUndo(String path) async {
    final raw = _read(await SharedPreferences.getInstance(), _undoStorageKey)[_pathKey(path)];
    return raw is Map ? LyricsDocument.fromJson(Map<String, dynamic>.from(raw)) : null;
  }

  static Future<void> saveLyricsUndo(String path, LyricsDocument? value) =>
      _write(_undoStorageKey, path, value?.toJson());

  static Future<void> forget(String path) async {
    for (final name in [metadataStorageKey, lyricsStorageKey, _undoStorageKey]) {
      await _write(name, path, null);
    }
    final file = await draftFile(path);
    if (await file.exists()) await file.delete();
  }

  static Future<File> draftFile(String path) async {
    final root = await getApplicationSupportDirectory();
    final folder = await Directory(p.join(root.path, 'Studio drafts')).create(recursive: true);
    return File(p.join(folder.path, '${key(path)}.json'));
  }
}
