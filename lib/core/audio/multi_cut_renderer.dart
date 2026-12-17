import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffmpeg_kit_audio_flutter/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_audio_flutter/ffmpeg_session.dart';
import 'package:ffmpeg_kit_audio_flutter/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'edit_timeline.dart';
import 'local_audio_tools.dart';
import 'track_audio_renderer.dart';
import 'multi_cut.dart';
import 'playback_preferences.dart' show playbackTrackIdentity;

String _seconds(Duration time) => (time.inMicroseconds / Duration.microsecondsPerSecond).toStringAsFixed(6);

@visibleForTesting
List<String> multiCutRenderArguments(String sourcePath, String outputPath, MultiCut cut) {
  final splitOutputs = [for (var index = 0; index < cut.sections.length; index++) '[source$index]'].join();
  final filters = ['[0:a:0]asetpts=PTS-STARTPTS,asplit=${cut.sections.length}$splitOutputs'];
  for (final (index, section) in cut.sections.indexed) {
    final chain = ['atrim=start=${_seconds(section.start)}:end=${_seconds(section.end!)}', 'asetpts=PTS-STARTPTS'];
    if (cut.transition == MultiCutTransition.fadeOutIn) {
      if (index > 0) {
        final fade = cut.transitionAt(index - 1);
        if (fade > Duration.zero) chain.add('afade=t=in:d=${_seconds(fade)}');
      }
      if (index < cut.sections.length - 1) {
        final fade = cut.transitionAt(index);
        if (fade > Duration.zero) {
          chain.add('afade=t=out:st=${_seconds(section.end! - section.start - fade)}:d=${_seconds(fade)}');
        }
      }
    }
    filters.add('[source$index]${chain.join(',')}[section$index]');
  }

  var joined = 'section0';
  for (var index = 1; index < cut.sections.length; index++) {
    final output = 'join$index';
    final overlap = cut.transition == MultiCutTransition.crossfade ? cut.transitionAt(index - 1) : Duration.zero;
    // Complementary linear gain prevents the overlapping sections from clipping.
    final join = overlap > Duration.zero ? 'acrossfade=d=${_seconds(overlap)}:c1=tri:c2=tri' : 'concat=n=2:v=0:a=1';
    filters.add('[$joined][section$index]$join[$output]');
    joined = output;
  }
  return [
    '-hide_banner',
    '-loglevel',
    'error',
    '-nostdin',
    '-y',
    '-threads',
    '1',
    '-i',
    sourcePath,
    '-filter_complex_threads',
    '1',
    '-filter_complex',
    filters.join(';'),
    '-map',
    '[$joined]',
    '-map_metadata',
    '-1',
    '-c:a',
    'flac',
    '-compression_level',
    '1',
    outputPath,
  ];
}

/// Renders local edits into reusable private FLAC files without touching the original.
class MultiCutRenderer {
  MultiCutRenderer([this._cacheDirectory]);

  final Directory? _cacheDirectory;
  final _pending = <String, _RenderJob>{};
  final _active = <_RenderJob>{};
  bool _closed = false;

  Future<Directory> _directory() async =>
      _cacheDirectory ?? Directory(p.join((await getTemporaryDirectory()).path, 'resonance_multi_cut'));

  String _sourcePrefix(String path) =>
      '${sha256.convert(utf8.encode(playbackTrackIdentity(path))).toString().substring(0, 16)}-';

  String _renderKey(File source, FileStat stat, MultiCut cut) => sha256
      .convert(utf8.encode(jsonEncode([1, source.path, stat.size, stat.modified.microsecondsSinceEpoch, cut.toJson()])))
      .toString();

  Future<void> forget(String path, MultiCut? cut) async {
    final source = File(p.normalize(p.absolute(path)));
    final legacy = cut == null ? null : '${_renderKey(source, await source.stat(), cut)}.flac';
    final prefix = _sourcePrefix(path);
    final directory = await _directory();
    if (!await directory.exists()) return;
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is! File || !(p.basename(entry.path).startsWith(prefix) || p.basename(entry.path) == legacy)) continue;
      try {
        await entry.delete();
      } on FileSystemException {
        // An active back end can hold the cache file briefly after stopping.
      }
    }
  }

  Future<File> render(String sourcePath, MultiCut cut) =>
      _prepare(sourcePath, cut.toJson(), (source, output) => multiCutRenderArguments(source, output, cut));

  Future<File> renderRegions(String sourcePath, EditTimeline timeline) => _prepare(
    sourcePath,
    [
      2,
      timeline.source.inMicroseconds,
      timeline.recipe.adjustments.toJson(),
      timeline.recipe.range.toJson(),
      timeline.recipe.cut?.toJson(),
    ],
    (source, output) =>
        renderTrackAudioArguments(source, output, timeline.recipe.adjustments, timeline: timeline, privateExport: true),
  );

  Future<File> _prepare(String sourcePath, Object data, List<String> Function(String, String) arguments) async {
    if (_closed) throw StateError('The Multi-Cut renderer is closed.');
    final source = File(p.normalize(p.absolute(sourcePath)));
    final stat = await source.stat();
    if (stat.type != FileSystemEntityType.file) throw FileSystemException('Source audio is missing.', sourcePath);
    final directory = await _directory();
    await directory.create(recursive: true);
    if (_closed) throw StateError('The Multi-Cut renderer is closed.');

    final digest = sha256.convert(
      utf8.encode(jsonEncode([1, source.path, stat.size, stat.modified.microsecondsSinceEpoch, data])),
    );
    final key = '${_sourcePrefix(source.path)}$digest';
    final existing = _pending[key];
    if (existing != null && !existing.cancelled) return existing.result;
    final job = _RenderJob();
    _pending[key] = job;
    _active.add(job);
    job.result = _render(job, directory, key, source, arguments).whenComplete(() {
      if (identical(_pending[key], job)) _pending.remove(key);
      _active.remove(job);
    });
    return job.result;
  }

  /// Cancels active work without affecting reusable finished edits.
  void cancelPendingRenders() {
    for (final job in _active) {
      job.cancelled = true;
      job.process?.kill();
      if (job.sessionId case final id?) unawaited(FFmpegKit.cancel(id).catchError((Object _) {}));
    }
  }

  Future<void> close() async {
    _closed = true;
    final completions = [for (final job in _active) job.result.then<void>((_) {}, onError: (Object _) {})];
    cancelPendingRenders();
    await Future.wait(completions);
  }

  Future<File> _render(
    _RenderJob job,
    Directory directory,
    String key,
    File source,
    List<String> Function(String, String) buildArguments,
  ) async {
    final cached = File(p.join(directory.path, '$key.flac'));
    if (await _usable(cached)) {
      _checkActive(job);
      try {
        await cached.setLastModified(DateTime.now());
      } on FileSystemException {
        // A playing cache entry might be locked by the Windows decoder.
      }
      return cached;
    }
    _checkActive(job);
    final temporary = await directory.createTemp('render-');
    try {
      _checkActive(job);
      final output = File(p.join(temporary.path, 'cut.flac'));
      final arguments = buildArguments(source.path, output.path);
      final success = Platform.isWindows
          ? await _runWindows(job, arguments)
          : Platform.isAndroid && await _runAndroid(job, arguments);
      _checkActive(job);
      if (!success || !await _usable(output)) throw StateError('Resonance could not prepare the audio edit.');
      try {
        if (!await _usable(cached)) await output.rename(cached.path);
      } on FileSystemException {
        // A different renderer may have finished the same edit first.
        if (!await _usable(cached)) rethrow;
      }
      await _trimCache(directory, {cached.path, source.path});
      return cached;
    } finally {
      try {
        await temporary.delete(recursive: true);
      } on FileSystemException {
        // A later cache pass can recover space if the OS still holds the file.
      }
    }
  }

  static Future<bool> _usable(File file) async {
    final stat = await file.stat();
    return stat.type == FileSystemEntityType.file && stat.size > 0;
  }

  static void _checkActive(_RenderJob job) {
    if (job.cancelled) throw StateError('Multi-Cut preparation was cancelled.');
  }

  Future<bool> _runWindows(_RenderJob job, List<String> arguments) async {
    final executable = await localFfmpegBinary();
    _checkActive(job);
    final process = await Process.start(executable, arguments, runInShell: false);
    job.process = process;
    if (job.cancelled) process.kill();
    try {
      final outputDone = process.stdout.drain<void>();
      final errorsDone = process.stderr.drain<void>();
      final code = await process.exitCode;
      await Future.wait([outputDone, errorsDone]);
      return code == 0;
    } finally {
      job.process = null;
    }
  }

  Future<bool> _runAndroid(_RenderJob job, List<String> arguments) async {
    final completion = Completer<FFmpegSession>();
    final session = await FFmpegKit.executeWithArgumentsAsync(arguments, (completed) {
      if (!completion.isCompleted) completion.complete(completed);
    });
    job.sessionId = session.getSessionId();
    if (job.cancelled) await FFmpegKit.cancel(session.getSessionId());
    try {
      return ReturnCode.isSuccess(await (await completion.future).getReturnCode());
    } finally {
      job.sessionId = null;
    }
  }

  static Future<void> _trimCache(Directory directory, Set<String> protectedPaths) async {
    const maxFiles = 16;
    const maxBytes = 512 * 1024 * 1024;
    final cacheName = RegExp(r'^(?:[a-f0-9]{16}-)?[a-f0-9]{64}\.flac$');
    final files = <({File file, FileStat stat})>[];
    try {
      await for (final entry in directory.list(followLinks: false)) {
        if (entry is File && cacheName.hasMatch(p.basename(entry.path))) {
          files.add((file: entry, stat: await entry.stat()));
        }
      }
    } on FileSystemException {
      return;
    }
    files.sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
    var count = files.length;
    var bytes = files.fold(0, (sum, item) => sum + item.stat.size);
    for (final item in files) {
      if (count <= maxFiles && bytes <= maxBytes) break;
      if (protectedPaths.contains(item.file.path)) continue;
      try {
        await item.file.delete();
        count--;
        bytes -= item.stat.size;
      } on FileSystemException {
        // Windows keeps actively playing files locked until playback closes.
      }
    }
  }
}

class _RenderJob {
  late final Future<File> result;
  Process? process;
  int? sessionId;
  bool cancelled = false;
}
