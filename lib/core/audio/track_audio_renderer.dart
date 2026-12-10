import 'dart:io';

import 'package:path/path.dart' as p;

import 'local_audio_tools.dart';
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
  String? metadataSource,
  String? artworkPath,
}) {
  final codec = trackAudioCodec(output) ?? (throw UnsupportedError('Unsupported audio output.'));
  final extension = p.extension(output).toLowerCase();
  final attachArtwork = const {'.mp3', '.m4a', '.mp4', '.flac'}.contains(extension);
  final pitch = adjustments.pitch;
  final tempo = adjustments.speed / pitch;
  final tempoFilters = tempo < .5
      ? ['atempo=0.5', 'atempo=${(tempo * 2).toStringAsFixed(8)}']
      : tempo > 2
      ? ['atempo=2', 'atempo=${(tempo / 2).toStringAsFixed(8)}']
      : ['atempo=${tempo.toStringAsFixed(8)}'];
  final filters = [
    if (!range.isFull) 'atrim=start=${_seconds(range.start)}${range.end == null ? '' : ':end=${_seconds(range.end!)}'}',
    'asetpts=PTS-STARTPTS',
    'aformat=sample_fmts=fltp:sample_rates=48000:channel_layouts=stereo',
    if (pitch != 1) ...['asetrate=${(48000 * pitch).round()}', 'aresample=48000'],
    if ((tempo - 1).abs() > .00001) ...tempoFilters,
    ...playbackEffectFilters(adjustments, volume: trackVolumeMultiplier(adjustments.volumePercent, 1)),
  ];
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
    '[0:a:0]${filters.join(',')}[audio]',
    '-map',
    '[audio]',
    '-map_metadata',
    '$metadataInput',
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
  PlaybackRange range = PlaybackRange.full,
  String? metadataSource,
  String? artworkPath,
}) async {
  await runLocalFfmpeg(
    renderTrackAudioArguments(
      source,
      output.path,
      adjustments,
      range: range,
      metadataSource: metadataSource,
      artworkPath: artworkPath,
    ),
  );
  if (!await output.exists() || await output.length() == 0) throw StateError('The exported audio file is empty.');
  // A complete decode catches invalid or truncated outputs before a replacement.
  await runLocalFfmpeg(['-v', 'error', '-nostdin', '-xerror', '-i', output.path, '-map', '0:a:0', '-f', 'null', '-']);
}
