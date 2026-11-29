import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:resonance/screens/player/standalone_player_screen.dart';
import 'package:resonance/widgets/player/vinyl_disc.dart';

void main() {
  testWidgets('standalone cover recenters the revealed cover-and-vinyl composition', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 416,
              height: 320,
              child: StandaloneArtworkVinylReveal(
                item: const MediaItem(id: 'track.mp3', title: 'Track'),
                isPlaying: true,
                amplitudeProvider: () => 0.8,
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.byType(ResonanceVinylDisc), findsOneWidget);
    final coverBefore = tester.getRect(find.byKey(standaloneArtworkCoverKey));
    final hiddenTransform = tester.widget<Transform>(find.byKey(standaloneVinylRevealTransformKey));
    expect(hiddenTransform.transform.storage[12], closeTo(0, 0.001));

    await tester.tap(find.byKey(standaloneArtworkRevealKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));

    expect(find.byKey(standaloneVinylKey), findsOneWidget);
    expect(find.byType(ResonanceVinylDisc), findsOneWidget);
    final revealedTransform = tester.widget<Transform>(find.byKey(standaloneVinylRevealTransformKey));
    expect(revealedTransform.transform.storage[12], greaterThan(80));
    final coverRevealed = tester.getRect(find.byKey(standaloneArtworkCoverKey));
    expect(coverRevealed.center.dx, closeTo(coverBefore.center.dx - standaloneVinylCompositionShift(320, 1), 0.5));

    final rotation = find.descendant(of: find.byKey(standaloneVinylKey), matching: find.byType(Transform));
    final before = List<double>.from(tester.widget<Transform>(rotation).transform.storage);
    await tester.pump(const Duration(milliseconds: 550));
    final after = tester.widget<Transform>(rotation).transform.storage;
    expect(after, isNot(equals(before)));

    await tester.tap(find.byKey(standaloneArtworkRevealKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 520));
    final retractedTransform = tester.widget<Transform>(find.byKey(standaloneVinylRevealTransformKey));
    expect(retractedTransform.transform.storage[12], closeTo(0, 0.001));
    expect(tester.getRect(find.byKey(standaloneArtworkCoverKey)), coverBefore);
  });

  test('vinyl composition shift is bounded to the reveal range', () {
    expect(standaloneVinylCompositionShift(300, -1), 0);
    expect(standaloneVinylCompositionShift(300, 1), 39);
    expect(standaloneVinylCompositionShift(300, 2), 39);
  });

  testWidgets('the full player decodes a direct high-resolution cover beyond thumbnail size', (tester) async {
    final artwork = Uri.parse('https://i.ytimg.com/vi/abcdefghijk/maxresdefault.jpg');
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 416,
            height: 320,
            child: StandaloneArtworkVinylReveal(
              item: MediaItem(id: 'download.webm', title: 'Downloaded track', artUri: artwork),
              isPlaying: false,
              amplitudeProvider: () => 0,
            ),
          ),
        ),
      ),
    );
    final cover = find.descendant(of: find.byKey(standaloneArtworkCoverKey), matching: find.byType(Image));
    final provider = tester.widget<Image>(cover).image as ResizeImage;
    expect(provider.width, 1200);
    expect(provider.height, 1200);
    expect(provider.policy, ResizeImagePolicy.fit);
  });

  testWidgets('wide and tall covers fill the same square without changing the vinyl layout', (tester) async {
    final folder = Directory.systemTemp.createTempSync('resonance-artwork-test-');
    addTearDown(() => folder.deleteSync(recursive: true));
    File writeArt(String name, int width, int height) =>
        File('${folder.path}/$name.png')..writeAsBytesSync(img.encodePng(img.Image(width: width, height: height)));
    final wide = writeArt('wide', 160, 90);
    final tall = writeArt('tall', 80, 120);
    final artwork = ValueNotifier<Uri?>(null);
    addTearDown(artwork.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 338,
              height: 260,
              child: ValueListenableBuilder<Uri?>(
                valueListenable: artwork,
                builder: (context, uri, _) => StandaloneArtworkVinylReveal(
                  item: MediaItem(id: 'track.mp3', title: 'Track', artUri: uri),
                  isPlaying: false,
                  amplitudeProvider: () => 0,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final cover = find.byKey(standaloneArtworkCoverKey);
    final stage = find.byKey(standaloneArtworkRevealKey);
    final context = tester.element(cover);
    expect(tester.getSize(cover), const Size.square(260));

    await tester.runAsync(
      () => Future.wait([
        precacheImage(FileImage(File.fromUri(wide.uri)), context),
        precacheImage(FileImage(File.fromUri(tall.uri)), context),
      ]),
    );
    artwork.value = wide.uri;
    await tester.pump();
    final image = find.descendant(of: cover, matching: find.byType(Image));
    expect(tester.getSize(cover), const Size.square(260));
    expect(tester.widget<Image>(image).fit, BoxFit.cover);

    await tester.tap(stage);
    await tester.pumpAndSettle();
    final stageRect = tester.getRect(stage);
    final revealed = tester.getRect(cover).expandToInclude(tester.getRect(find.byKey(standaloneVinylKey)));
    expect(revealed.left, greaterThanOrEqualTo(stageRect.left));
    expect(revealed.right, lessThanOrEqualTo(stageRect.right));
    expect(tester.getSize(cover), const Size.square(260));

    artwork.value = tall.uri;
    await tester.pump();
    expect(tester.getSize(cover), const Size.square(260));
    expect(tester.widget<Image>(image).fit, BoxFit.cover);
    expect(tester.takeException(), isNull);
  });
}
