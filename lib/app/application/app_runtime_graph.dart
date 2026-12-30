import '../../features/work_collection/domain/collection_store.dart';
import '../../infrastructure/sqlite/sqlite_collection_store.dart';
import '../../infrastructure/sqlite/sqlite_online_subtitle_store.dart';
import 'asmr_download_subtitles.dart';
import '../../features/player/domain/online_subtitle_store.dart';
import '../../features/library/application/work_text_service.dart';
import '../../features/library/application/lan_media_server_service.dart';
import '../../features/library/application/remote_library_controller.dart';
import '../../features/data_support/application/cross_platform_sync_service.dart';
import '../../infrastructure/sqlite/sqlite_cross_platform_sync_repository.dart';
import '../../core/logging/app_log_service.dart';
import '../../core/media/audio_detail.dart';
import '../../core/media/music_track.dart';
import '../localization/app_language_provider.dart';
import 'app_startup.dart';
import 'windows_runtime_binding.dart';
import '../../features/player/application/listening_activity_service.dart';
import '../../features/player/data/sqlite_listening_activity_details_repository.dart';
import '../../features/player/domain/listening_activity.dart';
import '../../infrastructure/sqlite/sqlite_listening_activity_repository.dart';
import '../../features/asmr/application/asmr_library_controller.dart';
import '../../features/asmr/application/asmr_api_service.dart';
import '../../features/asmr/application/japanese_asmr_api_service.dart';
import '../../features/asmr/application/asmr_metadata_service.dart';
import '../../features/asmr/application/asmr_auth_service.dart';
import '../../features/asmr/application/asmr_remote_catalog_service.dart';
import '../../features/asmr/application/asmr_account_sync_service.dart';
import '../../features/asmr/application/asmr_playback_coordinator.dart';
import '../../features/asmr/application/asmr_preferences.dart';
import '../../features/asmr/domain/asmr_models.dart';
import '../../infrastructure/sqlite/sqlite_asmr_repository.dart';
import '../../infrastructure/sqlite/sqlite_library_repository.dart';
import '../../infrastructure/sqlite/sqlite_playback_repository.dart';
import '../../features/player/application/audio_state_services.dart';
import '../../features/library/application/library_service.dart';
import '../../features/player/application/native_playback_repository.dart';
import '../../features/player/application/playback_notification_service.dart';
import '../../features/player/application/work_audio_effects_memory.dart';
import '../../features/player/domain/audio_effects.dart';
import '../../features/settings/application/app_update_service.dart';
import '../../core/persistence/app_database.dart';
import '../../core/persistence/json_document_store.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';

export '../../features/player/application/notification_facade.dart'
    show NotificationFacadeSubtitles, NotificationFacadeSync;
export '../../features/player/application/playback_command_coordinator.dart'
    show
        PlaybackCommandPreparation,
        PlaybackCommandQueueSync,
        PlaybackCommandRestore,
        PlaybackCommandTransport;
export '../../features/player/application/playback_facade.dart'
    show
        PlaybackEffectsCoordinator,
        PlaybackNativeStateCoordinator,
        PlaybackQueuePathCoordinator,
        PlaybackSessionPersistenceCoordinator;
export '../../features/player/application/timer_facade.dart'
    show TimerPersistenceExtension;

import '../../core/ui/app_interaction_feedback_settings.dart';
import '../../core/platform/file_cache_platform_gateway.dart';
import '../../features/asmr/application/asmr_download_manager.dart';
import '../../features/asmr/application/asmr_playback_cache_service.dart';
import '../../features/library/application/library_facade.dart';
import '../../features/library/application/library_scan_coordinator.dart';
import '../../features/library/application/library_scan_models.dart';
import '../../features/player/application/notification_facade.dart';
import '../../features/player/application/playback_facade.dart';
import '../../features/player/domain/playback_track_cache.dart';
import '../../features/player/application/playback_subtitle_service.dart';
import '../../features/player/application/subtitle_ai_engine.dart';
import '../../features/player/application/subtitle_model_store.dart';
import '../../features/player/application/timer_facade.dart';
import '../../features/settings/application/settings_repository.dart';
import 'app_lifecycle_binding.dart';
import 'app_persistence_coordinator.dart';
import 'app_runtime_lifecycle.dart';
import 'audio_path_coordinator.dart';
import 'audio_ui_warmup_coordinator.dart';
import '../../features/player/application/playback_command_coordinator.dart';
import 'playback_keep_alive_coordinator.dart';
import 'persisted_uri_permission_coordinator.dart';
import 'runtime_binding.dart';
import 'browse_page_state_store.dart';
import 'asmr_download_runtime_binding.dart';
import 'work_review_sync_runtime_binding.dart';
import 'work_smart_status_coordinator.dart';
import '../../core/network/app_network.dart';

typedef ProductionAppRuntime = ({
  CollectionStore collectionStore,
  AppRuntimeGraph runtimeGraph,
  AppLanguageProvider appLanguageProvider,
  AppUpdateService appUpdateService,
  AsmrDownloadManager asmrDownloadManager,
  AsmrLibraryController asmrLibraryController,
  AsmrPlaybackCoordinator asmrPlaybackCoordinator,
  WorkSmartStatusCoordinator workSmartStatusCoordinator,
  CrossPlatformSyncService crossPlatformSyncService,
  LanMediaServerService lanMediaServerService,
  RemoteLibraryController remoteLibraryController,
  Future<void> Function() initializeRuntimeData,
});

typedef AppRuntimeGraph = ({
  ListeningActivityService? listeningActivity,
  WorkTextService workTexts,
  BrowsePageStateStore browsePageStates,
  AudioPathCoordinator audioPaths,
  LibraryScanCoordinator libraryScans,
  AppRuntimeLifecycle runtime,
  AudioUiWarmupCoordinator warmup,
  AppPersistenceCoordinator persistence,
  LibraryFacade library,
  NotificationFacade notifications,
  PlaybackFacade playback,
  PlaybackCommandCoordinator playbackCommands,
  PlaybackKeepAliveCoordinator keepAlive,
  PlaybackSubtitleService subtitles,
  SettingsRepository settings,
  TimerFacade timer,
});

/// Creates feature owners and aggregates their disposable runtime bindings.
AppRuntimeGraph createAppRuntimeGraph({
  required LibraryFacade library,
  required PlaybackFacade playback,
  required TimerFacade timer,
  required NotificationFacade notifications,
  required SettingsRepository settings,
  AppLanguageProvider? appLanguageProvider,
  AsmrDownloadManager? asmrDownloads,
  AsmrPlaybackSource? asmrPlaybackSource,
  MusicTrack? Function(String)? remoteTrackResolver,
  RemotePlaybackProgressWriter? saveRemoteTrackProgress,
  RemotePlaybackProgressBatchWriter? saveRemoteTrackProgressBatch,
  LibraryScanCoordinator? libraryScans,
  LibraryScanLabels Function()? libraryScanLabels,
  PlaybackTrackCache? asmrPlaybackCacheService,
  OnlineSubtitleStore? onlineSubtitles,
  FileCachePlatformGateway? fileCacheGateway,
  bool persistenceEnabled = true,
  ListeningActivityService? listeningActivity,
  RuntimeBinding? asmrNetworkBinding,
  RuntimeBinding? workReviewSyncBinding,
  RuntimeBinding? workSmartStatusBinding,
  Future<void> Function()? initializeSecondaryData,
  Future<void> Function()? initializeListeningHistory,
  Future<void> Function()? onBackgroundSync,
  Future<void> Function(bool fastShutdown)? stopLanServer,
  void Function()? disposeSecondaryData,
  Future<void> Function()? closeDatabase,
}) {
  if (asmrDownloads != null && libraryScanLabels == null) {
    throw ArgumentError('ASMR downloads require libraryScanLabels.');
  }
  final browsePageStates = BrowsePageStateStore();
  final workTexts = WorkTextService(
    discoverImages: (folder) =>
        library.discoverCoverImageReferencesInFolder(folder, refresh: true),
  );
  final audioPaths = AudioPathCoordinator(
    library: library,
    playback: playback,
    asmrPlaybackSource: asmrPlaybackSource,
    remoteTrackResolver: remoteTrackResolver,
    retargetPinnedPaths: settings.retargetPinnedLibraryPaths,
  );
  final resolvedLibraryScans = libraryScans ?? LibraryScanCoordinator();
  final audioCache = asmrPlaybackCacheService ?? AsmrPlaybackCacheService();
  final subtitles = PlaybackSubtitleService(
    audioCache: audioCache,
    downloadedAudio: asmrDownloads?.completedAudioPath,
    downloadChanges: asmrDownloads == null
        ? null
        : (work) => asmrDownloads
              .taskStream(work)
              .map((task) => task?.completedFilePaths.length)
              .distinct()
              .skip(1),
    onlineStore: onlineSubtitles,
    trackResolver: audioPaths.trackByPath,
    onTrackLoaded: notifications.handleSubtitleTrackLoaded,
    aiEngine: SubtitleAiEngine(
      activeAsrModel: () =>
          SubtitleModelStore.resolveAsrModel(settings.selectedAsrModelId),
    ),
  );
  final translations = subtitles.translationService;
  void syncPromptLanguage() {
    final language = appLanguageProvider?.language;
    if (language != null) translations.setPromptLanguage(language);
  }

  syncPromptLanguage();
  appLanguageProvider?.addListener(syncPromptLanguage);
  settings.onTranslationSettingsChanged ??= translations.configure;
  translations.configure(settings.translationSettings);
  final warmup = AudioUiWarmupCoordinator(
    library: library,
    playback: playback,
    notifications: notifications,
    subtitles: subtitles,
  );
  final keepAlive = PlaybackKeepAliveCoordinator(
    playback: playback,
    settings: settings,
    enterBackgroundWarmup: warmup.enterBackground,
    resumeForegroundWarmup: warmup.resumeForeground,
  );

  void syncLibraryState() {
    library.syncPresentationState();
    unawaited(library.ensureCardSnapshot());
  }

  void syncPlaybackState() {
    playback.syncPresentationState(
      focusedSessionId: notifications.focusedSessionId,
      coverGeneration: library.coverArtworkCacheService.generation,
      refreshSessions: false,
    );
    notifications.syncPresentationState(
      activeQueueLength: playback.activeSessions.length,
    );
  }

  void syncTimerState() => timer.syncPresentationState();

  void syncSettingsState() {
    settings.syncSlice(isInitialized: settings.slice.state.isInitialized);
    AppInteractionFeedbackSettings.hapticFeedbackEnabled =
        settings.hapticFeedbackEnabled;
  }

  void syncAllState() {
    syncLibraryState();
    syncPlaybackState();
    syncTimerState();
    syncSettingsState();
  }

  final playbackCommands = PlaybackCommandCoordinator(
    library: library,
    playback: playback,
    timer: timer,
    notifications: notifications,
    asmrPlaybackCacheEnabled: () => settings.asmrPlaybackCacheEnabled,
    audioPaths: audioPaths,
    subtitles: subtitles,
    activateAudioSession: keepAlive.activateAudioSession,
    asmrPlaybackCacheService: audioCache,
    notifyPlaybackChanged: syncPlaybackState,
    syncNotificationState: notifications.syncRuntimePlaybackState,
    onAudiblePlaybackChanged: listeningActivity?.schedulePlaybackRefresh,
  );

  RuntimeBinding attachLibraryBinding() {
    library.attachTrackRemovalHandler((removedPaths) {
      unawaited(playback.removeSessionsForTrackPaths(removedPaths));
    });
    library.attachCoverChangeHandler(() {
      notifications.syncPlaybackState();
      playbackCommands.syncNativePlaybackArtwork();
      syncLibraryState();
    });
    library.configureCoverArtworkRuntime(
      isActiveCoverKey: notifications.isActiveCoverKey,
      onActiveCoverChanged: () {
        notifications.syncPlaybackState();
        playbackCommands.syncNativePlaybackArtwork();
      },
      preferEmbeddedCover: () => settings.preferEmbeddedCover,
    );
    return CallbackRuntimeBinding(library.detachRuntimeHandlers);
  }

  RuntimeBinding attachPlaybackBinding() {
    playback.attachPersistenceRuntime(
      trackByPath: library.trackByPath,
      recordPlaybackProgress: () => settings.recordPlaybackProgress,
      restoreRuntime: playbackCommands.restorePersistedRuntime,
      updatePlaybackHistory: library.updatePlaybackHistory,
      saveRemoteTrackProgress: saveRemoteTrackProgress,
      saveRemoteTrackProgressBatch: saveRemoteTrackProgressBatch,
      onFocusChanged: notifications.setFocusedSession,
      synchronizePausedRecovery: defaultTargetPlatform == TargetPlatform.android
          ? playbackCommands.synchronizePausedRecovery
          : null,
    );
    playback.attachSessionRuntime(
      onSessionRegistered: (session) {
        notifications.registerSessionFocus(session.id);
        keepAlive.sync();
        notifications.syncRuntimePlaybackState();
        syncPlaybackState();
      },
      onSessionsRemoved: (sessions) {
        for (final session in sessions) {
          playbackCommands.releaseSessionResources(session.id);
          notifications.clearSessionSubtitle(session.id);
          notifications.clearFocusIfMatches(session.id);
        }
      },
      onSessionsReordered: () {
        notifications.syncRuntimePlaybackState();
        syncPlaybackState();
        playback.scheduleSessionOrderPersistence();
      },
      onSessionStateChanged: () {
        playbackCommands.synchronizePlaybackCacheRequests();
        syncPlaybackState();
      },
      onRuntimeStateChanged: () {
        keepAlive.sync();
        notifications.syncRuntimePlaybackState();
      },
      onSessionPositionChanged: (session, position) {
        playbackCommands.handleSessionPositionChanged(session, position);
        if (!notifications.isFocusedSessionId(session.id)) return;
        final changed = notifications.refreshSessionSubtitle(
          session,
          position: position,
          syncNotification: false,
        );
        if (changed) {
          notifications.scheduleFocusedRefresh(session.id, immediate: true);
        }
      },
      onSessionCompleted: playbackCommands.handleSessionCompleted,
      onSessionDurationChanged: notifications.scheduleFocusedRefresh,
      onSessionSettingsChanged: () {
        syncPlaybackState();
        notifications.syncRuntimePlaybackState();
      },
    );
    playback.attachPlaybackQueueSynchronizer(
      playbackCommands.syncPlaybackQueueSession,
    );
    playback.attachCommandPort(playbackCommands);
    playback.attachLoopModeSynchronizer(playbackCommands.synchronizeLoopMode);
    final cacheSettingSubscription = settings.slice.stream
        .map((state) => state.asmrPlaybackCacheEnabled)
        .distinct()
        .listen((_) => playbackCommands.synchronizePlaybackCacheRequests());
    return CallbackRuntimeBinding(() async {
      await cacheSettingSubscription.cancel();
      playback.detachRuntime();
    });
  }

  RuntimeBinding attachTimerBinding() {
    timer.attachRuntime(
      hasPlayingSession: () => keepAlive.hasPlayingSession,
      sessions: () => playback.sessions.values,
      pauseSession: playbackCommands.pauseSession,
      activateAudioSession: keepAlive.activateAudioSession,
      hasCompletedAutoResume: playback.nativeRepository.hasCompletedAutoResume,
      resumeSession: (session) => playbackCommands.startSession(
        session,
        shouldStartTriggerCountdown: false,
        initialFadeMultiplier: 0,
      ),
      onStateChanged: () {
        keepAlive.sync();
        syncTimerState();
      },
      onRuntimeRestored: () {
        notifications.syncPlaybackState();
        keepAlive.sync();
        syncTimerState();
      },
      applyFadeMultiplier: playback.applyFadeMultiplierToPlayingSessions,
      applySessionFadeMultiplier: (sessionId, multiplier) {
        unawaited(
          playback.nativeRepository.setFadeMultiplier(sessionId, multiplier),
        );
      },
      onBackgroundProgressRequirementChanged: (active) {
        playback.nativeRepository.setBackgroundProgressRequiredFor(
          'timer_track_end',
          active,
        );
      },
      flushSessionPersistence: (sessionId) =>
          playback.flushSessionStatePersistence(sessionId: sessionId),
      setNativeTrackStop: (sessionId, enabled) async {
        final result = await playback.nativeRepository.setStopAfterCurrentTrack(
          sessionId,
          enabled,
        );
        final snapshot = result.valueOrNull;
        if (snapshot != null) playbackCommands.handleNativeSnapshot(snapshot);
        return result.isOk;
      },
    );
    return CallbackRuntimeBinding(timer.detachRuntime);
  }

  RuntimeBinding attachNotificationBinding() {
    notifications.attachActions(
      playback: playback,
      resolveSession: notifications.resolveNotificationSession,
      resolveActionSession: () => notifications.notificationActionSession,
      resumeSession: (session) => playback.resumeSession(session.id),
      setFocusSessionId: notifications.setFocusedSession,
      notify: syncPlaybackState,
      syncKeepAlive: keepAlive.sync,
      notifyNotificationChanged: syncPlaybackState,
    );
    notifications.attachSynchronization(
      playbackCommands: playbackCommands,
      subtitles: subtitles,
      trackByPath: (path) =>
          audioPaths.trackByPath(path, includeLibraryFallback: false),
      coverArtworkCacheService: library.coverArtworkCacheService,
      privatePlayback: () => settings.slice.state.privatePlayback,
      notificationsEnabled: () =>
          defaultTargetPlatform == TargetPlatform.windows,
    );
    var privatePlayback = settings.slice.state.privatePlayback;
    final privacySubscription = settings.slice.stream.listen((state) {
      if (privatePlayback == state.privatePlayback) return;
      privatePlayback = state.privatePlayback;
      notifications.refreshPlaybackPrivacy();
    });
    return CallbackRuntimeBinding(() async {
      await privacySubscription.cancel();
      notifications.detachRuntime();
    });
  }

  library.configurePersistence(enabled: persistenceEnabled);
  playback.configurePersistence(enabled: persistenceEnabled);
  final bindings = <RuntimeBinding>[
    ?asmrNetworkBinding,
    ?workReviewSyncBinding,
    ?workSmartStatusBinding,
    attachLibraryBinding(),
    attachPlaybackBinding(),
    attachTimerBinding(),
    attachNotificationBinding(),
  ];
  if (asmrDownloads != null) {
    bindings.add(
      AsmrDownloadRuntimeBinding.attach(
        downloads: asmrDownloads,
        settings: settings,
        library: library,
        scanLabels: libraryScanLabels!,
        scanCoordinator: resolvedLibraryScans,
      ),
    );
  }
  if (!kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      asmrDownloads != null) {
    bindings.add(
      PersistedUriPermissionCoordinator.attach(
        library: library,
        playback: playback,
        downloads: asmrDownloads,
        settings: settings,
        gateway: fileCacheGateway,
      ),
    );
  }
  final persistence = AppPersistenceCoordinator(
    library: library,
    playback: playback,
    settings: settings,
    timer: timer,
    notifications: notifications,
    keepAlive: keepAlive,
    uiWarmup: warmup,
    subtitles: subtitles,
  );
  final runtime = AppLifecycleBinding.attach(
    persistence: persistence,
    library: library,
    playback: playback,
    timer: timer,
    notifications: notifications,
    settings: settings,
    warmup: warmup,
    keepAlive: keepAlive,
    playbackCommands: playbackCommands,
    asmrDownloads: asmrDownloads,
    disposeWorkTexts: workTexts.dispose,
    disposeLibraryScans: resolvedLibraryScans.dispose,
    closeDatabase: () async {
      try {
        await subtitles.shutdown();
      } finally {
        await closeDatabase?.call();
      }
    },
    bindings: bindings,
    listeningActivity: listeningActivity,
    initializeSecondaryData: initializeSecondaryData,
    initializeListeningHistory: initializeListeningHistory,
    onBackgroundSync: onBackgroundSync,
    stopLanServer: stopLanServer,
    disposeSecondaryData: () {
      appLanguageProvider?.removeListener(syncPromptLanguage);
      disposeSecondaryData?.call();
    },
  );
  playback.configureUserLaunchInitialization(
    persistenceEnabled
        ? () async {
            await runtime.start();
            if (!persistence.hasLoadedState) {
              throw StateError(
                'Playback runtime initialization was invalidated',
              );
            }
          }
        : null,
  );
  syncAllState();
  return (
    listeningActivity: listeningActivity,
    browsePageStates: browsePageStates,
    workTexts: workTexts,
    audioPaths: audioPaths,
    libraryScans: resolvedLibraryScans,
    runtime: runtime,
    warmup: warmup,
    persistence: persistence,
    library: library,
    notifications: notifications,
    playback: playback,
    playbackCommands: playbackCommands,
    keepAlive: keepAlive,
    subtitles: subtitles,
    settings: settings,
    timer: timer,
  );
}

ProductionAppRuntime createProductionAppRuntime({
  WindowsRuntimeBinding? windowsRuntime,
}) {
  final notificationService = PlaybackNotificationService();
  final database = AppDatabase.instance;
  final libraryRepository = SqliteLibraryRepository(database: database);
  final playbackRepository = SqlitePlaybackRepository(database: database);
  final asmrRepository = SqliteAsmrRepository(database: database);
  final nativePlaybackRepository = NativePlaybackRepository();
  final libraryService = LibraryService();
  final playbackService = PlaybackSessionService();
  final timerService = TimerService();
  final notificationCoordinatorService = NotificationCoordinatorService();
  final settingsRepository = SettingsRepository(
    onWindowsLaunchAtStartupChanged: windowsRuntime?.setLaunchAtStartup,
    onNetworkRouteChanged: AppNetwork.instance.configure,
  );
  final jsonDocumentStore = DefaultJsonDocumentStore();
  final appLanguageProvider = AppLanguageProvider();
  final appUpdateService = AppUpdateService();
  final asmrApiService = AsmrApiService();
  final japaneseAsmrApiService = JapaneseAsmrApiService();
  final asmrMetadataService = AsmrMetadataService(apiService: asmrApiService);
  final libraryFacade = LibraryFacade.create(
    databaseRepository: libraryRepository,
    workIndexStore: libraryRepository,
    jsonDocumentStore: jsonDocumentStore,
    service: libraryService,
    asmrMetadataService: asmrMetadataService,
    japaneseMetadataService: AsmrMetadataService.japanese(
      apiService: japaneseAsmrApiService,
    ),
  );
  final restoredPlayback = libraryRepository.restoredPlayback
      .asyncMap(libraryFacade.reloadSyncedTracks)
      .listen(
        null,
        onError: (Object error, StackTrace stack) {
          AppLogService.warning(
            'restored_playback_refresh_failed',
            error: error,
            stackTrace: stack,
          );
        },
      );
  final onlineSubtitles = SqliteOnlineSubtitleStore(database);
  final asmrDownloadManager = AsmrDownloadManager(
    speedLimitMB: () => settingsRepository.asmrDownloadSpeedLimitMB,
    subtitles: (task) => downloadSubtitlesForTask(task, onlineSubtitles),
    jsonDocumentStore: jsonDocumentStore,
    metadataLookup: (rjCode) => libraryFacade.fetchPreferredMetadata(
      rjCode,
      language: settingsRepository.dlsiteMetadataLanguage.resolve(
        appLanguageProvider.language,
      ),
    ),
  );
  final playbackFacade = PlaybackFacade.create(
    databaseRepository: playbackRepository,
    nativeRepository: nativePlaybackRepository,
    service: playbackService,
  );
  final timerFacade = TimerFacade.create(service: timerService);
  timerFacade.setFadeOutDurationSeconds(
    settingsRepository.timerFadeOutDurationSeconds,
  );
  final timerFadeSettingsSub = settingsRepository.slice.stream.listen((
    settings,
  ) {
    timerFacade.setFadeOutDurationSeconds(settings.timerFadeOutDurationSeconds);
  });
  final appliedWorkEffectKeyBySession = <String, String>{};
  final baselineWorkEffectsBySession =
      <String, ({AudioEffectsState effects, bool swap, double speed})>{};
  final workEffectsMemorySub = playbackFacade.states.listen((_) {
    if (!settingsRepository.rememberWorkEffectsEnabled) {
      appliedWorkEffectKeyBySession.clear();
      baselineWorkEffectsBySession.clear();
      return;
    }
    final activeIds = playbackFacade.sessions.keys.toSet();
    appliedWorkEffectKeyBySession.removeWhere((id, _) => !activeIds.contains(id));
    baselineWorkEffectsBySession.removeWhere((id, _) => !activeIds.contains(id));
    for (final session in playbackFacade.sessions.values) {
      final path = session.currentTrackPath;
      if (path.isEmpty) continue;
      final track = libraryFacade.trackByPath(path);
      final workKey = WorkAudioEffectsMemory.workKeyForTrack(track, path);
      if (workKey == null ||
          appliedWorkEffectKeyBySession[session.id] == workKey) {
        continue;
      }
      appliedWorkEffectKeyBySession[session.id] = workKey;
      unawaited(() async {
        final preset = await WorkAudioEffectsMemory.instance.read(workKey);
        final live = playbackFacade.sessionById(session.id);
        if (live == null || appliedWorkEffectKeyBySession[session.id] != workKey) {
          return;
        }
        if (preset == null) {
          final baseline = baselineWorkEffectsBySession.remove(session.id);
          if (baseline != null) {
            await playbackFacade.applySessionAudioEffects(
              session.id,
              audioEffects: baseline.effects,
              channelSwapEnabled: baseline.swap,
            );
            if (appliedWorkEffectKeyBySession[session.id] != workKey) return;
            if ((baseline.speed - live.speed).abs() >= 0.005) {
              await playbackFacade.setSessionSpeed(session.id, baseline.speed);
            }
          }
          return;
        }
        baselineWorkEffectsBySession.putIfAbsent(
          session.id,
          () => (
            effects: live.audioEffects,
            swap: live.channelSwapEnabled,
            speed: live.speed,
          ),
        );
        await playbackFacade.applySessionAudioEffects(
          session.id,
          audioEffects: preset.audioEffects,
          channelSwapEnabled: preset.channelSwapEnabled,
        );
        final liveAfter = playbackFacade.sessionById(session.id);
        if (liveAfter == null ||
            appliedWorkEffectKeyBySession[session.id] != workKey) {
          return;
        }
        if ((preset.speed - liveAfter.speed).abs() >= 0.005) {
          await playbackFacade.setSessionSpeed(session.id, preset.speed);
        }
      }());
    }
  });
  final notificationFacade = NotificationFacade.create(
    service: notificationService,
    stateService: notificationCoordinatorService,
  );
  final asmrPreferences = AsmrPreferencesStore(repository: asmrRepository);
  final asmrRemoteCatalog = AsmrRemoteCatalogService(
    apiService: asmrApiService,
    japaneseApiService: japaneseAsmrApiService,
    persistenceRepository: asmrRepository,
  );
  final asmrLibraryController = AsmrLibraryController(
    preferencesStore: asmrPreferences,
    remoteCatalogService: asmrRemoteCatalog,
    accountSyncService: AsmrAccountSyncService(
      authService: AsmrAuthService(apiService: asmrApiService),
      apiService: asmrApiService,
      preferencesStore: asmrPreferences,
    ),
  );
  final asmrPlaybackCoordinator = AsmrPlaybackCoordinator(
    source: asmrLibraryController,
    launcher: playbackFacade,
  );
  late final AppRuntimeGraph runtimeGraph;
  late final ListeningActivityService listeningActivity;
  final crossPlatformSyncService = CrossPlatformSyncService(
    repository: SqliteCrossPlatformSyncRepository(database: database),
    readCustomEqPresets: () => settingsRepository.customEqPresets
        .map((preset) => preset.toJson())
        .toList(growable: false),
    mergeCustomEqPresets: settingsRepository.mergeCustomEqPresets,
    onSubtitleOffsetsMerged: () => runtimeGraph.subtitles.reloadPersistedOffsets(),
    beforeExport: () async {
      await listeningActivity.refresh();
      await libraryFacade.flushPendingPersistence();
      await playbackFacade.flushSessionStatePersistence();
    },
    onSyncApplied:
        (
          updatedTrackPaths,
          interestsChanged, {
          updatedDetailTargets = const <(String, String)>{},
        }) async {
          if (updatedTrackPaths.isNotEmpty) {
            await libraryFacade.reloadSyncedTracks(updatedTrackPaths);
          }
          if (updatedDetailTargets.isNotEmpty) {
            final targets = <AudioDetailTarget>[
              for (final (typeRaw, targetPath) in updatedDetailTargets)
                if (AudioDetailTargetType.fromDbValue(typeRaw) case final type?)
                  AudioDetailTarget(targetType: type, targetPath: targetPath),
            ];
            if (targets.isNotEmpty) {
              await libraryFacade.refreshSyncedAudioDetails(targets);
            }
          }
          await listeningActivity.refresh();
          if (interestsChanged) {
            await asmrLibraryController.reloadInterestPreferences();
          }
        },
  );
  final collectionStore = SqliteCollectionStore(database);
  final lanMediaServerService = LanMediaServerService(
    collectionStore: collectionStore,
    library: libraryFacade,
    syncService: crossPlatformSyncService,
    readPinnedPaths: () =>
        settingsRepository.slice.state.pinnedLibraryPaths.toSet(),
    togglePinnedPaths: settingsRepository.toggleLibraryPathsPinned,
    onPathRenamed: (from, to) =>
        runtimeGraph.audioPaths.retargetRenamedPath(from, to),
  );
  final remoteLibraryController = RemoteLibraryController(
    syncService: crossPlatformSyncService,
    playbackLauncher: playbackFacade,
    lanServer: lanMediaServerService,
  );
  listeningActivity = ListeningActivityService(
    repository: SqliteListeningActivityRepository(database: database),
    detailsRepository: SqliteListeningActivityDetailsRepository(database),
    readUsage: nativePlaybackRepository.readUsage,
    acknowledgeUsage: nativePlaybackRepository.acknowledgeUsage,
    resolveTrack: (path) async =>
        await libraryFacade.databaseRepository.loadTrackDetail(path) ??
        runtimeGraph.audioPaths.trackByPath(path),
    resolveLocalAudioDetail: (track) async {
      final target = libraryFacade.audioDetailTargetForTrack(track);
      final cached =
          libraryFacade.resolvedAudioDetail(target) ??
          libraryFacade.categorySnapshot?.detailFor(target);
      return cached ?? (await libraryFacade.loadAudioDetail(target)).detail;
    },
    recordInterests: ({required batchId, required contributions}) async {
      await asmrLibraryController.initialize(
        defaultLanguage: AsmrContentLanguage.fromAppLanguage(
          appLanguageProvider.language,
        ),
      );
      await asmrLibraryController.recordTagListeningBatch(
        batchId: batchId,
        contributions: contributions,
      );
    },
    recordVoiceActorInterests: ({required batchId, required contributions}) =>
        asmrLibraryController.recordVoiceActorListeningBatch(
          batchId: batchId,
          contributions: contributions,
        ),
    recordCircleInterests: ({required batchId, required contributions}) =>
        asmrLibraryController.recordCircleListeningBatch(
          batchId: batchId,
          contributions: contributions,
        ),
  );
  Future<void> initializeListeningHistory() async {
    final legacyHistory = <ListeningHistoryEntry>[
      for (final track in libraryFacade.library)
        if (track.lastPlayedAt != null)
          ListeningHistoryEntry(
            workKey: listeningWorkKey(track),
            track: track,
            lastPlayedAt: track.lastPlayedAt,
          ),
      for (final work in await asmrPreferences.loadHistoryWorks())
        ListeningHistoryEntry(
          workKey: work.rjCode.isNotEmpty
              ? 'rj:${work.rjCode.toUpperCase()}'
              : 'asmr:${work.workKey}',
          track: MusicTrack(
            path: 'asmr-work:${work.workKey}',
            displayName: work.title,
            groupKey: 'asmr:${work.workKey}',
            groupTitle: work.title,
            groupSubtitle: work.workCode,
            isSingle: false,
            remoteCoverUrl: work.preferredCoverUrl,
            tags: work.tags,
            remoteMetadataKind:
                work.preferredResource.source == AsmrCatalogSource.asmrOne
                ? MusicTrack.remoteMetadataKindAsmrOne
                : 'jp-asmr',
            remoteMetadata: work.toJson(),
          ),
        ),
    ];
    await listeningActivity.seedHistory(legacyHistory);
  }

  final workSmartStatusCoordinator = WorkSmartStatusCoordinator(
    library: libraryFacade,
    asmrLibrary: asmrLibraryController,
    listeningActivity: listeningActivity,
    playback: playbackFacade,
    timer: timerFacade,
    loadRecentlyPlayedWorkKeys: database.loadRecentlyPlayedWorkKeys,
    readPersistedState: () =>
        database.loadAppSetting(WorkSmartStatusCoordinator.persistedSettingKey),
    writePersistedState: (json) => database.saveAppSetting(
      WorkSmartStatusCoordinator.persistedSettingKey,
      json,
    ),
  );

  // Applies mirror preferences without restarting playback or in-flight downloads.
  RuntimeBinding attachAsmrNetworkBinding() {
    var domain = settingsRepository.asmrApiDomain;
    asmrApiService.setPreferredDomain(domain);
    final subscription = settingsRepository.slice.stream.listen((state) {
      if (domain != state.asmrApiDomain) {
        domain = state.asmrApiDomain;
        asmrApiService.setPreferredDomain(domain);
      }
    });
    return CallbackRuntimeBinding(subscription.cancel);
  }

  runtimeGraph = createAppRuntimeGraph(
    onlineSubtitles: onlineSubtitles,
    asmrNetworkBinding: attachAsmrNetworkBinding(),
    workReviewSyncBinding: WorkReviewSyncRuntimeBinding(
      library: libraryFacade,
      asmrLibrary: asmrLibraryController,
    ),
    workSmartStatusBinding: workSmartStatusCoordinator,
    asmrPlaybackSource: asmrLibraryController,
    remoteTrackResolver: remoteLibraryController.resolveTrackByPath,
    saveRemoteTrackProgress: crossPlatformSyncService.saveRemoteTrackProgress,
    saveRemoteTrackProgressBatch:
        crossPlatformSyncService.saveRemoteTrackProgressBatch,
    listeningActivity: listeningActivity,
    initializeSecondaryData: () async {
      await Future.wait<void>([
        asmrLibraryController.initialize(
          defaultLanguage: AsmrContentLanguage.fromAppLanguage(
            appLanguageProvider.language,
          ),
        ),
        crossPlatformSyncService.initialize(),
        remoteLibraryController.initialize(),
        lanMediaServerService.initialize(),
      ]);
      unawaited(remoteLibraryController.maybeAutoSyncInBackground());
      unawaited(workSmartStatusCoordinator.initializeAndSweepStale());
    },
    initializeListeningHistory: initializeListeningHistory,
    onBackgroundSync: remoteLibraryController.maybeAutoSyncInBackground,
    stopLanServer: (fastShutdown) =>
        lanMediaServerService.stopForShutdown(fastShutdown: fastShutdown),
    disposeSecondaryData: () {
      unawaited(timerFadeSettingsSub.cancel());
      unawaited(workEffectsMemorySub.cancel());
      unawaited(restoredPlayback.cancel());
      remoteLibraryController.dispose();
      lanMediaServerService.dispose();
      crossPlatformSyncService.dispose();
      asmrLibraryController.dispose();
      asmrApiService.close();
      japaneseAsmrApiService.close();
      appUpdateService.dispose();
      windowsRuntime?.stopDesktopSync();
      appLanguageProvider.dispose();
    },
    closeDatabase: database.close,
    library: libraryFacade,
    playback: playbackFacade,
    timer: timerFacade,
    notifications: notificationFacade,
    settings: settingsRepository,
    appLanguageProvider: appLanguageProvider,
    asmrDownloads: asmrDownloadManager,
    libraryScanLabels: () =>
        LibraryScanLabels.fromTranslator(appLanguageProvider),
  );

  windowsRuntime?.bindRuntime(
    settings: settingsRepository,
    language: appLanguageProvider,
    readPosition: (id, path) => nativePlaybackRepository
        .currentAuthoritativePosition(id, expectedPath: path),
    runtime: runtimeGraph.runtime,
    playback: playbackFacade,
    notifications: notificationFacade,
    timer: timerFacade,
    invalidateInitialization: runtimeGraph.persistence.invalidatePendingLoad,
  );

  Future<void> initializeRuntimeData() async {
    if (windowsRuntime != null) {
      await Future.wait<void>([
        remoteLibraryController.ensureCredentialsLoaded(),
        windowsRuntime.initializeRuntime(runtimeGraph.runtime.start),
      ]);
    } else {
      await Future.wait<void>([
        configurePlatformAudioSession(),
        remoteLibraryController.ensureCredentialsLoaded(),
        runtimeGraph.runtime.start(),
      ]);
    }
  }

  return (
    runtimeGraph: runtimeGraph,
    appLanguageProvider: appLanguageProvider,
    appUpdateService: appUpdateService,
    asmrDownloadManager: asmrDownloadManager,
    asmrLibraryController: asmrLibraryController,
    asmrPlaybackCoordinator: asmrPlaybackCoordinator,
    workSmartStatusCoordinator: workSmartStatusCoordinator,
    collectionStore: collectionStore,
    crossPlatformSyncService: crossPlatformSyncService,
    lanMediaServerService: lanMediaServerService,
    remoteLibraryController: remoteLibraryController,
    initializeRuntimeData: initializeRuntimeData,
  );
}
