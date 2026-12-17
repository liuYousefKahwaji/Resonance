import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/audio/audio_service.dart';
import '../../core/storage/file_service.dart';
import '../../l10n/app_strings.dart';
import '../../models/download_queue_entry.dart';
import '../../models/download_transfer_progress.dart';
import '../../services/download/download_queue_controller.dart';
import '../../services/download/native_download_package.dart';
import '../../services/reso_package.dart';

class DownloadStorageScreen extends StatefulWidget {
  const DownloadStorageScreen({super.key});

  @override
  State<DownloadStorageScreen> createState() => _DownloadStorageScreenState();
}

class _DownloadStorageScreenState extends State<DownloadStorageScreen> {
  late var _scan = _inspect();

  Future<({Map<String, int> sizes, List<({String path, String keeper})> duplicates})> _inspect() async {
    final prefs = await SharedPreferences.getInstance();
    final configured = prefs.getString('download_directory');
    final root = configured != null && configured != 'Default App Folder'
        ? configured
        : (await (Platform.isWindows ? getDownloadsDirectory() : getExternalStorageDirectory()))?.path ??
              (await getApplicationDocumentsDirectory()).path;
    final sizes = <String, int>{};
    final audio = <String>{};
    final completed = DownloadQueueController.instance.entries
        .where((entry) => entry.status == DownloadQueueStatus.completed)
        .map((entry) => entry.localPath)
        .nonNulls
        .toSet();
    final handler = context.read<PlayerHandler>();
    final files = FileService();
    final support = await getApplicationSupportDirectory();
    final temporary = await getTemporaryDirectory();
    for (final directory in [
      Directory(root),
      Directory(p.join(support.path, 'Saved tracks')),
      Directory(p.join(support.path, 'Studio drafts')),
      Directory(p.join(temporary.path, 'resonance_share')),
    ]) {
      if (!await directory.exists()) continue;
      await for (final entity in directory.list(recursive: true, followLinks: false)) {
        if (entity is! File || !audio.add(entity.path)) continue;
        final ext = p.extension(entity.path).toLowerCase();
        final category = switch (ext) {
          '.reso' => 'RESO archives',
          '.mp3' ||
          '.m4a' ||
          '.webm' ||
          '.opus' ||
          '.ogg' ||
          '.wav' ||
          '.flac' ||
          '.aac' => NativeDownloadPackage.manages(entity.path) ? 'RESO playback audio' : 'Standard audio',
          '.json' when p.isWithin(p.join(support.path, 'Studio drafts'), entity.path) => 'Studio drafts',
          _ => null,
        };
        if (category != null) {
          try {
            sizes.update(category, (n) => n + entity.statSync().size, ifAbsent: () => entity.statSync().size);
          } on FileSystemException {
            // A download may have moved between listing and inspection.
          }
        }
      }
    }
    final duplicates = <({String path, String keeper})>[];
    final groups = <int, List<String>>{};
    final editable = <String>{};
    for (final path in completed) {
      if (NativeDownloadPackage.manages(path) || handler.isEdition(path) || !await File(path).exists()) continue;
      groups.putIfAbsent(await File(path).length(), () => []).add(path);
      final recipe = await handler.savedTrackRecipe(path);
      if (!recipe.range.isFull ||
          recipe.cut != null ||
          recipe.adjustments.regions.isNotEmpty ||
          recipe.adjustments != neutralRecipe.adjustments ||
          await handler.canUndoTrackAudio(path)) {
        editable.add(path);
      }
    }
    for (final group in groups.values.where((paths) => paths.length > 1)) {
      final keepers = <String, String>{};
      for (final path in group) {
        final hash = await digestFile(File(path));
        final keeper = keepers.putIfAbsent(hash, () => path);
        if (keeper != path && !editable.contains(path) && await files.findPlaylistContaining(path) == null) {
          duplicates.add((path: path, keeper: keeper));
        }
      }
    }
    return (sizes: sizes, duplicates: duplicates);
  }

  Future<void> _remove(String path, String keeper) async {
    final handler = context.read<PlayerHandler>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Remove unreferenced duplicate?')),
        content: Text(p.basename(path)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(context.tr('Remove'))),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final source = File(path), retained = File(keeper);
      if (!await retained.exists() ||
          !await source.exists() ||
          await FileSystemEntity.identical(path, keeper) ||
          await digestFile(source) != await digestFile(retained) ||
          (await handler.playbackQueueSnapshot()).upcoming.any((item) => item.id == path) ||
          handler.mediaItem.value?.id == path ||
          await FileService().findPlaylistContaining(path) != null) {
        throw StateError('This file is now in use or has changed.');
      }
      final recipe = await handler.savedTrackRecipe(path);
      if (!recipe.range.isFull ||
          recipe.cut != null ||
          recipe.adjustments.regions.isNotEmpty ||
          recipe.adjustments != neutralRecipe.adjustments ||
          await handler.canUndoTrackAudio(path)) {
        throw StateError('This file now has edits.');
      }
      await source.delete();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    }
    if (mounted) setState(() => _scan = _inspect());
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.tr('Download storage')),
      actions: [
        IconButton(
          tooltip: context.tr('Refresh'),
          onPressed: () => setState(() => _scan = _inspect()),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: FutureBuilder(
      future: _scan,
      builder: (context, snapshot) {
        final data = snapshot.data;
        if (snapshot.hasError) return Center(child: Text(context.tr('Could not inspect storage.')));
        if (data == null) return const Center(child: CircularProgressIndicator());
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            for (final entry in data.sizes.entries)
              ListTile(
                title: Text(context.tr(entry.key)),
                trailing: Text(DownloadTransferProgress.formatBytes(entry.value)),
              ),
            const Divider(),
            ListTile(title: Text(context.tr('Unreferenced duplicate downloads'))),
            if (data.duplicates.isEmpty) ListTile(subtitle: Text(context.tr('No removable duplicates found.'))),
            for (final item in data.duplicates)
              ListTile(
                title: Text(p.basename(item.path)),
                subtitle: Text(item.path),
                trailing: IconButton(
                  tooltip: context.tr('Remove'),
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _remove(item.path, item.keeper),
                ),
              ),
          ],
        );
      },
    ),
  );
}
