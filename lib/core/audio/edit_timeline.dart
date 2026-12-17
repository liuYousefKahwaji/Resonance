import '../../models/lyrics.dart';
import 'multi_cut.dart';
import 'playback_preferences.dart';
import 'track_audio_edit_store.dart';

class EditTimeline {
  final Duration source;
  final TrackAudioSnapshot recipe;
  EditTimeline(this.source, this.recipe);
  Duration scale(Duration d) => Duration(microseconds: (d.inMicroseconds / recipe.adjustments.speed).round());
  bool get hasRegions => recipe.adjustments.regions.any((region) => region.overrides.isNotEmpty);
  List<PlaybackRange> get sections => recipe.cut?.sections ?? [recipe.range];
  late final List<List<({Duration start, Duration end, Duration length, PlaybackAdjustments settings})>> spans = [
    for (final section in sections) _spansFor(section),
  ];

  List<({Duration start, Duration end, Duration length, PlaybackAdjustments settings})> _spansFor(
    PlaybackRange section,
  ) {
    final end = section.end ?? source;
    final regions = recipe.adjustments.regions.where((r) => r.overrides.isNotEmpty && r.intersects(section.start, end));
    final boundaries = {
      section.start,
      end,
      for (final r in regions) ...[if (r.start > section.start) r.start, if (r.end < end) r.end],
    }.toList()..sort();
    return [
      for (var i = 0; i < boundaries.length - 1; i++)
        _span(boundaries[i], boundaries[i + 1], recipe.adjustments.atSourcePosition(boundaries[i])),
    ];
  }

  ({Duration start, Duration end, Duration length, PlaybackAdjustments settings}) _span(
    Duration start,
    Duration end,
    PlaybackAdjustments settings,
  ) => (
    start: start,
    end: end,
    settings: settings,
    length: Duration(microseconds: ((end - start).inMicroseconds / settings.speed).round()),
  );

  Duration sectionLength(int index) => spans[index].fold(Duration.zero, (time, span) => time + span.length);

  Duration transitionAt(int index) {
    final cut = recipe.cut;
    if (cut == null || index < 0 || index >= sections.length - 1) return Duration.zero;
    final requested = scale(cut.transitionAt(index));
    final left = sectionLength(index) ~/ 2;
    final right = sectionLength(index + 1) ~/ 2;
    return [requested, left, right].reduce((a, b) => a < b ? a : b);
  }

  Duration overlapAt(int i) => recipe.cut?.transition == MultiCutTransition.crossfade ? transitionAt(i) : Duration.zero;

  Duration _localOutput(int index, Duration position) {
    var cursor = Duration.zero;
    for (final span in spans[index]) {
      if (position <= span.start) break;
      if (position < span.end) {
        return cursor + Duration(microseconds: ((position - span.start).inMicroseconds / span.settings.speed).round());
      }
      cursor += span.length;
    }
    return cursor;
  }

  Duration _localSource(int index, Duration time) {
    var cursor = Duration.zero;
    for (final span in spans[index]) {
      if (time <= cursor + span.length) {
        final offset = ((time - cursor).inMicroseconds * span.settings.speed).round();
        return span.start + Duration(microseconds: offset.clamp(0, (span.end - span.start).inMicroseconds));
      }
      cursor += span.length;
    }
    return sections[index].end ?? source;
  }

  Duration get length {
    if (!hasRegions) return scale(recipe.cut?.duration ?? recipe.range.durationOf(source)!);
    var total = Duration.zero;
    for (var i = 0; i < sections.length; i++) {
      total += sectionLength(i) - overlapAt(i);
    }
    return total;
  }

  Duration editedPositionAt(Duration sourcePosition) {
    if (!hasRegions) {
      return scale(recipe.cut?.editedPositionAt(sourcePosition) ?? recipe.range.relative(sourcePosition));
    }
    var cursor = Duration.zero;
    for (var i = 0; i < sections.length; i++) {
      if (sourcePosition < (sections[i].end ?? source)) return cursor + _localOutput(i, sourcePosition);
      cursor += sectionLength(i) - overlapAt(i);
    }
    return cursor;
  }

  Duration sourcePositionAt(Duration editedPosition) {
    if (hasRegions) {
      var cursor = Duration.zero;
      for (var i = 0; i < sections.length; i++) {
        final end = cursor + sectionLength(i);
        final overlap = overlapAt(i);
        if (editedPosition < end - overlap ~/ 2 || i == sections.length - 1) {
          return _localSource(i, editedPosition < cursor ? Duration.zero : editedPosition - cursor);
        }
        cursor = end - overlap;
      }
    }
    final unscaled = Duration(microseconds: (editedPosition.inMicroseconds * recipe.adjustments.speed).round());
    return recipe.cut?.sourcePositionAt(unscaled) ?? recipe.range.source(unscaled);
  }

  LyricsDocument? map(LyricsDocument? lyrics) {
    if (lyrics == null) return null;
    final cut = recipe.cut;
    final trimmed = cut != null || !recipe.range.isFull;
    if (lyrics.timingQuality == LyricTimingQuality.plain) return trimmed ? null : lyrics;
    final lines = <LyricLine>[];
    Duration cursor = Duration.zero;
    Duration overlap(int i) =>
        cut != null && cut.transition == MultiCutTransition.crossfade && i >= 0 && i < sections.length - 1
        ? cut.transitionAt(i)
        : Duration.zero;
    for (var i = 0; i < sections.length; i++) {
      final section = sections[i], start = section.start, end = section.end ?? source;
      final left = hasRegions ? _localSource(i, overlapAt(i - 1) ~/ 2) : start + overlap(i - 1) ~/ 2;
      final right = hasRegions ? _localSource(i, sectionLength(i) - overlapAt(i) ~/ 2) : end - overlap(i) ~/ 2;
      Duration mapped(Duration time) {
        final clamped = time < left
            ? left
            : time > right
            ? right
            : time;
        return hasRegions ? cursor + _localOutput(i, clamped) : scale(cursor + clamped - start);
      }

      for (var j = 0; j < lyrics.lines.length; j++) {
        final line = lyrics.lines[j];
        final a = line.start,
            b = line.end ?? (j + 1 < lyrics.lines.length ? lyrics.lines[j + 1].start : null) ?? source;
        if (a == null || a >= right || b <= left || b <= a) continue;
        final partial = a < left || b > right;
        final words = [
          for (final w in line.words)
            if (w.start >= left && w.end <= right && w.end > w.start)
              LyricWord(text: w.text, start: mapped(w.start), end: mapped(w.end)),
        ];
        if (partial && trimmed && words.isEmpty) continue;
        final text = partial && trimmed ? words.map((w) => w.text.trim()).join(' ') : line.text;
        lines.add(LyricLine(text: text, start: mapped(a), end: mapped(b), words: words));
      }
      cursor += hasRegions ? sectionLength(i) - overlapAt(i) : end - start - overlap(i);
    }
    return lines.isEmpty
        ? null
        : LyricsDocument(lines: lines, timingQuality: lyrics.timingQuality, source: 'Resonance');
  }
}
