import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/storage/file_service.dart';
import '../../l10n/app_strings.dart';
import 'playlist_artwork.dart';

typedef PlaylistDestination = ({int? number, String? newName});

Future<PlaylistDestination?> showPlaylistDestinationPicker(
  BuildContext context, {
  required Map<int, String> names,
  required Map<int, List<String>> artworkTracks,
  String? containsTrack,
  String? description,
}) {
  final picker = _Destinations(names, artworkTracks, containsTrack, description);
  if (Platform.isWindows) {
    return showDialog<PlaylistDestination>(
      context: context,
      builder: (_) => Dialog(child: SizedBox(width: 410, height: 460, child: picker)),
    );
  }
  return showModalBottomSheet<PlaylistDestination>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(heightFactor: .72, child: picker),
    ),
  );
}

class _Destinations extends StatefulWidget {
  final Map<int, String> names;
  final Map<int, List<String>> tracks;
  final String? path, description;
  const _Destinations(this.names, this.tracks, this.path, this.description);
  @override
  State<_Destinations> createState() => _DestinationsState();
}

class _DestinationsState extends State<_Destinations> {
  String query = '';
  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(context.tr('Add to playlist'), style: Theme.of(context).textTheme.titleLarge)),
              CloseButton(onPressed: () => Navigator.pop(context)),
            ],
          ),
          if (widget.description case final description?) Text(description),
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
                  onTap: () => Navigator.pop<PlaylistDestination>(context, (
                    number: null,
                    newName: query.isEmpty ? context.tr('New playlist') : query,
                  )),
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
                      onTap: () => Navigator.pop<PlaylistDestination>(context, (number: e.key, newName: null)),
                    ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
