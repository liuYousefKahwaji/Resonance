import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import '../../services/discord_bot/controller.dart';
import '../../services/discord_bot/protocol.dart';
import '../../widgets/player/discord_bot_status.dart';

class DiscordBotScreen extends StatefulWidget {
  const DiscordBotScreen({super.key, required this.controller, this.returnAfterPair = false});
  final DiscordBotController controller;
  final bool returnAfterPair;

  @override
  State<DiscordBotScreen> createState() => _DiscordBotScreenState();
}

class _DiscordBotScreenState extends State<DiscordBotScreen> with DiscordStatusVisibility {
  @override
  DiscordBotController get discordController => widget.controller;
  final _address = TextEditingController();
  final _code = TextEditingController();
  DiscordProblem? _problem;
  bool _loading = true;
  bool _disconnectFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load());
    });
  }

  Future<void> _load() async {
    await _perform(() async {
      await discordController.restore();
      if (discordController.session != null) await discordController.refreshLink();
    });
    if (mounted) setState(() => _loading = false);
  }

  Future<bool> _perform(Future<void> Function() action, {bool disconnecting = false}) async {
    setState(() {
      _problem = null;
      _disconnectFailed = false;
    });
    try {
      await action();
      return true;
    } on DiscordProblem catch (e) {
      if (mounted) {
        setState(() {
          _problem = e;
          _disconnectFailed = disconnecting;
        });
      }
      return false;
    }
  }

  Future<void> _connect() async {
    if (_loading || discordController.busy || discordController.coolingDown) return;
    final code = _code.text;
    _code.clear();
    final success = await _perform(() async {
      try {
        await discordController.pair(_address.text, code);
      } on DiscordProblem catch (e) {
        if (e.ambiguous) throw const DiscordProblem('PAIR_RESPONSE');
        rethrow;
      }
    });
    if (!mounted || !success) return;
    if (widget.returnAfterPair) {
      Navigator.of(context).pop();
    } else {
      await _perform(discordController.refreshLink);
    }
  }

  @override
  void dispose() {
    _address.dispose();
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('Discord Bot'))),
      body: ListenableBuilder(
        listenable: discordController,
        builder: (context, _) {
          final controller = discordController;
          final session = controller.session;
          final receipt = controller.receipt;
          final problem = _problem ?? controller.statusProblem;
          final busy = _loading || controller.busy;
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: ListView(
                padding: const EdgeInsets.all(24),
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  if (busy) const LinearProgressIndicator(),
                  if (problem != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(discordProblemText(context, problem), style: TextStyle(color: colors.error)),
                    ),
                  if (controller.coolingDown)
                    Text(context.tr('Wait {0} seconds before retrying.', [controller.retrySeconds!])),
                  if (!_loading && session == null && !_disconnectFailed) ...[
                    Text(context.tr('Run /pair in your Discord server, then enter the address and five-minute code.')),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _address,
                      enabled: !busy,
                      textDirection: TextDirection.ltr,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: context.tr('Bot address'),
                        hintText: 'https://music.example.org',
                      ),
                      textInputAction: TextInputAction.next,
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _code,
                      enabled: !busy,
                      textDirection: TextDirection.ltr,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      textCapitalization: TextCapitalization.characters,
                      decoration: InputDecoration(labelText: context.tr('Pairing code')),
                      onSubmitted: (_) => _connect(),
                    ),
                    const SizedBox(height: 16),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FilledButton(
                        onPressed: busy || controller.coolingDown ? null : _connect,
                        child: Text(context.tr('Connect')),
                      ),
                    ),
                  ],
                  if (session != null) ...[
                    Text(session.identity.guildName, style: Theme.of(context).textTheme.headlineSmall),
                    const SizedBox(height: 4),
                    Text(session.origin.toString(), textDirection: TextDirection.ltr),
                    const SizedBox(height: 12),
                    Text(switch (controller.voice) {
                      final voice? => context.tr('Voice channel: {0}', [voice.name]),
                      null => context.tr('Join a voice channel and check again.'),
                    }),
                    if (session.latest != null) ...[
                      const SizedBox(height: 20),
                      Text(context.tr('Last Discord submission'), style: Theme.of(context).textTheme.titleMedium),
                      if (receipt != null)
                        Text(discordReceiptText(context, receipt))
                      else
                        Text(
                          context.tr(
                            session.latest!.uncertain
                                ? 'The bot may already have received this track. Check status before sending again.'
                                : 'Check status to see the latest queue result.',
                          ),
                        ),
                      if (receipt?.terminal == true)
                        Text(context.tr('Use Play in Discord on the track to send it again.')),
                    ],
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        OutlinedButton(
                          onPressed: busy ? null : () => _perform(controller.refreshLink),
                          child: Text(context.tr('Refresh')),
                        ),
                        if (session.latest != null)
                          OutlinedButton(
                            onPressed: busy ? null : () => _perform(controller.checkStatus),
                            child: Text(context.tr('Check status')),
                          ),
                        OutlinedButton(
                          onPressed: busy ? null : () => _perform(controller.disconnect, disconnecting: true),
                          child: Text(context.tr(_disconnectFailed ? 'Retry disconnect' : 'Disconnect')),
                        ),
                      ],
                    ),
                  ],
                  if (_disconnectFailed) ...[
                    const SizedBox(height: 12),
                    Text(context.tr('Run /unpair in Discord to revoke the link on the server if you forget it here.')),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        onPressed: busy
                            ? null
                            : () => _perform(() => controller.disconnect(forget: true), disconnecting: true),
                        child: Text(context.tr('Forget on this device')),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
