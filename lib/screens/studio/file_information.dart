import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:ffmpeg_kit_audio_flutter/ffprobe_kit.dart';
import 'package:metadata_god/metadata_god.dart';
import 'package:path/path.dart' as p;

import '../../core/audio/audio_service.dart';
import '../../core/audio/local_audio_tools.dart';
import '../../l10n/app_strings.dart';
import '../../models/download_transfer_progress.dart';
import '../../services/download/native_download_package.dart';
import '../../services/portable_file_export.dart';
import '../../services/reso_package.dart';
import '../../services/share_track.dart';
import '../../services/track_file_sharing.dart';
import 'studio_screen.dart';

Future<void> showFileInformation(BuildContext context, PlayerHandler handler, String path, String title) {
  final panel = _FileInformation(handler, path, title);
  return Platform.isWindows
      ? showDialog<void>(
          context: context,
          builder: (_) => Dialog(child: SizedBox(width: 680, height: 590, child: panel)),
        )
      : showModalBottomSheet<void>(
          context: context,
          useSafeArea: true,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (_) => FractionallySizedBox(heightFactor: .92, child: panel),
        );
}

class _FileInformation extends StatefulWidget {
  const _FileInformation(this.handler, this.path, this.title);
  final PlayerHandler handler;
  final String path, title;
  @override
  State<_FileInformation> createState() => _FileInformationState();
}

class _FileInformationState extends State<_FileInformation> {
  late final _details = _read();
  bool _busy = false;
  PlayerHandler get handler => widget.handler;
  String get path => widget.path;

  Future<
    ({ShareTrack track, File? archive, int? archiveSize, String? mode, Metadata? tags, Map<dynamic, dynamic> audio})
  >
  _read() async {
    final song = await ShareTrack.load(handler, path, widget.title);
    final archive = await NativeDownloadPackage.archiveFor(path);
    Metadata? tags;
    try {
      tags = await MetadataGod.readMetadata(file: path);
    } catch (_) {}
    String? mode;
    if (archive != null) {
      final scratch = await Directory.systemTemp.createTemp('resonance-inspection-');
      try {
        final validated = await ResoPackage.read(archive, scratch);
        mode = validated.mode.name;
      } finally {
        await scratch.delete(recursive: true);
      }
    } else if (handler.isEdition(path)) {
      final manifest = File(p.join(p.dirname(path), 'manifest.json'));
      if (await manifest.exists()) {
        final data = jsonDecode(await manifest.readAsString());
        mode = data is Map ? data['mode'] as String? : null;
      }
      mode ??= handler.isLockedMix(path) ? 'locked' : 'adopted';
    }
    Map<dynamic, dynamic> audio = const {};
    try {
      if (Platform.isAndroid) {
        final session = await FFprobeKit.getMediaInformation(path).timeout(const Duration(seconds: 12));
        final streams = session.getMediaInformation()?.getStreams() ?? [];
        audio =
            streams
                .map((stream) => stream.getAllProperties())
                .nonNulls
                .where((stream) => stream['codec_type'] == 'audio')
                .firstOrNull ??
            {};
      } else if (Platform.isWindows) {
        final bin = await localFfmpegBinary();
        final probe = p.isAbsolute(bin) ? p.join(p.dirname(bin), 'ffprobe.exe') : 'ffprobe';
        final result = await Process.run(probe, [
          '-v',
          'error',
          '-select_streams',
          'a:0',
          '-show_streams',
          '-of',
          'json',
          path,
        ]).timeout(const Duration(seconds: 12));
        if (result.exitCode == 0) {
          audio = ((jsonDecode(result.stdout as String) as Map)['streams'] as List).whereType<Map>().firstOrNull ?? {};
        }
      }
    } catch (_) {
      // Codec properties are supplementary to the validated file information.
    }
    return (
      track: song,
      archive: archive,
      archiveSize: archive == null ? null : await archive.length(),
      mode: mode,
      tags: tags,
      audio: audio,
    );
  }

  Future<void> _extract(ShareTrack track, String type) async {
    setState(() => _busy = true);
    try {
      await track.verify();
      final file = await prepareTrackShareFile(track.title, switch (type) {
        'Artwork' => '.png',
        'Lyrics' => '.json',
        _ => p.extension(path),
      });
      switch (type) {
        case 'Artwork':
          await file.writeAsBytes(track.art!);
        case 'Lyrics':
          await file.writeAsString(jsonEncode(track.lyrics!.toJson()));
        default:
          await File(path).copy(file.path);
      }
      await savePortableFile(
        file.path,
        name: p.basename(file.path),
        protectedPath: path,
        mime: type == 'Lyrics'
            ? 'application/json'
            : type == 'Artwork'
            ? 'image/png'
            : 'audio/*',
      );
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _duration(Duration value) => '${value.inMinutes}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';
  Widget _property(String label, String value) =>
      ListTile(dense: true, title: Text(context.tr(label)), subtitle: SelectableText(value));

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _details,
    builder: (context, snapshot) {
      final data = snapshot.data;
      if (snapshot.hasError) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(context.tr('Could not inspect this file.')),
              trailing: IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
            ),
          ],
        );
      }
      if (data == null) return const Center(child: CircularProgressIndicator());
      final song = data.track;
      final recipe = song.snapshot;
      final locked = handler.isLockedMix(path);
      final seconds = song.duration.inMilliseconds / 1000;
      return Column(
        children: [
          ListTile(
            leading: song.art == null
                ? const Icon(Icons.audio_file_outlined)
                : Image.memory(song.art!, width: 48, height: 48, fit: BoxFit.cover),
            title: Text(song.title),
            subtitle: Text(song.artist),
            trailing: IconButton(
              tooltip: context.tr('Close'),
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
              children: [
                ExpansionTile(
                  initiallyExpanded: true,
                  title: Text(context.tr('Audio')),
                  children: [
                    _property('Source container', p.extension(path).toUpperCase()),
                    _property('Audio size', DownloadTransferProgress.formatBytes(song.stamp.size)),
                    _property('Source duration', _duration(song.duration)),
                    _property('Edited duration', _duration(EditTimeline(song.duration, recipe).length)),
                    if (data.audio['codec_name'] != null) _property('Codec', '${data.audio['codec_name']}'),
                    if (data.audio['sample_rate'] != null) _property('Sample rate', '${data.audio['sample_rate']} Hz'),
                    if (data.audio['channels'] != null) _property('Channels', '${data.audio['channels']}'),
                    if (int.tryParse('${data.audio['bit_rate']}') case final bitrate?)
                      _property('Bitrate', '${(bitrate / 1000).round()} kb/s')
                    else if (seconds > 0)
                      _property('Estimated bitrate', '${(song.stamp.size * 8 / seconds / 1000).round()} kb/s'),
                    if (data.tags?.album != null) _property('Album', data.tags!.album!),
                  ],
                ),
                ExpansionTile(
                  initiallyExpanded: data.mode != null,
                  title: Text(context.tr(data.mode != null ? 'RESO contents' : 'Contents')),
                  children: [
                    if (data.mode != null) _property('Mode', context.tr(data.mode!)),
                    if (data.archiveSize != null)
                      _property('Archive size', DownloadTransferProgress.formatBytes(data.archiveSize!)),
                    if (data.archive != null) _property('Format', 'RESO v1'),
                    _property('Artwork', context.tr(song.art == null ? 'Unavailable' : 'Included')),
                    _property('Lyrics', context.tr(song.lyrics?.timingQuality.name ?? 'Unavailable')),
                  ],
                ),
                ExpansionTile(
                  title: Text(context.tr('Edits')),
                  children: [
                    _property('Sections', '${recipe.cut?.sections.length ?? 1}'),
                    if (recipe.cut != null) _property('Transition', recipe.cut!.transition.name),
                    _property(
                      'Playback',
                      '${recipe.adjustments.speed}× · ${recipe.adjustments.pitch}× · ${recipe.adjustments.volumePercent}%',
                    ),
                    _property('Equalizer', recipe.adjustments.equalizer.preset.name),
                    _property('Effect', recipe.adjustments.effects.additionalEffect.label),
                  ],
                ),
                if (!handler.isExternal(path))
                  ExpansionTile(
                    title: Text(context.tr('Location')),
                    children: [
                      _property(
                        'File',
                        Platform.isWindows ? (data.archive?.path ?? path) : p.basename(data.archive?.path ?? path),
                      ),
                      if (Platform.isWindows)
                        TextButton.icon(
                          icon: const Icon(Icons.folder_open),
                          label: Text(context.tr('Show in folder')),
                          onPressed: () => Process.start('explorer.exe', [
                            '/select,${data.archive?.path ?? path}',
                          ], mode: ProcessStartMode.detached),
                        ),
                    ],
                  ),
                if (locked)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(context.tr('Add this track to a playlist to edit or extract it.')),
                  ),
              ],
            ),
          ),
          if (!locked)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 12,
                children: [
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.graphic_eq),
                    label: Text(context.tr('Open in Studio')),
                    onPressed: _busy ? null : () => openStudio(context, handler, path, song.title),
                  ),
                  PopupMenuButton<String>(
                    enabled: !_busy,
                    onSelected: (value) => _extract(song, value),
                    itemBuilder: (_) => [
                      for (final item in ['Audio', if (song.art != null) 'Artwork', if (song.lyrics != null) 'Lyrics'])
                        PopupMenuItem(value: item, child: Text(context.tr(item))),
                    ],
                    child: Padding(padding: const EdgeInsets.all(8), child: Text(context.tr('Extract'))),
                  ),
                ],
              ),
            ),
        ],
      );
    },
  );
}
