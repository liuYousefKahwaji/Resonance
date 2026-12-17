import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/audio/audio_service.dart';
import '../../core/storage/file_service.dart';
import '../../l10n/app_strings.dart';
import 'studio_screen.dart';

const whatsNewSeenKey = 'resonance_whats_new_5_0_studio';

Future<void> showWhatsNew(BuildContext context) async {
  final handler = context.read<PlayerHandler?>();
  final explore = await Navigator.push<bool>(
    context,
    MaterialPageRoute(fullscreenDialog: true, builder: (_) => const _Tour()),
  );
  if (explore != true || handler == null || !context.mounted) return;
  final files = FileService();
  final active = await files.getActivePlaylistNumber();
  final tracks = <String>{};
  for (final number in {active, ...await files.listPlaylistNumbers()}) {
    for (final path in await files.readPlaylistTracks(number)) {
      if (!path.startsWith('http') && !handler.isLockedMix(path) && await File(path).exists()) tracks.add(path);
    }
  }
  if (!context.mounted) return;
  final choices = tracks.toList();
  final path = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.tr('Choose a track for Studio')),
      content: SizedBox(
        width: 440,
        child: choices.isEmpty
            ? Text(context.tr('Open an audio file, or download a song from Discover to edit it here.'))
            : SizedBox(
                height: 300,
                child: ListView.builder(
                  itemCount: choices.length,
                  itemBuilder: (context, i) => ListTile(
                    leading: const Icon(Icons.music_note),
                    title: Text(p.basenameWithoutExtension(choices[i])),
                    onTap: () => Navigator.pop(context, choices[i]),
                  ),
                ),
              ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr('Cancel'))),
        FilledButton(
          onPressed: () async {
            final file = (await FilePicker.pickFiles(type: FileType.audio))?.files.single.path;
            if (context.mounted && file != null) Navigator.pop(context, file);
          },
          child: Text(context.tr('Open file')),
        ),
      ],
    ),
  );
  if (path != null && context.mounted) await openStudio(context, handler, path, p.basenameWithoutExtension(path));
}

const _slides = [
  ('Resonance 5', 'Edit, shape and share the songs you listen to.'),
  ('Meet Resonance Studio', 'Trim a track, change its sound and compare your edits with the original.'),
  ('Give the chorus its own sound', 'Make a passage louder, slow it down or add Hall to the outro with regions.'),
  ('Time every word', 'Write or import lyrics, then mark each line and word as it plays.'),
  ('Make a music video', 'Pair artwork, synchronized lyrics and an animated visualizer in four video templates.'),
  ('Inside a .reso file', 'Carry audio, artwork, lyrics and editable settings in one file.'),
  ('Take charge of downloads', 'Reorder waiting tracks, pause the queue, retry failures and check storage.'),
  ('More to explore', 'Find the rest of the release in the player, the library and Settings.'),
];

const _features = [
  ('Playback presets', 'Playback Settings → My presets'),
  ('Open audio and RESO files', 'Library → Open file'),
  ('File information', 'Track menu → File information'),
  ('Prepare local transitions', 'Settings → Playback'),
  ('Playlist file conversion', 'Settings → Downloads → Convert current playlist files'),
  ('Cloud playlists and presets', 'Settings → Google Drive / Playback Settings → Manage presets'),
];

class _Tour extends StatefulWidget {
  const _Tour();
  @override
  State<_Tour> createState() => _TourState();
}

class _TourState extends State<_Tour> {
  final _pages = PageController();
  int _index = 0;
  bool _finishing = false;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<void> _finish({bool explore = false}) async {
    if (_finishing) return;
    setState(() => _finishing = true);
    await (await SharedPreferences.getInstance()).setBool(whatsNewSeenKey, true);
    if (mounted) Navigator.pop(context, explore);
  }

  void _go(int index) {
    if (index < 0 || index >= _slides.length) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _pages.jumpToPage(index);
    } else {
      _pages.animateToPage(index, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr("What's New")),
        actions: [TextButton(onPressed: _finishing ? null : _finish, child: Text(context.tr('Skip')))],
      ),
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _go(_index + (rtl ? 1 : -1)),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () => _go(_index + (rtl ? -1 : 1)),
        },
        child: Focus(
          autofocus: true,
          child: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1200),
                child: Column(
                  children: [
                    Expanded(
                      child: PageView.builder(
                        controller: _pages,
                        itemCount: _slides.length,
                        onPageChanged: (i) => setState(() => _index = i),
                        itemBuilder: (context, index) {
                          final (title, detail) = _slides[index];
                          final copy = Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                context.tr(title),
                                style: index == 0 ? theme.textTheme.displayLarge : theme.textTheme.headlineLarge,
                              ),
                              const SizedBox(height: 14),
                              Text(context.tr(detail), style: theme.textTheme.titleMedium),
                              if (index == 7)
                                for (final (name, path) in _features)
                                  ExpansionTile(
                                    tilePadding: EdgeInsets.zero,
                                    title: Text(context.tr(name)),
                                    children: [
                                      Align(alignment: AlignmentDirectional.centerStart, child: Text(context.tr(path))),
                                    ],
                                  ),
                            ],
                          );
                          final demo = _Scene(index: index, active: index == _index);
                          return LayoutBuilder(
                            builder: (context, layout) => Center(
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                                child: layout.maxWidth >= 790
                                    ? Row(
                                        children: [
                                          Expanded(flex: 6, child: demo),
                                          const SizedBox(width: 32),
                                          Expanded(flex: 4, child: copy),
                                        ],
                                      )
                                    : Column(
                                        children: [
                                          demo,
                                          const SizedBox(height: 24),
                                          Align(alignment: AlignmentDirectional.centerStart, child: copy),
                                        ],
                                      ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    Semantics(
                      label: context.tr('Page {0} of {1}', [_index + 1, _slides.length]),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          for (var i = 0; i < _slides.length; i++)
                            Container(
                              margin: const EdgeInsets.all(3),
                              width: i == _index ? 20 : 7,
                              height: 5,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(6),
                                color: i == _index ? theme.colorScheme.primary : theme.colorScheme.outlineVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          if (_index > 0) TextButton(onPressed: () => _go(_index - 1), child: Text(context.tr('Back'))),
                          if (_index < _slides.length - 1)
                            FilledButton(onPressed: () => _go(_index + 1), child: Text(context.tr('Next')))
                          else ...[
                            TextButton(
                              onPressed: _finishing ? null : _finish,
                              child: Text(context.tr('Start listening')),
                            ),
                            FilledButton(
                              onPressed: _finishing ? null : () => _finish(explore: true),
                              child: Text(context.tr('Explore Studio')),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Scene extends StatefulWidget {
  const _Scene({required this.index, required this.active});
  final int index;
  final bool active;
  @override
  State<_Scene> createState() => _SceneState();
}

class _SceneState extends State<_Scene> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _clock = AnimationController(vsync: this, duration: const Duration(seconds: 6));
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  void _update() {
    if (widget.active && _foreground && !MediaQuery.disableAnimationsOf(context)) {
      if (!_clock.isAnimating) _clock.repeat();
    } else {
      _clock.stop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _update();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _update();
  }

  @override
  void didUpdateWidget(_Scene oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    return RepaintBoundary(
      child: AspectRatio(
        aspectRatio: 1.53,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: AnimatedBuilder(
            animation: _clock,
            builder: (context, _) {
              final t = reduced ? .78 : _clock.value;
              final label = switch (widget.index) {
                0 => 'Resonance 5.0.0',
                1 => t < .45 ? 'Original' : 'Edited',
                2 => t < .30 ? 'Entire track' : 'Chorus · Volume +25% · Hall',
                3 => 'Mark next word',
                4 => ['Resonance', 'Cinematic', 'Minimal', 'Visualizer'][(t * 4).floor().clamp(0, 3)],
                5 => '.reso · Audio + artwork + lyrics + edits',
                6 => t < .5 ? 'Move to front' : 'Pause upcoming downloads',
                _ => '',
              };
              return DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [colors.surfaceContainerHigh, colors.surface, colors.primaryContainer],
                  ),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    CustomPaint(painter: _Demo(widget.index, t, colors)),
                    if (widget.index == 3)
                      Align(
                        alignment: const Alignment(0, -.16),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          child: ShaderMask(
                            blendMode: BlendMode.srcIn,
                            shaderCallback: (bounds) {
                              final edge = t.clamp(.001, .999);
                              return LinearGradient(
                                begin: AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
                                end: AlignmentDirectional.centerEnd.resolve(Directionality.of(context)),
                                colors: [colors.tertiary, colors.tertiary, colors.onSurface, colors.onSurface],
                                stops: [0, edge, edge, 1],
                              ).createShader(bounds);
                            },
                            child: Text(
                              context.tr('The city lights are calling'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.headlineSmall,
                            ),
                          ),
                        ),
                      ),
                    if (label.isNotEmpty)
                      Align(
                        alignment: const Alignment(0, .81),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Text(
                            context.tr(label),
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelLarge?.copyWith(color: colors.onSurface),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _Demo extends CustomPainter {
  _Demo(this.scene, this.t, this.c);
  final int scene;
  final double t;
  final ColorScheme c;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 400, size.height / 260);
    void rect(double x, double y, double w, double h, Color color, [double radius = 6]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(radius)),
        Paint()..color = color,
      );
    }

    final pulse = .5 + .5 * math.sin(t * 2 * math.pi);
    switch (scene) {
      case 0 || 1 || 2:
        if (scene != 0) rect(24, 58, 352, 112, c.surface, 12);
        if (scene == 1) rect(75 + 45 * t, 67, 240 - 45 * t, 94, c.primaryContainer);
        if (scene == 2 && t > .3) rect(150, 67, 110, 94, c.tertiaryContainer);
        if (scene == 0) {
          canvas.drawCircle(
            const Offset(200, 115),
            75 + 8 * pulse,
            Paint()
              ..color = c.primary.withValues(alpha: .25)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.5,
          );
        }
        for (var i = 0; i < 76; i++) {
          final x = 40 + 4.2 * i;
          final chorus = scene == 2 && t > .3 && x >= 150 && x <= 258;
          final shape = .18 + .82 * (math.sin(i * .41).abs() * .6 + math.sin(i * .13).abs() * .4);
          final h =
              shape *
              (scene == 0
                  ? 51 + 53 * pulse
                  : chorus
                  ? 84
                  : 61);
          rect(x, 114 - h / 2, 2.7, h, chorus ? c.tertiary : c.primary, 2);
        }
        if (scene != 0) rect(40 + 317 * t, 52, 2, 124, c.onSurface, 1);
      case 3:
        rect(28, 46, 344, 139, c.surface, 12);
        rect(93, 69, 214, 6, c.onSurface.withValues(alpha: .15), 3);
        rect(114, 144, 172, 6, c.onSurface.withValues(alpha: .15), 3);
        for (var i = 0; i < 8; i++) {
          rect(65 + 35.0 * i, 170, 23, 4, i / 8 <= t ? c.primary : c.outlineVariant, 2);
        }
      case 4:
        final mode = (t * 4).floor().clamp(0, 3);
        rect(85, 20, 230, 168, c.surface, 14);
        rect(
          98,
          32,
          204,
          144,
          [c.primaryContainer, c.secondaryContainer, c.surfaceContainerHigh, c.tertiaryContainer][mode],
          9,
        );
        for (var i = 0; i < 23; i++) {
          final h = 11 + 39 * math.sin(i * .59 + t * 22).abs();
          rect(114 + 7.5 * i, 165 - h, 4, h, c.tertiary, 2);
        }
        rect(mode == 1 ? 139 : 116, 55, mode == 2 ? 82 : 122, 11, c.onSurface);
        rect(116, 77, 87, 5, c.onSurface.withValues(alpha: .46));
      case 5:
        for (var i = 0; i < 4; i++) {
          final x = 44 + 86.0 * i + (1 - pulse) * (1.5 - i) * -36;
          rect(
            x,
            65 + i * 8.0 * (1 - pulse),
            62,
            79,
            [c.primaryContainer, c.tertiaryContainer, c.secondaryContainer, c.surfaceContainerHighest][i],
            10,
          );
          for (var j = 0; j < 3; j++) {
            rect(x + 12, 84 + j * 13.0, 38 - j * 5.0, 4, c.onSurface, 2);
          }
        }
        rect(100, 158, 200 * pulse, 4, c.primary, 2);
      case 6:
        for (var i = 0; i < 3; i++) {
          final rank = i == 0
              ? 0.0
              : i == 1
              ? 1 + pulse
              : 2 - pulse;
          final y = 48 + rank * 46;
          rect(52, y, 296, 36, i == 2 ? c.tertiaryContainer : c.surfaceContainerHighest);
          rect(68, y + 12, 11, 11, i == 0 ? c.primary : c.tertiary, 3);
          rect(96, y + 13, i == 0 ? 160 : 110, 5, c.outline);
          if (i == 0) rect(96, y + 23, 180 * t, 4, c.primary, 2);
        }
      case 7:
        for (var i = 0; i < 4; i++) {
          final x = 48 + (i % 2) * 157.0;
          final y = 49 + (i ~/ 2) * 85.0;
          rect(x, y, 145, 73, i.isEven ? c.secondaryContainer : c.primaryContainer, 10);
          rect(x + 15, y + 17, 22, 22, c.tertiary, 5);
          rect(x + 48, y + 23, 67, 5, c.onSurface);
          rect(x + 15, y + 52, 66 + 34 * pulse, 4, c.outlineVariant, 3);
        }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Demo old) => scene != old.scene || t != old.t || c != old.c;
}
