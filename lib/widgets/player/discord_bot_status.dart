import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../services/discord_bot/controller.dart';
import '../../services/discord_bot/protocol.dart';

String discordProblemText(BuildContext context, DiscordProblem problem) {
  final message = switch (problem.code) {
    'ORIGIN' => 'Enter the HTTPS address from /pair without a path.',
    'CODE_FORMAT' => 'Enter the 12-character code from /pair.',
    'INVALID_CODE' => 'That pairing code is invalid, expired or already used. Run /pair again.',
    'PAIR_RESPONSE' =>
      'Pairing could not be confirmed. Run /unpair to revoke any orphaned link, then run /pair for a new code.',
    'INVALID_TOKEN' ||
    'SESSION_CHANGED' => 'The Discord link has changed. Reopen Play in Discord or pair again in Settings.',
    'FORBIDDEN' => 'Check that you and the bot are still members of this server.',
    'VOICE_PERMISSION' => 'The bot needs permission to view, connect to and speak in this channel.',
    'REQUEST_NOT_FOUND' => 'The bot has no receipt for this request, or the receipt has expired.',
    'NOT_IN_VOICE' => 'Join a voice channel and check again.',
    'VOICE_CHANGED' => 'Your voice channel changed. Check again and confirm the new destination.',
    'CHANNEL_BUSY' => 'The bot is already playing in another voice channel.',
    'CHANNEL_FULL' => 'This voice channel is full. Free a spot or join another channel.',
    'UNSUPPORTED_CHANNEL' => 'Join a regular server voice channel.',
    'KEY_REUSED' => 'This request ID was used with a different submission. Check its status.',
    'IN_PROGRESS' => 'The bot is still processing this submission.',
    'LENGTH_REQUIRED' ||
    'INVALID_REQUEST' ||
    'UNSUPPORTED_TYPE' => 'The bot rejected the request format. Check that the bot supports resobot.v1.',
    'INVALID_URL' || 'UNSUPPORTED_SOURCE' => 'Choose a supported public track link or a local audio file.',
    'TOO_LARGE' => 'This submission exceeds the bot’s size limit. MP3 uploads can be up to 64 MiB.',
    'INVALID_AUDIO' => 'The bot could not read this MP3. Try a different audio file.',
    'RATE_LIMITED' || 'WAIT' => 'Too many requests. Wait before trying again.',
    'QUEUE_FULL' => 'The Discord queue is full. Wait before trying again.',
    'SOURCE_UNAVAILABLE' => 'The bot could not play this source. Try another track or send a local copy.',
    'VOICE_FAILED' => 'The bot lost access to the voice channel. Check the channel and try again.',
    'PLAYBACK_FAILED' => 'Discord playback failed. Try sending the track again.',
    'BOT_RESTARTED' => 'The bot restarted during playback. You can send the track again.',
    'NETWORK' => 'Could not reach the Discord bot. Check your connection and the bot address.',
    'INTERNAL_ERROR' || 'UNAVAILABLE' => 'The Discord bot is temporarily unavailable. Try again shortly.',
    'SERVICE' => 'The service returned an unexpected response. Check that it supports resobot.v1.',
    'CANCELLED' => 'Cancelled.',
    'UNCERTAIN' => 'The bot may already have received this track. Check status before sending again.',
    'PENDING' || 'BUSY' => 'A Discord operation is already in progress.',
    'STORAGE' => 'Could not access the Discord link in secure storage.',
    'STORAGE_CLEAR' => 'Could not remove the saved Discord link. Try forgetting it again.',
    'PAIR_STORAGE' => 'Could not save the Discord link. Run /unpair to revoke it, then pair again.',
    'MISSING_FILE' => 'The local audio file is missing.',
    'LOCKED' => 'Add this track to a playlist to unlock it before sending.',
    'DRAFT' => 'Save or discard the Studio draft before sending.',
    'SOURCE_CHANGED' => 'The audio file changed. Reopen Play in Discord and try again.',
    'RENDER' => 'Could not prepare this audio as an MP3.',
    _ => 'The Discord operation could not be completed.',
  };
  return context.tr(message);
}

String discordReceiptText(BuildContext context, DiscordReceipt receipt) => switch (receipt.state) {
  DiscordQueueState.queued => context.tr('Queued in {0} · #{1}', [receipt.voice.name, receipt.position!]),
  DiscordQueueState.preparing => context.tr('Preparing in {0}', [receipt.voice.name]),
  DiscordQueueState.playing => context.tr('Playing in {0}', [receipt.voice.name]),
  DiscordQueueState.finished => context.tr('Finished'),
  DiscordQueueState.skipped => context.tr('Skipped or stopped'),
  DiscordQueueState.failed => discordProblemText(context, DiscordProblem(receipt.failure!)),
};

/// Watches the current route and pauses receipt polling when it is obscured.
mixin DiscordStatusVisibility<T extends StatefulWidget> on State<T> {
  DiscordBotController get discordController;
  final Object statusView = Object();
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        discordController.setForeground(state == AppLifecycleState.resumed);
      },
    );
    final state = WidgetsBinding.instance.lifecycleState;
    discordController.setForeground(state == null || state == AppLifecycleState.resumed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isCurrent = ModalRoute.isCurrentOf(context) ?? true;
    if (!isCurrent) discordController.setVisible(statusView, false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && isCurrent) discordController.setVisible(statusView, true);
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    discordController.setVisible(statusView, false);
    super.dispose();
  }
}
