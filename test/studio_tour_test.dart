import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:resonance/screens/studio/whats_new.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final width in [360.0, 1100.0]) {
    testWidgets('release tour fits width $width and remembers finishing', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.binding.setSurfaceSize(Size(width, 730));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(onPressed: () => showWhatsNew(context), child: const Text('Open tour')),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open tour'));
      await tester.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(whatsNewSeenKey), isNull);
      for (final headline in [
        'Resonance 5',
        'Meet Resonance Studio',
        'Give the chorus its own sound',
        'Time every word',
        'Make a music video',
        'Inside a .reso file',
        'Take charge of downloads',
        'More to explore',
      ]) {
        expect(find.text(headline), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (headline != 'More to explore') {
          await tester.tap(find.text('Next'));
          await tester.pumpAndSettle();
        }
      }
      await tester.tap(find.text('Start listening'));
      await tester.pumpAndSettle();
      expect(prefs.getBool(whatsNewSeenKey), isTrue);
      expect(find.text('Open tour'), findsOneWidget);
    });
  }
}
