import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:resonance/app/theme.dart';
import 'package:resonance/widgets/common/progressive_network_artwork.dart';

/// Crops the cover into a fixed slot after decoding at its original proportions.
class ArtworkThumbnail extends StatelessWidget {
  final Uint8List? _bytes;
  final String? _url;
  final double size;
  final double borderRadius;
  final IconData fallbackIcon;

  const ArtworkThumbnail({super.key, required Uint8List bytes, required this.size, this.borderRadius = 8})
    : _bytes = bytes,
      _url = null,
      fallbackIcon = Icons.music_note_rounded;

  const ArtworkThumbnail.network({
    super.key,
    required String url,
    required this.size,
    this.borderRadius = 8,
    this.fallbackIcon = Icons.music_note_rounded,
  }) : _url = url,
       _bytes = null;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fallback = Icon(fallbackIcon, size: 17, color: colors.primary);
    final cacheSize = (size * 3).round();
    final url = _url;
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: resonanceBorderRadius(context, borderRadius),
        child: ColoredBox(
          color: colors.surfaceContainerLow,
          child: url != null
              ? ProgressiveNetworkArtwork(
                  url: url,
                  lowCacheSize: cacheSize,
                  highCacheSize: cacheSize * 4,
                  fallback: fallback,
                )
              : Image(
                  image: ResizeImage(
                    MemoryImage(_bytes!),
                    width: cacheSize,
                    height: cacheSize,
                    policy: ResizeImagePolicy.fit,
                  ),
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => fallback,
                ),
        ),
      ),
    );
  }
}
