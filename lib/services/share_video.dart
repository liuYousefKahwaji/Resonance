import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import '../core/audio/audio_envelope_analyzer.dart';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import '../core/audio/local_audio_tools.dart';
import '../models/lyrics.dart';
import 'share_track.dart';
import 'track_file_sharing.dart';

enum SceneStyle { artwork, lyrics, both }

enum VideoTemplate { resonance, cinematic, minimal, visualizer }

enum VideoVisualizer { bars, line, radial, off }

class VideoScene {
  final ShareTrack track;
  final ui.Image? image;
  final SceneStyle style;
  final LyricsDocument? lyrics;
  final Color accent;
  final Size size;
  final AudioEnvelope? envelope;
  final VideoTemplate template;
  final VideoVisualizer visualizer;
  final double blur, motion, lyricScale, lyricOffset;
  final bool watermark;
  final int fps;
  int get bitrate => (size.shortestSide * 4200).round().clamp(1500000, 5000000);
  VideoScene(
    this.track,
    this.image,
    this.style,
    this.lyrics,
    this.accent,
    this.size, {
    this.envelope,
    this.template = VideoTemplate.resonance,
    this.visualizer = VideoVisualizer.bars,
    this.blur = 32,
    this.motion = 1,
    this.lyricScale = 1,
    this.lyricOffset = 0,
    this.watermark = true,
    this.fps = 30,
  });
  void paint(Canvas c, Duration time, {bool background = true, bool words = true}) {
    final w = size.width, h = size.height, u = size.shortestSide;
    final center = Offset(w / 2, h / 2);
    final area = Offset.zero & size;
    final artOnly = style == SceneStyle.artwork, textOnly = style == SceneStyle.lyrics;
    final cinematic = template == VideoTemplate.cinematic;
    final minimal = template == VideoTemplate.minimal;
    final titleY = artOnly ? .775 : (textOnly ? .16 : .49);
    final artistY = titleY + .062;
    const artistSize = .03, headerLineHeight = 1.2;
    final visualizerY = h * .89;
    const barMin = .008;
    final barRange = template == VideoTemplate.visualizer ? .08 : .043;
    final seconds = time.inMicroseconds / 1e6;
    final artY = h * (artOnly ? .41 : .26);
    final side = u * (artOnly ? (cinematic ? .66 : .57) : (cinematic ? .44 : .34));
    final artRect = Rect.fromCenter(center: Offset(center.dx, artY), width: side, height: side);
    void label(String s, double y, double font, Color color, {int lines = 1, bool bold = false, InlineSpan? span}) {
      final rtl = RegExp(r'[\u0590-\u08ff]').hasMatch(s);
      final painter = TextPainter(
        text: TextSpan(
          text: span == null ? s : null,
          children: span == null ? null : [span],
          style: TextStyle(
            color: color,
            fontSize: font * u,
            fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
            height: headerLineHeight,
          ),
        ),
        textAlign: TextAlign.center,
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        maxLines: lines,
        ellipsis: '…',
      )..layout(maxWidth: w * .86);
      painter.paint(c, Offset((w - painter.width) / 2, y * h - painter.height / 2));
      painter.dispose();
    }

    if (background) {
      c.drawRect(
        area,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.alphaBlend(accent.withValues(alpha: minimal ? .14 : .48), const Color(0xff171523)),
              const Color(0xff090912),
            ],
          ).createShader(area),
      );
      if (image != null && !minimal && !textOnly) {
        c.save();
        c.clipRect(area);
        c.saveLayer(area, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur));
        paintImage(canvas: c, rect: area.inflate(70), image: image!, fit: BoxFit.cover, opacity: .32);
        c.restore();
        c.restore();
        c.drawRect(
          area,
          Paint()
            ..shader = const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x10000000), Color(0xc0000000)],
            ).createShader(area),
        );
      }
      if (!textOnly && !(cinematic && image != null)) {
        final rect = artRect;
        if (image != null) {
          final fitted = applyBoxFit(
            BoxFit.contain,
            Size(image!.width.toDouble(), image!.height.toDouble()),
            rect.size,
          ).destination;
          final box = RRect.fromRectAndRadius(Alignment.center.inscribe(fitted, rect), Radius.circular(u * .025));
          c.drawShadow(Path()..addRRect(box), Colors.black, 18, false);
          c.save();
          c.clipRRect(box);
          paintImage(canvas: c, rect: rect, image: image!, fit: BoxFit.contain, filterQuality: FilterQuality.high);
          c.restore();
        } else {
          label('♫', artOnly ? 0.41 : .26, .16, Colors.white);
        }
      }
      label(track.title, titleY, artOnly ? 0.055 : .038, Colors.white, bold: true);
      label(track.artist, artistY, artistSize, Colors.white70);
      if (watermark) label('R E S O N A N C E', .956, .018, Colors.white60, bold: true);
    }
    if (!words) return;
    final energy = envelope?.amplitudeAt(time) ?? 0;
    final drift = .5 + .24 * motion * math.sin(seconds / 3);
    final glow = Rect.fromCircle(center: Offset(w * drift, h * .58), radius: w * .72);
    c.drawRect(
      area,
      Paint()
        ..shader = RadialGradient(
          colors: [
            accent.withValues(alpha: minimal ? .025 : .09 + energy * .07),
            Colors.transparent,
          ],
        ).createShader(glow),
    );
    if (cinematic && image != null && !textOnly) {
      c.save();
      c.clipRRect(RRect.fromRectAndRadius(artRect, Radius.circular(u * .025)));
      final drift = Offset(math.sin(seconds / 9) * side * .025 * motion, math.cos(seconds / 11) * side * .018 * motion);
      paintImage(canvas: c, rect: artRect.inflate(side * .05 * motion).shift(drift), image: image!, fit: BoxFit.cover);
      c.restore();
    }

    // The bars use the rendered mix's amplitude envelope. Neighboring bars
    // use nearby samples to keep the display moving with sustained notes.
    final points = Path();
    final vizPaint = Paint()..color = Color.lerp(Colors.white, accent, .55)!.withValues(alpha: .70);
    for (var n = 0; n < (visualizer == VideoVisualizer.off ? 0 : 25); n++) {
      final sample =
          (template == VideoTemplate.visualizer
              ? envelope?.bandAt(n, time)
              : envelope?.amplitudeAt(time + Duration(milliseconds: (n - 12) * 12))) ??
          0;
      final shape = 1 - (n - 12).abs() / 19;
      final barHeight = u * (barMin + barRange * sample * shape);
      final x = w / 2 + (n - 12) * u * .022;
      if (visualizer == VideoVisualizer.line) {
        final y = visualizerY - barHeight / 2;
        if (n == 0) {
          points.moveTo(x, y);
        } else {
          points.lineTo(x, y);
        }
        continue;
      }
      if (visualizer == VideoVisualizer.radial) {
        final angle = n / 25 * math.pi * 2;
        final direction = Offset(math.cos(angle), math.sin(angle));
        final origin = Offset(w / 2, visualizerY);
        c.drawLine(
          origin + direction * u * .018,
          origin + direction * (u * .018 + barHeight * .42),
          Paint()
            ..color = vizPaint.color
            ..strokeWidth = u * .003
            ..strokeCap = StrokeCap.round,
        );
        continue;
      }
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x, visualizerY), width: u * .011, height: barHeight),
          Radius.circular(u * .006),
        ),
        vizPaint,
      );
    }
    if (visualizer == VideoVisualizer.line) {
      c.drawPath(
        points,
        Paint()
          ..color = vizPaint.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = u * .004
          ..strokeCap = StrokeCap.round,
      );
    }

    if (style == SceneStyle.artwork) return;
    final lines = lyrics?.lines ?? [];
    if (lines.isEmpty) return;
    final plain = lyrics?.timingQuality == LyricTimingQuality.plain;
    final index = math.max(0, lines.lastIndexWhere((l) => l.start != null && l.start! <= time));
    final anchor = (style == SceneStyle.both ? .705 : .52) + lyricOffset;
    final spacing = style == SceneStyle.both ? .074 : .10;
    final elapsed = (time - (lines[index].start ?? Duration.zero)).inMilliseconds;
    final transition = index == 0 || plain
        ? 0.0
        : 1 - Curves.easeOutCubic.transform((elapsed / 340).clamp(0, 1).toDouble());
    final lyricsTop = h * artistY + u * (artistSize * headerLineHeight / 2 + .015);
    final lyricsBottom = visualizerY - u * ((barMin + barRange) * .55 + .024);
    c.save();
    c.clipRect(Rect.fromLTRB(0, lyricsTop, w, lyricsBottom));
    for (var offset = -2; offset <= 2; offset++) {
      final at = index + offset;
      if (at < 0 || at >= lines.length) continue;
      final line = lines[at];
      final active = offset == 0;
      if (minimal && offset.abs() > 1) continue;
      final opacity = active ? 1 - .25 * transition : (offset == -1 ? .38 + .34 * transition : .34);
      final direction = RegExp(r'^[^A-Za-z\u0590-\u08ff]*[\u0590-\u08ff]').hasMatch(line.text)
          ? TextDirection.rtl
          : TextDirection.ltr;
      final fontSize = u * (active ? .049 - transition * .008 : .034) * lyricScale * (cinematic ? 1.08 : 1);
      TextPainter textFor(Color color) => TextPainter(
        text: TextSpan(
          text: line.text,
          style: TextStyle(fontSize: fontSize, height: 1.13, fontWeight: FontWeight.w700, color: color),
        ),
        textAlign: TextAlign.center,
        textDirection: direction,
        maxLines: 2,
        ellipsis: '…',
      )..layout(maxWidth: w * .86);
      final dim = textFor(Colors.white.withValues(alpha: active && line.words.isNotEmpty ? .42 : opacity));
      final origin = Offset((w - dim.width) / 2, h * (anchor + (offset + transition) * spacing) - dim.height / 2);
      dim.paint(c, origin);
      if (active && line.words.isNotEmpty) {
        final highlight = textFor(Colors.white.withValues(alpha: opacity));
        var cursor = 0;
        final mask = Path();
        for (final word in line.words) {
          final text = word.text.trim();
          if (text.isEmpty) continue;
          final found = line.text.indexOf(text, cursor);
          if (found < 0) continue;
          cursor = found + text.length;
          final width = math.max(1, (word.end - word.start).inMicroseconds);
          final remaining = ((time - word.start).inMicroseconds / width).clamp(0.0, 1.0);
          final boxes = dim.getBoxesForSelection(TextSelection(baseOffset: found, extentOffset: cursor));
          var pixels = boxes.fold<double>(0, (sum, box) => sum + box.toRect().width) * remaining;
          for (final box in boxes) {
            final rect = box.toRect().shift(origin);
            final filled = math.min(rect.width, pixels);
            if (filled > 0) {
              mask.addRect(
                box.direction == TextDirection.rtl
                    ? Rect.fromLTRB(rect.right - filled, rect.top, rect.right, rect.bottom)
                    : Rect.fromLTWH(rect.left, rect.top, filled, rect.height),
              );
              pixels -= filled;
            }
          }
        }
        c.save();
        c.clipPath(mask);
        highlight.paint(c, origin);
        c.restore();
        highlight.dispose();
      }
      dim.dispose();
    }
    c.restore();
  }

  Future<ByteData> frame(Duration time, bool base) async {
    final recorder = ui.PictureRecorder();
    paint(Canvas(recorder), time, background: base, words: !base);
    final picture = recorder.endRecording();
    try {
      final img = await picture.toImage(size.width.toInt(), size.height.toInt());
      try {
        final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
        return bytes!;
      } finally {
        img.dispose();
      }
    } finally {
      picture.dispose();
    }
  }
}

class VideoExport {
  static const bridge = MethodChannel('resonance/video_export');
  static bool running = false;
  Process? process;
  final audioJob = ExportCancellation();
  bool stopped = false;
  void cancel() {
    stopped = true;
    audioJob.cancel();
    process?.kill();
    if (Platform.isAndroid && running) unawaited(bridge.invokeMethod<void>('cancel'));
  }

  void check() {
    if (stopped) throw const FormatException('Cancelled');
  }

  Future<File> run(
    VideoScene scene,
    String master,
    Duration start,
    Duration end,
    ValueChanged<double> progress, {
    File? destination,
  }) async {
    if (running) throw StateError('Another export is running.');
    running = true;
    Directory? dir;
    File? output;
    try {
      final length = end - start;
      final seconds = length.inMicroseconds / 1e6;
      final total = (seconds * scene.fps).ceil();
      if (total <= 0) throw const FormatException('Choose a longer interval.');
      output = destination ?? await prepareTrackShareFile(scene.track.title, '.mp4');
      final work = dir = await output.parent.createTemp('frames-');
      String path(String s) => p.join(work.path, s);
      Duration atFrame(int index) => start + Duration(microseconds: (index * 1e6 / scene.fps).round());
      final base = await scene.frame(start, true);
      await File(path('base.png')).writeAsBytes(base.buffer.asUint8List());
      final audio = [
        '-ss',
        (start.inMicroseconds / 1e6).toString(),
        '-i',
        master,
        '-t',
        seconds.toString(),
        '-map',
        '0:a:0',
        '-vn',
        '-ar',
        '48000',
        '-ac',
        '2',
        '-c:a',
        'aac',
        '-b:a',
        '192k',
        '-map_metadata',
        '-1',
      ];
      if (Platform.isAndroid) {
        await runLocalFfmpeg(['-v', 'error', '-y', ...audio, path('sound.m4a')], cancellation: audioJob);
        check();
        bridge.setMethodCallHandler((call) async {
          if (call.method == 'progress') progress(.5 + .48 * (call.arguments as double));
        });
        try {
          var encodingDone = false;
          final encoded = bridge
              .invokeMethod<void>('encode', {
                'folder': work.path,
                'out': output.path,
                'width': scene.size.width.toInt(),
                'height': scene.size.height.toInt(),
                'keys': List.generate(total, (index) => index),
                'frames': total,
                'fps': scene.fps,
                'bitrate': scene.bitrate,
              })
              .whenComplete(() => encodingDone = true);
          await Future.wait<void>([
            encoded,
            () async {
              try {
                for (int index = 0; index < total; index++) {
                  check();
                  while (index >= 5 && await File(path('frame-${index - 5}.png')).exists()) {
                    if (encodingDone) return;
                    check();
                    await Future<void>.delayed(const Duration(milliseconds: 12));
                  }
                  if (encodingDone) return;
                  final frame = await scene.frame(atFrame(index), false);
                  final pending = await File(path('frame.tmp')).writeAsBytes(frame.buffer.asUint8List());
                  await pending.rename(path('frame-$index.png'));
                }
              } catch (_) {
                await bridge.invokeMethod<void>('cancel');
                rethrow;
              }
            }(),
          ]);
        } finally {
          bridge.setMethodCallHandler(null);
        }
      } else {
        final args = [
          '-hide_banner',
          '-loglevel',
          'error',
          '-nostdin',
          '-y',
          '-ss',
          (start.inMicroseconds / 1e6).toString(),
          '-i',
          master,
          '-loop',
          '1',
          '-framerate',
          '${scene.fps}',
          '-i',
          path('base.png'),
          '-framerate',
          '${scene.fps}',
          '-f',
          'image2pipe',
          '-c:v',
          'png',
          '-i',
          'pipe:0',
          '-filter_complex',
          '[1:v][2:v]overlay=eof_action=repeat,format=yuv420p[v]',
          '-map',
          '[v]',
          '-map',
          '0:a:0',
          '-map_metadata',
          '-1',
          '-t',
          seconds.toString(),
          '-c:v',
          'libx264',
          '-preset',
          'veryfast',
          '-b:v',
          '${scene.bitrate}',
          '-threads',
          '4',
          '-c:a',
          'aac',
          '-b:a',
          '192k',
          '-ar',
          '48000',
          '-ac',
          '2',
          '-movflags',
          '+faststart',
          '-progress',
          'pipe:1',
          output.path,
        ];
        final proc = process = await Process.start(await localFfmpegBinary(), args);
        final errors = proc.stderr.transform(const SystemEncoding().decoder).join();
        final status = proc.stdout.transform(const SystemEncoding().decoder).listen((text) {
          final frame = int.tryParse(RegExp(r'frame=(\d+)').firstMatch(text)?.group(1) ?? '');
          if (frame != null) progress(.5 + .48 * (frame / total).clamp(0, 1));
        });
        try {
          await proc.stdin.addStream(() async* {
            for (int index = 0; index < total; index++) {
              check();
              final data = await scene.frame(atFrame(index), false);
              yield data.buffer.asUint8List();
            }
          }());
          await proc.stdin.close();
          if (await proc.exitCode != 0) throw StateError(await errors);
        } finally {
          proc.kill();
          await status.cancel();
        }
      }
      check();
      await runLocalFfmpeg(['-v', 'error', '-i', output.path, '-map', '0:a', '-t', '0.05', '-f', 'null', '-']);
      if (Platform.isWindows) {
        await runLocalFfmpeg(['-v', 'error', '-i', output.path, '-map', '0:v:0', '-frames:v', '1', '-f', 'null', '-']);
      }
      final measured = await probeLocalAudioDuration(output.path);
      if (measured == null || (measured - length).abs() > const Duration(milliseconds: 500)) {
        throw StateError('Incomplete video');
      }
      check();
      await scene.track.verify();
      progress(1);
      return output;
    } catch (_) {
      if (output != null && await output.exists()) await output.delete();
      rethrow;
    } finally {
      running = false;
      if (dir != null && await dir.exists()) await dir.delete(recursive: true);
    }
  }
}
