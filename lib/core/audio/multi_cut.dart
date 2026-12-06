import 'package:flutter/foundation.dart';

import 'playback_range.dart';

enum MultiCutTransition { hardCut, crossfade, fadeOutIn }

/// A virtual edit whose ordered sections refer to the original file.
@immutable
class MultiCut {
  MultiCut({
    required List<PlaybackRange> sections,
    this.transition = MultiCutTransition.hardCut,
    Duration transitionDuration = Duration.zero,
  }) : sections = List.unmodifiable(sections),
       transitionDuration = transition == MultiCutTransition.hardCut ? Duration.zero : transitionDuration {
    if (this.sections.length < 2 || this.sections.length > maxSections) {
      throw ArgumentError.value(this.sections.length, 'sections', 'Expected two to $maxSections sections.');
    }
    if (transitionDuration < Duration.zero || transitionDuration > maxTransitionDuration) {
      throw ArgumentError.value(transitionDuration, 'transitionDuration', 'Expected zero to eight seconds.');
    }
    var previousEnd = Duration.zero;
    for (final section in this.sections) {
      final end = section.end;
      if (section.start < previousEnd || end == null || end <= section.start) {
        throw ArgumentError.value(sections, 'sections', 'Sections must be ordered, nonoverlapping and finite.');
      }
      previousEnd = end;
    }
  }

  static const maxSections = 4;
  static const maxTransitionDuration = Duration(seconds: 8);
  final List<PlaybackRange> sections;
  final MultiCutTransition transition;
  final Duration transitionDuration;

  Duration _length(int index) => sections[index].end! - sections[index].start;

  /// The usable transition at this boundary. A short middle section can spend
  /// at most half of its time on the transition at either end.
  Duration transitionAt(int boundaryIndex) {
    final left = _length(boundaryIndex).inMicroseconds ~/ 2;
    final right = _length(boundaryIndex + 1).inMicroseconds ~/ 2;
    return Duration(microseconds: transitionDuration.inMicroseconds.clamp(0, left < right ? left : right));
  }

  Duration _overlapAt(int index) =>
      transition == MultiCutTransition.crossfade && index < sections.length - 1 ? transitionAt(index) : Duration.zero;

  Duration get duration {
    var result = Duration.zero;
    for (var index = 0; index < sections.length; index++) {
      result += _length(index) - _overlapAt(index);
    }
    return result;
  }

  /// During an overlap, the outgoing section owns the first half of the shown
  /// timeline and the incoming section owns the second half.
  Duration sourcePositionAt(Duration edited) {
    final position = edited < Duration.zero ? Duration.zero : edited;
    var editedStart = Duration.zero;
    for (var index = 0; index < sections.length; index++) {
      final section = sections[index];
      final length = _length(index);
      final editedEnd = editedStart + length;
      final overlap = _overlapAt(index);
      final midpoint = editedEnd - Duration(microseconds: overlap.inMicroseconds ~/ 2);
      if (position < midpoint || index == sections.length - 1) {
        final offset = (position - editedStart).inMicroseconds.clamp(0, length.inMicroseconds);
        return section.start + Duration(microseconds: offset);
      }
      editedStart = editedEnd - overlap;
    }
    return sections.last.end!;
  }

  /// A seek inside an omitted gap lands at the next section.
  Duration editedPositionAt(Duration source) {
    var editedStart = Duration.zero;
    for (var index = 0; index < sections.length; index++) {
      final section = sections[index];
      if (source <= section.start) return editedStart;
      if (source < section.end!) return editedStart + (source - section.start);
      editedStart += _length(index) - _overlapAt(index);
    }
    return editedStart;
  }

  /// A replaced source can invalidate or shorten saved sections.
  MultiCut? bounded(Duration? sourceDuration) {
    if (sourceDuration == null || sourceDuration <= Duration.zero || sections.last.end! <= sourceDuration) return this;
    final remaining = [
      for (final section in sections)
        if (section.start < sourceDuration)
          PlaybackRange(start: section.start, end: section.end! > sourceDuration ? sourceDuration : section.end),
    ];
    return remaining.length < 2
        ? null
        : MultiCut(sections: remaining, transition: transition, transitionDuration: transitionDuration);
  }

  Map<String, Object?> toJson() => {
    'sections': [
      for (final section in sections) {'startUs': section.start.inMicroseconds, 'endUs': section.end!.inMicroseconds},
    ],
    'transition': transition.name,
    'transitionUs': transitionDuration.inMicroseconds,
  };

  static MultiCut? fromJson(Object? value) {
    if (value is! Map) return null;
    final rawSections = value['sections'];
    final rawTransition = value['transition'];
    final rawDuration = value['transitionUs'];
    if (rawSections is! List ||
        rawSections.length < 2 ||
        rawSections.length > maxSections ||
        rawDuration is! int ||
        rawDuration < 0 ||
        rawDuration > maxTransitionDuration.inMicroseconds) {
      return null;
    }
    final sections = <PlaybackRange>[];
    for (final section in rawSections) {
      if (section is! Map || section['startUs'] is! int || section['endUs'] is! int) return null;
      sections.add(
        PlaybackRange(
          start: Duration(microseconds: section['startUs'] as int),
          end: Duration(microseconds: section['endUs'] as int),
        ),
      );
    }
    final transition = MultiCutTransition.values.where((value) => value.name == rawTransition).firstOrNull;
    if (transition == null) return null;
    try {
      return MultiCut(
        sections: sections,
        transition: transition,
        transitionDuration: Duration(microseconds: rawDuration),
      );
    } on ArgumentError {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is MultiCut &&
      transition == other.transition &&
      transitionDuration == other.transitionDuration &&
      listEquals(sections, other.sections);

  @override
  int get hashCode => Object.hash(transition, transitionDuration, Object.hashAll(sections));
}
