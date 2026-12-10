import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'dart:convert';
import 'package:metadata_god/metadata_god.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'cover_crop_service.dart';
import 'metadata_cache_service.dart';
import 'track_source_repository.dart';

enum CoverRepairResult { updated, unchanged, notFound }

/// One artwork policy for rows, mosaics, players and system media controls.
/// Content-addressed files give Flutter a new image key after a cover edit.
class TrackArtworkService {
  const TrackArtworkService({this.directory, this.readEmbedded});
  final Directory? directory;
  final Future<Uint8List?> Function(String)? readEmbedded;
  static final _changes = StreamController<String>.broadcast(sync: true);
  static Stream<String> get changes => _changes.stream;
  static final _writes = <String, Future<File>>{};
  static final _embedded = <String, ({String stamp, Uri? uri})>{};
  static final _revisions = <String, int>{};

  String _key(String path) {
    final normalized = p.normalize(p.absolute(path));
    return sha256.convert(utf8.encode(Platform.isWindows ? normalized.toLowerCase() : normalized)).toString();
  }

  String _preference(String path) => 'track_artwork_override_${_key(path)}';
  String _originalPreference(String path) => 'track_artwork_original_${_key(path)}';
  String _repairPreference(String path) => 'track_artwork_repair_${_key(path)}';

  static void notifyChanged(String path) {
    _embedded.remove(path);
    _revisions[path] = (_revisions[path] ?? 0) + 1;
    _changes.add(path);
  }

  Future<Uri?> resolve(String path, {bool allowRemote = true}) async {
    try {
      return await _resolve(path, allowRemote: allowRemote);
    } catch (_) {
      return null; // Optional artwork must never fail playback or browsing.
    }
  }

  Future<bool> hasOverride(String path) async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_preference(path));
    if (value != null) return value != 'original';
    return prefs.containsKey(_repairPreference(path)) && await resolveOriginal(path, allowRemote: false) == null;
  }

  /// Capture once, before native tag writes can add/replace an embedded picture.
  Future<void> forgetTrack(String path) async {
    final prefs = await SharedPreferences.getInstance();
    notifyChanged(path);
    await Future.wait([
      prefs.remove(_preference(path)),
      prefs.remove(_originalPreference(path)),
      prefs.remove(_repairPreference(path)),
    ]);
  }

  Future<void> rememberOriginal(String path) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(_originalPreference(path))) return;
    final original = await resolveOriginal(path);
    await prefs.setString(_originalPreference(path), original?.toString() ?? 'none');
  }

  /// Preview the original without changing the saved choice until Save is pressed.
  Future<Uri?> resolveOriginal(String path, {bool allowRemote = true}) async {
    try {
      final stored = (await SharedPreferences.getInstance()).getString(_originalPreference(path));
      if (stored == 'none') return null;
      if (stored != null) {
        final uri = Uri.tryParse(stored);
        if (uri?.scheme == 'file') return await File.fromUri(uri!).exists() ? uri : null;
        return allowRemote && (uri?.scheme == 'http' || uri?.scheme == 'https') ? uri : null;
      }
      return await _resolve(path, allowRemote: allowRemote, ignoreOverride: true);
    } catch (_) {
      return null;
    }
  }

  Future<void> restoreOriginal(String path) async {
    await (await SharedPreferences.getInstance()).setString(_preference(path), 'original');
    notifyChanged(path);
  }

  Future<Uri?> _resolve(String path, {required bool allowRemote, bool ignoreOverride = false}) async {
    final revision = _revisions[path] ?? 0;
    if (path.startsWith('https://') || path.startsWith('http://')) {
      final url = (await MetadataCacheService.get(path))?.artworkUrl;
      return allowRemote && url?.isNotEmpty == true ? Uri.tryParse(url!) : null;
    }
    final source = File(path);
    if (!await source.exists()) return null;
    final prefs = await SharedPreferences.getInstance();
    final override = ignoreOverride ? null : prefs.getString(_preference(path));
    if (override == 'none') return null;
    if (override == 'original') return resolveOriginal(path, allowRemote: allowRemote);
    final custom = await _storedCover(override);
    if (custom != null) return custom;
    final stat = await source.stat();
    final stamp = '${stat.modified.microsecondsSinceEpoch}:${stat.size}';
    final entry = _embedded[path];
    Uri? embedded = entry?.stamp == stamp ? entry!.uri : null;
    if (entry?.stamp != stamp) {
      try {
        final bytes = await (readEmbedded?.call(path) ?? _readEmbedded(path));
        if (bytes != null && await _isDecodable(bytes)) embedded = (await _store(bytes)).uri;
      } catch (_) {
        /* Some original containers have no supported tag reader. */
      }
      if (revision != (_revisions[path] ?? 0)) {
        return ignoreOverride
            ? resolveOriginal(path, allowRemote: allowRemote)
            : resolve(path, allowRemote: allowRemote);
      }
      if (_embedded.length >= 80) _embedded.remove(_embedded.keys.first);
      _embedded[path] = (stamp: stamp, uri: embedded);
    }
    if (embedded != null) return embedded;
    final storedOriginal = await _storedCover(prefs.getString(_originalPreference(path)));
    if (storedOriginal != null) return storedOriginal;
    if (!ignoreOverride) {
      final generated = await _storedCover(prefs.getString(_repairPreference(path)));
      if (generated != null) return generated;
    }
    if (!allowRemote) return null;
    final cached = await MetadataCacheService.get(path);
    if (cached?.artworkUrl?.isNotEmpty == true) return Uri.tryParse(cached!.artworkUrl!);
    final sourceRecord = await const TrackSourceRepository().getSourceForTrack(path);
    return sourceRecord == null ? null : Uri.parse(TrackSourceRepository.thumbnailUrlFor(sourceRecord.youtubeVideoId));
  }

  Future<Uint8List?> _readEmbedded(String path) async {
    final bytes = (await MetadataGod.readMetadata(file: path)).picture?.data;
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  Future<Uri?> _storedCover(String? value) async {
    final uri = value == null ? null : Uri.tryParse(value);
    return uri?.scheme == 'file' && await File.fromUri(uri!).exists() ? uri : null;
  }

  Future<bool> _isDecodable(Uint8List bytes) async {
    if (bytes.isEmpty) return false;
    try {
      (await decodeCoverImage(bytes, maxSize: 64)).dispose();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<File> _store(Uint8List bytes, {bool verifyExisting = false}) async {
    final folder = directory ?? Directory(p.join((await getApplicationSupportDirectory()).path, 'track_artwork'));
    await folder.create(recursive: true);
    final digest = sha256.convert(bytes);
    final file = File(p.join(folder.path, '$digest.png'));
    // Image decoders detect JPEG/PNG/WebP from bytes, irrespective of the suffix.
    return _writes.putIfAbsent(file.path, () async {
      try {
        if (!await file.exists() || (verifyExisting && sha256.convert(await file.readAsBytes()) != digest)) {
          await file.writeAsBytes(bytes, flush: true);
        }
        return file;
      } finally {
        _writes.remove(file.path);
      }
    });
  }

  Future<void> saveCover(String path, Uint8List bytes) async {
    if (bytes.isEmpty) throw ArgumentError('Empty cover image');
    final file = await _store(bytes);
    await (await SharedPreferences.getInstance()).setString(_preference(path), file.uri.toString());
    notifyChanged(path);
  }

  /// Shared by cover lookup and the local editor's remote cover fallback.
  static Future<Uint8List> downloadCover(String url) async {
    final uri = Uri.parse(url);
    if (!uri.hasAuthority || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw const FormatException('Invalid cover URL');
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.userAgentHeader, 'Mozilla/5.0');
      final response = await request.close().timeout(const Duration(seconds: 10));
      if (response.statusCode < 200 || response.statusCode >= 300) return Uint8List(0);
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 10))) {
        if (bytes.length + chunk.length > 4 * 1024 * 1024) throw StateError('Cover image too large');
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    } finally {
      client.close(force: true);
    }
  }

  Future<File?> _downloadArtwork(String url, Future<Uint8List> Function(String) download) async {
    try {
      final bytes = await download(url);
      return await _isDecodable(bytes) ? await _store(bytes, verifyExisting: true) : null;
    } catch (_) {
      return null;
    }
  }

  Future<CoverRepairResult> _saveGeneratedCover(String path, File file, int revision) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(_preference(path)) || revision != (_revisions[path] ?? 0)) {
      return CoverRepairResult.unchanged;
    }
    // Separate from manual choices so another repair can update the same track.
    if (!await prefs.setString(_repairPreference(path), file.uri.toString())) return CoverRepairResult.notFound;
    notifyChanged(path);
    return CoverRepairResult.updated;
  }

  /// Restore original artwork or recover a missing or unreadable source cover.
  Future<CoverRepairResult> repairSourceCover(
    String path, {
    required Future<Uint8List> Function(String) download,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(_preference(path))) return CoverRepairResult.unchanged;
    final revision = _revisions[path] ?? 0;
    final original = await _resolve(path, allowRemote: false, ignoreOverride: true);
    final repairKey = _repairPreference(path);
    if (original != null) {
      if (!prefs.containsKey(repairKey) ||
          prefs.containsKey(_preference(path)) ||
          revision != (_revisions[path] ?? 0)) {
        return CoverRepairResult.unchanged;
      }
      if (!await prefs.remove(repairKey)) return CoverRepairResult.notFound;
      notifyChanged(path);
      return CoverRepairResult.updated;
    }

    final generated = await _storedCover(prefs.getString(repairKey));
    if (generated != null) {
      try {
        if (await _isDecodable(await File.fromUri(generated).readAsBytes())) return CoverRepairResult.unchanged;
      } on FileSystemException {
        // A missing or unreadable cache file can be recovered from its source.
      }
    }
    final cached = (await MetadataCacheService.get(path))?.artworkUrl;
    final source = await const TrackSourceRepository().getSourceForTrack(path);
    final urls = {
      if (cached != null && cached.isNotEmpty) cached,
      if (source != null) TrackSourceRepository.thumbnailUrlFor(source.youtubeVideoId),
    };
    if (urls.isEmpty) return CoverRepairResult.unchanged;

    for (final url in urls) {
      final file = await _downloadArtwork(url, download);
      if (file != null) return _saveGeneratedCover(path, file, revision);
    }
    return CoverRepairResult.notFound;
  }

  Future<CoverRepairResult> fillMissingCover(
    String path, {
    required Future<Uint8List> Function(String) download,
    required Future<String?> Function() lookup,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey(_preference(path))) return CoverRepairResult.unchanged;
    final revision = _revisions[path] ?? 0;
    if (await resolve(path, allowRemote: false) != null) return CoverRepairResult.unchanged;
    final cached = await MetadataCacheService.get(path);
    final source = await const TrackSourceRepository().getSourceForTrack(path);
    final tried = <String>{};
    Future<CoverRepairResult?> attempt(String? url) async {
      if (url == null || url.isEmpty || !tried.add(url)) return null;
      final file = await _downloadArtwork(url, download);
      return file == null ? null : _saveGeneratedCover(path, file, revision);
    }

    return await attempt(cached?.artworkUrl) ??
        (source == null ? null : await attempt(TrackSourceRepository.thumbnailUrlFor(source.youtubeVideoId))) ??
        await attempt(await lookup()) ??
        CoverRepairResult.notFound;
  }

  /// Called only after a successful tag edit. A deliberate removal must not
  /// silently restore the downloaded YouTube thumbnail.
  Future<void> embeddedChanged(String path, {bool removed = false}) async {
    final prefs = await SharedPreferences.getInstance();
    if (removed) {
      await prefs.setString(_preference(path), 'none');
    } else {
      await prefs.remove(_preference(path));
    }
    notifyChanged(path);
  }
}
