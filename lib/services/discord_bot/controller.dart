import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'protocol.dart';
import 'transport.dart';

abstract interface class DiscordLinkStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> clear();
}

class SecureDiscordLinkStore implements DiscordLinkStore {
  static const _key = 'resobot.link.v1';
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(storageNamespace: 'resobot_private_v1', resetOnError: false),
  );

  @override
  Future<String?> read() => _storage.read(key: _key);
  @override
  Future<void> write(String value) => _storage.write(key: _key, value: value);
  @override
  Future<void> clear() => _storage.delete(key: _key);
}

typedef DiscordExport = Future<File> Function(DiscordCancellation cancel);

enum DiscordSendPhase { rendering, sending, checking }

class _Submission {
  const _Submission(this.owner, this.ref, this.voice, this.body, this.previous);
  final Object owner;
  final DiscordRequestRef ref;
  final DiscordVoice voice;
  final DiscordBody body;
  final DiscordRequestRef? previous;
}

class DiscordBotController extends ChangeNotifier {
  DiscordBotController({
    DiscordTransport? transport,
    DiscordLinkStore? store,
    DateTime Function()? clock,
    String Function()? requestId,
    Future<void> Function(Duration)? delay,
    String? platform,
  }) : _transport = transport ?? DiscordTransport(),
       _store = store ?? SecureDiscordLinkStore(),
       _clock = clock ?? DateTime.now,
       _requestId = requestId ?? newDiscordRequestId,
       _delay = delay ?? Future<void>.delayed,
       _platform = platform ?? (Platform.isWindows ? 'windows' : 'android');

  final DiscordTransport _transport;
  final DiscordLinkStore _store;
  final DateTime Function() _clock;
  final String Function() _requestId;
  final Future<void> Function(Duration) _delay;
  final String _platform;

  DiscordSession? _session;
  DiscordSession? get session => _session;
  DiscordVoice? voice;
  DiscordReceipt? receipt;
  DiscordProblem? statusProblem;
  DiscordSendPhase? phase;
  int sent = 0, total = 0;
  DateTime? _retryAt;
  Timer? _retryTimer;
  bool get coolingDown => _retryAt?.isAfter(_clock()) ?? false;
  int? get retrySeconds => coolingDown ? (_retryAt!.difference(_clock()).inMilliseconds / 1000).ceil() : null;

  Future<void>? _restore;
  DiscordCancellation? _operation, _poll, _recovery;
  Object? _owner;
  bool get busy => _operation != null;
  bool isSendingFor(Object owner) => identical(_owner, owner);
  bool _disposed = false;
  bool _foreground = true;
  int _generation = 0;
  Timer? _pollTimer;
  final _visible = <Object>{};
  _Submission? _pending;
  final _closing = <Object>{};

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> restore() => _restore ??= _restoreLink().catchError((Object error, StackTrace stack) {
    _restore = null;
    Error.throwWithStackTrace(error, stack);
  });

  Future<void> _restoreLink() async {
    try {
      final saved = await _store.read();
      if (!_disposed && saved != null) _session = DiscordSession.restore(saved);
    } catch (_) {
      throw const DiscordProblem('STORAGE');
    }
    _changed();
  }

  void _validateGeneration(int generation) {
    if (_disposed || _generation != generation) throw const DiscordProblem('CANCELLED');
  }

  Future<T> _run<T>(Future<T> Function(DiscordCancellation cancel) action, {Object? owner}) async {
    if (_disposed || busy) throw const DiscordProblem('BUSY');
    final cancel = DiscordCancellation();
    _operation = cancel;
    _owner = owner;
    _stopPoll();
    _changed();
    try {
      return await action(cancel);
    } on DiscordProblem catch (e) {
      _cooldown(e);
      rethrow;
    } finally {
      _operation = null;
      _owner = null;
      phase = null;
      _changed();
      _schedulePoll();
    }
  }

  void _cooldown(DiscordProblem e) {
    final hold = e.retryAfter;
    if (hold == null) return;
    _retryAt = _clock().add(hold);
    _retryTimer?.cancel();
    _retryTimer = Timer(hold, _changed);
  }

  Future<void> pair(String address, String code) => _run((cancel) async {
    await restore();
    if (_session != null) throw const DiscordProblem('BUSY');
    if (coolingDown) throw const DiscordProblem('WAIT');
    final paired = await _transport.pair(parseDiscordOrigin(address), code, _platform, cancel);
    try {
      cancel.check();
      await _store.write(paired.encode());
    } catch (_) {
      try {
        await _transport.disconnect(paired, DiscordCancellation());
      } catch (_) {
        // The user can revoke an orphaned link using /unpair.
      }
      throw const DiscordProblem('PAIR_STORAGE');
    }
    if (_disposed) return;
    _generation++;
    _session = paired;
    statusProblem = null;
    _changed();
  });

  Future<void> refreshLink() => _run((cancel) async {
    await restore();
    final session = _session;
    if (session == null) return;
    final generation = _generation;
    voice = null;
    _changed();
    try {
      final info = await _transport.link(session, cancel);
      cancel.check();
      _validateGeneration(generation);
      _session = session.withIdentity(info.identity);
      voice = info.voice;
      _changed();
    } on DiscordProblem catch (e) {
      await _handleAuth(e, generation);
      rethrow;
    }
  });

  Future<void> disconnect({bool forget = false}) => _run((cancel) async {
    await restore();
    final session = _session;
    if (session == null && !forget) return;
    if (!forget && session != null) await _transport.disconnect(session, cancel);
    await _clearSession();
  });

  Future<void> _write(DiscordSession updated) async {
    try {
      await _store.write(updated.encode());
    } catch (_) {
      throw const DiscordProblem('STORAGE');
    }
    if (!_disposed) _session = updated;
  }

  Future<void> _clearSession() async {
    _generation++;
    _session = null;
    voice = null;
    receipt = null;
    statusProblem = null;
    _retryAt = null;
    _retryTimer?.cancel();
    await _releasePending();
    try {
      await _store.clear();
    } catch (_) {
      // Block restoration against this controller until it can clear the record.
      throw const DiscordProblem('STORAGE_CLEAR');
    } finally {
      _changed();
    }
  }

  Future<void> _handleAuth(DiscordProblem e, int generation) async {
    _validateGeneration(generation);
    if (e.code == 'INVALID_TOKEN') await _clearSession();
  }

  bool canRetry(Object owner) {
    final pending = _pending;
    return pending != null &&
        identical(pending.owner, owner) &&
        !busy &&
        !coolingDown &&
        receipt?.requestId != pending.ref.id &&
        !_clock().toUtc().isBefore(pending.ref.created) &&
        _clock().toUtc().difference(pending.ref.created) < const Duration(hours: 24);
  }

  bool hasPending(Object owner) => identical(_pending?.owner, owner);

  Future<void> submit({
    required Object owner,
    required DiscordVoice destination,
    required DiscordSession confirmedSession,
    String? publicLink,
    DiscordExport? export,
    bool acceptUncertainty = false,
  }) => _run((cancel) async {
    final session = _session;
    if (session == null || session.token != confirmedSession.token || session.origin != confirmedSession.origin) {
      throw const DiscordProblem('SESSION_CHANGED');
    }
    if (coolingDown) throw const DiscordProblem('WAIT');
    if (_pending != null) throw const DiscordProblem('PENDING');
    if ((session.latest?.uncertain ?? false) && receipt?.requestId != session.latest?.id && !acceptUncertainty) {
      throw const DiscordProblem('UNCERTAIN');
    }
    final generation = _generation;
    final ref = DiscordRequestRef(_requestId(), _clock().toUtc());
    File? temp;
    try {
      final DiscordBody body;
      if (export != null) {
        phase = DiscordSendPhase.rendering;
        _changed();
        temp = await export(cancel);
        cancel.check();
        body = DiscordBody.mp3(temp, await temp.stat());
      } else {
        final url = publicLink == null ? null : discordPublicLink(publicLink);
        if (url == null) throw const DiscordProblem('INVALID_URL');
        body = DiscordBody.link(url);
      }
      await body.verify();
      cancel.check();
      _validateGeneration(generation);
      await _write(session.withLatest(ref));
      _pending = _Submission(owner, ref, destination, body, session.latest);
      temp = null;
      receipt = null;
      statusProblem = null;
      await _send(cancel, generation);
    } finally {
      if (temp != null) await _deleteTemp(temp);
      if (_closing.remove(owner)) await _releasePending();
    }
  }, owner: owner);

  Future<void> retry(Object owner) {
    if (!canRetry(owner)) return Future.error(const DiscordProblem('PENDING'));
    return _run((cancel) async {
      try {
        await _send(cancel, _generation, replay: true);
      } finally {
        if (_closing.remove(owner)) await _releasePending();
      }
    }, owner: owner);
  }

  Future<void> _send(DiscordCancellation cancel, int generation, {bool replay = false}) async {
    final pending = _pending!;
    final session = _session!;
    phase = DiscordSendPhase.sending;
    sent = 0;
    total = pending.body.length;
    statusProblem = null;
    _changed();
    DiscordReceipt? accepted;
    try {
      accepted = await _transport.enqueue(
        session,
        pending.ref.id,
        pending.voice,
        pending.body,
        cancel,
        progress: (sentBytes, totalBytes) {
          sent = sentBytes;
          _changed();
        },
      );
    } on DiscordProblem catch (e) {
      await _handleAuth(e, generation);
      if (!e.ambiguous) {
        if (!replay || e.status != 429) await _releasePending();
        if (_session != null) {
          // A rejected replay may leave the outcome of the original POST unresolved.
          if (!replay && e.code != 'KEY_REUSED') await _write(session.withLatest(pending.previous));
          if (e.code == 'VOICE_CHANGED' || e.code == 'NOT_IN_VOICE') voice = null;
        }
        rethrow;
      }
      phase = DiscordSendPhase.checking;
      _changed();
      try {
        accepted = await _reconcile(session, pending.ref, generation, allowHiddenFirstCheck: true);
      } on DiscordProblem catch (lookupError) {
        if (lookupError.code == 'INVALID_TOKEN' || lookupError.code == 'STORAGE_CLEAR') rethrow;
        statusProblem = lookupError;
        _cooldown(lookupError);
        if (lookupError.code != 'REQUEST_NOT_FOUND' &&
            lookupError.code != 'IN_PROGRESS' &&
            lookupError.code != 'CANCELLED') {
          rethrow;
        }
      }
      if (accepted == null) throw const DiscordProblem('UNCERTAIN');
    }
    try {
      await _accept(accepted, generation);
    } finally {
      await _releasePending();
    }
  }

  Future<void> _accept(DiscordReceipt accepted, int generation) async {
    _validateGeneration(generation);
    final session = _session!;
    final ref = session.latest!;
    if (accepted.requestId != ref.id) throw const DiscordProblem('SERVICE');
    receipt = accepted;
    statusProblem = null;
    _changed();
    if (ref.uncertain) {
      await _write(session.withLatest(DiscordRequestRef(ref.id, ref.created, uncertain: false)));
    }
  }

  Future<DiscordReceipt> _reconcile(
    DiscordSession session,
    DiscordRequestRef ref,
    int generation, {
    bool allowHiddenFirstCheck = false,
  }) async {
    final cancel = DiscordCancellation();
    _recovery = cancel;
    try {
      final waits = [
        0,
        if (ref.uncertain) ...[2, 5, 10],
      ];
      for (final seconds in waits) {
        if (!allowHiddenFirstCheck || seconds > 0) {
          if (!_watching) throw const DiscordProblem('CANCELLED');
        }
        if (seconds > 0) {
          final interrupted = Completer<void>();
          final unsubscribe = cancel.listen(() => interrupted.complete());
          try {
            await Future.any([_delay(Duration(seconds: seconds)), interrupted.future]);
          } finally {
            unsubscribe();
          }
        }
        cancel.check();
        _validateGeneration(generation);
        try {
          final result = await _transport.lookup(session, ref.id, cancel);
          cancel.check();
          return result;
        } on DiscordProblem catch (e) {
          await _handleAuth(e, generation);
          if (seconds == waits.last || (e.code != 'REQUEST_NOT_FOUND' && e.code != 'IN_PROGRESS')) rethrow;
        }
      }
      throw const DiscordProblem('SERVICE');
    } finally {
      if (identical(_recovery, cancel)) _recovery = null;
    }
  }

  Future<void> checkStatus() => _run((_) async {
    await restore();
    final session = _session;
    final ref = session?.latest;
    if (session == null || ref == null) return;
    final generation = _generation;
    statusProblem = null;
    try {
      final result = await _reconcile(session, ref, generation, allowHiddenFirstCheck: true);
      await _accept(result, generation);
      await _releasePending();
    } on DiscordProblem catch (e) {
      if (e.code != 'INVALID_TOKEN' && e.code != 'CANCELLED') statusProblem = e;
      rethrow;
    }
  });

  bool get _watching => !_disposed && _foreground && _visible.isNotEmpty;

  void setVisible(Object owner, bool visible) {
    if (_disposed) return;
    if (visible) {
      if (_visible.add(owner)) _schedulePoll(immediate: true);
    } else {
      _visible.remove(owner);
      if (!_watching) {
        _stopPoll();
        _recovery?.cancel();
      }
    }
  }

  void setForeground(bool value) {
    if (_foreground == value) return;
    _foreground = value;
    if (_watching) {
      _schedulePoll(immediate: true);
    } else {
      _stopPoll();
      _recovery?.cancel();
    }
  }

  void _stopPoll() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _poll?.cancel();
    _poll = null;
  }

  void _schedulePoll({bool immediate = false}) {
    _pollTimer?.cancel();
    if (!_watching || busy || _poll != null || _session?.latest == null || (!immediate && receipt?.terminal == true)) {
      return;
    }
    if (!immediate && receipt == null) return;
    final interval = Duration(seconds: receipt?.state == DiscordQueueState.playing ? 15 : 3);
    _pollTimer = Timer(immediate ? Duration.zero : interval, _pollOnce);
  }

  Future<void> _pollOnce() async {
    if (!_watching || busy || _poll != null) return;
    final session = _session;
    final ref = session?.latest;
    if (session == null || ref == null) return;
    final generation = _generation;
    final cancel = DiscordCancellation();
    _poll = cancel;
    try {
      final latest = await _transport.lookup(session, ref.id, cancel);
      cancel.check();
      _validateGeneration(generation);
      if (ref.uncertain) {
        _poll = null;
        await _run((_) async {
          try {
            await _accept(latest, generation);
          } on DiscordProblem catch (error) {
            statusProblem = error;
          } finally {
            await _releasePending();
          }
        });
      } else {
        receipt = latest;
        statusProblem = null;
      }
    } on DiscordProblem catch (e) {
      if (!identical(_poll, cancel) || _generation != generation) return;
      if (e.code == 'INVALID_TOKEN') {
        _poll = null;
        try {
          await _run((_) => _handleAuth(e, generation));
        } on DiscordProblem catch (clearError) {
          statusProblem = clearError;
        }
        return;
      }
      statusProblem = e;
      _cooldown(e);
    } finally {
      if (identical(_poll, cancel)) {
        _poll = null;
        _changed();
        _schedulePoll();
      }
    }
  }

  void cancelSend(Object owner) {
    if (identical(_owner, owner)) {
      _operation?.cancel();
      if (phase == DiscordSendPhase.checking) _recovery?.cancel();
    }
  }

  void closeSubmission(Object owner) {
    if (identical(_owner, owner)) {
      _closing.add(owner);
      cancelSend(owner);
    } else if (hasPending(owner)) {
      unawaited(_releasePending());
    }
  }

  Future<void> _releasePending() async {
    final file = _pending?.body.file;
    _pending = null;
    if (file != null) await _deleteTemp(file);
    _changed();
  }

  static Future<void> _deleteTemp(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // The existing share cache also expires abandoned exports.
    }
    try {
      await file.parent.delete();
    } on FileSystemException {
      // Only remove the operation-specific directory if empty.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _stopPoll();
    _retryTimer?.cancel();
    _operation?.cancel();
    _recovery?.cancel();
    if (_owner case final owner?) {
      _closing.add(owner);
    } else {
      unawaited(_releasePending());
    }
    super.dispose();
  }
}
