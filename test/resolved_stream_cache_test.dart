import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:resonance/core/audio/audio_service.dart';
import 'package:resonance/core/youtube/youtube_access_models.dart';

void main() {
  test('refreshes a manifest with path expiry and rejects malformed expiry', () {
    final now = DateTime.fromMillisecondsSinceEpoch(2000000000000);
    for (final path in ['/api/expire/2000000010/track', '/api/expire/missing/track', '/api/expire']) {
      expect(
        youtubeMediaUrlIsFresh(Uri.parse('https://cdn.example$path'), now, margin: const Duration(minutes: 1)),
        isFalse,
        reason: path,
      );
    }
    expect(
      youtubeMediaUrlIsFresh(
        Uri.parse('https://cdn.example/api/expire/2000000100/track?expire=2000000001'),
        now,
        margin: const Duration(minutes: 1),
      ),
      isFalse,
    );
  });

  test('uses HLS even when an extracted manifest URL has no file extension', () {
    final source = buildResolvedStreamAudioSource(
      ResolvedYoutubeStream(
        uri: Uri.parse('https://cdn.example/api/manifest/track'),
        protocol: 'm3u8_native',
        headers: {'User-Agent': 'Fixture'},
        accessRevision: 0,
      ),
    );
    expect(source, isA<HlsAudioSource>());
    expect((source as HlsAudioSource).headers, {'User-Agent': 'Fixture'});
  });

  test('resolved stream cache respects age and the media URL expiry', () {
    final now = DateTime.fromMillisecondsSinceEpoch(2_000_000_000_000);
    final fresh = ResolvedYoutubeStream(
      uri: Uri.parse(
        'https://cdn.example/audio?expire=${now.add(const Duration(minutes: 10)).millisecondsSinceEpoch ~/ 1000}',
      ),
      accessRevision: 1,
    );
    final expiring = ResolvedYoutubeStream(
      uri: Uri.parse(
        'https://cdn.example/audio?expire=${now.add(const Duration(seconds: 30)).millisecondsSinceEpoch ~/ 1000}',
      ),
      accessRevision: 1,
    );
    expect(
      resolvedStreamCacheIsFresh(fresh, now.subtract(const Duration(minutes: 2)), now, const Duration(minutes: 30)),
      isTrue,
    );
    expect(
      resolvedStreamCacheIsFresh(expiring, now.subtract(const Duration(minutes: 2)), now, const Duration(minutes: 30)),
      isFalse,
    );
    expect(
      resolvedStreamCacheIsFresh(fresh, now.subtract(const Duration(minutes: 31)), now, const Duration(minutes: 30)),
      isFalse,
    );
  });
}
