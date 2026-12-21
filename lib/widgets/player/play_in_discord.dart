import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/audio/audio_service.dart';
import '../../l10n/app_strings.dart';
import '../../models/youtube_track.dart';
import '../../screens/settings/discord_bot_screen.dart';
import '../../services/discord_bot/controller.dart';
import '../../services/discord_bot/protocol.dart';
import '../../services/discord_bot/transport.dart';
import '../../services/reso_package.dart';
import '../../services/share_track.dart';
import '../../services/studio_library_data.dart';
import '../common/resonance_dialog.dart';
import 'discord_bot_status.dart';

bool discordActionAvailable(BuildContext context) =>
    (Platform.isWindows || Platform.isAndroid) && context.read<DiscordBotController?>() != null;

const discordMenuAction = 'resobot-play';

PopupMenuItem<String> discordMenuItem(BuildContext context) =>
    PopupMenuItem(value: discordMenuAction, child: Text(context.tr('Play in Discord')));

Future<void> playYoutubeInDiscord(BuildContext context, YoutubeTrack track) =>
    playInDiscord(context, track.url, track.title, artist: track.artist, youtubeResult: track);

Future<void> playInDiscord(
  BuildContext context,
  String trackId,
  String title, {
  String? artist,
  YoutubeTrack? youtubeResult,
}) async {
  final controller = context.read<DiscordBotController?>();
  if (controller == null) return;
  final uri = Uri.tryParse(trackId);
  final handler = context.read<PlayerHandler?>();
  final local =
      youtubeResult == null && (uri == null || !uri.hasScheme || uri.scheme == 'file' || p.isAbsolute(trackId));
  final path = local && uri?.isScheme('file') == true ? uri!.toFilePath() : trackId;
  final publicLink = local ? null : discordPublicLink(trackId, result: youtubeResult);
  if (!local && publicLink == null) {
    await showDialog<void>(
      context: context,
      builder: (context) => ResonanceDialog(
        title: Text(context.tr('Play in Discord')),
        content: Text(context.tr('This stream cannot be sent as a link. Download a local copy, then send its audio.')),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr('Close')))],
      ),
    );
    return;
  }

  try {
    await controller.restore();
    if (!context.mounted) return;
    if (controller.session == null) {
      await Navigator.of(
        context,
      ).push<void>(MaterialPageRoute(builder: (_) => DiscordBotScreen(controller: controller, returnAfterPair: true)));
    }
    if (!context.mounted || controller.session == null) return;
    final panel = _DiscordConfirmation(
      controller: controller,
      title: title,
      artist: artist,
      publicLink: publicLink,
      export: !local || handler == null
          ? null
          : (edited, cancel) async {
              try {
                if (handler.isLockedMix(path)) throw const DiscordProblem('LOCKED');
                if (!await File(path).exists()) throw const DiscordProblem('MISSING_FILE');
                if (await (await StudioLibraryData.draftFile(path)).exists()) throw const DiscordProblem('DRAFT');
                if (!edited &&
                    p.extension(path).toLowerCase() == '.mp3' &&
                    await File(path).length() > discordUploadLimit) {
                  throw const DiscordProblem('TOO_LARGE');
                }
                cancel.check();
                final song = await ShareTrack.load(handler, path, title, loadPresentation: false);
                final unlisten = cancel.listen(song.cancellation.cancel);
                try {
                  return await song.export(
                    package: false,
                    mix: edited ? Mix.rendered : Mix.original,
                    includeLyrics: false,
                  );
                } on StateError catch (e) {
                  if (e.message == 'The source changed. Reopen Share track.') {
                    throw const DiscordProblem('SOURCE_CHANGED');
                  }
                  rethrow;
                } finally {
                  unlisten();
                }
              } on DiscordProblem {
                rethrow;
              } catch (_) {
                cancel.check();
                throw const DiscordProblem('RENDER');
              }
            },
      localBlock: !local
          ? null
          : handler == null
          ? 'RENDER'
          : handler.isLockedMix(path)
          ? 'LOCKED'
          : null,
    );
    if (Platform.isWindows) {
      await showDialog<void>(
        context: context,
        builder: (_) => Dialog(child: SizedBox(width: 500, child: panel)),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) => panel,
      );
    }
  } on DiscordProblem catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(discordProblemText(context, e))));
    }
  }
}

typedef _AudioExport = Future<File> Function(bool edited, DiscordCancellation cancel);

class _DiscordConfirmation extends StatefulWidget {
  const _DiscordConfirmation({
    required this.controller,
    required this.title,
    this.artist,
    this.publicLink,
    this.export,
    this.localBlock,
  });
  final DiscordBotController controller;
  final String title;
  final String? artist, publicLink, localBlock;
  final _AudioExport? export;

  @override
  State<_DiscordConfirmation> createState() => _DiscordConfirmationState();
}

class _DiscordConfirmationState extends State<_DiscordConfirmation> with DiscordStatusVisibility {
  @override
  DiscordBotController get discordController => widget.controller;
  final _owner = Object();
  DiscordSession? _session;
  DiscordVoice? _voice;
  DiscordProblem? _problem;
  bool _loading = true;
  bool _includeEdits = false;
  String? _attemptRef;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_confirmDestination());
    });
  }

  Future<void> _confirmDestination() async {
    setState(() {
      _loading = true;
      _problem = null;
      _voice = null;
      _session = null;
    });
    try {
      await discordController.refreshLink();
      if (mounted) {
        setState(() {
          _session = discordController.session;
          _voice = discordController.voice;
        });
      }
    } on DiscordProblem catch (e) {
      if (mounted) setState(() => _problem = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _send({bool retry = false}) async {
    if (discordController.busy || _loading) return;
    final session = _session;
    final voice = _voice;
    if (session == null || voice == null) return;
    var acceptUncertainty = false;
    if (!retry &&
        (discordController.session?.latest?.uncertain ?? false) &&
        discordController.receipt?.requestId != discordController.session?.latest?.id) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (context) => ResonanceDialog(
          title: Text(context.tr('Send a new submission?')),
          content: Text(context.tr('The previous request may already be queued. Sending again can add a duplicate.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.tr('Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(context.tr('Send anyway'))),
          ],
        ),
      );
      if (!mounted || proceed != true || discordController.busy) return;
      acceptUncertainty = true;
    }

    final previousRef = discordController.session?.latest?.id;
    setState(() => _problem = null);
    try {
      final export = widget.export;
      final edited = _includeEdits;
      if (retry) {
        await discordController.retry(_owner);
      } else {
        await discordController.submit(
          owner: _owner,
          destination: voice,
          confirmedSession: session,
          publicLink: widget.publicLink,
          export: export == null ? null : (cancel) => export(edited, cancel),
          acceptUncertainty: acceptUncertainty,
        );
      }
    } on DiscordProblem catch (e) {
      if (!mounted) return;
      setState(() {
        _problem = e;
        if (e.code == 'VOICE_CHANGED' || e.code == 'NOT_IN_VOICE' || e.code == 'SESSION_CHANGED') _voice = null;
      });
    } finally {
      final latest = discordController.session?.latest?.id;
      if (mounted && latest != null && (retry || latest != previousRef)) setState(() => _attemptRef = latest);
    }
  }

  Future<void> _checkStatus() async {
    setState(() => _problem = null);
    try {
      await discordController.checkStatus();
    } on DiscordProblem catch (e) {
      if (mounted) setState(() => _problem = e);
    }
  }

  @override
  void dispose() {
    discordController.closeSubmission(_owner);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: discordController,
      builder: (context, _) {
        final controller = discordController;
        final busy = _loading || controller.busy;
        final pending = controller.hasPending(_owner);
        final session = controller.session;
        final phase = controller.isSendingFor(_owner) ? controller.phase : null;
        final receipt = _attemptRef == controller.receipt?.requestId ? controller.receipt : null;
        final accepted = receipt != null;
        final problem = accepted ? controller.statusProblem : _problem ?? (pending ? controller.statusProblem : null);
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(context.tr('Play in Discord'), style: theme.textTheme.headlineSmall),
                const SizedBox(height: 12),
                Text(widget.title, style: theme.textTheme.titleMedium, maxLines: 3, overflow: TextOverflow.ellipsis),
                if (widget.artist?.isNotEmpty == true)
                  Text(widget.artist!, maxLines: 2, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 12),
                if (session != null) Text(context.tr('Server: {0}', [session.identity.guildName])),
                if ((receipt?.voice ?? _voice) case final voice?)
                  Text(context.tr('Voice channel: {0}', [voice.name]))
                else if (!_loading && session != null && problem == null)
                  Text(context.tr('Join a voice channel and check again.')),
                const SizedBox(height: 8),
                Text(context.tr(widget.publicLink != null ? 'Send public link' : 'Upload MP3')),
                if (widget.export != null) ...[
                  Text(
                    context.tr('Audio is uploaded to the paired host. MP3s can include embedded tags and artwork.'),
                    style: theme.textTheme.bodySmall,
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _includeEdits,
                    onChanged: busy || pending || accepted || widget.localBlock != null
                        ? null
                        : (value) => setState(() => _includeEdits = value ?? false),
                    title: Text(context.tr('Include cuts and effects')),
                  ),
                ],
                if (widget.localBlock case final block?)
                  Text(
                    discordProblemText(context, DiscordProblem(block)),
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                if (busy) ...[
                  const SizedBox(height: 12),
                  LinearProgressIndicator(
                    value: phase == DiscordSendPhase.sending && controller.total > 0
                        ? controller.sent / controller.total
                        : null,
                  ),
                  if (phase != null)
                    Text(switch (phase) {
                      DiscordSendPhase.rendering => context.tr('Preparing MP3…'),
                      DiscordSendPhase.sending => context.tr('Sending {0} / {1} bytes…', [
                        controller.sent,
                        controller.total,
                      ]),
                      DiscordSendPhase.checking => context.tr('Checking whether the bot received the track…'),
                    }),
                ],
                if (receipt != null) ...[
                  const SizedBox(height: 12),
                  Text(discordReceiptText(context, receipt), style: theme.textTheme.titleSmall),
                ],
                if (problem != null) ...[
                  const SizedBox(height: 12),
                  Text(discordProblemText(context, problem), style: TextStyle(color: theme.colorScheme.error)),
                ],
                if (controller.coolingDown)
                  Text(context.tr('Wait {0} seconds before retrying.', [controller.retrySeconds!])),
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr('Close'))),
                    if (phase == DiscordSendPhase.rendering || phase == DiscordSendPhase.sending)
                      OutlinedButton(
                        onPressed: () => controller.cancelSend(_owner),
                        child: Text(context.tr('Cancel submission')),
                      ),
                    if (session != null && _voice == null && !accepted)
                      OutlinedButton(
                        onPressed: busy ? null : _confirmDestination,
                        child: Text(context.tr('Check again')),
                      ),
                    if (session?.latest != null && (pending || accepted || session!.latest!.uncertain))
                      OutlinedButton(onPressed: busy ? null : _checkStatus, child: Text(context.tr('Check status'))),
                    if (pending)
                      FilledButton(
                        onPressed: controller.canRetry(_owner) ? () => _send(retry: true) : null,
                        child: Text(context.tr('Retry same submission')),
                      )
                    else if (receipt?.terminal == true)
                      FilledButton(
                        onPressed: busy || session == null
                            ? null
                            : () {
                                _attemptRef = null;
                                _confirmDestination();
                              },
                        child: Text(context.tr('Play again')),
                      )
                    else if (!accepted)
                      FilledButton(
                        onPressed:
                            busy ||
                                _voice == null ||
                                session == null ||
                                controller.coolingDown ||
                                widget.localBlock != null
                            ? null
                            : _send,
                        child: Text(context.tr('Send')),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
