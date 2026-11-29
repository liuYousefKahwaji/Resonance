import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Decode once so the preview and export share the same supported formats,
/// dimensions and orientation. Resizing only the longer edge preserves shape.
Future<ui.Image> decodeCoverImage(Uint8List bytes, {int maxSize = 3072}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final codec = await descriptor.instantiateCodec(
        targetWidth: descriptor.width >= descriptor.height && descriptor.width > maxSize ? maxSize : null,
        targetHeight: descriptor.height > descriptor.width && descriptor.height > maxSize ? maxSize : null,
      );
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

/// [left], [top], and [width] are fractions in the decoded preview.
Future<Uint8List> cropCover(ui.Image image, {required double left, required double top, required double width}) async {
  final side = (width * image.width).round().clamp(1, math.min(image.width, image.height)).toInt();
  final x = (left * image.width).round().clamp(0, image.width - side);
  final y = (top * image.height).round().clamp(0, image.height - side);
  final outputSize = math.min(side, 1024);
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
    image,
    ui.Rect.fromLTWH(x.toDouble(), y.toDouble(), side.toDouble(), side.toDouble()),
    ui.Rect.fromLTWH(0, 0, outputSize.toDouble(), outputSize.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  try {
    final cropped = await picture.toImage(outputSize, outputSize);
    try {
      final bytes = await cropped.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) throw StateError('Could not encode cropped cover');
      return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    } finally {
      cropped.dispose();
    }
  } finally {
    picture.dispose();
  }
}
