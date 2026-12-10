import 'package:resonance/l10n/app_strings.dart';
import 'package:resonance/app/theme.dart';
import 'package:resonance/core/audio/playback_range.dart';
import 'package:resonance/core/audio/multi_cut.dart';
import 'playback_range_indicator.dart';
import 'playback_range_dialog.dart';
import 'cut_slider_track_shape.dart';
// lib/widgets/player/seek_bar.dart
//
// Fixes:
//  1. Duration format: H:MM:SS only when track >= 1 hour.
//  2. Loading indicator: only shown while audio is genuinely loading a new
//     track (AudioProcessingState.loading). Seeks and stream buffering
//     keep the normal color and stay interactive.
//  3. Pending seek position: after the user releases the thumb the bar
//     shows the chosen position immediately instead of snapping back.
//     _pendingSeekPosition is cleared as soon as the player's reported
//     position catches up (within 1 s for local files, 3 s for streams).

import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:resonance/core/audio/audio_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SeekBar extends StatefulWidget {
  const SeekBar({super.key, this.showSeekSteps = true, this.showTimestamps = true, this.slim = false});
  final bool showSeekSteps, showTimestamps, slim;

  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
  double _sliderValue = 0.0;
  bool _isScrubbing = false;
  bool _isHovering = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  // Only true while a brand-new track is loading (not during seeks).
  bool _isLoadingNewTrack = false;

  // Whether the current track is a stream URL.
  bool _currentTrackIsStream = false;

  // After a seek, hold the target position until the player catches up.
  Duration? _pendingSeekPosition;
  int _seekRequestRevision = 0;
  int _seekStepSeconds = 5;

  double _hoverX = 0.0;
  Duration _hoverDuration = Duration.zero;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration?>? _durationSub;
  StreamSubscription<PlaybackState>? _playbackSub;
  PlayerHandler? _handler;
  DateTime _lastPositionPaint = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _loadSeekStep();
    _listenToPlayer();
  }

  Future<void> _loadSeekStep() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _seekStepSeconds = (prefs.getInt('seek_step_seconds') ?? 5).clamp(1, 15));
    final handler = _handler ?? Provider.of<PlayerHandler>(context, listen: false);
    handler.seekStepNotifier.value = _seekStepSeconds;
    handler.seekStepNotifier.addListener(_onSeekStepChanged);
  }

  void _onSeekStepChanged() {
    if (mounted) {
      setState(() => _seekStepSeconds = Provider.of<PlayerHandler>(context, listen: false).seekStepNotifier.value);
    }
  }

  void _listenToPlayer() {
    final handler = Provider.of<PlayerHandler>(context, listen: false);
    _handler = handler;
    _position = handler.currentPosition;
    _duration = handler.currentDuration ?? handler.mediaItem.value?.duration ?? Duration.zero;
    if (_duration.inMilliseconds > 0) {
      _sliderValue = _fractionForRelative(_position);
    }
    handler.uiVisibleNotifier.addListener(_onUiVisibilityChanged);
    handler.playbackRangeNotifier.addListener(_onRangeChanged);
    handler.multiCutNotifier.addListener(_onRangeChanged);

    _positionSub = handler.positionStream.listen((position) {
      if (!mounted || _isScrubbing) return;

      if (_pendingSeekPosition != null) {
        // Catchup window: 1 s for local files, 3 s for streams.
        final window = _currentTrackIsStream ? const Duration(seconds: 3) : const Duration(seconds: 1);
        final diff = (position - _pendingSeekPosition!).abs();
        if (diff > window) {
          // Not caught up yet — keep showing pending position.
          return;
        }
        _pendingSeekPosition = null;
      }

      _position = position;
      if (_duration.inMilliseconds > 0) {
        _sliderValue = _fractionForRelative(_position);
      }
      final now = DateTime.now();
      if (!handler.uiVisibleNotifier.value || now.difference(_lastPositionPaint) < const Duration(milliseconds: 100)) {
        return;
      }
      _lastPositionPaint = now;
      setState(() {});
    });

    _durationSub = handler.durationStream.listen((duration) {
      if (duration != null && mounted) {
        _duration = duration;
        if (!_isScrubbing && _pendingSeekPosition == null) _sliderValue = _fractionForRelative(_position);
        if (handler.uiVisibleNotifier.value) setState(() {});
      }
    });

    _playbackSub = handler.playbackState.listen((state) {
      if (!mounted) return;

      // Determine if the current item is a stream.
      final handler2 = Provider.of<PlayerHandler>(context, listen: false);
      final currentId = handler2.mediaItem.value?.id ?? '';
      _currentTrackIsStream = currentId.startsWith('http://') || currentId.startsWith('https://');

      final isLoading = state.processingState == AudioProcessingState.loading;
      final isIdle = state.processingState == AudioProcessingState.idle;

      _isLoadingNewTrack = isLoading;

      if (isIdle) {
        _pendingSeekPosition = null;
        _position = Duration.zero;
        _sliderValue = 0.0;
      }
      // When a new track starts loading, clear stale pending seek.
      if (isLoading) {
        _pendingSeekPosition = null;
      }
      if (handler.uiVisibleNotifier.value) setState(() {});
    });
  }

  PlaybackRange get _range => _handler?.currentPlaybackRange ?? PlaybackRange.full;
  MultiCut? get _cut => _handler?.multiCutNotifier.value;
  Duration get _sourceDuration =>
      _range.isFull ? _duration : _handler?.currentSourceDuration ?? _duration + _range.start;
  Duration _sourcePosition(Duration position) => _cut?.sourcePositionAt(position) ?? _range.source(position);
  double _fractionForRelative(Duration position) => _sourceDuration.inMilliseconds <= 0
      ? 0
      : (_sourcePosition(position).inMilliseconds / _sourceDuration.inMilliseconds).clamp(0, 1);
  double _clampFraction(double value) {
    if (_range.isFull || _sourceDuration.inMilliseconds <= 0) return value.clamp(0, 1);
    final total = _sourceDuration.inMilliseconds;
    final bounded = _range.bounded(_sourceDuration);
    final start = bounded.start.inMilliseconds / total;
    final end = ((_range.end ?? _sourceDuration).inMilliseconds - 1).clamp(bounded.start.inMilliseconds, total) / total;
    return value.clamp(start, end);
  }

  void _onRangeChanged() {
    if (!mounted) return;
    _pendingSeekPosition = null;
    _position = _handler!.currentPosition;
    _sliderValue = _fractionForRelative(_position);
    setState(() {});
  }

  void _onUiVisibilityChanged() {
    final handler = _handler;
    if (!mounted || handler == null || !handler.uiVisibleNotifier.value) return;
    _lastPositionPaint = DateTime.fromMillisecondsSinceEpoch(0);
    _position = handler.currentPosition;
    _duration = handler.currentDuration ?? _duration;
    if (_duration.inMilliseconds > 0) {
      _sliderValue = _fractionForRelative(_position);
    }
    setState(() {});
  }

  @override
  void dispose() {
    _handler?.seekStepNotifier.removeListener(_onSeekStepChanged);
    _handler?.uiVisibleNotifier.removeListener(_onUiVisibilityChanged);
    _handler?.playbackRangeNotifier.removeListener(_onRangeChanged);
    _handler?.multiCutNotifier.removeListener(_onRangeChanged);
    _positionSub?.cancel();
    _durationSub?.cancel();
    _playbackSub?.cancel();
    super.dispose();
  }

  void _updateHoverPosition(double localX, double maxWidth) {
    if (maxWidth <= 0 || _duration.inMilliseconds <= 0) return;
    final ratio = ((localX - 12) / (maxWidth - 24).clamp(1, double.infinity)).clamp(0.0, 1.0);
    setState(() {
      _hoverX = localX;
      _hoverDuration = _sourceDuration * ratio;
    });
  }

  String _formatDuration(Duration duration, {required bool showHours}) {
    if (showHours) {
      final h = duration.inHours;
      final m = duration.inMinutes.remainder(60);
      final s = duration.inSeconds.remainder(60);
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    } else {
      final m = duration.inMinutes.remainder(60);
      final s = duration.inSeconds.remainder(60);
      return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
  }

  Duration get _displayPosition => _pendingSeekPosition ?? _position;

  double get _displaySliderValue {
    if (_pendingSeekPosition != null && _duration.inMilliseconds > 0) {
      return _fractionForRelative(_pendingSeekPosition!);
    }
    return _sliderValue.clamp(0.0, 1.0);
  }

  Future<void> _seekTo(PlayerHandler handler, Duration position) async {
    final revision = ++_seekRequestRevision;
    final trackId = handler.mediaItem.value?.id;
    try {
      await handler.seek(position);
    } catch (error) {
      debugPrint('[SeekBar] Seek failed: $error');
      if (!mounted || revision != _seekRequestRevision || handler.mediaItem.value?.id != trackId) return;
      setState(() {
        _pendingSeekPosition = null;
        _position = handler.currentPosition;
        _sliderValue = _fractionForRelative(_position);
      });
    }
  }

  @override
  Widget build(BuildContext context) => Directionality(textDirection: TextDirection.ltr, child: _buildBar(context));

  Widget _buildBar(BuildContext context) {
    final handler = Provider.of<PlayerHandler>(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primary = Theme.of(context).colorScheme.primary;

    final showHours = _sourceDuration.inHours >= 1;

    final previewBgColor = isDark ? const Color(0xFF242436) : primary;
    final previewTextColor = isDark ? primary : Colors.white;

    final timestampStyle = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.3,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );

    // Only a new source loading dims the bar. Buffering is transient and
    // should not make an already playable stream look disabled.
    final isDimmed = _isLoadingNewTrack;
    final activeTrackColor = isDimmed ? (isDark ? const Color(0xFF3D3D55) : const Color(0xFFABA8C8)) : primary;

    // Slider is disabled only while a NEW track is loading (not during seeks).
    final sliderDisabled = _isLoadingNewTrack;

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (!_range.isFull && !widget.slim)
          Tooltip(
            message: playbackRangeLabel(context, _range),
            child: SizedBox(
              width: 24,
              height: 30,
              child: IconButton(
                key: const Key('active-trim-indicator'),
                padding: EdgeInsets.zero,
                icon: Icon(Icons.content_cut_rounded, size: 15, color: primary),
                onPressed: handler.mediaItem.value == null
                    ? null
                    : () => showPlaybackRangeDialog(
                        context,
                        handler,
                        handler.mediaItem.value!.id,
                        handler.mediaItem.value!.title,
                      ),
              ),
            ),
          ),
        if (widget.showTimestamps) ...[
          Text(_formatDuration(_sourcePosition(_displayPosition), showHours: showHours), style: timestampStyle),
          const SizedBox(width: 8),
        ],
        if (widget.showSeekSteps)
          _SeekStepButton(
            label: '-$_seekStepSeconds',
            icon: Icons.replay_rounded,
            onPressed: sliderDisabled ? null : () => handler.seekBySeconds(-_seekStepSeconds),
          ),
        if (widget.showSeekSteps) const SizedBox(width: 6),

        // Spinner: only shown while a genuinely new track is loading.
        if (_isLoadingNewTrack)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 1.5,
                color: isDark ? const Color(0xFF64748B) : const Color(0xFF94A3B8),
              ),
            ),
          ),

        Flexible(
          flex: 2,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final maxWidth = constraints.maxWidth;

              return MouseRegion(
                cursor: SystemMouseCursors.click,
                onEnter: (_) => setState(() => _isHovering = true),
                onExit: (_) => setState(() => _isHovering = false),
                onHover: (event) => _updateHoverPosition(event.localPosition.dx, maxWidth),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        padding: widget.slim ? EdgeInsets.zero : null,
                        showValueIndicator: ShowValueIndicator.never,
                        activeTrackColor: activeTrackColor,
                        trackShape: _range.isFull || _sourceDuration.inMilliseconds <= 0
                            ? null
                            : CutSliderTrackShape(
                                startFraction: _range.start.inMilliseconds / _sourceDuration.inMilliseconds,
                                endFraction:
                                    (_range.end ?? _sourceDuration).inMilliseconds / _sourceDuration.inMilliseconds,
                                sections: _cut?.sections
                                    .map(
                                      (range) => (
                                        range.start.inMilliseconds / _sourceDuration.inMilliseconds,
                                        range.end!.inMilliseconds / _sourceDuration.inMilliseconds,
                                      ),
                                    )
                                    .toList(),
                              ),
                        inactiveTrackColor: Theme.of(context).colorScheme.outline,
                        thumbColor: isDimmed ? (isDark ? const Color(0xFF3D3D55) : const Color(0xFFABA8C8)) : primary,
                        tickMarkShape: SliderTickMarkShape.noTickMark,
                        trackHeight: _isHovering ? 4.0 : 3.0,
                        thumbShape: RoundSliderThumbShape(
                          enabledThumbRadius: (_isHovering && !sliderDisabled) ? 6.0 : 0.0,
                          elevation: 2,
                        ),
                        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12.0),
                        overlayColor: primary.withValues(alpha: 0.15),
                      ),
                      child: SizedBox(
                        height: widget.slim ? 16 : null,
                        child: Slider(
                          value: _isScrubbing ? _sliderValue.clamp(0.0, 1.0) : _displaySliderValue,
                          min: 0,
                          max: 1,
                          divisions: null,
                          onChanged: sliderDisabled
                              ? null
                              : (value) {
                                  setState(() {
                                    _isScrubbing = true;
                                    _sliderValue = _clampFraction(value);
                                  });
                                  _updateHoverPosition(value * maxWidth, maxWidth);
                                },
                          onChangeEnd: sliderDisabled
                              ? null
                              : (value) {
                                  final sourcePosition = _sourceDuration * _clampFraction(value);
                                  final newPosition =
                                      _cut?.editedPositionAt(sourcePosition) ??
                                      _range.relative(sourcePosition, sourceDuration: _sourceDuration);
                                  setState(() {
                                    _pendingSeekPosition = newPosition;
                                    _isScrubbing = false;
                                  });
                                  unawaited(_seekTo(handler, newPosition));
                                },
                        ),
                      ),
                    ),

                    // Floating timestamp preview
                    AnimatedPositioned(
                      duration: Duration(milliseconds: _isScrubbing ? 0 : 50),
                      curve: Curves.easeOutCubic,
                      left: (_hoverX - 28).clamp(0.0, maxWidth - 56),
                      top: -34,
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 150),
                        opacity: (_isHovering || _isScrubbing) && !_isLoadingNewTrack ? 1.0 : 0.0,
                        child: IgnorePointer(
                          child: Container(
                            width: 56,
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            decoration: BoxDecoration(
                              color: previewBgColor,
                              borderRadius: resonanceBorderRadius(context, 6),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.2),
                                  blurRadius: 8,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                            ),
                            child: Center(
                              child: Text(
                                _formatDuration(_hoverDuration, showHours: showHours),
                                style: TextStyle(
                                  color: previewTextColor,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.2,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        if (widget.showSeekSteps) const SizedBox(width: 8),
        if (widget.showSeekSteps)
          _SeekStepButton(
            label: '+$_seekStepSeconds',
            icon: Icons.redo_rounded,
            onPressed: sliderDisabled ? null : () => handler.seekBySeconds(_seekStepSeconds),
          ),
        if (widget.showTimestamps) ...[
          const SizedBox(width: 6),
          Text(_formatDuration(_sourceDuration, showHours: showHours), style: timestampStyle),
        ],
      ],
    );
  }
}

class _SeekStepButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  const _SeekStepButton({required this.label, required this.icon, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Tooltip(
      message: context.tr("{0} seconds", [label]),
      child: SizedBox(
        width: 36,
        height: 30,
        child: IconButton(
          onPressed: onPressed,
          padding: EdgeInsets.zero,
          icon: Icon(icon, size: 23, color: onPressed == null ? const Color(0xFF64748B) : primary),
        ),
      ),
    );
  }
}
