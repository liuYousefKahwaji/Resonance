import 'package:flutter/material.dart';
import '../../core/audio/audio_service.dart';
import '../../core/storage/file_service.dart';
import '../../services/external_open.dart';
import '../../l10n/app_strings.dart';
import '../library/playlist_destination_picker.dart';

class ExternalPlaylistBar extends StatefulWidget {
  final PlayerHandler handler;
  final String path, title, artist;
  const ExternalPlaylistBar({
    super.key,
    required this.handler,
    required this.path,
    required this.title,
    required this.artist,
  });
  @override
  State<ExternalPlaylistBar> createState() => _ExternalPlaylistBarState();
}

class _ExternalPlaylistBarState extends State<ExternalPlaylistBar> {
  bool busy = false;
  Future<void> pick() async {
    final w = widget;
    final files = FileService();
    setState(() => busy = true);
    try {
      final names = await files.getPlaylistNames()
        ..remove(FileService.favoritesPlaylistNumber);
      final path = await ExternalTrack.destination(w.handler, w.path, w.title, w.artist);
      final tracks = {for (final n in names.keys) n: await files.readPlaylistTracks(n)};
      if (!mounted || w.path != widget.path) return;
      final choice = await showPlaylistDestinationPicker(
        context,
        names: names,
        artworkTracks: tracks,
        containsTrack: path,
        description: context.tr('A copy will be saved in Resonance.'),
      );
      if (choice == null || !mounted || w.path != widget.path) return;
      final number = choice.number ?? await files.createNextPlaylist(activate: false);
      if (choice.newName case final name?) await files.renamePlaylist(number, name);
      final added = await ExternalTrack.adopt(w.handler, w.path, w.title, w.artist, number);
      final name = (await files.getPlaylistNames())[number] ?? '';
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${context.tr(added ? 'Added to playlist' : 'Already in playlist')} · $name')),
        );
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      if (widget.handler.canReturnToQueue)
        IconButton(
          onPressed: widget.handler.returnToQueue,
          icon: const Icon(Icons.undo),
          tooltip: context.tr('Return to queue'),
        ),
      Flexible(
        child: FilledButton.tonalIcon(
          onPressed: busy ? null : pick,
          icon: busy
              ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.playlist_add),
          label: Text(context.tr('Add to playlist'), overflow: TextOverflow.ellipsis),
        ),
      ),
    ],
  );
}
