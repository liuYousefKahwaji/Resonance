import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../core/audio/audio_service.dart';
import '../../l10n/app_strings.dart';
import '../../models/lyrics.dart';
import '../../services/lyrics_parser.dart';
import '../../services/portable_file_export.dart';
import '../../services/track_file_sharing.dart';

class StudioLyricsEditor extends StatefulWidget {
  const StudioLyricsEditor({
    super.key,
    required this.initial,
    required this.duration,
    required this.title,
    required this.search,
    required this.position,
    required this.play,
    required this.pause,
    required this.preview,
  });
  final LyricsDocument? initial;
  final Duration duration;
  final String title;
  final Future<LyricsDocument?> Function() search;
  final Duration Function() position;
  final Future<void> Function(Duration position, double rate) play;
  final Future<void> Function() pause;
  final ValueNotifier<PlaybackRangePreviewState?> preview;

  @override
  State<StudioLyricsEditor> createState() => _StudioLyricsEditorState();
}

class _StudioLyricsEditorState extends State<StudioLyricsEditor> {
  late List<LyricLine> _lines = widget.initial?.lines.toList() ?? [];
  final _undo = <List<LyricLine>>[];
  int _line = 0, _word = 0;
  bool _armed = false, _words = false, _busy = false, _review = false;
  double _rate = 1;
  final _clock = Stopwatch()..start();
  int _received = 0;
  Duration _receivedPosition = Duration.zero;
  Duration get _position {
    final state = widget.preview.value;
    if (state == null || !state.playing || state.loading) return widget.position();
    final extra = ((_clock.elapsedMicroseconds - _received) * _rate).round().clamp(0, 180000);
    final estimate = _receivedPosition + Duration(microseconds: extra);
    return estimate > widget.duration ? widget.duration : estimate;
  }

  @override
  void initState() {
    super.initState();
    widget.preview.addListener(_updateClock);
    _updateClock();
  }

  void _updateClock() {
    _received = _clock.elapsedMicroseconds;
    _receivedPosition = widget.preview.value?.position ?? Duration.zero;
  }

  @override
  void dispose() {
    widget.preview.removeListener(_updateClock);
    unawaited(widget.pause());
    super.dispose();
  }

  String _time(Duration? value) {
    if (value == null) return '—';
    final ms = value.inMilliseconds;
    return '${(ms ~/ 60000).toString().padLeft(2, '0')}:${(ms ~/ 1000 % 60).toString().padLeft(2, '0')}.${(ms % 1000).toString().padLeft(3, '0')}';
  }

  void _change(List<LyricLine> next) {
    _undo.add(_lines);
    if (_undo.length > 100) _undo.removeAt(0);
    setState(() => _lines = next);
  }

  void _undoMark() {
    if (_undo.isEmpty) return;
    setState(() {
      _lines = _undo.removeLast();
      _line = _line.clamp(0, _lines.isEmpty ? 0 : _lines.length - 1);
      if (_words) {
        _word = _lines.isEmpty ? 0 : _lines[_line].words.length;
      } else if (_armed && _line > 0) {
        _line--;
      }
    });
  }

  Future<void> _text({int? index}) async {
    final controller = TextEditingController(
      text: index == null ? _lines.map((line) => line.text).join('\n') : _lines[index].text,
    );
    final updated = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr(index == null ? 'Paste or edit lyrics' : 'Edit line')),
        content: SizedBox(
          width: 480,
          child: TextField(
            controller: controller,
            autofocus: true,
            minLines: index == null ? 5 : 1,
            maxLines: index == null ? 10 : 4,
            maxLength: index == null ? 100000 : 2500,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: Text(context.tr('Apply'))),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
    if (!mounted || updated == null) return;
    final replacement = updated
        .split('\n')
        .map((line) => line.trimRight())
        .where((line) => line.trim().isNotEmpty)
        .map((line) => LyricLine(text: line))
        .toList();
    if (index == null) {
      _change([
        for (final (i, line) in replacement.indexed)
          if (i < _lines.length && _lines[i].text == line.text) _lines[i] else line,
      ]);
      setState(() => _line = 0);
    } else {
      final old = _lines[index];
      final next = _lines.toList();
      if (replacement.length == 1) {
        final value = replacement.single.text;
        final matches = RegExp(r'\S+').allMatches(value).map((m) => m.group(0)).toList();
        final sameTokens =
            matches.length == old.words.length && old.words.indexed.every((item) => matches[item.$1] == item.$2.text);
        next[index] = LyricLine(text: value, start: old.start, end: old.end, words: sameTokens ? old.words : const []);
      } else {
        next.replaceRange(index, index + 1, replacement);
      }
      _change(next);
      setState(() => _line = _line.clamp(0, next.isEmpty ? 0 : next.length - 1));
    }
  }

  Future<void> _import(bool search) async {
    if (_armed || _busy) return;
    setState(() => _busy = true);
    try {
      LyricsDocument? imported;
      if (search) {
        imported = await widget.search();
      } else {
        final picked = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['txt', 'lrc', 'ttml']);
        final path = picked?.files.single.path;
        if (path == null) return;
        final file = File(path);
        if (await file.length() > 2 * 1024 * 1024) throw const FormatException('The lyric file is too large.');
        final text = await file.readAsString();
        imported = switch (p.extension(path).toLowerCase()) {
          '.lrc' => LyricsParser.parseLrc(text, source: 'Imported LRC'),
          '.ttml' => LyricsParser.parseTtml(text, source: 'Imported TTML'),
          _ => LyricsParser.parsePlain(text, source: 'Imported text'),
        };
      }
      if (!mounted) return;
      final value = imported;
      if (value == null || value.isEmpty) throw const FormatException('No lyrics found.');
      final accept = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.tr('Use these lyrics?')),
          content: Text(value.lines.take(6).map((line) => line.text).join('\n')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.tr('Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(context.tr('Replace'))),
          ],
        ),
      );
      if (accept == true && mounted) {
        _change(value.lines.toList());
        setState(() => _line = 0);
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _start({bool words = false, bool review = false}) async {
    if (_lines.isEmpty || _busy) return;
    if (words && _lines[_line].start == null) return;
    setState(() {
      _busy = true;
      _armed = !review;
      _words = words;
      _word = 0;
      _review = review;
    });
    final start = _lines[_line].start ?? (_line == 0 ? Duration.zero : _lines[_line - 1].start ?? Duration.zero);
    try {
      await widget.play(start > const Duration(seconds: 2) ? start - const Duration(seconds: 2) : Duration.zero, _rate);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _stop() {
    unawaited(widget.pause());
    if (mounted) setState(() => _armed = _review = false);
  }

  void _mark({bool finish = false}) {
    if (!_armed ||
        _busy ||
        widget.preview.value?.playing != true ||
        widget.preview.value?.loading == true ||
        _lines.isEmpty) {
      return;
    }
    final at = _position;
    final next = _lines.toList();
    final current = _lines[_line];
    if (_words) {
      final tokens = RegExp(r'\S+').allMatches(current.text).map((m) => m.group(0)!).toList();
      final lineStart = current.start!;
      final lineEnd = _lineEnd(_line);
      if (at < lineStart || at > lineEnd || tokens.isEmpty) return;
      final kept = current.words.take(_word).toList();
      if (kept.isNotEmpty) {
        final previous = kept.removeLast();
        if (at <= previous.start) return;
        kept.add(LyricWord(text: previous.text, start: previous.start, end: at));
      }
      if (!finish && _word < tokens.length && at < lineEnd) {
        kept.add(LyricWord(text: tokens[_word], start: at, end: lineEnd));
      }
      next[_line] = LyricLine(text: current.text, start: lineStart, end: current.end, words: kept);
      _change(next);
      setState(() => _word++);
      if (finish || _word > tokens.length) _stop();
      return;
    }
    if (finish) {
      final index = current.start != null && _line == 0 ? 0 : (_line - 1).clamp(0, next.length - 1);
      final previous = next[index];
      if (previous.start != null && at > previous.start!) {
        next[index] = LyricLine(
          text: previous.text,
          start: previous.start,
          end: at,
          words: previous.words.where((word) => word.end <= at).toList(),
        );
        _change(next);
      }
      _stop();
      return;
    }
    final last = _line > 0 ? _lines[_line - 1].start : null;
    if (at >= widget.duration || (last != null && at <= last)) return;
    if (_line > 0) {
      final previous = next[_line - 1];
      if (previous.start != null && (previous.end == null || previous.end! > at)) {
        next[_line - 1] = LyricLine(
          text: previous.text,
          start: previous.start,
          end: at,
          words: previous.words.where((word) => word.end <= at).toList(),
        );
      }
    }
    final future = next.skip(_line + 1).where((line) => line.start != null).firstOrNull?.start;
    if (future != null && at >= future) return;
    next[_line] = LyricLine(text: current.text, start: at, end: future);
    _change(next);
    if (_line == next.length - 1) {
      _stop();
    } else {
      setState(() => _line++);
    }
  }

  Duration _lineEnd(int index) =>
      _lines[index].end ??
      _lines.skip(index + 1).where((line) => line.start != null).firstOrNull?.start ??
      widget.duration;

  void _nudge(Duration delta, {bool all = false}) {
    final next = _lines.toList();
    for (final index in all ? Iterable<int>.generate(next.length) : [_line]) {
      final line = next[index];
      final start = line.start;
      if (start == null) continue;
      final shifted = start + delta;
      final end = line.end == null ? null : line.end! + delta;
      if (shifted < Duration.zero || shifted >= widget.duration || (end != null && end > widget.duration)) return;
      next[index] = LyricLine(
        text: line.text,
        start: shifted,
        end: end,
        words: [
          for (final word in line.words) LyricWord(text: word.text, start: word.start + delta, end: word.end + delta),
        ],
      );
    }
    if (!_validOrder(next)) return;
    _change(next);
  }

  bool _validOrder(List<LyricLine> lines) {
    Duration? last;
    for (final line in lines) {
      final start = line.start;
      if (start == null) continue;
      if (last != null && start <= last || start < Duration.zero || start >= widget.duration) return false;
      last = start;
    }
    return true;
  }

  LyricsDocument get _document => LyricsDocument(
    lines: _lines.toList(),
    timingQuality: _lines.any((line) => line.words.isNotEmpty)
        ? LyricTimingQuality.word
        : _lines.any((line) => line.start != null)
        ? LyricTimingQuality.line
        : LyricTimingQuality.plain,
    source: 'Resonance Studio',
  );

  Future<void> _lrc() async {
    final timed = _lines.where((line) => line.start != null);
    if (timed.isEmpty) return;
    final file = await prepareTrackShareFile(widget.title, '.lrc');
    await file.writeAsString(timed.map((line) => '[${_time(line.start)}]${line.text}').join('\n'));
    await savePortableFile(file.path, name: p.basename(file.path), mime: 'text/plain');
  }

  void _editLineAction(int index, String action) {
    if (action == 'edit') {
      unawaited(_text(index: index));
      return;
    }
    final next = _lines.toList();
    final entry = next[index];
    switch (action) {
      case 'duplicate':
        next.insert(index + 1, LyricLine(text: entry.text));
      case 'delete':
        next.removeAt(index);
      case 'join':
        next.replaceRange(index, index + 2, [
          LyricLine(text: '${entry.text} ${next[index + 1].text}', start: entry.start, end: next[index + 1].end),
        ]);
      case 'up':
        final before = next[index - 1];
        next[index - 1] = LyricLine(text: entry.text, start: before.start, end: before.end);
        next[index] = LyricLine(text: before.text, start: entry.start, end: entry.end);
    }
    _change(next);
    setState(() => _line = _line.clamp(0, next.isEmpty ? 0 : next.length - 1));
  }

  Widget _karaoke(Duration cursor) {
    final current = _lines.lastIndexWhere((line) => line.start != null && line.start! <= cursor);
    if (current < 0) return const SizedBox.shrink();
    final line = _lines[current];
    final accent = Theme.of(context).colorScheme.primary;
    final spans = <InlineSpan>[];
    var offset = 0;
    for (final word in line.words) {
      final start = line.text.indexOf(word.text, offset);
      if (start < 0) continue;
      spans.add(TextSpan(text: line.text.substring(offset, start)));
      final fraction = ((cursor - word.start).inMicroseconds / (word.end - word.start).inMicroseconds.clamp(1, 1 << 53))
          .clamp(0.0, 1.0);
      spans.add(
        TextSpan(
          text: word.text,
          style: TextStyle(color: Color.lerp(Theme.of(context).colorScheme.onSurface, accent, fraction)),
        ),
      );
      offset = start + word.text.length;
    }
    spans.add(TextSpan(text: line.text.substring(offset)));
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Text.rich(
        TextSpan(children: spans),
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.titleLarge,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final available = _lines.isNotEmpty && !_busy;
    return CallbackShortcuts(
      bindings: _armed
          ? {
              const SingleActivator(LogicalKeyboardKey.space, includeRepeats: false): _mark,
              const SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false): () => _mark(finish: true),
              const SingleActivator(LogicalKeyboardKey.backspace): _undoMark,
              const SingleActivator(LogicalKeyboardKey.escape): _stop,
            }
          : {},
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            title: Text(context.tr('Lyric synchronization')),
            actions: [
              IconButton(
                tooltip: context.tr('Undo'),
                onPressed: _undo.isEmpty ? null : _undoMark,
                icon: const Icon(Icons.undo),
              ),
              TextButton(
                onPressed: _validOrder(_lines) && !_armed ? () => Navigator.pop(context, _document) : null,
                child: Text(context.tr('Done')),
              ),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                if (_busy) const LinearProgressIndicator(minHeight: 2),
                if (!_armed)
                  Wrap(
                    spacing: 6,
                    children: [
                      TextButton.icon(
                        icon: const Icon(Icons.edit_note),
                        onPressed: _busy ? null : _text,
                        label: Text(context.tr('Edit text')),
                      ),
                      TextButton(onPressed: _busy ? null : () => _import(false), child: Text(context.tr('Import'))),
                      TextButton(onPressed: _busy ? null : () => _import(true), child: Text(context.tr('Find lyrics'))),
                      TextButton(onPressed: available ? _lrc : null, child: Text(context.tr('Export LRC'))),
                    ],
                  ),
                ValueListenableBuilder(
                  valueListenable: widget.preview,
                  builder: (context, state, _) => Column(
                    children: [
                      Text(
                        _time(state?.position),
                        textDirection: TextDirection.ltr,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (_review) _karaoke(state?.position ?? Duration.zero),
                    ],
                  ),
                ),
                Expanded(
                  child: _lines.isEmpty
                      ? Center(child: Text(context.tr('Paste, import or find lyrics to begin.')))
                      : ListView.builder(
                          itemCount: _lines.length,
                          itemBuilder: (context, index) {
                            final line = _lines[index];
                            return ListTile(
                              selected: index == _line,
                              onTap: _armed ? null : () => setState(() => _line = index),
                              leading: Text(_time(line.start), textDirection: TextDirection.ltr),
                              title: Text(line.text),
                              subtitle: _words && index == _line && _armed
                                  ? Text(
                                      context.tr('Next word · {0}', [
                                        RegExp(r'\S+').allMatches(line.text).skip(_word).firstOrNull?.group(0) ??
                                            context.tr('End'),
                                      ]),
                                    )
                                  : null,
                              trailing: _armed
                                  ? null
                                  : PopupMenuButton<String>(
                                      onSelected: (action) => _editLineAction(index, action),
                                      itemBuilder: (_) => [
                                        for (final (id, label) in [
                                          ('edit', 'Edit or split line'),
                                          ('duplicate', 'Duplicate line'),
                                          if (index > 0) ('up', 'Move up'),
                                          if (index + 1 < _lines.length) ('join', 'Join next line'),
                                          ('delete', 'Remove'),
                                        ])
                                          PopupMenuItem(value: id, child: Text(context.tr(label))),
                                      ],
                                    ),
                            );
                          },
                        ),
                ),
                if (_armed)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        IconButton(tooltip: context.tr('Stop timing'), onPressed: _stop, icon: const Icon(Icons.stop)),
                        Expanded(
                          child: FilledButton(
                            onPressed: _busy ? null : _mark,
                            child: Text(context.tr(_words ? 'Mark next word' : 'Mark next line')),
                          ),
                        ),
                        TextButton(onPressed: _busy ? null : () => _mark(finish: true), child: Text(context.tr('End'))),
                      ],
                    ),
                  )
                else
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TextButton(
                        onPressed: available ? () => _nudge(const Duration(milliseconds: -50)) : null,
                        child: const Text('−50 ms'),
                      ),
                      TextButton(
                        onPressed: available ? () => _nudge(const Duration(milliseconds: 50)) : null,
                        child: const Text('+50 ms'),
                      ),
                      PopupMenuButton<int>(
                        tooltip: context.tr('Shift all timestamps'),
                        icon: const Icon(Icons.swap_horiz),
                        onSelected: (ms) => _nudge(Duration(milliseconds: ms), all: true),
                        itemBuilder: (_) => [
                          for (final value in [-1000, -250, 250, 1000])
                            PopupMenuItem(value: value, child: Text('$value ms')),
                        ],
                      ),
                      DropdownButton<double>(
                        value: _rate,
                        items: [
                          for (final rate in [.5, .75, 1.0]) DropdownMenuItem(value: rate, child: Text('$rate×')),
                        ],
                        onChanged: (value) {
                          if (value != null) setState(() => _rate = value);
                        },
                      ),
                      FilledButton.tonal(
                        onPressed: available ? () => _start() : null,
                        child: Text(context.tr('Time lines')),
                      ),
                      FilledButton.tonal(
                        onPressed: available && _lines[_line].start != null ? () => _start(words: true) : null,
                        child: Text(context.tr('Time words')),
                      ),
                      TextButton(
                        onPressed: available ? (_review ? _stop : () => _start(review: true)) : null,
                        child: Text(context.tr(_review ? 'Stop' : 'Review')),
                      ),
                    ],
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
