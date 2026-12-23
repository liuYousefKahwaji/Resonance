import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:resonance/services/youtube/youtube_request.dart';

import 'package:path/path.dart' as p;
import 'package:resonance/core/youtube/windows_process_output.dart';
import 'package:resonance/core/youtube/youtube_access_models.dart';
import 'package:resonance/core/youtube/youtube_failure_classifier.dart';
import 'package:resonance/services/youtube/youtube_access_service.dart';
import 'package:resonance/services/youtube/windows_chromium_connector.dart';

class WindowsYtdlpResult {
  const WindowsYtdlpResult({
    required this.exitCode,
    required this.stdout,
    required this.stderrTail,
    required this.authenticated,
  });

  final int exitCode;
  final String stdout;
  final String stderrTail;
  final bool authenticated;
}

class WindowsYtdlpProcess {
  const WindowsYtdlpProcess({required this.process, required this.authenticated});

  final Process process;
  final bool authenticated;
}

class WindowsYtdlpRunner {
  WindowsYtdlpRunner({YoutubeAccessService? accessService, String? executableDirectory})
    : _accessService = accessService,
      _executableDirectory = executableDirectory;

  static final WindowsYtdlpRunner instance = WindowsYtdlpRunner();
  static const maximumDiagnosticBytes = 64 * 1024;

  YoutubeAccessService? _accessService;
  final String? _executableDirectory;

  void configure(YoutubeAccessService accessService) => _accessService = accessService;

  String get binDirectory => _executableDirectory ?? p.join(p.dirname(Platform.resolvedExecutable), 'bin');
  String get ytDlpPath => p.join(binDirectory, 'yt-dlp.exe');
  String get denoPath => p.join(binDirectory, 'deno.exe');
  String get ffmpegPath => p.join(binDirectory, 'ffmpeg.exe');
  String get ytMusicHomePath => p.join(binDirectory, 'resonance-ytmusic-home.exe');
  bool get hasConfiguredAccess => _accessService?.isConfigured == true;
  final _audioInfo = <String, ({DateTime at, String json, String scope, Uri media})>{};
  String get _accessScope => '${identityHashCode(_accessService)}:${_accessService?.revision ?? 0}';

  /// Exact extractor output stays in memory, including any URL-scoped headers.
  /// It is never written to preferences, files, diagnostics or a backup.
  void rememberAudioInfo(String sourceUrl, String raw) {
    try {
      final info = jsonDecode(raw) as Map<String, dynamic>;
      final id = Uri.tryParse(sourceUrl)?.queryParameters['v'];
      final media = Uri.tryParse(info['url']?.toString() ?? '');
      if (id == null ||
          info['id'] != id ||
          media == null ||
          !media.isScheme('https') ||
          info['vcodec'] != 'none' ||
          (info['protocol'] != null && !{'https', 'http'}.contains(info['protocol']))) {
        return;
      }
      _audioInfo[sourceUrl] = (at: DateTime.now(), json: raw, scope: _accessScope, media: media);
      if (_audioInfo.length > 12) _audioInfo.remove(_audioInfo.keys.first);
    } catch (_) {
      /* A cache miss uses ordinary extraction. */
    }
  }

  String? audioInfoFor(String sourceUrl) {
    final info = _audioInfo[sourceUrl];
    if (info == null) return null;
    final now = DateTime.now();
    if (info.scope != _accessScope ||
        now.difference(info.at) > const Duration(minutes: 5) ||
        !youtubeMediaUrlIsFresh(info.media, now, margin: const Duration(seconds: 90))) {
      _audioInfo.remove(sourceUrl);
      return null;
    }
    return info.json;
  }

  void forgetAudioInfo(String sourceUrl) => _audioInfo.remove(sourceUrl);

  Future<WindowsYtdlpProcess> startWithAudioInfo(List<String> arguments, String info, {bool guest = true}) async {
    final started = await start([...arguments, '--load-info-json', '-'], guest: guest);
    try {
      started.process.stdin.add(utf8.encode(info));
      await started.process.stdin.close();
      return started;
    } catch (_) {
      started.process.kill();
      rethrow;
    }
  }

  List<String> buildArguments(
    List<String> arguments, {
    String? overrideBrowserId,
    String? overrideCookieFile,
    bool guest = false,
  }) => [
    '--js-runtimes',
    'deno:$denoPath',
    '--force-ipv4',
    ...windowsYtDlpUtf8Arguments,
    if (!guest && overrideCookieFile != null) ...[
      '--cookies',
      overrideCookieFile,
    ] else if (!guest && overrideBrowserId != null && !WindowsChromiumConnector.isSource(overrideBrowserId)) ...[
      '--cookies-from-browser',
      overrideBrowserId,
    ] else if (!guest)
      ...?_accessService?.windowsAuthArguments(),
    ...arguments,
  ];

  Future<WindowsYtdlpProcess> start(
    List<String> arguments, {
    String? overrideBrowserId,
    String? overrideCookieFile,
    bool guest = false,
  }) async {
    if (!await File(ytDlpPath).exists()) {
      throw const YoutubeFailure(
        kind: YoutubeFailureKind.unsupported,
        userMessage: 'The bundled YouTube downloader is missing.',
        technicalSummary: 'Missing Windows yt-dlp executable.',
      );
    }
    if (!await File(denoPath).exists()) {
      throw const YoutubeFailure(
        kind: YoutubeFailureKind.unsupported,
        userMessage: 'The bundled YouTube JavaScript runtime is missing.',
        technicalSummary: 'Missing Windows deno executable.',
      );
    }
    final authenticated =
        !guest && (overrideBrowserId != null || overrideCookieFile != null || _accessService?.isConfigured == true);
    WindowsCookieLease? lease;
    try {
      final browser = overrideBrowserId ?? _accessService?.windowsBrowserId;
      if (!guest && overrideCookieFile == null && WindowsChromiumConnector.isSource(browser)) {
        lease = await WindowsChromiumConnector(helperPath: ytMusicHomePath).materialize(browser!);
      }
      final process = await Process.start(
        ytDlpPath,
        buildArguments(
          arguments,
          overrideBrowserId: lease == null ? overrideBrowserId : null,
          overrideCookieFile: lease?.path ?? overrideCookieFile,
          guest: guest,
        ),
        environment: windowsYtDlpUtf8Environment,
        includeParentEnvironment: true,
        runInShell: false,
      );
      if (lease != null) {
        final owned = lease;
        unawaited(process.exitCode.then((_) => owned.close()));
      }
      return WindowsYtdlpProcess(process: process, authenticated: authenticated);
    } on ProcessException catch (error) {
      await lease?.close();
      throw YoutubeFailureClassifier.classify(error, authenticated: authenticated);
    } catch (_) {
      await lease?.close();
      rethrow;
    }
  }

  Future<WindowsYtdlpResult> run(
    List<String> arguments, {
    String? overrideBrowserId,
    String? overrideCookieFile,
    bool guest = false,
    bool reportFailure = true,
    Duration? timeout,
    String? sourceUrl,
    bool requireOutput = false,
    YoutubeRequest? request,
  }) async {
    request?.check();
    final started = await start(
      arguments,
      overrideBrowserId: overrideBrowserId,
      overrideCookieFile: overrideCookieFile,
      guest: guest,
    );
    final stdoutFuture = collectWindowsProcessOutput(started.process.stdout);
    final stderrFuture = _collectTail(started.process.stderr);
    try {
      request?.check();
      final completed = Future.wait<Object>([stdoutFuture, stderrFuture, started.process.exitCode]);
      final owned = request == null ? completed : request.follow(completed);
      final values = timeout == null ? await owned : await owned.timeout(timeout);
      request?.check();
      final result = WindowsYtdlpResult(
        exitCode: values[2] as int,
        stdout: values[0] as String,
        stderrTail: YoutubeFailureClassifier.sanitize(values[1] as String),
        authenticated: started.authenticated,
      );
      if (result.exitCode != 0 || (requireOutput && result.stdout.trim().isEmpty)) {
        final failure = failureForResult(result, sourceUrl: sourceUrl);
        if (reportFailure) _accessService?.observeFailure(failure);
        throw failure;
      }
      return result;
    } on YoutubeRequestCancelled {
      started.process.kill();
      rethrow;
    } on TimeoutException {
      started.process.kill();
      final failure = YoutubeFailure(
        kind: YoutubeFailureKind.network,
        userMessage: 'YouTube took too long to respond.',
        technicalSummary: 'yt-dlp timed out.',
        sourceUrl: sourceUrl,
      );
      if (reportFailure) _accessService?.observeFailure(failure);
      throw failure;
    }
  }

  YoutubeFailure failureForResult(WindowsYtdlpResult result, {String? sourceUrl}) => YoutubeFailureClassifier.classify(
    result.stderrTail.isEmpty ? 'yt-dlp exited with code ${result.exitCode}' : result.stderrTail,
    authenticated: result.authenticated,
    sourceUrl: sourceUrl,
  );

  YoutubeFailure failureForDiagnostics(
    String diagnostics, {
    required bool authenticated,
    String? sourceUrl,
    bool reportFailure = true,
  }) {
    final failure = YoutubeFailureClassifier.classify(diagnostics, authenticated: authenticated, sourceUrl: sourceUrl);
    if (reportFailure) _accessService?.observeFailure(failure);
    return failure;
  }

  Future<void> testAccess(String browserId, String sourceUrl) async {
    final result = await run(
      ['--dump-single-json', '--skip-download', '--no-playlist', '--playlist-end', '1', sourceUrl],
      overrideBrowserId: browserId,
      timeout: const Duration(seconds: 30),
      sourceUrl: sourceUrl,
      requireOutput: true,
    );
    final output = result.stdout;
    if (!RegExp(r'"id"\s*:\s*"[A-Za-z0-9_-]{6,}"').hasMatch(output)) {
      throw YoutubeFailure(
        kind: YoutubeFailureKind.unknown,
        userMessage: 'YouTube did not return a valid video during the access test.',
        technicalSummary: 'Access test output did not contain a video ID.',
        sourceUrl: sourceUrl,
      );
    }
  }

  Future<void> testCookies(String cookiePath, String sourceUrl) async {
    final result = await run(
      ['--dump-single-json', '--skip-download', '--no-playlist', '--playlist-end', '1', sourceUrl],
      overrideCookieFile: cookiePath,
      timeout: const Duration(seconds: 30),
      sourceUrl: sourceUrl,
      requireOutput: true,
    );
    if (!RegExp(r'"id"\s*:\s*"[A-Za-z0-9_-]{6,}"').hasMatch(result.stdout)) {
      throw YoutubeFailure(
        kind: YoutubeFailureKind.unknown,
        userMessage: 'YouTube did not return a valid video during the access test.',
        technicalSummary: 'Access test output did not contain a video ID.',
        sourceUrl: sourceUrl,
      );
    }
  }

  static Future<String> _collectTail(Stream<List<int>> source) async {
    final bytes = <int>[];
    await for (final chunk in source) {
      bytes.addAll(chunk);
      if (bytes.length > maximumDiagnosticBytes) {
        bytes.removeRange(0, bytes.length - maximumDiagnosticBytes);
      }
    }
    return decodeWindowsProcessOutput(bytes);
  }
}
