import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/painting.dart' show PaintingBinding;

import '../../core/platform/platform_channels.dart' show WindowsWindowCommand;
import '../../features/library/application/work_text_service.dart';
import 'listening_activity_provider.dart';
import 'subtitle_settings_provider.dart';
import '../../features/asmr/presentation/asmr_providers.dart';
import '../../features/library/presentation/library_providers.dart';
import '../../features/player/presentation/playback_providers.dart';
import '../../features/settings/presentation/settings_providers.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show ChangeNotifierProvider;
import 'package:flutter_riverpod/misc.dart' show Override;
import '../../core/translation/text_translation_service.dart';

import '../application/app_persistence_coordinator.dart';
import '../application/work_smart_status_coordinator.dart';
import '../application/browse_page_state_store.dart';
import '../application/audio_path_coordinator.dart';
import '../../features/player/application/playback_queue_coordinator.dart';
import '../application/app_runtime_lifecycle.dart';
import '../application/audio_ui_warmup_coordinator.dart';
import '../../features/player/application/playback_command_coordinator.dart';
import '../application/playback_keep_alive_coordinator.dart';
import '../../features/library/application/library_facade.dart';
import '../../features/library/application/library_scan_coordinator.dart';
import '../../features/player/application/notification_facade.dart';
import '../../features/player/application/playback_facade.dart';
import '../../features/player/application/playback_subtitle_service.dart';
import '../../features/player/application/playback_time_segment_service.dart';
import '../../features/player/application/timer_facade.dart';
import '../../core/ui/cover_image_retention.dart';
import '../../core/ui/ui_operation_service.dart';
import '../../core/ui/undoable_removal_service.dart';
import '../theme/theme_provider.dart';
import '../localization/app_language_provider.dart';
import '../../features/settings/application/permission_status_service.dart';
import '../../features/settings/application/settings_command_controller.dart';
import '../../features/settings/application/settings_repository.dart';
import '../../features/data_support/application/data_support_file_service.dart';
import '../../features/data_support/application/data_backup_service.dart';
import '../../features/data_support/application/diagnostic_report_service.dart';
import '../../features/data_support/application/storage_usage_service.dart';
import '../../core/ui/interaction_deferred_stream.dart';
import '../../core/ui/visual_settings_providers.dart';
import '../../core/platform/file_cache_platform_gateway.dart';
import '../../core/platform/app_lifecycle_platform_service.dart';
import '../../core/platform/power_platform_gateway.dart';
import '../../core/platform/power_platform_service.dart';
import '../../core/platform/video_display_platform_gateway.dart';
import '../../core/platform/video_display_platform_service.dart';
import '../../core/platform/windows_desktop_service.dart';

final themeProviderInstanceProvider = ChangeNotifierProvider<ThemeProvider>(
  (ref) => ThemeProvider(),
);

final textTranslationServiceProvider = Provider<TextTranslationService>((ref) {
  final service = TextTranslationService();
  ref.onDispose(service.dispose);
  return service;
});

final browsePageStateStoreProvider = Provider<BrowsePageStateStore>((ref) {
  return BrowsePageStateStore();
});

final workSmartStatusCoordinatorProvider =
    Provider<WorkSmartStatusCoordinator?>((ref) => null);

final asmrCloudReviewAvailableProvider = Provider<bool Function()>((ref) {
  final controller = ref.watch(asmrLibraryControllerProvider);
  return () => controller?.isAsmrAccountLoggedIn ?? false;
});

final appLanguageProviderInstanceProvider = Provider<AppLanguageProvider>((
  ref,
) {
  throw UnimplementedError(
    'appLanguageProviderInstanceProvider must be overridden in ProviderScope.',
  );
});

final appLanguageStateProvider = StreamProvider<AppLanguageState>((ref) {
  final controller = ref.watch(appLanguageProviderInstanceProvider);
  return interactionDeferredListenableStream(
    source: controller,
    read: () => AppLanguageState.from(controller),
  );
});

final permissionStatusServiceProvider = Provider<PermissionStatusService>((
  ref,
) {
  final overlay = ref.watch(subtitleOverlayControllerProvider);
  final updates = ref.watch(appUpdateServiceProvider);
  final service = PermissionStatusService(
    subtitleOverlayController: overlay,
    appUpdateService: updates,
  );
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

final appPersistenceCoordinatorProvider = Provider<AppPersistenceCoordinator>((
  ref,
) {
  throw UnimplementedError(
    'appPersistenceCoordinatorProvider must be overridden in ProviderScope.',
  );
});

final dataSupportFileServiceProvider = Provider<DataSupportFileService>((ref) {
  final appVersionProvider = ref.watch(appUpdateServiceProvider).currentAppVersion;
  return DataSupportFileService(
    diagnosticService: DiagnosticReportService(
      permissionStatusService: ref.watch(permissionStatusServiceProvider),
      appVersionProvider: appVersionProvider,
    ),
    appVersionProvider: appVersionProvider,
    backupService: ref.watch(dataBackupServiceProvider),
  );
});

final appLifecyclePlatformServiceProvider =
    Provider<AppLifecyclePlatformService>((_) => AppLifecyclePlatformService());

final videoDisplayPlatformGatewayProvider =
    Provider<VideoDisplayPlatformGateway>((_) => VideoDisplayPlatformService());

final powerPlatformGatewayProvider = Provider<PowerPlatformGateway>(
  (_) => PowerPlatformService(),
);

final dataBackupServiceProvider = Provider<DataBackupService>((ref) {
  return DataBackupService(
    appVersionProvider: ref.watch(appUpdateServiceProvider).currentAppVersion,
    beforeExport: () async {
      await Future.wait([
        ref.read(settingsRepositoryProvider).flushPendingWrites(),
        ref.read(themeProviderInstanceProvider).flushPendingWrites(),
        ref.read(subtitleSettingsProvider.notifier).flushPendingWrites(),
      ]);
      await ref.read(listeningActivityServiceProvider)?.refresh();
      await ref.read(libraryFacadeProvider).flushPendingPersistence();
      await ref.read(playbackFacadeProvider).flushSessionStatePersistence();
      await ref.read(asmrDownloadManagerProvider)?.flushPersistence();
    },
  );
});

final dataSupportStorageUsageServiceProvider = Provider<StorageUsageService>((
  ref,
) {
  final library = ref.watch(libraryFacadeProvider);
  return StorageUsageService(
    fileCacheGateway: FileCachePlatformGateway.instance,
    libraryTracks: () => library.library,
  );
});

final audioRuntimeCoordinatorProvider = Provider<AppRuntimeLifecycle>((ref) {
  throw UnimplementedError(
    'audioRuntimeCoordinatorProvider must be overridden in ProviderScope.',
  );
});

final audioUiWarmupCoordinatorProvider = Provider<AudioUiWarmupCoordinator>((
  ref,
) {
  throw UnimplementedError(
    'audioUiWarmupCoordinatorProvider must be overridden in ProviderScope.',
  );
});

final playbackCommandCoordinatorProvider = Provider<PlaybackCommandCoordinator>(
  (ref) {
    throw UnimplementedError(
      'playbackCommandCoordinatorProvider must be overridden in ProviderScope.',
    );
  },
);

final playbackKeepAliveCoordinatorProvider =
    Provider<PlaybackKeepAliveCoordinator>((ref) {
      throw UnimplementedError(
        'playbackKeepAliveCoordinatorProvider must be overridden in ProviderScope.',
      );
    });

final audioPathCoordinatorProvider = Provider<AudioPathCoordinator>((ref) {
  return AudioPathCoordinator(
    library: ref.watch(libraryFacadeProvider),
    playback: ref.watch(playbackFacadeProvider),
    asmrPlaybackSource: ref.watch(asmrLibraryControllerProvider),
  );
});

final playbackQueueCoordinatorProvider = Provider<PlaybackQueueCoordinator>((
  ref,
) {
  return PlaybackQueueCoordinator(
    playback: ref.watch(playbackFacadeProvider),
    paths: ref.watch(audioPathCoordinatorProvider),
    library: ref.watch(libraryFacadeProvider),
  );
});

final playbackTimeSegmentServiceProvider = Provider<PlaybackTimeSegmentService>(
  (ref) {
    final service = PlaybackTimeSegmentService(
      database: ref.watch(playbackFacadeProvider).databaseRepository,
      playback: ref.watch(playbackFacadeProvider),
      paths: ref.watch(audioPathCoordinatorProvider),
      exportLabels: ref.watch(libraryFacadeProvider).exportTimeSegmentLabels,
      syncedLabels: ref
          .watch(crossPlatformSyncServiceProvider.notifier)
          .timeSegmentsChanged,
    );
    ref.onDispose(service.dispose);
    return service;
  },
);

final settingsCommandControllerProvider = Provider<SettingsCommandController>((
  ref,
) {
  return SettingsCommandController(
    settings: ref.watch(settingsRepositoryProvider),
    playback: ref.watch(playbackFacadeProvider),
    library: ref.watch(libraryFacadeProvider),
    waitForRuntime: ref.watch(audioRuntimeCoordinatorProvider).start,
    clearImageCache: () {
      releaseRetainedCoverImages();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    },
    clearBrowseCaches: () async {
      ref.read(browsePageStateStoreProvider).clear();
      ref.read(asmrLibraryControllerProvider)?.clearRuntimeCaches();
      await ref.read(workTextServiceProvider).clearDirectoryCache();
      await ref.read(textTranslationServiceProvider).clearCache();
    },
  );
});

final uiOperationServiceProvider = Provider<UiOperationService>((ref) {
  throw UnimplementedError(
    'uiOperationServiceProvider must be overridden in ProviderScope.',
  );
});

final undoableRemovalServiceProvider = Provider<UndoableRemovalService>((ref) {
  return UndoableRemovalService.instance;
});

final _undoableRemovalChangesProvider = StreamProvider<UndoableRemovalState>((
  ref,
) {
  return ref.watch(undoableRemovalServiceProvider).changes;
});

final undoableRemovalStateProvider = Provider<UndoableRemovalState>((ref) {
  ref.watch(_undoableRemovalChangesProvider);
  return ref.watch(undoableRemovalServiceProvider).state;
});

final _undoableRemovalHiddenChangesProvider = StreamProvider.autoDispose
    .family<bool, UndoableRemovalKey>((ref, key) {
      return ref.watch(undoableRemovalServiceProvider).hiddenChangesFor(key);
    });

final isUndoableRemovalHiddenProvider = Provider.autoDispose
    .family<bool, UndoableRemovalKey>((ref, key) {
      // Keep a committed row collapsed until its source snapshot removes it.
      // Only undo or failure should expand the same row again.
      return ref.watch(_undoableRemovalHiddenChangesProvider(key)).value ??
          ref.watch(undoableRemovalServiceProvider).state.isHidden(key);
    });

final _uiOperationScopeStateChangesProvider = StreamProvider.autoDispose
    .family<UiOperationState, UiOperationScope>((ref, scope) {
      final service = ref.watch(uiOperationServiceProvider);
      return service.changes
          .where((changedScope) => changedScope == scope)
          .map((_) => service.operationFor(scope));
    });

final uiOperationForScopeProvider = Provider.autoDispose
    .family<UiOperationState, UiOperationScope>((ref, scope) {
      ref.watch(_uiOperationScopeStateChangesProvider(scope));
      return ref.watch(uiOperationServiceProvider).operationFor(scope);
    });

final windowsHotkeyStatusProvider = FutureProvider<Map<String, bool>>((ref) {
  return WindowsDesktopService.instance.getHotkeyStatus();
});

({
  Future<void> Function(WindowsWindowCommand) runCommand,
  Future<void> Function(bool visible) setCaptionVisible,
  ValueListenable<bool> maximized,
  ValueListenable<String> maximizeButtonState,
  ValueListenable<bool> resizing,
})
defaultWindowsWindowControls({ValueListenable<bool>? resizing}) {
  final desktop = WindowsDesktopService.instance;
  return (
    runCommand: desktop.runWindowCommand,
    setCaptionVisible: desktop.setCaptionVisible,
    maximized: desktop.maximized,
    maximizeButtonState: desktop.maximizeButtonState,
    resizing: resizing ?? desktop.windowResizing,
  );
}

final windowsFloatingPlayerControls = (
  floatingPlayer: WindowsDesktopService.instance.floatingPlayer,
  floatingPlayerDragging: WindowsDesktopService.instance.floatingPlayerDragging,
  setFloatingPlayer: WindowsDesktopService.instance.setFloatingPlayer,
  setFloatingPlayerHeight: WindowsDesktopService.instance.setFloatingPlayerHeight,
  runWindowCommand: WindowsDesktopService.instance.runWindowCommand,
);

final windowsWindowControlsProvider = Provider(
  (ref) => defaultWindowsWindowControls(),
);

List<Override> createAppRuntimeOverrides({
  required AppPersistenceCoordinator persistence,
  required AppRuntimeLifecycle runtime,
  required AudioUiWarmupCoordinator warmup,
  required PlaybackCommandCoordinator playbackCommands,
  required PlaybackKeepAliveCoordinator keepAlive,
  required LibraryFacade library,
  required PlaybackFacade playback,
  required PlaybackSubtitleService subtitles,
  required TimerFacade timer,
  required NotificationFacade notifications,
  required SettingsRepository settings,
  UiOperationService? uiOperationService,
  UndoableRemovalService? undoableRemovalService,
  PowerPlatformGateway? powerPlatformGateway,
  BrowsePageStateStore? browsePageStates,
  WorkTextService? workTexts,
  AudioPathCoordinator? audioPaths,
  LibraryScanCoordinator? libraryScans,
}) {
  return <Override>[
    if (workTexts != null) workTextServiceProvider.overrideWithValue(workTexts),
    if (browsePageStates != null)
      browsePageStateStoreProvider.overrideWithValue(browsePageStates),
    if (audioPaths != null)
      audioPathCoordinatorProvider.overrideWithValue(audioPaths),
    if (libraryScans != null)
      libraryScanCoordinatorProvider.overrideWithValue(libraryScans),
    appPersistenceCoordinatorProvider.overrideWithValue(persistence),
    audioRuntimeCoordinatorProvider.overrideWithValue(runtime),
    audioUiWarmupCoordinatorProvider.overrideWithValue(warmup),
    playbackCommandCoordinatorProvider.overrideWithValue(playbackCommands),
    playbackKeepAliveCoordinatorProvider.overrideWithValue(keepAlive),
    libraryFacadeProvider.overrideWithValue(library),
    playbackFacadeProvider.overrideWithValue(playback),
    playbackSubtitleServiceProvider.overrideWithValue(subtitles),
    textTranslationServiceProvider.overrideWithValue(
      subtitles.translationService,
    ),
    timerFacadeProvider.overrideWithValue(timer),
    notificationFacadeProvider.overrideWithValue(notifications),
    settingsRepositoryProvider.overrideWithValue(settings),
    coverImageResolutionProvider.overrideWith((ref) {
      return ref.watch(
            settingsStateProvider.select((s) => s.value?.coverImageResolution),
          ) ??
          ref
              .watch(settingsRepositoryProvider)
              .slice
              .state
              .coverImageResolution;
    }),
    workLibraryDisplayModeProvider.overrideWith((ref) {
      return ref.watch(
            settingsStateProvider.select(
              (s) => s.value?.workLibraryDisplayMode,
            ),
          ) ??
          ref
              .watch(settingsRepositoryProvider)
              .slice
              .state
              .workLibraryDisplayMode;
    }),
    powerPlatformGatewayProvider.overrideWithValue(
      powerPlatformGateway ?? timer.powerPlatformService,
    ),
    uiOperationServiceProvider.overrideWithValue(
      uiOperationService ?? UiOperationService.instance,
    ),
    undoableRemovalServiceProvider.overrideWithValue(
      undoableRemovalService ?? UndoableRemovalService.instance,
    ),
  ];
}
