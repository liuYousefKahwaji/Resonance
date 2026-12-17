import 'package:resonance/models/download_transfer_progress.dart';
import 'package:resonance/services/youtube/youtube_request.dart';
import 'package:resonance/l10n/app_strings.dart';
import 'package:resonance/app/theme.dart';
// lib/widgets/youtube/android_youtube.dart
// Fixes:
//  1. Stream title: MetadataCacheService.set() is always awaited BEFORE
//     onFileAdded fires, so TrackTile never races against a missing cache entry.
//  2. _startStreamUrl: metadata fetch failure now falls back gracefully.
//  3. Dialog width capped to screen width to prevent overflow on narrow screens.
//  4. All button rows (URL mode AND search mode) use Wrap so they never
//     overflow on narrow screens — buttons stack cleanly instead of clipping.
//  5. Search-results trailing icons use a Column so they don't overflow.

import '../../services/download/native_download_package.dart';
import 'dart:async';
import 'package:resonance/widgets/common/track_link_menu.dart';
import 'package:resonance/widgets/common/play_next_button.dart';
import 'package:resonance/models/playback_queue_snapshot.dart';
import 'package:resonance/services/download/download_preferences.dart';
import 'dart:convert';
import 'dart:io';
import 'package:ffmpeg_kit_audio_flutter/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_audio_flutter/return_code.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:resonance/services/import_service.dart';
import 'package:resonance/services/lyrics_service.dart';
import 'package:resonance/services/metadata_cache_service.dart';
import 'package:resonance/core/storage/file_service.dart';
import 'package:resonance/models/track_source_record.dart';
import 'package:resonance/models/youtube_download_result.dart';
import 'package:resonance/models/youtube_track.dart';
import 'package:resonance/models/youtube_search_source.dart';
import 'package:resonance/services/track_source_repository.dart';
import 'package:resonance/core/youtube/android_download_event.dart';
import 'package:resonance/services/download_history_repository.dart';
import 'package:resonance/services/download/youtube_download_gate.dart';
import 'package:resonance/services/download/android_download_session.dart';
import 'package:resonance/core/youtube/youtube_access_models.dart';
import 'package:resonance/core/youtube/youtube_failure_classifier.dart';
import 'package:resonance/services/youtube/youtube_access_service.dart';
import 'package:resonance/widgets/youtube/youtube_failure_dialog.dart';

class AndroidYoutubeDownloader {
  static const _method = MethodChannel('resonance/android_youtube');
  static const _searchCacheTtl = Duration(minutes: 5);
  static final Map<String, ({DateTime storedAt, List<YoutubeTrack> tracks})> _searchCache = {};
  static final Map<String, Future<List<YoutubeTrack>>> _searchesInFlight = {};

  static YoutubeFailure _failure(Object error, {String? sourceUrl}) {
    final service = YoutubeAccessService.active;
    final failure = YoutubeFailureClassifier.classify(
      error,
      authenticated: service?.isConfigured ?? false,
      sourceUrl: sourceUrl,
    );
    service?.observeFailure(failure);
    return failure;
  }

  static Future<T?> _invoke<T>(String method, Map<String, Object?> arguments, {String? sourceUrl}) async {
    try {
      return await _method.invokeMethod<T>(method, arguments);
    } catch (error) {
      throw _failure(error, sourceUrl: sourceUrl);
    }
  }

  Future<List<YoutubeTrack>> search(String query, {int limit = 10, YoutubeSearchSource? source}) async {
    final resultLimit = limit.clamp(1, 120).toInt();
    // A two-item type-ahead preview and the submitted first page share one
    // request; later scroll pages ask for a longer prefix only when needed.
    final fetchLimit = resultLimit < 10 ? 10 : resultLimit;
    final normalized = query.trim().toLowerCase();
    final access = YoutubeAccessService.active;
    final key = '${identityHashCode(access)}:${access?.revision ?? 0}:${source?.name ?? 'legacy'}:$normalized';
    final cached = _searchCache[key];
    if (cached != null &&
        DateTime.now().difference(cached.storedAt) < _searchCacheTtl &&
        cached.tracks.length >= fetchLimit) {
      return cached.tracks.take(resultLimit).toList(growable: false);
    }
    final requestKey = '$key:$fetchLimit';
    var pending = _searchesInFlight[requestKey];
    if (pending == null) {
      pending = _runSearch(query.trim(), limit: fetchLimit, source: source);
      _searchesInFlight[requestKey] = pending;
    }
    try {
      final tracks = await pending;
      final previous = _searchCache[key];
      final merged = <YoutubeTrack>[...tracks];
      final seen = merged.map((track) => track.url).toSet();
      if (previous != null && DateTime.now().difference(previous.storedAt) < _searchCacheTtl) {
        merged.addAll(previous.tracks.where((track) => seen.add(track.url)));
      }
      _searchCache[key] = (storedAt: DateTime.now(), tracks: merged);
      if (_searchCache.length > 32) _searchCache.remove(_searchCache.keys.first);
      return merged.take(resultLimit).toList(growable: false);
    } finally {
      if (identical(_searchesInFlight[requestKey], pending)) _searchesInFlight.remove(requestKey);
    }
  }

  Future<List<YoutubeTrack>> _runSearch(String query, {required int limit, YoutubeSearchSource? source}) async {
    final raw = await _invoke<String>('search', {
      'query': query,
      'limit': limit,
      if (source != null) 'source': source.name,
    });
    final decoded = jsonDecode(raw ?? '[]') as List;
    return decoded.map((e) => YoutubeTrack.fromJson(Map<String, dynamic>.from(e as Map))).toList(growable: false);
  }

  Future<YoutubeTrack> lookup(String url) async {
    final raw = await _invoke<String>('getMetadata', {'url': url}, sourceUrl: url);
    if (raw == null || raw.isEmpty) throw StateError('Could not read this link');
    final data = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    data['url'] ??= url;
    return YoutubeTrack.fromJson(data);
  }

  Stream<String> download(
    String url,
    String outputDir, {
    bool? includeCover,
    bool economical = false,
    YoutubeRequest? request,
  }) {
    return AndroidDownloadSession.open(
      url,
      outputDir,
      includeCover: includeCover,
      economical: economical,
      request: request,
    );
  }

  Future<String> _resolveOutputDir() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('download_directory');
    if (saved != null && saved != 'Default App Folder') return saved;
    final dir = await getExternalStorageDirectory();
    return dir?.path ?? (await getApplicationDocumentsDirectory()).path;
  }

  Future<String> get outputDir => _resolveOutputDir();

  Future<List<YoutubeDownloadResult>> downloadAudio(
    String url, {
    required void Function(double percentage, String status) onProgress,
    YoutubeRequest? request,
    void Function(DownloadTransferProgress)? onTransferProgress,
    String? historyTitle,
    String? historyArtist,
  }) => YoutubeDownloadGate.instance.run(
    () => _downloadAudioUnlocked(
      url,
      request: request,
      onTransferProgress: onTransferProgress,
      onProgress: onProgress,
      historyTitle: historyTitle,
      historyArtist: historyArtist,
    ),
    onWaiting: () => onProgress(0, 'Waiting for another download...'),
  );

  Future<List<YoutubeDownloadResult>> _downloadAudioUnlocked(
    String url, {
    required void Function(double percentage, String status) onProgress,
    YoutubeRequest? request,
    void Function(DownloadTransferProgress)? onTransferProgress,
    String? historyTitle,
    String? historyArtist,
  }) async {
    request?.check();
    final pendingTracks =
        <String, ({String path, String? title, String? artist, String? coverPath, String? videoId})>{};
    final done = Completer<void>();
    final convertToMp3 = await DownloadPreferences.format() == AudioDownloadFormat.mp3;
    late final StreamSubscription<String> subscription;
    final economical = await DownloadPreferences.quality() == AudioDownloadQuality.economical;
    subscription = download(url, await outputDir, includeCover: convertToMp3, economical: economical, request: request)
        .listen(
          (event) {
            if (event.startsWith(DownloadTransferProgress.marker)) {
              final transfer = DownloadTransferProgress.parse(event);
              if (transfer != null) onTransferProgress?.call(transfer);
            } else if (event == 'cancelled') {
              if (!done.isCompleted) done.completeError(const YoutubeRequestCancelled());
            } else if (event.startsWith('progress:')) {
              final parts = event.split(':');
              final percentage = double.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0.0;
              onProgress(percentage, parts.length > 2 ? parts.sublist(2).join(':') : 'Downloading...');
            } else if (event.startsWith('track-json:') || event.startsWith('track:')) {
              final trackEvent = parseAndroidDownloadTrackEvent(event);
              if (trackEvent == null) return;
              final path = p.normalize(trackEvent.path);
              final candidateId = trackEvent.videoId;
              pendingTracks[path] = (
                path: path,
                title: trackEvent.title,
                artist: trackEvent.artist,
                coverPath: trackEvent.coverPath,
                videoId: candidateId != null && TrackSourceRepository.isValidYoutubeVideoId(candidateId)
                    ? candidateId
                    : TrackSourceRepository.videoIdFromUrlOrId(url),
              );
            } else if (event == 'done') {
              if (!done.isCompleted) done.complete();
            } else if (event.startsWith('error:')) {
              if (!done.isCompleted) {
                // yt-dlp can report a later playlist-item/extractor failure after
                // already emitting one or more complete local tracks. Preserve the
                // successful files; console/error text must not invalidate them.
                if (pendingTracks.isNotEmpty) {
                  done.complete();
                } else {
                  done.completeError(_failure(event.substring('error:'.length), sourceUrl: url));
                }
              }
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!done.isCompleted) done.completeError(error, stackTrace);
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
        );
    try {
      try {
        await done.future;
      } finally {
        await subscription.cancel();
      }
      request?.check();
      if (pendingTracks.isEmpty) throw Exception('The download completed without an audio file');
      final results = <YoutubeDownloadResult>[];
      for (final track in pendingTracks.values) {
        request?.check();
        if (convertToMp3) onProgress(99, 'Converting audio...');
        var converted = convertToMp3
            ? await convertAndroidYoutubeAudioToMp3(
                track.path,
                request: request,
                title: track.title,
                artist: track.artist,
                coverPath: track.coverPath,
              )
            : track.path;
        request?.check();
        final output = File(converted);
        if (!await output.exists() || await output.length() == 0) {
          throw StateError('The download produced no audio file');
        }
        if (await DownloadPreferences.format() == AudioDownloadFormat.reso) {
          converted = await NativeDownloadPackage.create(
            converted,
            track.title ?? historyTitle ?? p.basenameWithoutExtension(converted),
            track.artist ?? historyArtist ?? '',
            track.videoId,
            () => request?.check(),
            coverPath: track.coverPath,
          );
        }
        await MetadataCacheService.set(
          converted,
          track.title ?? historyTitle ?? p.basenameWithoutExtension(converted),
          track.artist ?? historyArtist ?? 'Unknown Artist',
          artworkUrl: track.videoId == null ? null : TrackSourceRepository.thumbnailUrlFor(track.videoId!),
        );
        if (!convertToMp3) {
          if (track.coverPath case final cover?) {
            try {
              await File(cover).delete();
            } catch (_) {}
          }
        }
        final result = YoutubeDownloadResult(
          localPath: converted,
          youtubeVideoId: track.videoId,
          title: track.title,
          artist: track.artist,
        );
        results.add(result);
        try {
          await const DownloadHistoryRepository().recordSuccess(
            source: track.videoId ?? url,
            localPath: converted,
            title: track.title ?? historyTitle,
            artist: track.artist ?? historyArtist,
          );
        } catch (historyError) {
          debugPrint('Could not save download history: $historyError');
        }
      }
      return results;
    } catch (error) {
      request?.check();
      if (error is YoutubeRequestCancelled) rethrow;
      try {
        await const DownloadHistoryRepository().recordFailure(
          source: url,
          error: error,
          title: historyTitle,
          artist: historyArtist,
        );
      } catch (historyError) {
        debugPrint('Could not save failed download history: $historyError');
      }
      rethrow;
    }
  }
}

Future<String> convertAndroidYoutubeAudioToMp3(
  String inputPath, {
  YoutubeRequest? request,
  String? title,
  String? artist,
  String? coverPath,
  Future<({bool success, String diagnostics})> Function(List<String> arguments)? encode,
}) async {
  Future<({bool success, String diagnostics})> nativeEncode(List<String> arguments) async {
    request?.check();
    final completed = Completer<({bool success, String diagnostics})>();
    var finished = false;
    final session = await FFmpegKit.executeWithArgumentsAsync(arguments, (session) async {
      finished = true;
      try {
        final rc = await session.getReturnCode();
        completed.complete((
          success: ReturnCode.isSuccess(rc),
          diagnostics: ReturnCode.isSuccess(rc) ? '' : (await session.getAllLogsAsString() ?? ''),
        ));
      } catch (error, stack) {
        completed.completeError(error, stack);
      }
    });
    if (request != null) {
      unawaited(
        request.cancelled
            .then((_) async {
              if (!finished) await FFmpegKit.cancel(session.getSessionId());
            })
            .catchError((Object _) {}),
      );
    }
    final result = await completed.future;
    request?.check();
    return result;
  }

  final runEncoder = encode ?? nativeEncode;
  final finalPath = p.join(p.dirname(inputPath), '${p.basenameWithoutExtension(inputPath)}.mp3');
  final outputPath = p.equals(inputPath, finalPath) ? '$finalPath.resonance.mp3' : finalPath;
  final hasCover = coverPath != null && coverPath.isNotEmpty && await File(coverPath).exists();
  final args = <String>['-y', '-i', inputPath];
  if (hasCover) {
    args.addAll(['-i', coverPath, '-map', '0:a:0', '-map', '1:v:0']);
  } else {
    args.add('-vn');
  }
  args.addAll(['-map_metadata', '0']);
  if (title != null && title.isNotEmpty) args.addAll(['-metadata', 'title=$title']);
  if (artist != null && artist.isNotEmpty) args.addAll(['-metadata', 'artist=$artist']);
  if (hasCover) {
    args.addAll([
      '-metadata:s:v',
      'title=Album cover',
      '-metadata:s:v',
      'comment=Cover (front)',
      '-codec:v',
      'mjpeg',
      '-id3v2_version',
      '3',
    ]);
  }
  args.addAll(['-codec:a', 'libmp3lame', '-b:a', '192k', outputPath]);
  request?.check();
  var result = await runEncoder(args);
  request?.check();
  if (!result.success && hasCover) {
    // Artwork is optional. A broken image/unsupported image codec must not
    // discard valid audio or turn a transferred song into a failed download.
    final audioOnly = <String>['-y', '-i', inputPath, '-vn', '-map_metadata', '0'];
    if (title != null && title.isNotEmpty) audioOnly.addAll(['-metadata', 'title=$title']);
    if (artist != null && artist.isNotEmpty) audioOnly.addAll(['-metadata', 'artist=$artist']);
    audioOnly.addAll(['-codec:a', 'libmp3lame', '-b:a', '192k', outputPath]);
    result = await runEncoder(audioOnly);
    request?.check();
  }
  if (!result.success) {
    throw Exception('Audio conversion failed: ${result.diagnostics.trim()}');
  }
  final output = File(outputPath);
  if (!await output.exists() || await output.length() == 0) {
    throw Exception('Audio conversion produced no output file');
  }
  try {
    await File(inputPath).delete();
  } catch (_) {}
  if (hasCover) {
    try {
      await File(coverPath).delete();
    } catch (_) {}
  }
  if (outputPath != finalPath) await File(outputPath).rename(finalPath);
  return finalPath;
}

enum _DialogMode { input, searching, results, downloading }

class AndroidYoutube extends StatefulWidget {
  final Function(String newPath)? onFileAdded;
  const AndroidYoutube({super.key, this.onFileAdded});

  @override
  State<AndroidYoutube> createState() => _AndroidYoutubeState();
}

class _AndroidYoutubeState extends State<AndroidYoutube> {
  final _urlController = TextEditingController();
  final _searchController = TextEditingController();
  final _downloader = AndroidYoutubeDownloader();

  _DialogMode _mode = _DialogMode.input;
  bool _isUrlMode = true;
  List<YoutubeTrack> _searchResults = [];
  double _downloadPercentage = 0.0;
  String _statusMessage = '';

  @override
  void dispose() {
    _urlController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _startDownload(String url, {YoutubeTrack? track}) async {
    setState(() {
      _mode = _DialogMode.downloading;
      _downloadPercentage = 0.0;
      _statusMessage = 'Analyzing URL...';
    });
    try {
      final tracks = await _downloader.downloadAudio(
        url,
        historyTitle: track?.title,
        historyArtist: track?.artist,
        onProgress: (percentage, status) {
          if (mounted) {
            setState(() {
              _downloadPercentage = percentage;
              _statusMessage = status;
            });
          }
        },
      );
      for (final download in tracks) {
        if (download.youtubeVideoId != null) {
          await const TrackSourceRepository().saveSource(
            localPath: download.localPath,
            youtubeVideoId: download.youtubeVideoId!,
            method: TrackSourceMethod.downloadedByResonance,
            lastVerifiedAt: DateTime.now().toUtc(),
          );
        }
        await ImportService.importFiles([download.localPath], (newPath) => widget.onFileAdded?.call(newPath));
        if (track != null) {
          unawaited(
            const LyricsService().prefetch(
              trackId: download.localPath,
              title: track.title,
              artist: track.artist,
              duration: track.durationSeconds == null ? null : Duration(seconds: track.durationSeconds!),
            ),
          );
        }
      }
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(Icons.check_circle, color: Colors.greenAccent),
                SizedBox(width: 8),
                Text(
                  context.tr("Download & Import Complete!"),
                  style: TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.w500),
                ),
              ],
            ),
            backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _mode = _DialogMode.input);
        await showYoutubeFailure(context, error, sourceUrl: url, actionLabel: context.tr("Download failed"));
      }
    }
  }

  Future<void> _startStream(String url, {required String title, required String artist, String? thumbnailUrl}) async {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final snackBarBackground = Theme.of(context).colorScheme.surfaceContainerHigh;

    await MetadataCacheService.set(url, title, artist, artworkUrl: thumbnailUrl);
    final youtubeVideoId = TrackSourceRepository.videoIdFromUrlOrId(url);
    if (youtubeVideoId != null) {
      await const TrackSourceRepository().saveSource(
        localPath: url,
        youtubeVideoId: youtubeVideoId,
        method: TrackSourceMethod.manuallySelected,
      );
    }

    final files = FileService();
    await files.appendTrack(await files.getActivePlaylistNumber(), url);

    widget.onFileAdded?.call(url);

    if (mounted) {
      Navigator.pop(context);
      messenger.showSnackBar(
        SnackBar(
          content: Row(
            children: [
              Icon(Icons.sensors_rounded, color: Colors.greenAccent),
              SizedBox(width: 8),
              Text(
                context.tr("Stream URL Added to Playlist!"),
                style: TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.w500),
              ),
            ],
          ),
          backgroundColor: snackBarBackground,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _startStreamUrl(String url) async {
    Tooltip.dismissAllToolTips();
    if (_mode == _DialogMode.searching || _mode == _DialogMode.downloading) return;
    setState(() {
      _mode = _DialogMode.searching;
      _statusMessage = 'Extracting Video Info...';
    });

    String title;
    String artist;
    String? thumbnailUrl;

    try {
      try {
        final track = await _downloader.lookup(url);
        title = track.title.trim().isNotEmpty ? track.title : _titleFromUrl(url);
        artist = track.artist.trim().isNotEmpty ? track.artist : 'YouTube';
        thumbnailUrl = track.thumbnailUrl;
      } catch (error) {
        if (error is YoutubeFailure && error.isAccessFailure) rethrow;
        title = _titleFromUrl(url);
        artist = 'YouTube';
      }

      if (!mounted) return;
      await _startStream(url, title: title, artist: artist, thumbnailUrl: thumbnailUrl);
    } catch (error) {
      if (!mounted) return;
      setState(() => _mode = _DialogMode.input);
      await showYoutubeFailure(context, error, sourceUrl: url, actionLabel: context.tr("Could not read stream"));
    }
  }

  String _titleFromUrl(String url) {
    try {
      final uri = Uri.parse(url);
      if (uri.host.contains('youtu.be')) {
        return uri.pathSegments.isNotEmpty ? uri.pathSegments.last : 'YouTube Stream';
      }
      final v = uri.queryParameters['v'];
      if (v != null && v.isNotEmpty) return v;
      if (uri.pathSegments.isNotEmpty) return uri.pathSegments.last;
    } catch (_) {}
    return 'YouTube Stream';
  }

  Future<void> _runSearch() async {
    final query = _searchController.text.trim();
    if (query.isEmpty) return;
    setState(() {
      _mode = _DialogMode.searching;
      _searchResults = [];
    });
    try {
      final results = await _downloader.search(query);
      if (mounted) {
        setState(() {
          _searchResults = results;
          _mode = _DialogMode.results;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _mode = _DialogMode.input);
        await showYoutubeFailure(context, e, actionLabel: context.tr("Search failed"));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final screenWidth = MediaQuery.of(context).size.width;
    final maxW = (screenWidth - 32).clamp(0.0, 480.0);

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: resonanceBorderRadius(context, 16)),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height - 48),
          child: SizedBox(
            width: maxW,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.video_library_rounded, color: theme.colorScheme.primary, size: 24),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          context.tr("YouTube · Stream or Download"),
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  switch (_mode) {
                    _DialogMode.input => _buildInputBody(theme),
                    _DialogMode.searching => _buildSearchingBody(theme),
                    _DialogMode.results => _buildResultsBody(theme),
                    _DialogMode.downloading => _buildDownloadingBody(theme),
                  },
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInputBody(ThemeData theme) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Mode toggle — shrink to fit narrow screens
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: SegmentedButton<bool>(
            segments: [
              ButtonSegment(value: true, label: Text(context.tr("URL")), icon: Icon(Icons.link_rounded)),
              ButtonSegment(value: false, label: Text(context.tr("Search")), icon: Icon(Icons.search_rounded)),
            ],
            selected: {_isUrlMode},
            onSelectionChanged: (s) => setState(() => _isUrlMode = s.first),
            style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
          ),
        ),
        const SizedBox(height: 14),
        if (_isUrlMode) ...[
          TextField(
            controller: _urlController,
            decoration: InputDecoration(
              labelText: context.tr("Video / Playlist URL"),
              hintText: 'https://youtu.be/...',
              prefixIcon: const Icon(Icons.link_rounded),
              border: OutlineInputBorder(borderRadius: resonanceBorderRadius(context, 10)),
              filled: true,
            ),
            onSubmitted: (_) {
              final url = _urlController.text.trim();
              if (url.isNotEmpty) _startDownload(url);
            },
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr("Cancel"))),
              const SizedBox(width: 6),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    shape: RoundedRectangleBorder(borderRadius: resonanceBorderRadius(context, 10)),
                    side: BorderSide(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.6)),
                    foregroundColor: Theme.of(context).colorScheme.primary,
                  ),
                  onPressed: () {
                    final url = _urlController.text.trim();
                    if (url.isNotEmpty) _startStreamUrl(url);
                  },
                  icon: const Icon(Icons.sensors_rounded, size: 18),
                  label: FittedBox(child: Text(context.tr("Stream"))),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    shape: RoundedRectangleBorder(borderRadius: resonanceBorderRadius(context, 10)),
                  ),
                  onPressed: () {
                    final url = _urlController.text.trim();
                    if (url.isNotEmpty) _startDownload(url);
                  },
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: FittedBox(child: Text(context.tr("Download"))),
                ),
              ),
            ],
          ),
        ] else ...[
          TextField(
            controller: _searchController,
            decoration: InputDecoration(
              labelText: context.tr("Search YouTube"),
              hintText: context.tr("Artist, song name..."),
              prefixIcon: const Icon(Icons.search_rounded),
              border: OutlineInputBorder(borderRadius: resonanceBorderRadius(context, 10)),
              filled: true,
            ),
            onSubmitted: (_) => _runSearch(),
          ),
          const SizedBox(height: 16),
          // FIX: Search mode also uses Wrap (was a plain Row that could overflow).
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr("Cancel"))),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  shape: RoundedRectangleBorder(borderRadius: resonanceBorderRadius(context, 10)),
                ),
                onPressed: _runSearch,
                icon: const Icon(Icons.search_rounded, size: 18),
                label: Text(context.tr("Search")),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildSearchingBody(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              _isUrlMode
                  ? context.tr("Extracting info...")
                  : context.tr("Searching for \"{0}\"...", [_searchController.text]),
              style: theme.textTheme.bodyMedium,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultsBody(ThemeData theme) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => setState(() => _mode = _DialogMode.input)),
            Expanded(
              child: Text(
                context.tr("Results for \"{0}\"", [_searchController.text]),
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_searchResults.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(child: Text(context.tr("No results found."))),
          )
        else
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              physics: const ClampingScrollPhysics(),
              itemCount: _searchResults.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final result = _searchResults[i];
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  leading: CircleAvatar(
                    backgroundColor: theme.colorScheme.primaryContainer,
                    child: Text(
                      '${i + 1}',
                      style: TextStyle(color: theme.colorScheme.onPrimaryContainer, fontWeight: FontWeight.bold),
                    ),
                  ),
                  title: Text(
                    result.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                  subtitle: Text(
                    [result.artist, if (result.formattedDuration.isNotEmpty) result.formattedDuration].join(' · '),
                    style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant),
                  ),
                  trailing: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      PlayNextButton(entry: PlaybackQueueEntry.youtube(result), surface: PlaybackQueueSurface.discover),
                      TrackLinkMenu(trackId: result.url),
                      SizedBox(
                        width: 36,
                        height: 36,
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          icon: Icon(Icons.sensors_rounded, color: theme.colorScheme.primary, size: 20),
                          tooltip: context.tr("Stream"),
                          onPressed: () => _startStream(
                            result.url,
                            title: result.title,
                            artist: result.artist,
                            thumbnailUrl: result.thumbnailUrl,
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      SizedBox(
                        width: 36,
                        height: 36,
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          icon: Icon(Icons.download_rounded, color: theme.colorScheme.primary, size: 20),
                          tooltip: context.tr("Download"),
                          onPressed: () => _startDownload(result.url, track: result),
                        ),
                      ),
                    ],
                  ),
                  onTap: () => _startStream(
                    result.url,
                    title: result.title,
                    artist: result.artist,
                    thumbnailUrl: result.thumbnailUrl,
                  ),
                );
              },
            ),
          ),
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr("Cancel"))),
        ),
      ],
    );
  }

  Widget _buildDownloadingBody(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.trRendered(_statusMessage),
            style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: resonanceBorderRadius(context, 8),
            child: LinearProgressIndicator(
              value: _downloadPercentage / 100.0,
              minHeight: 10,
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Text(
              '${_downloadPercentage.toStringAsFixed(1)}%',
              style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }
}
