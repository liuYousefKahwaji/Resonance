import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../../core/audio/audio_service.dart';
import '../../l10n/app_strings.dart';
import '../../models/lyrics.dart';
import '../../services/lyrics_service.dart';
import '../../services/share_track.dart';
import '../../services/track_file_sharing.dart';
import '../../services/portable_file_export.dart';
import '../../services/reso_package.dart';
import 'lyrics_picker.dart';
import 'video_editor.dart';
import '../../core/storage/file_service.dart';
import '../../models/youtube_track.dart';
import '../../services/download/download_queue_controller.dart';
import '../../services/track_source_repository.dart';

Future<void> shareSelectedLyrics(
  BuildContext context,
  PlayerHandler handler,
  String path,
  String title,
  LyricsDocument? lyrics, {
  String? firstLineText,
}) async {
  try {
    if (path.startsWith('http')) {
      if (TrackSourceRepository.videoIdFromUrlOrId(path) == null) return;
      final route = ModalRoute.of(context);
      final id = handler.mediaItem.value?.id;
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.tr('Download to share lyrics')),
          content: Text(title),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.tr('Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(context.tr('Download'))),
          ],
        ),
      );
      if (accepted != true || !context.mounted) return;
      final playlist = await FileService().getActivePlaylistNumber();
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('Added to download queue'))));
      final local = await DownloadQueueController.instance.enqueue(
        YoutubeTrack(url: path, title: title, artist: handler.mediaItem.value?.artist ?? ''),
        playlist,
      );
      if (local == null || !context.mounted || route?.isCurrent == false || handler.mediaItem.value?.id != id) return;
      path = local;
    }
    final song = await ShareTrack.load(handler, path, title);
    if (!context.mounted) return;
    song.lyrics = lyrics ?? song.lyrics;
    if (handler.isLockedMix(path)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.tr('Add this track to a playlist to edit it.'))));
      return;
    }
    final file = await Navigator.push<File>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            VideoEditor(track: song, edits: true, lyrics: true, selectLinesOnOpen: true, firstLineText: firstLineText),
      ),
    );
    if (file == null) return;
    if (Platform.isAndroid) {
      await shareTrackFile(file, document: true);
    } else {
      await savePortableFile(file.path, name: p.basename(file.path), mime: 'video/mp4');
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.tr('Could not create the lyric video.'))));
    }
  }
}

Future<void> showShareComposer(BuildContext context, PlayerHandler handler, String path, String title) async {
  final content = _Composer(handler, path, title);
  if (Platform.isWindows) {
    await showDialog<void>(
      context: context,
      builder: (_) => Dialog(child: SizedBox(width: 546, child: content)),
    );
  } else {
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => content,
    );
  }
}

enum _Type { mp3, reso, video }

class _Composer extends StatefulWidget {
  final PlayerHandler handler;
  final String path, title;
  const _Composer(this.handler, this.path, this.title);
  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  _Type type = _Type.mp3;
  bool edits = false, lyrics = true, busy = false;
  Mix packageMix = Mix.locked;
  String? error;
  ShareTrack? song;
  File? lastVideo;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    generation++;
    song?.cancellation.cancel();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final value = await ShareTrack.load(widget.handler, widget.path, widget.title);
      if (mounted) {
        setState(() {
          song = value;
          lyrics = value.lyrics != null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  Future<void> chooseLyrics(ShareTrack t) async {
    final choice = await showDialog<LrclibCandidate>(
      context: context,
      builder: (ctx) => Dialog(
        child: SizedBox(
          width: 600,
          height: MediaQuery.sizeOf(ctx).height * .77,
          child: LyricsPicker(initialQuery: t.title, targetDuration: t.duration),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    try {
      final doc = await const LyricsService().candidateDocument(choice);
      if (mounted) {
        setState(() {
          lastVideo = null;
          t.lyrics = doc;
          lyrics = doc != null;
          if (!lyrics) error = context.tr('No lyrics found');
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  Future<void> submit({bool save = false, bool original = false, bool document = false}) async {
    final t = song!;
    final token = ++generation;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      File? file;
      if (original) {
        file = File(t.path);
      } else if (type == _Type.video) {
        file =
            lastVideo ??
            await Navigator.push<File>(
              context,
              MaterialPageRoute(
                builder: (_) => VideoEditor(track: t, edits: edits, lyrics: lyrics),
              ),
            );
      } else {
        file = await t.export(
          package: type == _Type.reso,
          mix: !edits
              ? Mix.original
              : type == _Type.reso
              ? packageMix
              : Mix.rendered,
          includeLyrics: lyrics,
        );
      }
      if (file == null || !mounted || token != generation) return;
      if (type == _Type.video) lastVideo = file;
      if (save) {
        if (!await savePortableFile(
          file.path,
          name: p.basename(file.path),
          mime: switch (type) {
            _Type.mp3 => 'audio/mpeg',
            _Type.reso => 'application/x-resonance-track',
            _Type.video => 'video/mp4',
          },
          protectedPath: t.path,
        )) {
          return;
        }
      } else {
        await shareTrackFile(file, document: document);
      }
      if (!mounted) return;
      if (save || Platform.isWindows) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.tr(save ? 'File saved' : 'File copied'))));
      }
      Navigator.pop(context);
    } catch (e) {
      if (mounted && token == generation) {
        setState(
          () => error = e is FormatException
              ? e.message
              : context.tr('Export failed. Check the file and free space, then retry.'),
        );
      }
    } finally {
      if (mounted && token == generation) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = song;
    final theme = Theme.of(context);
    final desktop = Platform.isWindows;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(context.tr('Share track'), style: theme.textTheme.titleLarge)),
                const CloseButton(),
              ],
            ),
            if (error != null) Text(error!, style: TextStyle(color: theme.colorScheme.error)),
            if (t == null && error == null) const LinearProgressIndicator(),
            if (t != null)
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: t.art == null
                            ? const Icon(Icons.music_note)
                            : ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: Image.memory(t.art!, width: 46, height: 46, fit: BoxFit.cover, cacheWidth: 120),
                              ),
                        title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      SegmentedButton<_Type>(
                        showSelectedIcon: false,
                        expandedInsets: EdgeInsets.zero,
                        segments: [
                          for (final value in _Type.values)
                            ButtonSegment(value: value, label: Text(['MP3', 'RESO', 'MP4'][value.index])),
                        ],
                        selected: {type},
                        onSelectionChanged: busy
                            ? null
                            : (set) => setState(() {
                                type = set.first;
                                lastVideo = null;
                                error = null;
                              }),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        context.tr(
                          [
                            'Audio for any music player',
                            'Opens with artwork and lyrics in Resonance',
                            'Create a video with artwork or lyrics',
                          ][type.index],
                        ),
                        style: theme.textTheme.bodySmall,
                      ),
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(context.tr('Include effects and cuts')),
                        subtitle: t.summary.isEmpty ? null : Text(t.summary),
                        value: edits,
                        onChanged: busy
                            ? null
                            : (v) => setState(() {
                                lastVideo = null;
                                edits = v!;
                              }),
                      ),
                      if (type == _Type.reso && edits)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            DropdownButton<Mix>(
                              isExpanded: true,
                              value: packageMix,
                              items: [
                                for (final item in [Mix.locked, Mix.editable, Mix.rendered])
                                  DropdownMenuItem(
                                    value: item,
                                    child: Text(
                                      context.tr(switch (item) {
                                        Mix.locked => 'Locked until saved',
                                        Mix.editable => 'Editable mix',
                                        _ => 'Rendered mix',
                                      }),
                                    ),
                                  ),
                              ],
                              onChanged: busy ? null : (value) => setState(() => packageMix = value!),
                            ),
                            Text(
                              context.tr(
                                packageMix == Mix.rendered
                                    ? 'Only the finished mix is shared.'
                                    : 'Includes the complete original, even removed sections.',
                              ),
                            ),
                          ],
                        ),
                      if (!edits && (t.snapshot.cut != null || !t.snapshot.range.isFull))
                        Text(
                          context.tr('Includes the complete original, even removed sections.'),
                          style: TextStyle(color: theme.colorScheme.primary),
                        ),
                      if (type != _Type.mp3) ...[
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(context.tr(type == _Type.video ? 'Show lyrics' : 'Include lyrics')),
                          subtitle: Text(
                            t.lyrics == null
                                ? context.tr('Choose lyrics')
                                : context.tr(
                                    ['Word-synced', 'Line-synced', 'Plain lyrics'][t.lyrics!.timingQuality.index],
                                  ),
                          ),
                          value: lyrics,
                          onChanged: busy
                              ? null
                              : (v) {
                                  if (t.lyrics == null) {
                                    chooseLyrics(t);
                                  } else {
                                    setState(() {
                                      lastVideo = null;
                                      lyrics = v!;
                                    });
                                  }
                                },
                        ),
                        TextButton(
                          onPressed: busy ? null : () => chooseLyrics(t),
                          child: Text(context.tr('Choose lyrics')),
                        ),
                      ],
                      if (lastVideo != null && type == _Type.video)
                        TextButton.icon(
                          onPressed: () => setState(() => lastVideo = null),
                          icon: const Icon(Icons.edit_outlined),
                          label: Text(context.tr('Edit video')),
                        ),
                      if (desktop && type == _Type.mp3)
                        TextButton(
                          onPressed: busy ? null : () => submit(original: true),
                          child: Text(context.tr('Copy original file')),
                        ),
                      if (!desktop && type == _Type.reso)
                        TextButton(
                          onPressed: busy ? null : () => submit(document: true),
                          child: Text(context.tr('Share as document')),
                        ),
                    ],
                  ),
                ),
              ),
            if (busy) ...[
              const LinearProgressIndicator(),
              TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr('Cancel'))),
            ] else if (t != null)
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 10,
                children: [
                  OutlinedButton(
                    onPressed: () => submit(save: true),
                    child: Text(context.tr(type == _Type.video ? 'Create and save' : 'Save as…')),
                  ),
                  FilledButton(
                    onPressed: submit,
                    child: Text(
                      context.tr(
                        type == _Type.video
                            ? 'Continue'
                            : desktop
                            ? 'Copy file'
                            : 'Share',
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
