import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:resonance/widgets/common/artwork_thumbnail.dart';

void main() {
  testWidgets('track artwork keeps a stable square layout', (tester) async {
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: ArtworkThumbnail(bytes: bytes, size: 34)),
        ),
      ),
    );
    await tester.pump();

    expect(tester.getSize(find.byType(ArtworkThumbnail)), const Size.square(34));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a wide cover keeps its proportions when the tile decodes it at thumbnail size', (tester) async {
    final bytes = Uint8List.fromList(img.encodePng(img.Image(width: 400, height: 200)));
    await tester.pumpWidget(
      MaterialApp(
        home: Center(child: ArtworkThumbnail(bytes: bytes, size: 34)),
      ),
    );
    final artwork = tester.widget<Image>(find.byType(Image).last);
    expect(artwork.fit, BoxFit.cover);
    final stream = artwork.image.resolve(ImageConfiguration.empty);
    final size = await tester.runAsync(() async {
      final result = Completer<Size>();
      final listener = ImageStreamListener((info, _) {
        result.complete(Size(info.image.width.toDouble(), info.image.height.toDouble()));
        info.dispose();
      }, onError: (error, stack) => result.completeError(error, stack));
      stream.addListener(listener);
      try {
        return await result.future;
      } finally {
        stream.removeListener(listener);
      }
    });
    expect(size, const Size(102, 51));
  });

  testWidgets('remote art fills the same square slot as local art', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(child: ArtworkThumbnail.network(url: 'https://example.com/cover.png', size: 34)),
      ),
    );
    expect(tester.getSize(find.byType(ArtworkThumbnail)), const Size.square(34));
    expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.cover);
  });
}
