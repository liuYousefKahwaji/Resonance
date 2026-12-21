import 'package:resonance/services/discord_bot/controller.dart';
import 'screens/studio/whats_new.dart';
import 'screens/studio/playback_presets.dart';
import 'package:file_picker/file_picker.dart';
import 'services/external_open.dart';
import 'services/download/native_download_package.dart';
import 'package:resonance/widgets/youtube/download_queue_panel.dart';
import 'package:resonance/services/track_artwork_service.dart';
import 'package:resonance/widgets/player/playback_recovery_banner.dart';
import 'package:resonance/app/route_transitions.dart';
import 'package:resonance/widgets/common/resonance_dialog.dart';
import 'dart:async';
import 'package:resonance/widgets/library/modern_music_shell.dart';
import 'package:resonance/widgets/player/compact_player.dart';
import 'package:resonance/widgets/player/cinematic_intro.dart';
import 'package:resonance/widgets/library/playlist_sort_dialog.dart';
import 'package:resonance/widgets/library/favorite_tracks_button.dart';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:resonance/l10n/app_strings.dart';
import 'package:resonance/services/google_drive/playlist_sync_service.dart';
import 'package:resonance/widgets/library/listening_focus_tab.dart';
import 'package:resonance/providers/language_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:resonance/core/audio/audio_service.dart';
import 'package:resonance/core/storage/file_service.dart';
import 'package:resonance/platform/android/android_entrypoint_service.dart';
import 'package:resonance/screens/settings/settings_screen.dart';
import 'package:resonance/services/app_update_service.dart';
import 'package:resonance/services/update_discovery_coordinator.dart';
import 'package:resonance/services/update_test_profile.dart';
import 'package:resonance/widgets/app_update_prompt.dart';
import 'package:resonance/screens/external_playlist/external_playlist_import_screen.dart';
import 'package:resonance/screens/playlist_transfer/playlist_export_screen.dart';
import 'package:resonance/screens/playlist_transfer/playlist_import_screen.dart';
import 'package:resonance/screens/player/standalone_player_screen.dart';
import 'package:resonance/screens/onboarding/onboarding_screen.dart';
import 'package:resonance/services/playlist_transfer_codec.dart';
import 'package:resonance/services/playlist_transfer_export_service.dart';
import 'package:resonance/services/discord_presence_service.dart';
import 'package:resonance/services/android_shared_content_service.dart';
import 'package:resonance/services/android_playback_widget_service.dart';
import 'package:resonance/widgets/library/import_track_button.dart';
import 'package:resonance/widgets/library/track_list.dart';
import 'package:resonance/widgets/library/playlist_scroll_controller.dart';
import 'package:resonance/widgets/common/vice_city_title.dart';
import 'package:resonance/widgets/player/album_cover.dart';
import 'package:resonance/widgets/player/player_controls.dart';
import 'package:resonance/widgets/player/upcoming_queue.dart';
import 'package:resonance/providers/theme_provider.dart';
import 'package:resonance/app/theme.dart';
import 'package:resonance/app/resonance_motion.dart';
import 'package:resonance/app/now_playing_navigation.dart';
import 'package:resonance/screens/youtube/youtube_search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:metadata_god/metadata_god.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:just_audio/just_audio.dart' as ja;
import 'package:path/path.dart' as p;
import 'package:resonance/services/metadata_cache_service.dart';
import 'package:resonance/widgets/library/playlist_artwork.dart';
import 'package:resonance/services/music_recognition/music_recognition_service.dart';
import 'package:resonance/services/track_source_repository.dart';
import 'package:resonance/services/favorites_repository.dart';
import 'package:resonance/services/track_selection_service.dart';
import 'package:resonance/services/companion/companion_client_service.dart';
import 'package:resonance/services/companion/companion_server_service.dart';
import 'package:resonance/services/scroll_effects_preferences.dart';
import 'package:resonance/services/lyrics_display_preferences.dart';
import 'package:resonance/services/download/download_queue_controller.dart';
import 'package:resonance/services/sync/sync_session_service.dart';
import 'package:resonance/services/youtube/windows_ytdlp_runner.dart';
import 'package:resonance/services/youtube/youtube_access_service.dart';
import 'package:resonance/services/youtube/youtube_history_preferences.dart';
import 'package:resonance/services/youtube/youtube_history_service.dart';
import 'package:resonance/services/youtube/youtube_music_home_service.dart';
import 'package:resonance/services/youtube/youtube_playback_history_coordinator.dart';
import 'package:resonance/services/listening_history_repository.dart';
import 'package:resonance/services/listening_statistics.dart';
import 'package:resonance/screens/library/library_browser_screen.dart';
import 'package:resonance/widgets/playlist_offline_dialog.dart';
import 'package:resonance/services/playlist_offline_service.dart';
import 'package:resonance/services/local_playback_history_coordinator.dart';
import 'package:resonance/screens/history/history_screen.dart';
import 'package:resonance/screens/sync/sync_screens.dart';
import 'package:resonance/widgets/music_recognition/music_recognition_dialog.dart';
import 'package:resonance/widgets/youtube/windows_youtube.dart';
import 'package:resonance/widgets/youtube/youtube_failure_dialog.dart';

// Desktop-only imports — guarded at runtime with Platform checks
import 'package:resonance/platform/desktop/hotkey_service.dart'
    if (dart.library.html) 'package:resonance/platform/desktop/hotkey_service_stub.dart';
import 'package:resonance/platform/desktop/tray_settings.dart';
import 'package:resonance/platform/desktop/windows_startup.dart';
import 'package:resonance/platform/desktop/tray_service.dart';
import 'package:resonance/services/media_keys_service.dart';
import 'package:resonance/widgets/library/drop_overlay.dart';
import 'package:resonance/widgets/library/drop_zone.dart';
import 'package:window_manager/window_manager.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:desktop_drop/desktop_drop.dart';

//TODO: android; overflow and red flicker
//TODO: seek buttons (dont update)
//TODO: Taskbar buttons (dont work)
//TODO: album cover (downloads dont come with album cover)

bool get _isDesktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;
const _windowsShutdownChannel = MethodChannel('resonance/windows_shutdown');

void _shutdownLog(String event) {
  debugPrint('[Resonance shutdown ${DateTime.now().toIso8601String()}] $event');
}

String? _openingFile;
Future<void> main(List<String> args) async {
  if (Platform.isWindows &&
      ((args.length == 1 && !args.first.startsWith('--')) || (args.length == 2 && args.first == '--open-file'))) {
    _openingFile = args.last;
  }
  WidgetsFlutterBinding.ensureInitialized();
  await initializeUpdateTestProfile();
  if (Platform.isWindows || Platform.isAndroid) {
    mk.MediaKit.ensureInitialized();
  }
  await MetadataGod.initialize();
  unawaited(ExternalTrack.cleanup().catchError((_) {}));

  if (_isDesktop) {
    await windowManager.ensureInitialized();
    await windowManager.setPreventClose(true);
    if (Platform.isWindows && !updateTestMode) {
      try {
        await const WindowsStartup().refreshRegisteredPath();
      } catch (error) {
        _shutdownLog('Startup registration refresh failed: $error');
      }
    }
  }

  final session = await AudioSession.instance;
  await session.configure(AudioSessionConfiguration.music());

  final youtubeAccessService = YoutubeAccessService();
  await youtubeAccessService.initialize();
  WindowsYtdlpRunner.instance.configure(youtubeAccessService);
  youtubeAccessService.setWindowsTester(WindowsYtdlpRunner.instance.testAccess);
  youtubeAccessService.setWindowsCookieTester(WindowsYtdlpRunner.instance.testCookies);
  youtubeAccessService.setWindowsHomeTester(const YoutubeMusicHomeService().testWindowsAccess);
  var youtubeSearchRevision = youtubeAccessService.revision;
  youtubeAccessService.addListener(() {
    if (youtubeAccessService.revision == youtubeSearchRevision) return;
    youtubeSearchRevision = youtubeAccessService.revision;
    MediaDownloader.clearSearchCache();
  });
  final youtubeHistoryPreferences = await YoutubeHistoryPreferences.load();
  final youtubeHistoryService = YoutubeHistoryService(
    preferences: youtubeHistoryPreferences,
    access: youtubeAccessService,
  );
  final youtubeHistoryCoordinator = YoutubePlaybackHistoryCoordinator(
    reporter: youtubeHistoryService,
    isEnabled: () => youtubeHistoryPreferences.enabled,
  );
  await ListeningHistoryRepository.instance.initialize();
  await ListeningStatistics.instance.initialize();
  final localHistoryCoordinator = LocalPlaybackHistoryCoordinator(repository: ListeningHistoryRepository.instance);

  // Windows uses PlayerHandler directly. The app already owns its Windows
  // media keys/taskbar controls, and the optional audio_service_win plugin
  // previously added a second WinRT MediaPlayer/SMTC pipeline. That pipeline
  // could crash the process when Windows had no valid output endpoint. Keep
  // audio_service initialization on Android, where it provides the required
  // notification and background-service integration.
  final PlayerHandler handler;
  if (Platform.isWindows) {
    handler = PlayerHandler(
      youtubeAccessService: youtubeAccessService,
      youtubeHistoryCoordinator: youtubeHistoryCoordinator,
      localHistoryCoordinator: localHistoryCoordinator,
    );
  } else {
    handler = await AudioService.init<PlayerHandler>(
      builder: () => PlayerHandler(
        audioSession: session,
        youtubeAccessService: youtubeAccessService,
        youtubeHistoryCoordinator: youtubeHistoryCoordinator,
        localHistoryCoordinator: localHistoryCoordinator,
      ),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.resonance.audio',
        androidNotificationChannelName: 'Resonance Playback',
        androidNotificationIcon: 'mipmap/ic_launcher',
        androidStopForegroundOnPause: false,
        androidBrowsableRootExtras: {
          AndroidContentStyle.supportedKey: true,
          AndroidContentStyle.browsableHintKey: AndroidContentStyle.listItemHintValue,
          AndroidContentStyle.playableHintKey: AndroidContentStyle.listItemHintValue,
        },
      ),
    );
  }
  final themeProvider = ThemeProvider();
  final languageProvider = LanguageProvider();
  await languageProvider.initialize();
  SyncSessionService.instance.initialize(handler);
  if (Platform.isAndroid) {
    unawaited(AndroidPlaybackWidgetService.instance.attach(handler, themeProvider));
  }
  await ScrollEffectsPreferences.instance.initialize();
  await LyricsDisplayPreferences.instance.initialize();
  if (Platform.isWindows && !updateTestMode) {
    unawaited(CompanionServerService.instance.initialize(handler));
  } else if (Platform.isAndroid && !updateTestMode) {
    unawaited(CompanionClientService.instance.initialize());
  }

  if (_isDesktop && !updateTestMode) {
    await HotkeyService.init({
      'play_pause': handler.playPause,
      'next': handler.next,
      'previous': handler.previous,
      'seek_backward': () async => handler.seekBySeconds(-(await handler.getSeekStepSeconds())),
      'seek_forward': () async => handler.seekBySeconds(await handler.getSeekStepSeconds()),
      'volume_up': handler.incrementVolume,
      'volume_down': handler.decrementVolume,
      'speed_up': handler.incrementSpeed,
      'speed_down': handler.decrementSpeed,
    });
  }

  if (_isDesktop) {
    final settingsService = SettingsService();
    final trayMode = await settingsService.getTrayMode();
    if (Platform.isWindows) {
      try {
        await _windowsShutdownChannel.invokeMethod<void>('configure', {
          'closeToTray': trayMode == TrayMode.closeToTray,
        });
      } catch (error) {
        _shutdownLog('native close-mode configuration failed: $error');
      }
    }
    if (trayMode != TrayMode.noTray && !updateTestMode) {
      await TrayService.init(locale: languageProvider.locale);
    }
  }

  if (_isDesktop && !updateTestMode) {
    Future<void> syncLanguage() async {
      try {
        await windowManager.setTitle(AppStrings(languageProvider.locale).text('Resonance'));
        await TrayService.updateLocale(languageProvider.locale);
      } catch (error) {
        _shutdownLog('Desktop language update failed: $error');
      }
    }

    await syncLanguage();
    languageProvider.addListener(() => unawaited(syncLanguage()));
  }

  final prefs = await SharedPreferences.getInstance();
  final discordEnabled = prefs.getBool('discord_enabled') ?? true;
  if (_isDesktop && !updateTestMode) {
    unawaited(DiscordPresenceService().setEnabled(discordEnabled));
  }

  final favorites = FavoritesRepository();
  await favorites.refresh();
  PlaylistSyncService.instance
    ..readRecipeForSync = handler.readSyncTrackRecipe
    ..applyRecipeFromSync = handler.applySyncedTrackRecipe;
  NativeDownloadPackage.readSettings = (path) async =>
      (await handler.readSyncTrackRecipe(path)) ?? (await handler.shareSnapshot(path));
  unawaited(PlaylistSyncService.instance.start().catchError((Object _) {}));
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => DiscordBotController()),
        Provider<PlayerHandler>.value(value: handler),
        ChangeNotifierProvider<FavoritesRepository>.value(value: favorites),
        ChangeNotifierProvider<YoutubeAccessService>.value(value: youtubeAccessService),
        ChangeNotifierProvider<YoutubeHistoryPreferences>.value(value: youtubeHistoryPreferences),
        ChangeNotifierProvider<DownloadQueueController>.value(value: DownloadQueueController.instance),
        ChangeNotifierProvider<SyncSessionService>.value(value: SyncSessionService.instance),
        ChangeNotifierProvider<ThemeProvider>.value(value: themeProvider),
        ChangeNotifierProvider<LanguageProvider>.value(value: languageProvider),
      ],
      child: MainApp(handler: handler),
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(acknowledgeUpdateStartup(args));
    unawaited(runRequestedUpdateLab(args));
  });

  if (Platform.isWindows && args.contains('--launch-on-startup')) {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await windowManager.show();
      if (await windowManager.isMinimized()) await windowManager.restore();
      await windowManager.focus();
    });
  }

  // Start the small first Home page while the launch animation is visible.
  // The Discover screen joins this request or paints the saved shelves.
  if (youtubeAccessService.isConfigured && prefs.getString('listening_focus') == ListeningFocus.stream.name) {
    unawaited(
      YoutubeMusicHomeService(
        language: languageProvider.locale.languageCode,
      ).fetch(limit: 6).then<void>((_) {}, onError: (Object _) {}),
    );
  }

  if (Platform.isWindows && !updateTestMode) {
    unawaited(
      MediaKeysService.register(
        onNext: () => handler.next(),
        onPrevious: () => handler.previous(),
        onPlayPause: () => handler.playPause(),
        onPlay: () => handler.play(),
        onPause: () => handler.pause(),
      ).timeout(const Duration(seconds: 5), onTimeout: () => false),
    );
    unawaited(MediaKeysService.setupTaskbarButtons());
    void updateSystemCard() {
      final item = handler.mediaItem.value;
      unawaited(
        MediaKeysService.updateSystemMediaControls(
          active: item != null,
          playing: handler.playbackVisualNotifier.value.playing,
          title: item?.title,
          artist: item?.artist,
          artwork: item?.artUri,
        ),
      );
    }

    handler.mediaItem.listen((_) => updateSystemCard());
    updateSystemCard();
    handler.playbackVisualNotifier.addListener(() {
      unawaited(MediaKeysService.updateTaskbarPlaying(handler.playbackVisualNotifier.value.playing));
      updateSystemCard();
    });
  }
}

class MainApp extends StatefulWidget {
  final PlayerHandler handler;
  const MainApp({super.key, required this.handler});

  @override
  State<MainApp> createState() => _MainAppState();
}

// ── Desktop window/tray listener ──────────────────────────────────────────────
class DesktopWindowHandler with WindowListener, TrayListener {
  final VoidCallback onShow;
  final VoidCallback onExit;
  final VoidCallback onSuspend;
  final VoidCallback onResume;
  final TrayMode trayMode;

  DesktopWindowHandler({
    required this.onShow,
    required this.onExit,
    required this.onSuspend,
    required this.onResume,
    required this.trayMode,
  }) {
    windowManager.addListener(this);
    trayManager.addListener(this);
  }

  void dispose() {
    windowManager.removeListener(this);
    trayManager.removeListener(this);
  }

  @override
  void onWindowClose() {
    _shutdownLog('onWindowClose fired (trayMode: ${trayMode.name})');
    switch (trayMode) {
      case TrayMode.closeToTray:
        onSuspend();
        unawaited(windowManager.hide());
        _shutdownLog('close-to-tray window hide requested');
        break;
      case TrayMode.minimizeToTray:
      case TrayMode.noTray:
        onExit();
        break;
    }
  }

  @override
  void onWindowMinimize() {
    onSuspend();
    if (trayMode == TrayMode.minimizeToTray) {
      unawaited(windowManager.hide());
    }
  }

  @override
  void onWindowRestore() => onResume();

  // Restoring a maximized HWND can emit maximize/focus instead of restore.
  // Every visible entry path must release the root TickerMode suspension.
  @override
  void onWindowMaximize() => onResume();

  @override
  void onWindowUnmaximize() => onResume();

  @override
  void onWindowFocus() => onResume();

  @override
  void onTrayIconMouseDown() => onShow();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    if (menuItem.key == 'open') {
      onShow();
    } else if (menuItem.key == 'exit') {
      onExit();
    }
  }
}

class _MainAppState extends State<MainApp> with WidgetsBindingObserver {
  late final UpdateDiscoveryCoordinator _updates;
  StreamSubscription<PlaylistMutation>? _playlistMutationSubscription;
  Timer? _playlistRefreshTimer;
  int _playlistLoadGeneration = 0;
  List<String> playlist = [];
  List<int> playlistNumbers = [FileService.defaultPlaylistNumber];
  Map<int, String> playlistNames = {FileService.defaultPlaylistNumber: 'Playlist 1'};
  int activePlaylistNumber = FileService.defaultPlaylistNumber;
  bool isLoading = true;
  bool _isDragging = false;
  // Start behind an opaque launch gate. Preferences decide whether the gate
  // animates or is removed; the library is never painted for a stray frame.
  bool _showIntro = true;
  bool _showOnboarding = false;
  bool _whatsNewScheduled = false;
  ja.AudioPlayer? _introPlayer;
  mk.Player? _windowsIntroPlayer;
  Timer? _introTimer;
  final _introPosition = ValueNotifier<Duration>(Duration.zero);
  StreamSubscription<Duration>? _introPositionSubscription;
  StreamSubscription<bool>? _introCompletionSubscription;
  int _introEpoch = 0;
  final ScrollController _playlistScrollController = Platform.isWindows
      ? PlaylistScrollController()
      : ScrollController();
  int _trackPulse = 0;
  int _artworkRevision = 0;
  StreamSubscription<String>? _artworkSubscription;
  int? _pulsingTrackIndex;
  final Map<({int playlistNumber, int index}), GlobalKey> _trackItemKeys = {};
  bool _exitInProgress = false;
  bool _uiVisible = true;
  bool _queueDrawerOpen = false;
  bool _downloadSheetOpen = false;
  bool _mobileQueueOpen = false;
  final Set<int> _selectedTrackIndices = <int>{};
  bool? _windowsChromeEnabled;
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  bool _handlingAndroidAction = false;
  bool _streamControlsExpanded = false;
  bool _modernSearch = false;
  Map<int, List<String>> _playlistArtworkTracks = {};
  final _playlistArtworkGenerations = <int, int>{};
  bool _settingsRouteOpen = false;
  bool _streamControlsAutoOpened = false;

  final SettingsService _settingsService = SettingsService();
  DesktopWindowHandler? _desktopHandler;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(
      widget.handler.initialization.then((_) => ExternalTrack.recoverImports(widget.handler)).catchError((_) {}),
    );
    _updates = UpdateDiscoveryCoordinator(
      ready: () =>
          mounted &&
          !_showOnboarding &&
          _uiVisible &&
          !isUpdatePromptActive &&
          _navigatorKey.currentState?.overlay != null,
      present: _presentDiscoveredUpdate,
    )..start();
    if (Platform.isAndroid) unawaited(AppUpdateService().resumeAndroidInstall().catchError((_) {}));
    final alreadyPlaying = widget.handler.playbackVisualNotifier.value.playing;
    _streamControlsExpanded = alreadyPlaying;
    _streamControlsAutoOpened = alreadyPlaying;
    if (Platform.isAndroid) widget.handler.playbackVisualNotifier.addListener(_openStreamControlsOnFirstPlay);
    widget.handler.youtubeFailureNotifier.addListener(_showPlaybackYoutubeFailure);
    widget.handler.outputDeviceErrorNotifier.addListener(_showOutputDeviceError);
    if (Platform.isWindows) {
      _windowsShutdownChannel.setMethodCallHandler((call) async {
        if (call.method == 'openFile') unawaited(_openExternal(call.arguments as String));
      });
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final pending = await _windowsShutdownChannel.invokeMethod<String>('readyForFiles');
        final path = pending == null || pending.isEmpty ? _openingFile : pending;
        _openingFile = null;
        if (path != null && mounted) unawaited(_openExternal(path));
      });
    }
    if (_openingFile == null) {
      _initIntro();
    } else {
      _showIntro = false;
    }
    DownloadQueueController.instance.addListener(_refreshCompletedDownloads);
    _loadPlaylistFromDisk();
    _artworkSubscription = TrackArtworkService.changes.listen((path) {
      NativeDownloadPackage.requestRefresh(path);
      if (mounted) setState(() => _artworkRevision++);
    });
    _playlistMutationSubscription = FileService.mutations.listen((mutation) {
      if (!mounted) return;
      if (mutation.playlistNumber != activePlaylistNumber &&
          !{
            PlaylistMutationKind.created,
            PlaylistMutationKind.deleted,
            PlaylistMutationKind.renamed,
          }.contains(mutation.kind)) {
        unawaited(_refreshPlaylistArtworkPreview(mutation.playlistNumber));
        return;
      }
      _playlistRefreshTimer?.cancel();
      _playlistRefreshTimer = Timer(const Duration(milliseconds: 30), () => unawaited(_loadPlaylistFromDisk()));
    });
    if (Platform.isAndroid) unawaited(AndroidEntrypointService.initialize(_handleAndroidAction));
    if (_isDesktop) {
      _initDesktop();
    }
  }

  Future<void> _presentDiscoveredUpdate(AvailableUpdate update) async {
    if (Platform.isAndroid) {
      try {
        await AppUpdateService().resumeAndroidInstall();
      } catch (_) {}
    }
    if (!mounted || _showOnboarding) return;
    try {
      if (!mounted) return;
      if (Platform.isAndroid) {
        final prefs = await SharedPreferences.getInstance();
        if (prefs.getBool('android_auto_updates') == true && await AppUpdateService().canInstallAndroidUpdates()) {
          await AppUpdateService().install(update);
          return;
        }
      }
      final promptContext = _navigatorKey.currentState?.overlay?.context;
      if (promptContext != null && promptContext.mounted) {
        await showAppUpdatePrompt(promptContext, update);
      }
    } catch (_) {
      rethrow;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_updates.wake());
  }

  void _showPlaybackYoutubeFailure() {
    final failure = widget.handler.youtubeFailureNotifier.value;
    if (failure == null) return;
    widget.handler.youtubeFailureNotifier.value = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(showYoutubeFailure(context, failure, sourceUrl: failure.sourceUrl));
    });
  }

  Future<void> _initIntro() async {
    final epoch = ++_introEpoch;
    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getBool('intro_enabled') ?? true;
    if (!mounted || epoch != _introEpoch) return;
    setState(() => _showOnboarding = prefs.getBool('onboarding_completed') != true);
    if (!enabled) {
      setState(() => _showIntro = false);
      _scheduleWhatsNew();
      return;
    }
    // A backend initialization failure must never hold the app behind a splash.
    _introTimer = Timer(const Duration(seconds: 5), () => unawaited(_dismissIntro()));
    try {
      if (Platform.isWindows) {
        // Keep the intro on the same libmpv/media_kit backend as normal
        // Windows playback. just_audio_windows uses WinRT MediaPlayer and
        // leaves an additional native audio session alive for the whole app.
        _windowsIntroPlayer = mk.Player();
        _introPositionSubscription = _windowsIntroPlayer!.stream.position.listen((value) {
          if (mounted && epoch == _introEpoch) _introPosition.value = value;
        });
        _introCompletionSubscription = _windowsIntroPlayer!.stream.completed.listen((done) {
          if (done && mounted && epoch == _introEpoch) unawaited(_dismissIntro());
        });
        await _windowsIntroPlayer!.open(mk.Media('asset:///assets/audio/intro.mp3'), play: true);
      } else {
        _introPlayer = ja.AudioPlayer();
        _introPositionSubscription = _introPlayer!.positionStream.listen((value) {
          if (mounted && epoch == _introEpoch) _introPosition.value = value;
        });
        _introCompletionSubscription = _introPlayer!.processingStateStream
            .map((state) => state == ja.ProcessingState.completed)
            .listen((done) {
              if (done && mounted && epoch == _introEpoch) unawaited(_dismissIntro());
            });
        await _introPlayer!.setAsset('assets/audio/intro.mp3');
        if (mounted && epoch == _introEpoch) unawaited(_introPlayer!.play().catchError((Object _) {}));
      }
    } catch (_) {
      if (epoch == _introEpoch) await _dismissIntro();
      return;
    }
    if (!mounted || epoch != _introEpoch) return;
    _introTimer?.cancel();
    _introTimer = Timer(const Duration(milliseconds: 3100), () {
      unawaited(_dismissIntro());
    });
  }

  void _showOutputDeviceError() {
    final message = widget.handler.outputDeviceErrorNotifier.value;
    if (message == null || message.isEmpty) return;
    widget.handler.outputDeviceErrorNotifier.value = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(SnackBar(content: Text(context.trRendered(message))));
    });
  }

  Future<void> _dismissIntro() async {
    ++_introEpoch;
    _introTimer?.cancel();
    if (mounted && _showIntro) setState(() => _showIntro = false);
    await _disposeIntroAudio();
    _scheduleWhatsNew();
  }

  void _scheduleWhatsNew() {
    if (_whatsNewScheduled || _showOnboarding || !mounted) return;
    _whatsNewScheduled = true;
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 800), () async {
        final prefs = await SharedPreferences.getInstance();
        final context = _navigatorKey.currentState?.overlay?.context;
        if (!mounted ||
            context == null ||
            !_uiVisible ||
            _showIntro ||
            _showOnboarding ||
            isUpdatePromptActive ||
            _handlingAndroidAction ||
            widget.handler.isExternal(widget.handler.mediaItem.value?.id ?? '') ||
            prefs.getBool(whatsNewSeenKey) == true) {
          return;
        }
        await showWhatsNew(context);
      }),
    );
  }

  Future<void> _disposeIntroAudio() async {
    await _introPositionSubscription?.cancel();
    await _introCompletionSubscription?.cancel();
    _introPositionSubscription = null;
    _introCompletionSubscription = null;
    final intro = _introPlayer;
    final windowsIntro = _windowsIntroPlayer;
    _introPlayer = null;
    _windowsIntroPlayer = null;
    try {
      await intro?.stop();
    } catch (_) {}
    try {
      await intro?.dispose();
    } catch (_) {}
    try {
      await windowsIntro?.stop();
    } catch (_) {}
    try {
      await windowsIntro?.dispose();
    } catch (_) {}
  }

  Future<void> _initDesktop() async {
    final mode = await _settingsService.getTrayMode();
    if (!mounted) return;
    _desktopHandler = DesktopWindowHandler(
      onShow: _showWindow,
      onExit: _exitApp,
      onSuspend: _suspendUi,
      onResume: _resumeUi,
      trayMode: mode,
    );
    if (mode == TrayMode.noTray) {
      trayManager.removeListener(_desktopHandler!);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _updates.dispose();
    if (Platform.isAndroid) widget.handler.playbackVisualNotifier.removeListener(_openStreamControlsOnFirstPlay);
    _playlistMutationSubscription?.cancel();
    _artworkSubscription?.cancel();
    _playlistRefreshTimer?.cancel();
    widget.handler.youtubeFailureNotifier.removeListener(_showPlaybackYoutubeFailure);
    widget.handler.outputDeviceErrorNotifier.removeListener(_showOutputDeviceError);
    _introTimer?.cancel();
    unawaited(_disposeIntroAudio());
    DownloadQueueController.instance.removeListener(_refreshCompletedDownloads);
    _playlistScrollController.dispose();
    _desktopHandler?.dispose();
    if (_isDesktop && Platform.isWindows) {
      unawaited(MediaKeysService.unregister());
    }
    super.dispose();
  }

  void _openStreamControlsOnFirstPlay() {
    if (_streamControlsAutoOpened || !widget.handler.playbackVisualNotifier.value.playing) return;
    _streamControlsAutoOpened = true;
    if (mounted) setState(() => _streamControlsExpanded = true);
  }

  int _playlistSearchRequest = 0;
  String _completedDownloadIds = '';
  void _refreshCompletedDownloads() {
    final completed = DownloadQueueController.instance.entries
        .where((entry) => entry.replaceStream && entry.localPath != null)
        .map((entry) => entry.id)
        .join(',');
    if (completed == _completedDownloadIds) return;
    _completedDownloadIds = completed;
    if (mounted) unawaited(_loadPlaylistFromDisk());
  }

  Future<void> _refreshPlaylistArtworkPreview(int number) async {
    final generation = (_playlistArtworkGenerations[number] ?? 0) + 1;
    _playlistArtworkGenerations[number] = generation;
    final tracks = await FileService().readPlaylistPreview(number);
    if (mounted && generation == _playlistArtworkGenerations[number] && playlistNumbers.contains(number)) {
      setState(() => _playlistArtworkTracks = {..._playlistArtworkTracks, number: tracks});
    }
  }

  Future<void> _loadPlaylistFromDisk() async {
    final generation = ++_playlistLoadGeneration;
    final service = FileService();
    final numbers = await service.listPlaylistNumbers();
    final active = await service.getActivePlaylistNumber();
    final fileData = await service.readTextFromFile();
    final names = await service.getPlaylistNames();
    final previews = <int, List<String>>{};
    for (final number in numbers) {
      previews[number] = await service.readPlaylistPreview(number);
    }
    if (mounted && generation == _playlistLoadGeneration) {
      _trackItemKeys.clear();
      setState(() {
        playlistNumbers = numbers;
        activePlaylistNumber = active;
        playlistNames = names;
        _playlistArtworkTracks = previews;
        playlist = fileData.split('\n').where((line) => line.isNotEmpty).skip(1).toList();
        _selectedTrackIndices.clear();
        isLoading = false;
      });
      widget.handler.playbackModeRevision.value++;
    }
  }

  Future<void> _switchPlaylist(int number) async {
    setState(() => isLoading = true);
    await FileService().setActivePlaylistNumber(number);
    if (widget.handler.getShuffleMode()) await widget.handler.shuffleQueue();
    await _loadPlaylistFromDisk();
  }

  Future<void> _createPlaylist() async {
    final name = await _askForPlaylistName('New playlist', 'Playlist ${playlistNumbers.last + 1}');
    if (name == null) return;
    setState(() => isLoading = true);
    final number = await FileService().createNextPlaylist();
    await FileService().renamePlaylist(number, name);
    await _loadPlaylistFromDisk();
  }

  Future<void> _transferCurrentPlaylist(BuildContext navigatorContext) async {
    if (playlist.isEmpty) {
      ScaffoldMessenger.of(navigatorContext).showSnackBar(
        SnackBar(content: Text(navigatorContext.tr("Add at least one track before transferring this playlist."))),
      );
      return;
    }
    PlaylistSourceScan scan;
    _showTransferProgress(navigatorContext, 'Scanning playlist and checking saved sources…');
    try {
      scan = await const PlaylistTransferExportService().scanPlaylist(
        playlistNames[activePlaylistNumber] ?? 'Playlist $activePlaylistNumber',
        List<String>.from(playlist),
      );
    } catch (error) {
      if (mounted) Navigator.of(navigatorContext, rootNavigator: true).pop();
      if (mounted) {
        ScaffoldMessenger.of(
          navigatorContext,
        ).showSnackBar(SnackBar(content: Text(navigatorContext.tr("Could not prepare transfer: {0}", [error]))));
      }
      return;
    }
    if (mounted) Navigator.of(navigatorContext, rootNavigator: true).pop();
    if (!mounted) return;

    if (scan.unresolved.isNotEmpty) {
      final completed = await Navigator.push<bool>(
        navigatorContext,
        MaterialPageRoute(builder: (_) => PlaylistSourceResolutionScreen(scan: scan)),
      );
      if (completed != true || !mounted) return;
    }

    final resolved = scan.resolvedVideoIds.length;
    final confirmed = await showResonanceDialog<bool>(
      context: navigatorContext,
      builder: (dialogContext) => ResonanceDialog(
        title: Text(navigatorContext.tr("Generate playlist QR codes?")),
        content: Text(
          context.tr('Playlist: {0}\n\nTracks in playlist: {1}\nSources resolved: {2}\nSkipped: {3}\n\n{4}', [
            scan.playlistName,
            scan.playlistTracks.length,
            resolved,
            scan.skippedEntryCount,
            context.tr(
              scan.skippedEntryCount == 0
                  ? 'Every playlist entry will be transferred.'
                  : 'Skipped tracks will not be transferred.',
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(navigatorContext.tr("Cancel"))),
          FilledButton(
            onPressed: resolved == 0 ? null : () => Navigator.pop(dialogContext, true),
            child: Text(navigatorContext.tr("Generate QR Codes")),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    _showTransferProgress(navigatorContext, 'Compressing playlist and generating QR data…');
    try {
      final transfer = await compute(_encodeTransferManifest, scan.createManifest().toJson());
      if (mounted) Navigator.of(navigatorContext, rootNavigator: true).pop();
      if (!mounted) return;
      await Navigator.push(
        navigatorContext,
        MaterialPageRoute(builder: (_) => PlaylistQrDisplayScreen(transfer: transfer)),
      );
    } catch (error) {
      if (mounted) Navigator.of(navigatorContext, rootNavigator: true).pop();
      if (mounted) {
        ScaffoldMessenger.of(
          navigatorContext,
        ).showSnackBar(SnackBar(content: Text(navigatorContext.tr("Could not generate QR codes: {0}", [error]))));
      }
    }
  }

  Future<void> _importTransferredPlaylist(BuildContext navigatorContext) async {
    final imported = await Navigator.push<bool>(
      navigatorContext,
      MaterialPageRoute(builder: (_) => const PlaylistImportScreen()),
    );
    if (imported == true && mounted) await _loadPlaylistFromDisk();
  }

  Future<void> _importExternalPlaylist(BuildContext navigatorContext) async {
    final imported = await Navigator.push<bool>(
      navigatorContext,
      MaterialPageRoute(builder: (_) => const ExternalPlaylistImportScreen()),
    );
    if (imported == true && mounted) await _loadPlaylistFromDisk();
  }

  void _showTransferProgress(BuildContext context, String message) {
    unawaited(
      showResonanceDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PopScope(
          canPop: false,
          child: ResonanceDialog(
            content: Row(
              children: [
                const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
                const SizedBox(width: 18),
                Expanded(child: Text(context.trRendered(message))),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<String?> _askForPlaylistName(String title, String initialValue) async {
    final navigatorContext = _navigatorKey.currentState?.overlay?.context;
    if (navigatorContext == null) return null;
    final safeInitialValue = initialValue.length <= FileService.maxPlaylistNameLength
        ? initialValue
        : initialValue.substring(0, FileService.maxPlaylistNameLength);
    final controller = TextEditingController(text: safeInitialValue);
    final result = await showResonanceDialog<String>(
      context: navigatorContext,
      builder: (dialogContext) => ResonanceDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: FileService.maxPlaylistNameLength,
          decoration: InputDecoration(labelText: context.tr("Playlist name")),
          onSubmitted: (value) {
            if (value.trim().isNotEmpty) Navigator.pop(dialogContext, value.trim());
          },
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(context.tr("Cancel"))),
          FilledButton(
            onPressed: () {
              final value = controller.text.trim();
              if (value.isNotEmpty) Navigator.pop(dialogContext, value);
            },
            child: Text(context.tr("Save")),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> _renameActivePlaylist() async {
    await _renamePlaylist(activePlaylistNumber);
  }

  Future<void> _renamePlaylist(int number) async {
    if (FileService.isFavoritesPlaylist(number)) return;
    final currentName = playlistNames[number] ?? 'Playlist $number';
    final name = await _askForPlaylistName('Rename playlist', currentName);
    if (name == null || name == currentName) return;
    await FileService().renamePlaylist(number, name);
    await _loadPlaylistFromDisk();
  }

  void _showPlaylistUndo(PlaylistUndo? undo, String message) {
    final promptContext = _navigatorKey.currentState?.overlay?.context;
    if (!mounted || promptContext == null || !promptContext.mounted) return;
    final messenger = ScaffoldMessenger.of(promptContext);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 8),
        content: Text(message),
        action: undo == null
            ? null
            : SnackBarAction(
                label: promptContext.tr('Undo'),
                onPressed: () async {
                  try {
                    final restored = await undo.undo();
                    if (!mounted) return;
                    await _loadPlaylistFromDisk();
                    if (!restored && promptContext.mounted) {
                      messenger.showSnackBar(
                        SnackBar(content: Text(promptContext.tr('Cannot undo because the playlist changed.'))),
                      );
                    }
                  } catch (error) {
                    if (promptContext.mounted) {
                      messenger.showSnackBar(SnackBar(content: Text(promptContext.tr('Could not undo: {0}', [error]))));
                    }
                  }
                },
              ),
      ),
    );
  }

  Future<void> _deleteActivePlaylist() async {
    await _deletePlaylist(activePlaylistNumber);
  }

  Future<void> _deletePlaylist(int number) async {
    if (FileService.isFavoritesPlaylist(number) ||
        playlistNumbers.where((value) => !FileService.isFavoritesPlaylist(value)).length <= 1) {
      return;
    }
    final navigatorContext = _navigatorKey.currentState?.overlay?.context;
    if (navigatorContext == null) return;
    if (DownloadQueueController.instance.pendingCount > 0 ||
        PlaylistOfflineService.instance.progress.values.any((state) => state.running)) {
      ScaffoldMessenger.of(
        navigatorContext,
      ).showSnackBar(SnackBar(content: Text(context.tr('Finish or stop downloads before deleting playlists.'))));
      return;
    }
    final name = FileService.isFavoritesPlaylist(number)
        ? context.tr('Favorites')
        : playlistNames[number] ?? 'Playlist $number';
    final confirmed = await showResonanceDialog<bool>(
      context: navigatorContext,
      builder: (dialogContext) => ResonanceDialog(
        title: Text(context.tr("Delete playlist?")),
        content: Text(context.tr("Delete \"{0}\"? Your audio files will not be deleted.", [name])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(context.tr("Cancel"))),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(dialogContext).colorScheme.error),
            child: Text(context.tr("Delete")),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => isLoading = true);
    final undo = await FileService().deletePlaylistWithUndo(number);
    await _loadPlaylistFromDisk();
    _showPlaylistUndo(undo, navigatorContext.tr('Playlist deleted. Undo restores a local copy.'));
  }

  Future<void> _showPlaylistActions(int number) async {
    final navigatorContext = _navigatorKey.currentState?.overlay?.context;
    if (navigatorContext == null) return;
    final name = FileService.isFavoritesPlaylist(number)
        ? context.tr('Favorites')
        : playlistNames[number] ?? 'Playlist $number';
    final action = await showModalBottomSheet<_PlaylistActionType>(
      context: navigatorContext,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.queue_music_rounded),
              title: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: FileService.isFavoritesPlaylist(number)
                    ? const TextStyle(color: FavoritesRepository.gold)
                    : null,
              ),
              subtitle: Text(context.tr("Playlist actions")),
            ),
            ListTile(
              enabled: !FileService.isFavoritesPlaylist(number),
              leading: const Icon(Icons.edit_rounded),
              title: Text(context.tr("Rename")),
              onTap: FileService.isFavoritesPlaylist(number)
                  ? null
                  : () => Navigator.pop(sheetContext, _PlaylistActionType.rename),
            ),
            ListTile(
              enabled: !FileService.isFavoritesPlaylist(number) && playlistNumbers.length > 2,
              leading: const Icon(Icons.delete_outline_rounded),
              title: Text(context.tr("Delete")),
              onTap: !FileService.isFavoritesPlaylist(number) && playlistNumbers.length > 2
                  ? () => Navigator.pop(sheetContext, _PlaylistActionType.delete)
                  : null,
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );

    switch (action) {
      case _PlaylistActionType.rename:
        await _renamePlaylist(number);
        return;
      case _PlaylistActionType.delete:
        await _deletePlaylist(number);
        return;
      case null:
      case _PlaylistActionType.select:
      case _PlaylistActionType.create:
      case _PlaylistActionType.sort:
      case _PlaylistActionType.favoriteAll:
      case _PlaylistActionType.offline:
      case _PlaylistActionType.browse:
        return;
    }
  }

  Future<void> _revealCurrentTrack(String trackPath) async {
    if (trackPath.isEmpty) return;
    final service = FileService();
    final containingPlaylist = await service.findPlaylistContaining(
      trackPath,
      preferredPlaylistNumber: activePlaylistNumber,
    );
    if (!mounted) return;
    if (containingPlaylist == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.tr("This track is not in any playlist."))));
      return;
    }
    if (containingPlaylist != activePlaylistNumber) {
      await _switchPlaylist(containingPlaylist);
    }
    final index = service.findTrackIndex(playlist, trackPath);
    if (index < 0 || !mounted) return;
    // Clear a tracklist filter before calculating the original row's offset.
    setState(() {
      _pulsingTrackIndex = index;
      _trackPulse++;
    });
    await _scrollToTrackIndex(index);
    if (mounted) setState(() => _trackPulse++);
  }

  GlobalKey _trackItemKey(int playlistNumber, int index) => _trackItemKeys.putIfAbsent((
    playlistNumber: playlistNumber,
    index: index,
  ), () => GlobalKey(debugLabel: 'playlist-$playlistNumber-track-$index'));

  Future<void> _scrollToTrackIndex(int index) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_playlistScrollController.hasClients) return;
    final position = _playlistScrollController.position;
    final centeredTarget =
        TrackList.topPadding + index * TrackList.itemExtent - (position.viewportDimension - TrackList.itemExtent) / 2;
    await _playlistScrollController.animateTo(
      centeredTarget.clamp(position.minScrollExtent, position.maxScrollExtent),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeInOutCubic,
    );
    await WidgetsBinding.instance.endOfFrame;
    final targetContext = _trackItemKey(activePlaylistNumber, index).currentContext;
    if (targetContext != null && targetContext.mounted) {
      await Scrollable.ensureVisible(
        targetContext,
        alignment: 0.5,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _handleReorder(int oldIndex, int newIndex) async {
    if (newIndex > oldIndex) newIndex -= 1;
    final before = List<String>.of(playlist);
    final updated = List<String>.of(before);
    updated.insert(newIndex, updated.removeAt(oldIndex));
    try {
      final undo = await FileService().editPlaylistsWithUndo(
        {activePlaylistNumber: updated},
        expected: {activePlaylistNumber: before},
        manual: true,
      );
      if (!mounted) return;
      setState(() {
        _selectedTrackIndices.clear();
        _trackItemKeys.clear();
        _pulsingTrackIndex = null;
      });
      await _loadPlaylistFromDisk();
      _showPlaylistUndo(undo, _navigatorKey.currentContext!.tr('Track order changed.'));
    } catch (_) {
      if (mounted) await _loadPlaylistFromDisk();
    }
  }

  void _toggleTrackSelection(int index) {
    if (index < 0 || index >= playlist.length) return;
    setState(() {
      if (!_selectedTrackIndices.add(index)) _selectedTrackIndices.remove(index);
    });
  }

  void _selectAllTracks() {
    setState(() {
      _selectedTrackIndices
        ..clear()
        ..addAll(List<int>.generate(playlist.length, (index) => index));
    });
  }

  void _clearTrackSelection() {
    if (_selectedTrackIndices.isEmpty) return;
    setState(_selectedTrackIndices.clear);
  }

  Future<int?> _pickSelectionTarget(String actionLabel) async {
    final targets = playlistNumbers.where((number) => number != activePlaylistNumber).toList(growable: false);
    final navigatorContext = _navigatorKey.currentState?.overlay?.context;
    if (navigatorContext == null) return null;
    if (targets.isEmpty) {
      ScaffoldMessenger.of(
        navigatorContext,
      ).showSnackBar(SnackBar(content: Text(context.tr("Create another playlist first."))));
      return null;
    }
    return showModalBottomSheet<int>(
      context: navigatorContext,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.queue_music_rounded),
              title: Text(context.tr("{0} {1} selected tracks", [actionLabel, _selectedTrackIndices.length])),
              subtitle: Text(context.tr("Choose a destination playlist")),
            ),
            for (final number in targets)
              ListTile(
                leading: const Icon(Icons.playlist_play_rounded),
                title: Text(
                  FileService.isFavoritesPlaylist(number)
                      ? context.tr("Favorites")
                      : playlistNames[number] ?? context.tr("Playlist {0}", [number]),
                ),
                onTap: () => Navigator.pop(sheetContext, number),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _copyOrMoveSelected({required bool move}) async {
    final target = await _pickSelectionTarget(move ? 'Move' : 'Copy');
    if (target == null || !mounted) return;
    final indices = validTrackSelectionIndices(playlist.length, _selectedTrackIndices);
    final tracks = selectedTracks(playlist, indices);
    if (tracks.isEmpty) return;
    final service = FileService();
    try {
      final sourceNumber = activePlaylistNumber;
      final sourceBefore = List<String>.of(playlist);
      final targetBefore = await service.readPlaylistTracks(target);
      final undo = await service.editPlaylistsWithUndo(
        {
          target: [...targetBefore, ...tracks],
          if (move) sourceNumber: tracksWithoutSelection(sourceBefore, indices),
        },
        expected: {target: targetBefore, if (move) sourceNumber: sourceBefore},
      );
      if (move) {
        for (final track in tracks) {
          widget.handler.removeTrackFromActivePlaybackOrder(track);
        }
        if (mounted) {
          setState(() {
            _selectedTrackIndices.clear();
            _trackItemKeys.clear();
          });
          await _loadPlaylistFromDisk();
        }
      } else {
        _clearTrackSelection();
      }
      widget.handler.playbackModeRevision.value++;
      if (mounted) {
        final targetName = playlistNames[target] ?? 'Playlist $target';
        _showPlaylistUndo(
          undo,
          _navigatorKey.currentContext!.tr('{0} {1} tracks to “{2}”.', [
            _navigatorKey.currentContext!.tr(move ? 'Moved' : 'Copied'),
            tracks.length,
            targetName,
          ]),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.tr("Could not {0} the selected tracks: {1}", [context.tr(move ? 'move' : 'copy'), error]),
            ),
          ),
        );
      }
    }
  }

  Future<void> _removeSelectedFromPlaylist() async {
    final navigatorContext = _navigatorKey.currentState?.overlay?.context;
    if (navigatorContext == null) return;
    final count = validTrackSelectionIndices(playlist.length, _selectedTrackIndices).length;
    if (count == 0) return;
    final confirmed = await showResonanceDialog<bool>(
      context: navigatorContext,
      builder: (dialogContext) => ResonanceDialog(
        title: Text(context.tr("Remove selected tracks?")),
        content: Text(
          context.tr("Remove {0} {1} from this playlist? The audio files will be kept.", [
            count,
            context.tr(count == 1 ? 'track' : 'tracks'),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(context.tr("Cancel"))),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: Text(context.tr("Remove"))),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final tracks = selectedTracks(playlist, _selectedTrackIndices);
    final remaining = tracksWithoutSelection(playlist, _selectedTrackIndices);
    try {
      final undo = await FileService().editPlaylistsWithUndo(
        {activePlaylistNumber: remaining},
        expected: {activePlaylistNumber: List.of(playlist)},
      );
      for (final track in tracks) {
        widget.handler.removeTrackFromActivePlaybackOrder(track);
      }
      if (!mounted) return;
      setState(() {
        _selectedTrackIndices.clear();
        _trackItemKeys.clear();
      });
      await _loadPlaylistFromDisk();
      _showPlaylistUndo(undo, navigatorContext.tr('Removed {0} tracks from this playlist.', [count]));
    } catch (_) {
      if (mounted) {
        await _loadPlaylistFromDisk();
        _showPlaylistUndo(null, navigatorContext.tr('Could not change playlist. Refresh and try again.'));
      }
    }
  }

  List<String> _uniqueTrackPaths(Iterable<String> paths) {
    final service = FileService();
    final unique = <String>[];
    for (final path in paths) {
      if (!unique.any((candidate) => service.sameTrackPath(candidate, path))) unique.add(path);
    }
    return unique;
  }

  Future<void> _deleteSelectedTracks() async {
    final navigatorContext = _navigatorKey.currentState?.overlay?.context;
    if (navigatorContext == null) return;
    final tracks = _uniqueTrackPaths(selectedTracks(playlist, _selectedTrackIndices));
    if (tracks.isEmpty) return;
    final confirmed = await showResonanceDialog<bool>(
      context: navigatorContext,
      builder: (dialogContext) => ResonanceDialog(
        icon: Icon(Icons.delete_forever_rounded, color: Theme.of(dialogContext).colorScheme.error),
        title: Text(context.tr("Delete selected tracks everywhere?")),
        content: Text(
          context.tr(
            '{0} {1} will be removed from every Resonance playlist. Local audio files will be permanently deleted. This cannot be undone.',
            [tracks.length, context.tr(tracks.length == 1 ? 'track' : 'tracks')],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(context.tr("Cancel"))),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(dialogContext).colorScheme.error),
            child: Text(context.tr("Delete Permanently")),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      final service = FileService();
      for (final track in tracks) {
        await widget.handler.forgetTrack(track);
        if (!track.startsWith('http://') && !track.startsWith('https://')) {
          final file = File(track);
          if (await file.exists()) await file.delete();
        }
        await service.removeTrackFromAllPlaylists(track);
        await MetadataCacheService.remove(track);
        if (!track.startsWith('http://') && !track.startsWith('https://')) {
          await const TrackArtworkService().forgetTrack(track);
        }
        await const TrackSourceRepository().removeSourceForTrack(track);
      }
      await _loadPlaylistFromDisk();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.tr("Deleted {0} tracks everywhere.", [tracks.length]))));
      }
    } catch (error) {
      await _loadPlaylistFromDisk();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.tr("Could not delete every selected track: {0}", [error])),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    }
  }

  Future<void> _deleteTrackEverywhere(String trackPath) async {
    if (trackPath.startsWith('http://') || trackPath.startsWith('https://')) return;
    final navigatorContext = _navigatorKey.currentState?.overlay?.context;
    if (navigatorContext == null) return;
    final cached = await MetadataCacheService.get(trackPath);
    if (!mounted) return;
    final displayName = cached?.title ?? p.basenameWithoutExtension(trackPath);
    final confirmed = await showResonanceDialog<bool>(
      context: navigatorContext,
      builder: (dialogContext) => ResonanceDialog(
        icon: Icon(Icons.delete_forever_rounded, color: Theme.of(dialogContext).colorScheme.error),
        title: Text(context.tr("Delete track everywhere?")),
        content: Text(
          context.tr(
            "“{0}” will be deleted from this device and removed from every Resonance playlist, metadata cache, and saved source reference.\n\nThis cannot be undone.",
            [displayName],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(context.tr("Cancel"))),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(dialogContext).colorScheme.error),
            child: Text(context.tr("Delete Permanently")),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await widget.handler.forgetTrack(trackPath);
      final file = File(trackPath);
      if (await file.exists()) await file.delete();
      await FileService().removeTrackFromAllPlaylists(trackPath);
      await MetadataCacheService.remove(trackPath);
      await const TrackArtworkService().forgetTrack(trackPath);
      await const TrackSourceRepository().removeSourceForTrack(trackPath);
      await _loadPlaylistFromDisk();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.tr("Deleted “{0}” everywhere.", [displayName]))));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.tr("Could not delete the track: {0}", [error])),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    }
  }

  void _showWindow() async {
    _resumeUi();
    await windowManager.show();
    await windowManager.focus();
  }

  void _suspendUi() {
    widget.handler.setUiVisible(false);
    if (mounted && _uiVisible) setState(() => _uiVisible = false);
  }

  void _resumeUi() {
    widget.handler.setUiVisible(true);
    if (mounted && !_uiVisible) setState(() => _uiVisible = true);
    unawaited(_updates.wake());
  }

  void _exitApp() {
    if (_exitInProgress) {
      _shutdownLog('_exitApp ignored because exit is already in progress');
      return;
    }
    _exitInProgress = true;
    _shutdownLog('_exitApp entered');
    final handler = Provider.of<PlayerHandler>(context, listen: false);
    if (Platform.isWindows) {
      // Arms a native watchdog which is independent of the Dart isolate and
      // hides the HWND synchronously. It remains effective if a plugin blocks.
      unawaited(
        _windowsShutdownChannel
            .invokeMethod<void>('beginExit')
            .timeout(const Duration(milliseconds: 80))
            .catchError((error) => _shutdownLog('native beginExit call failed: $error')),
      );
    }
    if (_isDesktop) {
      unawaited(windowManager.hide().catchError((error) => _shutdownLog('window hide failed: $error')));
    }

    // Dart's fallback is deliberately below the native watchdog's 900 ms
    // deadline, but leaves a small, bounded window for essential preferences.
    Timer(const Duration(milliseconds: 700), () {
      _shutdownLog('Dart hard deadline reached; final process exit');
      exit(0);
    });
    unawaited(_completeExit(handler));
  }

  Future<void> _handleAndroidAction(Map<String, dynamic> action) async {
    while (_handlingAndroidAction && mounted) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    if (!mounted) throw StateError('Resonance navigation is no longer mounted.');
    _handlingAndroidAction = true;
    try {
      final actionKind = action['kind']?.toString();
      final requiresLibrary = actionKind == 'recognitionResult';
      BuildContext? navigatorContext;
      for (var attempt = 0; attempt < 50 && mounted; attempt++) {
        navigatorContext = _navigatorKey.currentState?.overlay?.context;
        if (navigatorContext != null &&
            (!requiresLibrary || !isLoading) &&
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      if (!mounted ||
          navigatorContext == null ||
          (requiresLibrary && isLoading) ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        throw StateError('Resonance navigation is not ready.');
      }
      if (_showIntro) {
        await _dismissIntro();
        if (mounted) setState(() => _showIntro = false);
      }
      navigatorContext = _navigatorKey.currentState?.overlay?.context;
      if (!mounted || navigatorContext == null || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        throw StateError('Resonance navigation is no longer ready.');
      }

      switch (actionKind) {
        case 'openFile':
          unawaited(_openExternal(action['path'] as String? ?? '', action['name'] as String?));
        case 'share':
          await _openSharedContent(action['text']?.toString() ?? '');
        case 'startRecognition':
          final source = action['source'] == 'deviceOutput'
              ? MusicRecognitionSource.deviceOutput
              : MusicRecognitionSource.microphone;
          unawaited(_identifySong(navigatorContext, initialSource: source, tileTriggered: action['fromTile'] == true));
        case 'openRecognitionPicker':
          unawaited(_identifySong(navigatorContext));
        case 'recognitionResult':
          final resultId = action['id']?.toString();
          if (action['success'] == true && (action['title']?.toString().trim().isNotEmpty ?? false)) {
            final match = MusicRecognitionResult(
              title: action['title'].toString(),
              artist: action['artist']?.toString() ?? '',
              album: action['album']?.toString(),
              artworkUrl: action['artworkUrl']?.toString(),
              shazamUrl: action['shazamUrl']?.toString(),
            );
            unawaited(_openRecognitionSearch(navigatorContext, match, pendingResultId: resultId));
          } else {
            ScaffoldMessenger.of(navigatorContext).showSnackBar(
              SnackBar(
                content: Text(
                  action['message']?.toString() ?? context.tr("Music recognition did not return a result."),
                ),
              ),
            );
            await AndroidEntrypointService.clearPendingRecognitionResult(resultId);
          }
      }
    } finally {
      _handlingAndroidAction = false;
    }
  }

  Future<void> _openSharedContent(String text) async {
    late final AndroidSharedContent shared;
    try {
      shared = await AndroidSharedContentService().resolve(text);
    } catch (error) {
      final context = _navigatorKey.currentState?.overlay?.context;
      if (!mounted || context == null || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        rethrow;
      }
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(context.tr("Could not read the shared content: {0}", [error]))));
      return;
    }

    final navigatorContext = _navigatorKey.currentState?.overlay?.context;
    if (!mounted || navigatorContext == null || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      throw StateError('Resonance navigation is not ready.');
    }
    if (shared.kind == AndroidSharedContentKind.playlist) {
      final future = Navigator.push<bool>(
        navigatorContext,
        MaterialPageRoute(builder: (_) => ExternalPlaylistImportScreen(initialUrl: shared.value, autoFetch: true)),
      );
      unawaited(
        future.then((imported) async {
          if (imported == true && mounted) await _loadPlaylistFromDisk();
        }),
      );
      return;
    }
    final capturedNumber = activePlaylistNumber;
    final capturedName = playlistNames[capturedNumber] ?? 'Playlist $capturedNumber';
    final future = Navigator.push<String?>(
      navigatorContext,
      MaterialPageRoute(
        builder: (_) =>
            YoutubeSearchScreen(playlistNumber: capturedNumber, playlistName: capturedName, initialQuery: shared.value),
      ),
    );
    unawaited(
      future.then((addedTrack) async {
        if (!mounted) return;
        await _loadPlaylistFromDisk();
        if (addedTrack != null && mounted) await _revealCurrentTrack(addedTrack);
      }),
    );
  }

  Future<void> _completeExit(PlayerHandler handler) async {
    await Future.wait([
      _shutdownStep('essential state save', handler.saveState, const Duration(milliseconds: 220)),
      _shutdownStep('audio stop', Platform.isAndroid ? handler.stop : handler.pause, const Duration(milliseconds: 120)),
    ]);

    if (Platform.isWindows) {
      await _shutdownStep('media-key unregister', MediaKeysService.unregister, const Duration(milliseconds: 100));
    }
    if (_isDesktop) {
      await _shutdownStep('tray destroy', trayManager.destroy, const Duration(milliseconds: 100));
      _shutdownLog('windowManager.destroy starting');
      await _shutdownStep('windowManager.destroy', windowManager.destroy, const Duration(milliseconds: 180));
      _shutdownLog('windowManager.destroy returned');
    }

    _shutdownLog('bounded cleanup finished; final process exit');
    exit(0);
  }

  Future<void> _shutdownStep(String label, Future<void> Function() action, Duration timeout) async {
    final started = DateTime.now();
    try {
      await action().timeout(timeout);
      _shutdownLog('$label finished in ${DateTime.now().difference(started).inMilliseconds} ms');
    } catch (error) {
      _shutdownLog('$label stopped at ${DateTime.now().difference(started).inMilliseconds} ms: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer2<ThemeProvider, LanguageProvider>(
      builder: (context, themeProvider, languageProvider, child) {
        final windowsNativeControls = Platform.isWindows && themeProvider.windowsNativeControls;
        _syncWindowsChrome(windowsNativeControls);
        return MaterialApp(
          locale: languageProvider.locale,
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: const [
            AppStrings.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          onGenerateTitle: (context) => context.tr('Resonance'),
          navigatorKey: _navigatorKey,
          debugShowCheckedModeBanner: false,
          builder: (context, child) {
            final navigator = Column(
              children: [
                Expanded(child: resonanceNavigatorSemantics(context, child ?? const SizedBox.shrink())),
                PlaybackRecoveryBanner(handler: widget.handler, navigatorKey: _navigatorKey),
              ],
            );
            if (!windowsNativeControls) return navigator;
            final theme = Theme.of(context);
            return Column(
              children: [
                SizedBox(
                  height: kWindowCaptionHeight,
                  child: WindowCaption(
                    brightness: theme.brightness,
                    backgroundColor: theme.colorScheme.surface,
                    title: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.graphic_eq_rounded, size: 15, color: theme.colorScheme.primary),
                        const SizedBox(width: 7),
                        Text(context.tr("Resonance"), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ),
                Expanded(child: navigator),
              ],
            );
          },
          themeMode: themeProvider.themeMode,
          theme: buildResonanceTheme(
            themeProvider.themeStyle,
            Brightness.light,
            customColor: themeProvider.customColor,
            fullPalette: themeProvider.fullThemePalette,
            rounderCorners: themeProvider.rounderCorners,
            windowsNativeControls: windowsNativeControls,
          ),
          darkTheme: buildResonanceTheme(
            themeProvider.themeStyle,
            Brightness.dark,
            customColor: themeProvider.customColor,
            fullPalette: themeProvider.fullThemePalette,
            rounderCorners: themeProvider.rounderCorners,
            windowsNativeControls: windowsNativeControls,
          ),
          themeAnimationDuration: const Duration(milliseconds: 360),
          themeAnimationCurve: Curves.easeInOutCubic,
          home: Builder(
            builder: (nestedContext) {
              final viceCity = themeProvider.themeStyle == ResonanceThemeStyle.viceCity;
              if (_showIntro && !themeProvider.cinematicIntro) {
                return viceCity
                    ? CinematicIntro(
                        position: _introPosition,
                        onDismiss: () => unawaited(_dismissIntro()),
                        viceCity: true,
                      )
                    : _IntroOverlay(onDismiss: () => unawaited(_dismissIntro()));
              }
              final content = _showOnboarding
                  ? OnboardingScreen(
                      onFinished: () {
                        setState(() => _showOnboarding = false);
                        _scheduleWhatsNew();
                        WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_updates.wake()));
                      },
                    )
                  : TickerMode(
                      enabled: _uiVisible && !_showIntro,
                      child: Scaffold(
                        backgroundColor: Theme.of(nestedContext).scaffoldBackgroundColor,
                        appBar: themeProvider.modernLayout ? null : _buildAppBar(nestedContext),
                        body: themeProvider.modernLayout
                            ? ModernMusicShell(
                                enableMobileSwipes: Platform.isAndroid,
                                sidebarCollapsed: themeProvider.sidebarCollapsed,
                                onSidebarCollapsed: themeProvider.setSidebarCollapsed,
                                selected: themeProvider.listeningFocus == ListeningFocus.local
                                    ? 2
                                    : _modernSearch
                                    ? 1
                                    : 0,
                                onSelected: (index) {
                                  setState(() => _modernSearch = index == 1);
                                  unawaited(
                                    themeProvider.setListeningFocus(
                                      index == 2 ? ListeningFocus.local : ListeningFocus.stream,
                                    ),
                                  );
                                },
                                onSettings: () => _openSettings(nestedContext),
                                onHistory: () => _openHistory(nestedContext),
                                onCreatePlaylist: () => unawaited(_createPlaylist()),
                                playlists: [
                                  for (final number in playlistNumbers)
                                    ModernPlaylistDestination(
                                      name: FileService.isFavoritesPlaylist(number)
                                          ? nestedContext.tr('Favorites')
                                          : playlistNames[number] ?? nestedContext.tr('Playlist {0}', [number]),
                                      artwork: PlaylistArtwork(
                                        tracks: _playlistArtworkTracks[number] ?? const [],
                                        favorite: FileService.isFavoritesPlaylist(number),
                                        revision: _artworkRevision,
                                        iconSize: 18,
                                      ),
                                      selected: number == activePlaylistNumber,
                                      favorite: FileService.isFavoritesPlaylist(number),
                                      onSelected: () {
                                        unawaited(_switchPlaylist(number));
                                        unawaited(themeProvider.setListeningFocus(ListeningFocus.local));
                                      },
                                      onActions: () => _showPlaylistActions(number),
                                    ),
                                ],
                                downloads: _buildRootDownloadQueueToggle(),
                                content: Platform.isAndroid ? const SizedBox.shrink() : _buildModernBody(nestedContext),
                                pageBuilder: Platform.isAndroid
                                    ? (context, index) => _buildModernBody(context, destination: index)
                                    : null,
                                player: CompactPlayer(
                                  handler: widget.handler,
                                  onExpand: (path) => unawaited(_handleNowPlayingArtworkTap(path)),
                                  onQueue: _toggleUpcomingQueue,
                                ),
                              )
                            : AnimatedSwitcher(
                                duration: resonanceDuration(nestedContext, const Duration(milliseconds: 320)),
                                switchInCurve: Curves.easeOutCubic,
                                transitionBuilder: (child, animation) {
                                  final enteringDiscover = child.key == const ValueKey(ListeningFocus.stream);
                                  return FadeTransition(
                                    alwaysIncludeSemantics: Theme.of(nestedContext).platform == TargetPlatform.windows,
                                    opacity: animation,
                                    child: SlideTransition(
                                      position: Tween<Offset>(
                                        begin: Offset(enteringDiscover ? 0.04 : -0.04, 0),
                                        end: Offset.zero,
                                      ).animate(animation),
                                      child: child,
                                    ),
                                  );
                                },
                                // Drop the outgoing page immediately: the library
                                // owns track GlobalKeys that must never be mounted
                                // twice during rapid focus switches.
                                layoutBuilder: (currentChild, _) => currentChild ?? const SizedBox.shrink(),
                                child: KeyedSubtree(
                                  key: ValueKey(themeProvider.listeningFocus),
                                  child: _buildBody(nestedContext),
                                ),
                              ),
                      ),
                    );
              if (!_showIntro) return content;
              // Prepare the actual page underneath the cinematic opening. Its
              // removal reveals a ready page instead of starting another load.
              return Stack(
                fit: StackFit.expand,
                children: [
                  IgnorePointer(child: content),
                  CinematicIntro(
                    position: _introPosition,
                    onDismiss: () => unawaited(_dismissIntro()),
                    viceCity: viceCity,
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  void _syncWindowsChrome(bool enabled) {
    if (!Platform.isWindows || _windowsChromeEnabled == enabled) return;
    _windowsChromeEnabled = enabled;
    unawaited(
      windowManager
          .setTitleBarStyle(enabled ? TitleBarStyle.hidden : TitleBarStyle.normal, windowButtonVisibility: !enabled)
          .catchError((error) => _shutdownLog('Windows title bar update failed: $error')),
    );
  }

  Future<void> _openSettings(BuildContext context) async {
    if (_settingsRouteOpen) return;
    _settingsRouteOpen = true;
    try {
      await Navigator.push(
        context,
        PageRouteBuilder(
          pageBuilder: (_, __, ___) => SettingsScreen(onExit: _exitApp),
          transitionsBuilder: resonancePageTransition,
          transitionDuration: resonanceDuration(context, const Duration(milliseconds: 280)),
        ),
      );
      if (mounted) {
        setState(() => _artworkRevision++);
        await _loadPlaylistFromDisk();
      }
    } finally {
      _settingsRouteOpen = false;
    }
  }

  Future<void> _openHistory(BuildContext context) async {
    await Navigator.push<void>(
      context,
      PageRouteBuilder<void>(
        pageBuilder: (_, __, ___) => HistoryScreen(
          playlistNumber: activePlaylistNumber,
          playlistName: playlistNames[activePlaylistNumber] ?? 'Playlist $activePlaylistNumber',
        ),
        transitionsBuilder: resonancePageTransition,
        transitionDuration: resonanceDuration(context, const Duration(milliseconds: 280)),
      ),
    );
    if (mounted) await _loadPlaylistFromDisk();
  }

  PreferredSizeWidget _buildAppBar(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final focus = context.watch<ThemeProvider>().listeningFocus;
    final isStreamFocus = focus == ListeningFocus.stream;
    if (Platform.isWindows && useWindowsNativeControls(context)) {
      final border = theme.colorScheme.outline;
      final surface = theme.colorScheme.surface;
      return PreferredSize(
        preferredSize: const Size.fromHeight(46),
        child: Material(
          color: surface,
          child: Container(
            height: 46,
            padding: const EdgeInsetsDirectional.only(start: 14, end: 8),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: border)),
            ),
            child: Row(
              children: [
                AnimatedSwitcher(
                  duration: resonanceDuration(context, const Duration(milliseconds: 220)),
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(begin: const Offset(0, 0.16), end: Offset.zero).animate(animation),
                      child: child,
                    ),
                  ),
                  child: ViceCityTitle(
                    isStreamFocus ? 'Discover' : 'Library',
                    key: ValueKey(focus),
                    style: theme.appBarTheme.titleTextStyle,
                  ),
                ),
                const Spacer(),
                Row(
                  key: const Key('listening-focus-switcher'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildFocusTab(context, focus, ListeningFocus.local, 'Library', Icons.library_music_rounded),
                    _buildFocusTab(context, focus, ListeningFocus.stream, 'Discover', Icons.explore_rounded),
                  ],
                ),
                const SizedBox(width: 8),
                if (isStreamFocus) _buildRootDownloadQueueToggle(compact: true),
                IconButton(
                  key: const Key('windows-history-command'),
                  onPressed: () => _openHistory(context),
                  icon: const Icon(Icons.history_rounded, size: 18),
                  tooltip: context.tr("History"),
                ),
                IconButton(
                  key: const Key('windows-settings-command'),
                  onPressed: () => _openSettings(context),
                  icon: const Icon(Icons.settings_outlined, size: 18),
                  tooltip: context.tr("Settings"),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return AppBar(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      title: InkWell(
        key: const Key('listening-focus-switcher'),
        borderRadius: resonanceBorderRadius(context, 8),
        onTap: () => context.read<ThemeProvider>().setListeningFocus(
          isStreamFocus ? ListeningFocus.local : ListeningFocus.stream,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Theme.of(context).colorScheme.primary,
                boxShadow: [
                  BoxShadow(
                    color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.6),
                    blurRadius: 8,
                    spreadRadius: 1,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            AnimatedSwitcher(
              duration: resonanceDuration(context, const Duration(milliseconds: 220)),
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(begin: const Offset(0, 0.16), end: Offset.zero).animate(animation),
                  child: child,
                ),
              ),
              child: ViceCityTitle(
                isStreamFocus ? 'Discover' : 'Resonance',
                key: ValueKey(focus),
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.5,
                  color: isDark ? const Color(0xFFE2E8F0) : const Color(0xFF0F172A),
                ),
              ),
            ),
          ],
        ),
      ),
      centerTitle: true,
      actions: [
        if (isStreamFocus) _buildRootDownloadQueueToggle(),
        IconButton(
          onPressed: () => _openHistory(context),
          icon: Icon(Icons.history_rounded, color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B)),
          tooltip: context.tr("History"),
        ),
        IconButton(
          onPressed: () => _openSettings(context),
          icon: Icon(Icons.tune_rounded, color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B)),
          tooltip: context.tr("Settings"),
        ),
      ],
    );
  }

  Widget _buildFocusTab(
    BuildContext context,
    ListeningFocus current,
    ListeningFocus option,
    String label,
    IconData icon,
  ) => ListeningFocusTab(
    label: label,
    icon: icon,
    selected: current == option,
    onTap: () => context.read<ThemeProvider>().setListeningFocus(option),
  );

  Future<void> _openDownloadQueue() async {
    final overlay = _navigatorKey.currentState?.overlay?.context;
    if (_downloadSheetOpen || overlay == null) return;
    _downloadSheetOpen = true;
    try {
      await showDownloadQueue(overlay);
    } finally {
      _downloadSheetOpen = false;
    }
  }

  Widget _buildRootDownloadQueueToggle({bool compact = false}) => AnimatedBuilder(
    animation: DownloadQueueController.instance,
    builder: (context, _) {
      final queue = DownloadQueueController.instance;
      return IconButton(
        key: const Key('root-download-queue-toggle'),
        tooltip: context.tr("Download queue"),
        onPressed: _openDownloadQueue,
        icon: Badge(
          isLabelVisible: queue.pendingCount > 0,
          label: Text('${queue.pendingCount}'),
          child: Icon(
            Platform.isAndroid
                ? Icons.download_rounded
                : queue.queueMode
                ? Icons.playlist_add_check_circle_rounded
                : Icons.playlist_add_rounded,
            size: compact ? 18 : null,
          ),
        ),
      );
    },
  );

  Widget _buildModernBody(BuildContext context, {int? destination}) {
    final body = _buildBody(context, modern: true, destination: destination);
    if (!Platform.isWindows) return body;
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        children: [
          Expanded(child: body),
          if (_queueDrawerOpen)
            SizedBox(
              width: (constraints.maxWidth * 0.32).clamp(260.0, 340.0),
              child: UpcomingQueuePanel(
                mediaItemStream: widget.handler.mediaItem,
                initialMediaItem: widget.handler.mediaItem.value,
                revision: widget.handler.playbackModeRevision,
                loadSnapshot: widget.handler.playbackQueueSnapshot,
                resolveArtwork: widget.handler.queueArtworkUri,
                onPlay: widget.handler.playPlaybackQueueEntry,
                onClose: _toggleUpcomingQueue,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext nestedContext, {bool modern = false, int? destination}) {
    final focus = nestedContext.watch<ThemeProvider>().listeningFocus;
    final search = modern && (destination == null ? _modernSearch : destination == 1);
    if (destination == null ? focus == ListeningFocus.stream : destination != 2) {
      return Column(
        children: [
          Expanded(
            child: YoutubeSearchScreen(
              key: ValueKey('discover-$activePlaylistNumber-$search'),
              playlistNumber: activePlaylistNumber,
              playlistName: playlistNames[activePlaylistNumber] ?? 'Playlist $activePlaylistNumber',
              embedded: true,
              startOnMusicHome: !search && YoutubeAccessService.active?.isConfigured == true,
              searchOnly: search,
              compactResults: modern,
              onLibraryChanged: () => unawaited(_loadPlaylistFromDisk()),
              onOpenLibrary: () => nestedContext.read<ThemeProvider>().setListeningFocus(ListeningFocus.local),
            ),
          ),
          if (modern)
            const SizedBox.shrink()
          else if (Platform.isAndroid)
            _buildStreamControls()
          else ...[
            AlbumCover(
              onTap: _handleNowPlayingTap,
              onArtworkTap: _handleNowPlayingArtworkTap,
              onQueueRequested: _toggleUpcomingQueue,
              artworkRevision: _artworkRevision,
            ),
            const PlayerControls(),
          ],
        ],
      );
    }
    final trackListWidget = isLoading
        ? Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 32,
                  height: 32,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Theme.of(nestedContext).colorScheme.primary),
                ),
                const SizedBox(height: 16),
                Text(
                  nestedContext.tr("Loading library..."),
                  style: TextStyle(color: const Color(0xFF64748B), fontSize: 13, letterSpacing: 0.3),
                ),
              ],
            ),
          )
        : TrackList(
            tracks: playlist,
            searchRequest: _playlistSearchRequest,
            playlistNumber: activePlaylistNumber,
            controller: _playlistScrollController,
            pulsingTrackIndex: _pulsingTrackIndex,
            pulse: _trackPulse,
            artworkRevision: _artworkRevision,
            selectedIndices: _selectedTrackIndices,
            onSelectionToggle: _toggleTrackSelection,
            itemKeyForIndex: _trackItemKey,
            onTrackDeleted: (index, trackPath) async {
              final before = List<String>.of(playlist);
              final updated = List<String>.of(before)..removeAt(index);
              try {
                final undo = await FileService().editPlaylistsWithUndo(
                  {activePlaylistNumber: updated},
                  expected: {activePlaylistNumber: before},
                );
                if (!mounted) return;
                await _loadPlaylistFromDisk();
                _showPlaylistUndo(undo, nestedContext.tr('Track removed from playlist.'));
              } catch (_) {
                if (mounted) {
                  await _loadPlaylistFromDisk();
                  _showPlaylistUndo(null, nestedContext.tr('Could not change playlist. Refresh and try again.'));
                }
              }
            },
            onTrackDeletedEverywhere: (trackPath) => unawaited(_deleteTrackEverywhere(trackPath)),
            onReorder: _handleReorder,
          );
    final animatedTrackList = AnimatedSwitcher(
      duration: const Duration(milliseconds: 240),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) {
        final offset = Tween<Offset>(begin: const Offset(0.025, 0), end: Offset.zero).animate(animation);
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(position: offset, child: child),
        );
      },
      child: KeyedSubtree(key: ValueKey('$activePlaylistNumber-$isLoading'), child: trackListWidget),
    );

    final library = Column(
      children: [
        // ── Toolbar row ──
        modern ? _buildModernLibraryHeader(nestedContext) : _buildToolbar(nestedContext),

        // ── Track list ──
        Expanded(
          child: _isDesktop
              ? DropTarget(
                  onDragEntered: (_) => setState(() => _isDragging = true),
                  onDragExited: (_) => setState(() => _isDragging = false),
                  onDragDone: (_) => setState(() => _isDragging = false),
                  child: Stack(
                    children: [
                      DropZone(
                        onFileAdded: (newPath) {
                          setState(() => playlist.add(newPath));
                          widget.handler.playbackModeRevision.value++;
                        },
                        child: animatedTrackList,
                      ),
                      DropOverlay(isDragging: _isDragging),
                    ],
                  ),
                )
              : animatedTrackList,
        ),

        // ── Player panel ──
        if (!modern)
          AlbumCover(
            onTap: _handleNowPlayingTap,
            onArtworkTap: _handleNowPlayingArtworkTap,
            onQueueRequested: _toggleUpcomingQueue,
            artworkRevision: _artworkRevision,
          ),
        if (!modern) PlayerControls(),
      ],
    );
    if (modern || !Platform.isWindows || !_queueDrawerOpen) return library;
    return LayoutBuilder(
      builder: (context, constraints) {
        final drawerWidth = (constraints.maxWidth * 0.30).clamp(280.0, 360.0);
        return Row(
          children: [
            Expanded(child: library),
            SizedBox(
              width: drawerWidth,
              child: UpcomingQueuePanel(
                mediaItemStream: widget.handler.mediaItem,
                initialMediaItem: widget.handler.mediaItem.value,
                revision: widget.handler.playbackModeRevision,
                loadSnapshot: widget.handler.playbackQueueSnapshot,
                resolveArtwork: widget.handler.queueArtworkUri,
                onPlay: widget.handler.playPlaybackQueueEntry,
                onClose: _toggleUpcomingQueue,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildStreamControls() {
    final colors = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          key: const Key('stream-controls-toggle'),
          onTap: () => setState(() => _streamControlsExpanded = !_streamControlsExpanded),
          child: SizedBox(
            height: _streamControlsExpanded ? 30 : 44,
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _streamControlsExpanded ? Icons.keyboard_arrow_down_rounded : Icons.keyboard_arrow_up_rounded,
                    color: colors.onSurfaceVariant,
                  ),
                  if (!_streamControlsExpanded) ...[
                    const SizedBox(width: 4),
                    Text(context.tr("Show player"), style: TextStyle(color: colors.onSurfaceVariant)),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (_streamControlsExpanded) ...[
          AlbumCover(
            onTap: _handleNowPlayingTap,
            onArtworkTap: _handleNowPlayingArtworkTap,
            onQueueRequested: _toggleUpcomingQueue,
            artworkRevision: _artworkRevision,
          ),
          const PlayerControls(),
        ],
      ],
    );
  }

  void _toggleUpcomingQueue() {
    if (Platform.isWindows) {
      setState(() => _queueDrawerOpen = !_queueDrawerOpen);
      return;
    }
    if (!Platform.isAndroid) return;
    final navigator = _navigatorKey.currentState;
    if (navigator == null || _mobileQueueOpen) return;
    _mobileQueueOpen = true;
    unawaited(
      showUpcomingQueueSheet(
        navigator,
        panel: (close) => UpcomingQueuePanel(
          compact: true,
          mediaItemStream: widget.handler.mediaItem,
          initialMediaItem: widget.handler.mediaItem.value,
          revision: widget.handler.playbackModeRevision,
          loadSnapshot: widget.handler.playbackQueueSnapshot,
          resolveArtwork: widget.handler.queueArtworkUri,
          onPlay: widget.handler.playPlaybackQueueEntry,
          onClose: close,
        ),
      ).whenComplete(() => _mobileQueueOpen = false),
    );
  }

  Widget _buildModernLibraryHeader(BuildContext context) {
    if (_selectedTrackIndices.isNotEmpty) return _buildSelectionToolbar(context);
    final colors = Theme.of(context).colorScheme;
    final favorite = FileService.isFavoritesPlaylist(activePlaylistNumber);
    final name = favorite
        ? context.tr('Favorites')
        : playlistNames[activePlaylistNumber] ?? context.tr('Playlist {0}', [activePlaylistNumber]);
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 600;
        final compactPlay = constraints.maxWidth < 360 || MediaQuery.textScalerOf(context).scale(1) > 1.2;
        return Padding(
          padding: EdgeInsetsDirectional.fromSTEB(narrow ? 20 : 24, 10, narrow ? 12 : 24, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(
                    width: narrow ? 72 : 96,
                    height: narrow ? 72 : 96,
                    child: PlaylistArtwork(tracks: playlist, favorite: favorite, revision: _artworkRevision),
                  ),
                  const SizedBox(width: 20),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(context.tr('Playlist'), style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant)),
                        const SizedBox(height: 4),
                        Text(
                          name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: narrow ? 24 : 32,
                            height: 1.12,
                            letterSpacing: -.6,
                            fontWeight: FontWeight.w700,
                            color: favorite ? FavoritesRepository.gold : colors.onSurface,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          context.tr('{0} tracks', [playlist.length]),
                          style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Tooltip(
                    message: context.tr('Play'),
                    child: FilledButton.icon(
                      onPressed: playlist.isEmpty
                          ? null
                          : () async {
                              final path = playlist.first;
                              final metadata = await MetadataCacheService.get(path);
                              if (!mounted) return;
                              await widget.handler.loadTrack(
                                path,
                                metadata?.title ?? p.basenameWithoutExtension(path),
                                metadata?.artist ?? 'Unknown Artist',
                              );
                            },
                      icon: const Icon(Icons.play_arrow_rounded, size: 21),
                      label: compactPlay ? const SizedBox.shrink() : Text(context.tr('Play')),
                      style: FilledButton.styleFrom(
                        padding: EdgeInsets.symmetric(horizontal: compactPlay ? 12 : 20, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: context.tr('Sort tracks'),
                    onPressed: playlist.isEmpty ? null : () => _sortActivePlaylist(),
                    icon: const Icon(Icons.sort_rounded, size: 22),
                  ),
                  if (Platform.isAndroid)
                    IconButton(
                      tooltip: context.tr('Search this playlist'),
                      onPressed: () => setState(() => _playlistSearchRequest++),
                      icon: const Icon(Icons.search_rounded, size: 22),
                    ),
                  const Spacer(),
                  if (!Platform.isAndroid)
                    IconButton(
                      tooltip: context.tr('Shazam / Identify a song'),
                      onPressed: () => _identifySong(context),
                      icon: const Icon(Icons.graphic_eq_rounded, size: 21),
                    ),
                  _buildPlaylistMenu(),
                  _buildCompactActionsMenu(context),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildToolbar(BuildContext context) {
    if (_selectedTrackIndices.isNotEmpty) return _buildSelectionToolbar(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final windowsNative = Platform.isWindows && useWindowsNativeControls(context);
    final trackCount = playlist.length;
    return Container(
      padding: windowsNative
          ? const EdgeInsetsDirectional.fromSTEB(14, 5, 8, 5)
          : const EdgeInsetsDirectional.fromSTEB(16, 4, 8, 8),
      decoration: windowsNative
          ? BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              border: Border(bottom: BorderSide(color: Theme.of(context).colorScheme.outline)),
            )
          : null,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 680;
          return Row(
            children: [
              Expanded(
                child: Text(
                  '${FileService.isFavoritesPlaylist(activePlaylistNumber) ? context.tr('Favorites') : playlistNames[activePlaylistNumber] ?? context.tr('Playlist {0}', [activePlaylistNumber])} - ${trackCount == 0 ? context.tr('No tracks') : context.tr('{0} tracks', [trackCount])}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: FileService.isFavoritesPlaylist(activePlaylistNumber)
                        ? FavoritesRepository.gold
                        : isDark
                        ? const Color(0xFF64748B)
                        : const Color(0xFF94A3B8),
                    letterSpacing: 0.3,
                  ),
                ),
              ),
              if (!compact && !Platform.isAndroid) ..._wideTransferActions(context),
              _buildPlaylistMenu(),
              IconButton(
                key: const Key('music-recognition-button'),
                onPressed: () => _identifySong(context),
                icon: const Icon(Icons.graphic_eq_rounded),
                tooltip: context.tr("Shazam / Identify a song"),
              ),
              if (Platform.isAndroid)
                PopupMenuButton<bool>(
                  tooltip: context.tr("Search"),
                  icon: const Icon(Icons.search_rounded),
                  onSelected: (inPlaylist) {
                    if (inPlaylist) {
                      setState(() => _playlistSearchRequest++);
                    } else {
                      _openSearch(context);
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: true,
                      enabled: playlist.isNotEmpty,
                      child: _ToolbarMenuLabel(
                        icon: Icons.queue_music_rounded,
                        label: context.tr("Search this playlist"),
                      ),
                    ),
                    PopupMenuItem(
                      value: false,
                      child: _ToolbarMenuLabel(icon: Icons.travel_explore_rounded, label: context.tr("Search YouTube")),
                    ),
                  ],
                )
              else
                IconButton(
                  onPressed: () => _openSearch(context),
                  icon: const Icon(Icons.search_rounded),
                  tooltip: context.tr("Search YouTube"),
                ),
              if (!compact && !Platform.isAndroid) ..._wideLibraryActions(context),
              if (compact || Platform.isAndroid) _buildCompactActionsMenu(context),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSelectionToolbar(BuildContext context) {
    final windowsNative = Platform.isWindows && useWindowsNativeControls(context);
    final allSelected = _selectedTrackIndices.length == playlist.length;
    return Container(
      key: const Key('track-selection-toolbar'),
      padding: windowsNative
          ? const EdgeInsetsDirectional.fromSTEB(8, 5, 8, 5)
          : const EdgeInsetsDirectional.fromSTEB(8, 4, 8, 8),
      decoration: windowsNative
          ? BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              border: Border(bottom: BorderSide(color: Theme.of(context).colorScheme.outline)),
            )
          : null,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 620;
          return Row(
            children: [
              IconButton(
                onPressed: _clearTrackSelection,
                icon: const Icon(Icons.close_rounded),
                tooltip: context.tr("Cancel selection"),
              ),
              Expanded(
                child: Text(
                  context.tr("{0} selected", [_selectedTrackIndices.length]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                onPressed: allSelected ? _clearTrackSelection : _selectAllTracks,
                icon: Icon(allSelected ? Icons.deselect_rounded : Icons.select_all_rounded),
                tooltip: allSelected ? context.tr("Select none") : context.tr("Select all"),
              ),
              FavoriteTracksButton(
                key: const Key('favorite-selected-tracks'),
                tracks: selectedTracks(playlist, _selectedTrackIndices),
                onPressed: (favorite) =>
                    unawaited(_setTracksFavorite(selectedTracks(playlist, _selectedTrackIndices), favorite)),
              ),
              if (!compact)
                IconButton(
                  icon: const Icon(Icons.tune_rounded),
                  tooltip: context.tr('Apply preset to selected tracks'),
                  onPressed: () =>
                      applyPresetToSelection(context, widget.handler, selectedTracks(playlist, _selectedTrackIndices)),
                ),
              if (!compact) ...[
                IconButton(
                  onPressed: playlistNumbers.length > 1 ? () => _copyOrMoveSelected(move: false) : null,
                  icon: const Icon(Icons.copy_all_rounded),
                  tooltip: context.tr("Copy to playlist"),
                ),
                IconButton(
                  onPressed: playlistNumbers.length > 1 ? () => _copyOrMoveSelected(move: true) : null,
                  icon: const Icon(Icons.drive_file_move_rounded),
                  tooltip: context.tr("Move to playlist"),
                ),
                IconButton(
                  onPressed: _removeSelectedFromPlaylist,
                  icon: const Icon(Icons.playlist_remove_rounded),
                  tooltip: context.tr("Remove from playlist"),
                ),
                IconButton(
                  onPressed: _deleteSelectedTracks,
                  icon: Icon(Icons.delete_forever_rounded, color: Theme.of(context).colorScheme.error),
                  tooltip: context.tr("Delete everywhere"),
                ),
              ] else
                PopupMenuButton<_SelectionAction>(
                  tooltip: context.tr("Selected track actions"),
                  icon: const Icon(Icons.more_vert_rounded),
                  onSelected: _handleSelectionAction,
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: _SelectionAction.preset,
                      child: _ToolbarMenuLabel(
                        icon: Icons.tune_rounded,
                        label: context.tr('Apply preset to selected tracks'),
                      ),
                    ),
                    PopupMenuItem(
                      value: _SelectionAction.copy,
                      enabled: playlistNumbers.length > 1,
                      child: _ToolbarMenuLabel(icon: Icons.copy_all_rounded, label: context.tr("Copy to playlist")),
                    ),
                    PopupMenuItem(
                      value: _SelectionAction.move,
                      enabled: playlistNumbers.length > 1,
                      child: _ToolbarMenuLabel(
                        icon: Icons.drive_file_move_rounded,
                        label: context.tr("Move to playlist"),
                      ),
                    ),
                    PopupMenuItem(
                      value: _SelectionAction.remove,
                      child: _ToolbarMenuLabel(
                        icon: Icons.playlist_remove_rounded,
                        label: context.tr("Remove from playlist"),
                      ),
                    ),
                    PopupMenuItem(
                      value: _SelectionAction.delete,
                      child: _ToolbarMenuLabel(
                        icon: Icons.delete_forever_rounded,
                        label: context.tr("Delete everywhere"),
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                ),
            ],
          );
        },
      ),
    );
  }

  void _handleSelectionAction(_SelectionAction action) {
    switch (action) {
      case _SelectionAction.preset:
        unawaited(applyPresetToSelection(context, widget.handler, selectedTracks(playlist, _selectedTrackIndices)));
      case _SelectionAction.copy:
        unawaited(_copyOrMoveSelected(move: false));
      case _SelectionAction.move:
        unawaited(_copyOrMoveSelected(move: true));
      case _SelectionAction.remove:
        unawaited(_removeSelectedFromPlaylist());
      case _SelectionAction.delete:
        unawaited(_deleteSelectedTracks());
    }
  }

  List<Widget> _wideTransferActions(BuildContext context) => [
    IconButton(
      onPressed: () => setState(() => _artworkRevision++),
      icon: const Icon(Icons.refresh_rounded, size: 20),
      tooltip: context.tr("Refresh track covers"),
    ),
    IconButton(
      onPressed: () => _transferCurrentPlaylist(context),
      icon: const Icon(Icons.qr_code_2_rounded, size: 21),
      tooltip: context.tr("Transfer current playlist"),
    ),
    IconButton(
      onPressed: () => _importTransferredPlaylist(context),
      icon: const Icon(Icons.qr_code_scanner_rounded, size: 21),
      tooltip: context.tr("Import playlist from another device"),
    ),
    IconButton(
      onPressed: () => _importExternalPlaylist(context),
      icon: const Icon(Icons.playlist_add_rounded, size: 22),
      tooltip: context.tr("Cross-website playlist import"),
    ),
  ];

  List<Widget> _wideLibraryActions(BuildContext context) => [
    IconButton(onPressed: _pickExternal, icon: const Icon(Icons.file_open_outlined), tooltip: context.tr('Open file')),
    IconButton(
      onPressed: () => _importLocalTracks(context),
      icon: const Icon(Icons.add_rounded),
      tooltip: context.tr("Import local tracks"),
    ),
  ];

  Widget _buildCompactActionsMenu(BuildContext context) => PopupMenuButton<_ToolbarAction>(
    tooltip: context.tr("More playlist actions"),
    icon: const Icon(Icons.more_vert_rounded),
    onSelected: (action) => _handleToolbarAction(context, action),
    itemBuilder: (_) => [
      if (Platform.isAndroid && context.read<ThemeProvider>().modernLayout)
        PopupMenuItem(
          value: _ToolbarAction.identify,
          child: _ToolbarMenuLabel(icon: Icons.graphic_eq_rounded, label: context.tr('Shazam / Identify a song')),
        ),
      PopupMenuItem(
        value: _ToolbarAction.refresh,
        child: _ToolbarMenuLabel(icon: Icons.refresh_rounded, label: context.tr("Refresh track covers")),
      ),
      PopupMenuItem(
        value: _ToolbarAction.transfer,
        child: _ToolbarMenuLabel(icon: Icons.qr_code_2_rounded, label: context.tr("Transfer current playlist")),
      ),
      PopupMenuItem(
        value: _ToolbarAction.importTransfer,
        child: _ToolbarMenuLabel(icon: Icons.qr_code_scanner_rounded, label: context.tr("Import playlist QR")),
      ),
      PopupMenuItem(
        value: _ToolbarAction.importExternal,
        child: _ToolbarMenuLabel(icon: Icons.playlist_add_rounded, label: context.tr("Cross-website playlist import")),
      ),
      PopupMenuItem(
        value: _ToolbarAction.openFile,
        child: _ToolbarMenuLabel(icon: Icons.file_open_outlined, label: context.tr('Open file')),
      ),
      PopupMenuItem(
        value: _ToolbarAction.importLocal,
        child: _ToolbarMenuLabel(icon: Icons.add_rounded, label: context.tr("Import local tracks")),
      ),
      if (Platform.isAndroid)
        PopupMenuItem(
          value: _ToolbarAction.sync,
          child: _ToolbarMenuLabel(
            icon: SyncSessionService.instance.active ? Icons.spatial_audio_rounded : Icons.spatial_audio_off_rounded,
            label: SyncSessionService.instance.active
                ? context.tr("Resonance Sync · Active")
                : context.tr("Resonance Sync"),
            color: SyncSessionService.instance.active ? Theme.of(context).colorScheme.primary : null,
          ),
        ),
    ],
  );

  void _handleToolbarAction(BuildContext context, _ToolbarAction action) {
    switch (action) {
      case _ToolbarAction.identify:
        unawaited(_identifySong(context));
      case _ToolbarAction.refresh:
        setState(() => _artworkRevision++);
      case _ToolbarAction.transfer:
        unawaited(_transferCurrentPlaylist(context));
      case _ToolbarAction.importTransfer:
        unawaited(_importTransferredPlaylist(context));
      case _ToolbarAction.importExternal:
        unawaited(_importExternalPlaylist(context));
      case _ToolbarAction.openFile:
        unawaited(_pickExternal());
      case _ToolbarAction.importLocal:
        unawaited(_importLocalTracks(context));
      case _ToolbarAction.sync:
        unawaited(_openSync(context));
    }
  }

  int _openEpoch = 0;
  Future<void> _pickExternal() async {
    final selection = await FilePicker.pickFiles();
    final file = selection?.files.singleOrNull;
    if (file?.path != null) await _openExternal(file!.path!, file.name);
  }

  Future<void> _openExternal(String path, [String? name]) async {
    final epoch = ++_openEpoch;
    try {
      if (_showIntro) await _dismissIntro();
      final track = await ExternalTrack.prepare(path, name);
      if (!mounted || epoch != _openEpoch) return;
      final nav = _navigatorKey.currentState!;
      await widget.handler.initialization;
      if (!mounted || epoch != _openEpoch) return;
      await widget.handler.openExternal(
        track.path,
        track.title,
        track.artist,
        track.recipe,
        track.cover,
        locked: track.locked,
      );
      if (!mounted || epoch != _openEpoch) return;
      unawaited(context.read<ThemeProvider>().setListeningFocus(ListeningFocus.local));
      if (!StandalonePlayerScreen.visible) {
        nav.popUntil((route) => route.isFirst);
        unawaited(nav.push<void>(resonancePlayerRoute<void>(nav.context, (_) => const StandalonePlayerScreen())));
      }
    } catch (e) {
      if (!mounted || epoch != _openEpoch) return;
      final ctx = _navigatorKey.currentState?.overlay?.context;
      if (ctx != null) {
        ScaffoldMessenger.of(ctx).showSnackBar(
          SnackBar(
            content: Text(e is FormatException ? e.message : ctx.tr('Could not open this audio file.')),
            action: SnackBarAction(label: ctx.tr('Open file'), onPressed: _pickExternal),
          ),
        );
      }
    }
  }

  Future<void> _importLocalTracks(BuildContext context) async {
    await ImportTrackButton.selectFiles(context, (newPath) {
      if (mounted) {
        setState(() => playlist.add(newPath));
        widget.handler.playbackModeRevision.value++;
      }
    });
  }

  Future<void> _openSync(BuildContext context) async {
    await showSyncLauncher(
      context,
      handler: widget.handler,
      playlistNumber: activePlaylistNumber,
      playlistName: playlistNames[activePlaylistNumber] ?? 'Playlist $activePlaylistNumber',
      tracks: List<String>.from(playlist),
    );
    if (!mounted) return;
    await _loadPlaylistFromDisk();
  }

  Future<void> _openSearch(BuildContext context) async {
    final capturedNumber = activePlaylistNumber;
    final capturedName = playlistNames[capturedNumber] ?? 'Playlist $capturedNumber';
    final addedTrack = await Navigator.push<String?>(
      context,
      MaterialPageRoute<String?>(
        builder: (_) => YoutubeSearchScreen(playlistNumber: capturedNumber, playlistName: capturedName),
      ),
    );
    if (!mounted) return;
    await _loadPlaylistFromDisk();
    if (addedTrack != null && mounted) await _revealCurrentTrack(addedTrack);
  }

  Future<void> _identifySong(
    BuildContext context, {
    MusicRecognitionSource? initialSource,
    bool tileTriggered = false,
  }) async {
    final match = await showMusicRecognitionDialog(context, initialSource: initialSource, tileTriggered: tileTriggered);
    if (!mounted || match == null) return;

    await _openRecognitionSearch(context, match);
  }

  Future<void> _openRecognitionSearch(
    BuildContext context,
    MusicRecognitionResult match, {
    String? pendingResultId,
  }) async {
    final capturedNumber = activePlaylistNumber;
    final capturedName = playlistNames[capturedNumber] ?? 'Playlist $capturedNumber';
    final route = Navigator.push<String?>(
      context,
      MaterialPageRoute<String?>(
        builder: (_) => YoutubeSearchScreen(
          playlistNumber: capturedNumber,
          playlistName: capturedName,
          initialQuery: match.youtubeQuery,
          recognitionLabel: [match.title, if (match.artist.isNotEmpty) match.artist].join(' — '),
        ),
      ),
    );
    if (pendingResultId != null) {
      await AndroidEntrypointService.clearPendingRecognitionResult(pendingResultId);
    }
    final addedTrack = await route;
    if (!mounted) return;
    await _loadPlaylistFromDisk();
    if (addedTrack != null && mounted) await _revealCurrentTrack(addedTrack);
  }

  Future<void> _handleNowPlayingTap(String trackPath) async {
    final handler = Provider.of<PlayerHandler>(context, listen: false);
    final navigator = _navigatorKey.currentState;
    if (navigator == null) return;
    await navigateFromNowPlaying(
      navigator: navigator,
      isStandalone: handler.isStandaloneMode,
      trackPath: trackPath,
      revealTrack: _revealCurrentTrack,
      standaloneRouteBuilder: () => resonancePlayerRoute<void>(
        navigator.context,
        (_) => StandalonePlayerScreen(onLibraryChanged: () => unawaited(_loadPlaylistFromDisk())),
      ),
    );
  }

  Future<void> _handleNowPlayingArtworkTap(String trackPath) async {
    final handler = Provider.of<PlayerHandler>(context, listen: false);
    final navigator = _navigatorKey.currentState;
    if (navigator == null) return;

    if (handler.isStandaloneMode) {
      await navigator.push<void>(
        resonancePlayerRoute<void>(
          navigator.context,
          (_) => StandalonePlayerScreen(onLibraryChanged: () => unawaited(_loadPlaylistFromDisk())),
        ),
      );
      return;
    }

    final item = handler.mediaItem.value;
    if (item == null) return;

    final service = FileService();
    int? playlistNumber = activePlaylistNumber;
    var playlistIndex = service.findTrackIndex(playlist, trackPath);

    if (playlistIndex < 0) {
      playlistNumber = await service.findPlaylistContaining(trackPath, preferredPlaylistNumber: activePlaylistNumber);
      if (!mounted || !navigator.mounted) return;
      if (playlistNumber != null) {
        final content = await service.readTextFromPlaylist(playlistNumber);
        final tracks = content
            .split('\n')
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty && !line.startsWith('#'))
            .toList();
        playlistIndex = service.findTrackIndex(tracks, trackPath);
      }
    }

    if (!mounted || !navigator.mounted) return;
    if (playlistNumber != null && playlistIndex >= 0) {
      final ready = await handler.preparePlaylistTrackForStandalone(
        trackPath,
        item.title,
        item.artist ?? 'Unknown Artist',
        playlistNumber: playlistNumber,
        playlistIndex: playlistIndex,
      );
      if (!ready || !mounted || !navigator.mounted) return;
    } else {
      // A restored/non-playlist track still gets a temporary large-player
      // presentation; leaving it restores the regular library interaction.
      handler.setStandalonePresentation(true);
    }

    await navigator.push<void>(
      resonancePlayerRoute<void>(navigator.context, (_) => const StandalonePlayerScreen(playlistTrack: true)),
    );
  }

  Widget _buildPlaylistMenu() {
    final favorites = context.watch<FavoritesRepository?>();
    final allFavorited = favorites?.allFavorite(playlist) ?? false;
    return PopupMenuButton<_PlaylistMenuAction>(
      tooltip: context.tr("Switch playlist"),
      icon: const Icon(Icons.queue_music_rounded),
      onSelected: (action) {
        switch (action.type) {
          case _PlaylistActionType.select:
            unawaited(_switchPlaylist(action.playlistNumber!));
          case _PlaylistActionType.create:
            unawaited(_createPlaylist());
          case _PlaylistActionType.rename:
            unawaited(_renameActivePlaylist());
          case _PlaylistActionType.delete:
            unawaited(_deleteActivePlaylist());
          case _PlaylistActionType.sort:
            unawaited(_sortActivePlaylist());
          case _PlaylistActionType.favoriteAll:
            unawaited(_favoriteAllTracks());
          case _PlaylistActionType.offline:
            final promptContext = _navigatorKey.currentState?.overlay?.context;
            if (promptContext != null) unawaited(showPlaylistOfflineDialog(promptContext, activePlaylistNumber));
          case _PlaylistActionType.browse:
            _navigatorKey.currentState?.push<void>(MaterialPageRoute(builder: (_) => const LibraryBrowserScreen()));
        }
      },
      itemBuilder: (menuContext) => [
        for (final number in playlistNumbers)
          PopupMenuItem<_PlaylistMenuAction>(
            value: _PlaylistMenuAction.select(number),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPress: () {
                Navigator.pop(menuContext);
                Future.microtask(() => _showPlaylistActions(number));
              },
              child: Row(
                children: [
                  Icon(
                    FileService.isFavoritesPlaylist(number)
                        ? Icons.star_rounded
                        : number == activePlaylistNumber
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 18,
                    color: FileService.isFavoritesPlaylist(number) ? FavoritesRepository.gold : null,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      FileService.isFavoritesPlaylist(number)
                          ? context.tr("Favorites")
                          : playlistNames[number] ?? context.tr("Playlist {0}", [number]),
                      overflow: TextOverflow.ellipsis,
                      style: FileService.isFavoritesPlaylist(number)
                          ? const TextStyle(color: FavoritesRepository.gold)
                          : null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: const _PlaylistMenuAction(_PlaylistActionType.browse),
          child: _ToolbarMenuLabel(icon: Icons.album_outlined, label: context.tr('Browse library')),
        ),
        PopupMenuItem(
          value: const _PlaylistMenuAction(_PlaylistActionType.offline),
          enabled: playlist.isNotEmpty,
          child: _ToolbarMenuLabel(icon: Icons.offline_pin_outlined, label: context.tr('Make available offline')),
        ),
        PopupMenuItem(
          enabled: playlist.isNotEmpty,
          value: const _PlaylistMenuAction(_PlaylistActionType.sort),
          child: _ToolbarMenuLabel(icon: Icons.sort_rounded, label: context.tr("Sort tracks")),
        ),
        PopupMenuItem(
          enabled: playlist.isNotEmpty,
          value: const _PlaylistMenuAction(_PlaylistActionType.favoriteAll),
          child: _ToolbarMenuLabel(
            icon: allFavorited ? Icons.star_rounded : Icons.star_outline_rounded,
            label: allFavorited ? context.tr("Unfavorite all tracks") : context.tr("Favorite all tracks"),
            color: FavoritesRepository.gold,
          ),
        ),
        PopupMenuItem(
          value: _PlaylistMenuAction(_PlaylistActionType.create),
          child: _ToolbarMenuLabel(icon: Icons.add_rounded, label: context.tr("New playlist")),
        ),
        if (!FileService.isFavoritesPlaylist(activePlaylistNumber))
          PopupMenuItem(
            value: _PlaylistMenuAction(_PlaylistActionType.rename),
            child: _ToolbarMenuLabel(icon: Icons.edit_rounded, label: context.tr("Rename current")),
          ),
        if (!FileService.isFavoritesPlaylist(activePlaylistNumber))
          PopupMenuItem(
            value: const _PlaylistMenuAction(_PlaylistActionType.delete),
            enabled: playlistNumbers.length > 2,
            child: _ToolbarMenuLabel(icon: Icons.delete_outline_rounded, label: context.tr("Delete current")),
          ),
      ],
    );
  }

  Future<void> _sortActivePlaylist() async {
    final navigator = _navigatorKey.currentState;
    if (navigator == null) return;
    try {
      if (await showPlaylistSortDialog(
            navigator,
            activePlaylistNumber,
            onUndo: (undo) => _showPlaylistUndo(undo, navigator.context.tr('Track order changed.')),
          ) &&
          mounted) {
        await _loadPlaylistFromDisk();
      }
    } catch (error) {
      final promptContext = navigator.overlay?.context;
      if (mounted && promptContext != null && promptContext.mounted) {
        ScaffoldMessenger.maybeOf(
          promptContext,
        )?.showSnackBar(SnackBar(content: Text(context.tr("Could not sort tracks: {0}", [error]))));
      }
    }
  }

  Future<void> _favoriteAllTracks() async {
    final tracks = List<String>.of(playlist);
    final favorites = context.read<FavoritesRepository?>();
    await _setTracksFavorite(tracks, !(favorites?.allFavorite(tracks) ?? false));
  }

  Future<void> _setTracksFavorite(List<String> tracks, bool favorite) async {
    if (tracks.isEmpty) return;
    final promptContext = _navigatorKey.currentState?.overlay?.context;
    try {
      final undo = await FileService().setTracksFavoriteWithUndo(tracks, favorite);
      if (mounted && promptContext != null && promptContext.mounted) {
        _showPlaylistUndo(
          undo,
          promptContext.tr(favorite ? 'Tracks added to Favorites.' : 'Tracks removed from Favorites.'),
        );
      }
    } catch (error) {
      if (mounted && promptContext != null && promptContext.mounted) {
        ScaffoldMessenger.of(
          promptContext,
        ).showSnackBar(SnackBar(content: Text(context.tr("Could not change favorites: {0}", [error]))));
      }
    }
  }
}

enum _ToolbarAction { openFile, refresh, transfer, importTransfer, importExternal, importLocal, sync, identify }

class _ToolbarMenuLabel extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? color;

  const _ToolbarMenuLabel({required this.icon, required this.label, this.color});

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 18, color: color),
      const SizedBox(width: 10),
      Flexible(
        child: Text(label, style: color == null ? null : TextStyle(color: color)),
      ),
    ],
  );
}

enum _PlaylistActionType { select, create, rename, delete, sort, favoriteAll, offline, browse }

enum _SelectionAction { preset, copy, move, remove, delete }

class _PlaylistMenuAction {
  final _PlaylistActionType type;
  final int? playlistNumber;
  const _PlaylistMenuAction(this.type) : playlistNumber = null;
  const _PlaylistMenuAction.select(this.playlistNumber) : type = _PlaylistActionType.select;
}

EncodedPlaylistTransfer _encodeTransferManifest(Map<String, dynamic> json) {
  return PlaylistTransferCodec.encode(PlaylistTransferManifest.fromJson(json));
}

class _IntroOverlay extends StatefulWidget {
  final VoidCallback onDismiss;

  const _IntroOverlay({required this.onDismiss});

  @override
  State<_IntroOverlay> createState() => _IntroOverlayState();
}

class _IntroOverlayState extends State<_IntroOverlay> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 3030))..forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onDismiss,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final progress = reduceMotion ? 0.72 : _controller.value;
          final entrance = Curves.easeOutExpo.transform((progress / 0.42).clamp(0.0, 1.0));
          final exit = 1 - Curves.easeInCubic.transform(((progress - 0.84) / 0.16).clamp(0.0, 1.0));
          final logoScale = 0.78 + entrance * 0.22;
          final wordReveal = Curves.easeOutCubic.transform(((progress - 0.28) / 0.34).clamp(0.0, 1.0));
          return Opacity(
            opacity: reduceMotion ? 1 : exit,
            child: Container(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.08),
                  radius: 1.08,
                  colors: [Color.lerp(const Color(0xFF15121D), primary, 0.09)!, const Color(0xFF07070B), Colors.black],
                ),
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Positioned.fill(child: CustomPaint(painter: _ResonancePainter(progress, primary, reduceMotion))),
                  Align(
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Opacity(
                          opacity: entrance,
                          child: Transform.scale(
                            scale: logoScale,
                            child: Container(
                              width: 82,
                              height: 82,
                              decoration: BoxDecoration(
                                borderRadius: resonanceBorderRadius(context, 22),
                                boxShadow: [
                                  BoxShadow(
                                    color: primary.withValues(alpha: 0.34 * entrance),
                                    blurRadius: 54,
                                    spreadRadius: 4,
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                borderRadius: resonanceBorderRadius(context, 22),
                                child: Image.asset('assets/icon/icon.png', fit: BoxFit.cover),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 28),
                        ClipRect(
                          child: Align(
                            heightFactor: wordReveal,
                            child: Opacity(
                              opacity: wordReveal,
                              child: Transform.translate(
                                offset: Offset(0, 10 * (1 - wordReveal)),
                                child: Text(
                                  context.tr("RESONANCE"),
                                  style: TextStyle(
                                    color: Color(0xFFF4F1FA),
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: AppStrings.of(context).locale.languageCode == 'ar' ? 0 : 6.2,
                                    decoration: TextDecoration.none,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    bottom: math.max(22, MediaQuery.paddingOf(context).bottom + 14),
                    child: Opacity(
                      opacity: 0.34 * wordReveal,
                      child: Text(
                        context.tr("tap to skip"),
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          letterSpacing: 1.2,
                          decoration: TextDecoration.none,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ResonancePainter extends CustomPainter {
  final double progress;
  final Color color;
  final bool reduceMotion;
  const _ResonancePainter(this.progress, this.color, this.reduceMotion);

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final reveal = reduceMotion ? 1.0 : Curves.easeOutQuart.transform((progress / 0.58).clamp(0.0, 1.0));
    final halfWidth = size.width * 0.48 * reveal;
    final waveform = Path()..moveTo(center.dx - halfWidth, center.dy);
    const samples = 150;
    for (var index = 0; index <= samples; index++) {
      final normalized = index / samples * 2 - 1;
      final x = center.dx + normalized * halfWidth;
      final envelope = math.pow(1 - normalized.abs(), 2.2).toDouble();
      final fracture = math.sin(normalized * 33 + progress * math.pi * 5) * 11 + math.sin(normalized * 71) * 4;
      final y = center.dy + fracture * envelope * reveal;
      waveform.lineTo(x, y);
    }
    canvas.drawPath(
      waveform,
      Paint()
        ..color = color.withValues(alpha: 0.16)
        ..strokeWidth = 8
        ..style = PaintingStyle.stroke
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
    );
    canvas.drawPath(
      waveform,
      Paint()
        ..color = Color.lerp(color, Colors.white, 0.34)!.withValues(alpha: 0.82)
        ..strokeWidth = 1.25
        ..style = PaintingStyle.stroke,
    );

    final flash = 1 - ((progress - 0.12) / 0.26).clamp(0.0, 1.0);
    canvas.drawLine(
      Offset(center.dx, center.dy - 82 * flash),
      Offset(center.dx, center.dy + 82 * flash),
      Paint()
        ..color = Colors.white.withValues(alpha: flash * 0.58)
        ..strokeWidth = 1.2
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );

    for (var index = 0; index < 18; index++) {
      final side = index.isEven ? -1.0 : 1.0;
      final seed = (index * 37 % 101) / 101;
      final travel = reveal * (0.3 + seed * 0.7);
      final x = center.dx + side * size.width * (0.06 + seed * 0.43) * travel;
      final y = center.dy + math.sin(index * 2.31) * (18 + seed * 42) * travel;
      canvas.drawCircle(
        Offset(x, y),
        0.6 + seed * 1.2,
        Paint()..color = color.withValues(alpha: (1 - travel * 0.55) * 0.45),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ResonancePainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}

// ── Theme builders ─────────────────────────────────────────────────────────────

// ignore: unused_element
ThemeData _buildDarkTheme() {
  const primary = Color(0xFF7C3AED);
  const primaryGlow = Color(0xFFA855F7);
  const bgBase = Color(0xFF0D0D14);
  const bgSurface = Color(0xFF1A1A2A);
  const bgElevated = Color(0xFF242436);
  const textPrimary = Color(0xFFE2E8F0);
  const textMuted = Color(0xFF64748B);
  const border = Color(0xFF2D2D42);

  return ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: bgBase,
    cardColor: bgSurface,
    colorScheme: const ColorScheme.dark(
      primary: primary,
      secondary: primaryGlow,
      surface: bgSurface,
      onSurface: textPrimary,
      onSurfaceVariant: textMuted,
      outline: border,
      surfaceContainerHigh: bgElevated,
      surfaceContainerHighest: Color(0xFF2D2D42),
    ),
    appBarTheme: const AppBarTheme(backgroundColor: bgBase, elevation: 0, surfaceTintColor: Colors.transparent),
    cardTheme: CardThemeData(
      color: bgSurface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: border, width: 1),
      ),
    ),
    listTileTheme: const ListTileThemeData(textColor: textPrimary, iconColor: textMuted),
    iconTheme: const IconThemeData(color: textMuted),
    dialogTheme: DialogThemeData(
      backgroundColor: bgSurface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: border, width: 1),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: bgElevated,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: primary, width: 1.5),
      ),
      labelStyle: const TextStyle(color: textMuted),
      hintStyle: const TextStyle(color: Color(0xFF475569)),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: primary,
        foregroundColor: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: primaryGlow)),
    sliderTheme: SliderThemeData(
      activeTrackColor: primary,
      inactiveTrackColor: const Color(0xFF2D2D42),
      thumbColor: primary,
      overlayColor: primary.withValues(alpha: 0.15),
      trackHeight: 3,
    ),
    dividerColor: border,
    dividerTheme: const DividerThemeData(color: border, thickness: 1),
    textTheme: const TextTheme(
      titleLarge: TextStyle(color: textPrimary, fontWeight: FontWeight.w700, fontSize: 18),
      titleMedium: TextStyle(color: textPrimary, fontWeight: FontWeight.w600, fontSize: 15),
      bodyMedium: TextStyle(color: textPrimary, fontSize: 14),
      bodySmall: TextStyle(color: textMuted, fontSize: 12),
      labelSmall: TextStyle(color: textMuted, fontSize: 11, letterSpacing: 0.5),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: bgElevated,
      contentTextStyle: const TextStyle(color: textPrimary),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      behavior: SnackBarBehavior.floating,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? Colors.white : textMuted,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? primary : const Color(0xFF2D2D42),
      ),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? primary : textMuted,
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? primary.withValues(alpha: 0.2) : Colors.transparent,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? primaryGlow : textMuted,
        ),
        side: WidgetStateProperty.all(const BorderSide(color: border)),
      ),
    ),
  );
}

// ignore: unused_element
ThemeData _buildLightTheme() {
  const primary = Color(0xFF6D28D9);
  const primaryGlow = Color(0xFF7C3AED);
  const bgBase = Color(0xFFF0EFF5);
  const bgSurface = Color(0xFFFFFFFF);
  const bgElevated = Color(0xFFF7F6FC);
  const textPrimary = Color(0xFF0F172A);
  const textMuted = Color(0xFF64748B);
  const border = Color(0xFFDDD9F3);

  return ThemeData(
    brightness: Brightness.light,
    scaffoldBackgroundColor: bgBase,
    cardColor: bgSurface,
    colorScheme: const ColorScheme.light(
      primary: primary,
      secondary: primaryGlow,
      surface: bgSurface,
      onSurface: textPrimary,
      onSurfaceVariant: textMuted,
      outline: border,
      surfaceContainerHigh: bgElevated,
      surfaceContainerHighest: Color(0xFFEEECF8),
    ),
    appBarTheme: const AppBarTheme(backgroundColor: bgBase, elevation: 0, surfaceTintColor: Colors.transparent),
    cardTheme: CardThemeData(
      color: bgSurface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: border, width: 1),
      ),
    ),
    listTileTheme: const ListTileThemeData(textColor: textPrimary, iconColor: textMuted),
    iconTheme: const IconThemeData(color: textMuted),
    dialogTheme: DialogThemeData(
      backgroundColor: bgSurface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: border, width: 1),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: bgElevated,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: primary, width: 1.5),
      ),
      labelStyle: const TextStyle(color: textMuted),
      hintStyle: const TextStyle(color: Color(0xFF94A3B8)),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: primary,
        foregroundColor: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: primaryGlow)),
    sliderTheme: SliderThemeData(
      activeTrackColor: primary,
      inactiveTrackColor: border,
      thumbColor: primary,
      overlayColor: primary.withValues(alpha: 0.12),
      trackHeight: 3,
    ),
    dividerColor: border,
    dividerTheme: const DividerThemeData(color: border, thickness: 1),
    textTheme: const TextTheme(
      titleLarge: TextStyle(color: textPrimary, fontWeight: FontWeight.w700, fontSize: 18),
      titleMedium: TextStyle(color: textPrimary, fontWeight: FontWeight.w600, fontSize: 15),
      bodyMedium: TextStyle(color: textPrimary, fontSize: 14),
      bodySmall: TextStyle(color: textMuted, fontSize: 12),
      labelSmall: TextStyle(color: textMuted, fontSize: 11, letterSpacing: 0.5),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: bgElevated,
      contentTextStyle: const TextStyle(color: textPrimary),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      behavior: SnackBarBehavior.floating,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? Colors.white : textMuted,
      ),
      trackColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? primary : border),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? primary : textMuted,
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? primary.withValues(alpha: 0.1) : Colors.transparent,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? primary : textMuted,
        ),
        side: WidgetStateProperty.all(const BorderSide(color: border)),
      ),
    ),
  );
}
