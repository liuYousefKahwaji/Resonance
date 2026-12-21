import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'protocol.dart';

class DiscordCancellation {
  bool _cancelled = false;
  final _listeners = <void Function()>{};
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in _listeners.toList()) {
      listener();
    }
    _listeners.clear();
  }

  void check() {
    if (_cancelled) throw const DiscordProblem('CANCELLED');
  }

  void Function() listen(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
    return () => _listeners.remove(listener);
  }
}

class DiscordBody {
  DiscordBody.link(String url) : _bytes = utf8.encode(jsonEncode({'url': url})), file = null, _stamp = null;
  DiscordBody.mp3(File audio, FileStat stamp) : _bytes = null, file = audio, _stamp = stamp;
  final List<int>? _bytes;
  final File? file;
  final FileStat? _stamp;
  int get length => _bytes?.length ?? _stamp!.size;
  String get type => file == null ? 'application/json' : 'audio/mpeg';

  Future<void> verify() async {
    if (length < 1) throw const DiscordProblem('INVALID_AUDIO');
    if (file == null) return;
    if (length > discordUploadLimit) throw const DiscordProblem('TOO_LARGE');
    final now = await file!.stat();
    if (now.type != FileSystemEntityType.file || now.size != length || now.modified != _stamp!.modified) {
      throw const DiscordProblem('SOURCE_CHANGED');
    }
  }

  Stream<List<int>> open() => file?.openRead() ?? Stream.value(_bytes!);
}

class DiscordTransport {
  DiscordTransport({HttpClient Function()? clientFactory})
    : _clientFactory = clientFactory ?? HttpClient.new,
      _loopback = null;

  /// An injected destination for host tests. The stored logical origin is still HTTPS.
  DiscordTransport.loopbackForTest(int port, {HttpClient Function()? clientFactory})
    : _loopback = Uri(scheme: 'http', host: '127.0.0.1', port: port),
      _clientFactory = clientFactory ?? HttpClient.new;

  final Uri? _loopback;
  final HttpClient Function() _clientFactory;

  Future<DiscordSession> pair(Uri origin, String code, String platform, DiscordCancellation cancel) async {
    final json = await _request(
      'POST',
      origin,
      '/pair',
      {201},
      cancel,
      json: utf8.encode(jsonEncode({'code': normalizeDiscordCode(code), 'platform': platform})),
    );
    return DiscordSession.paired(origin, json);
  }

  Future<DiscordLinkInfo> link(DiscordSession session, DiscordCancellation cancel) async {
    final info = DiscordLinkInfo.parse(await _request('GET', session.origin, '/link', {200}, cancel, session: session));
    if (!session.identity.matches(info.identity)) throw const DiscordProblem('SERVICE');
    return info;
  }

  Future<void> disconnect(DiscordSession session, DiscordCancellation cancel) async {
    try {
      await _request('DELETE', session.origin, '/link', {204}, cancel, session: session);
    } on DiscordProblem catch (e) {
      if (e.status != 401) rethrow;
    }
  }

  Future<DiscordReceipt> lookup(DiscordSession session, String id, DiscordCancellation cancel) async {
    if (!validRequestId(id)) throw const DiscordProblem('SERVICE');
    return DiscordReceipt.parse(
      await _request('GET', session.origin, '/queue/$id', {200}, cancel, session: session),
      id,
    );
  }

  Future<DiscordReceipt> enqueue(
    DiscordSession session,
    String id,
    DiscordVoice voice,
    DiscordBody body,
    DiscordCancellation cancel, {
    required void Function(int, int) progress,
  }) async {
    if (!validRequestId(id)) throw const DiscordProblem('SERVICE');
    await body.verify();
    final receipt = DiscordReceipt.parse(
      await _request(
        'POST',
        session.origin,
        '/queue',
        {200, 201},
        cancel,
        session: session,
        id: id,
        voice: voice,
        body: body,
        progress: progress,
      ),
      id,
    );
    if (receipt.voice.id != voice.id) throw const DiscordProblem('SERVICE');
    return receipt;
  }

  Future<Map<String, dynamic>> _request(
    String method,
    Uri origin,
    String path,
    Set<int> success,
    DiscordCancellation cancel, {
    DiscordSession? session,
    List<int>? json,
    String? id,
    DiscordVoice? voice,
    DiscordBody? body,
    void Function(int, int)? progress,
  }) async {
    cancel.check();
    final base = _loopback ?? parseDiscordOrigin(origin.toString());
    final client = _clientFactory()..connectionTimeout = const Duration(seconds: 10);
    final result = Completer<Map<String, dynamic>>();
    final upload = body?.file != null;
    HttpClientRequest? request;
    Timer? inactivity;
    void abort(String code) {
      if (result.isCompleted) return;
      result.completeError(DiscordProblem(code));
      request?.abort();
      client.close(force: true);
    }

    void resetInactivity() {
      inactivity?.cancel();
      if (upload) inactivity = Timer(const Duration(seconds: 60), () => abort('NETWORK'));
    }

    final deadline = Timer(Duration(seconds: upload ? 300 : 20), () => abort('NETWORK'));
    final unlisten = cancel.listen(() => abort('CANCELLED'));
    unawaited(() async {
      try {
        final outgoing = await client.openUrl(method, base.replace(path: '/api/v1$path'));
        request = outgoing;
        cancel.check();
        outgoing.followRedirects = false;
        outgoing.headers.set(HttpHeaders.acceptHeader, 'application/json');
        if (session != null) outgoing.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${session.token}');
        if (id != null) {
          outgoing.headers.set('Idempotency-Key', id);
          outgoing.headers.set('X-Voice-Channel-Id', voice!.id);
        }
        if (json != null) {
          outgoing.headers.contentType = ContentType('application', 'json', charset: 'utf-8');
          outgoing.contentLength = json.length;
          outgoing.add(json);
        }
        if (body != null) {
          if (!upload && body.length > 8192) throw const DiscordProblem('INVALID_REQUEST');
          outgoing.headers.set(HttpHeaders.contentTypeHeader, body.type);
          outgoing.contentLength = body.length;
          var sent = 0;
          resetInactivity();
          await outgoing.addStream(
            body.open().map((chunk) {
              cancel.check();
              sent += chunk.length;
              if (sent > body.length) throw const DiscordProblem('SERVICE');
              resetInactivity();
              progress?.call(sent, body.length);
              return chunk;
            }),
          );
          inactivity?.cancel();
          if (sent != body.length) throw const DiscordProblem('SERVICE');
        }
        final response = await outgoing.close();
        final decoded = await _decode(response, success, disconnecting: method == 'DELETE');
        if (!result.isCompleted) result.complete(decoded);
      } catch (e, stack) {
        if (result.isCompleted) return;
        final problem = switch (e) {
          DiscordProblem() => e,
          IOException() || TimeoutException() => const DiscordProblem('NETWORK'),
          _ => const DiscordProblem('SERVICE'),
        };
        result.completeError(problem, stack);
      }
    }());
    try {
      return await result.future;
    } finally {
      deadline.cancel();
      inactivity?.cancel();
      unlisten();
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _decode(
    HttpClientResponse response,
    Set<int> success, {
    required bool disconnecting,
  }) async {
    final status = response.statusCode;
    if (status == 413) throw const DiscordProblem('TOO_LARGE', status: 413);
    if (disconnecting && status == 401) throw const DiscordProblem('INVALID_TOKEN', status: 401);
    if (success.contains(status) && status == 204) return {};
    final type = response.headers.contentType;
    if (type?.mimeType != 'application/json' ||
        (type?.charset != null && type?.charset?.toLowerCase() != 'utf-8') ||
        response.contentLength > 32768) {
      throw const DiscordProblem('SERVICE');
    }

    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 32768) throw const DiscordProblem('SERVICE');
      bytes.addAll(chunk);
    }
    final json = discordObject(jsonDecode(utf8.decode(bytes)));
    if (success.contains(status)) return json;
    final error = discordObject(json['error']);
    final code = error['code'];
    if (code is! String ||
        error['message'] is! String ||
        !discordErrors.containsKey(code) ||
        discordErrors[code] != status) {
      throw const DiscordProblem('SERVICE');
    }
    Duration? retryAfter;
    if (status == 429) {
      final raw = response.headers.value('retry-after') ?? '';
      final seconds = RegExp(r'^\d+$').hasMatch(raw) ? int.tryParse(raw) ?? 0 : 0;
      if (seconds <= 0 || seconds > 8640000000) throw const DiscordProblem('SERVICE');
      retryAfter = Duration(seconds: seconds);
    }
    throw DiscordProblem(code, status: status, retryAfter: retryAfter);
  }
}

const discordErrors = {
  'INVALID_REQUEST': 400,
  'INVALID_URL': 400,
  'INVALID_CODE': 401,
  'INVALID_TOKEN': 401,
  'FORBIDDEN': 403,
  'VOICE_PERMISSION': 403,
  'REQUEST_NOT_FOUND': 404,
  'NOT_IN_VOICE': 409,
  'VOICE_CHANGED': 409,
  'CHANNEL_BUSY': 409,
  'CHANNEL_FULL': 409,
  'UNSUPPORTED_CHANNEL': 409,
  'KEY_REUSED': 409,
  'IN_PROGRESS': 409,
  'LENGTH_REQUIRED': 411,
  'TOO_LARGE': 413,
  'UNSUPPORTED_TYPE': 415,
  'INVALID_AUDIO': 422,
  'UNSUPPORTED_SOURCE': 422,
  'RATE_LIMITED': 429,
  'QUEUE_FULL': 429,
  'INTERNAL_ERROR': 500,
  'UNAVAILABLE': 503,
};
