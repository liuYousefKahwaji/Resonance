import 'share_composer.dart';

import 'package:flutter/material.dart';

import '../../core/audio/audio_service.dart';
import '../../l10n/app_strings.dart';

import '../common/resonance_dialog.dart';

enum TrackAudioAction { apply, share }

Future<void> showTrackAudioAction(
  BuildContext context,
  PlayerHandler handler,
  String path,
  String title,
  TrackAudioAction action,
) async {
  if (action == TrackAudioAction.share) return showShareComposer(context, handler, path, title);
  final messenger = ScaffoldMessenger.of(context);
  final applied = await showResonanceDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _TrackAudioDialog(handler: handler, path: path, title: title),
  );
  if (!context.mounted || applied != true) return;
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
  const _TrackAudioDialog({required this.handler, required this.path, required this.title});

  final PlayerHandler handler;
  final String path;
  final String title;

  @override
  State<_TrackAudioDialog> createState() => _TrackAudioDialogState();
}

class _TrackAudioDialogState extends State<_TrackAudioDialog> {
  late final _canUndo = widget.handler.canUndoTrackAudio(widget.path);
  bool _busy = false;

  String? _error;

  Future<void> _run({bool undo = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (undo) {
        await widget.handler.undoTrackAudio(widget.path);
      } else {
        await widget.handler.applyTrackAudioToFile(widget.path);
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
    return PopScope(
      canPop: !_busy,
      child: ResonanceDialog(
        title: Text(context.tr('Apply effects to file')),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 12),

              Text(
                context.tr(
                  'Replace the audio with its saved cuts, transitions, and effects. Resonance keeps an Undo copy.',
                ),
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
            onPressed: _busy || !widget.handler.canApplyTrackAudio(widget.path) ? null : () => _run(),
            child: Text(context.tr('Apply')),
          ),
        ],
      ),
    );
  }
}
