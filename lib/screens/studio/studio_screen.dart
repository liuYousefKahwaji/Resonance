import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/audio/audio_envelope_analyzer.dart';
import '../../core/audio/audio_service.dart';
import '../../core/audio/multi_cut.dart';
import '../../core/audio/playback_preferences.dart';
import '../../core/audio/track_audio_edit_store.dart';
import '../../core/storage/file_service.dart';
import '../../l10n/app_strings.dart';
import '../../models/lyrics.dart';
import '../../models/youtube_track.dart';
import '../../services/download/download_queue_controller.dart';
import '../../services/download/native_download_package.dart';
import '../../services/google_drive/playlist_sync_service.dart';
import '../../services/lyrics_service.dart';
import '../../services/portable_file_export.dart';
import '../../services/reso_package.dart';
import '../../services/share_track.dart';
import '../../services/studio_library_data.dart';
import '../../services/track_artwork_service.dart';
import '../../services/track_file_sharing.dart';
import '../../services/track_source_repository.dart';
import '../../widgets/player/video_editor.dart';
import '../../widgets/player/trim_waveform.dart';
import '../../widgets/library/cover_crop_dialog.dart';
import 'studio_lyrics_editor.dart';
import 'playback_presets.dart';

Future<void> openStudio(
  BuildContext context,
  PlayerHandler handler,
  String path,
  String title, {
  bool editLyrics = false,
}) async {
  if (handler.isLockedMix(path)) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.tr('Add this track to a playlist to edit it.'))));
    return;
  }
  if (path.startsWith('http')) {
    if (TrackSourceRepository.videoIdFromUrlOrId(path) == null) return;
    final files = FileService();
    final playlist = await files.getActivePlaylistNumber();
    if (!context.mounted) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Download to edit')),
        content: Text(title),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(context.tr('Download'))),
        ],
      ),
    );
    if (accepted != true || !context.mounted) return;
    final queue = DownloadQueueController.instance;
    final origin = ModalRoute.of(context);
    final source = handler.mediaItem.value;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('Added to download queue'))));
    try {
      final local = await queue.enqueue(
        YoutubeTrack(url: path, title: title, artist: source?.id == path ? source?.artist ?? '' : ''),
        playlist,
      );
      if (local == null ||
          !context.mounted ||
          origin?.isCurrent == false ||
          handler.mediaItem.value?.id != source?.id) {
        return;
      }
      path = local;
    } catch (_) {
      // The queue shows the reason and retry controls.
      return;
    }
  }
  if (!context.mounted) return;
  await Navigator.of(
    context,
  ).push<void>(MaterialPageRoute(builder: (_) => _StudioPage(handler, path, title, editLyrics: editLyrics)));
}

typedef _Draft = ({
  TrackAudioSnapshot recipe,
  String title,
  String artist,
  String album,
  String year,
  LyricsDocument? lyrics,
  Uint8List? artwork,
});

enum _Tool { cuts, regions, playback, equalizer, effects, artwork, lyrics, metadata }

class _StudioPage extends StatefulWidget {
  const _StudioPage(this.handler, this.path, this.title, {required this.editLyrics});
  final PlayerHandler handler;
  final String path, title;
  final bool editLyrics;
  @override
  State<_StudioPage> createState() => _StudioPageState();
}

class _StudioPageState extends State<_StudioPage> with WidgetsBindingObserver {
  PlayerHandler get handler => widget.handler;
  ShareTrack? _source;
  _Draft? _working, _saved, _gestureStart;
  final _undo = <_Draft>[], _redo = <_Draft>[];
  final _analyzer = AudioEnvelopeAnalyzer(cacheNamespace: 'studio_waveforms', sampleRate: 4000);
  late _Tool _tool = widget.editLyrics ? _Tool.lyrics : _Tool.cuts;
  int _section = 0;
  bool _busy = false, _original = false, _zoom = false, _allowPop = false, _ownsPreview = false, _loop = false;
  String? _error;
  double _monitor = .5, _auditionRate = 1;
  Duration _position = Duration.zero;
  List<double> _peaks = const [];
  String? _regionId;
  PlaybackRange? _audition;
  EffectRegion? get _selectedRegion => recipe.adjustments.regions.where((r) => r.id == _regionId).firstOrNull;
  EditTimeline get _liveTimeline => _original
      ? EditTimeline(duration, (
          adjustments: PlaybackAdjustments(speed: _auditionRate),
          range: PlaybackRange.full,
          cut: null,
          position: null,
        ))
      : timeline;

  Timer? _rebuildOverlap;

  void _updateLivePreview() {
    _rebuildOverlap?.cancel();
    if (!_ownsPreview) return;
    final needsSource = handler.updateLiveStudio(widget.path, _liveTimeline, audition: _original ? null : _audition);
    if (!needsSource) return;
    _rebuildOverlap = Timer(const Duration(milliseconds: 350), () {
      if (mounted && _ownsPreview && handler.playbackRangePreviewNotifier.value?.playing == true) {
        unawaited(_play());
      }
    });
  }

  Timer? _checkpoint;
  Future<void> _writes = Future.value();
  late File _draftFile;
  String? _digest;
  bool _transportChange = false;
  bool get _dirty => _working != _saved;
  _Draft get data => _working!;
  Duration get duration => _source!.duration;
  TrackAudioSnapshot get recipe => data.recipe;
  EditTimeline get timeline => EditTimeline(duration, recipe);
  List<PlaybackRange> get sections =>
      recipe.cut?.sections ?? [PlaybackRange(start: recipe.range.start, end: recipe.range.end ?? duration)];

  @override
  void initState() {
    super.initState();
    _monitor = handler.volumeNotifier.value.clamp(0.0, 1.0);
    WidgetsBinding.instance.addObserver(this);
    handler.playbackRangePreviewNotifier.addListener(_previewChanged);
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final source = await ShareTrack.load(handler, widget.path, widget.title);
      final recipe = handler.isExternal(source.path) ? source.snapshot : await handler.savedTrackRecipe(source.path);
      final metadata = await StudioLibraryData.metadata(source.path);
      final draftFile = await StudioLibraryData.draftFile(source.path);
      final saved = (
        recipe: recipe,
        title: metadata?['title'] as String? ?? source.title,
        artist: metadata?['artist'] as String? ?? source.artist,
        album: metadata?['album'] as String? ?? '',
        year: metadata?['year'] as String? ?? '',
        lyrics: source.lyrics,
        artwork: source.art,
      );
      if (!mounted) return;
      _draftFile = draftFile;
      setState(() {
        _source = source;
        _saved = _working = saved;
      });
      unawaited(
        _analyzer.analyze(source.path).then((envelope) {
          if (mounted && envelope != null) setState(() => _peaks = envelope.samples);
        }),
      );
      _digest = await digestFile(File(source.path));
      if (!mounted || !await draftFile.exists() || !mounted) return;
      final draft = jsonDecode(await draftFile.readAsString()) as Map;
      if (!mounted || _dirty) return;
      if (draft['fingerprint'] != _digest) {
        _message('A saved draft belongs to an older copy of this audio.');
        return;
      }
      final resume = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.tr('Resume Studio draft?')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.tr('Discard'))),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(context.tr('Resume'))),
          ],
        ),
      );
      if (!mounted) return;
      if (resume == false) await draftFile.delete();
      if (resume != true) return;
      final rawLyrics = draft['lyrics'];
      final restored = (
        recipe: readRecipe(draft['recipe'] as Map),
        title: draft['title'] as String,
        artist: draft['artist'] as String,
        album: draft['album'] as String? ?? '',
        year: draft['year'] as String? ?? '',
        lyrics: rawLyrics is Map ? LyricsDocument.fromJson(Map<String, dynamic>.from(rawLyrics)) : null,
        artwork: draft['artwork'] is String ? base64Decode(draft['artwork'] as String) : null,
      );
      _change(restored);
      _position = Duration(milliseconds: (draft['position'] as int? ?? 0).clamp(0, duration.inMilliseconds));
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  void _message(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr(message))));
  }

  void _previewChanged() {
    final preview = handler.playbackRangePreviewNotifier.value;
    if (!mounted || !_ownsPreview || _transportChange) return;
    if (preview == null) {
      setState(() => _ownsPreview = false);
      return;
    }
    if (preview.path != widget.path) return;
    final position = preview.position;
    setState(() => _position = position);
    if (_loop && !preview.playing && !preview.loading && !_busy) {
      final bounds = _audibleBounds;
      if (position >= bounds.$2) unawaited(_play(from: bounds.$1));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      if (_ownsPreview) unawaited(handler.pauseStudioPreview());
      if (_dirty) unawaited(_saveDraft());
    }
  }

  @override
  void dispose() {
    _rebuildOverlap?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    handler.playbackRangePreviewNotifier.removeListener(_previewChanged);
    _checkpoint?.cancel();
    if (_dirty) unawaited(_saveDraft());
    _analyzer.cancel();
    if ((_ownsPreview || _transportChange) && handler.playbackRangePreviewNotifier.value?.path == widget.path) {
      unawaited(handler.stopPlaybackRangePreview());
    }
    super.dispose();
  }

  void _change(_Draft value, {bool dragging = false}) {
    if (value == _working) return;
    if (dragging) {
      _gestureStart ??= data;
    } else {
      _record(data);
    }
    setState(() => _working = value);
    _scheduleDraft();
    _updateLivePreview();
  }

  void _record(_Draft value) {
    _undo.add(value);
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
  }

  void _endGesture({bool audition = false}) {
    final start = _gestureStart;
    _gestureStart = null;
    if (start != null && start != data) setState(() => _record(start));
    if (audition) _updateLivePreview();
  }

  void _history(bool redo) {
    final from = redo ? _redo : _undo;
    if (from.isEmpty || _busy) return;
    (redo ? _undo : _redo).add(data);
    setState(() {
      _working = from.removeLast();
      _audition = null;
      _section = _section.clamp(0, sections.length - 1);
    });
    _scheduleDraft();
    _updateLivePreview();
  }

  void _scheduleDraft() {
    _checkpoint?.cancel();
    _checkpoint = Timer(const Duration(milliseconds: 500), () => unawaited(_saveDraft()));
  }

  Future<void> _saveDraft() {
    final draft = _working;
    if (draft == null || _digest == null || !_dirty) return _writes;
    final json = jsonEncode({
      'version': 1,
      'fingerprint': _digest,
      'position': _position.inMilliseconds,
      'recipe': recipeJson(draft.recipe),
      'title': draft.title,
      'artist': draft.artist,
      'album': draft.album,
      'year': draft.year,
      'lyrics': draft.lyrics?.toJson(),
      'artwork': draft.artwork == null ? null : base64Encode(draft.artwork!),
    });
    _writes = _writes
        .then((_) async {
          final partial = File('${_draftFile.path}.tmp');
          await partial.writeAsString(json, flush: true);
          await partial.rename(_draftFile.path);
        })
        .catchError((Object _) {
          _message('Could not save the Studio draft.');
        });
    return _writes;
  }

  Future<void> _removeDraft() async {
    _checkpoint?.cancel();
    await _writes;
    if (await _draftFile.exists()) await _draftFile.delete();
  }

  void _replace({
    PlaybackAdjustments? adjustments,
    List<PlaybackRange>? ranges,
    MultiCutTransition? transition,
    Duration? transitionDuration,
    bool dragging = false,
  }) {
    final cut = ranges == null && transition == null && transitionDuration == null
        ? recipe.cut
        : (ranges ?? sections).length < 2
        ? null
        : MultiCut(
            sections: ranges ?? sections,
            transition: transition ?? recipe.cut?.transition ?? MultiCutTransition.hardCut,
            transitionDuration: transitionDuration ?? recipe.cut?.transitionDuration ?? const Duration(seconds: 1),
          );
    if (ranges != null) _audition = null;
    var range = cut != null ? PlaybackRange.full : ranges?.singleOrNull ?? recipe.range;
    if (range.start == Duration.zero && range.end == duration) range = PlaybackRange.full;
    _change((
      recipe: (adjustments: adjustments ?? recipe.adjustments, range: range, cut: cut, position: recipe.position),
      title: data.title,
      artist: data.artist,
      album: data.album,
      year: data.year,
      lyrics: data.lyrics,
      artwork: data.artwork,
    ), dragging: dragging);
  }

  void _setSection(RangeValues value, {bool dragging = false}) {
    final next = sections.toList();
    next[_section] = PlaybackRange(
      start: Duration(milliseconds: value.start.round()),
      end: Duration(milliseconds: value.end.round()),
    );
    if (next[_section].start >= next[_section].end!) return;
    _replace(ranges: next, dragging: dragging);
  }

  void _addSection() {
    final next = sections.toList();
    final old = next[_section];
    final end = old.end ?? duration;
    final middle = old.start + (end - old.start) ~/ 2;
    if (end - old.start < const Duration(milliseconds: 200)) return;
    next[_section] = PlaybackRange(start: old.start, end: middle);
    next.insert(_section + 1, PlaybackRange(start: middle, end: end));
    _replace(ranges: next);
    setState(() => _section++);
  }

  (Duration, Duration) get _audibleBounds {
    if (_original) return (Duration.zero, duration);
    final audition = _audition;
    if (audition == null) return (sections.first.start, sections.last.end ?? duration);
    final retained = sections.where((r) => r.start < audition.end! && audition.start < r.end!);
    if (retained.isEmpty) return (sections.first.start, sections.last.end ?? duration);
    final first = retained.first;
    final last = retained.last;
    return (
      first.start > audition.start ? first.start : audition.start,
      last.end! < audition.end! ? last.end! : audition.end!,
    );
  }

  Future<void> _play({Duration? from}) async {
    if (_busy || _source == null) return;
    _rebuildOverlap?.cancel();
    final position = from ?? _position;
    final (first, end) = _audibleBounds;
    final start = position < first || position >= end ? first : position;
    setState(() => _busy = _transportChange = true);
    try {
      await handler.playLiveStudio(widget.path, start, _liveTimeline, _monitor, audition: _original ? null : _audition);
      if (!mounted) {
        if (handler.playbackRangePreviewNotifier.value?.path == widget.path) {
          await handler.stopPlaybackRangePreview();
        }
        return;
      }
      _ownsPreview = handler.playbackRangePreviewNotifier.value?.path == widget.path;
      if (!_ownsPreview) _message('Preview is unavailable while audio is interrupted or remotely controlled.');
    } catch (error) {
      _ownsPreview = false;
      _message('$error');
    } finally {
      if (mounted) setState(() => _busy = _transportChange = false);
    }
  }

  Future<void> _seek(Duration value) async {
    final audition = _audition;
    if (audition != null && (value < audition.start || value >= audition.end!)) {
      _audition = null;
      _updateLivePreview();
    }
    setState(() => _position = value);
    if (_ownsPreview) await handler.seekPlaybackRangePreview(value);
  }

  void _toggleOriginal() {
    setState(() {
      _original = !_original;
      _auditionRate = 1;
    });
    _updateLivePreview();
  }

  ShareTrack _snapshot() => ShareTrack(
    handler,
    widget.path,
    data.title,
    data.artist,
    recipe,
    duration,
    _source!.stamp,
    data.artwork,
    data.lyrics,
  );

  Future<void> _save() async {
    if (_busy || !_dirty) return;
    if (handler.isExternal(widget.path)) {
      await _saveCopy();
      return;
    }
    setState(() => _busy = true);
    try {
      await _source!.verify();
      final current = await handler.savedTrackRecipe(widget.path);
      if (jsonEncode(recipeJson(current)) != jsonEncode(recipeJson(_saved!.recipe))) {
        throw StateError('Saved settings changed. Save your edits as a copy.');
      }
      final path = widget.path;
      await StudioLibraryData.saveMetadata(
        path,
        title: data.title,
        artist: data.artist,
        album: data.album,
        year: data.year,
        sourceDigest: _digest ?? await digestFile(File(path)),
      );
      if (data.lyrics != _saved!.lyrics) await StudioLibraryData.saveLyrics(path, data.lyrics);
      if (data.artwork != _saved!.artwork) {
        if (data.artwork == null) {
          await const TrackArtworkService().embeddedChanged(path, removed: true);
        } else {
          await const TrackArtworkService().saveCover(path, data.artwork!);
        }
      }
      await handler.saveStudioRecipe(path, recipe);
      TrackArtworkService.notifyChanged(path);
      NativeDownloadPackage.requestRefresh(path);
      if (mounted) setState(() => _saved = data);
      await _removeDraft();
      _message('Edits saved');
    } catch (error) {
      _message('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveCopy() async {
    final files = FileService();
    final linked = PlaylistSyncService.instance.playlists.map((link) => link.number).toSet();
    final names = await files.getPlaylistNames()
      ..removeWhere((number, _) => number == FileService.favoritesPlaylistNumber || linked.contains(number));
    if (!mounted) return;
    final target = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(context.tr('Save a copy to local playlist')),
        children: [
          for (final entry in names.entries)
            SimpleDialogOption(onPressed: () => Navigator.pop(context, entry.key), child: Text(entry.value)),
          SimpleDialogOption(onPressed: () => Navigator.pop(context, -1), child: Text(context.tr('New playlist'))),
        ],
      ),
    );
    if (target == null || !mounted) return;
    setState(() => _busy = true);
    Directory? folder;
    try {
      await _source!.verify();
      final root = await Directory(
        p.join((await getApplicationSupportDirectory()).path, 'Saved tracks'),
      ).create(recursive: true);
      folder = await root.createTemp('studio-');
      final audio = await File(widget.path).copy(p.join(folder.path, p.basename(widget.path)));
      await StudioLibraryData.saveMetadata(
        audio.path,
        title: data.title,
        artist: data.artist,
        album: data.album,
        year: data.year,
        sourceDigest: _digest,
      );
      await StudioLibraryData.saveLyrics(audio.path, data.lyrics);
      if (data.artwork != null) await const TrackArtworkService().saveCover(audio.path, data.artwork!);
      await handler.installRecipe(audio.path, recipe);
      final repository = const TrackSourceRepository();
      final source = await repository.getSourceForTrack(widget.path);
      if (source != null) {
        await repository.saveSource(
          localPath: audio.path,
          youtubeVideoId: source.youtubeVideoId,
          method: source.method,
          createdAt: source.createdAt,
          keepCopies: true,
        );
      }
      final number = target == -1 ? await files.createNextPlaylist(activate: false) : target;
      await files.appendTrack(number, audio.path);
      folder = null;
      _message('Saved a copy');
    } catch (error) {
      if (folder != null && await folder.exists()) await folder.delete(recursive: true);
      _message('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export(String action) async {
    if (action == 'copy') return _saveCopy();
    if (action == 'apply') {
      if (_dirty) await _save();
      if (!mounted || _dirty) return;
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.tr('Apply effects to file')),
          content: Text('${data.title} · ${_time(timeline.length)}'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.tr('Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(context.tr('Apply'))),
          ],
        ),
      );
      if (accepted != true || !mounted) return;
      setState(() => _busy = true);
      try {
        await handler.applyTrackAudioToFile(widget.path, studio: true);
        if (mounted) {
          await _load();
          _message('Applied edits to the audio file.');
        }
      } catch (error) {
        _message('$error');
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    if (action == 'video') return _video();
    setState(() => _busy = true);
    try {
      final song = _snapshot();
      final mp3 = action.startsWith('mp3');
      final mix = action == 'mp3'
          ? Mix.rendered
          : action == 'mp3-original'
          ? Mix.original
          : Mix.values.byName(action);
      final file = await song.export(package: !mp3, mix: mix, includeLyrics: true);
      await savePortableFile(
        file.path,
        name: p.basename(file.path),
        protectedPath: widget.path,
        mime: mp3 ? 'audio/mpeg' : 'application/octet-stream',
      );
    } catch (error) {
      _message('$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _video({Duration? start, Duration? end}) async {
    if (_ownsPreview) await handler.pauseStudioPreview();
    if (!mounted) return;
    final file = await Navigator.push<File>(
      context,
      MaterialPageRoute(
        builder: (_) => VideoEditor(
          track: _snapshot(),
          edits: true,
          lyrics: data.lyrics != null,
          initialStart: start,
          initialEnd: end,
          selectLinesOnOpen: data.lyrics != null && start == null,
        ),
      ),
    );
    if (file != null) {
      if (Platform.isAndroid) {
        await shareTrackFile(file, document: true);
      } else {
        await savePortableFile(file.path, name: p.basename(file.path), mime: 'video/mp4');
      }
    }
  }

  Future<void> _pickArtwork() async {
    final result = await FilePicker.pickFiles(type: FileType.image);
    final path = result?.files.single.path;
    if (path == null || !mounted) return;
    try {
      if (await File(path).length() > 24 * 1024 * 1024) throw StateError('Choose a smaller image.');
      final buffer = await ui.ImmutableBuffer.fromFilePath(path);
      final codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (w, h) {
          final scale = (1400 / (w > h ? w : h)).clamp(0.0, 1.0);
          return ui.TargetImageSize(
            width: (w * scale).round().clamp(1, 1400),
            height: (h * scale).round().clamp(1, 1400),
          );
        },
      );
      try {
        final frame = await codec.getNextFrame();
        try {
          final bytes = (await frame.image.toByteData(format: ui.ImageByteFormat.png))?.buffer.asUint8List();
          if (mounted && bytes != null) _setArtwork(bytes);
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } catch (error) {
      _message('$error');
    }
  }

  void _setArtwork(Uint8List? image) => _change((
    recipe: recipe,
    title: data.title,
    artist: data.artist,
    album: data.album,
    year: data.year,
    lyrics: data.lyrics,
    artwork: image,
  ));

  Future<void> _back() async {
    if (_busy) return;
    if (_dirty) {
      final choice = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.tr('Unsaved Studio edits')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr('Stay'))),
            TextButton(onPressed: () => Navigator.pop(context, 'discard'), child: Text(context.tr('Discard'))),
            OutlinedButton(onPressed: () => Navigator.pop(context, 'draft'), child: Text(context.tr('Keep draft'))),
            FilledButton(onPressed: () => Navigator.pop(context, 'save'), child: Text(context.tr('Save edits'))),
          ],
        ),
      );
      if (choice == null || !mounted) return;
      if (choice == 'save') {
        await _save();
        if (_dirty) return;
      } else if (choice == 'discard') {
        _working = _saved;
        await _removeDraft();
      } else {
        await _saveDraft();
      }
    }
    if (!mounted) return;
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.pop(context);
    });
  }

  String _time(Duration value) {
    final ms = value.inMilliseconds;
    return '${(ms ~/ 60000).toString().padLeft(2, '0')}:${(ms ~/ 1000 % 60).toString().padLeft(2, '0')}.${(ms % 1000).toString().padLeft(3, '0')}';
  }

  RangeValues _values(PlaybackRange range) =>
      RangeValues(range.start.inMilliseconds.toDouble(), (range.end ?? duration).inMilliseconds.toDouble());

  Widget _waveform() {
    final region = switch (_tool) {
      _Tool.regions || _Tool.playback || _Tool.equalizer || _Tool.effects => _selectedRegion,
      _ => null,
    };
    final before = region == null ? null : recipe.adjustments.regions.where((r) => r.end <= region.start).lastOrNull;
    final after = region == null ? null : recipe.adjustments.regions.where((r) => r.start >= region.end).firstOrNull;
    final current = region == null ? sections[_section] : PlaybackRange(start: region.start, end: region.end);
    return TrimWaveform(
      duration: duration,
      values: _values(current),
      samples: _peaks,
      position: _position,
      zoomed: _zoom,
      enabled: !_busy,
      startLabel: _time(current.start),
      endLabel: _time(current.end ?? duration),
      otherSections: region != null
          ? [
              for (final r in recipe.adjustments.regions)
                if (r.id != region.id) _values(PlaybackRange(start: r.start, end: r.end)),
            ]
          : [
              for (final (index, section) in sections.indexed)
                if (index != _section) _values(section),
            ],
      startLimit: region != null
          ? before?.end.inMilliseconds.toDouble() ?? 0
          : _section > 0
          ? sections[_section - 1].end!.inMilliseconds.toDouble()
          : 0,
      endLimit: region != null
          ? after?.start.inMilliseconds.toDouble()
          : _section + 1 < sections.length
          ? sections[_section + 1].start.inMilliseconds.toDouble()
          : null,
      onChanged: (range) {
        if (region == null) {
          _setSection(range, dragging: true);
        } else {
          _putRegion(
            region.copyWith(
              start: Duration(milliseconds: range.start.round()),
              end: Duration(milliseconds: range.end.round()),
            ),
            dragging: true,
          );
        }
      },
      onChangeEnd: () => _endGesture(audition: true),
      onSeek: _seek,
    );
  }

  Widget _number(String label, double value, double min, double max, double step, ValueChanged<double>? change) {
    return Row(
      children: [
        SizedBox(width: 92, child: Text(context.tr(label))),
        IconButton(
          tooltip: context.tr('Decrease'),
          onPressed: change == null
              ? null
              : () {
                  change((value - step).clamp(min, max));
                  _endGesture(audition: true);
                },
          icon: const Icon(Icons.remove),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: ((max - min) / step).round(),
            onChanged: change,
            onChangeEnd: (_) => _endGesture(audition: true),
          ),
        ),
        Text(value.toStringAsFixed(step < 1 ? 2 : 0)),
        IconButton(
          tooltip: context.tr('Increase'),
          onPressed: change == null
              ? null
              : () {
                  change((value + step).clamp(min, max));
                  _endGesture(audition: true);
                },
          icon: const Icon(Icons.add),
        ),
      ],
    );
  }

  Widget _choice<T>(String title, T value, Iterable<T> choices, String Function(T) label, ValueChanged<T> change) =>
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(context.tr(title)),
        trailing: DropdownButton<T>(
          value: value,
          items: [for (final item in choices) DropdownMenuItem(value: item, child: Text(context.tr(label(item))))],
          onChanged: (item) {
            if (item != null) {
              change(item);
              _endGesture(audition: true);
            }
          },
        ),
      );

  Future<void> _editTime(bool start) async {
    final limits = _values(sections[_section]);
    final initial = start ? limits.start : limits.end;
    final input = TextEditingController(text: (initial / 1000).toStringAsFixed(3));
    final value = await showDialog<double>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr(start ? 'Start time in seconds' : 'End time in seconds')),
        content: TextField(
          controller: input,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onSubmitted: (_) => Navigator.pop(context, double.tryParse(input.text)),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context, double.tryParse(input.text)),
            child: Text(context.tr('Apply')),
          ),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => input.dispose());
    if (!mounted || value == null || !value.isFinite) return;
    final ms = value * 1000;
    final min = _section == 0 ? 0.0 : _values(sections[_section - 1]).end;
    final max = _section + 1 == sections.length
        ? duration.inMilliseconds.toDouble()
        : _values(sections[_section + 1]).start;
    if (start && ms >= min && ms < limits.end) _setSection(RangeValues(ms, limits.end));
    if (!start && ms <= max && ms > limits.start) _setSection(RangeValues(limits.start, ms));
  }

  bool _audible(EffectRegion region) => sections.any((cut) => region.intersects(cut.start, cut.end ?? duration));

  void _putRegion(EffectRegion region, {bool dragging = false}) {
    final others = recipe.adjustments.regions.where((r) => r.id != region.id);
    if (region.start < Duration.zero ||
        region.end > duration ||
        region.end <= region.start ||
        others.any((r) => r.intersects(region.start, region.end))) {
      if (!dragging) _message('Choose times within the track that do not overlap another region.');
      return;
    }
    if (_audition != null && _selectedRegion?.id == region.id) {
      _audition = _audible(region) ? PlaybackRange(start: region.start, end: region.end) : null;
    }
    final regions = [...others, region]..sort((a, b) => a.start.compareTo(b.start));
    _replace(
      adjustments: recipe.adjustments.copyWith(regions: regions),
      dragging: dragging,
    );
    if (!dragging) {
      if (_regionId != region.id) _audition = null;
      setState(() => _regionId = region.id);
      _updateLivePreview();
    }
  }

  Future<void> _editRegion({EffectRegion? region, PlaybackRange? cut}) async {
    if (region == null && recipe.adjustments.regions.length >= EffectRegion.limit) return;
    final start = region?.start ?? cut?.start ?? _position;
    final suggestion = start + const Duration(seconds: 10);
    final end = region?.end ?? cut?.end ?? (suggestion < duration ? suggestion : duration);
    var name = region?.name ?? context.tr('Region {0}', [recipe.adjustments.regions.length + 1]);
    var startText = (start.inMicroseconds / 1000000).toStringAsFixed(3);
    var endText = (end.inMicroseconds / 1000000).toStringAsFixed(3);
    final id = region?.id ?? DateTime.now().microsecondsSinceEpoch.toString();
    final result = await showDialog<EffectRegion>(
      context: context,
      builder: (context) {
        String? error;
        return StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: Text(context.tr(region == null ? 'Create region' : 'Edit region')),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    initialValue: name,
                    maxLength: 80,
                    decoration: InputDecoration(labelText: context.tr('Name')),
                    onChanged: (v) => name = v,
                  ),
                  TextFormField(
                    initialValue: startText,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(labelText: context.tr('Start time in seconds')),
                    onChanged: (v) => startText = v,
                  ),
                  TextFormField(
                    initialValue: endText,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(labelText: context.tr('End time in seconds'), errorText: error),
                    onChanged: (v) => endText = v,
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr('Cancel'))),
              FilledButton(
                onPressed: () {
                  final a = double.tryParse(startText.replaceAll(',', '.'));
                  final b = double.tryParse(endText.replaceAll(',', '.'));
                  if (a == null ||
                      b == null ||
                      !a.isFinite ||
                      !b.isFinite ||
                      a < 0 ||
                      b <= a ||
                      b * 1000000 > duration.inMicroseconds + 500) {
                    update(() => error = context.tr('Enter a valid start and end time.'));
                    return;
                  }
                  final from = Duration(microseconds: (a * 1000000).round());
                  final to = Duration(microseconds: (b * 1000000).round().clamp(0, duration.inMicroseconds));
                  final conflict = recipe.adjustments.regions
                      .where((r) => r.id != id && r.intersects(from, to))
                      .firstOrNull;
                  if (conflict != null) {
                    update(() => error = context.tr('Overlaps {0}', [conflict.name]));
                    return;
                  }
                  Navigator.pop(
                    context,
                    EffectRegion(
                      id: id,
                      name: name.trim().isEmpty ? context.tr('Region') : name.trim(),
                      start: from,
                      end: to,
                      overrides: region?.overrides ?? const {},
                    ),
                  );
                },
                child: Text(context.tr('Save')),
              ),
            ],
          ),
        );
      },
    );
    if (!mounted || result == null) return;
    _putRegion(result);
    setState(() => _tool = _Tool.regions);
  }

  Widget _scope() {
    final region = _selectedRegion;
    final regions = recipe.adjustments.regions;
    return Row(
      children: [
        Expanded(
          child: DropdownButton<String>(
            isExpanded: true,
            value: region?.id ?? '',
            items: [
              DropdownMenuItem(value: '', child: Text(context.tr('Entire track'))),
              for (final r in regions)
                DropdownMenuItem(
                  value: r.id,
                  child: Text('${r.name} · ${_time(r.start)}–${_time(r.end)}', overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (id) {
              setState(() {
                _regionId = id;
                _audition = null;
              });
              _updateLivePreview();
            },
          ),
        ),
        if (region != null && region.overrides.isNotEmpty)
          PopupMenuButton<String>(
            tooltip: context.tr('Use track values'),
            icon: const Icon(Icons.settings_backup_restore),
            itemBuilder: (context) => [
              PopupMenuItem(value: '', child: Text(context.tr('Reset region effects'))),
              for (final key in region.overrides.keys)
                PopupMenuItem(value: key, child: Text(context.tr('Reset {0}', [_overrideLabel(key)]))),
            ],
            onSelected: (key) => _putRegion(
              region.copyWith(
                overrides: key.isEmpty ? {} : {...region.overrides}
                  ..remove(key),
              ),
            ),
          ),
      ],
    );
  }

  String _overrideLabel(String key) {
    final band = key.startsWith('eq') ? int.tryParse(key.substring(2)) : null;
    if (band != null) {
      return equalizerBandLabels[band];
    }
    return switch (key) {
      'volumePercent' => context.tr('Volume'),
      'ratePreset' => context.tr('Rate preset'),
      'eqEnabled' || 'eqPreset' => context.tr('Equalizer'),
      'orbitEnabled' || 'orbitIntensity' || 'orbitSpeed' => context.tr('8D Audio'),
      'reverb' || 'reverbIntensity' => context.tr('Reverb'),
      'additionalEffect' || 'additionalIntensity' || 'echoDelayMs' => context.tr('Effect'),
      'speed' => context.tr('Speed'),
      'pitch' => context.tr('Pitch'),
      _ => key,
    };
  }

  List<Widget> _regionTools() {
    final region = _selectedRegion;
    return [
      _scope(),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.tonalIcon(
            onPressed: recipe.adjustments.regions.length >= EffectRegion.limit ? null : () => _editRegion(),
            icon: const Icon(Icons.add),
            label: Text(context.tr('Create region')),
          ),
          if (region != null) ...[
            OutlinedButton.icon(
              onPressed: () => _editRegion(region: region),
              icon: const Icon(Icons.edit),
              label: Text(context.tr('Edit region')),
            ),
            OutlinedButton.icon(
              onPressed: !_audible(region)
                  ? null
                  : () {
                      setState(() {
                        _original = false;
                        _audition = PlaybackRange(start: region.start, end: region.end);
                      });
                      unawaited(_play(from: _audibleBounds.$1));
                    },
              icon: const Icon(Icons.play_arrow),
              label: Text(context.tr('Audition region')),
            ),
            IconButton(
              tooltip: context.tr('Delete region'),
              icon: const Icon(Icons.delete_outline),
              onPressed: () {
                _audition = null;
                _replace(
                  adjustments: recipe.adjustments.copyWith(
                    regions: recipe.adjustments.regions.where((r) => r.id != region.id).toList(),
                  ),
                );
                setState(() => _regionId = null);
              },
            ),
          ],
        ],
      ),
      if (region != null && !_audible(region)) Text(context.tr('Outside current cuts')),
      if (_audition != null)
        TextButton(
          onPressed: () {
            setState(() => _audition = null);
            _updateLivePreview();
          },
          child: Text(context.tr('Return to full preview')),
        ),
      const SizedBox(height: 10),
      Text(context.tr('Select a region, then open Playback, Equalizer or Effects to change its sound.')),
    ];
  }

  Widget _regionLane() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: SizedBox(
      height: 24,
      child: LayoutBuilder(
        builder: (context, bounds) {
          final colors = Theme.of(context).colorScheme;
          final total = duration.inMicroseconds;
          return Stack(
            textDirection: TextDirection.ltr,
            children: [
              for (final region in recipe.adjustments.regions)
                Positioned(
                  left: bounds.maxWidth * (region.start.inMicroseconds / total).clamp(0, 1),
                  width:
                      bounds.maxWidth *
                      ((region.end.inMicroseconds.clamp(0, total) - region.start.inMicroseconds.clamp(0, total)) /
                          total),
                  top: 2,
                  bottom: 2,
                  child: Tooltip(
                    message: region.name,
                    child: Material(
                      color: !_audible(region)
                          ? colors.surfaceContainerHigh
                          : region.contains(_position)
                          ? colors.tertiary
                          : colors.tertiaryContainer,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(4),
                        side: BorderSide(color: region.id == _regionId ? colors.onSurface : colors.outlineVariant),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () {
                          setState(() {
                            _regionId = region.id;
                            _audition = null;
                            _tool = _Tool.regions;
                          });
                          _updateLivePreview();
                        },
                        child: Center(
                          child: Text(
                            region.name,
                            maxLines: 1,
                            overflow: TextOverflow.clip,
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: region.contains(_position) && _audible(region)
                                  ? colors.onTertiary
                                  : colors.onTertiaryContainer,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );

  Widget _toolContent() {
    final parent = recipe.adjustments;
    final region = _selectedRegion;
    final a = region?.resolve(parent) ?? parent;
    final effects = a.effects;
    void settings(PlaybackAdjustments value, {bool dragging = false}) {
      if (region == null) {
        _replace(
          adjustments: value.copyWith(regions: parent.regions),
          dragging: dragging,
        );
        return;
      }
      final old = EffectRegion.controls(a);
      final next = EffectRegion.controls(value);
      final overrides = {
        ...region.overrides,
        for (final entry in next.entries)
          if (old[entry.key] != entry.value) entry.key: entry.value,
      };
      _putRegion(region.copyWith(overrides: overrides), dragging: dragging);
    }

    void effect(SoundEffectsSettings value, {bool dragging = false}) =>
        settings(a.copyWith(effects: value), dragging: dragging);
    final children = switch (_tool) {
      _Tool.regions => _regionTools(),
      _Tool.cuts => <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final (index, _) in sections.indexed)
              ChoiceChip(
                label: Text(context.tr('Section {0}', [index + 1])),
                selected: index == _section,
                onSelected: (_) => setState(() => _section = index),
              ),
            if (sections.length < MultiCut.maxSections)
              ActionChip(
                avatar: const Icon(Icons.add),
                label: Text(context.tr('Split section')),
                onPressed: _addSection,
              ),
            if (sections.length > 1)
              ActionChip(
                avatar: const Icon(Icons.remove),
                label: Text(context.tr('Remove section')),
                onPressed: () {
                  final next = sections.toList()..removeAt(_section);
                  _replace(ranges: next);
                  setState(() => _section = _section.clamp(0, next.length - 1));
                },
              ),
            if (!recipe.range.isFull || recipe.cut != null)
              ActionChip(
                label: Text(context.tr('Use cut as region')),
                onPressed: () {
                  final cut = sections[_section];
                  final existing = recipe.adjustments.regions
                      .where((r) => r.start == cut.start && r.end == cut.end)
                      .firstOrNull;
                  if (existing != null) {
                    setState(() {
                      _regionId = existing.id;
                      _tool = _Tool.regions;
                    });
                  } else {
                    unawaited(_editRegion(cut: cut));
                  }
                },
              ),
            ActionChip(
              label: Text(context.tr('Reset cuts')),
              onPressed: () {
                _replace(
                  ranges: [PlaybackRange(start: Duration.zero, end: duration)],
                );
                setState(() => _section = 0);
              },
            ),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: TextButton.icon(
                icon: const Icon(Icons.first_page),
                label: Text(_time(sections[_section].start)),
                onPressed: () => _editTime(true),
              ),
            ),
            Expanded(
              child: TextButton.icon(
                icon: const Icon(Icons.last_page),
                label: Text(_time(sections[_section].end ?? duration)),
                onPressed: () => _editTime(false),
              ),
            ),
          ],
        ),
        if (recipe.cut != null)
          _choice(
            'Transition',
            recipe.cut!.transition,
            MultiCutTransition.values,
            (mode) => switch (mode) {
              MultiCutTransition.hardCut => 'Hard cut',
              MultiCutTransition.crossfade => 'Crossfade',
              MultiCutTransition.fadeOutIn => 'Fade out and in',
            },
            (mode) => _replace(transition: mode),
          ),
        if (recipe.cut != null && recipe.cut!.transition != MultiCutTransition.hardCut)
          _number(
            'Seconds',
            recipe.cut!.transitionDuration.inMilliseconds / 1000,
            0,
            8,
            .25,
            (n) => _replace(transitionDuration: Duration(milliseconds: (n * 1000).round()), dragging: true),
          ),
      ],
      _Tool.playback => [
        _scope(),
        PlaybackPresetBar(adjustments: a, onApply: settings),
        _choice(
          'Rate preset',
          a.ratePreset,
          PlaybackRatePreset.values,
          (item) => item == PlaybackRatePreset.manual ? 'Manual' : item.name,
          (value) => settings(a.copyWith(ratePreset: value)),
        ),
        _number(
          'Speed',
          a.speed,
          .5,
          2,
          .05,
          a.ratePreset == PlaybackRatePreset.manual
              ? (value) => settings(a.copyWith(speed: value), dragging: true)
              : null,
        ),
        _number(
          'Pitch',
          a.pitch,
          .5,
          2,
          .05,
          a.ratePreset == PlaybackRatePreset.manual
              ? (value) => settings(a.copyWith(pitch: value), dragging: true)
              : null,
        ),
        _number(
          region == null ? 'Track volume' : 'Region volume',
          a.volumePercent,
          -100,
          100,
          5,
          (value) => settings(a.copyWith(volumePercent: value), dragging: true),
        ),
        TextButton(
          onPressed: () async {
            final current = await handler.shareSnapshot(widget.path);
            if (mounted) settings(current.adjustments);
          },
          child: Text(context.tr('Start from current sound')),
        ),
      ],
      _Tool.equalizer => [
        _scope(),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(context.tr('Enable equalizer')),
          value: a.equalizer.enabled,
          onChanged: (value) => settings(a.copyWith(equalizer: a.equalizer.copyWith(enabled: value))),
        ),
        _choice(
          'Equalizer preset',
          a.equalizer.preset,
          EqualizerPreset.values,
          (preset) => preset.label,
          (value) => settings(a.copyWith(equalizer: a.equalizer.selectPreset(value))),
        ),
        for (final (index, label) in equalizerBandLabels.indexed)
          _number(label, a.equalizer.gainsDb[index], -12, 12, 1, (value) {
            final gains = a.equalizer.gainsDb.toList()..[index] = value;
            settings(
              a.copyWith(
                equalizer: a.equalizer.copyWith(preset: EqualizerPreset.custom, gainsDb: gains),
              ),
              dragging: true,
            );
          }),
      ],
      _Tool.effects => [
        _scope(),
        _choice(
          'Reverb',
          effects.reverb,
          ReverbMode.values,
          (mode) => mode.name,
          (value) => effect(effects.copyWith(reverb: value)),
        ),
        if (effects.reverb != ReverbMode.off)
          _number(
            'Reverb depth',
            effects.reverbIntensity,
            0,
            1,
            .05,
            (value) => effect(effects.copyWith(reverbIntensity: value), dragging: true),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('8D Audio'),
          value: effects.orbitEnabled,
          onChanged: (value) => effect(effects.copyWith(orbitEnabled: value)),
        ),
        if (effects.orbitEnabled) ...[
          _number(
            'Intensity',
            effects.orbitIntensity,
            0,
            1,
            .05,
            (value) => effect(effects.copyWith(orbitIntensity: value), dragging: true),
          ),
          _number(
            'Speed',
            effects.orbitSpeed,
            .5,
            2.5,
            .05,
            (value) => effect(effects.copyWith(orbitSpeed: value), dragging: true),
          ),
        ],
        _choice(
          'Effect',
          effects.additionalEffect,
          AdditionalAudioEffect.values,
          (value) => value.label,
          (value) => effect(effects.copyWith(additionalEffect: value)),
        ),
        if (effects.additionalEffect != AdditionalAudioEffect.off)
          _number(
            'Strength',
            effects.additionalIntensity,
            0,
            1,
            .05,
            (value) => effect(effects.copyWith(additionalIntensity: value), dragging: true),
          ),
        if (effects.additionalEffect == AdditionalAudioEffect.echo)
          _number(
            'Delay (ms)',
            effects.echoDelayMs,
            80,
            600,
            10,
            (value) => effect(effects.copyWith(echoDelayMs: value), dragging: true),
          ),
      ],
      _Tool.artwork => [
        if (data.artwork != null)
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 225),
              child: Image.memory(data.artwork!, fit: BoxFit.contain),
            ),
          ),
        Wrap(
          spacing: 8,
          children: [
            FilledButton.tonal(onPressed: _pickArtwork, child: Text(context.tr('Choose artwork'))),
            if (data.artwork != null)
              TextButton(
                onPressed: () async {
                  final edited = await showCoverCropDialog(context, data.artwork!);
                  if (edited != null && mounted) _setArtwork(edited);
                },
                child: Text(context.tr('Crop artwork')),
              ),
            TextButton(onPressed: () => _setArtwork(null), child: Text(context.tr('Remove'))),
            TextButton(onPressed: () => _setArtwork(_source?.art), child: Text(context.tr('Restore'))),
          ],
        ),
      ],
      _Tool.lyrics => [
        FilledButton.tonalIcon(
          icon: const Icon(Icons.timer_outlined),
          label: Text(context.tr('Edit and time lyrics')),
          onPressed: () async {
            if (_ownsPreview) await handler.pauseStudioPreview();
            if (!mounted) return;
            final document = await Navigator.push<LyricsDocument>(
              context,
              MaterialPageRoute(
                builder: (_) => StudioLyricsEditor(
                  initial: data.lyrics,
                  duration: duration,
                  title: data.title,
                  search: () => const LyricsService().fetch(
                    trackId: widget.path,
                    title: data.title,
                    artist: data.artist,
                    duration: duration,
                    forceRefresh: true,
                  ),
                  position: () => handler.playbackRangePreviewNotifier.value?.position ?? _position,
                  play: (position, rate) async {
                    _auditionRate = rate;
                    _original = true;
                    await _play(from: position);
                  },
                  pause: handler.pauseStudioPreview,
                  preview: handler.playbackRangePreviewNotifier,
                ),
              ),
            );
            if (!mounted) return;
            await handler.pauseStudioPreview();
            _auditionRate = 1;
            _original = false;
            _updateLivePreview();
            if (document != null && mounted) {
              _change((
                recipe: recipe,
                title: data.title,
                artist: data.artist,
                album: data.album,
                year: data.year,
                lyrics: document,
                artwork: data.artwork,
              ));
            }
          },
        ),
        if (data.lyrics != null) ...[
          Text(context.tr('{0} lines', [data.lyrics!.lines.length])),
          for (final line in data.lyrics!.lines.take(6)) Text(line.text),
          TextButton(onPressed: _video, child: Text(context.tr('Create video'))),
        ],
      ],
      _Tool.metadata => [
        for (final (key, value) in [
          ('Title', data.title),
          ('Artist', data.artist),
          ('Album', data.album),
          ('Year', data.year),
        ])
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(context.tr(key)),
            subtitle: Text(value),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => _editText(key, value),
          ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(context.tr('Source format')),
          subtitle: Text(p.extension(widget.path).toUpperCase()),
        ),
      ],
    };
    return ListView(padding: const EdgeInsets.all(16), children: children);
  }

  Future<void> _editText(String field, String initial) async {
    final input = TextEditingController(text: initial);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr(field)),
        content: TextField(
          controller: input,
          autofocus: true,
          maxLength: field == 'Year' ? 4 : 256,
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          FilledButton(onPressed: () => Navigator.pop(context, input.text.trim()), child: Text(context.tr('Save'))),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => input.dispose());
    if (value == null || !mounted || (field == 'Title' && value.isEmpty)) return;
    _change((
      recipe: recipe,
      title: field == 'Title' ? value : data.title,
      artist: field == 'Artist' ? value : data.artist,
      album: field == 'Album' ? value : data.album,
      year: field == 'Year' ? value : data.year,
      lyrics: data.lyrics,
      artwork: data.artwork,
    ));
  }

  String _label(_Tool tool) => context.tr(switch (tool) {
    _Tool.cuts => 'Cuts',
    _Tool.regions => 'Regions',
    _Tool.playback => 'Playback',
    _Tool.equalizer => 'Equalizer',
    _Tool.effects => 'Effects',
    _Tool.artwork => 'Artwork',
    _Tool.lyrics => 'Lyrics',
    _Tool.metadata => 'Metadata',
  });

  IconData _icon(_Tool tool) => switch (tool) {
    _Tool.regions => Icons.view_week_outlined,
    _Tool.cuts => Icons.content_cut,
    _Tool.playback => Icons.tune,
    _Tool.equalizer => Icons.equalizer,
    _Tool.effects => Icons.auto_awesome_outlined,
    _Tool.artwork => Icons.image_outlined,
    _Tool.lyrics => Icons.lyrics_outlined,
    _Tool.metadata => Icons.info_outline,
  };

  Widget _exportMenu() => PopupMenuButton<String>(
    enabled: !_busy && _source != null,
    tooltip: context.tr('Export'),
    onSelected: _export,
    itemBuilder: (_) => [
      for (final (id, label) in [
        ('copy', 'Save as copy'),
        if (handler.canApplyTrackAudio(widget.path, studio: true)) ('apply', 'Apply effects to file'),
        ('mp3', 'MP3 · Edited'),
        ('mp3-original', 'MP3 · Original'),
        ('original', 'RESO · Original'),
        ('editable', 'RESO · Editable'),
        ('locked', 'RESO · Locked'),
        ('rendered', 'RESO · Rendered'),
        ('video', 'Create video'),
      ])
        PopupMenuItem(value: id, child: Text(context.tr(label))),
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [Text(context.tr('Export')), const SizedBox(width: 4), const Icon(Icons.arrow_drop_down)],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final playing = _ownsPreview && handler.playbackRangePreviewNotifier.value?.playing == true;
    return PopScope(
      canPop: _allowPop || (!_dirty && !_busy),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_back());
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): () => unawaited(_save()),
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () => _history(false),
          const SingleActivator(LogicalKeyboardKey.keyY, control: true): () => _history(true),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            appBar: AppBar(
              title: Text(context.tr('Studio')),
              actions: [
                IconButton(
                  tooltip: context.tr('Undo'),
                  onPressed: _undo.isEmpty || _busy ? null : () => _history(false),
                  icon: const Icon(Icons.undo),
                ),
                IconButton(
                  tooltip: context.tr('Redo'),
                  onPressed: _redo.isEmpty || _busy ? null : () => _history(true),
                  icon: const Icon(Icons.redo),
                ),
                TextButton(onPressed: _dirty && !_busy ? _save : null, child: Text(context.tr('Save'))),
                _exportMenu(),
              ],
            ),
            body: _source == null
                ? Center(child: _error == null ? const CircularProgressIndicator() : Text(_error!))
                : SafeArea(
                    top: false,
                    child: LayoutBuilder(
                      builder: (context, box) {
                        final wide = box.maxWidth >= 1020;
                        final compact = box.maxHeight < 530;
                        return Column(
                          children: [
                            ListTile(
                              leading: ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: data.artwork == null
                                    ? const SizedBox.square(dimension: 44, child: Icon(Icons.music_note))
                                    : Image.memory(data.artwork!, width: 44, height: 44, fit: BoxFit.cover),
                              ),
                              title: Text(data.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Text('${data.artist} · ${_time(timeline.length)}'),
                              trailing: IconButton(
                                tooltip: context.tr('Zoom waveform'),
                                onPressed: () => setState(() => _zoom = !_zoom),
                                icon: Icon(_zoom ? Icons.zoom_out : Icons.zoom_in),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 16),
                              child: SizedBox(height: compact ? 75 : (wide ? 150 : 106), child: _waveform()),
                            ),
                            if (recipe.adjustments.regions.isNotEmpty) _regionLane(),
                            if (_busy) const LinearProgressIndicator(minHeight: 2),
                            Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: wide ? 10 : 1,
                              children: [
                                Text(_time(_position), textDirection: TextDirection.ltr),
                                IconButton(
                                  tooltip: context.tr('Back 5 seconds'),
                                  onPressed: _busy
                                      ? null
                                      : () => _seek(
                                          _position > const Duration(seconds: 5)
                                              ? _position - const Duration(seconds: 5)
                                              : Duration.zero,
                                        ),
                                  icon: const Icon(Icons.replay_5),
                                ),
                                IconButton.filled(
                                  tooltip: context.tr(playing ? 'Pause' : 'Play'),
                                  onPressed: _busy
                                      ? null
                                      : () {
                                          if (playing) {
                                            unawaited(handler.pauseStudioPreview());
                                          } else {
                                            _audition = null;
                                            unawaited(_play());
                                          }
                                        },
                                  icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                                ),
                                IconButton(
                                  tooltip: context.tr('Forward 5 seconds'),
                                  onPressed: _busy
                                      ? null
                                      : () {
                                          final next = _position + const Duration(seconds: 5);
                                          unawaited(_seek(next < duration ? next : duration));
                                        },
                                  icon: const Icon(Icons.forward_5),
                                ),
                                FilterChip(
                                  label: Text(context.tr('Original')),
                                  selected: _original,
                                  onSelected: _busy ? null : (_) => _toggleOriginal(),
                                ),
                                IconButton(
                                  tooltip: context.tr('Loop selection'),
                                  color: _loop ? theme.colorScheme.primary : null,
                                  onPressed: () => setState(() => _loop = !_loop),
                                  icon: const Icon(Icons.repeat),
                                ),
                                PopupMenuButton<double>(
                                  tooltip: context.tr('Preview volume'),
                                  icon: const Icon(Icons.volume_up_outlined),
                                  onSelected: (gain) {
                                    setState(() => _monitor = gain);
                                    if (_ownsPreview) unawaited(handler.setStudioPreviewVolume(gain));
                                  },
                                  itemBuilder: (_) => [
                                    for (final gain in [0.0, .25, .5, .75, 1.0])
                                      CheckedPopupMenuItem(
                                        value: gain,
                                        checked: _monitor == gain,
                                        child: Text('${(gain * 100).round()}%'),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                            const Divider(height: 1),
                            if (!wide)
                              SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                child: Row(
                                  children: [
                                    for (final tool in _Tool.values)
                                      Padding(
                                        padding: const EdgeInsetsDirectional.only(end: 8),
                                        child: ChoiceChip(
                                          selected: tool == _tool,
                                          label: Text(_label(tool)),
                                          onSelected: (_) => setState(() => _tool = tool),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            Expanded(
                              child: AbsorbPointer(
                                absorbing: _busy,
                                child: wide
                                    ? Row(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          SizedBox(
                                            width: 190,
                                            child: ListView(
                                              children: [
                                                for (final tool in _Tool.values)
                                                  ListTile(
                                                    leading: Icon(_icon(tool)),
                                                    title: Text(_label(tool)),
                                                    selected: _tool == tool,
                                                    onTap: () => setState(() => _tool = tool),
                                                  ),
                                              ],
                                            ),
                                          ),
                                          const VerticalDivider(width: 1),
                                          Expanded(child: _toolContent()),
                                        ],
                                      )
                                    : _toolContent(),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
