import 'dart:io';

import 'package:path/path.dart' as p;

import 'edit_timeline.dart';
import 'local_audio_tools.dart';
import 'multi_cut.dart';
import 'playback_preferences.dart';
import 'sound_effect_filters.dart';

String? trackAudioCodec(String path) => switch (p.extension(path).toLowerCase()) {
  '.mp3' => 'libmp3lame',
  '.m4a' || '.aac' || '.mp4' => 'aac',
  '.webm' || '.opus' || '.ogg' => 'libopus',
  '.flac' || '.mka' => 'flac',
  '.wav' => 'pcm_s24le',
  '.aif' || '.aiff' => 'pcm_s24be',
  '.wma' => 'wmav2',
  _ => null,
};

String _seconds(Duration duration) => (duration.inMicroseconds / 1000000).toStringAsFixed(6);

List<String> renderTrackAudioArguments(
  String source,
  String output,
  PlaybackAdjustments adjustments, {
  PlaybackRange range = PlaybackRange.full,
  EditTimeline? timeline,
  bool privateExport = false,
  String? metadataSource,
  String? artworkPath,
  ({String title, String artist})? displayMetadata,
}) {
  final codec = trackAudioCodec(output) ?? (throw UnsupportedError('Unsupported audio output.'));
  final extension = p.extension(output).toLowerCase();
  final attachArtwork = const {'.mp3', '.m4a', '.mp4', '.flac'}.contains(extension);
  final metadataInput = metadataSource == null || metadataSource == source ? 0 : 1;
  return [
    '-hide_banner',
    '-loglevel',
    'error',
    '-nostdin',
    '-xerror',
    '-y',
    '-i',
    source,
    if (metadataInput == 1) ...['-i', metadataSource!],
    if (attachArtwork && artworkPath != null) ...['-i', artworkPath],
    '-filter_complex_threads',
    '1',
    '-filter_complex',
    timeline == null ? '[0:a:0]${_filters(adjustments, range).join(',')}[audio]' : regionalAudioGraph(timeline),
    '-map',
    '[audio]',
    '-map_metadata',
    privateExport ? '-1' : '$metadataInput',
    if (displayMetadata != null) ...[
      '-metadata',
      'title=${displayMetadata.title}',
      '-metadata',
      'artist=${displayMetadata.artist}',
      if (extension == '.webm' || extension == '.mka') ...[
        '-metadata:s:a:0',
        'title=${displayMetadata.title}',
        '-metadata:s:a:0',
        'artist=${displayMetadata.artist}',
      ],
    ],
    '-map_chapters',
    '-1',
    if (attachArtwork && artworkPath != null) ...[
      '-map',
      '${metadataInput + 1}:v:0',
      '-c:v',
      'mjpeg',
      '-disposition:v',
      'attached_pic',
    ],
    '-c:a',
    codec,
    if (codec == 'libmp3lame') ...['-q:a', '2'],
    if (codec == 'libopus' || codec == 'aac') ...['-b:a', '192k'],
    output,
  ];
}

Future<void> renderTrackAudio(
  String source,
  File output,
  PlaybackAdjustments adjustments, {
  ExportCancellation? cancellation,
  EditTimeline? timeline,
  bool privateExport = false,
  PlaybackRange range = PlaybackRange.full,
  String? metadataSource,
  String? artworkPath,
  ({String title, String artist})? displayMetadata,
}) async {
  await runLocalFfmpeg(
    renderTrackAudioArguments(
      source,
      output.path,
      adjustments,
      range: range,
      timeline: timeline,
      privateExport: privateExport,
      metadataSource: metadataSource,
      artworkPath: artworkPath,
      displayMetadata: displayMetadata,
    ),
    cancellation: cancellation,
  );
  if (!await output.exists() || await output.length() == 0) throw StateError('The exported audio file is empty.');
  // A complete decode catches invalid or truncated outputs before a replacement.
  await runLocalFfmpeg([
    '-v',
    'error',
    '-nostdin',
    '-xerror',
    '-i',
    output.path,
    '-map',
    '0:a:0',
    '-f',
    'null',
    '-',
  ], cancellation: cancellation);
}

List<String> _filters(PlaybackAdjustments adjustments, PlaybackRange range) {
  final pitch = adjustments.pitch;
  final tempo = adjustments.speed / pitch;
  final tempoFilters = tempo < .5
      ? ['atempo=0.5', 'atempo=${(tempo * 2).toStringAsFixed(8)}']
      : tempo > 2
      ? ['atempo=2', 'atempo=${(tempo / 2).toStringAsFixed(8)}']
      : ['atempo=${tempo.toStringAsFixed(8)}'];
  return [
    if (!range.isFull) 'atrim=start=${_seconds(range.start)}${range.end == null ? '' : ':end=${_seconds(range.end!)}'}',
    'asetpts=PTS-STARTPTS',
    'aformat=sample_fmts=fltp:sample_rates=48000:channel_layouts=stereo',
    if (pitch != 1) ...['asetrate=${(48000 * pitch).round()}', 'aresample=48000'],
    if ((tempo - 1).abs() > .00001) ...tempoFilters,
    ...playbackEffectFilters(adjustments, volume: trackVolumeMultiplier(adjustments.volumePercent, 1)),
  ];
}

String regionalAudioGraph(EditTimeline timeline) {
  final graph = <String>[];
  var input = 0;
  final count = timeline.spans.fold(0, (sum, row) => sum + row.length);
  graph.add(
    count == 1
        ? '[0:a:0]asetpts=PTS-STARTPTS[in0]'
        : '[0:a:0]asetpts=PTS-STARTPTS,asplit=$count${List.generate(count, (i) => '[in$i]').join()}',
  );
  final cut = timeline.recipe.cut;
  for (final (section, spans) in timeline.spans.indexed) {
    final labels = <String>[];
    for (final (index, span) in spans.indexed) {
      final i = input++;
      final label = 'piece$i';
      labels.add('[$label]');
      final duration = _seconds(span.length);
      final range = PlaybackRange(start: span.start, end: span.end);
      final chain = _filters(
        span.settings,
        range,
      ).join(',').replaceAllMapped(RegExp(r'\[([a-zA-Z]+)\]'), (m) => '[${m[1]}$i]');
      final smoothing = span.length < const Duration(milliseconds: 24)
          ? span.length ~/ 4
          : const Duration(milliseconds: 6);
      final edge = _seconds(smoothing);
      graph.add(
        '[in$i]$chain,apad,atrim=duration=$duration,asetpts=PTS-STARTPTS'
        '${index == 0 ? '' : ',afade=t=in:d=$edge'}'
        '${index + 1 == spans.length ? '' : ',afade=t=out:st=${_seconds(span.length - smoothing)}:d=$edge'}[$label]',
      );
    }
    final before = timeline.transitionAt(section - 1);
    final after = timeline.transitionAt(section);
    final filters = [
      if (labels.length == 1) 'anull' else 'concat=n=${labels.length}:v=0:a=1',
      if (cut?.transition == MultiCutTransition.fadeOutIn && before > Duration.zero) 'afade=t=in:d=${_seconds(before)}',
      if (cut?.transition == MultiCutTransition.fadeOutIn && after > Duration.zero)
        'afade=t=out:st=${_seconds(timeline.sectionLength(section) - after)}:d=${_seconds(after)}',
    ];
    graph.add('${labels.join()}${filters.join(',')}[section$section]');
  }
  var last = 'section0';
  for (var i = 1; i < timeline.spans.length; i++) {
    final overlap = timeline.overlapAt(i - 1);
    final join = overlap > Duration.zero ? 'acrossfade=d=${_seconds(overlap)}:c1=tri:c2=tri' : 'concat=n=2:v=0:a=1';
    graph.add('[$last][section$i]$join[join$i]');
    last = 'join$i';
  }
  graph.add('[$last]anull[audio]');
  return graph.join(';');
}
