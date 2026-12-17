import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'package:ffmpeg_kit_audio_flutter/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_audio_flutter/ffmpeg_session.dart';
import 'package:ffmpeg_kit_audio_flutter/return_code.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const _analysisSampleRate = 800;
const _envelopeFramesPerSecond = 20;

@immutable
class AudioEnvelope {
  final List<double> samples;
  final int framesPerSecond;
  final List<List<double>> bands;

  const AudioEnvelope({required this.samples, required this.framesPerSecond, this.bands = const []});

  double bandAt(int band, Duration position) {
    if (bands.isEmpty) return amplitudeAt(position);
    final index = (position.inMicroseconds * framesPerSecond ~/ Duration.microsecondsPerSecond).clamp(
      0,
      bands.length - 1,
    );
    final values = bands[index];
    return values[band.clamp(0, values.length - 1)];
  }

  double amplitudeAt(Duration position) {
    if (samples.isEmpty || position <= Duration.zero) return samples.isEmpty ? 0 : samples.first;
    final frame = position.inMicroseconds * framesPerSecond / Duration.microsecondsPerSecond;
    final lower = frame.floor().clamp(0, samples.length - 1);
    final upper = (lower + 1).clamp(0, samples.length - 1);
    final fraction = (frame - lower).clamp(0.0, 1.0);
    return samples[lower] + (samples[upper] - samples[lower]) * fraction;
  }
}

/// Converts low-rate mono PCM into a normalized RMS envelope. FFmpeg performs
/// only decoding/resampling; this function determines the real pulse strength.
@visibleForTesting
AudioEnvelope audioEnvelopeFromPcm16(
  Uint8List bytes, {
  int inputSampleRate = _analysisSampleRate,
  int framesPerSecond = _envelopeFramesPerSecond,
}) {
  if (bytes.length < 2 || inputSampleRate <= 0 || framesPerSecond <= 0) {
    return AudioEnvelope(samples: const [], framesPerSecond: framesPerSecond);
  }

  final samplesPerFrame = math.max(1, inputSampleRate ~/ framesPerSecond);
  final pcmSamples = bytes.length ~/ 2;
  final raw = <double>[];
  final data = ByteData.sublistView(bytes);

  for (var start = 0; start < pcmSamples; start += samplesPerFrame) {
    final end = math.min(start + samplesPerFrame, pcmSamples);
    var sumSquares = 0.0;
    for (var index = start; index < end; index++) {
      final sample = data.getInt16(index * 2, Endian.little) / 32768.0;
      sumSquares += sample * sample;
    }
    raw.add(math.sqrt(sumSquares / math.max(1, end - start)));
  }

  if (raw.isEmpty) return AudioEnvelope(samples: const [], framesPerSecond: framesPerSecond);
  final sorted = List<double>.from(raw)..sort();
  final low = sorted[((sorted.length - 1) * 0.10).round()];
  final high = sorted[((sorted.length - 1) * 0.95).round()];
  final range = math.max(0.00001, high - low);
  final normalized = <double>[];
  var smoothed = 0.0;

  for (final value in raw) {
    final scaled = math.sqrt(((value - low) / range).clamp(0.0, 1.0));
    final response = scaled > smoothed ? 0.58 : 0.24;
    smoothed += (scaled - smoothed) * response;
    normalized.add(smoothed.clamp(0.0, 1.0));
  }
  return AudioEnvelope(samples: normalized, framesPerSecond: framesPerSecond);
}

class AudioEnvelopeAnalyzer {
  AudioEnvelopeAnalyzer({
    this.cacheNamespace = 'resonance_pulse',
    this.sampleRate = _analysisSampleRate,
    this.spectrum = false,
  });
  final String cacheNamespace;
  final int sampleRate;
  final bool spectrum;
  final Map<String, ({int modified, AudioEnvelope envelope})> _memoryCache = {};
  Process? _windowsProcess;
  final Set<Future<Process>> _windowsLaunches = {};
  int? _androidSessionId;
  int _request = 0;

  void cancel() {
    _request++;
    _windowsProcess?.kill();
    _windowsProcess = null;
    final sessionId = _androidSessionId;
    _androidSessionId = null;
    if (sessionId != null) unawaited(FFmpegKit.cancel(sessionId));
  }

  Future<AudioEnvelope?> analyze(String filePath) async {
    if (filePath.startsWith('http://') || filePath.startsWith('https://')) return null;
    final request = ++_request;
    final source = File(filePath);
    if (!await source.exists()) return null;
    final modified = (await source.lastModified()).millisecondsSinceEpoch;
    final cached = _memoryCache[filePath];
    if (cached != null && cached.modified == modified) return cached.envelope;

    try {
      final cacheDirectory = Directory(p.join((await getTemporaryDirectory()).path, cacheNamespace));
      await cacheDirectory.create(recursive: true);
      final pcmFile = File(p.join(cacheDirectory.path, '${filePath.hashCode.abs()}_$modified.pcm'));
      if (!await pcmFile.exists() || await pcmFile.length() == 0) {
        await _trimCache(cacheDirectory);
        final decoded = Platform.isWindows
            ? await _decodeWindows(filePath, pcmFile, request)
            : Platform.isAndroid
            ? await _decodeAndroid(filePath, pcmFile, request)
            : false;
        if (!decoded) return null;
      }
      if (request != _request || !await pcmFile.exists()) return null;
      final bytes = await pcmFile.readAsBytes();
      final rate = sampleRate, withBands = spectrum;
      final envelope = await Isolate.run(() {
        final amplitude = audioEnvelopeFromPcm16(bytes, inputSampleRate: rate);
        if (!withBands || amplitude.samples.isEmpty) return amplitude;
        return AudioEnvelope(
          samples: amplitude.samples,
          framesPerSecond: amplitude.framesPerSecond,
          bands: _frequencyBands(bytes, rate),
        );
      });
      if (request != _request || envelope.samples.isEmpty) return null;
      if (_memoryCache.length >= 16) _memoryCache.remove(_memoryCache.keys.first);
      _memoryCache[filePath] = (modified: modified, envelope: envelope);
      return envelope;
    } catch (error) {
      debugPrint('[AudioEnvelopeAnalyzer] Could not analyze "$filePath": $error');
      return null;
    }
  }

  Future<bool> _decodeWindows(String input, File output, int request) async {
    final releaseBinary = File(p.join(p.dirname(Platform.resolvedExecutable), 'bin', 'ffmpeg.exe'));
    final developmentBinary = File(p.join(Directory.current.path, 'assets', 'bin', 'ffmpeg.exe'));
    final executable = await releaseBinary.exists() ? releaseBinary.path : developmentBinary.path;
    if (!await File(executable).exists()) return false;

    if (request != _request) return false;
    final launch = Process.start(executable, _arguments(input, output.path), runInShell: false);
    _windowsLaunches.add(launch);
    try {
      final process = await launch;
      _windowsProcess = process;
      if (request != _request) process.kill();
      final stdoutDone = process.stdout.drain<void>();
      final stderrDone = process.stderr.drain<void>();
      final exitCode = await process.exitCode;
      await Future.wait([stdoutDone, stderrDone]);
      if (identical(_windowsProcess, process)) _windowsProcess = null;
      if (request != _request || exitCode != 0) {
        if (await output.exists()) await output.delete();
        return false;
      }
      return await output.exists() && await output.length() > 0;
    } finally {
      _windowsLaunches.remove(launch);
    }
  }

  Future<bool> _decodeAndroid(String input, File output, int request) async {
    final completion = Completer<FFmpegSession>();
    final session = await FFmpegKit.executeWithArgumentsAsync(_arguments(input, output.path), (completed) {
      if (!completion.isCompleted) completion.complete(completed);
    });
    _androidSessionId = session.getSessionId();
    final completed = await completion.future;
    if (_androidSessionId == session.getSessionId()) _androidSessionId = null;
    final success = ReturnCode.isSuccess(await completed.getReturnCode());
    if (request != _request || !success) {
      if (await output.exists()) await output.delete();
      return false;
    }
    return await output.exists() && await output.length() > 0;
  }

  List<String> _arguments(String input, String output) => [
    '-hide_banner',
    '-loglevel',
    'error',
    '-nostdin',
    '-threads',
    '1',
    '-i',
    input,
    '-vn',
    '-ac',
    '1',
    '-ar',
    '$sampleRate',
    '-f',
    's16le',
    '-y',
    output,
  ];

  Future<void> _trimCache(Directory directory) async {
    final files = await directory.list().where((entry) => entry is File).cast<File>().toList();
    if (files.length < 64) return;
    files.sort((first, second) => first.lastModifiedSync().compareTo(second.lastModifiedSync()));
    for (final file in files.take(files.length - 63)) {
      try {
        await file.delete();
      } catch (_) {}
    }
  }

  void dispose() {
    cancel();
    _memoryCache.clear();
  }

  /// A Windows decoder can still be starting when cancellation arrives. Drain
  /// those launches before shutdown releases the library/files it was reading.
  Future<void> close() async {
    dispose();
    try {
      await Future.wait<void>(
        _windowsLaunches.toList().map((launch) async {
          final process = await launch;
          process.kill();
          await process.exitCode;
        }),
      ).timeout(const Duration(seconds: 1));
    } catch (error) {
      debugPrint('[AudioEnvelopeAnalyzer] Decoder shutdown: $error');
    }
  }
}

List<List<double>> _frequencyBands(Uint8List bytes, int rate) {
  const count = 25;
  final frameLength = rate ~/ _envelopeFramesPerSecond;
  final source = ByteData.sublistView(bytes);
  final coefficients = [
    for (var i = 0; i < count; i++)
      2 * math.cos(2 * math.pi * 55 * math.pow((rate * .45) / 55, i / (count - 1)) / rate),
  ];
  final window = [for (var i = 0; i < frameLength; i++) .5 - .5 * math.cos(2 * math.pi * i / (frameLength - 1))];
  final previous = List<double>.filled(count, 0);
  final frames = <List<double>>[];
  final samples = List<double>.filled(frameLength, 0);
  for (var offset = 0; offset + frameLength <= bytes.length ~/ 2; offset += frameLength) {
    for (var i = 0; i < frameLength; i++) {
      samples[i] = source.getInt16((offset + i) * 2, Endian.little) / 32768 * window[i];
    }
    final frame = <double>[];
    for (var band = 0; band < count; band++) {
      final coefficient = coefficients[band];
      double one = 0, two = 0;
      for (final sample in samples) {
        final value = sample + coefficient * one - two;
        two = one;
        one = value;
      }
      final power = math.max(0, one * one + two * two - coefficient * one * two);
      final strength = math.pow(math.sqrt(power) / frameLength * 7, .5).toDouble().clamp(0.0, 1.0);
      previous[band] += (strength - previous[band]) * (strength > previous[band] ? .65 : .3);
      frame.add(previous[band]);
    }
    frames.add(frame);
  }
  return frames;
}
