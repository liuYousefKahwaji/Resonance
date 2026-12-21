import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../../models/youtube_track.dart';

const discordProtocol = 'resobot.v1';
const discordUploadLimit = 64 * 1024 * 1024;
final _decimal = RegExp(r'^[0-9]+$');
final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
final _token = RegExp(r'^rb1_[A-Za-z0-9_-]{43}$');

bool _matches(RegExp pattern, String value) => pattern.matchAsPrefix(value)?.end == value.length;
bool validRequestId(String value) => _matches(_uuid, value);

bool _dnsName(String host) {
  final label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$', caseSensitive: false);
  return host.length <= 253 &&
      InternetAddress.tryParse(host) == null &&
      RegExp(r'[a-z]', caseSensitive: false).hasMatch(host.split('.').last) &&
      host.split('.').every((part) => _matches(label, part));
}

Uri parseDiscordOrigin(String input) {
  final match = RegExp(r'^https://([a-z0-9.-]+)(?::([0-9]{1,5}))?/?$', caseSensitive: false).firstMatch(input.trim());
  final host = match?.group(1);
  final port = int.tryParse(match?.group(2) ?? '443') ?? 0;
  if (host == null || !_dnsName(host) || port < 1 || port > 65535) {
    throw const DiscordProblem('ORIGIN');
  }
  return Uri(scheme: 'https', host: host.toLowerCase(), port: port);
}

String normalizeDiscordCode(String input) {
  final code = input.replaceAll(RegExp('[ -]'), '').replaceAllMapped(RegExp('[a-z]'), (m) => m[0]!.toUpperCase());
  if (!_matches(RegExp(r'^[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{12}$'), code)) {
    throw const DiscordProblem('CODE_FORMAT');
  }
  return code;
}

String newDiscordRequestId() {
  final rng = Random.secure();
  final bytes = List.generate(16, (_) => rng.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

String? discordPublicLink(String source, {YoutubeTrack? result}) {
  if (RegExp(r'^[a-zA-Z]+://[^/?#]*@').hasMatch(source) || source.contains(r'\')) return null;
  final uri = Uri.tryParse(source);
  if (uri == null || !{'https', 'http'}.contains(uri.scheme) || uri.authority.contains('@')) return null;
  const youtubeHosts = {
    'youtube.com',
    'www.youtube.com',
    'm.youtube.com',
    'music.youtube.com',
    'youtu.be',
    'www.youtu.be',
  };
  if (youtubeHosts.contains(uri.host) && !uri.hasPort && uri.path != '/playlist') {
    final validPath = uri.host.endsWith('youtu.be')
        ? _matches(RegExp(r'^/[A-Za-z0-9_-]{11}$'), uri.path)
        : uri.path == '/watch' || _matches(RegExp(r'^/(shorts|embed|live)/[A-Za-z0-9_-]{11}$'), uri.path);
    if (validPath) {
      try {
        final id = (result ?? YoutubeTrack(url: source, title: '', artist: '')).videoId;
        return id == null ? null : 'https://www.youtube.com/watch?v=$id';
      } on FormatException {
        return null;
      } on ArgumentError {
        return null;
      }
    }
  }

  // Use the original URL to preserve path case and percent escapes.
  final match = RegExp(r"^https://([a-zA-Z0-9.-]+)(?::443)?(/[A-Za-z0-9._~!$&'()*+,;=:@/%-]+)$").firstMatch(source);
  if (match == null ||
      match.end != source.length ||
      source.length > 2048 ||
      !_dnsName(match[1]!) ||
      !match[2]!.toLowerCase().endsWith('.mp3') ||
      RegExp(r'%(?![0-9a-fA-F]{2})').hasMatch(match[2]!)) {
    return null;
  }
  return source;
}

class DiscordProblem implements Exception {
  const DiscordProblem(this.code, {this.status, this.retryAfter});
  final String code;
  final int? status;
  final Duration? retryAfter;

  bool get ambiguous => const {'NETWORK', 'SERVICE', 'CANCELLED', 'IN_PROGRESS'}.contains(code) || (status ?? 0) >= 500;
}

String _string(Map<String, dynamic> json, String key, {RegExp? pattern}) {
  final value = json[key];
  if (value is! String || (pattern != null && !_matches(pattern, value))) {
    throw const DiscordProblem('SERVICE');
  }
  return value;
}

Map<String, dynamic> discordObject(Object? value) {
  if (value is! Map<String, dynamic>) throw const DiscordProblem('SERVICE');
  return value;
}

class DiscordIdentity {
  const DiscordIdentity(this.userId, this.guildId, this.guildName);
  final String userId, guildId, guildName;

  factory DiscordIdentity.parse(Map<String, dynamic> json) {
    if (json['protocol'] != discordProtocol) throw const DiscordProblem('SERVICE');
    return DiscordIdentity(
      _string(json, 'userId', pattern: _decimal),
      _string(json, 'guildId', pattern: _decimal),
      _string(json, 'guildName'),
    );
  }

  bool matches(DiscordIdentity other) => userId == other.userId && guildId == other.guildId;

  Map<String, dynamic> toJson() => {
    'protocol': discordProtocol,
    'userId': userId,
    'guildId': guildId,
    'guildName': guildName,
  };
}

class DiscordRequestRef {
  const DiscordRequestRef(this.id, this.created, {this.uncertain = true});
  final String id;
  final DateTime created;
  final bool uncertain;

  factory DiscordRequestRef.parse(Object? value) {
    final json = discordObject(value);
    final created = DateTime.tryParse(_string(json, 'created'));
    if (created == null || json['uncertain'] is! bool) throw const DiscordProblem('SERVICE');
    return DiscordRequestRef(
      _string(json, 'id', pattern: _uuid),
      created.toUtc(),
      uncertain: json['uncertain'] as bool,
    );
  }

  Map<String, dynamic> toJson() => {'id': id, 'created': created.toIso8601String(), 'uncertain': uncertain};
}

class DiscordSession {
  const DiscordSession(this.origin, this.token, this.identity, [this.latest]);
  final Uri origin;
  final String token;
  final DiscordIdentity identity;
  final DiscordRequestRef? latest;

  factory DiscordSession.paired(Uri origin, Map<String, dynamic> json) =>
      DiscordSession(origin, _string(json, 'token', pattern: _token), DiscordIdentity.parse(json));

  factory DiscordSession.restore(String value) {
    final json = discordObject(jsonDecode(value));
    final session = DiscordSession.paired(parseDiscordOrigin(_string(json, 'origin')), json);
    return session.withLatest(json['latest'] == null ? null : DiscordRequestRef.parse(json['latest']));
  }

  DiscordSession withLatest(DiscordRequestRef? ref) => DiscordSession(origin, token, identity, ref);
  DiscordSession withIdentity(DiscordIdentity info) => DiscordSession(origin, token, info, latest);

  String encode() =>
      jsonEncode({...identity.toJson(), 'origin': origin.toString(), 'token': token, 'latest': latest?.toJson()});
}

class DiscordVoice {
  const DiscordVoice(this.id, this.name);
  final String id, name;
  factory DiscordVoice.parse(Map<String, dynamic> json) =>
      DiscordVoice(_string(json, 'channelId', pattern: _decimal), _string(json, 'channelName'));
}

class DiscordLinkInfo {
  const DiscordLinkInfo(this.identity, this.voice);
  final DiscordIdentity identity;
  final DiscordVoice? voice;
  factory DiscordLinkInfo.parse(Map<String, dynamic> json) {
    if (!json.containsKey('voice')) throw const DiscordProblem('SERVICE');
    return DiscordLinkInfo(
      DiscordIdentity.parse(json),
      json['voice'] == null ? null : DiscordVoice.parse(discordObject(json['voice'])),
    );
  }
}

enum DiscordQueueState { queued, preparing, playing, finished, skipped, failed }

class DiscordReceipt {
  const DiscordReceipt(this.requestId, this.state, this.voice, this.position, this.failure);
  final String requestId;
  final DiscordQueueState state;
  final DiscordVoice voice;
  final int? position;
  final String? failure;
  bool get terminal => state.index >= DiscordQueueState.finished.index;

  factory DiscordReceipt.parse(Map<String, dynamic> json, String expectedId) {
    final id = _string(json, 'requestId', pattern: _uuid);
    final state = DiscordQueueState.values.asNameMap()[json['state']];
    if (id != expectedId || state == null || !json.containsKey('position') || !json.containsKey('failure')) {
      throw const DiscordProblem('SERVICE');
    }
    final position = json['position'];
    final failure = json['failure'];
    final validPosition = switch (state) {
      DiscordQueueState.queued => position is int && position >= 1,
      DiscordQueueState.preparing || DiscordQueueState.playing => position is int && position == 0,
      _ => position == null,
    };
    const failures = {'SOURCE_UNAVAILABLE', 'VOICE_FAILED', 'PLAYBACK_FAILED', 'BOT_RESTARTED'};
    if (!validPosition || (state == DiscordQueueState.failed ? !failures.contains(failure) : failure != null)) {
      throw const DiscordProblem('SERVICE');
    }
    return DiscordReceipt(id, state, DiscordVoice.parse(json), position as int?, failure as String?);
  }
}
