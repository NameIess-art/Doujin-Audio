import 'element_search.dart';
import 'element_action_menu.dart';
import '../../features/work_collection/presentation/collection_providers.dart';
import '../../core/widgets/drag_only_scrollbar.dart';
import 'package:flutter/foundation.dart';
import '../../features/asmr/presentation/asmr_providers.dart';
import '../../features/library/presentation/audio_detail_sheet.dart';
import '../../features/library/presentation/library_providers.dart';
import '../../features/settings/presentation/settings_providers.dart';
import '../state/listening_activity_provider.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../localization/app_language_provider.dart';
import '../application/app_bootstrap_controller.dart';
import '../application/app_runtime_graph.dart';
import '../application/app_runtime_lifecycle.dart';
import '../application/windows_runtime_binding.dart';
import '../state/app_runtime_providers.dart';
import '../state/subtitle_settings_provider.dart';
import '../presentation/app_presentation_providers.dart';
import '../presentation/app_bootstrap_host.dart';
import '../presentation/app_error_view.dart';
import '../presentation/app_orientation_controller.dart';
import '../presentation/global_shortcuts.dart';
import '../presentation/main_screen.dart';
import '../presentation/onboarding_page.dart';
import '../../core/ui/ui_interaction_coordinator.dart';
import '../../core/cache/app_cache_service.dart';
import '../../core/logging/app_log_service.dart';
import '../../core/widgets/app_feedback.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/work_review_panel.dart';
import '../../core/media/audio_detail.dart' show WorkListenStatus;
import '../application/work_smart_status_coordinator.dart';
import '../theme/theme_provider.dart';
import '../../core/persistence/app_preferences.dart';
import '../../features/settings/application/settings_state.dart';
import '../../features/player/presentation/bedtime_canvas_page.dart';
import '../../features/player/presentation/playlist/session_detail_route.dart';
import '../../features/player/presentation/playback_providers.dart';
import '../../features/player/presentation/timer_tab.dart';
import 'android_playback_widget.dart';
import '../../features/data_support/application/data_backup_service.dart';

import 'routed_playback_dock_host.dart';
import 'work_detail_navigation.dart';
import 'windows_window_title_bar.dart';
import 'windows_floating_player_host.dart';

Widget createAudioPlayerApp({
  required bool shouldShowOnboarding,
  required ThemeProvider themeProvider,
  StartupRestoreOutcome? startupRestoreOutcome,
  VoidCallback? onBootstrapSettled,
  WindowsRuntimeBinding? windowsRuntime,
  Future<void> Function()? presentationInitializer,
}) {
  final (
    :runtimeGraph,
    :appLanguageProvider,
    :appUpdateService,
    :asmrDownloadManager,
    :asmrLibraryController,
    :asmrPlaybackCoordinator,
    :workSmartStatusCoordinator,
    :collectionStore,
    :crossPlatformSyncService,
    :lanMediaServerService,
    :remoteLibraryController,
    :initializeRuntimeData,
  ) = createProductionAppRuntime(
    windowsRuntime: windowsRuntime,
  );

  final app = ProviderScope(
    overrides: [
      openLocalAudioDetailActionProvider.overrideWithValue(
        showAudioDetailSheet,
      ),
      collectionStoreProvider.overrideWithValue(collectionStore),
      listeningActivityServiceProvider.overrideWithValue(
        runtimeGraph.listeningActivity!,
      ),
      workSmartStatusCoordinatorProvider.overrideWithValue(
        workSmartStatusCoordinator,
      ),
      ...createAppRuntimeOverrides(
        persistence: runtimeGraph.persistence,
        runtime: runtimeGraph.runtime,
        warmup: runtimeGraph.warmup,
        playbackCommands: runtimeGraph.playbackCommands,
        keepAlive: runtimeGraph.keepAlive,
        library: runtimeGraph.library,
        playback: runtimeGraph.playback,
        subtitles: runtimeGraph.subtitles,
        timer: runtimeGraph.timer,
        notifications: runtimeGraph.notifications,
        settings: runtimeGraph.settings,
        browsePageStates: runtimeGraph.browsePageStates,
        workTexts: runtimeGraph.workTexts,
        audioPaths: runtimeGraph.audioPaths,
        libraryScans: runtimeGraph.libraryScans,
      ),
      themeProviderInstanceProvider.overrideWith((ref) => themeProvider),
      appLanguageProviderInstanceProvider.overrideWithValue(
        appLanguageProvider,
      ),
      appUpdateServiceProvider.overrideWithValue(appUpdateService),
      asmrDownloadManagerProvider.overrideWithValue(asmrDownloadManager),
      asmrLibraryControllerProvider.overrideWithValue(asmrLibraryController),
      asmrPlaybackCoordinatorProvider.overrideWithValue(
        asmrPlaybackCoordinator,
      ),
      crossPlatformSyncServiceProvider.overrideWith(
        (ref) => crossPlatformSyncService,
      ),
      lanMediaServerServiceProvider.overrideWith(
        (ref) => lanMediaServerService,
      ),
      remoteLibraryControllerProvider.overrideWith(
        (ref) => remoteLibraryController,
      ),
    ],
    child: MusicPlayerApp(
      showWindowsTitleBar: windowsRuntime != null,
      windowsRuntime: windowsRuntime,
      shouldShowOnboarding: shouldShowOnboarding,
      startupRestoreOutcome: startupRestoreOutcome,
      onBootstrapSettled: onBootstrapSettled,
      presentationInitializer: presentationInitializer,
      runtimeInitializer: initializeRuntimeData,
    ),
  );

  return app;
}

class MusicPlayerApp extends ConsumerStatefulWidget {
  const MusicPlayerApp({
    this.showWindowsTitleBar = false,
    this.windowsRuntime,
    this.shouldShowOnboarding,
    this.startupRestoreOutcome,
    this.onBootstrapSettled,
    this.presentationInitializer,
    this.runtimeInitializer,
    super.key,
  });

  final bool? shouldShowOnboarding;
  final bool showWindowsTitleBar;
  final WindowsRuntimeBinding? windowsRuntime;
  final StartupRestoreOutcome? startupRestoreOutcome;
  final VoidCallback? onBootstrapSettled;
  final Future<void> Function()? presentationInitializer;
  final Future<void> Function()? runtimeInitializer;

  @override
  ConsumerState<MusicPlayerApp> createState() => _MusicPlayerAppState();
}

class _MusicPlayerAppState extends ConsumerState<MusicPlayerApp>
    with WidgetsBindingObserver {
  late final AppBootstrapController _presentationBootstrapController;
  late final AppBootstrapController _runtimeBootstrapController;
  late final AppRuntimeLifecycle _runtime;
  late final bool _shouldShowOnboarding;
  final _navigatorKey = GlobalKey<NavigatorState>();
  VoidCallback? _detachPlaybackDetail;
  String? _pendingPlaybackDetail;
  SessionDetailRoute? _topDetail;
  late final _workDetailNavigation = WorkDetailNavigation(
    rootNavigatorKey: _navigatorKey,
  );
  var _restoreOutcomeScheduled = false;
  var _presentationSettledNotified = false;
  var _secondaryFrameReady = false;
  bool _secondaryInitializationRequested = false;
  int _systemAccentRequest = 0;
  double _stablePortraitTopPadding = 0;
  double _stableLandscapeTopPadding = 0;
  Size? _lastScreenDimensions;
  double? _lastReportedShortestSide;
  late final AppOrientationController _orientationController;
  late final AppLanguageProvider _languageProvider;
  late final ValueNotifier<bool> _appTickersEnabled;
  StreamSubscription<WorkAutoListenedPrompt>? _autoListenedSubscription;
  late final Widget Function(BuildContext, Widget)
  _windowsRootPageFrameBuilder = _buildWindowsRootPageFrame;

  @override
  void initState() {
    super.initState();
    final initialLifecycle = WidgetsBinding.instance.lifecycleState;
    _appTickersEnabled = ValueNotifier<bool>(
      initialLifecycle != AppLifecycleState.hidden &&
          initialLifecycle != AppLifecycleState.paused &&
          initialLifecycle != AppLifecycleState.detached,
    );
    _languageProvider = ref.read(appLanguageProviderInstanceProvider);
    if (defaultTargetPlatform == TargetPlatform.windows) {
      final language = _languageProvider;
      ref.listenManual(
        appLanguageStateProvider.select(
          (state) => state.value?.language ?? language.language,
        ),
        (_, _) => unawaited(
          ref
              .read(appLifecyclePlatformServiceProvider)
              .syncTrayMenu(
                open: language.tr('open'),
                toggle: language.tr('keyboard_shortcuts_toggle'),
                play: language.tr('play'),
                pause: language.tr('pause'),
                previous: language.tr('previous_track'),
                next: language.tr('next_track'),
                exit: language.tr('tray_exit'),
              ),
        ),
        fireImmediately: true,
      );
    }
    ref.listenManual(
      themeProviderInstanceProvider.select(
        (theme) => (
          theme.effectiveStartupPreset,
          theme.themeMode,
          theme.pureBlackTheme,
          theme.customThemeColorValue,
          theme.useSystemAccentColor,
          theme.systemAccentColor,
        ),
      ),
      (_, _) => _syncAppTheme(),
      fireImmediately: defaultTargetPlatform == TargetPlatform.windows,
    );
    ref.listenManual(
      themeProviderInstanceProvider.select(
        (theme) => theme.useSystemAccentColor,
      ),
      (_, enabled) {
        if (enabled) unawaited(_refreshSystemAccentColor());
      },
    );
    _runtime = ref.read(audioRuntimeCoordinatorProvider);
    _orientationController = ref.read(appOrientationControllerProvider);
    _autoListenedSubscription = ref
        .read(workSmartStatusCoordinatorProvider)
        ?.autoListenedPrompts
        .listen(_handleAutoListenedPrompt);
    WidgetsBinding.instance.addObserver(this);
    UiInteractionCoordinator.instance.addListener(
      _scheduleSecondaryInitialization,
    );
    final presentationReadySynchronously =
        widget.presentationInitializer == null &&
        ref
            .read(appLanguageProviderInstanceProvider)
            .isSynchronouslyInitialized &&
        ref
            .read(appPersistenceCoordinatorProvider)
            .initializePresentationSync();
    _presentationBootstrapController = AppBootstrapController(
      initialState: presentationReadySynchronously
          ? const AppBootstrapState.ready()
          : const AppBootstrapState.initializing(),
      initializer: () async {
        final initializer = widget.presentationInitializer;
        if (initializer != null) {
          await initializer();
        } else {
          await ref.read(appLanguageProviderInstanceProvider).initialized;
          await ref
              .read(appPersistenceCoordinatorProvider)
              .initializePresentation();
        }
      },
    );
    _presentationBootstrapController.addListener(
      _handlePresentationStateChanged,
    );
    _runtimeBootstrapController = AppBootstrapController(
      initializer:
          widget.runtimeInitializer ??
          ref.read(audioRuntimeCoordinatorProvider).start,
    );
    _runtimeBootstrapController.addListener(_scheduleSecondaryInitialization);
    if (defaultTargetPlatform == TargetPlatform.android) {
      ref.listenManual(androidPlaybackWidgetColors, (_, _) {});
      final lifecycle = ref.read(appLifecyclePlatformServiceProvider);
      lifecycle.setPlaybackDetailListener(_takePlaybackDetail);
      _detachPlaybackDetail = () => lifecycle.setPlaybackDetailListener(null);
      _runtimeBootstrapController.addListener(_openPendingPlaybackDetail);
      unawaited(_takePlaybackDetail());
    }
    final windowsRuntime = widget.windowsRuntime;
    if (windowsRuntime != null) {
      final subtitleNotifier = ref.read(subtitleSettingsProvider.notifier);
      windowsRuntime.bindSubtitleControl(
        isEnabled: () => subtitleNotifier.state.globalSubtitlesMap.values.any(
          (enabled) => enabled,
        ),
        toggle: (primarySessionId) {
          final enabledIds = subtitleNotifier.state.globalSubtitlesMap.entries
              .where((entry) => entry.value)
              .map((entry) => entry.key)
              .toList(growable: false);
          if (enabledIds.isNotEmpty) {
            for (final id in enabledIds) {
              subtitleNotifier.setGlobalEnabled(id, false);
            }
          } else if (primarySessionId != null && primarySessionId.isNotEmpty) {
            subtitleNotifier.setGlobalEnabled(primarySessionId, true);
          }
        },
        changes: subtitleNotifier.stream,
      );
    }
    _shouldShowOnboarding =
        widget.shouldShowOnboarding ??
        AppPreferences.shouldShowOnboardingSync();
  }

  Future<void> _takePlaybackDetail() async {
    final id = await ref
        .read(appLifecyclePlatformServiceProvider)
        .takePlaybackDetail();
    if (!mounted || id == null || id.isEmpty) return;
    _pendingPlaybackDetail = id;
    _openPendingPlaybackDetail();
  }

  void _openPendingPlaybackDetail() {
    if (_pendingPlaybackDetail == null ||
        _runtimeBootstrapController.state.phase != AppBootstrapPhase.ready) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final id = _pendingPlaybackDetail;
      final navigator = _navigatorKey.currentState;
      if (id == null || navigator == null) return;
      _pendingPlaybackDetail = null;
      if (id == 'shortcut:resume') {
        unawaited(ref.read(notificationFacadeProvider).playPrimarySession());
        return;
      }
      if (id == 'shortcut:timer') {
        unawaited(
          showTimerSettingsPanel(
            navigator.context,
            initialCompactDetail: false,
          ),
        );
        return;
      }
      if (id == 'shortcut:bedtime') {
        unawaited(BedtimeCanvasPage.open(navigator.context));
        return;
      }
      if (ref.read(playbackFacadeProvider).sessionById(id) == null) return;
      final current = _topDetail;
      if (current != null && current.isCurrent) {
        if (current.sessionId == id) return;
        unawaited(
          navigator.pushReplacement<void, void>(
            buildSessionDetailRoute(sessionId: id),
          ),
        );
      } else {
        unawaited(navigator.push(buildSessionDetailRoute(sessionId: id)));
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    final enabled =
        state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused &&
        state != AppLifecycleState.detached;
    if (_appTickersEnabled.value != enabled) {
      _appTickersEnabled.value = enabled;
    }
  }

  @override
  void didChangePlatformBrightness() {
    super.didChangePlatformBrightness();
    if (defaultTargetPlatform == TargetPlatform.android) _syncAppTheme();
    unawaited(_refreshSystemAccentColor());
  }

  @override
  void didChangeAccessibilityFeatures() {
    super.didChangeAccessibilityFeatures();
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.windows) {
      _syncAppTheme();
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      ref.invalidate(androidPlaybackWidgetColors);
    }
  }

  void _syncAppTheme() {
    final theme = ref.read(themeProviderInstanceProvider);
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    unawaited(
      ref
          .read(appLifecyclePlatformServiceProvider)
          .syncAppTheme(
            preset: theme.effectiveStartupPreset.name,
            themeMode: theme.themeMode.name,
            pureBlack: theme.pureBlackTheme,
            widgetColors: defaultTargetPlatform == TargetPlatform.android
                ? theme.playbackWidgetColors(
                    highContrast: WidgetsBinding
                        .instance
                        .platformDispatcher
                        .accessibilityFeatures
                        .highContrast,
                  )
                : null,
            lightWindowBorderColor: windows
                ? theme.windowBorderColorFor(Brightness.light)
                : null,
            darkWindowBorderColor: windows
                ? theme.windowBorderColorFor(Brightness.dark)
                : null,
          ),
    );
  }

  Future<void> _refreshSystemAccentColor() async {
    final request = ++_systemAccentRequest;
    try {
      final accent = await ref
          .read(appLifecyclePlatformServiceProvider)
          .getSystemAccentColor();
      if (!mounted || request != _systemAccentRequest || accent == null) {
        return;
      }
      ref
          .read(themeProviderInstanceProvider)
          .setSystemAccentColor(Color(accent));
    } catch (_) {
      // Optional platform accent lookup falls back to the selected preset.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    UiInteractionCoordinator.instance.removeListener(
      _scheduleSecondaryInitialization,
    );
    _presentationBootstrapController.removeListener(
      _handlePresentationStateChanged,
    );
    _presentationBootstrapController.dispose();
    _runtimeBootstrapController.removeListener(
      _scheduleSecondaryInitialization,
    );
    _runtimeBootstrapController.removeListener(_openPendingPlaybackDetail);
    _detachPlaybackDetail?.call();
    widget.windowsRuntime?.unbindSubtitleControl();
    _runtimeBootstrapController.dispose();
    _workDetailNavigation.dispose();
    unawaited(_autoListenedSubscription?.cancel());
    _appTickersEnabled.dispose();
    unawaited(
      _runtime.dispose().catchError((Object error, StackTrace stack) {
        AppLogService.error(
          'app_runtime_shutdown_failed',
          error: error,
          stackTrace: stack,
        );
      }),
    );
    super.dispose();
  }

  void _handlePresentationStateChanged() {
    if (_presentationBootstrapController.state.phase !=
        AppBootstrapPhase.ready) {
      return;
    }
    _scheduleRestoreOutcomeFeedback(_languageProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _handlePresentationSettled();
    });
  }

  void _handlePresentationSettled() {
    if (!_presentationSettledNotified) {
      _presentationSettledNotified = true;
      widget.onBootstrapSettled?.call();
      if (ref.read(themeProviderInstanceProvider).systemAccentColor == null) {
        unawaited(_refreshSystemAccentColor());
      }
    }
    if (_presentationBootstrapController.state.phase !=
            AppBootstrapPhase.ready ||
        _secondaryFrameReady) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _secondaryFrameReady) return;
      _secondaryFrameReady = true;
      _scheduleSecondaryInitialization();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _scheduleSecondaryInitialization() {
    if (!mounted ||
        !_secondaryFrameReady ||
        _runtimeBootstrapController.state.phase != AppBootstrapPhase.ready ||
        _secondaryInitializationRequested) {
      return;
    }
    final interaction = UiInteractionCoordinator.instance;
    // Navigation changes generations; reschedule pending startup work when its
    // interaction ends so an immediate page switch cannot discard restoration.
    interaction.scheduleAfterIdle(
      key: 'app-secondary-initialization-${identityHashCode(this)}',
      generation: interaction.generation,
      priority: 200,
      task: () async {
        if (!mounted ||
            _runtimeBootstrapController.state.phase !=
                AppBootstrapPhase.ready ||
            _secondaryInitializationRequested) {
          return;
        }
        _secondaryInitializationRequested = true;
        await _initializeSecondaryData();
      },
    );
  }

  Future<void> _initializeSecondaryData() async {
    AppCacheService.scheduleEnforce();
    try {
      await _runtime.initializeSecondaryData();
    } catch (error, stackTrace) {
      AppLogService.warning(
        'app_secondary_initialization_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Widget _buildWindowsRootPageFrame(BuildContext context, Widget page) =>
      Column(
        children: [
          WindowsWindowTitleBar(language: _languageProvider),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(size: constraints.biggest),
                child: page,
              ),
            ),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    ref.watch(appInteractionEffectsControllerProvider);
    ref.listen<AsyncValue<SettingsState>>(settingsStateProvider, (_, next) {
      final hapticFeedbackEnabled = next.asData?.value.hapticFeedbackEnabled;
      if (hapticFeedbackEnabled != null) {
        AppInteractionFeedback.hapticFeedbackEnabled = hapticFeedbackEnabled;
      }
    });
    final themeProvider = ref.watch(themeProviderInstanceProvider);
    final fallbackSettings = ref.read(settingsRepositoryProvider).slice.state;
    final languageProvider = _languageProvider;
    _scheduleRestoreOutcomeFeedback(languageProvider);
    final languageState =
        ref.watch(appLanguageStateProvider).value ??
        AppLanguageState.from(languageProvider);
    final reduceAnimations = ref.watch(
      settingsStateProvider.select(
        (state) =>
            state.value?.reduceAnimations ?? fallbackSettings.reduceAnimations,
      ),
    );
    final disableAnimations =
        reduceAnimations ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    final platformBrightness =
        MediaQuery.maybePlatformBrightnessOf(context) ?? Brightness.light;
    final theme = themeProvider.themeFor(
      platformBrightness,
      highContrast: MediaQuery.maybeHighContrastOf(context) ?? false,
      locale: languageState.locale,
    );
    final navigation = WorkDetailNavigationScope(
      navigation: _workDetailNavigation,
      child: RoutedPlaybackDockHost(
        navigatorKey: _navigatorKey,
        onTopPageChanged: (route) {
          _topDetail = route is SessionDetailRoute ? route : null;
          unawaited(
            _orientationController.updateTopRoute(
              playbackDetailVisible: route is SessionDetailRoute,
              bedtimeCanvasOrientation: route is BedtimeCanvasRoute
                  ? route.orientation
                  : null,
            ),
          );
        },
        builder: (context, routeObserver, playbackDockGeometry, wrapNavigator) => MaterialApp(
          navigatorKey: _navigatorKey,
          title: languageProvider.tr('app_title'),
          debugShowCheckedModeBanner: false,
          navigatorObservers: [
            UiInteractionNavigatorObserver.instance,
            routeObserver,
          ],
          color: theme.colorScheme.surface,
          locale: languageState.locale,
          supportedLocales: AppLanguageProvider.supportedLocales,
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          theme: theme,
          // AnimatedTheme interpolates the entire multi-tab widget tree via
          // ThemeData.lerp across every frame; snap theme changes cleanly
          // in one frame so appearance toggles do not drop frames.
          themeAnimationStyle: AnimationStyle.noAnimation,
          scrollBehavior: const AppScrollBehavior().copyWith(scrollbars: true),
          builder: (context, child) {
            final routedContent = wrapNavigator(
              context,
              child ?? const SizedBox(),
            );
            final isWindows = defaultTargetPlatform == TargetPlatform.windows;
            final navigatorContent = isWindows
                ? Builder(
                    builder: (context) {
                      final mediaQuery = MediaQuery.of(context);
                      return MediaQuery(
                        data: mediaQuery.copyWith(
                          disableAnimations:
                              disableAnimations || mediaQuery.disableAnimations,
                        ),
                        child: _WindowsTooltipPassThrough(child: routedContent),
                      );
                    },
                  )
                : Builder(
                    builder: (context) {
                      final mediaQuery = MediaQuery.of(context);
                      final rawTop = mediaQuery.padding.top;
                      final isLandscape =
                          mediaQuery.orientation == Orientation.landscape;
                      final screenDimensions = Size(
                        mediaQuery.size.shortestSide,
                        mediaQuery.size.longestSide,
                      );
                      final lastDimensions = _lastScreenDimensions;
                      final screenDimensionsChanged =
                          lastDimensions != null &&
                          ((lastDimensions.width - screenDimensions.width)
                                      .abs() >
                                  1 ||
                              (lastDimensions.height - screenDimensions.height)
                                      .abs() >
                                  1);
                      _lastScreenDimensions = screenDimensions;

                      if (screenDimensions.width > 0 &&
                          _lastReportedShortestSide != screenDimensions.width) {
                        _lastReportedShortestSide = screenDimensions.width;
                        unawaited(
                          _orientationController.updateShortestSide(
                            screenDimensions.width,
                          ),
                        );
                      }

                      if (screenDimensionsChanged) {
                        _stablePortraitTopPadding = 0;
                        _stableLandscapeTopPadding = 0;
                      }

                      final isImmersive =
                          _orientationController.isImmersiveMode;
                      final isAndroidLandscape =
                          defaultTargetPlatform == TargetPlatform.android &&
                          isLandscape;

                      if (!isLandscape) {
                        if (rawTop > 0) {
                          _stablePortraitTopPadding = isImmersive
                              ? math.max(_stablePortraitTopPadding, rawTop)
                              : rawTop;
                        }
                      } else if (isAndroidLandscape) {
                        final liveLandscapeTop = math.max(
                          rawTop,
                          mediaQuery.viewPadding.top,
                        );
                        if (liveLandscapeTop > 0) {
                          // Playback hides the status bar; retain the same header inset
                          // for the main page and every route in the navigator.
                          _stableLandscapeTopPadding = isImmersive
                              ? math.max(
                                  _stableLandscapeTopPadding,
                                  liveLandscapeTop,
                                )
                              : liveLandscapeTop;
                        }
                      }

                      final stableTop = isAndroidLandscape
                          // The first landscape frame can arrive after immersive
                          // mode has hidden both inset values. Retain the known
                          // portrait height until Android reports a landscape inset.
                          ? (_stableLandscapeTopPadding > 0
                                ? _stableLandscapeTopPadding
                                : _stablePortraitTopPadding)
                          : !isLandscape
                          ? _stablePortraitTopPadding
                          : 0.0;
                      final effectiveTop = math.max(rawTop, stableTop);
                      final effectivePadding = effectiveTop != rawTop
                          ? mediaQuery.padding.copyWith(top: effectiveTop)
                          : mediaQuery.padding;
                      final effectiveViewPadding = stableTop > 0
                          ? mediaQuery.viewPadding.copyWith(
                              top: math.max(
                                mediaQuery.viewPadding.top,
                                stableTop,
                              ),
                            )
                          : mediaQuery.viewPadding;

                      final effectiveMediaQuery = mediaQuery.copyWith(
                        padding: effectivePadding,
                        viewPadding: effectiveViewPadding,
                        disableAnimations:
                            disableAnimations || mediaQuery.disableAnimations,
                      );

                      return MediaQuery(
                        data: effectiveMediaQuery,
                        child: routedContent,
                      );
                    },
                  );
            final lockedContent = isWindows
                ? navigatorContent
                : AppNavigationInputLock(
                    navigationAllowed: UiInteractionCoordinator
                        .instance
                        .navigationInputAllowed,
                    child: navigatorContent,
                  );
            Widget wrapWithGlobalShortcuts(
              Widget target, {
              ValueListenable<bool>? playbackOnly,
            }) => ListenableBuilder(
              listenable: _runtimeBootstrapController,
              child: target,
              builder: (context, child) => Consumer(
                child: child,
                builder: (context, ref, shortcutsChild) {
                  final coreRuntimeReady = ref.watch(coreRuntimeReadyProvider);
                  return GlobalShortcuts(
                    enabled:
                        coreRuntimeReady &&
                        _runtimeBootstrapController.state.phase ==
                            AppBootstrapPhase.ready,
                    navigatorKey: _navigatorKey,
                    navigationAllowed: UiInteractionCoordinator
                        .instance
                        .navigationInputAllowed,
                    playbackOnly: playbackOnly,
                    child: shortcutsChild!,
                  );
                },
              ),
            );
            final Widget hostedContent;
            if (isWindows) {
              final platformContent = widget.showWindowsTitleBar
                  ? AppRootPageFrame(
                      navigatorKey: _navigatorKey,
                      builder: _windowsRootPageFrameBuilder,
                      child: lockedContent,
                    )
                  : lockedContent;
              hostedContent = wrapWithGlobalShortcuts(
                WindowsFloatingPlayerHost(child: platformContent),
                playbackOnly: windowsFloatingPlayerControls.floatingPlayer,
              );
            } else {
              hostedContent = wrapWithGlobalShortcuts(lockedContent);
            }
            return ValueListenableBuilder<bool>(
              valueListenable: _appTickersEnabled,
              child: AppThemeRevealHost(child: hostedContent),
              builder: (context, enabled, child) =>
                  TickerMode(enabled: enabled, child: child!),
            );
          },
          home: AppBootstrapGate(
            controller: _presentationBootstrapController,
            disposeController: false,
            onBootstrapSettled: _handlePresentationSettled,
            readyBuilder: (_) => OnboardingRuntimeGate(
              showOnboarding: _shouldShowOnboarding,
              runtimeController: _runtimeBootstrapController,
              child: AppBootstrapGate(
                controller: _runtimeBootstrapController,
                disposeController: false,
                showReadyWhileInitializing: true,
                initializeAfterFirstFrame: true,
                readyBuilder: (_) =>
                    MainScreen(playbackDockGeometry: playbackDockGeometry),
                loadingBuilder: (_) => const AppBootstrapLoadingView(),
                failureBuilder: (_, state) => AppErrorView(
                  error:
                      state.error ??
                      StateError('Unknown runtime startup failure'),
                  stackTrace: state.stackTrace,
                  onRetry: () => unawaited(_runtimeBootstrapController.retry()),
                ),
              ),
            ),
            loadingBuilder: (_) => const AppBootstrapLoadingView(),
            failureBuilder: (_, state) => AppErrorView(
              error:
                  state.error ??
                  StateError('Unknown presentation startup failure'),
              stackTrace: state.stackTrace,
              onRetry: () =>
                  unawaited(_presentationBootstrapController.retry()),
            ),
          ),
        ),
      ),
    );
    return ElementSearchScope(open: openElementSearch, child: navigation);
  }

  void _scheduleRestoreOutcomeFeedback(AppLanguageProvider languageProvider) {
    final outcome = widget.startupRestoreOutcome;
    if (_restoreOutcomeScheduled ||
        outcome == null ||
        _presentationBootstrapController.state.phase !=
            AppBootstrapPhase.ready) {
      return;
    }
    _restoreOutcomeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final navigatorContext = _navigatorKey.currentContext;
      if (navigatorContext == null) return;
      showAppSnackBar(
        navigatorContext,
        languageProvider.tr(switch (outcome.status) {
          StartupRestoreStatus.succeeded => 'backup_restore_succeeded',
          StartupRestoreStatus.validationFailed =>
            'backup_restore_validation_failed',
          StartupRestoreStatus.rolledBack =>
            'backup_restore_failed_rolled_back',
          StartupRestoreStatus.rollbackFailed =>
            'backup_restore_rollback_failed',
        }),
        tone: outcome.succeeded
            ? AppFeedbackTone.success
            : AppFeedbackTone.destructive,
      );
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _handleAutoListenedPrompt(WorkAutoListenedPrompt prompt) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final navigatorContext = _navigatorKey.currentContext;
      if (navigatorContext == null || !navigatorContext.mounted) return;
      final language = _languageProvider;
      String workTitle() => ref
          .read(workNameDisplayProvider)
          .resolve(workTitle: prompt.workTitle, folderName: prompt.folderName);
      showAppSnackBar(
        navigatorContext,
        language
            .tr('work_auto_listened_toast')
            .replaceAll('{title}', workTitle()),
        tone: AppFeedbackTone.success,
        icon: Icons.task_alt_rounded,
        isUndoAction: true,
        actionLabel: language.tr('undo'),
        onAction: () => unawaited(prompt.onUndo()),
        secondaryActionLabel: language.tr('work_auto_listened_rate'),
        onSecondaryAction: () {
          if (!navigatorContext.mounted) return;
          unawaited(() async {
            final draft = await showWorkReviewEditPanel(
              context: navigatorContext,
              workTitle: workTitle(),
              initialStatus: WorkListenStatus.listened,
              initialUserRating: prompt.userRating,
              initialReviewText: prompt.reviewText,
              syncsWithCloud: prompt.syncsWithCloud,
              translate: language.tr,
            );
            if (draft == null) return;
            await prompt.onSaveReview(
              listenStatus: draft.listenStatus,
              userRating: draft.userRating,
              reviewText: draft.reviewText,
            );
          }());
        },
      );
    });
    WidgetsBinding.instance.scheduleFrame();
  }
}

class _WindowsTooltipPassThrough extends SingleChildRenderObjectWidget {
  const _WindowsTooltipPassThrough({required super.child});

  @override
  RenderProxyBox createRenderObject(BuildContext context) =>
      _RenderWindowsTooltipPassThrough();
}

class _RenderWindowsTooltipPassThrough extends RenderProxyBox {
  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final filtered = _TooltipHitTestResult(result);
    final hit = super.hitTestChildren(filtered, position: position);
    if (!filtered.skippedTooltip) return hit;
    return super.hitTestChildren(result, position: position);
  }
}

class _TooltipHitTestResult extends BoxHitTestResult {
  _TooltipHitTestResult(super.result) : super.wrap();

  bool skippedTooltip = false;

  @override
  void add(HitTestEntry entry) {
    if (skippedTooltip) return;
    final target = entry.target;
    // RawTooltip puts an opaque mouse region outside Material's IgnorePointer.
    // Defer to the ignored fade layer and retry the hit behind the overlay.
    if (target case RenderMouseRegion(
      behavior: HitTestBehavior.opaque,
      parent: RenderCustomSingleChildLayoutBox(),
      child: RenderIgnorePointer(
        ignoring: true,
        child: RenderAnimatedOpacity(),
      ),
    )) {
      target.behavior = HitTestBehavior.deferToChild;
      skippedTooltip = true;
      return;
    }
    super.add(entry);
  }
}
