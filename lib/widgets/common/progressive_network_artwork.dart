import 'package:flutter/material.dart';

/// Shows the supplied thumbnail immediately, then fades in a larger YouTube
/// artwork variant only after that image has decoded successfully.
class ProgressiveNetworkArtwork extends StatelessWidget {
  const ProgressiveNetworkArtwork({
    super.key,
    required this.url,
    required this.fallback,
    this.fit = BoxFit.cover,
    this.lowCacheSize = 160,
    this.highCacheSize = 1200,
    this.fadeDuration = const Duration(milliseconds: 280),
  });

  final String url;
  final Widget fallback;
  final BoxFit fit;
  final int lowCacheSize;
  final int highCacheSize;
  final Duration fadeDuration;

  @visibleForTesting
  static String highQualityUrlFor(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null) return value;
    final host = uri.host.toLowerCase();
    if (host.endsWith('ytimg.com') && RegExp(r'/vi(?:_webp)?/[A-Za-z0-9_-]{11}/').hasMatch(uri.path)) {
      final segments = [...uri.pathSegments];
      if (segments.isNotEmpty) {
        final extension = segments.last.toLowerCase().endsWith('.webp') ? 'webp' : 'jpg';
        segments[segments.length - 1] = 'maxresdefault.$extension';
        return uri.replace(pathSegments: segments).toString();
      }
    }
    var upgraded = value.replaceFirstMapped(RegExp(r'=w(\d+)-h(\d+)([^?]*)$'), (match) {
      final width = int.tryParse(match[1]!);
      final height = int.tryParse(match[2]!);
      if (width == null || height == null || width == 0 || height == 0) return match[0]!;
      final longest = width > height ? width : height;
      if (longest >= 1200) return match[0]!;
      final scale = 1200 / longest;
      return '=w${(width * scale).round().clamp(1, 1200)}-h${(height * scale).round().clamp(1, 1200)}${match[3]}';
    });
    if (upgraded != value) return upgraded;
    upgraded = value.replaceFirstMapped(RegExp(r'=s\d+([^?]*)$'), (match) => '=s1200${match.group(1) ?? ''}');
    return upgraded;
  }

  @override
  Widget build(BuildContext context) {
    final highQualityUrl = highQualityUrlFor(url);
    ImageProvider<Object> artwork(String url, int bound) =>
        ResizeImage(NetworkImage(url), width: bound, height: bound, policy: ResizeImagePolicy.fit);
    final low = Image(
      image: artwork(url, lowCacheSize),
      fit: fit,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) => fallback,
    );
    if (highQualityUrl == url) return low;
    return Stack(
      fit: StackFit.expand,
      children: [
        low,
        Image(
          image: artwork(highQualityUrl, highCacheSize),
          fit: fit,
          gaplessPlayback: true,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) => AnimatedOpacity(
            opacity: wasSynchronouslyLoaded || frame != null ? 1 : 0,
            duration: fadeDuration,
            curve: Curves.easeOutCubic,
            child: fit == BoxFit.contain
                ? ColoredBox(color: Theme.of(context).colorScheme.surfaceContainerLow, child: child)
                : child,
          ),
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
      ],
    );
  }
}
