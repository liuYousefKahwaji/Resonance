import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:resonance/core/audio/audio_service.dart';
import 'package:resonance/core/audio/playback_range.dart';
import 'package:resonance/core/audio/multi_cut.dart';
import 'package:resonance/widgets/player/cut_slider_track_shape.dart';
import 'package:resonance/widgets/player/seek_bar.dart';
import 'package:resonance/widgets/player/volume_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('a cut keeps the full timeline visible and confines seeking to its section', (tester) async {
    final handler = _FakePlayerHandler();
    handler.playbackRangeNotifier.value = const PlaybackRange(
      start: Duration(seconds: 40),
      end: Duration(seconds: 140),
    );
    handler.mediaItem.add(const MediaItem(id: 'song.mp3', title: 'Cut song'));
    await _showSeekBar(tester, handler);
    expect(find.text('01:10'), findsOneWidget);
    expect(find.text('03:20'), findsOneWidget);
    expect(find.byKey(const Key('active-trim-indicator')), findsOneWidget);
    expect(tester.widget<SliderTheme>(find.byType(SliderTheme)).data.trackShape, isA<CutSliderTrackShape>());
    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.value, closeTo(.35, .001));
    slider.onChanged!(.95);
    slider.onChangeEnd!(.95);
    await tester.pump();
    expect(handler.lastSeek!.inMilliseconds, closeTo(99999, 1));
    slider.onChanged!(.05);
    slider.onChangeEnd!(.05);
    await tester.pump();
    expect(handler.lastSeek, Duration.zero);
    await tester.pumpWidget(const SizedBox());
    await handler.disposeTest();
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('RTL does not reverse timeline or volume drag coordinates', (tester) async {
    final handler = _FakePlayerHandler();
    await tester.pumpWidget(
      Provider<PlayerHandler>.value(
        value: handler,
        child: MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: Column(
                children: const [
                  SizedBox(width: 700, child: SeekBar()),
                  SizedBox(width: 700, child: VolumeBar()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final seek = find.descendant(of: find.byType(SeekBar), matching: find.byType(Slider));
    final volume = find.descendant(of: find.byType(VolumeBar), matching: find.byType(Slider));
    expect(Directionality.of(tester.element(seek)), TextDirection.ltr);
    expect(Directionality.of(tester.element(volume)), TextDirection.ltr);
    final seekBox = tester.getRect(seek);
    await tester.tapAt(Offset(seekBox.left + seekBox.width * .75, seekBox.center.dy));
    await tester.pump();
    expect(handler.lastSeek!.inSeconds, greaterThan(100));
    final volumeBox = tester.getRect(volume);
    await tester.tapAt(Offset(volumeBox.left + volumeBox.width * .75, volumeBox.center.dy));
    await tester.pump();
    expect(handler.volumeNotifier.value, greaterThan(1));
    await tester.pumpWidget(const SizedBox());
    await handler.disposeTest();
  });

  testWidgets('streams only dim and disable the seekbar while loading a source', (tester) async {
    final handler = _FakePlayerHandler();
    await _showSeekBar(tester, handler);
    final primary = Theme.of(tester.element(find.byType(Slider))).colorScheme.primary;
    void expectPlayable() {
      final theme = tester.widget<SliderTheme>(find.byType(SliderTheme));
      expect(theme.data.activeTrackColor, primary);
      expect(theme.data.thumbColor, primary);
      expect(tester.widget<Slider>(find.byType(Slider)).onChanged, isNotNull);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    }

    expectPlayable();
    handler.setProcessingState(AudioProcessingState.buffering);
    await tester.pump();
    await tester.pump();
    expectPlayable();
    handler.positions.add(const Duration(seconds: 35));
    await tester.pump();
    expectPlayable();
    handler.setProcessingState(AudioProcessingState.loading);
    await tester.pump();
    await tester.pump();
    expect(tester.widget<SliderTheme>(find.byType(SliderTheme)).data.activeTrackColor, isNot(primary));
    expect(tester.widget<Slider>(find.byType(Slider)).onChanged, isNull);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    handler.setProcessingState(AudioProcessingState.ready);
    await tester.pump();
    await tester.pump();
    expectPlayable();
    await tester.pumpWidget(const SizedBox());
    await handler.disposeTest();
  });

  testWidgets('a failed seek restores the live position rather than freezing the preview', (tester) async {
    final handler = _FakePlayerHandler();
    await _showSeekBar(tester, handler);
    handler.seekError = StateError('stream seek failed');
    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChanged!(0.8);
    slider.onChangeEnd!(0.8);
    await tester.pump();
    expect(tester.widget<Slider>(find.byType(Slider)).value, closeTo(0.15, 0.001));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await handler.disposeTest();
  });
}

Future<void> _showSeekBar(WidgetTester tester, _FakePlayerHandler handler) async {
  await tester.pumpWidget(
    Provider<PlayerHandler>.value(
      value: handler,
      child: MaterialApp(
        theme: ThemeData.dark(),
        home: const Scaffold(
          body: Center(child: SizedBox(width: 700, child: SeekBar())),
        ),
      ),
    ),
  );
  await tester.pump();
}

class _FakePlayerHandler extends Fake implements PlayerHandler {
  @override
  get voiceChat => null;
  @override
  final playbackRangeNotifier = ValueNotifier<PlaybackRange>(PlaybackRange.full);
  @override
  final multiCutNotifier = ValueNotifier<MultiCut?>(null);
  @override
  PlaybackRange get currentPlaybackRange => playbackRangeNotifier.value;
  @override
  Duration get currentSourceDuration => const Duration(seconds: 200);
  @override
  Duration sourcePositionFor(Duration relative) =>
      multiCutNotifier.value?.sourcePositionAt(relative) ?? currentPlaybackRange.source(relative);
  @override
  Duration relativePositionFor(Duration source) =>
      multiCutNotifier.value?.editedPositionAt(source) ??
      currentPlaybackRange.relative(source, sourceDuration: currentSourceDuration);
  final _base = BaseAudioHandler();
  final positions = StreamController<Duration>.broadcast();
  final durations = StreamController<Duration?>.broadcast();
  Object? seekError;
  Duration? lastSeek;
  @override
  final volumeNotifier = ValueNotifier<double>(1);
  @override
  Future<void> changeVolume(double volume) async => volumeNotifier.value = volume;
  @override
  Future<void> toggleMute() async => volumeNotifier.value = volumeNotifier.value == 0 ? 1 : 0;

  _FakePlayerHandler() {
    mediaItem.add(const MediaItem(id: 'https://youtube.test/watch?v=abcdefghijk', title: 'Stream'));
    setProcessingState(AudioProcessingState.ready);
  }

  void setProcessingState(AudioProcessingState state) =>
      playbackState.add(PlaybackState(processingState: state, playing: true));

  @override
  get mediaItem => _base.mediaItem;
  @override
  get playbackState => _base.playbackState;
  @override
  Duration get currentPosition => const Duration(seconds: 30);
  @override
  Duration? get currentDuration => const Duration(seconds: 200);
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  Stream<Duration?> get durationStream => durations.stream;
  @override
  final uiVisibleNotifier = ValueNotifier<bool>(true);
  @override
  final seekStepNotifier = ValueNotifier<int>(5);

  @override
  Future<void> seek(Duration position) async {
    if (seekError != null) throw seekError!;
    lastSeek = position;
    positions.add(position);
  }

  Future<void> disposeTest() async {
    await positions.close();
    await durations.close();
    uiVisibleNotifier.dispose();
    seekStepNotifier.dispose();
    volumeNotifier.dispose();
  }
}
