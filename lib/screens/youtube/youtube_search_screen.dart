import 'package:resonance/widgets/player/play_in_discord.dart';
import 'package:resonance/models/playback_queue_snapshot.dart';
import 'package:resonance/providers/theme_provider.dart';
import 'package:resonance/app/route_transitions.dart';
import 'package:resonance/widgets/youtube/youtube_artist_link.dart';
import 'package:resonance/l10n/app_strings.dart';
import 'package:resonance/app/theme.dart';
import 'dart:async';
import 'package:resonance/widgets/common/track_link_menu.dart';
import 'package:resonance/widgets/common/play_next_button.dart';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:provider/provider.dart';
import 'package:resonance/core/audio/audio_service.dart';
import 'package:resonance/core/storage/file_service.dart';
import 'package:resonance/models/track_source_record.dart';
import 'package:resonance/models/youtube_track.dart';
import 'package:resonance/models/youtube_search_source.dart';
import 'package:resonance/widgets/youtube/youtube_track_date_label.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:resonance/models/download_queue_entry.dart';
import 'package:resonance/screens/external_playlist/external_playlist_import_screen.dart';
import 'package:resonance/screens/player/standalone_player_screen.dart';
import 'package:resonance/screens/youtube/youtube_collection_screen.dart';
import 'package:resonance/services/external_playlist_service.dart';
import 'package:resonance/services/youtube_stats_service.dart';
import 'package:resonance/services/metadata_cache_service.dart';
import 'package:resonance/services/track_source_repository.dart';
import 'package:resonance/services/suggested_music_service.dart';
import 'package:resonance/services/download/download_queue_controller.dart';
import 'package:resonance/widgets/youtube/android_youtube.dart';
import 'package:resonance/widgets/youtube/download_queue_panel.dart';
import 'package:resonance/widgets/youtube/windows_youtube.dart';
import 'package:resonance/app/resonance_motion.dart';
import 'package:resonance/core/youtube/youtube_access_models.dart';
import 'package:resonance/core/youtube/youtube_failure_classifier.dart';
import 'package:resonance/services/youtube/youtube_access_service.dart';
import 'package:resonance/services/youtube/youtube_music_home_service.dart';
import 'package:resonance/services/youtube/youtube_music_library_service.dart';
import 'package:resonance/services/youtube/youtube_link_metadata_service.dart';
import 'package:resonance/services/youtube_playlist_import_service.dart';
import 'package:resonance/core/youtube/youtube_music_home_models.dart';
import 'package:resonance/screens/settings/youtube_access_screen.dart';
import 'package:resonance/widgets/youtube/youtube_failure_dialog.dart';

typedef YoutubeSearchLoader = Future<List<YoutubeTrack>> Function(String input, int limit);
typedef YoutubeSourceSearchLoader =
    Future<List<YoutubeTrack>> Function(String input, int limit, YoutubeSearchSource source);
typedef YoutubeSuggestionsLoader =
    Future<SuggestedMusicResult> Function({required bool refresh, required bool Function() isCancelled});
typedef YoutubeMusicHomeLoader = Future<YoutubeMusicHome> Function();

enum _SuggestionMode { resonance, youtubeMusic }

class YoutubeSearchScreen extends StatefulWidget {
  final int playlistNumber;
  final String playlistName;
  final String? initialQuery;
  final String? recognitionLabel;
  final YoutubeSearchLoader? searchLoader;
  final YoutubeSourceSearchLoader? sourceSearchLoader;
  final YoutubeSuggestionsLoader? suggestionsLoader;
  final YoutubeMusicHomeLoader? youtubeMusicHomeLoader;
  final Future<YoutubeMusicHomeShelf> Function()? playlistLibraryLoader;
  final YoutubeCollectionLoader? collectionLoader;
  final Duration previewDelay;
  final bool embedded;
  final bool startOnMusicHome;
  final bool searchOnly;
  final bool compactResults;
  final Future<void> Function(YoutubeTrack, List<YoutubeTrack>)? onPlay;
  final VoidCallback? onLibraryChanged;
  final VoidCallback? onOpenLibrary;

  const YoutubeSearchScreen({
    super.key,
    required this.playlistNumber,
    required this.playlistName,
    this.initialQuery,
    this.recognitionLabel,
    this.searchLoader,
    this.sourceSearchLoader,
    this.suggestionsLoader,
    this.youtubeMusicHomeLoader,
    this.playlistLibraryLoader,
    this.collectionLoader,
    this.previewDelay = const Duration(milliseconds: 120),
    this.embedded = false,
    this.startOnMusicHome = false,
    this.searchOnly = false,
    this.compactResults = false,
    this.onPlay,
    this.onLibraryChanged,
    this.onOpenLibrary,
  });

  @override
  State<YoutubeSearchScreen> createState() => _YoutubeSearchScreenState();
}

class _YoutubeSearchScreenState extends State<YoutubeSearchScreen> {
  static const _searchPageSize = 10;
  static const _maxSearchResults = 120;
  static const _loadMoreThreshold = 420.0;

  final _controller = TextEditingController();
  String _lastQueryText = '';
  YoutubeSearchSource _searchSource = YoutubeSearchSource.music;
  int _sourceRevision = 0;
  late final Future<void> _sourceReady;
  bool get _injectedSearch => widget.searchLoader != null || widget.sourceSearchLoader != null;
  final _resultsScrollController = ScrollController();
  final MediaDownloader _windows = MediaDownloader();
  final AndroidYoutubeDownloader _android = AndroidYoutubeDownloader();
  final SuggestedMusicService _suggestions = const SuggestedMusicService();
  String? _homeLanguage;
  YoutubeMusicHomeService get _youtubeMusicHome => YoutubeMusicHomeService(language: _homeLanguage ?? 'en');
  YoutubeMusicLibraryService get _playlistLibrary => YoutubeMusicLibraryService(language: _homeLanguage ?? 'en');
  final PlaylistProfileBuilder _profileBuilder = PlaylistProfileBuilder();
  List<YoutubeTrack> _results = const [];
  bool _loading = false;
  String? _error;
  String? _submittedSearchQuery;
  String? _loadMoreError;
  int _searchRequestLimit = _searchPageSize;
  bool _hasMoreSearchResults = false;
  bool _loadingMoreResults = false;
  String? _busyUrl;
  String? _playingUrl;
  int _playGeneration = 0;
  PlaylistProfile? _suggestionProfile;
  List<YoutubeTrack> _suggestionTracks = const [];
  bool _suggestionLoading = false;
  String? _suggestionError;
  _SuggestionMode _suggestionMode = _SuggestionMode.resonance;
  YoutubeMusicHome? _youtubeMusicHomeData;
  bool _youtubeMusicHomeLoading = false;
  String? _youtubeMusicHomeError;
  YoutubeMusicHomeShelf? _playlistLibraryData;
  bool _playlistLibraryLoading = false;
  String? _playlistLibraryError;
  int _refreshGeneration = 0;
  int _searchGeneration = 0;
  final FocusNode _searchFocus = FocusNode();
  int _suggestionGeneration = 0;
  int _homeGeneration = 0;
  int _statsGeneration = 0;
  Timer? _previewTimer;
  bool _waitingForPreview = false;
  final Map<String, Future<YoutubeTrack>> _linkLookups = {};

  @override
  void initState() {
    super.initState();
    _sourceReady = _restoreSearchSource();
    if (widget.startOnMusicHome) _suggestionMode = _SuggestionMode.youtubeMusic;
    _controller.addListener(_onQueryChanged);
    final initialQuery = widget.initialQuery?.trim() ?? '';
    if (initialQuery.isNotEmpty) {
      _controller.text = initialQuery;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _submit();
      });
    } else if (!widget.searchOnly) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_suggestionMode == _SuggestionMode.youtubeMusic) {
          unawaited(_loadYoutubeMusicHome());
        } else {
          unawaited(_loadSuggestions());
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final language = AppStrings.of(context).locale.languageCode;
    if (_homeLanguage == language) return;
    final previous = _homeLanguage;
    _homeLanguage = language;
    if (previous == null) return;
    // Invalidate old-language requests before they can paint their results.
    _homeGeneration++;
    _youtubeMusicHomeData = null;
    _youtubeMusicHomeError = null;
    _youtubeMusicHomeLoading = false;
    _playlistLibraryData = null;
    _playlistLibraryError = null;
    _playlistLibraryLoading = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _suggestionMode == _SuggestionMode.youtubeMusic && _controller.text.trim().isEmpty) {
        unawaited(_loadYoutubeMusicHome());
      }
    });
  }

  @override
  void dispose() {
    _previewTimer?.cancel();
    _searchGeneration++;
    _suggestionGeneration++;
    _homeGeneration++;
    _statsGeneration++;
    _controller.dispose();
    _searchFocus.dispose();
    _resultsScrollController.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    if (_controller.text == _lastQueryText) return;
    _lastQueryText = _controller.text;
    _previewTimer?.cancel();
    final input = _controller.text.trim();
    final generation = ++_searchGeneration;
    _statsGeneration++;
    if (input.isNotEmpty) {
      if (Platform.isWindows) _windows.cancelBackgroundSearches();
      _suggestionGeneration++;
      _homeGeneration++;
      if (mounted) {
        setState(() {
          _loading = false;
          _waitingForPreview = true;
          _suggestionLoading = false;
          _youtubeMusicHomeLoading = false;
          _results = const [];
          _error = null;
          _submittedSearchQuery = null;
          _loadMoreError = null;
          _searchRequestLimit = _searchPageSize;
          _hasMoreSearchResults = false;
          _loadingMoreResults = false;
        });
      }
      _previewTimer = Timer(widget.previewDelay, () => unawaited(_loadPreview(input, generation)));
      return;
    }
    if (mounted) {
      setState(() {
        _loading = false;
        _waitingForPreview = false;
        _results = const [];
        _error = null;
      });
    }
    if (widget.searchOnly) return;
    if (_suggestionMode == _SuggestionMode.resonance && _suggestionProfile == null && !_suggestionLoading) {
      unawaited(_loadSuggestions());
    } else if (_suggestionMode == _SuggestionMode.youtubeMusic && _youtubeMusicHomeData == null) {
      unawaited(_loadYoutubeMusicHome());
    } else if (_suggestionMode == _SuggestionMode.youtubeMusic &&
        _playlistLibraryData == null &&
        _usesPlaylistLibrary) {
      unawaited(_loadPlaylistLibrary(_homeGeneration));
    }
  }

  void _selectSuggestionMode(_SuggestionMode mode) {
    if (_suggestionMode == mode) return;
    setState(() => _suggestionMode = mode);
    if (mode == _SuggestionMode.youtubeMusic && _youtubeMusicHomeData == null) {
      unawaited(_loadYoutubeMusicHome());
    } else if (mode == _SuggestionMode.youtubeMusic && _playlistLibraryData == null && _usesPlaylistLibrary) {
      unawaited(_loadPlaylistLibrary(_homeGeneration));
    } else if (mode == _SuggestionMode.resonance && _suggestionProfile == null && !_suggestionLoading) {
      unawaited(_loadSuggestions());
    }
  }

  Future<void> _restoreSearchSource() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString('youtube_search_source');
      if (!mounted || _sourceRevision != 0) return;
      setState(
        () => _searchSource =
            YoutubeSearchSource.values.where((s) => s.name == saved).firstOrNull ?? YoutubeSearchSource.music,
      );
    } catch (_) {
      /* Default to Music if preferences are unavailable. */
    }
  }

  Future<void> _selectSearchSource(YoutubeSearchSource source) async {
    if (_searchSource == source) return;
    ++_sourceRevision;
    _previewTimer?.cancel();
    ++_searchGeneration;
    ++_statsGeneration;
    _windows.cancelBackgroundSearches();
    setState(() {
      _searchSource = source;
      _loading = false;
      _waitingForPreview = false;
      _results = const [];
      _error = null;
      _submittedSearchQuery = null;
      _hasMoreSearchResults = false;
      _loadingMoreResults = false;
      _loadMoreError = null;
    });
    unawaited(() async {
      try {
        await (await SharedPreferences.getInstance()).setString('youtube_search_source', source.name);
      } catch (_) {}
    }());
    if (_controller.text.trim().isNotEmpty) await _submit();
  }

  Widget _buildSearchSourceTabs() => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: Wrap(
        children: [
          for (final source in YoutubeSearchSource.values)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 20),
              child: Semantics(
                selected: _searchSource == source,
                button: true,
                child: InkWell(
                  key: ValueKey('search-source-${source.name}'),
                  onTap: () => unawaited(_selectSearchSource(source)),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          width: 2,
                          color: _searchSource == source ? Theme.of(context).colorScheme.primary : Colors.transparent,
                        ),
                      ),
                    ),
                    child: Text(
                      source.label,
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: _searchSource == source
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );

  Future<void> _loadYoutubeMusicHome({bool refresh = false}) async {
    if (_controller.text.trim().isNotEmpty) return;
    final generation = ++_homeGeneration;
    final service = _youtubeMusicHome;
    if (_usesPlaylistLibrary) unawaited(_loadPlaylistLibrary(generation, refresh: refresh));
    setState(() {
      _youtubeMusicHomeLoading = true;
      _youtubeMusicHomeError = null;
    });
    try {
      if (!refresh && widget.youtubeMusicHomeLoader == null && _youtubeMusicHomeData == null) {
        final cached = await service.loadCached();
        if (!mounted || generation != _homeGeneration || _suggestionMode != _SuggestionMode.youtubeMusic) return;
        if (cached != null &&
            mounted &&
            generation == _homeGeneration &&
            _suggestionMode == _SuggestionMode.youtubeMusic) {
          setState(() {
            _youtubeMusicHomeData = cached;
            _youtubeMusicHomeLoading = false;
          });
          _warmHomeChoices(cached);
          unawaited(_expandYoutubeMusicHome(generation));
          return;
        }
      }
      final needsQuickPage = !refresh && widget.youtubeMusicHomeLoader == null && _youtubeMusicHomeData == null;
      final data =
          await (widget.youtubeMusicHomeLoader?.call() ??
              service.fetch(limit: needsQuickPage ? 6 : 24, forceRefresh: refresh));
      if (!mounted || generation != _homeGeneration || _suggestionMode != _SuggestionMode.youtubeMusic) return;
      setState(() {
        _youtubeMusicHomeData = data;
        _youtubeMusicHomeLoading = false;
      });
      if (widget.youtubeMusicHomeLoader == null) _warmHomeChoices(data);
      if (needsQuickPage) unawaited(_expandYoutubeMusicHome(generation));
    } catch (error) {
      if (!mounted || generation != _homeGeneration || _suggestionMode != _SuggestionMode.youtubeMusic) return;
      setState(() {
        _youtubeMusicHomeLoading = false;
        if (_youtubeMusicHomeData == null || (error is YoutubeFailure && error.isAccessFailure)) {
          _youtubeMusicHomeError = error is YoutubeFailure
              ? error.userMessage
              : 'Could not load YouTube Music home right now.';
        }
        if (error is YoutubeFailure && error.isAccessFailure) _playlistLibraryData = null;
      });
    }
  }

  void _warmHomeChoices(YoutubeMusicHome home) {
    unawaited(
      context.read<PlayerHandler>().warmStreamCandidates(
        home.shelves.expand((shelf) => shelf.tracks.map((track) => track.url)),
      ),
    );
  }

  bool get _usesPlaylistLibrary => widget.youtubeMusicHomeLoader == null || widget.playlistLibraryLoader != null;

  Future<void> _loadPlaylistLibrary(int generation, {bool refresh = false}) async {
    final access = YoutubeAccessService.active;
    final service = _playlistLibrary;
    final revision = access?.revision;
    bool isCurrent() =>
        mounted &&
        generation == _homeGeneration &&
        _suggestionMode == _SuggestionMode.youtubeMusic &&
        (widget.playlistLibraryLoader != null ||
            (identical(access, YoutubeAccessService.active) && access?.revision == revision));
    setState(() {
      _playlistLibraryLoading = true;
      _playlistLibraryError = null;
    });
    try {
      if (!refresh && widget.playlistLibraryLoader == null && _playlistLibraryData == null) {
        final cached = await service.loadCached();
        if (!isCurrent()) return;
        if (cached != null) setState(() => _playlistLibraryData = cached);
      }
      final data = await (widget.playlistLibraryLoader?.call() ?? service.fetch(forceRefresh: refresh));
      if (!isCurrent()) return;
      setState(() {
        _playlistLibraryData = data;
        _playlistLibraryLoading = false;
      });
    } catch (error) {
      if (!isCurrent()) return;
      setState(() {
        _playlistLibraryLoading = false;
        _playlistLibraryError = error is YoutubeFailure
            ? error.userMessage
            : 'Could not load your playlists. Tap to retry.';
        if (error is YoutubeFailure && error.isAccessFailure) _playlistLibraryData = null;
      });
    }
  }

  Widget _buildPlaylistLibrary() {
    final shelf = _playlistLibraryData;
    if (shelf != null && shelf.items.isNotEmpty) {
      return _YoutubeMusicShelf(
        shelf: shelf,
        busyUrl: _playingUrl ?? _busyUrl,
        onPlay: _play,
        onStream: _stream,
        onDownload: _download,
        onPlayCollection: _playCollection,
        onImportCollection: _importCollection,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr("Playlist Library"),
          style: Platform.isWindows
              ? Theme.of(context).textTheme.headlineSmall
              : Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 10),
        if (_playlistLibraryLoading)
          const SizedBox(width: 160, child: LinearProgressIndicator(minHeight: 2))
        else if (_playlistLibraryError != null)
          TextButton.icon(
            onPressed: () => _loadPlaylistLibrary(_homeGeneration, refresh: true),
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: Text(context.tr(_playlistLibraryError!)),
          )
        else
          Text(
            context.tr("Your saved YouTube Music playlists will appear here."),
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
  }

  Future<void> _expandYoutubeMusicHome(int generation) async {
    try {
      await Future<void>.delayed(const Duration(seconds: 2));
      for (var attempt = 0; attempt < 8; attempt++) {
        if (!mounted || generation != _homeGeneration || _suggestionMode != _SuggestionMode.youtubeMusic) return;
        if (!context.read<PlayerHandler>().playbackVisualNotifier.value.loading) break;
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (!mounted || generation != _homeGeneration || _suggestionMode != _SuggestionMode.youtubeMusic) return;
      if (context.read<PlayerHandler>().playbackVisualNotifier.value.loading) return;
      final data = await _youtubeMusicHome.fetch(limit: 24);
      if (!mounted || generation != _homeGeneration || _suggestionMode != _SuggestionMode.youtubeMusic) return;
      setState(() => _youtubeMusicHomeData = data);
      _warmHomeChoices(data);
    } catch (error) {
      if (error is YoutubeFailure && error.isAccessFailure && mounted && generation == _homeGeneration) {
        setState(() => _youtubeMusicHomeError = error.userMessage);
      }
      // Keep the quick shelves on ordinary network failures. Pull-to-refresh retries.
    }
  }

  Future<void> _loadSuggestions({bool refresh = false}) async {
    if (_controller.text.trim().isNotEmpty) return;
    if (refresh) _refreshGeneration++;
    final generation = ++_suggestionGeneration;
    setState(() {
      _suggestionLoading = true;
      _suggestionError = null;
      if (refresh) _suggestionTracks = const [];
    });
    try {
      bool isCancelled() => !mounted || generation != _suggestionGeneration || _controller.text.trim().isNotEmpty;
      final override = widget.suggestionsLoader;
      late final SuggestedMusicResult result;
      if (override != null) {
        result = await override(refresh: refresh, isCancelled: isCancelled);
      } else {
        final currentTrackId = context.read<PlayerHandler>().mediaItem.value?.id;
        final profile = await _profileBuilder.build(
          playlistNumber: widget.playlistNumber,
          playlistName: widget.playlistName,
          currentTrackId: currentTrackId,
        );
        if (isCancelled()) return;
        if (profile.isEmpty) {
          setState(() {
            _suggestionProfile = profile;
            _suggestionTracks = const [];
            _suggestionLoading = false;
          });
          return;
        }
        if (Platform.isWindows) await _windows.initBinaries();
        result = await _suggestions.generate(
          profile: profile,
          refreshGeneration: _refreshGeneration,
          search: Platform.isWindows
              ? (query) => _windows.search(query, background: true)
              : (query) => _android.search(query),
          isCancelled: isCancelled,
        );
      }
      if (isCancelled()) return;
      setState(() {
        _suggestionProfile = result.profile;
        _suggestionTracks = result.tracks;
        _suggestionLoading = false;
      });
      unawaited(_hydrateStats(result.tracks, suggestions: true));
    } on SuggestedMusicCancelled {
      if (mounted && generation == _suggestionGeneration) {
        setState(() => _suggestionLoading = false);
      }
      return;
    } catch (error) {
      if (!mounted || generation != _suggestionGeneration || _controller.text.trim().isNotEmpty) return;
      debugPrint('Suggested Music failed: $error');
      setState(() {
        _suggestionLoading = false;
        _suggestionError = error is YoutubeFailure
            ? error.userMessage
            : 'Could not build suggestions right now. Check the connection and try again.';
      });
      if (error is YoutubeFailure && error.isAccessFailure) {
        unawaited(showYoutubeFailure(context, error));
      }
    }
  }

  bool _isLink(String value) {
    final uri = Uri.tryParse(value);
    return uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty;
  }

  Future<List<YoutubeTrack>> _search(String input, {int limit = 10}) async {
    final loader = widget.searchLoader;
    if (loader != null) return loader(input, limit);
    await _sourceReady;
    final sourceLoader = widget.sourceSearchLoader;
    if (sourceLoader != null) return sourceLoader(input, limit, _searchSource);
    final fastLink = YoutubeTrack.fromVideoLink(input);
    if (fastLink != null) return [fastLink];
    if (Platform.isWindows) {
      _windows.cancelBackgroundSearches();
      await _windows.initBinaries();
    }
    if (_isLink(input)) {
      return [await (Platform.isWindows ? _windows.lookup(input) : _android.lookup(input))];
    }
    return Platform.isWindows
        ? _windows.search(input, limit: limit, source: _searchSource)
        : _android.search(input, limit: limit, source: _searchSource);
  }

  void _hydrateVideoLink(String input, int generation) {
    final quick = YoutubeTrack.fromVideoLink(input);
    if (quick == null || _injectedSearch) return;
    final handler = context.read<PlayerHandler>();
    final pending = _linkLookups.putIfAbsent(input, () async {
      final warmed = handler.warmStreamCandidates([quick.url]);
      final cached = await MetadataCacheService.get(quick.url);
      if (cached != null && cached.title != 'YouTube video' && cached.artist != 'Loading details…') {
        return YoutubeTrack(
          title: cached.title,
          artist: cached.artist,
          url: quick.url,
          thumbnailUrl: cached.artworkUrl ?? quick.thumbnailUrl,
        );
      }
      final fast = await const YoutubeLinkMetadataService().fetch(quick);
      if (fast != null) return fast;
      // A separate full extractor is the fallback for videos whose public
      // title/author endpoint is unavailable. Let playback resolution finish
      // first so the fallback does not compete with the user's tap.
      await warmed.timeout(const Duration(seconds: 8), onTimeout: () {});
      if (Platform.isWindows) await _windows.initBinaries();
      return (Platform.isWindows ? _windows.lookup(input) : _android.lookup(input)).timeout(
        const Duration(seconds: 15),
      );
    });
    unawaited(
      pending
          .then((track) async {
            if (!mounted || generation != _searchGeneration || input != _controller.text.trim()) return;
            await MetadataCacheService.set(track.url, track.title, track.artist, artworkUrl: track.thumbnailUrl);
            unawaited(handler.updateStandaloneStreamMetadata(track).catchError((Object _) {}));
            if (!mounted || generation != _searchGeneration) return;
            setState(
              () => _results = [
                for (final result in _results)
                  if (result.videoId == track.videoId)
                    track.copyWith(viewCount: result.viewCount, likeCount: result.likeCount)
                  else
                    result,
              ],
            );
          })
          .catchError((Object _) {})
          .whenComplete(() => _linkLookups.remove(input)),
    );
  }

  Future<void> _loadPreview(String input, int generation) async {
    if (!mounted || generation != _searchGeneration || input != _controller.text.trim()) return;
    try {
      final results = await _search(input, limit: 2);
      if (!mounted || generation != _searchGeneration || input != _controller.text.trim()) return;
      setState(() {
        _results = results.take(2).toList(growable: false);
        _waitingForPreview = false;
      });
      _hydrateVideoLink(input, generation);
      if (!_injectedSearch) {
        unawaited(context.read<PlayerHandler>().warmStreamCandidates(_results.map((track) => track.url)));
      }
      unawaited(_hydrateStats(_results, suggestions: false));
    } catch (_) {
      if (!mounted || generation != _searchGeneration || input != _controller.text.trim()) return;
      setState(() => _waitingForPreview = false);
    }
  }

  Future<void> _submit() async {
    final input = _controller.text.trim();
    if (input.isEmpty || _loading) return;
    _previewTimer?.cancel();
    final generation = ++_searchGeneration;
    _statsGeneration++;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _waitingForPreview = false;
      _error = null;
      _results = const [];
      _submittedSearchQuery = null;
      _loadMoreError = null;
      _searchRequestLimit = _searchPageSize;
      _hasMoreSearchResults = false;
      _loadingMoreResults = false;
    });
    try {
      final uri = Uri.tryParse(input);
      if (uri != null && YoutubeTrack.fromVideoLink(input) == null && YoutubePlaylistProvider.isPlaylistUri(uri)) {
        final imported = await Navigator.push<bool>(
          context,
          MaterialPageRoute(builder: (_) => ExternalPlaylistImportScreen(initialUrl: input, autoFetch: true)),
        );
        if (imported == true && mounted) {
          if (widget.embedded) {
            widget.onLibraryChanged?.call();
          } else {
            Navigator.pop(context);
          }
        }
        return;
      }
      final results = await _search(input);
      if (mounted && generation == _searchGeneration && input == _controller.text.trim()) {
        setState(() {
          _results = results.take(_searchPageSize).toList(growable: false);
          _submittedSearchQuery = _isLink(input) ? null : input;
          _searchRequestLimit = _searchPageSize;
          _hasMoreSearchResults = !_isLink(input) && results.length >= _searchPageSize;
        });
        _hydrateVideoLink(input, generation);
        if (!_injectedSearch) {
          unawaited(context.read<PlayerHandler>().warmStreamCandidates(_results.map((track) => track.url)));
        }
        unawaited(_hydrateStats(_results, suggestions: false));
      }
    } catch (error) {
      if (mounted && generation == _searchGeneration && input == _controller.text.trim()) {
        final failure = error is YoutubeFailure
            ? error
            : YoutubeFailureClassifier.classify(
                error,
                authenticated: YoutubeAccessService.active?.isConfigured ?? false,
                sourceUrl: _isLink(input) ? input : null,
              );
        setState(() => _error = failure.userMessage);
        if (failure.isAccessFailure) {
          unawaited(showYoutubeFailure(context, failure, sourceUrl: failure.sourceUrl));
        }
      }
    } finally {
      if (mounted && generation == _searchGeneration) setState(() => _loading = false);
    }
  }

  void _onResultsScroll(ScrollNotification notification) {
    // Only a user initiated scroll may request another page. Layout/metrics
    // updates after appending rows must never chain-load pages on their own.
    final userScroll = notification is UserScrollNotification && notification.direction != ScrollDirection.idle;
    final activeDrag = notification is ScrollUpdateNotification && notification.dragDetails != null;
    if (!userScroll && !activeDrag) {
      return;
    }
    if (!_resultsScrollController.hasClients || _resultsScrollController.position.extentAfter > _loadMoreThreshold) {
      return;
    }
    unawaited(_loadMoreSearchResults());
  }

  Future<void> _loadMoreSearchResults() async {
    final query = _submittedSearchQuery;
    if (query == null ||
        _loading ||
        _loadingMoreResults ||
        !_hasMoreSearchResults ||
        _results.isEmpty ||
        _results.length >= _maxSearchResults) {
      return;
    }
    final generation = _searchGeneration;
    final nextLimit = (_searchRequestLimit + _searchPageSize).clamp(1, _maxSearchResults).toInt();
    if (nextLimit <= _searchRequestLimit) {
      setState(() => _hasMoreSearchResults = false);
      return;
    }
    setState(() {
      _loadingMoreResults = true;
      _loadMoreError = null;
    });
    try {
      final results = await _search(query, limit: nextLimit);
      if (!mounted || generation != _searchGeneration || query != _controller.text.trim()) return;
      final existingUrls = _results.map((track) => track.url).toSet();
      final additions = results
          .where((track) => existingUrls.add(track.url))
          .take(_searchPageSize)
          .toList(growable: false);
      setState(() {
        _results = [..._results, ...additions].take(_maxSearchResults).toList(growable: false);
        _searchRequestLimit = nextLimit;
        _hasMoreSearchResults =
            _results.length < _maxSearchResults && results.length >= nextLimit && additions.isNotEmpty;
      });
      if (additions.isNotEmpty) unawaited(_hydrateStats(additions, suggestions: false));
    } catch (error) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() => _loadMoreError = 'Could not load more results. Scroll to retry.');
      debugPrint('Could not load more YouTube results: $error');
    } finally {
      if (mounted && generation == _searchGeneration) setState(() => _loadingMoreResults = false);
    }
  }

  Future<void> _hydrateStats(List<YoutubeTrack> tracks, {required bool suggestions}) async {
    // An injected search backend owns its metadata contract as well. This is
    // important for deterministic tests and for embedders that do not ship
    // Resonance's native yt-dlp binaries.
    if (tracks.isEmpty || _injectedSearch) return;
    final generation = ++_statsGeneration;
    try {
      late List<YoutubeTrack> hydrated;
      if (Platform.isWindows) {
        hydrated = await _windows.hydrateStats(tracks);
      } else {
        hydrated = tracks;
      }
      hydrated = await const YoutubeStatsService().hydrateAll(hydrated);
      if (!mounted || generation != _statsGeneration) return;
      final byUrl = {for (final track in hydrated) track.url: track};
      setState(() {
        if (suggestions) {
          _suggestionTracks = [
            for (final track in _suggestionTracks)
              track.copyWith(viewCount: byUrl[track.url]?.viewCount, likeCount: byUrl[track.url]?.likeCount),
          ];
        } else {
          _results = [
            for (final track in _results)
              track.copyWith(viewCount: byUrl[track.url]?.viewCount, likeCount: byUrl[track.url]?.likeCount),
          ];
        }
      });
    } catch (error) {
      debugPrint('YouTube statistics hydration failed: $error');
    }
  }

  Future<void> _rememberSource(YoutubeTrack track, TrackSourceMethod method, {String? localPath}) async {
    final id = TrackSourceRepository.videoIdFromUrlOrId(track.url);
    if (id == null) return;
    await const TrackSourceRepository().saveSource(
      localPath: localPath ?? track.url,
      youtubeVideoId: id,
      method: method,
      lastVerifiedAt: DateTime.now().toUtc(),
    );
  }

  Future<void> _play(YoutubeTrack track) async {
    if (_playingUrl == track.url) return;
    final generation = ++_playGeneration;
    setState(() => _playingUrl = track.url);
    try {
      unawaited(
        _rememberSource(track, TrackSourceMethod.manuallySelected).catchError((Object error) {
          debugPrint('Could not remember YouTube source: $error');
        }),
      );
      if (!mounted) return;
      await _playStandaloneQueue(track, _standaloneSourceForCurrentView());
    } catch (error) {
      if (mounted && generation == _playGeneration) {
        await showYoutubeFailure(
          context,
          error,
          sourceUrl: track.url,
          actionLabel: context.tr("Could not play stream"),
        );
      }
    } finally {
      if (mounted && generation == _playGeneration) setState(() => _playingUrl = null);
    }
  }

  Future<void> _playStandaloneQueue(
    YoutubeTrack selected,
    List<YoutubeTrack> source, {
    bool relatedQueue = true,
  }) async {
    if (widget.onPlay case final play?) {
      await play(selected, source);
      return;
    }
    final queue = <StandaloneStreamQueueItem>[];
    final seen = <String>{};
    for (final item in source) {
      if (!seen.add(item.url)) continue;
      queue.add(
        StandaloneStreamQueueItem(
          url: item.url,
          title: item.title,
          artist: item.artist,
          thumbnailUrl: item.thumbnailUrl,
        ),
      );
    }
    if (seen.add(selected.url)) {
      queue.insert(
        0,
        StandaloneStreamQueueItem(
          url: selected.url,
          title: selected.title,
          artist: selected.artist,
          thumbnailUrl: selected.thumbnailUrl,
        ),
      );
    }
    final playback = context.read<PlayerHandler>().playStandaloneStream(
      url: selected.url,
      title: selected.title,
      artist: selected.artist,
      thumbnailUrl: selected.thumbnailUrl,
      queueItems: queue,
      queueIndex: queue.indexWhere((item) => item.url == selected.url),
      relatedQueue: relatedQueue,
      queueSurface: widget.searchOnly ? PlaybackQueueSurface.search : PlaybackQueueSurface.discover,
    );
    if (!mounted) {
      await playback;
      return;
    }
    final modernAndroid =
        Theme.of(context).platform == TargetPlatform.android && (context.read<ThemeProvider?>()?.modernLayout ?? false);
    final route = modernAndroid
        ? resonancePlayerRoute<String?>(
            context,
            (_) => StandalonePlayerScreen(onLibraryChanged: widget.onLibraryChanged),
          )
        : PageRouteBuilder<String?>(
            pageBuilder: (_, __, ___) => StandalonePlayerScreen(onLibraryChanged: widget.onLibraryChanged),
            transitionDuration: const Duration(milliseconds: 420),
            reverseTransitionDuration: const Duration(milliseconds: 420),
            transitionsBuilder: resonanceFadeTransition,
          );
    final page = Navigator.push<String?>(context, route);
    try {
      await playback;
    } catch (_) {
      if (mounted && route.isCurrent && context.read<PlayerHandler>().mediaItem.value?.id == selected.url) {
        Navigator.pop(context);
      }
      rethrow;
    }
    unawaited(page);
  }

  Future<void> _playCollection(YoutubeMusicHomeItem item) async {
    if (item.playlistUrl == null) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => YoutubeCollectionScreen(
          item: item,
          loader: widget.collectionLoader,
          onPlay: (selected, tracks) async {
            unawaited(
              _rememberSource(selected, TrackSourceMethod.manuallySelected).catchError((Object error) {
                debugPrint('Could not remember YouTube source: $error');
              }),
            );
            await _playStandaloneQueue(selected, tracks, relatedQueue: false);
          },
        ),
      ),
    );
  }

  Future<void> _importCollection(YoutubeMusicHomeItem item, YoutubePlaylistImportMode mode) async {
    final playlistUrl = item.playlistUrl;
    if (playlistUrl == null) return;
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ExternalPlaylistImportScreen(initialUrl: playlistUrl, autoFetch: true, initialMode: mode),
      ),
    );
    if (mounted && widget.embedded) widget.onLibraryChanged?.call();
  }

  List<YoutubeTrack> _standaloneSourceForCurrentView() {
    if (_controller.text.trim().isNotEmpty) return _results;
    if (_suggestionMode == _SuggestionMode.resonance) return _suggestionTracks;
    return [for (final shelf in _youtubeMusicHomeData?.shelves ?? const <YoutubeMusicHomeShelf>[]) ...shelf.tracks];
  }

  Future<void> _stream(YoutubeTrack track) async {
    if (_busyUrl != null) return;
    setState(() => _busyUrl = track.url);
    try {
      await MetadataCacheService.set(track.url, track.title, track.artist, artworkUrl: track.thumbnailUrl);
      await _rememberSource(track, TrackSourceMethod.manuallySelected);
      await FileService().addToPlaylist(widget.playlistNumber, track.url);
      if (!mounted) return;
      if (widget.embedded) {
        widget.onLibraryChanged?.call();
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.tr("{0} added to {1}", [track.title, widget.playlistName]))));
      } else if (DownloadQueueController.instance.queueMode) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.tr("{0} added to {1}", [track.title, widget.playlistName]))));
      } else {
        Navigator.pop(context, track.url);
      }
    } catch (error) {
      if (mounted) {
        await showYoutubeFailure(context, error, sourceUrl: track.url, actionLabel: context.tr("Could not add stream"));
      }
    } finally {
      if (mounted) setState(() => _busyUrl = null);
    }
  }

  Future<void> _download(YoutubeTrack track) async {
    final queue = DownloadQueueController.instance;
    if (queue.queueMode) {
      unawaited(queue.enqueue(track, widget.playlistNumber).catchError((_) => null));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr("{0} queued", [track.title]))));
      return;
    }
    if (_busyUrl != null) return;
    setState(() => _busyUrl = track.url);
    try {
      final addedTrack = await queue.enqueue(track, widget.playlistNumber);
      if (addedTrack == null) return;
      if (mounted) {
        if (widget.embedded) {
          widget.onLibraryChanged?.call();
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(context.tr("{0} downloaded", [track.title]))));
        } else {
          Navigator.pop(context, addedTrack);
        }
      }
    } catch (error) {
      if (mounted) {
        await showYoutubeFailure(context, error, sourceUrl: track.url, actionLabel: context.tr("Download failed"));
      }
    } finally {
      if (mounted) {
        setState(() => _busyUrl = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: widget.embedded
          ? null
          : AppBar(
              title: Text(widget.recognitionLabel == null ? context.tr("Search") : context.tr("Song identified")),
              actions: [
                AnimatedBuilder(
                  animation: DownloadQueueController.instance,
                  builder: (context, _) => IconButton(
                    key: const Key('download-queue-toggle'),
                    tooltip: DownloadQueueController.instance.queueMode
                        ? context.tr("Disable download queue")
                        : context.tr("Enable download queue"),
                    onPressed: () =>
                        DownloadQueueController.instance.setQueueMode(!DownloadQueueController.instance.queueMode),
                    icon: Badge(
                      isLabelVisible: DownloadQueueController.instance.pendingCount > 0,
                      label: Text('${DownloadQueueController.instance.pendingCount}'),
                      child: Icon(
                        DownloadQueueController.instance.queueMode
                            ? Icons.playlist_add_check_circle_rounded
                            : Icons.playlist_add_rounded,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(34),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    widget.recognitionLabel == null
                        ? context.tr("Stream or download into {0}", [widget.playlistName])
                        : context.tr("{0} · choose the best YouTube match", [widget.recognitionLabel]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ),
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
        child: AnimatedBuilder(
          animation: DownloadQueueController.instance,
          builder: (context, _) {
            final queue = DownloadQueueController.instance;
            final showQueue = queue.queueMode;
            final search = Column(
              children: [
                if (!widget.compactResults ||
                    widget.searchOnly ||
                    _controller.text.trim().isNotEmpty ||
                    widget.recognitionLabel != null)
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 10),
                    child: TextField(
                      key: const Key('youtube-search-field'),
                      controller: _controller,
                      focusNode: _searchFocus,
                      autofocus: !widget.embedded,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _submit(),
                      onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
                      decoration: InputDecoration(
                        hintText: context.tr(
                          _searchSource == YoutubeSearchSource.music
                              ? 'Search YouTube Music or paste a link'
                              : "Search YouTube or paste a link",
                        ),
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: IconButton(
                          key: const Key('youtube-search-action'),
                          onPressed: _controller.text.isNotEmpty
                              ? () {
                                  _controller.clear();
                                  _searchFocus.requestFocus();
                                }
                              : _loading
                              ? null
                              : _submit,
                          tooltip: context.tr(_controller.text.isNotEmpty ? 'Clear search' : 'Search'),
                          icon: AnimatedSwitcher(
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 160),
                            transitionBuilder: (child, animation) => FadeTransition(
                              opacity: animation,
                              child: ScaleTransition(scale: animation, child: child),
                            ),
                            child: Icon(
                              _controller.text.isNotEmpty ? Icons.close_rounded : Icons.arrow_forward_rounded,
                              key: ValueKey(_controller.text.isNotEmpty),
                            ),
                          ),
                        ),
                        filled: widget.compactResults ? true : null,
                        fillColor: widget.compactResults ? Theme.of(context).colorScheme.surfaceContainer : null,
                        isDense: widget.compactResults ? true : null,
                        contentPadding: widget.compactResults
                            ? const EdgeInsets.symmetric(vertical: 14, horizontal: 16)
                            : null,
                        enabledBorder: widget.compactResults
                            ? OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none)
                            : null,
                        focusedBorder: widget.compactResults
                            ? OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(color: Theme.of(context).colorScheme.primary),
                              )
                            : null,
                      ),
                    ),
                  ),
                if (!widget.compactResults || widget.searchOnly || _controller.text.trim().isNotEmpty)
                  _buildSearchSourceTabs(),
                Expanded(child: _buildBody()),
                if (Platform.isAndroid && showQueue)
                  InkWell(
                    onTap: () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      showDragHandle: true,
                      builder: (_) => DraggableScrollableSheet(
                        expand: false,
                        initialChildSize: .55,
                        minChildSize: .25,
                        maxChildSize: .92,
                        builder: (_, __) => DownloadQueuePanel(controller: queue),
                      ),
                    ),
                    child: DownloadQueuePanel(controller: queue, compact: true),
                  ),
              ],
            );
            if (Platform.isWindows && showQueue) {
              return Row(
                children: [
                  Expanded(child: search),
                  VerticalDivider(width: 1, color: Theme.of(context).dividerColor),
                  SizedBox(width: 330, child: DownloadQueuePanel(controller: queue)),
                ],
              );
            }
            return search;
          },
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_controller.text.trim().isEmpty && widget.recognitionLabel == null && !widget.searchOnly) {
      return _buildSuggestions();
    }
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return _MessageState(icon: Icons.error_outline_rounded, title: context.tr("Search failed"), message: _error!);
    }
    if (_waitingForPreview) return const SizedBox.shrink();
    if (_results.isEmpty) {
      return _MessageState(
        icon: Icons.travel_explore_rounded,
        title: context.tr("Find something to play"),
        message: context.tr("Paste a video link or search by song, artist, or album."),
      );
    }
    return _buildResults(_results, paginate: _submittedSearchQuery != null);
  }

  Widget _buildSuggestions() {
    return Column(
      children: [
        _buildSuggestionModeSwitcher(),
        Expanded(
          child: _suggestionMode == _SuggestionMode.youtubeMusic
              ? _buildYoutubeMusicHome()
              : _buildResonanceSuggestions(),
        ),
      ],
    );
  }

  Widget _buildSuggestionModeSwitcher() {
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 12),
      child: Row(
        key: const Key('suggestions-mode-switcher'),
        children: [
          Expanded(
            child: _buildSuggestionTab(
              _SuggestionMode.resonance,
              widget.compactResults ? 'For you' : 'Resonance Suggestions',
              Icons.auto_awesome_rounded,
            ),
          ),
          Expanded(
            child: _buildSuggestionTab(
              _SuggestionMode.youtubeMusic,
              widget.compactResults ? 'YouTube Music' : 'YouTube Music Home',
              Icons.music_note_rounded,
            ),
          ),
          if (Platform.isWindows && _suggestionMode == _SuggestionMode.youtubeMusic)
            IconButton(
              tooltip: context.tr("Refresh home"),
              onPressed: () => _loadYoutubeMusicHome(refresh: true),
              icon: const Icon(Icons.refresh_rounded, size: 19),
            ),
        ],
      ),
    );
  }

  Widget _buildSuggestionTab(_SuggestionMode mode, String label, IconData icon) {
    final colors = Theme.of(context).colorScheme;
    final selected = _suggestionMode == mode;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: () => _selectSuggestionMode(mode),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: selected ? colors.primary : colors.outlineVariant, width: 2)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (!widget.compactResults || MediaQuery.textScalerOf(context).scale(1) <= 1.2) ...[
                Icon(icon, size: 18, color: selected ? colors.primary : colors.onSurfaceVariant),
                const SizedBox(width: 7),
              ],
              Flexible(
                child: Text(
                  context.tr(label),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    fontSize: widget.compactResults ? 13 : null,
                    color: selected ? colors.onSurface : colors.onSurfaceVariant,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildResonanceSuggestions() {
    if (_suggestionLoading) {
      return _MessageState(
        icon: Icons.auto_awesome_rounded,
        title: context.tr("Finding Suggested Music"),
        message: context.tr("Building a profile from this playlist and ranking nearby music…"),
        loading: true,
      );
    }
    final profile = _suggestionProfile;
    if (profile?.isEmpty == true) {
      return _MessageState(
        icon: Icons.playlist_add_rounded,
        title: context.tr("Add songs first"),
        message: context.tr("Suggested Music uses the songs in {0} to find related tracks.", [widget.playlistName]),
        actionLabel: context.tr("Back to playlist"),
        onAction: widget.embedded ? widget.onOpenLibrary : () => Navigator.pop(context),
      );
    }
    if (_suggestionError != null) {
      return _MessageState(
        icon: Icons.cloud_off_rounded,
        title: context.tr("Suggestions unavailable"),
        message: _suggestionError!,
        actionLabel: context.tr("Retry"),
        onAction: _loadSuggestions,
      );
    }
    if (_suggestionTracks.isEmpty) {
      return _MessageState(
        icon: Icons.music_off_rounded,
        title: context.tr("No valid suggestions found"),
        message: context.tr("The candidate searches did not return enough playable music outside this playlist."),
        actionLabel: context.tr("Try another set"),
        onAction: () => _loadSuggestions(refresh: true),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 4, 12, 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(context.tr("Suggested Music"), style: Theme.of(context).textTheme.titleLarge),
                    Text(
                      context.tr("Based on the songs in {0}", [widget.playlistName]),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              if (widget.compactResults)
                IconButton(
                  tooltip: context.tr('Refresh suggestions'),
                  onPressed: () => _loadSuggestions(refresh: true),
                  icon: const Icon(Icons.refresh_rounded, size: 21),
                )
              else
                TextButton.icon(
                  onPressed: () => _loadSuggestions(refresh: true),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(context.tr("Refresh suggestions")),
                ),
            ],
          ),
        ),
        Expanded(
          child: widget.compactResults
              ? LayoutBuilder(
                  builder: (context, constraints) {
                    final count = (constraints.maxWidth / 190).floor().clamp(constraints.maxWidth < 300 ? 1 : 2, 6);
                    final tileWidth = (constraints.maxWidth - 40 - (count - 1) * 18) / count;
                    return GridView.builder(
                      padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 24),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: count,
                        mainAxisSpacing: 20,
                        crossAxisSpacing: 18,
                        mainAxisExtent: tileWidth + 20 + 54 * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0),
                      ),
                      itemCount: _suggestionTracks.length,
                      itemBuilder: (context, index) {
                        final track = _suggestionTracks[index];
                        return _SuggestedTrackCard(
                          track: track,
                          busy: _playingUrl == track.url,
                          onPlay: () => _play(track),
                          onStream: () => _stream(track),
                          onDownload: () => _download(track),
                        );
                      },
                    );
                  },
                )
              : _buildResults(_suggestionTracks),
        ),
      ],
    );
  }

  Widget _buildYoutubeMusicHome() {
    final hasLibrary = _playlistLibraryData?.items.isNotEmpty == true;
    if (_youtubeMusicHomeLoading && _youtubeMusicHomeData == null && !hasLibrary) {
      return _MessageState(
        icon: Icons.music_note_rounded,
        title: context.tr("Loading YouTube Music Home"),
        message: context.tr("Reading your personalized shelves…"),
        loading: true,
      );
    }
    if (_youtubeMusicHomeError != null && !hasLibrary) {
      final configured = YoutubeAccessService.active?.isConfigured == true;
      return _MessageState(
        icon: configured ? Icons.cloud_off_rounded : Icons.lock_outline_rounded,
        title: configured ? context.tr("YouTube Music home unavailable") : context.tr("Connect YouTube access"),
        message: _youtubeMusicHomeError!,
        actionLabel: configured ? context.tr("Retry") : context.tr("Connect YouTube"),
        onAction: configured
            ? () => _loadYoutubeMusicHome(refresh: true)
            : () async {
                await Navigator.push<void>(context, MaterialPageRoute(builder: (_) => const YoutubeAccessScreen()));
                if (mounted && YoutubeAccessService.active?.isConfigured == true) _loadYoutubeMusicHome();
              },
      );
    }
    final home = _youtubeMusicHomeData;
    if ((home == null || home.isEmpty) && !hasLibrary) {
      return _MessageState(
        icon: Icons.music_off_rounded,
        title: context.tr("No YouTube Music shelves found"),
        message: context.tr("Your signed-in YouTube Music home did not return playable tracks."),
        actionLabel: context.tr("Retry"),
        onAction: () => _loadYoutubeMusicHome(refresh: true),
      );
    }
    final homeShelves = home?.shelves ?? const <YoutubeMusicHomeShelf>[];
    final libraryOffset = _usesPlaylistLibrary ? 1 : 0;
    final shelves = ListView.separated(
      key: const Key('youtube-music-home-shelves'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsetsDirectional.fromSTEB(Platform.isWindows ? 28 : 16, 4, Platform.isWindows ? 28 : 16, 36),
      itemCount: homeShelves.length + libraryOffset,
      separatorBuilder: (_, __) => SizedBox(height: Platform.isWindows ? 30 : 24),
      itemBuilder: (_, index) {
        final library = libraryOffset == 1 && index == 0;
        final shelf = library ? null : homeShelves[index - libraryOffset];
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1500),
            child: library
                ? _buildPlaylistLibrary()
                : _YoutubeMusicShelf(
                    shelf: shelf!,
                    busyUrl: _playingUrl ?? _busyUrl,
                    onPlay: _play,
                    onStream: _stream,
                    onDownload: _download,
                    onPlayCollection: _playCollection,
                    onImportCollection: _importCollection,
                  ),
          ),
        );
      },
    );
    if (Platform.isAndroid) {
      return RefreshIndicator(onRefresh: () => _loadYoutubeMusicHome(refresh: true), child: shelves);
    }
    return shelves;
  }

  Widget _buildResults(List<YoutubeTrack> tracks, {bool paginate = false}) => NotificationListener<ScrollNotification>(
    onNotification: (notification) {
      if (paginate) _onResultsScroll(notification);
      return false;
    },
    child: ListView.separated(
      controller: paginate ? _resultsScrollController : null,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 16, 24),
      itemCount:
          tracks.length +
          (paginate && (_hasMoreSearchResults || _loadingMoreResults || _loadMoreError != null) ? 1 : 0),
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (_, index) {
        if (index >= tracks.length) {
          return SizedBox(
            height: 56,
            child: Center(
              child: _loadingMoreResults
                  ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(
                      _loadMoreError ?? context.tr("Scroll to load more"),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
            ),
          );
        }
        final track = tracks[index];
        final pending = DownloadQueueController.instance.pendingEntryFor(track.url, widget.playlistNumber);
        final card = widget.compactResults
            ? _CompactResultRow(
                queueSurface: widget.searchOnly ? PlaybackQueueSurface.search : PlaybackQueueSurface.discover,
                track: track,
                busy: _playingUrl == track.url,
                queued: pending != null,
                onPlay: () => _play(track),
                onStream: () => _stream(track),
                onDownload: () => _download(track),
                fetchDates: !_injectedSearch,
              )
            : _ResultCard(
                queueSurface: widget.searchOnly ? PlaybackQueueSurface.search : PlaybackQueueSurface.discover,
                track: track,
                fetchDates: !_injectedSearch,
                busy: _busyUrl == track.url || _playingUrl == track.url,
                queued: pending != null,
                downloading: pending?.status == DownloadQueueStatus.downloading,
                progress: pending?.progress ?? 0,
                onPlay: () => _play(track),
                onStream: () => _stream(track),
                onDownload: () => _download(track),
              );
        return TweenAnimationBuilder<double>(
          key: ValueKey('result-${track.url}'),
          duration: resonanceDuration(
            context,
            index < 8 ? resonanceMotion(context).contentTransition + Duration(milliseconds: index * 35) : Duration.zero,
          ),
          curve: resonanceMotion(context).emphasizedCurve,
          tween: Tween(begin: 0, end: 1),
          builder: (context, value, child) => Opacity(
            opacity: value,
            child: Transform.translate(offset: Offset(0, 14 * (1 - value)), child: child),
          ),
          child: card,
        );
      },
    ),
  );
}

String _localizedCollectionSubtitle(BuildContext context, YoutubeMusicHomeItem item) {
  if (item.kind.toLowerCase() == 'playlist') {
    final count = RegExp(r'^([\d,.٠-٩]+) songs?$').firstMatch(item.subtitle);
    if (count != null) return context.tr('{0} songs', [count[1]]);
  }
  if (item.subtitle.toLowerCase() == item.kind.toLowerCase()) return context.tr(item.kind);
  return item.subtitle;
}

class _YoutubeMusicShelf extends StatelessWidget {
  final YoutubeMusicHomeShelf shelf;
  final String? busyUrl;
  final ValueChanged<YoutubeTrack> onPlay;
  final ValueChanged<YoutubeTrack> onStream;
  final ValueChanged<YoutubeTrack> onDownload;
  final ValueChanged<YoutubeMusicHomeItem> onPlayCollection;
  final void Function(YoutubeMusicHomeItem, YoutubePlaylistImportMode) onImportCollection;

  const _YoutubeMusicShelf({
    required this.shelf,
    required this.busyUrl,
    required this.onPlay,
    required this.onStream,
    required this.onDownload,
    required this.onPlayCollection,
    required this.onImportCollection,
  });

  @override
  Widget build(BuildContext context) {
    final normalizedTitle = shelf.title.toLowerCase();
    if (shelf.kind == 'quickPicks' ||
        shelf.kind == 'suggestions' ||
        normalizedTitle.contains('quick pick') ||
        normalizedTitle == 'suggestions') {
      return _QuickPickShelf(
        shelf: shelf,
        busyUrl: busyUrl,
        onPlay: onPlay,
        onStream: onStream,
        onDownload: onDownload,
      );
    }
    if ((shelf.kind == 'speedDial' || normalizedTitle.contains('speed dial')) && Platform.isAndroid) {
      return _MobileSpeedDialShelf(
        shelf: shelf,
        busyUrl: busyUrl,
        onPlay: onPlay,
        onStream: onStream,
        onDownload: onDownload,
      );
    }
    final desktop = Platform.isWindows;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Text(
            context.tr(shelf.title),
            style: desktop ? Theme.of(context).textTheme.headlineSmall : Theme.of(context).textTheme.titleLarge,
          ),
        ),
        const SizedBox(height: 10),
        _HorizontalShelfViewport(
          height: desktop ? 270 : 224,
          builder: (controller) => ListView.separated(
            controller: controller,
            scrollDirection: Axis.horizontal,
            itemCount: shelf.displayItems.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, index) {
              final item = shelf.displayItems[index];
              final track = item.track;
              final busy = busyUrl == (track?.url ?? item.playlistUrl);
              return SizedBox(
                width: desktop ? 196 : 154,
                child: _YoutubeMusicHomeCard(
                  item: item,
                  busy: busy,
                  onPlay: track != null
                      ? () => onPlay(track)
                      : item.playlistUrl != null
                      ? () => onPlayCollection(item)
                      : null,
                  onStream: track != null
                      ? () => onStream(track)
                      : item.playlistUrl != null
                      ? () => onImportCollection(item, YoutubePlaylistImportMode.stream)
                      : null,
                  onDownload: track != null
                      ? () => onDownload(track)
                      : item.playlistUrl != null
                      ? () => onImportCollection(item, YoutubePlaylistImportMode.download)
                      : null,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _YoutubeMusicHomeCard extends StatelessWidget {
  final YoutubeMusicHomeItem item;
  final bool busy;
  final VoidCallback? onPlay;
  final VoidCallback? onStream;
  final VoidCallback? onDownload;

  const _YoutubeMusicHomeCard({
    required this.item,
    required this.busy,
    required this.onPlay,
    required this.onStream,
    required this.onDownload,
  });

  @override
  Widget build(BuildContext context) {
    final playableTrack = item.track != null;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('youtube-home-card-${item.title}'),
        onTap: busy ? null : onPlay,
        splashFactory: InkRipple.splashFactory,
        child: Stack(
          children: [
            Positioned.fill(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AspectRatio(aspectRatio: 1.45, child: _Thumbnail(url: item.thumbnailUrl)),
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(10, 8, 8, 4),
                    child: Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: YoutubeArtistLink(
                      track:
                          item.track ??
                          YoutubeTrack(title: item.title, artist: item.subtitle, url: '', artistId: item.artistId),
                      child: Text(
                        _localizedCollectionSubtitle(context, item),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (!playableTrack)
                    Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(10, 0, 48, 12),
                      child: Text(
                        context.tr(item.kind),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    )
                  else
                    const SizedBox(height: 48),
                ],
              ),
            ),

            PositionedDirectional(
              end: 8,
              top: 72,
              child: playableTrack
                  ? IconButton.filled(
                      tooltip: context.tr("Play"),
                      onPressed: busy ? null : onPlay,
                      icon: busy
                          ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.play_arrow_rounded),
                    )
                  : Icon(item.kind.toLowerCase().contains('album') ? Icons.album_rounded : Icons.library_music_rounded),
            ),
            if (onStream != null && onDownload != null)
              PositionedDirectional(
                end: 0,
                bottom: 0,
                child: playableTrack
                    ? Row(
                        children: [
                          IconButton(
                            tooltip: context.tr("Add stream"),
                            onPressed: busy ? null : onStream,
                            icon: const Icon(Icons.sensors_rounded),
                          ),
                          IconButton(
                            tooltip: context.tr("Download"),
                            onPressed: busy ? null : onDownload,
                            icon: const Icon(Icons.download_rounded),
                          ),
                        ],
                      )
                    : PopupMenuButton<YoutubePlaylistImportMode>(
                        tooltip: context.tr("Playlist actions"),
                        enabled: !busy,
                        onSelected: (mode) => mode == YoutubePlaylistImportMode.stream ? onStream!() : onDownload!(),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: YoutubePlaylistImportMode.stream,
                            child: ListTile(
                              leading: Icon(Icons.sensors_rounded),
                              title: Text(context.tr("Stream playlist")),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                          PopupMenuItem(
                            value: YoutubePlaylistImportMode.download,
                            child: ListTile(
                              leading: Icon(Icons.download_rounded),
                              title: Text(context.tr("Download playlist")),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                        ],
                      ),
              ),
          ],
        ),
      ),
    );
  }
}

class _HorizontalShelfViewport extends StatefulWidget {
  final double height;
  final Widget Function(ScrollController controller) builder;

  const _HorizontalShelfViewport({required this.height, required this.builder});

  @override
  State<_HorizontalShelfViewport> createState() => _HorizontalShelfViewportState();
}

class _HorizontalShelfViewportState extends State<_HorizontalShelfViewport> {
  final ScrollController _controller = ScrollController();
  bool _canScrollBack = false;
  bool _canScrollForward = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_refreshControls);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshControls());
  }

  @override
  void didUpdateWidget(covariant _HorizontalShelfViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshControls());
  }

  @override
  void dispose() {
    _controller.removeListener(_refreshControls);
    _controller.dispose();
    super.dispose();
  }

  void _refreshControls() {
    if (!mounted || !_controller.hasClients) return;
    final position = _controller.position;
    final canBack = position.pixels > position.minScrollExtent + 1;
    final canForward = position.pixels < position.maxScrollExtent - 1;
    if (canBack == _canScrollBack && canForward == _canScrollForward) return;
    setState(() {
      _canScrollBack = canBack;
      _canScrollForward = canForward;
    });
  }

  void _scrollBy(double delta) {
    if (!_controller.hasClients) return;
    final position = _controller.position;
    final target = (position.pixels + delta).clamp(position.minScrollExtent, position.maxScrollExtent);
    _controller.animateTo(
      target.toDouble(),
      duration: resonanceDuration(context, const Duration(milliseconds: 220)),
      curve: Curves.easeOutCubic,
    );
  }

  void _dragBy(DragUpdateDetails details) {
    if (!_controller.hasClients) return;
    final position = _controller.position;
    final delta = position.axisDirection == AxisDirection.left ? details.delta.dx : -details.delta.dx;
    final target = (position.pixels + delta).clamp(position.minScrollExtent, position.maxScrollExtent);
    _controller.jumpTo(target.toDouble());
  }

  @override
  Widget build(BuildContext context) {
    final content = widget.builder(_controller);
    if (!Platform.isWindows) return SizedBox(height: widget.height, child: content);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return SizedBox(
      height: widget.height,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 34),
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                supportedDevices: const {PointerDeviceKind.mouse},
                onHorizontalDragUpdate: _dragBy,
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
                  child: Scrollbar(
                    controller: _controller,
                    thumbVisibility: true,
                    scrollbarOrientation: ScrollbarOrientation.bottom,
                    child: content,
                  ),
                ),
              ),
            ),
          ),
          PositionedDirectional(
            start: 0,
            child: AnimatedOpacity(
              opacity: _canScrollBack ? 1 : 0,
              duration: const Duration(milliseconds: 140),
              child: IconButton.filledTonal(
                key: const Key('youtube-shelf-scroll-left'),
                tooltip: context.tr(rtl ? 'Scroll right' : 'Scroll left'),
                onPressed: _canScrollBack ? () => _scrollBy(-520) : null,
                icon: Icon(rtl ? Icons.chevron_right_rounded : Icons.chevron_left_rounded),
              ),
            ),
          ),
          PositionedDirectional(
            end: 0,
            child: AnimatedOpacity(
              opacity: _canScrollForward ? 1 : 0,
              duration: const Duration(milliseconds: 140),
              child: IconButton.filledTonal(
                key: const Key('youtube-shelf-scroll-right'),
                tooltip: context.tr(rtl ? 'Scroll left' : 'Scroll right'),
                onPressed: _canScrollForward ? () => _scrollBy(520) : null,
                icon: Icon(rtl ? Icons.chevron_left_rounded : Icons.chevron_right_rounded),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MobileSpeedDialShelf extends StatelessWidget {
  final YoutubeMusicHomeShelf shelf;
  final String? busyUrl;
  final ValueChanged<YoutubeTrack> onPlay;
  final ValueChanged<YoutubeTrack> onStream;
  final ValueChanged<YoutubeTrack> onDownload;

  const _MobileSpeedDialShelf({
    required this.shelf,
    required this.busyUrl,
    required this.onPlay,
    required this.onStream,
    required this.onDownload,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.tr(shelf.title), style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        _HorizontalShelfViewport(
          height: 388,
          builder: (controller) => GridView.builder(
            controller: controller,
            scrollDirection: Axis.horizontal,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisExtent: 124,
              mainAxisSpacing: 10,
              crossAxisSpacing: 8,
            ),
            itemCount: shelf.tracks.length,
            itemBuilder: (_, index) {
              final track = shelf.tracks[index];
              final busy = busyUrl == track.url;
              return Material(
                borderRadius: resonanceBorderRadius(context, 16),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: busy ? null : () => onPlay(track),
                  splashFactory: InkRipple.splashFactory,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _Thumbnail(url: track.thumbnailUrl),
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [Colors.transparent, Color(0xcc000000)],
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                          ),
                        ),
                      ),
                      PositionedDirectional(
                        start: 8,
                        end: 28,
                        bottom: 8,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              track.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12),
                            ),
                            const SizedBox(height: 2),
                            YoutubeArtistLink(
                              track: track,
                              child: Text(
                                track.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Color(0xccffffff), fontSize: 10),
                              ),
                            ),
                          ],
                        ),
                      ),

                      PositionedDirectional(
                        end: 0,
                        top: 0,
                        child: PlayNextButton(
                          entry: PlaybackQueueEntry.youtube(track),
                          surface: PlaybackQueueSurface.discover,
                          color: Colors.white,
                          extent: 40,
                        ),
                      ),
                      PositionedDirectional(
                        end: 0,
                        bottom: 0,
                        child: TrackLinkMenu(
                          trackId: track.url,
                          tooltip: context.tr("More actions"),
                          enabled: !busy,
                          iconColor: Colors.white,
                          onExtraSelected: (value) {
                            if (value == discordMenuAction) {
                              unawaited(playYoutubeInDiscord(context, track));
                            } else if (value == 'stream') {
                              onStream(track);
                            } else if (value == 'download') {
                              onDownload(track);
                            }
                          },
                          extraEntries: [
                            if (discordActionAvailable(context)) discordMenuItem(context),
                            PopupMenuItem(value: 'stream', child: Text(context.tr("Add stream"))),
                            PopupMenuItem(value: 'download', child: Text(context.tr("Download"))),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _QuickPickShelf extends StatelessWidget {
  final YoutubeMusicHomeShelf shelf;
  final String? busyUrl;
  final ValueChanged<YoutubeTrack> onPlay;
  final ValueChanged<YoutubeTrack> onStream;
  final ValueChanged<YoutubeTrack> onDownload;

  const _QuickPickShelf({
    required this.shelf,
    required this.busyUrl,
    required this.onPlay,
    required this.onStream,
    required this.onDownload,
  });

  @override
  Widget build(BuildContext context) {
    final desktop = Platform.isWindows;
    final itemWidth = desktop ? 360.0 : 292.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr(shelf.title),
          style: desktop ? Theme.of(context).textTheme.headlineSmall : Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        _HorizontalShelfViewport(
          height: desktop ? 326 : 302,
          builder: (controller) => GridView.builder(
            controller: controller,
            scrollDirection: Axis.horizontal,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 4,
              mainAxisExtent: itemWidth,
              mainAxisSpacing: 10,
              crossAxisSpacing: 8,
            ),
            itemCount: shelf.tracks.length,
            itemBuilder: (_, index) {
              final track = shelf.tracks[index];
              final busy = busyUrl == track.url;
              return Material(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                borderRadius: resonanceBorderRadius(context, 14),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: busy ? null : () => onPlay(track),
                  splashFactory: InkRipple.splashFactory,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: Row(
                          children: [
                            AspectRatio(aspectRatio: 1, child: _Thumbnail(url: track.thumbnailUrl)),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                                  YoutubeArtistLink(
                                    track: track,
                                    child: Text(
                                      track.artist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context).textTheme.bodySmall,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            PlayNextButton(
                              entry: PlaybackQueueEntry.youtube(track),
                              surface: PlaybackQueueSurface.discover,
                            ),
                            const SizedBox(width: 48),
                          ],
                        ),
                      ),

                      PositionedDirectional(
                        end: 0,
                        top: 0,
                        bottom: 0,
                        child: TrackLinkMenu(
                          trackId: track.url,
                          tooltip: context.tr("More actions"),
                          enabled: !busy,
                          onExtraSelected: (value) {
                            if (value == discordMenuAction) {
                              unawaited(playYoutubeInDiscord(context, track));
                            } else if (value == 'stream') {
                              onStream(track);
                            } else if (value == 'download') {
                              onDownload(track);
                            }
                          },
                          extraEntries: [
                            if (discordActionAvailable(context)) discordMenuItem(context),
                            PopupMenuItem(value: 'stream', child: Text(context.tr("Add stream"))),
                            PopupMenuItem(value: 'download', child: Text(context.tr("Download"))),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _SuggestedTrackCard extends StatelessWidget {
  const _SuggestedTrackCard({
    required this.track,
    required this.busy,
    required this.onPlay,
    required this.onStream,
    required this.onDownload,
  });
  final YoutubeTrack track;
  final bool busy;
  final VoidCallback onPlay, onStream, onDownload;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: InkWell(
      onTap: onPlay,
      borderRadius: BorderRadius.circular(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: _Thumbnail(url: track.thumbnailUrl),
                ),
                PositionedDirectional(
                  end: 8,
                  bottom: 8,
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(color: Colors.black.withValues(alpha: .7), shape: BoxShape.circle),
                    child: busy
                        ? const Padding(
                            padding: EdgeInsets.all(9),
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 22),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, height: 1.3, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    YoutubeArtistLink(
                      track: track,
                      child: Text(
                        track.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
              PlayNextButton(entry: PlaybackQueueEntry.youtube(track), surface: PlaybackQueueSurface.discover),
              SizedBox(
                width: 28,
                height: 32,
                child: TrackLinkMenu(
                  trackId: track.url,
                  onExtraSelected: (action) {
                    if (action == discordMenuAction) unawaited(playYoutubeInDiscord(context, track));
                    if (action == 'stream') onStream();
                    if (action == 'download') onDownload();
                  },
                  extraEntries: [
                    PopupMenuItem(value: 'stream', child: Text(context.tr('Add stream'))),
                    if (discordActionAvailable(context)) discordMenuItem(context),
                    PopupMenuItem(value: 'download', child: Text(context.tr('Download'))),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

class _CompactResultRow extends StatelessWidget {
  const _CompactResultRow({
    required this.queueSurface,
    required this.track,
    required this.busy,
    required this.queued,
    required this.onPlay,
    required this.onStream,
    required this.onDownload,
    required this.fetchDates,
  });
  final YoutubeTrack track;
  final PlaybackQueueSurface queueSurface;
  final bool busy, queued, fetchDates;
  final VoidCallback onPlay, onStream, onDownload;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onPlay,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 56,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: busy
                      ? const Center(
                          child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                        )
                      : _Thumbnail(url: track.thumbnailUrl),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(
                        context,
                      ).textTheme.bodyMedium?.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 3),
                    YoutubeArtistLink(
                      track: track,
                      child: Text(
                        track.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 8,
                      children: [
                        if (track.formattedDuration.isNotEmpty)
                          Text(track.formattedDuration, style: Theme.of(context).textTheme.bodySmall),
                        if (track.viewCount != null)
                          Text(
                            context.tr('{0} views', [track.formattedViewCount]),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        if (track.likeCount != null)
                          Text(
                            context.tr('{0} likes', [track.formattedLikeCount]),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        YoutubeTrackDateLabel(track: track, fetch: fetchDates),
                      ],
                    ),
                  ],
                ),
              ),
              if (queued)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(Icons.downloading_rounded, size: 19),
                ),
              PlayNextButton(entry: PlaybackQueueEntry.youtube(track), surface: queueSurface),
              TrackLinkMenu(
                trackId: track.url,
                onExtraSelected: (action) {
                  if (action == discordMenuAction) unawaited(playYoutubeInDiscord(context, track));
                  if (action == 'stream') onStream();
                  if (action == 'download') onDownload();
                },
                extraEntries: [
                  PopupMenuItem(value: 'stream', child: Text(context.tr('Add stream'))),
                  if (discordActionAvailable(context)) discordMenuItem(context),
                  PopupMenuItem(value: 'download', enabled: !queued, child: Text(context.tr('Download'))),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  final YoutubeTrack track;
  final PlaybackQueueSurface queueSurface;
  final bool fetchDates;
  final bool busy;
  final bool queued;
  final bool downloading;
  final double progress;
  final VoidCallback onPlay;
  final VoidCallback onStream;
  final VoidCallback onDownload;

  const _ResultCard({
    required this.track,
    required this.queueSurface,
    this.fetchDates = true,
    required this.busy,
    required this.queued,
    required this.downloading,
    required this.progress,
    required this.onPlay,
    required this.onStream,
    required this.onDownload,
  });

  @override
  Widget build(BuildContext context) {
    final safeProgress = progress.clamp(0.0, 100.0);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 620;
          final thumbnail = _Thumbnail(url: track.thumbnailUrl);
          final details = Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(track.title, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    YoutubeArtistLink(
                      track: track,
                      child: Text(
                        track.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    if (track.formattedDuration.isNotEmpty)
                      Text('· ${track.formattedDuration}', style: Theme.of(context).textTheme.bodySmall),
                    YoutubeTrackDateLabel(track: track, fetch: fetchDates, separator: true),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 14,
                  runSpacing: 4,
                  children: [
                    _StatLabel(icon: Icons.visibility_rounded, value: track.formattedViewCount, label: 'views'),
                    _StatLabel(icon: Icons.thumb_up_alt_rounded, value: track.formattedLikeCount, label: 'likes'),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: busy ? null : onPlay,
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text(context.tr("Play")),
                    ),
                    PlayNextButton(entry: PlaybackQueueEntry.youtube(track), surface: queueSurface),
                    TrackLinkMenu(
                      trackId: track.url,
                      extraEntries: [if (discordActionAvailable(context)) discordMenuItem(context)],
                      onExtraSelected: (_) => playYoutubeInDiscord(context, track),
                    ),
                    TextButton.icon(
                      onPressed: busy ? null : onStream,
                      icon: const Icon(Icons.sensors_rounded),
                      label: Text(context.tr("Add stream")),
                    ),
                    TextButton.icon(
                      onPressed: busy || queued ? null : onDownload,
                      icon: Icon(
                        queued
                            ? downloading
                                  ? Icons.downloading_rounded
                                  : Icons.schedule_rounded
                            : Icons.download_rounded,
                      ),
                      label: Text(
                        queued
                            ? downloading
                                  ? context.tr("Downloading")
                                  : context.tr("Queued")
                            : context.tr("Download"),
                      ),
                    ),
                  ],
                ),
                if (downloading) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(child: LinearProgressIndicator(value: safeProgress / 100)),
                      const SizedBox(width: 12),
                      SizedBox(
                        width: 52,
                        child: Text(
                          '${safeProgress.toStringAsFixed(1)}%',
                          textAlign: TextAlign.end,
                          style: Theme.of(context).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          );
          if (compact) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [thumbnail, details]);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 240, child: thumbnail),
              Expanded(child: details),
            ],
          );
        },
      ),
    );
  }
}

class _StatLabel extends StatelessWidget {
  final IconData icon;
  final String value;
  final String label;

  const _StatLabel({required this.icon, required this.value, required this.label});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 15, color: Theme.of(context).colorScheme.onSurfaceVariant),
      const SizedBox(width: 5),
      Text(context.tr('{0} {1}', [value, context.tr(label)]), style: Theme.of(context).textTheme.labelMedium),
    ],
  );
}

class _Thumbnail extends StatelessWidget {
  final String? url;

  const _Thumbnail({required this.url});

  @override
  Widget build(BuildContext context) {
    final fallback = ColoredBox(
      color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
      child: Icon(Icons.music_video_rounded, size: 48, color: Theme.of(context).colorScheme.primary),
    );
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: url == null ? fallback : Image.network(url!, fit: BoxFit.cover, errorBuilder: (_, __, ___) => fallback),
    );
  }
}

class _MessageState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final bool loading;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _MessageState({
    required this.icon,
    required this.title,
    required this.message,
    this.loading = false,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (loading)
            const SizedBox.square(dimension: 44, child: CircularProgressIndicator())
          else
            Icon(icon, size: 52, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 16),
          Text(context.trRendered(title), style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(context.trRendered(message), textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onAction,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(context.tr(actionLabel!)),
            ),
          ],
        ],
      ),
    ),
  );
}
