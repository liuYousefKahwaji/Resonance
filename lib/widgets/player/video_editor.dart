import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/audio/audio_envelope_analyzer.dart';
import '../../core/audio/local_audio_tools.dart';
import '../../l10n/app_strings.dart';

import '../../services/share_track.dart';
import '../../services/share_video.dart';
import '../../services/reso_package.dart';
import 'trim_waveform.dart';

class VideoEditor extends StatefulWidget {
  final ShareTrack track;
  final bool edits, lyrics, selectLinesOnOpen;
  final Duration? initialStart, initialEnd;
  final String? firstLineText;
  const VideoEditor({
    super.key,
    required this.track,
    required this.edits,
    required this.lyrics,
    this.initialStart,
    this.initialEnd,
    this.selectLinesOnOpen = false,
    this.firstLineText,
  });
  @override
  State<VideoEditor> createState() => _VideoEditorState();
}

class _VideoEditorState extends State<VideoEditor> with WidgetsBindingObserver {
  final analyzer = AudioEnvelopeAnalyzer(cacheNamespace: 'share_preview', sampleRate: 8000, spectrum: true);
  final player = mk.Player();
  late final timeline = EditTimeline(widget.track.duration, widget.edits ? widget.track.snapshot : neutralRecipe);
  late final doc = widget.lyrics ? timeline.map(widget.track.lyrics) : null;
  late SceneStyle style = doc == null ? SceneStyle.artwork : SceneStyle.both;
  late final length = timeline.length.inMilliseconds.toDouble();
  late RangeValues range = _initialRange();
  RangeValues _initialRange() {
    final a = (widget.initialStart?.inMilliseconds.toDouble() ?? 0).clamp(0.0, length);
    final b = (widget.initialEnd?.inMilliseconds.toDouble() ?? length).clamp(a, length);
    return a < b ? RangeValues(a, b) : RangeValues(0, length);
  }

  int ratio = Platform.isWindows ? 1 : 0;
  int quality = 720;
  int fps = 30;
  VideoTemplate template = VideoTemplate.resonance;
  VideoVisualizer visualizer = VideoVisualizer.bars;
  double blur = 32, motion = 1, lyricScale = 1, lyricOffset = 0;
  bool watermark = true;
  Color? customColor;
  Color? artworkColor;
  bool useArtworkColor = false;
  bool loop = true, playing = false;
  late double previewVolume = widget.track.handler.volumeNotifier.value.clamp(0.0, 1.0).toDouble();
  double unmutedPreviewVolume = .5;

  void setPreviewVolume(double value) {
    setState(() => previewVolume = value);
    unawaited(player.setVolume(value * 100));
  }

  Directory? folder;
  String? master, error;
  ui.Image? image;
  List<double> samples = [];
  AudioEnvelope? previewEnvelope;
  Duration position = Duration.zero;
  VideoExport? job;
  double progress = 0;
  StreamSubscription<Duration>? subscription;
  StreamSubscription<bool>? completed;
  final preparation = ExportCancellation();
  bool disposed = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restoreStyle());
    prepare();
    if (widget.selectLinesOnOpen && doc?.lines.any((line) => line.start != null) == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(lines());
      });
    }
  }

  Future<void> _restoreStyle() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      template =
          VideoTemplate.values[(prefs.getInt('video_template_v1') ?? 0).clamp(0, VideoTemplate.values.length - 1)];
      visualizer = VideoVisualizer
          .values[(prefs.getInt('video_visualizer_v1') ?? 0).clamp(0, VideoVisualizer.values.length - 1)];
      watermark = prefs.getBool('video_watermark_v1') ?? true;
      if (widget.initialStart == null) ratio = (prefs.getInt('video_ratio_v1') ?? ratio).clamp(0, 2);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && playing) pause();
  }

  Future<void> prepare() async {
    final t = widget.track;
    try {
      if (t.art != null) {
        final codec = await ui.instantiateImageCodec(t.art!);
        image = (await codec.getNextFrame()).image;
        codec.dispose();
        if (disposed) {
          image?.dispose();
          return;
        }
        setState(() {});
        final rgba = await image!.toByteData();
        if (rgba != null && mounted) {
          int r = 0, g = 0, b = 0, count = 0;
          for (var i = 0; i + 3 < rgba.lengthInBytes; i += 148) {
            if (rgba.getUint8(i + 3) < 140) continue;
            r += rgba.getUint8(i);
            g += rgba.getUint8(i + 1);
            b += rgba.getUint8(i + 2);
            count++;
          }
          if (count > 0 && mounted) {
            setState(() => artworkColor = Color.fromARGB(255, r ~/ count, g ~/ count, b ~/ count));
          }
        }
      }
      final dir = folder = await (await getTemporaryDirectory()).createTemp('clip-');
      final file = File(p.join(dir.path, 'master.flac'));
      await t.verify();
      if (disposed) return;
      await t.handler.renderShare(t.path, file, timeline.recipe, cancellation: preparation);
      if (disposed) return;
      await player.setVolume(previewVolume * 100);
      await player.open(mk.Media(file.uri.toString()), play: false);
      if (disposed) return;
      completed = player.stream.completed.listen((finished) async {
        if (!finished || !mounted || !playing) return;
        if (!loop) {
          pause();
          return;
        }
        await player.seek(start);
        if (mounted && playing) await player.play();
      });
      subscription = player.stream.position.listen((pos) {
        if (!mounted || !playing) return;
        if (pos >= end) {
          if (loop) {
            player.seek(start);
          } else {
            pause();
          }
        } else {
          setState(() => position = pos);
        }
      });
      setState(() => master = file.path);
      final data = await analyzer.analyze(file.path);
      if (mounted) {
        setState(() {
          previewEnvelope = data;
          samples = data?.samples ?? [];
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = 'Could not prepare audio.');
    } finally {
      if (disposed) await cleanup();
    }
  }

  Future<void> cleanup() async {
    try {
      if (folder != null && await folder!.exists()) await folder!.delete(recursive: true);
    } catch (_) {}
  }

  void pause() {
    player.pause();
    if (mounted) setState(() => playing = false);
  }

  @override
  void dispose() {
    disposed = true;
    preparation.cancel();
    WidgetsBinding.instance.removeObserver(this);
    subscription?.cancel();
    completed?.cancel();
    analyzer.cancel();
    if (job == null) image?.dispose();
    unawaited(player.dispose().then((_) => cleanup()));
    super.dispose();
  }

  Duration get start => Duration(milliseconds: range.start.round());
  Duration get end => Duration(milliseconds: range.end.round());
  String stamp(double ms) =>
      '${Duration(milliseconds: ms.round()).toString().split('.').first.replaceFirst(RegExp(r'^0:'), '')}.${(ms ~/ 100) % 10}';
  void change(RangeValues v) {
    if (playing) pause();
    setState(() {
      range = v;
      position = start;
    });
  }

  Future<void> toggle() async {
    if (playing) {
      pause();
      return;
    }
    if (widget.track.handler.playbackVisualNotifier.value.playing) await widget.track.handler.pause();
    if (!mounted) return;
    await player.seek(position < start || position >= end ? start : position);
    if (!mounted) return;
    setState(() => playing = true);
    await player.play();
  }

  void seek(Duration d) {
    setState(
      () => position = d < start
          ? start
          : d > end
          ? end
          : d,
    );
    if (playing) player.seek(position);
  }

  Future<void> lines() async {
    final all = doc!.lines.where((e) => e.start != null).toList();
    final suggested = all.indexWhere((line) => line.text == widget.firstLineText);
    int? first = suggested < 0 ? null : suggested;
    final result = await showDialog<RangeValues>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: Text(ctx.tr(first == null ? 'Choose first line' : 'Choose last line')),
          content: SizedBox(
            width: 480,
            height: 420,
            child: ListView.builder(
              itemCount: all.length,
              itemBuilder: (_, i) => ListTile(
                selected: first == i,
                title: Text(all[i].text),
                subtitle: Text(stamp(all[i].start!.inMilliseconds.toDouble())),
                onTap: () {
                  if (first == null) {
                    refresh(() => first = i);
                    return;
                  }
                  final a = math.min(first!, i), b = math.max(first!, i);
                  final from = all[a].start!.inMilliseconds.toDouble();
                  final to = (all[b].end ?? (b + 1 < all.length ? all[b + 1].start! : timeline.length)).inMilliseconds
                      .toDouble();
                  if (from < to && from < length) Navigator.pop(ctx, RangeValues(from, math.min(to, length)));
                },
              ),
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('Cancel')))],
        ),
      ),
    );
    if (mounted && result != null) change(result);
  }

  VideoScene scene() {
    final long = (quality * 16 / 18).round() * 2.0, short = quality.toDouble();
    return VideoScene(
      widget.track,
      image,
      style,
      doc,
      customColor ?? (useArtworkColor ? artworkColor : null) ?? Theme.of(context).colorScheme.primary,
      [Size(short, long), Size.square(short), Size(long, short)][ratio],
      envelope: previewEnvelope,
      template: template,
      visualizer: visualizer,
      watermark: watermark,
      fps: fps,
      blur: blur,
      motion: motion,
      lyricScale: lyricScale,
      lyricOffset: lyricOffset,
    );
  }

  Future<void> export() async {
    if (playing) pause();
    final worker = VideoExport();
    setState(() {
      job = worker;
      progress = 0;
      error = null;
    });
    try {
      final result = await worker.run(scene(), master!, start, end, (x) {
        if (mounted) setState(() => progress = x);
      });
      final prefs = await SharedPreferences.getInstance();
      await Future.wait([
        prefs.setInt('video_template_v1', template.index),
        prefs.setInt('video_visualizer_v1', visualizer.index),
        prefs.setBool('video_watermark_v1', watermark),
        prefs.setInt('video_ratio_v1', ratio),
      ]);
      if (mounted) {
        setState(() => job = null);
        await WidgetsBinding.instance.endOfFrame;
        if (mounted) Navigator.pop(context, result);
      }
    } catch (e) {
      debugPrint('Video export: $e');
      if (mounted) {
        setState(() {
          job = null;
          if (!worker.stopped) error = 'Could not encode video. Try a smaller size.';
        });
      }
    }
  }

  Widget preview() {
    final s = scene();
    return Column(
      children: [
        Expanded(
          child: Center(
            child: AspectRatio(
              aspectRatio: s.size.aspectRatio,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: CustomPaint(painter: _Preview(s, position)),
              ),
            ),
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              onPressed: master == null ? null : toggle,
              icon: Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_fill),
              iconSize: 32,
            ),
            Text('${stamp(position.inMilliseconds.toDouble())} / ${stamp(range.end)}'),
            IconButton(
              onPressed: () => setState(() => loop = !loop),
              isSelected: loop,
              icon: const Icon(Icons.repeat),
              tooltip: context.tr('Loop preview'),
            ),
          ],
        ),
      ],
    );
  }

  Widget options() {
    final theme = Theme.of(context);
    Widget heading(String key) => Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 8),
      child: Text(context.tr(key), style: theme.textTheme.titleMedium),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        if (master == null && error == null) ...[
          Text(context.tr('Preparing preview…')),
          const LinearProgressIndicator(),
        ],
        if (error != null) Text(context.tr(error!), style: TextStyle(color: theme.colorScheme.error)),
        heading('Preview volume'),
        Row(
          children: [
            IconButton(
              tooltip: context.tr(previewVolume == 0 ? 'Unmute' : 'Mute'),
              icon: Icon(previewVolume == 0 ? Icons.volume_off : Icons.volume_up),
              onPressed: () {
                if (previewVolume == 0) {
                  setPreviewVolume(unmutedPreviewVolume);
                } else {
                  unmutedPreviewVolume = previewVolume;
                  setPreviewVolume(0);
                }
              },
            ),
            Expanded(
              child: Slider(
                value: previewVolume,
                onChanged: setPreviewVolume,
                semanticFormatterCallback: (value) => '${(value * 100).round()}%',
              ),
            ),
            Text('${(previewVolume * 100).round()}%'),
          ],
        ),
        heading('Composition'),
        Wrap(
          spacing: 6,
          runSpacing: 5,
          children: [
            for (final option in VideoTemplate.values)
              ChoiceChip(
                label: Text(context.tr(['Resonance', 'Cinematic', 'Minimal', 'Visualizer'][option.index])),
                selected: template == option,
                onSelected: (_) => setState(() {
                  template = option;
                  visualizer = switch (template) {
                    VideoTemplate.minimal => VideoVisualizer.line,
                    VideoTemplate.visualizer => VideoVisualizer.radial,
                    _ => VideoVisualizer.bars,
                  };
                }),
              ),
          ],
        ),
        if (widget.lyrics && doc == null) Text(context.tr('No lyrics in this selection.')),
        Wrap(
          spacing: 6,
          children: [
            for (final item in SceneStyle.values)
              ChoiceChip(
                showCheckmark: false,
                label: Text(context.tr(['Artwork', 'Lyrics', 'Both'][item.index])),
                selected: item == style,
                onSelected: item != SceneStyle.artwork && doc == null ? null : (_) => setState(() => style = item),
              ),
          ],
        ),
        Wrap(
          spacing: 6,
          children: [
            for (int i = 0; i < 3; i++)
              ChoiceChip(
                showCheckmark: false,
                label: Text(['9:16', '1:1', '16:9'][i]),
                selected: ratio == i,
                onSelected: (_) => setState(() => ratio = i),
              ),
          ],
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(context.tr('Appearance')),
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.tr('Visualizer')),
              trailing: DropdownButton<VideoVisualizer>(
                value: visualizer,
                onChanged: (value) {
                  if (value != null) setState(() => visualizer = value);
                },
                items: [
                  for (final item in VideoVisualizer.values)
                    DropdownMenuItem(
                      value: item,
                      child: Text(context.tr(['Bars', 'Line', 'Radial', 'Off'][item.index])),
                    ),
                ],
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.tr('Resonance watermark')),
              value: watermark,
              onChanged: (value) => setState(() => watermark = value),
            ),
            Wrap(
              spacing: 5,
              children: [
                ChoiceChip(
                  label: Text(context.tr('Theme')),
                  selected: !useArtworkColor && customColor == null,
                  onSelected: (_) => setState(() {
                    useArtworkColor = false;
                    customColor = null;
                  }),
                ),
                ChoiceChip(
                  label: Text(context.tr('Artwork colors')),
                  selected: useArtworkColor && customColor == null,
                  onSelected: artworkColor == null
                      ? null
                      : (_) => setState(() {
                          useArtworkColor = true;
                          customColor = null;
                        }),
                ),
                for (final color in [Colors.teal, Colors.deepPurple, Colors.pinkAccent, Colors.amber, Colors.blue])
                  ChoiceChip(
                    label: Icon(Icons.circle, color: color, size: 16),
                    selected: customColor == color,
                    onSelected: (_) => setState(() => customColor = color),
                  ),
              ],
            ),
            _styleSlider('Background blur', blur, 0, 64, (value) => blur = value),
            _styleSlider('Background motion', motion, 0, 1.5, (value) => motion = value),
            if (style != SceneStyle.artwork) ...[
              _styleSlider('Lyric size', lyricScale, .7, 1.3, (value) => lyricScale = value),
              _styleSlider('Lyric position', lyricOffset, -.05, .05, (value) => lyricOffset = value),
            ],
          ],
        ),
        heading('Interval'),
        SizedBox(
          height: 86,
          child: TrimWaveform(
            duration: timeline.length,
            values: range,
            samples: samples,
            position: position,
            onChanged: change,
            onSeek: seek,
            startLabel: context.tr('Start'),
            endLabel: context.tr('End'),
          ),
        ),
        for (final left in [true, false])
          Row(
            children: [
              Expanded(child: Text(context.tr(left ? 'Start' : 'End'))),
              IconButton(onPressed: () => nudge(left, -100), icon: const Icon(Icons.remove)),
              TextButton(onPressed: () => enterTime(left), child: Text(stamp(left ? range.start : range.end))),
              IconButton(onPressed: () => nudge(left, 100), icon: const Icon(Icons.add)),
            ],
          ),
        Wrap(
          spacing: 6,
          children: [
            ActionChip(label: Text(context.tr('Full song')), onPressed: () => change(RangeValues(0, length))),
            for (final seconds in [15, 30, 60])
              if (length > seconds * 1000)
                ActionChip(
                  label: Text('$seconds s'),
                  onPressed: () {
                    final a = math.min(range.start, length - seconds * 1000);
                    change(RangeValues(a, a + seconds * 1000));
                  },
                ),
            if (doc?.lines.any((e) => e.start != null) == true)
              ActionChip(label: Text(context.tr('Select lines')), onPressed: lines),
          ],
        ),
        heading('Output'),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final n in [Platform.isAndroid ? 576 : 540, 720, if (Platform.isWindows) 1080])
              ChoiceChip(
                label: Text(
                  '$n'
                  'p',
                ),
                selected: quality == n,
                onSelected: (_) => setState(() => quality = n),
              ),
            for (final rate in [24, 30])
              ChoiceChip(
                label: Text('$rate fps'),
                selected: fps == rate,
                onSelected: (_) => setState(() => fps = rate),
              ),
            Text(
              '${stamp(range.end - range.start)} · ~${((range.end - range.start) * (scene().bitrate + 192000) / 8000000000 * 1.01).toStringAsFixed(1)} MB',
            ),
          ],
        ),
      ],
    );
  }

  Widget _styleSlider(String label, double value, double min, double max, ValueChanged<double> change) => Row(
    children: [
      SizedBox(width: 126, child: Text(context.tr(label))),
      Expanded(
        child: Slider(value: value, min: min, max: max, onChanged: (next) => setState(() => change(next))),
      ),
    ],
  );

  Future<void> enterTime(bool left) async {
    final old = left ? range.start : range.end;
    final value = await showDialog<double>(
      context: context,
      builder: (ctx) {
        final form = GlobalKey<FormState>();
        double? time;
        void submit() {
          if (form.currentState!.validate()) Navigator.pop(ctx, time);
        }

        return AlertDialog(
          title: Text(ctx.tr(left ? 'Start' : 'End')),
          content: Form(
            key: form,
            child: TextFormField(
              initialValue: (old / 1000).toStringAsFixed(2),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              autofocus: true,
              decoration: const InputDecoration(suffixText: 's'),
              onFieldSubmitted: (_) => submit(),
              validator: (s) {
                final value = double.tryParse((s ?? '').replaceAll(',', '.'));
                if (value == null ||
                    !value.isFinite ||
                    value < 0 ||
                    value * 1000 > length ||
                    (left ? value * 1000 >= range.end : value * 1000 <= range.start)) {
                  return ctx.tr('Invalid time');
                }
                time = value * 1000;
                return null;
              },
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('Cancel'))),
            FilledButton(onPressed: submit, child: Text(ctx.tr('Apply'))),
          ],
        );
      },
    );
    if (value != null && mounted) nudge(left, value - old);
  }

  void nudge(bool left, double delta) {
    final gap = math.min(length, 100.0);
    change(
      left
          ? RangeValues((range.start + delta).clamp(0, range.end - gap), range.end)
          : RangeValues(range.start, (range.end + delta).clamp(range.start + gap, length)),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: job == null,
    child: Scaffold(
      appBar: AppBar(
        title: Text(context.tr('Video')),
        actions: [
          if (job == null) TextButton(onPressed: master == null ? null : export, child: Text(context.tr('Export'))),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (_, box) {
            final wide = box.maxWidth > 740 || box.maxWidth > box.maxHeight * 1.35;
            final controls = job == null
                ? options()
                : Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(context.tr(progress < .5 ? 'Rendering lyrics…' : 'Encoding video…')),
                          const SizedBox(height: 14),
                          LinearProgressIndicator(value: progress),
                          TextButton(onPressed: job!.cancel, child: Text(context.tr('Cancel'))),
                        ],
                      ),
                    ),
                  );
            return wide
                ? Row(
                    children: [
                      Expanded(child: preview()),
                      SizedBox(width: math.min(450, box.maxWidth * .49), child: controls),
                    ],
                  )
                : Column(
                    children: [
                      SizedBox(height: box.maxHeight * .44, child: preview()),
                      Expanded(child: controls),
                    ],
                  );
          },
        ),
      ),
    ),
  );
}

class _Preview extends CustomPainter {
  final VideoScene scene;
  final Duration time;
  _Preview(this.scene, this.time);
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / scene.size.width);
    scene.paint(canvas, time);
  }

  @override
  bool shouldRepaint(_Preview old) => true;
}
