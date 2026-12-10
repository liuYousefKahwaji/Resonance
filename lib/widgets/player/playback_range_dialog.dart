import 'package:resonance/widgets/common/resonance_dialog.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:resonance/core/audio/audio_service.dart';
import 'package:resonance/core/audio/multi_cut.dart';
import 'package:resonance/core/audio/playback_range.dart';
import 'package:resonance/l10n/app_strings.dart';
import 'package:resonance/core/audio/audio_envelope_analyzer.dart';
import 'trim_waveform.dart';

String playbackTimestamp(Duration value) {
  final seconds = value.inSeconds;
  final minutes = seconds ~/ 60;
  final fraction = value.inMilliseconds % 1000;
  final base = '${minutes.toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
  return fraction == 0 ? base : '$base.${fraction.toString().padLeft(3, '0')}';
}

Duration? parsePlaybackTimestamp(String value) {
  final parts = value.trim().split(':');
  if (value.length > 32 ||
      parts.isEmpty ||
      parts.length > 3 ||
      !RegExp(r'^\d+(?::\d+){0,2}(?:\.\d{1,3})?$').hasMatch(value.trim())) {
    return null;
  }
  final seconds = double.tryParse(parts.last);
  if (seconds == null || !seconds.isFinite || seconds > 1e9 || (parts.length > 1 && seconds >= 60)) return null;
  final minutes = parts.length > 1 ? int.tryParse(parts[parts.length - 2]) : 0;
  if (minutes == null || minutes > 1000000) return null;
  if (parts.length == 3 && minutes >= 60) return null;
  final hours = parts.length == 3 ? int.tryParse(parts.first) : 0;
  if (hours == null || hours > 1000000) return null;
  return Duration(milliseconds: ((hours * 3600 + minutes * 60 + seconds) * 1000).round());
}

Future<void> showPlaybackRangeDialog(
  BuildContext context,
  PlayerHandler handler,
  String path,
  String title, {
  Future<AudioEnvelope?> Function(String)? waveformLoader,
}) async {
  await showResonanceDialog<void>(
    barrierDismissible: false,
    context: context,
    builder: (_) => PlaybackRangeDialog(handler: handler, path: path, title: title, waveformLoader: waveformLoader),
  );
}

class PlaybackRangeDialog extends StatefulWidget {
  const PlaybackRangeDialog({
    super.key,
    required this.handler,
    required this.path,
    required this.title,
    this.waveformLoader,
  });
  final PlayerHandler handler;
  final String path;
  final String title;
  final Future<AudioEnvelope?> Function(String)? waveformLoader;
  @override
  State<PlaybackRangeDialog> createState() => _PlaybackRangeDialogState();
}

class _PlaybackRangeDialogState extends State<PlaybackRangeDialog> {
  final _start = TextEditingController();
  final _end = TextEditingController();
  // Keep voice and instrument energy, not only the bass used by pulse effects.
  final _analyzer = AudioEnvelopeAnalyzer(cacheNamespace: 'resonance_trim_waveforms_8k', sampleRate: 8000);
  StreamSubscription<Duration>? _positionSubscription;
  Duration? _duration;
  Duration _cursor = Duration.zero;
  List<RangeValues> _sections = [const RangeValues(0, 1)];
  int _activeSection = 0;
  MultiCutTransition _transition = MultiCutTransition.hardCut;
  double _transitionSeconds = 1;
  List<double> _samples = const [];
  bool _waveformLoading = true;
  bool _busy = false;
  bool _previewing = false;
  bool _zoomed = false;
  bool _followMain = true;
  String? _error;
  DateTime _lastCursorPaint = DateTime.fromMillisecondsSinceEpoch(0);

  bool get _isMultiCut => _sections.length > 1;
  RangeValues get _values => _sections[_activeSection];
  set _values(RangeValues value) => _sections[_activeSection] = value;
  double get _sourceMs => _duration!.inMilliseconds.toDouble();
  double get _startLimit => _activeSection == 0 ? 0 : _sections[_activeSection - 1].end;
  double get _endLimit => _activeSection + 1 == _sections.length ? _sourceMs : _sections[_activeSection + 1].start;

  RangeValues _rangeValues(PlaybackRange range, Duration duration) =>
      RangeValues(range.start.inMilliseconds.toDouble(), (range.end ?? duration).inMilliseconds.toDouble());

  PlaybackRange _sourceRange(RangeValues values, {bool allowOpenEnd = false}) => PlaybackRange(
    start: Duration(milliseconds: values.start.round()),
    end: allowOpenEnd && values.end.round() == _duration!.inMilliseconds
        ? null
        : Duration(milliseconds: values.end.round()),
  );

  MultiCut _multiCut() => MultiCut(
    sections: _sections.map(_sourceRange).toList(),
    transition: _transition,
    transitionDuration: Duration(milliseconds: (_transitionSeconds * 1000).round()),
  );

  @override
  void initState() {
    super.initState();
    widget.handler.playbackRangePreviewNotifier.addListener(_previewChanged);
    _positionSubscription = widget.handler.positionStream.listen((position) {
      if (_followMain && widget.handler.mediaItem.value?.id == widget.path && !_previewing) {
        _paintCursor(widget.handler.sourcePositionFor(position));
      }
    });
    unawaited(_load());
  }

  void _paintCursor(Duration position, {bool force = false}) {
    if (!mounted) return;
    _cursor = position;
    final now = DateTime.now();
    if (force || now.difference(_lastCursorPaint) >= const Duration(milliseconds: 80)) {
      _lastCursorPaint = now;
      setState(() {});
    }
  }

  void _previewChanged() {
    final preview = widget.handler.playbackRangePreviewNotifier.value;
    if (preview?.path == widget.path) {
      final changed = _previewing != (preview!.playing || preview.loading);
      _previewing = preview.playing || preview.loading;
      _paintCursor(preview.position, force: changed);
    } else if (mounted && _previewing) {
      setState(() => _previewing = false);
    }
  }

  Future<void> _load() async {
    try {
      final duration = await widget.handler.originalDurationFor(widget.path);
      if (duration == null || duration.inMilliseconds <= 0) throw StateError('Could not read the song length.');
      final saved = (await widget.handler.playbackRangeFor(widget.path)).bounded(duration);
      final multiCut = (await widget.handler.multiCutFor(widget.path))?.bounded(duration);
      if (!mounted) return;
      setState(() {
        _duration = duration;
        _sections = [
          for (final range in multiCut?.sections ?? [saved]) _rangeValues(range, duration),
        ];
        if (multiCut != null) {
          _transition = multiCut.transition;
          _transitionSeconds = (multiCut.transitionDuration.inMilliseconds / 1000).clamp(.1, 8.0);
        }
        _cursor = widget.handler.mediaItem.value?.id == widget.path
            ? widget.handler.currentSourcePosition
            : (multiCut?.sections.first ?? saved).start;
        _updateFields();
      });
      unawaited(_loadWaveform());
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not read the song length.');
    }
  }

  Future<void> _loadWaveform() async {
    AudioEnvelope? envelope;
    try {
      envelope = await (widget.waveformLoader ?? _analyzer.analyze)(widget.path);
    } catch (_) {
      // Playback and exact time editing remain available when decoding fails.
    }
    if (mounted) {
      setState(() {
        _samples = envelope?.samples ?? const [];
        _waveformLoading = false;
      });
    }
  }

  void _updateFields() {
    _start.text = playbackTimestamp(Duration(milliseconds: _values.start.round()));
    _end.text = playbackTimestamp(Duration(milliseconds: _values.end.round()));
    _error = null;
  }

  RangeValues? _readValues() {
    final start = parsePlaybackTimestamp(_start.text);
    final end = parsePlaybackTimestamp(_end.text);
    if (start == null || end == null || end <= start || end > _duration!) return null;
    final values = RangeValues(start.inMilliseconds.toDouble(), end.inMilliseconds.toDouble());
    return values.start >= _startLimit && values.end <= _endLimit ? values : null;
  }

  bool _commitFields() {
    final values = _readValues();
    if (values != null) {
      _values = values;
      return true;
    }
    setState(
      () => _error = _isMultiCut
          ? 'Choose sections that do not overlap.'
          : 'Choose an end time after the start, within the song.',
    );
    return false;
  }

  void _syncFields(String _) {
    final values = _readValues();
    if (values != null) {
      setState(() {
        _values = values;
        _error = null;
      });
    }
  }

  void _selectSection(int index) {
    if (index == _activeSection) return;
    setState(() {
      _activeSection = index;
      _updateFields();
    });
  }

  void _addSection() {
    // Prefer genuine unused time so adding a section preserves existing edits.
    final gaps = [
      for (var index = 0; index <= _sections.length; index++)
        RangeValues(
          index == 0 ? 0 : _sections[index - 1].end,
          index == _sections.length ? _sourceMs : _sections[index].start,
        ),
    ];
    double length(RangeValues values) => values.end - values.start;
    final widest = gaps.reduce((a, b) => length(a) >= length(b) ? a : b);
    if (length(widest) >= 100) {
      final margin = math.min(length(widest) * .2, (length(widest) - 100) / 2).floorToDouble();
      _activeSection = gaps.indexOf(widest);
      _sections.insert(_activeSection, RangeValues(widest.start + margin, widest.end - margin));
      return;
    }

    // A full-song selection has no free space. Split its longest section.
    final longest = _sections.reduce((a, b) => length(a) >= length(b) ? a : b);
    final index = _sections.indexOf(longest);
    if (length(longest) >= 200) {
      final middle = ((longest.start + longest.end) / 2).floorToDouble();
      final margin = math.min(math.min(500.0, length(longest) * .08), (length(longest) - 200) / 2).floorToDouble();
      _sections[index] = RangeValues(longest.start, middle - margin);
      _activeSection = index + 1;
      _sections.insert(_activeSection, RangeValues(middle + margin, longest.end));
    } else {
      // A very short song can have several sections shorter than 200 ms.
      final count = _sections.length + 1;
      _sections = [
        for (var section = 0; section < count; section++)
          RangeValues(
            (_sourceMs * section / count).floorToDouble(),
            (_sourceMs * (section + 1) / count).floorToDouble(),
          ),
      ];
      _activeSection = count - 1;
    }
  }

  void _changeSectionCount(int count) {
    if (count == _sections.length || !_commitFields()) return;
    setState(() {
      if (count == 1) {
        _sections = [_values];
        _activeSection = 0;
      } else if (count < _sections.length) {
        _sections.removeRange(count, _sections.length);
        _activeSection = _activeSection.clamp(0, count - 1);
      } else {
        while (_sections.length < count) {
          _addSection();
        }
      }
      _zoomed = false;
      _updateFields();
    });
    unawaited(_restartPreview());
  }

  Future<void> _playCurrentEdit() => _isMultiCut
      ? widget.handler.previewMultiCut(widget.path, _multiCut())
      : widget.handler.previewPlaybackRange(widget.path, _sourceRange(_values, allowOpenEnd: true));

  Future<void> _restartPreview() async {
    if (!_previewing || _busy) return;
    if (!_commitFields()) return;
    setState(() => _busy = true);
    try {
      await _playCurrentEdit();
    } catch (_) {
      if (mounted) {
        setState(() => _error = _isMultiCut ? 'Could not preview this edit.' : 'Could not preview this section.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _preview() async {
    if (!_previewing && !_commitFields()) return;
    setState(() => _busy = true);
    try {
      if (_previewing) {
        await widget.handler.stopPlaybackRangePreview();
      } else {
        _followMain = false;
        await _playCurrentEdit();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = _isMultiCut ? 'Could not preview this edit.' : 'Could not preview this section.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _seekCursor(Duration source) {
    _followMain = false;
    final sourceMs = source.inMilliseconds.toDouble();
    if (_isMultiCut) {
      final section = _sections.indexWhere((part) => sourceMs >= part.start && sourceMs < part.end);
      if (section >= 0) _selectSection(section);
    }
    _paintCursor(source, force: true);
    if (_previewing) {
      final max = (_values.end - 1).clamp(_values.start, _values.end);
      final clamped = _isMultiCut ? sourceMs : sourceMs.clamp(_values.start, max);
      unawaited(
        widget.handler.seekPlaybackRangePreview(Duration(milliseconds: clamped.round())).catchError((Object _) {}),
      );
    }
  }

  void _useCurrentPosition(bool start) {
    final preview = widget.handler.playbackRangePreviewNotifier.value;
    final position = preview?.path == widget.path
        ? preview!.position
        : _followMain && widget.handler.mediaItem.value?.id == widget.path
        ? widget.handler.currentSourcePosition
        : _cursor;
    final max = _sourceMs;
    if (_isMultiCut) {
      final minimum = math.min(100.0, _values.end - _values.start);
      final time = position.inMilliseconds.toDouble();
      setState(() {
        _values = start
            ? RangeValues(time.clamp(_startLimit, _values.end - minimum), _values.end)
            : RangeValues(_values.start, time.clamp(_values.start + minimum, _endLimit));
        _updateFields();
      });
      unawaited(_restartPreview());
      return;
    }
    final minimum = max < 100 ? max : 100.0;
    final time = position.inMilliseconds
        .toDouble()
        .clamp(start ? 0.0 : minimum, start ? max - minimum : max)
        .toDouble();
    setState(() {
      _values = start
          ? RangeValues(time, _values.end > time ? _values.end : max)
          : RangeValues(_values.start < time ? _values.start : 0, time);
      _updateFields();
    });
    unawaited(_restartPreview());
  }

  Future<void> _save() async {
    if (!_commitFields()) return;
    setState(() => _busy = true);
    try {
      await widget.handler.stopPlaybackRangePreview();
      if (_isMultiCut) {
        await widget.handler.saveMultiCut(widget.path, _multiCut());
      } else {
        await widget.handler.savePlaybackRange(widget.path, _sourceRange(_values, allowOpenEnd: true));
      }
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Could not save playback range.';
          _busy = false;
        });
      }
    }
  }

  Future<void> _resetUnreadableCut() async {
    setState(() => _busy = true);
    try {
      await widget.handler.savePlaybackRange(widget.path, PlaybackRange.full);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Could not save playback range.';
        });
      }
    }
  }

  @override
  void dispose() {
    widget.handler.playbackRangePreviewNotifier.removeListener(_previewChanged);
    unawaited(_positionSubscription?.cancel());
    unawaited(widget.handler.stopPlaybackRangePreview());
    _analyzer.dispose();
    _start.dispose();
    _end.dispose();
    super.dispose();
  }

  Widget _timeField(bool start) => Expanded(
    child: TextField(
      key: Key(start ? 'trim-start-time' : 'trim-end-time'),
      controller: start ? _start : _end,
      onChanged: _syncFields,
      onSubmitted: (_) => unawaited(_restartPreview()),
      enabled: !_busy,
      textDirection: TextDirection.ltr,
      keyboardType: TextInputType.datetime,
      decoration: InputDecoration(
        labelText: context.tr(start ? 'Start time' : 'End time'),
        filled: true,
        isDense: true,
        border: const OutlineInputBorder(),
        suffixIcon: IconButton(
          key: Key(start ? 'trim-start-here' : 'trim-end-here'),
          tooltip: context.tr('Use current position'),
          onPressed: _busy ? null : () => _useCurrentPosition(start),
          icon: const Icon(Icons.my_location_rounded, size: 18),
        ),
      ),
    ),
  );

  Widget _sectionCountMenu() {
    final maxCount = math.min(MultiCut.maxSections, math.max(_sections.length, _duration!.inMilliseconds ~/ 100));
    return PopupMenuButton<int>(
      key: const Key('trim-section-count'),
      enabled: !_busy && maxCount > 1,
      tooltip: context.tr('Multi-Cut'),
      initialValue: _sections.length,
      onSelected: _changeSectionCount,
      itemBuilder: (context) => [
        for (var count = 1; count <= maxCount; count++)
          PopupMenuItem(
            value: count,
            child: Text(count == 1 ? context.tr('Single section') : context.tr('{0} sections', [count])),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                _isMultiCut ? context.tr('{0} sections', [_sections.length]) : context.tr('Multi-Cut'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 2),
            const Icon(Icons.expand_more_rounded, size: 16),
          ],
        ),
      ),
    );
  }

  Widget _sectionSelector() => Wrap(
    spacing: 6,
    runSpacing: 4,
    children: [
      for (var i = 0; i < _sections.length; i++)
        Tooltip(
          message: context.tr('Section {0}', [i + 1]),
          child: ChoiceChip(
            key: ValueKey('trim-section-${i + 1}'),
            label: Text('${i + 1}'),
            selected: i == _activeSection,
            showCheckmark: false,
            onSelected: _busy ? null : (_) => _selectSection(i),
          ),
        ),
    ],
  );

  Widget _transitionControls() {
    final durationLabel = context.tr('{0} seconds', [_transitionSeconds.toStringAsFixed(1)]);
    final cut = _multiCut();
    final shortened = List.generate(
      cut.sections.length - 1,
      cut.transitionAt,
    ).any((duration) => duration < cut.transitionDuration);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        InputDecorator(
          decoration: InputDecoration(
            labelText: context.tr('Section transition'),
            isDense: true,
            border: const OutlineInputBorder(),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<MultiCutTransition>(
              key: const Key('trim-transition'),
              isDense: true,
              isExpanded: true,
              value: _transition,
              items: [
                DropdownMenuItem(value: MultiCutTransition.hardCut, child: Text(context.tr('Hard cut'))),
                DropdownMenuItem(value: MultiCutTransition.crossfade, child: Text(context.tr('Crossfade'))),
                DropdownMenuItem(value: MultiCutTransition.fadeOutIn, child: Text(context.tr('Fade out → fade in'))),
              ],
              onChanged: _busy
                  ? null
                  : (value) {
                      if (value == null) return;
                      setState(() => _transition = value);
                      unawaited(_restartPreview());
                    },
            ),
          ),
        ),
        if (_transition != MultiCutTransition.hardCut) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: Text(context.tr('Transition duration'), style: Theme.of(context).textTheme.bodySmall)),
              Text(durationLabel, style: Theme.of(context).textTheme.labelMedium),
            ],
          ),
          Slider(
            key: const Key('trim-transition-duration'),
            value: _transitionSeconds,
            min: .1,
            max: 8,
            divisions: 79,
            label: durationLabel,
            onChanged: _busy ? null : (value) => setState(() => _transitionSeconds = value),
            onChangeEnd: (_) => unawaited(_restartPreview()),
          ),
          if (shortened)
            Text(context.tr('Shorter sections use shorter transitions.'), style: Theme.of(context).textTheme.bodySmall),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: ResonanceDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(context.tr('Trim playback')),
      content: SizedBox(
        width: 580,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.title,
                style: Theme.of(context).textTheme.titleMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                context.tr('Choose the part you want to hear. Your file stays unchanged.'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              if (_duration == null && _error == null) const Center(child: CircularProgressIndicator()),
              if (_duration != null) ...[
                Row(
                  children: [
                    Expanded(child: Text(context.tr('Preview'), style: Theme.of(context).textTheme.labelLarge)),
                    if (_waveformLoading)
                      const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5)),
                    Flexible(flex: 2, child: _sectionCountMenu()),
                    IconButton(
                      tooltip: context.tr(_zoomed ? 'Show full song' : 'Zoom to selection'),
                      onPressed: () => setState(() => _zoomed = !_zoomed),
                      icon: Icon(_zoomed ? Icons.zoom_out_rounded : Icons.zoom_in_rounded, size: 20),
                    ),
                  ],
                ),
                TrimWaveform(
                  duration: _duration!,
                  values: _values,
                  otherSections: [
                    for (var i = 0; i < _sections.length; i++)
                      if (i != _activeSection) _sections[i],
                  ],
                  startLimit: _startLimit,
                  endLimit: _endLimit,
                  samples: _samples,
                  position: _cursor,
                  enabled: !_busy,
                  zoomed: _zoomed,
                  startLabel: context.tr('Start time'),
                  endLabel: context.tr('End time'),
                  onChanged: (values) => setState(() {
                    _values = values;
                    _updateFields();
                  }),
                  onChangeEnd: () => unawaited(_restartPreview()),
                  onSeek: _seekCursor,
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    IconButton.filledTonal(
                      key: const Key('trim-preview'),
                      tooltip: context.tr(_previewing ? 'Stop preview' : 'Preview'),
                      onPressed: _busy ? null : _preview,
                      icon: _busy
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : Icon(_previewing ? Icons.stop_rounded : Icons.play_arrow_rounded),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          '${playbackTimestamp(_cursor)} / ${playbackTimestamp(_duration!)}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ),
                  ],
                ),
                Text(
                  context.tr('Drag the edges, or tap the waveform to choose a position.'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 20),
                if (_isMultiCut) ...[_sectionSelector(), const SizedBox(height: 8)],
                Row(children: [_timeField(true), const SizedBox(width: 12), _timeField(false)]),
                const SizedBox(height: 10),
                Text(
                  context.tr('Selected length: {0}', [
                    playbackTimestamp(Duration(milliseconds: (_values.end - _values.start).round())),
                  ]),
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                if (_isMultiCut) _transitionControls(),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(context.tr(_error!), style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy || (_duration == null && _error == null)
              ? null
              : _duration == null
              ? _resetUnreadableCut
              : () {
                  setState(() {
                    _sections = [RangeValues(0, _sourceMs)];
                    _activeSection = 0;
                    _transition = MultiCutTransition.hardCut;
                    _zoomed = false;
                    _updateFields();
                  });
                  unawaited(_restartPreview());
                },
          child: Text(context.tr('Reset to full song')),
        ),
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: Text(context.tr('Cancel'))),
        FilledButton(onPressed: _duration == null || _busy ? null : _save, child: Text(context.tr('Save'))),
      ],
    ),
  );
}
