import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import '../../core/audio/audio_service.dart';
import '../../screens/settings/download_storage_screen.dart';
import '../../services/download/download_preferences.dart';
import '../../services/download/native_download_package.dart';
import '../../services/metadata_cache_service.dart';
import '../../services/track_file_sharing.dart';
import 'package:resonance/models/download_transfer_progress.dart';
import 'package:resonance/l10n/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:resonance/widgets/common/track_link_menu.dart';
import 'package:resonance/models/download_queue_entry.dart';
import 'package:resonance/services/download/download_queue_controller.dart';
import 'package:resonance/core/youtube/youtube_access_models.dart';
import 'package:resonance/screens/settings/youtube_access_screen.dart';

class DownloadQueuePanel extends StatelessWidget {
  final DownloadQueueController controller;
  final bool compact;

  const DownloadQueuePanel({super.key, required this.controller, this.compact = false});

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final entries = controller.entries;
      final waiting = entries.where((entry) => entry.status == DownloadQueueStatus.queued).toList();
      final groups = <String, List<DownloadQueueEntry>>{
        'Active': entries.where((entry) => entry.status == DownloadQueueStatus.downloading).toList(),
        'Waiting': waiting,
        'Failed or cancelled': entries
            .where((entry) => [DownloadQueueStatus.failed, DownloadQueueStatus.cancelled].contains(entry.status))
            .toList(),
        'Completed': entries.where((entry) => entry.status == DownloadQueueStatus.completed).toList(),
      };
      final rows = <Object>[
        for (final group in groups.entries)
          if (group.value.isNotEmpty) ...[group.key, ...group.value],
      ];
      if (compact) {
        final active = entries.where((entry) => entry.status == DownloadQueueStatus.downloading).firstOrNull;
        return Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: ListTile(
            dense: true,
            leading: Icon(active == null ? Icons.download_done_rounded : Icons.downloading_rounded),
            title: Text(
              active?.track.title ?? context.tr("{0} downloads waiting", [controller.pendingCount]),
              maxLines: 1,
            ),
            subtitle: active == null ? null : LinearProgressIndicator(value: (active.progress / 100).clamp(0, 1)),
            trailing: const Icon(Icons.keyboard_arrow_up_rounded),
          ),
        );
      }
      return Column(
        children: [
          ListTile(
            title: Text(context.tr("Download queue")),
            subtitle: Text(
              context.tr(
                controller.paused
                    ? (controller.isWorking ? 'Pausing after this track' : 'Queue paused')
                    : '{0} remaining',
                [controller.pendingCount],
              ),
            ),
            trailing: PopupMenuButton<String>(
              tooltip: context.tr('Queue options'),
              onSelected: (value) {
                if (value == 'storage') {
                  Navigator.push<void>(context, MaterialPageRoute(builder: (_) => const DownloadStorageScreen()));
                } else if (value == 'quality') {
                  _quality(context);
                } else if (value == 'all') {
                  controller.clearAll();
                } else {
                  controller.clearFinished();
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: 'quality', child: Text(context.tr('Download quality'))),
                PopupMenuItem(value: 'storage', child: Text(context.tr('Download storage'))),
                PopupMenuItem(value: 'finished', child: Text(context.tr('Clear finished'))),
                PopupMenuItem(value: 'all', child: Text(context.tr('Cancel and clear queue'))),
              ],
            ),
          ),
          Wrap(
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: () => controller.setPaused(!controller.paused),
                icon: Icon(controller.paused ? Icons.play_arrow : Icons.pause),
                label: Text(context.tr(controller.paused ? 'Resume queue' : 'Pause queue')),
              ),
              TextButton.icon(
                onPressed: entries.any((entry) => entry.status == DownloadQueueStatus.failed)
                    ? controller.retryFailed
                    : null,
                icon: const Icon(Icons.refresh),
                label: Text(context.tr('Retry failed')),
              ),
            ],
          ),
          SwitchListTile.adaptive(
            dense: true,
            title: Text(context.tr('Queue downloads')),
            subtitle: Text(context.tr('Add downloads without waiting on the current page')),
            value: controller.queueMode,
            onChanged: controller.setQueueMode,
          ),
          const Divider(height: 1),
          Expanded(
            child: entries.isEmpty
                ? Center(child: Text(context.tr("Queued downloads will appear here")))
                : ReorderableListView.builder(
                    buildDefaultDragHandles: false,
                    itemCount: rows.length,
                    onReorder: (from, to) {
                      final entry = rows[from];
                      if (entry is! DownloadQueueEntry || entry.status != DownloadQueueStatus.queued) return;
                      final position = rows
                          .take(to)
                          .whereType<DownloadQueueEntry>()
                          .where(
                            (candidate) => candidate.id != entry.id && candidate.status == DownloadQueueStatus.queued,
                          )
                          .length;
                      controller.moveWaiting(entry.id, position);
                    },
                    itemBuilder: (context, index) {
                      final row = rows[index];
                      if (row is String) return ListTile(key: ValueKey(row), dense: true, title: Text(context.tr(row)));
                      final entry = row as DownloadQueueEntry;
                      final failed = entry.status == DownloadQueueStatus.failed;
                      final stopped = failed || entry.status == DownloadQueueStatus.cancelled;
                      final pending =
                          entry.status == DownloadQueueStatus.downloading || entry.status == DownloadQueueStatus.queued;
                      final accessFailure =
                          entry.failureKind == YoutubeFailureKind.verificationRequired ||
                          entry.failureKind == YoutubeFailureKind.sessionRejected ||
                          entry.failureKind == YoutubeFailureKind.browserProfileMissing ||
                          entry.failureKind == YoutubeFailureKind.browserCookiesLocked ||
                          entry.failureKind == YoutubeFailureKind.browserDecryptionFailed;
                      return ListTile(
                        key: ValueKey(entry.id),
                        leading: entry.status == DownloadQueueStatus.queued
                            ? ReorderableDelayedDragStartListener(index: index, child: const Icon(Icons.drag_handle))
                            : _statusIcon(entry.status),
                        title: Text(entry.track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              failed
                                  ? (entry.error == null
                                        ? context.tr("Download failed")
                                        : context.trRendered(entry.error!))
                                  : context.trRendered(entry.statusText),
                              maxLines: failed ? null : 2,
                            ),
                            if (entry.status == DownloadQueueStatus.downloading && entry.transfer != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  [
                                    entry.transfer!.sizeLabel,
                                    if (entry.transfer!.bytesPerSecond != null)
                                      '${DownloadTransferProgress.formatBytes(entry.transfer!.bytesPerSecond!)}/s',
                                    if (entry.transfer!.etaSeconds != null)
                                      context.tr('{0} remaining', [_eta(entry.transfer!.etaSeconds!)]),
                                  ].where((part) => part.isNotEmpty).join(' · '),
                                  key: const Key('download-transfer-details'),
                                  textDirection: TextDirection.ltr,
                                  textAlign: Directionality.of(context) == TextDirection.rtl
                                      ? TextAlign.right
                                      : TextAlign.left,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                            if (failed && entry.attempts > 1)
                              Text(
                                context.tr('Stopped after {0} attempts. Retry when you are ready.', [entry.attempts]),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            if (entry.status == DownloadQueueStatus.downloading)
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: LinearProgressIndicator(
                                  value: entry.progress > 0 ? (entry.progress / 100).clamp(0, 1) : null,
                                ),
                              ),
                            if (entry.status == DownloadQueueStatus.completed && entry.localPath != null)
                              Text(p.extension(entry.localPath!).replaceFirst('.', '').toUpperCase()),
                          ],
                        ),
                        trailing: stopped
                            ? Wrap(
                                spacing: 2,
                                children: [
                                  TrackLinkMenu(trackId: entry.track.url),
                                  if (accessFailure)
                                    IconButton(
                                      tooltip: context.tr("Fix access"),
                                      icon: const Icon(Icons.verified_user_outlined),
                                      onPressed: () => Navigator.push<void>(
                                        context,
                                        MaterialPageRoute<void>(
                                          builder: (_) => YoutubeAccessScreen(sourceUrl: entry.track.url),
                                        ),
                                      ),
                                    ),
                                  IconButton(
                                    tooltip: context.tr("Retry"),
                                    icon: const Icon(Icons.refresh_rounded),
                                    onPressed: () => controller.retry(entry.id),
                                  ),
                                ],
                              )
                            : pending
                            ? Wrap(
                                spacing: 2,
                                children: [
                                  if (entry.status == DownloadQueueStatus.queued && waiting.firstOrNull?.id != entry.id)
                                    IconButton(
                                      icon: const Icon(Icons.vertical_align_top),
                                      tooltip: context.tr('Move to front'),
                                      onPressed: () => controller.moveWaiting(entry.id, 0),
                                    ),
                                  IconButton(
                                    tooltip: context.tr('Cancel download'),
                                    onPressed: () => controller.cancel(entry.id),
                                    icon: const Icon(Icons.close_rounded),
                                  ),
                                ],
                              )
                            : entry.localPath != null
                            ? PopupMenuButton<String>(
                                onSelected: (action) => _completed(context, entry, action),
                                itemBuilder: (_) => [
                                  PopupMenuItem(value: 'open', child: Text(context.tr('Open'))),
                                  PopupMenuItem(
                                    value: 'reveal',
                                    child: Text(context.tr(Platform.isWindows ? 'Show in folder' : 'Share')),
                                  ),
                                ],
                              )
                            : TrackLinkMenu(trackId: entry.track.url),
                      );
                    },
                  ),
          ),
        ],
      );
    },
  );

  Future<void> _quality(BuildContext context) async {
    final current = await DownloadPreferences.quality();
    if (!context.mounted) return;
    final selected = await showDialog<AudioDownloadQuality>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(context.tr('Download quality')),
        children: [
          for (final quality in AudioDownloadQuality.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, quality),
              child: ListTile(
                title: Text(context.tr(quality == AudioDownloadQuality.best ? 'Best available' : 'Economical')),
                subtitle: quality == AudioDownloadQuality.economical
                    ? Text(context.tr('Prefer smaller source audio when available.'))
                    : null,
                trailing: quality == current ? const Icon(Icons.check) : null,
              ),
            ),
        ],
      ),
    );
    if (selected != null) await DownloadPreferences.setQuality(selected);
  }

  Future<void> _completed(BuildContext context, DownloadQueueEntry entry, String action) async {
    final path = entry.localPath!;
    try {
      if (!await File(path).exists()) throw StateError('File is missing.');
      if (!context.mounted) return;
      if (action == 'open') {
        final meta = await MetadataCacheService.get(path);
        if (!context.mounted) return;
        final handler = context.read<PlayerHandler>();
        await handler.loadTrack(
          path,
          meta?.title ?? entry.track.title,
          meta?.artist ?? entry.track.artist,
          standalone: true,
        );
      } else {
        final archive = await NativeDownloadPackage.archiveFor(path);
        final file = archive != null && await archive.exists() ? archive : File(path);
        if (Platform.isWindows) {
          await Process.start('explorer.exe', ['/select,${file.path}'], mode: ProcessStartMode.detached);
        } else {
          final staged = await prepareTrackShareFile(entry.track.title, p.extension(file.path));
          await file.copy(staged.path);
          await shareTrackFile(staged, document: true);
        }
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('Could not open the download.'))));
      }
    }
  }

  String _eta(int seconds) {
    if (seconds < 60) return '${seconds}s';
    if (seconds < 3600) return '${seconds ~/ 60}m ${seconds % 60}s';
    return '${seconds ~/ 3600}h ${(seconds % 3600) ~/ 60}m';
  }

  Widget _statusIcon(DownloadQueueStatus status) => switch (status) {
    DownloadQueueStatus.queued => const Icon(Icons.schedule_rounded),
    DownloadQueueStatus.downloading => const SizedBox.square(
      dimension: 22,
      child: CircularProgressIndicator(strokeWidth: 2.5),
    ),
    DownloadQueueStatus.completed => const Icon(Icons.check_circle_rounded, color: Colors.green),
    DownloadQueueStatus.cancelled => const Icon(Icons.block_rounded),
    DownloadQueueStatus.failed => const Icon(Icons.error_rounded, color: Colors.redAccent),
  };
}

/// The root overlay makes the same queue reachable from every listening tab.
Future<void> showDownloadQueue(BuildContext context, {DownloadQueueController? controller}) {
  final queue = controller ?? DownloadQueueController.instance;
  if (Theme.of(context).platform == TargetPlatform.windows) {
    double width = 470;
    return showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          final size = MediaQuery.sizeOf(context);
          return Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Material(
              elevation: 12,
              child: SizedBox(
                width: width.clamp(280, (size.width - 20).clamp(280, 750)),
                height: size.height * .92,
                child: Row(
                  children: [
                    MouseRegion(
                      cursor: SystemMouseCursors.resizeColumn,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragUpdate: (details) => setState(
                          () => width =
                              (width +
                                      (Directionality.of(context) == TextDirection.ltr
                                          ? -details.delta.dx
                                          : details.delta.dx))
                                  .clamp(280, 750),
                        ),
                        child: const SizedBox(width: 10, child: Center(child: VerticalDivider(width: 2))),
                      ),
                    ),
                    Expanded(
                      child: Column(
                        children: [
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: IconButton(
                              tooltip: context.tr('Close'),
                              onPressed: () => Navigator.pop(context),
                              icon: const Icon(Icons.close),
                            ),
                          ),
                          Expanded(child: DownloadQueuePanel(controller: queue)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => SizedBox(
      height: MediaQuery.sizeOf(context).height * .90,
      child: DownloadQueuePanel(controller: queue),
    ),
  );
}
