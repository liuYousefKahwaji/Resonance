import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:resonance/services/track_source_repository.dart';
import 'studio_library_data.dart';

/// Cached metadata for a single track.
class CachedTrackMetadata {
  final String title;
  final String artist;
  final String? artworkUrl;

  const CachedTrackMetadata({required this.title, required this.artist, this.artworkUrl});
}

/// Caches extracted track metadata (title/artist) so the library list
/// doesn't need to re-run [AudioMetadata.extract] (which hits the disk
/// and parses file headers) every time a TrackTile is rebuilt - e.g. when
/// scrolling a ListView.builder that recycles widgets.
///
/// Entries are keyed by file path and validated against the file's last
/// modified time, so if a file is replaced/re-tagged, the cache is
/// automatically invalidated for that entry.
///
/// Storage: a single JSON blob in SharedPreferences. Simple, and plenty
/// fast for a personal library (hundreds to a few thousand tracks).
class MetadataCacheService {
  // v1 could associate a completed asynchronous metadata read with a local
  // file row which had already switched to a different playlist/track. Local
  // entries are rebuilt from file tags under v2. Stream entries are retained
  // because they have no local tags and were populated directly from YouTube.
  static const String _prefsKey = 'track_metadata_cache_v2';
  static const List<String> _discardedPrefsKeys = ['track_metadata_cache_v1'];

  // In-memory mirror so repeated lookups during a scroll session don't
  // even need to touch SharedPreferences.
  static Map<String, dynamic>? _cache;
  static Future<void>? _loadingFuture;
  static Timer? _persistDebounce;
  static Future<void> _pendingPersist = Future<void>.value();

  static Future<void> _ensureLoaded() async {
    if (_cache != null) return;
    if (_loadingFuture != null) {
      await _loadingFuture;
      return;
    }

    _loadingFuture = () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_prefsKey);
        if (raw != null) {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
            for (final key in _discardedPrefsKeys) {
              if (prefs.containsKey(key)) await prefs.remove(key);
            }
            _cache = decoded;
            return;
          }
        }

        final retainedStreams = <String, dynamic>{};
        for (final key in _discardedPrefsKeys) {
          final legacyRaw = prefs.getString(key);
          if (legacyRaw != null) {
            try {
              final legacy = jsonDecode(legacyRaw);
              if (legacy is Map<String, dynamic>) {
                for (final entry in legacy.entries) {
                  if (_isStreamUrl(entry.key) && entry.value is Map) {
                    retainedStreams[entry.key] = entry.value;
                  }
                }
              }
            } catch (_) {}
          }
          if (prefs.containsKey(key)) await prefs.remove(key);
        }
        _cache = retainedStreams;
        if (retainedStreams.isNotEmpty) {
          await prefs.setString(_prefsKey, jsonEncode(retainedStreams));
        }
        return;
      } catch (_) {
        // Corrupted cache - start fresh rather than crashing.
      }
      _cache = {};
    }();

    await _loadingFuture;
  }

  static Future<void> _persist() async {
    if (_cache == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(_cache));
    } catch (_) {
      // Non-fatal: worst case, the cache just isn't persisted this run.
    }
  }

  static void _schedulePersist() {
    _persistDebounce?.cancel();
    _persistDebounce = Timer(const Duration(milliseconds: 750), () {
      // Coalesce the many metadata discoveries caused by the first library
      // scroll into one JSON encode/preferences write.
      _pendingPersist = _pendingPersist.then((_) => _persist());
    });
  }

  static Future<void> flush() async {
    _persistDebounce?.cancel();
    _persistDebounce = null;
    await _loadingFuture;
    await _pendingPersist;
    await _persist();
  }

  static Future<void> reloadAfterRestore() async {
    _persistDebounce?.cancel();
    _persistDebounce = null;
    await _pendingPersist;
    _cache = null;
    _loadingFuture = null;
    await _ensureLoaded();
  }

  static bool _isStreamUrl(String path) => path.startsWith('http://') || path.startsWith('https://');

  /// Returns cached metadata for [filePath] if present and still valid
  /// (i.e. the file's last-modified time hasn't changed since caching).
  /// Returns null on cache miss or invalidation - caller should extract
  /// fresh metadata and call [set].
  static Future<CachedTrackMetadata?> get(String filePath) async {
    await _ensureLoaded();
    if (!_isStreamUrl(filePath)) {
      final preferred = await StudioLibraryData.metadata(filePath);
      if (preferred != null) {
        return CachedTrackMetadata(
          title: preferred['title'] as String,
          artist: preferred['artist'] as String,
          artworkUrl: (_cache![filePath] as Map?)?['artworkUrl'] as String?,
        );
      }
    }
    final entry = _cache![filePath];
    if (entry == null || entry is! Map) return null;

    if (!_isStreamUrl(filePath)) {
      try {
        final cachedMtime = entry['mtime'] as int?;
        final currentMtime = (await File(filePath).lastModified()).millisecondsSinceEpoch;
        if (cachedMtime == null || cachedMtime != currentMtime) {
          return null;
        }
      } catch (_) {
        // If we can't stat the file, don't trust the cache.
        return null;
      }
    }

    final title = entry['title'] as String?;
    final artist = entry['artist'] as String?;
    if (title == null || artist == null) return null;

    var artworkUrl = entry['artworkUrl']?.toString().trim();
    if (_isStreamUrl(filePath) && (artworkUrl == null || artworkUrl.isEmpty)) {
      final videoId = TrackSourceRepository.videoIdFromUrlOrId(filePath);
      if (videoId != null) artworkUrl = TrackSourceRepository.thumbnailUrlFor(videoId);
    }
    return CachedTrackMetadata(
      title: title,
      artist: artist,
      artworkUrl: artworkUrl?.isNotEmpty == true ? artworkUrl : null,
    );
  }

  /// Stores metadata for [filePath], tagged with the file's current
  /// last-modified time for future invalidation checks.
  static Future<void> set(String filePath, String title, String artist, {String? artworkUrl}) async {
    await _ensureLoaded();

    int mtime = 0;
    if (!_isStreamUrl(filePath)) {
      try {
        mtime = (await File(filePath).lastModified()).millisecondsSinceEpoch;
      } catch (_) {
        mtime = 0;
      }
    }

    final existing = _cache![filePath];
    final retainedArtwork = artworkUrl?.trim().isNotEmpty == true
        ? artworkUrl!.trim()
        : existing is Map
        ? existing['artworkUrl']?.toString()
        : null;
    _cache![filePath] = {
      'title': title,
      'artist': artist,
      'mtime': mtime,
      'isStream': _isStreamUrl(filePath),
      if (retainedArtwork?.isNotEmpty == true) 'artworkUrl': retainedArtwork,
    };

    _schedulePersist();
  }

  /// Seed a transferred playlist in one memory update and one debounced write.
  /// Import must not wait for remote extraction just to display track names.
  static Future<void> setStreams(Map<String, CachedTrackMetadata> tracks) async {
    await _ensureLoaded();
    for (final entry in tracks.entries) {
      if (!_isStreamUrl(entry.key)) throw ArgumentError('Expected stream metadata');
      _cache![entry.key] = {
        'title': entry.value.title,
        'artist': entry.value.artist,
        'mtime': 0,
        'isStream': true,
        if (entry.value.artworkUrl != null) 'artworkUrl': entry.value.artworkUrl,
      };
    }
    if (tracks.isNotEmpty) _schedulePersist();
  }

  /// Removes a single entry (e.g. when a track is deleted from the library).
  static Future<void> remove(String filePath) async {
    await _ensureLoaded();
    if (_cache!.remove(filePath) != null) {
      _persistDebounce?.cancel();
      await _pendingPersist;
      await _persist();
    }
  }

  /// Clears the entire cache. Useful for a "rescan library" settings option.
  static Future<void> clear() async {
    _persistDebounce?.cancel();
    _cache = {};
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefsKey);
      for (final key in _discardedPrefsKeys) {
        await prefs.remove(key);
      }
    } catch (_) {}
  }
}
