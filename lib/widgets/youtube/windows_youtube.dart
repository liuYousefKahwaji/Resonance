import 'package:resonance/models/download_transfer_progress.dart';
import 'package:resonance/services/youtube/youtube_request.dart';
import 'package:resonance/widgets/common/resonance_dialog.dart';
import 'package:resonance/l10n/app_strings.dart';
import 'package:resonance/app/theme.dart';
import '../../services/download/native_download_package.dart';
import 'dart:async';
import 'package:resonance/widgets/common/track_link_menu.dart';
import 'package:resonance/widgets/common/play_next_button.dart';
import 'package:resonance/models/playback_queue_snapshot.dart';
import 'package:resonance/services/download/download_preferences.dart';

import 'dart:convert';

import 'dart:io';

import 'package:flutter/material.dart';

import 'package:path_provider/path_provider.dart';

import 'package:path/path.dart' as p;

import 'package:shared_preferences/shared_preferences.dart';

import 'package:resonance/services/import_service.dart';
import 'package:resonance/services/lyrics_service.dart';
import 'package:resonance/services/metadata_cache_service.dart';
import 'package:resonance/core/storage/file_service.dart';
import 'package:resonance/models/track_source_record.dart';
import 'package:resonance/models/youtube_track.dart';
import 'package:resonance/models/youtube_search_source.dart';
import 'package:resonance/services/youtube/windows_ytmusic_helper.dart';
import 'package:resonance/services/track_source_repository.dart';
import 'package:resonance/services/download_history_repository.dart';
import 'package:resonance/services/download/youtube_download_gate.dart';
import 'package:resonance/core/youtube/windows_process_output.dart';
import 'package:resonance/core/youtube/windows_download_metadata.dart';
import 'package:resonance/models/youtube_download_result.dart';
import 'package:resonance/services/youtube_stats_service.dart';
import 'package:resonance/core/youtube/youtube_access_models.dart';
import 'package:resonance/services/youtube/windows_ytdlp_runner.dart';
import 'package:resonance/services/youtube/windows_fast_search.dart';
import 'package:resonance/widgets/youtube/youtube_failure_dialog.dart';

bool get _isDesktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

// ─── Binary / downloader logic ────────────────────────────────────────────────

class MediaDownloader {
  MediaDownloader({WindowsYtdlpRunner? runner}) : _runner = runner ?? WindowsYtdlpRunner.instance;
  static const _audioExtensions = {'mp3', 'wav', 'm4a', 'ogg', 'opus', 'webm', 'aac', 'flac'};
  static const _searchCacheTtl = Duration(minutes: 5);
  static Future<void>? _binaryInitialization;
  static final Map<String, ({DateTime storedAt, List<YoutubeTrack> tracks})> _searchCache = {};
  static final Map<String, Future<List<YoutubeTrack>>> _searchesInFlight = {};
  static final Set<Process> _backgroundSearchProcesses = {};
  final WindowsYtdlpRunner _runner;

  static void clearSearchCache() {
    _searchCache.clear();
    _searchesInFlight.clear();
  }

  Future<String> get binDirPath async {
    return _runner.binDirectory;
  }

  Future<void> initBinaries() async {
    final existing = _binaryInitialization;
    if (existing != null) return existing;
    final initialization = _verifyBinaries();
    _binaryInitialization = initialization;
    try {
      await initialization;
    } catch (_) {
      if (identical(_binaryInitialization, initialization)) _binaryInitialization = null;
      rethrow;
    }
  }

  Future<void> _verifyBinaries() async {
    final binDir = Directory(await binDirPath);

    for (final exe in ['yt-dlp.exe', 'ffmpeg.exe', 'deno.exe']) {
      final exeFile = File(p.join(binDir.path, exe));
      if (!await exeFile.exists()) {
        throw StateError('Missing Windows downloader tool: ${exeFile.path}');
      }
    }
  }

  void cancelBackgroundSearches() {
    for (final process in _backgroundSearchProcesses.toList(growable: false)) {
      process.kill();
    }
  }

  Future<List<YoutubeTrack>> search(
    String query, {
    int limit = 10,
    bool background = false,
    YoutubeSearchSource source = YoutubeSearchSource.youtube,
  }) async {
    final resultLimit = limit.clamp(1, 120).toInt();
    final fetchLimit = resultLimit < 10 ? 10 : resultLimit;
    final normalizedQuery = '${source.name}:${query.trim().toLowerCase()}';
    final cached = _searchCache[normalizedQuery];
    if (cached != null &&
        DateTime.now().difference(cached.storedAt) < _searchCacheTtl &&
        cached.tracks.length >= fetchLimit) {
      return cached.tracks.take(resultLimit).toList(growable: false);
    }
    final requestKey = '$normalizedQuery:$fetchLimit';
    final inFlight = _searchesInFlight[requestKey];
    if (inFlight != null) {
      return (await inFlight).take(resultLimit).toList(growable: false);
    }
    final search = source == YoutubeSearchSource.music
        ? _runMusicSearch(query.trim(), fetchLimit)
        : _runSearch(query.trim(), limit: fetchLimit, background: background);
    _searchesInFlight[requestKey] = search;
    try {
      final tracks = await search;
      final previous = _searchCache[normalizedQuery];
      final merged = <YoutubeTrack>[...tracks];
      final seen = merged.map((track) => track.url).toSet();
      if (previous != null && DateTime.now().difference(previous.storedAt) < _searchCacheTtl) {
        merged.addAll(previous.tracks.where((track) => seen.add(track.url)));
      }
      _searchCache[normalizedQuery] = (storedAt: DateTime.now(), tracks: merged);
      return merged.take(resultLimit).toList(growable: false);
    } finally {
      if (identical(_searchesInFlight[requestKey], search)) {
        _searchesInFlight.remove(requestKey);
      }
    }
  }

  Future<List<YoutubeTrack>> _runSearch(
    String query, {
    required int limit,
    required bool background,
    bool guest = true,
  }) async {
    if (guest) {
      final fastResults = await _searchMusicVideos(query, limit: limit);
      if (fastResults.length >= limit) return fastResults;
    }
    final started = await _runner.start([
      '--flat-playlist',

      '--dump-json',

      '--no-download',

      'ytsearch$limit:$query',
    ], guest: guest);
    final process = started.process;
    if (background) _backgroundSearchProcesses.add(process);

    final stderrFuture = collectWindowsProcessOutput(process.stderr);

    // Collect all stdout lines then parse — avoids async-forEach gotcha

    final stdout = await collectWindowsProcessOutput(process.stdout);

    final lines = const LineSplitter().convert(stdout);

    final exitCode = await process.exitCode;
    _backgroundSearchProcesses.remove(process);

    final stderr = await stderrFuture;

    if (exitCode != 0) {
      if (guest && _runner.hasConfiguredAccess) {
        return _runSearch(query, limit: limit, background: background, guest: false);
      }
      throw _runner.failureForDiagnostics(
        stderr.isEmpty ? 'yt-dlp exited with code $exitCode' : stderr,
        authenticated: started.authenticated,
      );
    }

    final results = <YoutubeTrack>[];

    for (final line in lines) {
      final trimmed = line.trim();

      if (trimmed.isEmpty || !trimmed.startsWith('{')) continue;

      try {
        final json = jsonDecode(trimmed) as Map<String, dynamic>;

        results.add(YoutubeTrack.fromJson(json));
      } catch (_) {}
    }

    return results;
  }

  Future<List<YoutubeTrack>> _runMusicSearch(String query, int limit) async {
    final raw = await const WindowsYtMusicHelper().invoke(action: 'search', query: query, limit: limit);
    return (jsonDecode(raw) as List)
        .whereType<Map>()
        .map((item) => YoutubeTrack.fromJson(Map<String, dynamic>.from(item)))
        .toList();
  }

  Future<List<YoutubeTrack>> _searchMusicVideos(String query, {required int limit}) async {
    try {
      return await const WindowsFastSearch().search(query, limit: limit);
    } catch (_) {
      return const [];
    }
  }

  Future<YoutubeTrack> lookup(String url) async {
    final result = await _runner.run(
      ['--dump-single-json', '--no-download', '--no-playlist', url],
      sourceUrl: url,
      requireOutput: true,
    );
    return YoutubeTrack.fromJson(jsonDecode(result.stdout) as Map<String, dynamic>);
  }

  /// Search already supplies views. Fill omitted engagement fields through a
  /// small cached HTTP lookup instead of launching a second yt-dlp process for
  /// every result page on Windows.
  Future<List<YoutubeTrack>> hydrateStats(List<YoutubeTrack> tracks) => const YoutubeStatsService().hydrateAll(tracks);

  /// Downloads audio for [url], reporting progress via callbacks.

  ///

  /// BUG FIX 1 — Progress stuck at 0%:

  ///   A custom yt-dlp progress template can be emitted on stdout, while the

  ///   regular download log is emitted on stderr. Both streams must therefore

  ///   be consumed line-by-line while the process is running. Buffering stdout

  ///   until EOF makes the Windows UI jump directly from 0% to 100%.

  ///

  /// BUG FIX 2 — Last track not imported:

  ///   Stream.forEach(async callback) does NOT await the futures — it fires

  ///   and forgets each one. Fixed by collecting stdout into a List via

  ///   .toList(), then iterating sequentially with a plain for loop where

  ///   every await onTrackDownloaded() is properly awaited before the next.

  Future<void> downloadAudio({
    required String url,

    required Function(double percentage, String status) onProgress,

    required Function(String filePath, String? youtubeVideoId) onTrackDownloaded,
    YoutubeRequest? request,
    void Function(DownloadTransferProgress)? onTransferProgress,
    String? historyTitle,
    String? historyArtist,
    FutureOr<void> Function(YoutubeDownloadResult track)? onTrackPrepared,
  }) => YoutubeDownloadGate.instance.run(
    () => _downloadAudioUnlocked(
      url: url,
      request: request,
      onTransferProgress: onTransferProgress,
      onProgress: onProgress,
      onTrackDownloaded: onTrackDownloaded,
      historyTitle: historyTitle,
      historyArtist: historyArtist,
      onTrackPrepared: onTrackPrepared,
    ),
    onWaiting: () => onProgress(0, 'Waiting for another download...'),
  );

  Future<void> _downloadAudioUnlocked({
    required String url,

    required Function(double percentage, String status) onProgress,

    required Function(String filePath, String? youtubeVideoId) onTrackDownloaded,
    YoutubeRequest? request,
    void Function(DownloadTransferProgress)? onTransferProgress,
    String? historyTitle,
    String? historyArtist,
    FutureOr<void> Function(YoutubeDownloadResult track)? onTrackPrepared,
  }) async {
    request?.check();
    onProgress(0, 'Finding audio...');
    final binDir = await binDirPath;

    final ffmpegPath = p.join(binDir, 'ffmpeg.exe');

    final prefs = await SharedPreferences.getInstance();

    final savedPath = prefs.getString('download_directory');

    String targetDir;

    if (savedPath != null && savedPath != 'Default App Folder') {
      targetDir = savedPath;
    } else if (_isDesktop) {
      final downloadDir = await getDownloadsDirectory();

      targetDir = downloadDir?.path ?? (await getApplicationSupportDirectory()).path;
    } else {
      targetDir = (await getApplicationSupportDirectory()).path;
    }

    final outputTemplate = p.join(targetDir, '%(title)s [%(id)s].%(ext)s');
    final convertToMp3 = await DownloadPreferences.format() == AudioDownloadFormat.mp3;
    final economical = await DownloadPreferences.quality() == AudioDownloadQuality.economical;
    final targetDirectory = Directory(targetDir);
    await targetDirectory.create(recursive: true);
    final downloadStartedAt = DateTime.now().subtract(const Duration(seconds: 2));
    final requestedVideoId = TrackSourceRepository.videoIdFromUrlOrId(url);
    final singleVideo = requestedVideoId != null && Uri.tryParse(url)?.queryParameters.containsKey('list') != true;

    const maxAttempts = 2;

    int attempt = 0;
    var guest = true;
    var switchingAccount = false;
    var cachedInfo = singleVideo && !economical ? _runner.audioInfoFor(url) : null;
    var refreshFromStart = false;

    while (attempt < maxAttempts) {
      request?.check();
      attempt++;

      if (switchingAccount) {
        onProgress(0, 'Trying your connected YouTube account...');
        switchingAccount = false;
      } else if (attempt > 1) {
        onProgress(0.0, 'Connection dropped. Retrying ($attempt/$maxAttempts)...');

        final delay = Future<void>.delayed(const Duration(milliseconds: 500));
        await (request?.follow(delay) ?? delay);
        request?.check();
      }

      var importedCount = 0;
      try {
        final arguments = <String>[
          if (refreshFromStart || economical) '--no-continue',
          '--socket-timeout',
          '10',
          '--extractor-retries',
          '1',
          '--retries',
          '3',
          '--fragment-retries',
          '3',
          '--ffmpeg-location',
          ffmpegPath,

          '--format',
          economical ? DownloadPreferences.economicalSelector : DownloadPreferences.bestSelector,

          '--concurrent-fragments',
          '4',

          '--windows-filenames',
          if (convertToMp3) ...[
            '-x',
            '--audio-format',
            'mp3',
            '--embed-metadata',
            '--embed-thumbnail',
            '--convert-thumbnails',
            'jpg',
          ],

          // --progress forces progress output even when stderr is not a TTY
          // (i.e. when piped). Without this yt-dlp silently suppresses all
          // [download] XX.X% lines, leaving the bar stuck at 0%.
          '--progress',

          '--newline',

          '--no-colors',

          '--progress-delta',
          '0.2',

          '--progress-template',
          windowsDownloadProgressTemplate,

          '--yes-playlist',

          '--no-simulate',
          '--print',
          windowsDownloadMetadataTemplate,

          '--print',
          'after_move:%(filepath)s|%(id)s',

          '-o',
          outputTemplate,

          if (cachedInfo == null) url,
        ];
        final started = cachedInfo == null
            ? await _runner.start(arguments, guest: guest)
            : await _runner.startWithAudioInfo(arguments, cachedInfo, guest: guest);
        final process = started.process;
        var exited = false;
        final exitCodeFuture = process.exitCode.whenComplete(() => exited = true);
        if (request != null) {
          unawaited(
            request.cancelled.then((_) async {
              if (exited) return;
              // Kill only this owned process tree, including any FFmpeg child.
              try {
                if (Platform.isWindows) await Process.run('taskkill', ['/PID', '${process.pid}', '/T', '/F']);
              } catch (_) {
              } finally {
                if (!exited) process.kill();
              }
            }),
          );
        }

        final playlistItemRegex = RegExp(r'\[download\]\s+Downloading item\s+(\d+)\s+of\s+(\d+)');
        final alreadyDownloadedRegex = RegExp(r'\[download\]\s+(.+?)\s+has already been downloaded');

        int currentItem = 1;
        int totalItems = 1;
        final outputLines = <String>[];
        final printedPaths = <String>[];
        final metadataById = <String, YoutubeTrack>{};

        void handleLine(String line) {
          final trimmed = line.trim();
          if (trimmed.isEmpty) return;
          final transfer = DownloadTransferProgress.parse(trimmed);
          if (transfer != null) onTransferProgress?.call(transfer);
          outputLines.add(trimmed.length > 512 ? trimmed.substring(trimmed.length - 512) : trimmed);
          if (outputLines.length > 128) outputLines.removeRange(0, outputLines.length - 128);

          final parsedProgress = parseWindowsYtDlpProgress(trimmed);
          if (transfer != null && parsedProgress == null) {
            final total = transfer.totalBytes;
            final downloaded = transfer.downloadedBytes;
            onProgress(
              total != null && total > 0 && downloaded != null ? (downloaded / total * 100).clamp(0, 100) : 0,
              'Downloading...',
            );
            return;
          }
          if (trimmed.contains('resonance_progress:') && parsedProgress != null) {
            final percent = parsedProgress;
            final prefix = totalItems > 1 ? '($currentItem/$totalItems) ' : '';
            onProgress(percent.clamp(0.0, 100.0), '${prefix}Downloading... ${percent.toStringAsFixed(1)}%');
            return;
          }

          final itemMatch = playlistItemRegex.firstMatch(trimmed);
          if (itemMatch != null) {
            currentItem = int.tryParse(itemMatch.group(1) ?? '1') ?? 1;
            totalItems = int.tryParse(itemMatch.group(2) ?? '1') ?? 1;
            return;
          }

          if (trimmed.contains('[download]') && (trimmed.contains('%') || trimmed.contains('(frag'))) {
            final percent = parsedProgress;

            if (percent != null) {
              final prefix = totalItems > 1 ? '($currentItem/$totalItems) ' : '';
              onProgress(percent.clamp(0.0, 100.0), '${prefix}Downloading... ${percent.toStringAsFixed(1)}%');
            }
          } else if (trimmed.contains('[ExtractAudio]') ||
              trimmed.contains('[Merger]') ||
              trimmed.contains('[MoveFiles]')) {
            final prefix = totalItems > 1 ? '($currentItem/$totalItems) ' : '';
            onProgress(99.0, '${prefix}Processing audio...');
          }
        }

        void handleStdoutLine(String line) {
          final trimmed = line.trim();
          if (trimmed.isEmpty) return;
          if (trimmed.startsWith(windowsDownloadMetadataPrefix)) {
            final track = parseWindowsDownloadMetadata(trimmed);
            if (track != null) {
              final id = track.videoId;
              if (id != null) metadataById[id] = track;
            }
            onProgress(0, 'Connecting to audio...');
            return;
          }
          if (trimmed.contains('resonance_progress:') ||
              trimmed.contains('[download]') ||
              trimmed.contains('[ExtractAudio]') ||
              trimmed.contains('[Merger]') ||
              trimmed.contains('[MoveFiles]')) {
            handleLine(trimmed);
          } else {
            printedPaths.add(trimmed);
          }
        }

        // Listen to both pipes before waiting for exit. In particular, the
        // `resonance_progress` template is normally written to stdout, so it
        // cannot share the old completed-output buffering used for paths.
        // allowMalformed keeps a legacy Windows code-page byte from cancelling
        // the stream; the directory scan below remains the path fallback.
        final stdoutDone = decodeWindowsProcessLines(process.stdout).listen(handleStdoutLine).asFuture<void>();
        final stderrDone = decodeWindowsProcessLines(process.stderr).listen(handleLine).asFuture<void>();

        await Future.wait<void>([stdoutDone, stderrDone]);
        await exitCodeFuture;
        request?.check();

        // ── Process filepath lines sequentially, fully awaited ──

        final processedPaths = <String>{};
        var completedRequestedVideo = false;

        Future<void> importPath(String path, {String? youtubeVideoId}) async {
          request?.check();
          var normalized = p.normalize(path);
          if (processedPaths.add(normalized) &&
              await File(normalized).exists() &&
              await File(normalized).length() > 0) {
            final metadata = metadataById[youtubeVideoId];
            final title = metadata?.title ?? historyTitle;
            final artist = metadata?.artist ?? historyArtist;
            if (await DownloadPreferences.format() == AudioDownloadFormat.reso) {
              normalized = await NativeDownloadPackage.create(
                normalized,
                title ?? p.basenameWithoutExtension(normalized),
                artist ?? '',
                youtubeVideoId,
                () => request?.check(),
              );
            }
            if (title != null && artist != null) {
              await MetadataCacheService.set(
                normalized,
                title,
                artist,
                artworkUrl:
                    metadata?.thumbnailUrl ??
                    (youtubeVideoId == null ? null : TrackSourceRepository.thumbnailUrlFor(youtubeVideoId)),
              );
            }
            request?.check();
            await onTrackPrepared?.call(
              YoutubeDownloadResult(
                localPath: normalized,
                youtubeVideoId: youtubeVideoId,
                title: metadata?.title ?? historyTitle,
                artist: metadata?.artist ?? historyArtist,
              ),
            );
            request?.check();
            await onTrackDownloaded(normalized, youtubeVideoId);
            try {
              await const DownloadHistoryRepository().recordSuccess(
                source: youtubeVideoId ?? url,
                localPath: normalized,
                title: metadata?.title ?? historyTitle,
                artist: metadata?.artist ?? historyArtist,
              );
            } catch (historyError) {
              debugPrint('Could not save download history: $historyError');
            }
            importedCount++;
          }
        }

        for (final line in [...printedPaths, ...outputLines]) {
          final trimmed = line.trim();

          if (trimmed.isEmpty) continue;
          final completed = parseWindowsDownloadedPath(trimmed);
          if (completed != null && _looksLikeAudioPath(completed.localPath)) {
            if (singleVideo && completed.youtubeVideoId != requestedVideoId) continue;
            final previousCount = importedCount;
            await importPath(completed.localPath, youtubeVideoId: completed.youtubeVideoId);
            if (importedCount > previousCount && completed.youtubeVideoId == requestedVideoId) {
              completedRequestedVideo = true;
            }
            continue;
          }

          if (trimmed.contains('has already been downloaded')) {
            final match = alreadyDownloadedRegex.firstMatch(trimmed);

            if (match != null) {
              final path = p.normalize(match.group(1)!);

              final inputVideoId = TrackSourceRepository.videoIdFromUrlOrId(url);
              await importPath(path, youtubeVideoId: inputVideoId);
              await importPath(p.setExtension(path, '.mp3'), youtubeVideoId: inputVideoId);
            }
          } else if (!trimmed.contains('[')) {
            // --print after_move:%(filepath)s line
            final separator = trimmed.lastIndexOf('|');
            final candidateId = separator < 0 ? null : trimmed.substring(separator + 1);
            final candidatePath = separator < 0 ? trimmed : trimmed.substring(0, separator);
            if (_looksLikeAudioPath(candidatePath)) {
              final cleanPath = p.normalize(candidatePath);
              await importPath(
                cleanPath,
                youtubeVideoId: candidateId != null && TrackSourceRepository.isValidYoutubeVideoId(candidateId)
                    ? candidateId
                    : TrackSourceRepository.videoIdFromUrlOrId(url),
              );
            }
          }
        }

        final exitCode = await exitCodeFuture;

        if (exitCode != 0 && !(singleVideo && completedRequestedVideo)) {
          final failure = _runner.failureForDiagnostics(
            outputLines.isEmpty ? 'yt-dlp exited with code $exitCode' : outputLines.join('\n'),
            authenticated: started.authenticated,
            sourceUrl: url,
            reportFailure: false,
          );
          if (cachedInfo != null && importedCount == 0 && failure.kind != YoutubeFailureKind.rateLimited) {
            cachedInfo = null;
            refreshFromStart = true;
            _runner.forgetAudioInfo(url);
            onProgress(0, 'Refreshing audio link...');
            attempt--;
            continue;
          }
          // Public songs avoid the browser-cookie import and authenticated
          // player requests. Restricted/format failures still get the user's
          // connected account, without a network-retry backoff first.
          if (guest &&
              importedCount == 0 &&
              _runner.hasConfiguredAccess &&
              failure.kind != YoutubeFailureKind.network &&
              failure.kind != YoutubeFailureKind.rateLimited) {
            guest = false;
            switchingAccount = true;
            attempt--;
            continue;
          }
          throw _runner.failureForDiagnostics(
            failure.technicalSummary,
            authenticated: started.authenticated,
            sourceUrl: url,
          );
        }

        // The printed after_move path is authoritative and avoids scanning a
        // potentially huge Downloads folder twice. Only scan when the console
        // path could not be imported (for example due to a code-page mismatch).
        if (importedCount == 0) {
          await for (final entity in targetDirectory.list()) {
            if (entity is! File || !_looksLikeAudioPath(entity.path)) continue;
            if (singleVideo && !p.basenameWithoutExtension(entity.path).endsWith('[$requestedVideoId]')) continue;
            final modified = await entity.lastModified();
            if (!modified.isBefore(downloadStartedAt)) {
              await importPath(entity.path, youtubeVideoId: TrackSourceRepository.videoIdFromUrlOrId(url));
            }
          }
        }
        if (importedCount == 0) {
          throw Exception('Download finished, but no audio file could be imported');
        }

        return;
      } catch (e) {
        request?.check();
        if (e is YoutubeRequestCancelled) rethrow;
        if (cachedInfo != null &&
            importedCount == 0 &&
            (e is! YoutubeFailure || e.kind != YoutubeFailureKind.rateLimited)) {
          cachedInfo = null;
          refreshFromStart = true;
          _runner.forgetAudioInfo(url);
          onProgress(0, 'Refreshing audio link...');
          attempt--;
          continue;
        }
        debugPrint('Download failure on attempt $attempt: $e');

        if (importedCount > 0 || e is! YoutubeFailure || e.kind != YoutubeFailureKind.network) {
          attempt = maxAttempts;
        } else {
          refreshFromStart = true;
        }

        if (attempt >= maxAttempts) {
          try {
            await const DownloadHistoryRepository().recordFailure(
              source: url,
              error: e,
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
  }

  bool _looksLikeAudioPath(String value) {
    final extension = p.extension(value).replaceFirst('.', '').toLowerCase();
    return _audioExtensions.contains(extension);
  }
}

// ─── UI ───────────────────────────────────────────────────────────────────────

enum _DialogMode { input, searching, results, downloading }

class WindowsYoutube extends StatefulWidget {
  final Function(String newPath)? onFileAdded;

  const WindowsYoutube({super.key, this.onFileAdded});

  @override
  State<WindowsYoutube> createState() => _WindowsYoutubeState();
}

class _WindowsYoutubeState extends State<WindowsYoutube> {
  final _urlController = TextEditingController();

  final _searchController = TextEditingController();

  final _downloader = MediaDownloader();

  _DialogMode _mode = _DialogMode.input;

  bool _isUrlMode = true;

  List<YoutubeTrack> _searchResults = [];

  double _downloadPercentage = 0.0;

  String _statusMessage = '';

  @override
  void initState() {
    super.initState();

    _downloader.initBinaries();
  }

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
      await _downloader.downloadAudio(
        url: url,
        historyTitle: track?.title,
        historyArtist: track?.artist,

        onProgress: (percent, status) {
          if (mounted) {
            setState(() {
              _downloadPercentage = percent;

              _statusMessage = status;
            });
          }
        },

        onTrackDownloaded: (filePath, youtubeVideoId) async {
          if (youtubeVideoId != null) {
            await const TrackSourceRepository().saveSource(
              localPath: filePath,
              youtubeVideoId: youtubeVideoId,
              method: TrackSourceMethod.downloadedByResonance,
              lastVerifiedAt: DateTime.now().toUtc(),
            );
          }
          await ImportService.importFiles([filePath], (newPath) {
            widget.onFileAdded?.call(newPath);
          });
          if (track != null) {
            unawaited(
              const LyricsService().prefetch(
                trackId: filePath,
                title: track.title,
                artist: track.artist,
                duration: track.durationSeconds == null ? null : Duration(seconds: track.durationSeconds!),
              ),
            );
          }
        },
      );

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
    } catch (e) {
      if (mounted) {
        setState(() => _mode = _DialogMode.input);
        await showYoutubeFailure(context, e, sourceUrl: url, actionLabel: context.tr("Download failed"));
      }
    }
  }

  Future<void> _startStream(String url, {String? title, String? artist, String? thumbnailUrl}) async {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final snackBarBackground = Theme.of(context).colorScheme.surfaceContainerHigh;
    final targetTitle = title ?? 'Streaming Track';
    final targetArtist = artist ?? 'YouTube';

    await MetadataCacheService.set(url, targetTitle, targetArtist, artworkUrl: thumbnailUrl);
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

  Future<({String title, String artist, String? thumbnailUrl})> _fetchMetadata(String url) async {
    try {
      final result = await WindowsYtdlpRunner.instance.run(
        ['--dump-json', '--no-download', url],
        sourceUrl: url,
        requireOutput: true,
      );
      final lines = const LineSplitter().convert(result.stdout);

      if (lines.isNotEmpty) {
        final json = jsonDecode(lines.first) as Map<String, dynamic>;
        return (
          title: json['title'] as String? ?? context.tr("Streaming Track"),
          artist: json['uploader'] as String? ?? json['channel'] as String? ?? 'YouTube',
          thumbnailUrl: json['thumbnail']?.toString(),
        );
      }
    } on YoutubeFailure {
      rethrow;
    } catch (_) {}
    final videoId = TrackSourceRepository.videoIdFromUrlOrId(url);
    return (
      title: context.tr("Streaming Track"),
      artist: 'YouTube',
      thumbnailUrl: videoId == null ? null : TrackSourceRepository.thumbnailUrlFor(videoId),
    );
  }

  Future<void> _startStreamUrl(String url) async {
    Tooltip.dismissAllToolTips();
    if (_mode == _DialogMode.searching || _mode == _DialogMode.downloading) {
      return;
    }
    setState(() {
      _mode = _DialogMode.searching;
      _statusMessage = 'Extracting Video Info...';
    });

    try {
      final meta = await _fetchMetadata(url);
      if (!mounted) return;
      await _startStream(url, title: meta.title, artist: meta.artist, thumbnailUrl: meta.thumbnailUrl);
    } catch (error) {
      if (!mounted) return;
      setState(() => _mode = _DialogMode.input);
      await showYoutubeFailure(context, error, sourceUrl: url, actionLabel: context.tr("Could not read stream"));
    }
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

    return ResonanceDialog(
      contentPadding: EdgeInsets.zero,
      content: AnimatedSize(
        duration: const Duration(milliseconds: 200),

        curve: Curves.easeOut,

        child: Container(
          width: 480,

          padding: const EdgeInsets.all(24.0),

          child: Column(
            mainAxisSize: MainAxisSize.min,

            crossAxisAlignment: CrossAxisAlignment.start,

            children: [
              Row(
                children: [
                  Icon(Icons.video_library_rounded, color: theme.colorScheme.primary, size: 28),

                  const SizedBox(width: 12),

                  Text(
                    context.tr("YouTube · Stream or Download"),
                    style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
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
    );
  }

  Widget _buildInputBody(ThemeData theme) {
    return Column(
      mainAxisSize: MainAxisSize.min,

      children: [
        SegmentedButton<bool>(
          segments: [
            ButtonSegment(value: true, label: Text(context.tr("URL")), icon: Icon(Icons.link_rounded)),

            ButtonSegment(value: false, label: Text(context.tr("Search")), icon: Icon(Icons.search_rounded)),
          ],

          selected: {_isUrlMode},

          onSelectionChanged: (s) => setState(() => _isUrlMode = s.first),

          style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
        ),

        const SizedBox(height: 16),

        if (_isUrlMode) ...[
          TextField(
            controller: _urlController,

            autofocus: true,

            decoration: InputDecoration(
              labelText: context.tr("Video, Track, or Playlist URL"),

              hintText: 'https://music.youtube.com/...',

              prefixIcon: const Icon(Icons.link_rounded),

              border: OutlineInputBorder(borderRadius: resonanceBorderRadius(context, 10)),

              filled: true,
            ),

            onSubmitted: (_) {
              if (_urlController.text.trim().isNotEmpty) {
                _startDownload(_urlController.text.trim());
              }
            },
          ),

          const SizedBox(height: 20),

          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr("Cancel"))),

              const SizedBox(width: 8),

              // ── Stream button ──────────────────────────────────────
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: resonanceBorderRadius(context, 10)),
                  side: BorderSide(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.6)),
                  foregroundColor: Theme.of(context).colorScheme.primary,
                ),
                onPressed: () {
                  final url = _urlController.text.trim();
                  if (url.isNotEmpty) _startStreamUrl(url);
                },
                icon: const Icon(Icons.sensors_rounded, size: 18),
                label: Text(context.tr("Stream")),
              ),

              const SizedBox(width: 8),

              // ── Download button ────────────────────────────────────
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: resonanceBorderRadius(context, 10)),
                ),
                onPressed: () {
                  final url = _urlController.text.trim();
                  if (url.isNotEmpty) _startDownload(url);
                },
                icon: const Icon(Icons.download_rounded, size: 18),
                label: Text(context.tr("Download")),
              ),
            ],
          ),
        ] else ...[
          TextField(
            controller: _searchController,

            autofocus: true,

            decoration: InputDecoration(
              labelText: context.tr("Search YouTube"),

              hintText: context.tr("Artist, song name, album..."),

              prefixIcon: const Icon(Icons.search_rounded),

              border: OutlineInputBorder(borderRadius: resonanceBorderRadius(context, 10)),

              filled: true,
            ),

            onSubmitted: (_) => _runSearch(),
          ),

          const SizedBox(height: 20),

          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr("Cancel"))),

              const SizedBox(width: 12),

              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),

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

            Text(context.tr("Searching for \"{0}\"...", [_searchController.text]), style: theme.textTheme.bodyMedium),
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
            IconButton(
              icon: const Icon(Icons.arrow_back),

              onPressed: () => setState(() => _mode = _DialogMode.input),

              tooltip: context.tr("Back"),
            ),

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
          ListView.separated(
            shrinkWrap: true,

            physics: const NeverScrollableScrollPhysics(),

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
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // ── Stream button ──────────────────────────────────
                    PlayNextButton(entry: PlaybackQueueEntry.youtube(result), surface: PlaybackQueueSurface.discover),
                    TrackLinkMenu(trackId: result.url),
                    IconButton(
                      icon: Icon(Icons.sensors_rounded, color: theme.colorScheme.primary),
                      tooltip: context.tr("Stream Now"),
                      onPressed: () => _startStream(
                        result.url,
                        title: result.title,
                        artist: result.artist,
                        thumbnailUrl: result.thumbnailUrl,
                      ),
                    ),
                    // ── Download button ────────────────────────────────
                    IconButton(
                      icon: Icon(Icons.download_rounded, color: theme.colorScheme.primary),
                      tooltip: context.tr("Download"),
                      onPressed: () => _startDownload(result.url, track: result),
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
