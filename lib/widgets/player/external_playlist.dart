import 'dart:io';
import 'package:flutter/material.dart';
import '../../core/audio/audio_service.dart';
import '../../core/storage/file_service.dart';
import '../../services/external_open.dart';
import '../../l10n/app_strings.dart';
import '../library/playlist_artwork.dart';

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
      final picker = _Destinations(names, tracks, path);
      final choice = Platform.isWindows
          ? await showDialog<String>(
              context: context,
              builder: (_) => Dialog(child: SizedBox(width: 410, height: 460, child: picker)),
            )
          : await showModalBottomSheet<String>(
              context: context,
              isScrollControlled: true,
              useSafeArea: true,
              builder: (ctx) => SizedBox(height: MediaQuery.sizeOf(ctx).height * .72, child: picker),
            );
      if (choice == null || !mounted || w.path != widget.path) return;
      final number = choice.startsWith('+') ? await files.createNextPlaylist(activate: false) : int.parse(choice);
      if (choice.startsWith('+')) await files.renamePlaylist(number, choice.substring(1));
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

class _Destinations extends StatefulWidget {
  final Map<int, String> names;
  final Map<int, List<String>> tracks;
  final String path;
  const _Destinations(this.names, this.tracks, this.path);
  @override
  State<_Destinations> createState() => _DestinationsState();
}

class _DestinationsState extends State<_Destinations> {
  String query = '';
  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.fromLTRB(16, 12, 16, MediaQuery.viewInsetsOf(context).bottom + 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(context.tr('Add to playlist'), style: Theme.of(context).textTheme.titleLarge)),
              CloseButton(onPressed: () => Navigator.pop(context)),
            ],
          ),
          Text(context.tr('A copy will be saved in Resonance.')),
          TextField(
            maxLength: FileService.maxPlaylistNameLength,
            decoration: InputDecoration(
              counterText: '',
              hintText: context.tr('Search or name a new playlist'),
              prefixIcon: const Icon(Icons.search),
            ),
            onChanged: (s) => setState(() => query = s.trim()),
          ),
          Expanded(
            child: ListView(
              children: [
                ListTile(
                  leading: const Icon(Icons.add),
                  title: Text('${context.tr('New playlist')}${query.isEmpty ? '' : ' · $query'}'),
                  onTap: () => Navigator.pop(context, '+${query.isEmpty ? context.tr('New playlist') : query}'),
                ),
                for (final e in widget.names.entries)
                  if (e.value.toLowerCase().contains(query.toLowerCase()))
                    ListTile(
                      leading: SizedBox.square(
                        dimension: 44,
                        child: PlaylistArtwork(tracks: widget.tracks[e.key]!, favorite: false),
                      ),
                      title: Text(e.value, maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: widget.tracks[e.key]!.contains(widget.path) ? const Icon(Icons.check) : null,
                      onTap: () => Navigator.pop(context, e.key.toString()),
                    ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
