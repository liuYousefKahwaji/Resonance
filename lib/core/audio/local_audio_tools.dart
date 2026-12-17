import 'dart:async';
import 'dart:io';
import 'package:ffmpeg_kit_audio_flutter/ffmpeg_session.dart';

import 'package:ffmpeg_kit_audio_flutter/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_audio_flutter/ffprobe_kit.dart';
import 'package:ffmpeg_kit_audio_flutter/return_code.dart';
import 'package:path/path.dart' as p;

Future<String> localFfmpegBinary() async {
  final installed = p.join(p.dirname(Platform.resolvedExecutable), 'bin', 'ffmpeg.exe');
  final bundled = p.join(Directory.current.path, 'assets', 'bin', 'ffmpeg.exe');
  if (await File(installed).exists()) return installed;
  if (await File(bundled).exists()) return bundled;
  return 'ffmpeg';
}

/// One owner per export. Cancelling never stops playback or unrelated FFmpeg jobs.
class ExportCancellation {
  bool cancelled = false;
  Process? _process;
  int? _session;
  void cancel() {
    cancelled = true;
    _process?.kill();
    final id = _session;
    if (id != null) unawaited(FFmpegKit.cancel(id).catchError((Object _) {}));
  }

  void check() {
    if (cancelled) throw const FormatException('Cancelled');
  }

  Future<void> run(List<String> args) async {
    check();
    if (Platform.isAndroid) {
      final done = Completer<FFmpegSession>();
      final session = await FFmpegKit.executeWithArgumentsAsync(args, (value) {
        if (!done.isCompleted) done.complete(value);
      });
      _session = session.getSessionId();
      try {
        if (cancelled) cancel();
        final result = await done.future;
        check();
        if (!ReturnCode.isSuccess(await result.getReturnCode())) throw StateError('Audio rendering failed.');
      } finally {
        _session = null;
      }
    } else {
      final process = _process = await Process.start(await localFfmpegBinary(), args);
      try {
        if (cancelled) cancel();
        await Future.wait([process.stdout.drain<void>(), process.stderr.drain<void>()]);
        check();
        if (await process.exitCode != 0) throw StateError('Audio rendering failed.');
      } finally {
        _process = null;
      }
    }
  }
}

Future<void> runLocalFfmpeg(List<String> arguments, {ExportCancellation? cancellation}) async {
  if (cancellation != null) return cancellation.run(arguments);
  if (Platform.isAndroid) {
    final session = await FFmpegKit.executeWithArguments(arguments);
    if (!ReturnCode.isSuccess(await session.getReturnCode())) {
      throw StateError(await session.getOutput() ?? 'Audio rendering failed.');
    }
  } else {
    final result = await Process.run(await localFfmpegBinary(), arguments);
    if (result.exitCode != 0) throw StateError(result.stderr.toString());
  }
}

Future<Duration?> probeLocalAudioDuration(String source) async {
  double? seconds;
  if (Platform.isAndroid) {
    final session = await FFprobeKit.getMediaInformation(source);
    seconds = double.tryParse(session.getMediaInformation()?.getDuration() ?? '');
  } else if (Platform.isWindows) {
    final result = await Process.run(await localFfmpegBinary(), [
      '-hide_banner',
      '-nostdin',
      '-i',
      source,
    ]).timeout(const Duration(seconds: 12));
    final match = RegExp(r'Duration: (\d+):(\d+):(\d+(?:\.\d+)?)').firstMatch(result.stderr.toString());
    if (match != null) {
      seconds = int.parse(match[1]!) * 3600 + int.parse(match[2]!) * 60 + double.parse(match[3]!);
    }
  }
  if ((seconds == null || seconds <= 0) && (Platform.isAndroid || Platform.isWindows)) {
    final arguments = [
      '-v',
      'error',
      '-nostdin',
      '-progress',
      'pipe:1',
      '-i',
      source,
      '-map',
      '0:a:0',
      '-f',
      'null',
      '-',
    ];
    String output;
    if (Platform.isAndroid) {
      final session = await FFmpegKit.executeWithArguments(arguments);
      if (!ReturnCode.isSuccess(await session.getReturnCode())) return null;
      output = await session.getOutput() ?? '';
    } else {
      final result = await Process.run(await localFfmpegBinary(), arguments);
      if (result.exitCode != 0) return null;
      output = result.stdout.toString();
    }
    final sampleTime = RegExp(r'^out_time_us=(\d+)', multiLine: true).allMatches(output).lastOrNull;
    if (sampleTime != null) seconds = int.parse(sampleTime[1]!) / Duration.microsecondsPerSecond;
  }
  if (seconds == null || !seconds.isFinite || seconds <= 0) return null;
  return Duration(microseconds: (seconds * Duration.microsecondsPerSecond).round());
}
