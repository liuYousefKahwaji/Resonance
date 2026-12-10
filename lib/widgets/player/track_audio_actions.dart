import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/audio/audio_service.dart';
import '../../l10n/app_strings.dart';
import '../../services/track_file_sharing.dart';
import '../common/resonance_dialog.dart';

enum TrackAudioAction { apply, share }

Future<void> showTrackAudioAction(
  BuildContext context,
  PlayerHandler handler,
  String path,
  String title,
  TrackAudioAction action,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final applied = await showResonanceDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _TrackAudioDialog(handler: handler, path: path, title: title, action: action),
  );
  if (!context.mounted || applied != true) return;
  if (action == TrackAudioAction.share) {
    if (Platform.isWindows) messenger.showSnackBar(SnackBar(content: Text(context.tr('Audio file copied.'))));
    return;
  }
  final restored = context.tr('Previous audio and settings restored.');
  final undoFailed = context.tr('Could not undo the audio edit.');
  messenger.showSnackBar(
    SnackBar(
      content: Text(context.tr('Applied edits to the audio file.')),
      action: SnackBarAction(
        label: context.tr('Undo'),
        onPressed: () async {
          try {
            await handler.undoTrackAudio(path);
            if (messenger.mounted) messenger.showSnackBar(SnackBar(content: Text(restored)));
          } catch (_) {
            if (messenger.mounted) messenger.showSnackBar(SnackBar(content: Text(undoFailed)));
          }
        },
      ),
    ),
  );
}

class _TrackAudioDialog extends StatefulWidget {
  const _TrackAudioDialog({required this.handler, required this.path, required this.title, required this.action});

  final PlayerHandler handler;
  final String path;
  final String title;
  final TrackAudioAction action;

  @override
  State<_TrackAudioDialog> createState() => _TrackAudioDialogState();
}

class _TrackAudioDialogState extends State<_TrackAudioDialog> {
  late final _canUndo = widget.action == TrackAudioAction.apply
      ? widget.handler.canUndoTrackAudio(widget.path)
      : Future.value(false);
  bool _busy = false;
  bool _includeEdits = false;
  String? _error;

  Future<void> _run({bool undo = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (undo) {
        await widget.handler.undoTrackAudio(widget.path);
      } else if (widget.action == TrackAudioAction.apply) {
        await widget.handler.applyTrackAudioToFile(widget.path);
      } else {
        final file = await widget.handler.exportTrackForSharing(widget.path, widget.title, includeEdits: _includeEdits);
        await shareTrackFile(file);
      }
      if (mounted) Navigator.pop(context, !undo);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is StateError ? error.message.toString() : error.toString();
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final apply = widget.action == TrackAudioAction.apply;
    final shareLabel = Platform.isWindows ? 'Copy audio file' : 'Share audio file';
    return PopScope(
      canPop: !_busy,
      child: ResonanceDialog(
        title: Text(context.tr(apply ? 'Apply effects to file' : shareLabel)),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 12),
              if (apply)
                Text(
                  context.tr(
                    'Replace the audio with its saved cuts, transitions, and effects. Resonance keeps an Undo copy.',
                  ),
                )
              else
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.tr('Include cuts and playback effects')),
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _includeEdits,
                  onChanged: _busy ? null : (value) => setState(() => _includeEdits = value ?? false),
                ),
              if (_busy) const Padding(padding: EdgeInsets.only(top: 16), child: LinearProgressIndicator()),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    context.tr(_error!),
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          if (apply)
            FutureBuilder<bool>(
              future: _canUndo,
              builder: (context, snapshot) => snapshot.data == true
                  ? TextButton(
                      onPressed: _busy ? null : () => _run(undo: true),
                      child: Text(context.tr('Undo file edit')),
                    )
                  : const SizedBox.shrink(),
            ),
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: Text(context.tr('Cancel'))),
          FilledButton(
            onPressed: _busy || (apply && !widget.handler.canApplyTrackAudio(widget.path)) ? null : () => _run(),
            child: Text(
              context.tr(
                apply
                    ? 'Apply'
                    : Platform.isWindows
                    ? 'Copy file'
                    : 'Share',
              ),
            ),
          ),
        ],
      ),
    );
  }
}
