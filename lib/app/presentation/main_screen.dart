import '../../features/player/presentation/playback_providers.dart';
import '../../features/player/presentation/floating_playback_panel.dart'
    show floatingPlaybackSessionsProvider;
import '../../features/settings/presentation/settings_providers.dart';
import '../../features/settings/presentation/settings_tab.dart';
import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../localization/app_language_provider.dart';
import '../state/app_runtime_providers.dart';
import 'app_presentation_providers.dart';
import '../state/subtitle_settings_provider.dart';
import '../../core/persistence/app_preferences.dart';
import '../../features/settings/application/permission_status_service.dart';
import '../../features/settings/application/settings_state.dart';
import '../../features/player/application/playback_session_snapshot.dart';
import '../../features/player/domain/playback_mode.dart';
import '../../features/player/application/subtitle_overlay_controller.dart';
import '../../features/player/presentation/global_subtitle_overlay_provider.dart';
import '../../core/ui/permission_action_controller.dart';
import '../../core/ui/ui_interaction_coordinator.dart';
import '../../core/ui/ui_operation_service.dart';
import '../../core/ui/windows_shader_warmup.dart';
import '../theme/app_design_tokens.dart';
import '../theme/app_styles.dart';
import '../../features/player/presentation/playlist_tab.dart';
import '../../features/settings/presentation/app_update_flow.dart';
import '../../features/player/presentation/timer_tab.dart';
import '../../features/player/presentation/active_session_carousel.dart';
import '../../core/widgets/app_feedback.dart';
import '../../core/widgets/app_buttons.dart';
import '../../core/widgets/app_edge_fade_mask.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/interaction_effects.dart';
import '../../core/widgets/confirm_action_dialog.dart';
import '../../core/widgets/mobile_overlay_inset.dart';
import '../../core/widgets/sliding_selection_indicator.dart';
import '../../features/library/presentation/library_tab.dart';
import '../../features/asmr/presentation/asmr_tab.dart';
import '../../features/player/presentation/bedtime_canvas_page.dart';

import 'mobile_classic_bottom_dock.dart';
import 'mobile_dock_capsule_content.dart';
import 'main_destination.dart';
import 'my_page.dart';
import 'desktop_main_navigation.dart';
import 'windows_floating_player_host.dart';
import 'work_detail_navigation.dart';
import 'playback_dock_geometry.dart';
import 'work_detail_pane.dart';

export 'playback_dock_geometry.dart';
export 'main_destination.dart' show MainDestinationType;
export 'app_dock_panel.dart';

part 'main_screen_permissions.dart';
part 'main_screen_layout.dart';
part 'main_screen_widgets.dart';

@visibleForTesting
bool shouldRunGlobalSubtitleOverlay({required bool appInForeground}) {
  return defaultTargetPlatform == TargetPlatform.windows || !appInForeground;
}

class MainScreen extends ConsumerStatefulWidget {
  const MainScreen({super.key, this.playbackDockGeometry});

  final PlaybackDockGeometryController? playbackDockGeometry;

  @visibleForTesting
  static Duration sleepModeAutoTriggerDelay = const Duration(minutes: 5);

  @override
  ConsumerState<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends ConsumerState<MainScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const double _desktopBreakpoint = AppShellMetrics.desktopBreakpoint;
  static final Listenable _emptyListenable = Listenable.merge(
    const <Listenable?>[],
  );
  bool _isMenuCollapsed = false;
  bool _sidebarForcedCollapsed = false;
  bool _overlayDrawerExpanded = false;
  bool _sidebarDisableAnimations = false;
  Orientation _mediaOrientation = Orientation.portrait;
  (bool, bool)? _previousNavigationLayout;
  ValueListenable<bool>? _observedDetailOpenListenable;
  late final AnimationController _sidebarExpandController;
  late final CurvedAnimation _sidebarExpandCurve;
  late final Tween<double> _landscapeSidebarWidthTween;
  late final Animation<double> _landscapeSidebarWidth;
  final _detailWidthPreference = ValueNotifier<double?>(null);
  final List<LayerLink> _menuIconLinks = List<LayerLink>.generate(
    MainDestinationType.values.length,
    (_) => LayerLink(),
  );
  final List<GlobalKey> _menuIconKeys = List<GlobalKey>.generate(
    MainDestinationType.values.length,
    (_) => GlobalKey(),
  );
  final List<Offset> _menuIconCenters = List<Offset>.filled(
    MainDestinationType.values.length,
    Offset.zero,
  );
  static const _mobilePlaybackExpandedKey = 'mobile_playback_expanded';
  static const _mobilePlaybackRaisedKey = 'mobile_playback_raised';
  final _mobilePlaybackExpanded = ValueNotifier<bool?>(null);
  final _mobilePlaybackRaised = ValueNotifier<bool?>(null);
  Listenable? _mobileDockVisibilitySource;
  Listenable? _mobileDockVisibilityListenable;
  bool get _isMobilePlaybackExpanded => _mobilePlaybackExpanded.value ?? false;
  bool get _isMobilePlaybackRaised => _mobilePlaybackRaised.value ?? false;
  late final ValueNotifier<int> _activePageIndex;
  late final ValueNotifier<double?> _pageDragPosition;
  final Object _pageSwitchInteraction = Object();
  final Object _foregroundInteraction = Object();
  int _foregroundInteractionGeneration = 0;
  final GlobalKey _mobilePlaybackGeometryKey = GlobalKey();
  final GlobalKey _desktopPlaybackGeometryKey = GlobalKey();
  final _mainMenuOverlayKey = GlobalKey<OverlayState>();
  int _pageSwitchCoordinatorGeneration = 0;
  int _pendingPageSwitchRequest = 0;

  Offset _menuIconCollapseOffset(
    MainDestinationType source,
    MainDestinationType target,
  ) => _menuIconCenters[target.index] - _menuIconCenters[source.index];

  bool _mobilePlaybackRectQueued = false;

  void _reportMobilePlaybackCoverRect() {
    final geometry = widget.playbackDockGeometry;
    if (geometry == null || _mobilePlaybackRectQueued) return;
    _mobilePlaybackRectQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mobilePlaybackRectQueued = false;
      if (!mounted) return;
      final box =
          _mobilePlaybackGeometryKey.currentContext?.findRenderObject()
              as RenderBox?;
      if (box == null || !box.hasSize) return;
      final isClassic = AppDesignTokens.of(context).isClassicMenuBarStyle;
      final origin = unshiftedPageGlobalOrigin(box);
      if (isClassic) {
        geometry.updateMainGeometry(
          coverRect: origin + const Offset(12, 6) & const Size.square(40),
          dockRect: origin & box.size,
          dockRaised: true,
        );
        return;
      }
      const inset = 4.0;
      final coverHeight = box.size.height - inset * 2;
      geometry.updateMainGeometry(
        coverRect:
            origin + const Offset(inset, inset) & Size.square(coverHeight),
        dockRect: origin & box.size,
        dockCollapsed: !_isMobilePlaybackExpanded && !_isMobilePlaybackRaised,
        dockRaised: _isMobilePlaybackRaised,
      );
    });
  }

  bool _desktopPlaybackRectQueued = false;
  ({bool dockCollapsed, double dockAreaWidth, double expandedDockWidth})?
  _pendingDesktopPlaybackRect;

  void _reportDesktopPlaybackRect({
    required bool dockCollapsed,
    required double dockAreaWidth,
    required double expandedDockWidth,
  }) {
    final geometry = widget.playbackDockGeometry;
    if (geometry == null) return;
    _pendingDesktopPlaybackRect = (
      dockCollapsed: dockCollapsed,
      dockAreaWidth: dockAreaWidth,
      expandedDockWidth: expandedDockWidth,
    );
    if (_desktopPlaybackRectQueued) return;
    _desktopPlaybackRectQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _desktopPlaybackRectQueued = false;
      final args = _pendingDesktopPlaybackRect;
      _pendingDesktopPlaybackRect = null;
      if (!mounted || args == null) return;
      final box =
          _desktopPlaybackGeometryKey.currentContext?.findRenderObject()
              as RenderBox?;
      if (box == null || !box.hasSize) return;
      final origin = unshiftedPageGlobalOrigin(box);
      final landscape =
          defaultTargetPlatform == TargetPlatform.windows ||
          MediaQuery.orientationOf(context) == Orientation.landscape;
      if (landscape) {
        final dock = origin & box.size;
        geometry.updateMainGeometry(
          coverRect: landscapePlaybackCoverRect(dock),
          dockRect: dock,
        );
        return;
      }
      const inset = 4.0;
      final collapsedLeadingInset = args.dockCollapsed
          ? (args.dockAreaWidth - box.size.width) / 2
          : 0.0;
      final expandedOrigin = args.dockCollapsed
          ? origin - Offset(collapsedLeadingInset, 0)
          : origin;
      geometry.updateMainGeometry(
        coverRect:
            origin + const Offset(inset, inset) &
            Size.square(box.size.height - inset * 2),
        dockRect: origin & box.size,
        expandedDockRect:
            expandedOrigin & Size(args.expandedDockWidth, box.size.height),
        dockCollapsed: args.dockCollapsed,
      );
    });
  }

  bool _backgroundPlaybackPromptShownThisLaunch = false;
  bool _backgroundPlaybackPromptQueued = false;
  bool _autoUpdateCheckQueued = false;
  final PermissionActionController _permissionActionController =
      PermissionActionController();
  late final AppUpdateFlow _updateFlow;
  late final SubtitleOverlayController _subtitleOverlay;

  bool _isDataReady = false;
  Timer? _metricsRecoveryTimer;
  Timer? _metricsWarmupTimer;
  Size? _lastRecoveredViewSize;
  Size? _desktopResizeShellSize;
  ValueListenable<bool>? _windowResizingListenable;
  Timer? _desktopResizeReleaseTimer;
  FlutterView? _observedView;
  bool _appInForeground = true;
  Timer? _sleepModeAutoEntryTimer;
  bool _sleepModeAutoEntryTriggeredThisRun = false;
  SleepModeAutoTrigger? _lastSleepModeTrigger;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appInForeground =
        lifecycle != AppLifecycleState.hidden &&
        lifecycle != AppLifecycleState.paused;
    if (_appInForeground) {
      _protectForegroundFrame();
    } else {
      unawaited(
        ref
            .read(audioRuntimeCoordinatorProvider)
            .enterBackground(keepListening: _shouldKeepBackgroundEventStream()),
      );
    }
    _subtitleOverlay = ref.read(subtitleOverlayControllerProvider);
    _subtitleOverlay.setDisplayMode(
      ref.read(subtitleSettingsProvider).displayMode,
    );
    _subtitleOverlay.attachRuntime(
      enabled: () =>
          mounted &&
          ref.read(coreRuntimeReadyProvider) &&
          shouldRunGlobalSubtitleOverlay(appInForeground: _appInForeground),
      targets: () => ref.read(globalSubtitleOverlayProvider).targets,
      subtitles: () => ref.read(playbackSubtitleServiceProvider),
      style: _globalSubtitleStyle,
    );
    ref.listenManual(globalSubtitleOverlayProvider, (_, _) {
      _subtitleOverlay.requestRuntimeSync();
    });
    ref.listenManual<SubtitleSettingsState>(subtitleSettingsProvider, (
      previous,
      next,
    ) {
      if (previous?.displayMode != next.displayMode) {
        _subtitleOverlay.setDisplayMode(next.displayMode);
      }
      _subtitleOverlay.requestRuntimeSync();
    });
    ref.listenManual<AsyncValue<AppLanguageState>>(appLanguageStateProvider, (
      _,
      _,
    ) {
      _subtitleOverlay.requestRuntimeSync();
    });
    _updateFlow = AppUpdateFlow(
      permissionController: _permissionActionController,
      languageProvider: ref.read(appLanguageProviderInstanceProvider),
      updateService: ref.read(appUpdateServiceProvider),
    );
    _activePageIndex = ValueNotifier<int>(0);
    _pageDragPosition = ValueNotifier<double?>(null);
    if (defaultTargetPlatform == TargetPlatform.windows) {
      final resizing = ref.read(windowsWindowControlsProvider).resizing;
      _windowResizingListenable = resizing;
      resizing.addListener(_handleWindowResizingChanged);
    }
    final initialEffects = AppInteractionEffects.forPlatform(
      defaultTargetPlatform,
    );
    _sidebarExpandController = AnimationController(
      vsync: this,
      duration: initialEffects.navigationExpandDuration,
      reverseDuration: initialEffects.navigationCollapseDuration,
      value: _isMenuCollapsed ? 0.0 : 1.0,
    );
    _sidebarExpandCurve = CurvedAnimation(
      parent: _sidebarExpandController,
      curve: defaultTargetPlatform == TargetPlatform.windows
          ? initialEffects.overlayCurve
          : kAppSpringCurve,
      reverseCurve: initialEffects.overlayReverseCurve,
    );
    _landscapeSidebarWidthTween = Tween<double>(
      begin: DesktopMainNavigation.landscapeCollapsedWidth,
      end: DesktopMainNavigation.landscapeExpandedWidthFor(
        defaultTargetPlatform,
      ),
    );
    _landscapeSidebarWidth = _landscapeSidebarWidthTween.animate(
      _sidebarExpandCurve,
    );
    ref.listenManual(_mainDestinationsProvider, (previous, next) {
      if (!_isDataReady || previous == null) return;
      final active = previous[_activePageIndex.value].type;
      final index = next.indexWhere(
        (destination) => destination.type == active,
      );
      if (index >= 0) {
        _activePageIndex.value = index;
        return;
      }
      _activePageIndex.value = next.indexWhere(
        (destination) => destination.type == MainDestinationType.playlist,
      );
      ref.read(browsePageStateStoreProvider).update('main', {
        'destination': MainDestinationType.playlist.name,
      });
    });
    ref.listenManual<bool>(
      mainOverlayUiProvider.select((state) => state.startupReady),
      (_, startupReady) => _handleStartupReadyChanged(startupReady),
      fireImmediately: true,
    );
    ref.listenManual<bool>(
      mainOverlayUiProvider.select((state) => state.hasPlayingSession),
      (_, hasPlayingSession) => _handlePlayingSessionChanged(hasPlayingSession),
      fireImmediately: true,
    );
    ref.listenManual<bool>(coreRuntimeReadyProvider, (_, ready) {
      if (!ready) return;
      _handlePlayingSessionChanged(
        ref.read(mainOverlayUiProvider).hasPlayingSession,
      );
      _evaluateSleepModeAutoTrigger();
      _queueAutoUpdateCheckIfReady();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _subtitleOverlay.requestRuntimeSync();
      });
    }, fireImmediately: true);
    if (defaultTargetPlatform != TargetPlatform.windows) {
      ref.listenManual<bool>(
        mainOverlayUiProvider.select((state) => state.hasPlayingAudioSession),
        (_, _) => _evaluateSleepModeAutoTrigger(),
        fireImmediately: true,
      );
    }
    if (defaultTargetPlatform != TargetPlatform.windows) {
      ref.listenManual<SleepModeAutoTrigger>(
        settingsStateProvider.select(
          (value) =>
              value.value?.sleepModeAutoTrigger ?? SleepModeAutoTrigger.manual,
        ),
        (_, _) => _evaluateSleepModeAutoTrigger(),
        fireImmediately: true,
      );
      ref.listenManual<bool>(
        timerStateProvider.select((state) => state.value?.active ?? false),
        (_, _) => _evaluateSleepModeAutoTrigger(),
        fireImmediately: true,
      );
    }
    ref.listenManual<bool>(
      settingsStateProvider.select(
        (value) => value.value?.autoCheckUpdates ?? false,
      ),
      (_, _) => _queueAutoUpdateCheckIfReady(),
      fireImmediately: true,
    );
    if (AppPreferences.isInitialized) {
      final collapsed =
          AppPreferences.getBoolSync('desktop_menu_collapsed') ?? false;
      if (collapsed != _isMenuCollapsed) {
        _isMenuCollapsed = collapsed;
        _syncSidebarExpand(animate: false);
      }
      final expanded =
          _mobilePlaybackExpanded.value ??
          AppPreferences.getBoolSync(_mobilePlaybackExpandedKey) ??
          false;
      if (expanded != _isMobilePlaybackExpanded) {
        _mobilePlaybackExpanded.value = expanded;
      }
      _mobilePlaybackRaised.value ??= AppPreferences.getBoolSync(
        _mobilePlaybackRaisedKey,
      );
    } else {
      AppPreferences.getBool('desktop_menu_collapsed').then((collapsed) {
        final next = collapsed ?? false;
        if (mounted && next != _isMenuCollapsed) {
          setState(() {
            _isMenuCollapsed = next;
          });
          _syncSidebarExpand(animate: false);
        }
      });
      Future.wait([
        AppPreferences.getBool(_mobilePlaybackExpandedKey),
        AppPreferences.getBool(_mobilePlaybackRaisedKey),
      ]).then((values) {
        if (!mounted) return;
        final expanded = _mobilePlaybackExpanded.value ?? values[0] ?? false;
        if (expanded != _isMobilePlaybackExpanded) {
          _mobilePlaybackExpanded.value = expanded;
        }
        _mobilePlaybackRaised.value ??= values[1];
      });
    }
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _rememberCurrentViewMetrics();
      final warmup = ref.read(audioUiWarmupCoordinatorProvider);
      if (ref.read(coreRuntimeReadyProvider)) {
        _subtitleOverlay.requestRuntimeSync();
      }
      Future.delayed(const Duration(milliseconds: 750), () {
        if (!mounted || !_appInForeground) return;
        warmup.schedule(isPlaybackPage: _isPlaybackPage, immediate: true);
      });
    });
  }

  void _syncSidebarExpand({required bool animate}) {
    final expanded = _sidebarForcedCollapsed
        ? _overlayDrawerExpanded
        : !_isMenuCollapsed;
    final target = expanded ? 1.0 : 0.0;
    if (!animate || _sidebarDisableAnimations) {
      if (_sidebarExpandController.value != target ||
          _sidebarExpandController.isAnimating) {
        _sidebarExpandController.value = target;
      }
      return;
    }
    if (_sidebarExpandController.value != target ||
        _sidebarExpandController.isAnimating) {
      _sidebarExpandController.animateTo(target);
    }
  }

  void _syncSidebarLayoutState({bool? disableAnimations}) {
    if (disableAnimations != null) {
      _sidebarDisableAnimations = disableAnimations;
    }
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    final orientation = isWindows ? Orientation.landscape : _mediaOrientation;
    final width = (_desktopResizeShellSize ?? _layoutViewSize()).width;
    final isDesktop =
        isWindows ||
        orientation == Orientation.landscape ||
        width >= _desktopBreakpoint;
    final isLandscape = isWindows || orientation == Orientation.landscape;
    final navigationLayout = (isDesktop, isLandscape);
    final layoutChanged =
        _previousNavigationLayout != null &&
        _previousNavigationLayout != navigationLayout;
    _previousNavigationLayout = navigationLayout;
    final detailOpen = _observedDetailOpenListenable?.value ?? false;
    final forcedCollapsed =
        isLandscape &&
        ((!isWindows && width > 0 && width < 760) ||
            (detailOpen && width < 1120));
    final forcedChanged = forcedCollapsed != _sidebarForcedCollapsed;
    _sidebarForcedCollapsed = forcedCollapsed;
    if ((layoutChanged || !forcedCollapsed) && _overlayDrawerExpanded) {
      _overlayDrawerExpanded = false;
    }
    if (layoutChanged || forcedChanged || _sidebarDisableAnimations) {
      _syncSidebarExpand(animate: false);
    }
  }

  void _handleWindowResizingChanged() {
    if (_windowResizingListenable!.value) {
      _desktopResizeReleaseTimer?.cancel();
      _desktopResizeReleaseTimer = null;
      _metricsRecoveryTimer?.cancel();
      _metricsRecoveryTimer = null;
      _metricsWarmupTimer?.cancel();
      _metricsWarmupTimer = null;
      // Freeze only shell decisions. Pane and dock constraints stay live.
      // The native notification arrives before the first WM_SIZE, so capture
      // the stable geometry once and rebuild immediately at that boundary.
      final size = _layoutViewSize();
      if (_desktopResizeShellSize != size) {
        _desktopResizeShellSize = size;
        if (mounted) setState(() {});
      }
      return;
    }
    // WM_EXITSIZEMOVE can precede the final WM_SIZE delivery. Keep the shell
    // frozen for one frame so the release rebuild consumes final metrics once.
    _desktopResizeReleaseTimer?.cancel();
    _desktopResizeReleaseTimer = Timer(const Duration(milliseconds: 24), () {
      if (!mounted) return;
      final previous = _desktopResizeShellSize;
      _desktopResizeShellSize = null;
      _desktopResizeReleaseTimer = null;
      if (previous != null) {
        _syncSidebarLayoutState();
        setState(() {});
      }
      _recoverAfterMetricsChange();
    });
  }

  void _handleDetailPaneOpenChanged() {
    if (!mounted) return;
    _syncSidebarLayoutState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final platform = Theme.of(context).platform;
    final effects = AppInteractionEffects.of(context);
    _sidebarExpandController
      ..duration = effects.navigationExpandDuration
      ..reverseDuration = effects.navigationCollapseDuration;
    _sidebarExpandCurve
      ..curve = platform == TargetPlatform.windows
          ? effects.overlayCurve
          : kAppSpringCurve
      ..reverseCurve = effects.overlayReverseCurve;
    _landscapeSidebarWidthTween.end =
        DesktopMainNavigation.landscapeExpandedWidthFor(platform);
    _observedView = View.maybeOf(context);
    final detailOpenListenable = WorkDetailNavigationScope.maybeOf(
      context,
    )?.isOpenListenable;
    if (!identical(_observedDetailOpenListenable, detailOpenListenable)) {
      _observedDetailOpenListenable?.removeListener(
        _handleDetailPaneOpenChanged,
      );
      _observedDetailOpenListenable = detailOpenListenable;
      _observedDetailOpenListenable?.addListener(_handleDetailPaneOpenChanged);
    }
    if (defaultTargetPlatform != TargetPlatform.windows) {
      _mediaOrientation = MediaQuery.orientationOf(context);
    }
    _syncSidebarLayoutState(
      disableAnimations: MediaQuery.disableAnimationsOf(context),
    );
  }

  void _handleStartupReadyChanged(bool startupReady) {
    if (!mounted || !startupReady) return;
    if (!_isDataReady) {
      final settings =
          ref.read(settingsStateProvider).value ??
          ref.read(settingsRepositoryProvider).slice.state;
      final showLocal = settings.showLocalLibrary;
      final showAsmr = settings.showAsmrOne;
      final destinations = _currentDestinations();
      final startupPage = settings.startupPage;
      final targetType = switch (startupPage) {
        StartupPage.library =>
          showLocal
              ? MainDestinationType.library
              : (showAsmr
                    ? MainDestinationType.asmrOne
                    : MainDestinationType.playlist),
        StartupPage.asmrOne =>
          showAsmr
              ? MainDestinationType.asmrOne
              : (showLocal
                    ? MainDestinationType.library
                    : MainDestinationType.playlist),
        StartupPage.playlist => MainDestinationType.playlist,
        StartupPage.my =>
          settings.showMyPage
              ? MainDestinationType.my
              : MainDestinationType.playlist,
        StartupPage.settings => MainDestinationType.settings,
      };
      final savedDestination = ref
          .read(browsePageStateStoreProvider)
          .stateFor('main')['destination'];
      final restoredIndex = destinations.indexWhere(
        (d) => d.type.name == savedDestination,
      );
      final startupIndex = restoredIndex >= 0
          ? restoredIndex
          : destinations.indexWhere((d) => d.type == targetType);
      _activePageIndex.value = startupIndex >= 0 ? startupIndex : 0;
      setState(() => _isDataReady = true);
    }
    _queueAutoUpdateCheckIfReady();
  }

  void _handlePlayingSessionChanged(bool hasPlayingSession) {
    if (!mounted || !ref.read(coreRuntimeReadyProvider)) return;
    if (defaultTargetPlatform == TargetPlatform.android &&
        hasPlayingSession &&
        !_backgroundPlaybackPromptShownThisLaunch &&
        !_backgroundPlaybackPromptQueued) {
      _backgroundPlaybackPromptQueued = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_maybePromptForBackgroundPlaybackReliability());
      });
    }
  }

  void _evaluateSleepModeAutoTrigger() {
    if (!mounted ||
        defaultTargetPlatform == TargetPlatform.windows ||
        !ref.read(coreRuntimeReadyProvider)) {
      return;
    }
    if (!_appInForeground) {
      _sleepModeAutoEntryTimer?.cancel();
      _sleepModeAutoEntryTimer = null;
      return;
    }
    final settings = ref.read(settingsStateProvider).value;
    final trigger =
        settings?.sleepModeAutoTrigger ?? SleepModeAutoTrigger.manual;
    if (_lastSleepModeTrigger != trigger) {
      _sleepModeAutoEntryTimer?.cancel();
      _sleepModeAutoEntryTimer = null;
      _sleepModeAutoEntryTriggeredThisRun = false;
      _lastSleepModeTrigger = trigger;
    }

    final hasPlaying = ref.read(mainOverlayUiProvider).hasPlayingAudioSession;
    final timerActive =
        ref.read(timerStateProvider).value?.active ??
        ref.read(timerFacadeProvider).state.active;

    final shouldRun = switch (trigger) {
      SleepModeAutoTrigger.manual => false,
      SleepModeAutoTrigger.afterPlayback5min => hasPlaying,
      SleepModeAutoTrigger.afterCountdown5min => timerActive && hasPlaying,
    };

    if (!shouldRun) {
      _sleepModeAutoEntryTimer?.cancel();
      _sleepModeAutoEntryTimer = null;
      _sleepModeAutoEntryTriggeredThisRun = false;
      return;
    }

    if (_sleepModeAutoEntryTriggeredThisRun ||
        BedtimeCanvasPage.isCanvasActive) {
      return;
    }

    _sleepModeAutoEntryTimer ??= Timer(
      MainScreen.sleepModeAutoTriggerDelay,
      _onSleepModeAutoEntryTimerFired,
    );
  }

  void _onSleepModeAutoEntryTimerFired() {
    _sleepModeAutoEntryTimer = null;
    if (!mounted ||
        defaultTargetPlatform == TargetPlatform.windows ||
        !_appInForeground) {
      return;
    }
    final settings = ref.read(settingsStateProvider).value;
    final trigger =
        settings?.sleepModeAutoTrigger ?? SleepModeAutoTrigger.manual;
    final hasPlaying = ref.read(mainOverlayUiProvider).hasPlayingAudioSession;
    final timerActive =
        ref.read(timerStateProvider).value?.active ??
        ref.read(timerFacadeProvider).state.active;

    final conditionMet = switch (trigger) {
      SleepModeAutoTrigger.manual => false,
      SleepModeAutoTrigger.afterPlayback5min => hasPlaying,
      SleepModeAutoTrigger.afterCountdown5min => timerActive && hasPlaying,
    };

    if (!conditionMet) return;
    _sleepModeAutoEntryTriggeredThisRun = true;
    if (BedtimeCanvasPage.isCanvasActive) return;
    unawaited(BedtimeCanvasPage.open(context));
  }

  void _queueAutoUpdateCheckIfReady() {
    if (!mounted || _autoUpdateCheckQueued) return;
    final autoCheckUpdates =
        ref.read(settingsStateProvider).value?.autoCheckUpdates ?? false;
    if (!autoCheckUpdates || !ref.read(coreRuntimeReadyProvider)) {
      return;
    }
    _autoUpdateCheckQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_checkForUpdatesOnLaunch());
    });
  }

  void _openTimerFromPlaylist() {
    if (!mounted || !ref.read(coreRuntimeReadyProvider)) return;
    final timer =
        ref.read(timerStateProvider).value ??
        ref.read(timerFacadeProvider).state;
    final timerState = _TimerPresentation(
      duration: timer.duration,
      remaining: timer.remaining,
      active: timer.active,
      mode: timer.mode,
    );
    _openTimerSettingsPage(context, timerState);
  }

  void _dismissOverlayDrawer() {
    if (!_overlayDrawerExpanded) return;
    setState(() => _overlayDrawerExpanded = false);
    _syncSidebarExpand(animate: true);
  }

  void _toggleMenuCollapsed() {
    // Rail destination spacing stays fixed during extension; sample it once.
    for (final destination in MainDestinationType.values) {
      final box =
          _menuIconKeys[destination.index].currentContext?.findRenderObject()
              as RenderBox?;
      if (box != null && box.hasSize) {
        _menuIconCenters[destination.index] = box.localToGlobal(
          box.size.center(Offset.zero),
        );
      }
    }
    if (_sidebarForcedCollapsed) {
      setState(() {
        _overlayDrawerExpanded = !_overlayDrawerExpanded;
      });
      _syncSidebarExpand(animate: true);
      return;
    }
    setState(() {
      _isMenuCollapsed = !_isMenuCollapsed;
    });
    _syncSidebarExpand(animate: true);
    unawaited(
      AppPreferences.setBool('desktop_menu_collapsed', _isMenuCollapsed),
    );
  }

  void _showMobilePlayback() {
    if (_isMobilePlaybackExpanded) return;
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    _mobilePlaybackExpanded.value = true;
    unawaited(AppPreferences.setBool(_mobilePlaybackExpandedKey, true));
  }

  void _toggleMobilePlaybackRow() {
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    final raised = !_isMobilePlaybackRaised;
    _mobilePlaybackRaised.value = raised;
    unawaited(AppPreferences.setBool(_mobilePlaybackRaisedKey, raised));
  }

  void _showMobileDestinations() {
    if (!_isMobilePlaybackExpanded) return;
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    _mobilePlaybackExpanded.value = false;
    unawaited(AppPreferences.setBool(_mobilePlaybackExpandedKey, false));
  }

  Future<void> _checkForUpdatesOnLaunch() async {
    if (!mounted) return;
    await _updateFlow.checkAndPresent(
      context: context,
      operations: ref.read(uiOperationServiceProvider),
      automatic: true,
    );
  }

  @override
  void dispose() {
    _pageSwitchCoordinatorGeneration++;
    UiInteractionCoordinator.instance.cancelNavigation(_pageSwitchInteraction);
    _cancelForegroundProtection();
    _sleepModeAutoEntryTimer?.cancel();
    _sleepModeAutoEntryTimer = null;
    _metricsRecoveryTimer?.cancel();
    _metricsWarmupTimer?.cancel();
    _desktopResizeReleaseTimer?.cancel();
    _windowResizingListenable?.removeListener(_handleWindowResizingChanged);
    unawaited(_subtitleOverlay.detachRuntime());
    _observedDetailOpenListenable?.removeListener(_handleDetailPaneOpenChanged);
    _observedDetailOpenListenable = null;
    _sidebarExpandCurve.dispose();
    _sidebarExpandController.dispose();
    _detailWidthPreference.dispose();
    _permissionActionController.dispose();
    _pageDragPosition.dispose();
    _mobilePlaybackExpanded.dispose();
    _mobilePlaybackRaised.dispose();
    _activePageIndex.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (defaultTargetPlatform == TargetPlatform.windows &&
        windowsFloatingPlayerControls.floatingPlayer.value) {
      _metricsRecoveryTimer?.cancel();
      _metricsWarmupTimer?.cancel();
      return;
    }
    if ((_windowResizingListenable?.value ?? false) ||
        (_isKeyboardVisible &&
            !_hasSizeOrOrientationChangeDuringKeyboard(
              _currentLogicalViewSize(),
            ))) {
      _metricsRecoveryTimer?.cancel();
      _metricsWarmupTimer?.cancel();
      return;
    }
    _metricsRecoveryTimer?.cancel();
    _metricsRecoveryTimer = Timer(
      const Duration(milliseconds: 16),
      _recoverAfterMetricsChange,
    );
  }

  bool _hasSizeOrOrientationChangeDuringKeyboard(Size current) {
    if (current.width <= 0 || current.height <= 0) return false;
    final previous = _lastRecoveredViewSize;
    if (previous == null) return true;
    final widthChanged = (previous.width - current.width).abs() > 0.5;
    final orientationChanged =
        (previous.width > previous.height) != (current.width > current.height);
    return widthChanged || orientationChanged;
  }

  (bool isTiny, bool isNarrowSplit) _windowsBreakpoints(Size size) => (
    !AppShellMetrics.supportsShellChrome(size),
    size.width < 1120,
  );

  Size _currentLogicalViewSize() {
    final view = _observedView;
    if (view != null &&
        view.physicalSize.width > 0 &&
        view.physicalSize.height > 0 &&
        view.devicePixelRatio > 0) {
      return view.physicalSize / view.devicePixelRatio;
    }
    return Size.zero;
  }

  double _currentLogicalKeyboardInset() {
    final view = _observedView;
    if (view != null && view.devicePixelRatio > 0) {
      return view.viewInsets.bottom / view.devicePixelRatio;
    }
    return 0;
  }

  bool get _isKeyboardVisible => _currentLogicalKeyboardInset() > 0.5;

  Size _layoutViewSize() {
    final current = _currentLogicalViewSize();
    if ((current.width <= 0 || current.height <= 0) &&
        _lastRecoveredViewSize != null) {
      return _lastRecoveredViewSize!;
    }
    if (_isKeyboardVisible &&
        _lastRecoveredViewSize != null &&
        !_hasSizeOrOrientationChangeDuringKeyboard(current)) {
      return Size(current.width, _lastRecoveredViewSize!.height);
    }
    return current;
  }

  void _rememberCurrentViewMetrics() {
    _lastRecoveredViewSize = _currentLogicalViewSize();
  }

  bool _hasRecoverableViewMetricChange() {
    final size = _currentLogicalViewSize();
    if (size.width <= 0 || size.height <= 0) return false;
    if (_isKeyboardVisible &&
        !_hasSizeOrOrientationChangeDuringKeyboard(size)) {
      return false;
    }

    final previousSize = _lastRecoveredViewSize;

    _lastRecoveredViewSize = size;

    if (previousSize == null) {
      return false;
    }

    return (previousSize.width - size.width).abs() > 0.5 ||
        (previousSize.height - size.height).abs() > 0.5;
  }

  void _recoverAfterMetricsChange() {
    if (!mounted) return;
    if (defaultTargetPlatform == TargetPlatform.windows &&
        windowsFloatingPlayerControls.floatingPlayer.value) {
      _metricsRecoveryTimer?.cancel();
      _metricsWarmupTimer?.cancel();
      return;
    }

    final previousSize = _lastRecoveredViewSize;
    if (!_hasRecoverableViewMetricChange()) {
      return;
    }

    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    final shouldRebuildShell =
        !isWindows ||
        previousSize == null ||
        _windowsBreakpoints(previousSize) !=
            _windowsBreakpoints(_lastRecoveredViewSize!);
    if (shouldRebuildShell && _desktopResizeShellSize == null) {
      _syncSidebarLayoutState();
      // Refresh the responsive chrome after the platform view settles. The
      // persistent page stack keeps each tab's State mounted during this rebuild.
      setState(() {});
    }

    _metricsWarmupTimer?.cancel();
    if (isWindows) {
      _metricsWarmupTimer = Timer(const Duration(milliseconds: 180), () {
        if (!mounted || !_appInForeground) return;
        ref
            .read(audioUiWarmupCoordinatorProvider)
            .schedule(isPlaybackPage: _isPlaybackPage, immediate: true);
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref
            .read(audioUiWarmupCoordinatorProvider)
            .schedule(isPlaybackPage: _isPlaybackPage, immediate: true);
      });
    }
  }

  SubtitleOverlayRuntimeStyle _globalSubtitleStyle() {
    final settings = ref.read(subtitleSettingsProvider);
    final backgroundColor = (settings.backgroundColor ?? Colors.black)
        .withValues(alpha: settings.backgroundOpacity);
    final textColor = settings.fontColor ?? Colors.white;
    String colorValue(Color color) =>
        '#${color.toARGB32().toRadixString(16).padLeft(8, '0')}';
    return (
      fontSize: settings.fontSize,
      backgroundColor: colorValue(backgroundColor),
      textColor: colorValue(textColor),
      backgroundOpacity: settings.backgroundOpacity,
      fontFamily: settings.fontFamily,
      borderDepth: settings.borderDepth,
      language: ref
          .read(appLanguageProviderInstanceProvider)
          .locale
          .languageCode,
    );
  }

  @override
  void didHaveMemoryPressure() {
    unawaited(ref.read(audioRuntimeCoordinatorProvider).handleMemoryPressure());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      _appInForeground = false;
      _cancelForegroundProtection();
      unawaited(ref.read(audioRuntimeCoordinatorProvider).dispose());
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _appInForeground = false;
      _evaluateSleepModeAutoTrigger();
      _cancelForegroundProtection();
      unawaited(
        ref
            .read(audioRuntimeCoordinatorProvider)
            .enterBackground(keepListening: _shouldKeepBackgroundEventStream()),
      );
      _subtitleOverlay.requestRuntimeSync();
      return;
    }
    if (state != AppLifecycleState.resumed) {
      return;
    }
    _appInForeground = true;
    _evaluateSleepModeAutoTrigger();
    _protectForegroundFrame(reconcileRuntime: true);
    if (shouldRunGlobalSubtitleOverlay(appInForeground: _appInForeground)) {
      _subtitleOverlay.requestRuntimeSync();
    } else if (_subtitleOverlay.hasActiveOrPendingRuntime) {
      unawaited(_subtitleOverlay.stopRuntime(immediate: true));
    }
    unawaited(_permissionActionController.handleAppResumed());
  }

  bool _shouldKeepBackgroundEventStream() {
    // On Android, NativePlaybackService owns playback, notifications, and
    // recovery natively. Enabled subtitle sessions need events to follow
    // resumes and track changes even while the overlay is hidden.
    if (defaultTargetPlatform != TargetPlatform.android) return true;
    return ref.read(globalSubtitleOverlayProvider).hasEnabledSessions;
  }

  void _protectForegroundFrame({bool reconcileRuntime = false}) {
    final generation = ++_foregroundInteractionGeneration;
    final interaction = UiInteractionCoordinator.instance;
    interaction.beginInteraction(
      _foregroundInteraction,
      deferVisualUpdates: true,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_appInForeground ||
          generation != _foregroundInteractionGeneration) {
        return;
      }
      // The restored frame has already been drawn; release immediately instead
      // of stalling visual commits and cover loads behind the scroll idle delay.
      interaction.cancelInteraction(_foregroundInteraction);
      if (reconcileRuntime) {
        // Let Flutter build the restored frame before requesting native state.
        unawaited(_reconcileForegroundRuntime(generation));
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _reconcileForegroundRuntime(int generation) async {
    await ref.read(audioRuntimeCoordinatorProvider).resumeForeground();
    if (!mounted || generation != _foregroundInteractionGeneration) return;
    ref
        .read(audioUiWarmupCoordinatorProvider)
        .schedule(isPlaybackPage: _isPlaybackPage, immediate: true);
  }

  void _cancelForegroundProtection() {
    _foregroundInteractionGeneration++;
    UiInteractionCoordinator.instance.cancelInteraction(_foregroundInteraction);
  }

  bool _shouldIgnoreShellTabShortcut() {
    final detailNavigation = WorkDetailNavigationScope.maybeOf(context);
    if (detailNavigation?.menuDismiss.value != null) return true;
    if (detailNavigation?.hasPopupRoute == true) return true;
    if (ModalRoute.of(context)?.isCurrent == false) return true;
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext != null) {
      if (focusContext.findAncestorStateOfType<EditableTextState>() != null) {
        return true;
      }
      final modalRoute = ModalRoute.of(focusContext);
      if (modalRoute != null && modalRoute is! PageRoute<dynamic>) {
        return true;
      }
    }
    return false;
  }

  void _switchPage(int index) {
    final destinations = _currentDestinations();
    if (index < 0 ||
        index >= destinations.length ||
        !UiInteractionCoordinator.instance.navigationInputAllowed.value) {
      return;
    }
    if (_overlayDrawerExpanded) {
      setState(() => _overlayDrawerExpanded = false);
      _syncSidebarExpand(animate: true);
    }
    if (index == _activePageIndex.value) {
      unawaited(
        AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
      );
      ref.read(mainScreenControllerProvider).requestScrollToTop(index);
      return;
    }

    final detailNavigation = _previousNavigationLayout?.$2 == true
        ? WorkDetailNavigationScope.maybeOf(context)
        : null;
    if (detailNavigation?.topGuardedContentRoute != null) {
      final request = ++_pendingPageSwitchRequest;
      unawaited(
        _switchPageAfterGuardedContentPop(index, detailNavigation!, request),
      );
      return;
    }

    _pendingPageSwitchRequest++;
    _commitSwitchPage(index, destinations, detailNavigation);
  }

  Future<void> _switchPageAfterGuardedContentPop(
    int index,
    WorkDetailNavigation detailNavigation,
    int request,
  ) async {
    final resolved = await detailNavigation.resolveGuardedContentBeforeReset();
    if (!mounted || !resolved || request != _pendingPageSwitchRequest) return;
    if (detailNavigation.topGuardedContentRoute != null) {
      await _switchPageAfterGuardedContentPop(index, detailNavigation, request);
      return;
    }
    final destinations = _currentDestinations();
    if (index < 0 || index >= destinations.length) return;
    if (index == _activePageIndex.value) return;
    _commitSwitchPage(index, destinations, detailNavigation);
  }

  void _commitSwitchPage(
    int index,
    List<MainDestination> destinations,
    WorkDetailNavigation? detailNavigation,
  ) {
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    ref
        .read(mainScreenControllerProvider)
        .requestStopScroll(_activePageIndex.value);

    final coordinator = UiInteractionCoordinator.instance;
    coordinator.beginNavigation(_pageSwitchInteraction, lockInput: false);
    _pageSwitchCoordinatorGeneration = coordinator.beginGeneration();
    detailNavigation?.resetContent();
    _activePageIndex.value = index;
    final destination = destinations[index].type;
    ref.read(browsePageStateStoreProvider).update('main', {
      'destination': destination.name,
    });
    if (destination == MainDestinationType.asmrOne) {
      unawaited(_showAsmrOnlineNoticeOnce());
    }
  }

  void _cycleNavigationPage(bool backwards) {
    final count = _currentDestinations().length;
    _switchPage((_activePageIndex.value + (backwards ? -1 : 1)) % count);
  }

  List<MainDestination> _currentDestinations() =>
      ref.read(_mainDestinationsProvider);

  void _openLocalLibrary() {
    final destinations = _currentDestinations();
    final localIndex = destinations.indexWhere(
      (d) => d.type == MainDestinationType.library,
    );
    if (localIndex >= 0) {
      _switchPage(localIndex);
      return;
    }
    final asmrIndex = destinations.indexWhere(
      (d) => d.type == MainDestinationType.asmrOne,
    );
    if (asmrIndex >= 0) {
      _switchPage(asmrIndex);
    }
  }

  Widget _buildMainPage(
    BuildContext context,
    int index,
    List<MainDestination> destinations, {
    required bool isLandscapeLayout,
  }) {
    if (index < 0 || index >= destinations.length) {
      return const SizedBox.shrink();
    }
    final dest = destinations[index];
    return switch (dest.type) {
      MainDestinationType.library => LibraryTab(
        key: const ValueKey<String>('audio_library_local_page'),
        tabIndex: index,
        activeTabIndexListenable: _activePageIndex,
        isLandscapeLayout: isLandscapeLayout,
      ),
      MainDestinationType.asmrOne => AsmrTab(
        key: const ValueKey<String>('audio_library_asmr_page'),
        tabIndex: index,
        activeTabIndexListenable: _activePageIndex,
        isLandscapeLayout: isLandscapeLayout,
      ),
      MainDestinationType.playlist => Consumer(
        builder: (context, ref, child) => IgnorePointer(
          ignoring: !ref.watch(coreRuntimeReadyProvider),
          child: child,
        ),
        child: PlaylistTab(
          tabIndex: index,
          onTimerTap: _openTimerFromPlaylist,
          onOpenLibrary: _openLocalLibrary,
          activeTabIndexListenable: _activePageIndex,
        ),
      ),
      MainDestinationType.my => MyPage(
        tabIndex: index,
        activeTabIndexListenable: _activePageIndex,
      ),
      MainDestinationType.settings => SettingsTab(tabIndex: index),
    };
  }

  void _handlePageTransitionCompleted(int index) {
    if (!mounted || _activePageIndex.value != index) return;
    final warmup = ref.read(audioUiWarmupCoordinatorProvider);
    final coordinator = UiInteractionCoordinator.instance;
    final generation = _pageSwitchCoordinatorGeneration;
    final isPlaybackPage = _isPlaybackPage;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _pageSwitchCoordinatorGeneration) return;
      coordinator.cancelNavigation(_pageSwitchInteraction);
      coordinator.scheduleAfterIdle(
        key: 'main_page_warmup_$index',
        generation: generation,
        priority: 0,
        task: () async {
          if (!mounted ||
              generation != _pageSwitchCoordinatorGeneration ||
              _activePageIndex.value != index) {
            return;
          }
          warmup.schedule(isPlaybackPage: isPlaybackPage, immediate: true);
        },
      );
    });
  }

  bool get _isPlaybackPage {
    final destinations = _currentDestinations();
    final index = _activePageIndex.value;
    return index >= 0 &&
        index < destinations.length &&
        destinations[index].type == MainDestinationType.playlist;
  }

  Future<void> _showAsmrOnlineNoticeOnce() async {
    const key = 'asmr_online_notice_seen_v1';
    if (await AppPreferences.getBool(key) == true) return;
    await AppPreferences.setBool(key, true);
    if (!mounted) return;
    showAppSnackBar(
      context,
      ProviderScope.containerOf(context, listen: false)
          .read(appLanguageProviderInstanceProvider)
          .tr('asmr_online_optional_notice'),
      icon: Icons.cloud_rounded,
      duration: const Duration(seconds: 4),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final brightness = Theme.of(context).brightness;
    final overlayStyle = brightness == Brightness.dark
        ? const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarDividerColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
            systemNavigationBarIconBrightness: Brightness.light,
            systemStatusBarContrastEnforced: false,
            systemNavigationBarContrastEnforced: false,
          )
        : const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarDividerColor: Colors.transparent,
            statusBarIconBrightness: Brightness.dark,
            statusBarBrightness: Brightness.light,
            systemNavigationBarIconBrightness: Brightness.dark,
            systemStatusBarContrastEnforced: false,
            systemNavigationBarContrastEnforced: false,
          );
    final layoutSize = _desktopResizeShellSize ?? _layoutViewSize();
    final width = layoutSize.width;
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    final orientation = isWindows
        ? Orientation.landscape
        : MediaQuery.orientationOf(context);
    final isLargeScreen = width >= _desktopBreakpoint;
    final isDesktop =
        isWindows || orientation == Orientation.landscape || isLargeScreen;
    final isLandscape = isWindows || orientation == Orientation.landscape;
    final sectionCorner = Radius.circular(
      AppDesignTokens.of(context).radiusSection,
    );
    final contentRadius = !isLandscape
        ? BorderRadius.zero
        : isWindows
        ? BorderRadius.only(topLeft: sectionCorner)
        : BorderRadius.all(sectionCorner);
    final detailNavigation = WorkDetailNavigationScope.maybeOf(context);
    final isTinyWindow = !AppShellMetrics.supportsShellChrome(
      Size(width, layoutSize.height),
    );
    final hasOverlaySessions =
        !isDesktop &&
        ref.watch(
          mainOverlayUiProvider.select(
            (state) => state.overlaySessions.isNotEmpty,
          ),
        );

    final content = ListenableBuilder(
      // Only landscape changes the main layout when a detail pane opens.
      // WorkDetailPane owns route visibility; portrait push/pop must retain
      // the main navigator and dock instead of rebuilding them at both ends.
      listenable: isLandscape
          ? (detailNavigation?.isOpenListenable ?? _emptyListenable)
          : _emptyListenable,
      builder: (context, _) {
        final splitContent = isLandscape && (detailNavigation?.isOpen ?? false);
        final forcedCollapsed =
            isLandscape &&
            ((!isWindows && width > 0 && width < 760) ||
                (splitContent && width < 1120));
        final menuCollapsed = forcedCollapsed
            ? !_overlayDrawerExpanded
            : _isMenuCollapsed;
        final sidebarWidth = isDesktop
            ? (isLandscape
                  ? ((_isMenuCollapsed || forcedCollapsed)
                        ? DesktopMainNavigation.landscapeCollapsedWidth
                        : DesktopMainNavigation.landscapeExpandedWidthFor(
                            Theme.of(context).platform,
                          ))
                  : (_isMenuCollapsed ? 92.0 : 292.0))
            : 0.0;
        final navigatorContent = _wrapMobileOverlayInset(
          isDesktop: isDesktop,
          hasOverlaySessions: hasOverlaySessions,
          menuDismiss: detailNavigation?.menuDismiss,
          child: Stack(
            fit: StackFit.expand,
            children: [
              _buildContentNavigator(
                context,
                isDesktop: isDesktop,
                isLandscapeLayout: isLandscape,
                isLargeScreen: isLargeScreen,
                hasOverlaySessions: hasOverlaySessions,
                tinyMode: isTinyWindow,
              ),
              Overlay(key: _mainMenuOverlayKey),
            ],
          ),
        );
        final tokens = AppDesignTokens.of(context);
        final cs = Theme.of(context).colorScheme;
        final mainContent = Column(
          children: [
            Expanded(child: navigatorContent),
            if (isLandscape) _buildLandscapePlaybackBar(),
          ],
        );
        final regionContent = ColoredBox(
          color: isLandscape
              ? landscapeNavigationBackground(cs)
              : Colors.transparent,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: isLandscape && tokens.pureBlack
                ? BoxDecoration(
                    borderRadius: contentRadius,
                    border: Border(
                      left: BorderSide(
                        color: appOverlayBorderColor(cs, tokens),
                      ),
                    ),
                  )
                : const BoxDecoration(),
            child: ClipRRect(
              key: const ValueKey('main_content_clip'),
              borderRadius: contentRadius,
              clipBehavior: isLandscape ? Clip.antiAlias : Clip.none,
              child: mainContent,
            ),
          ),
        );
        final bodyChild = Stack(
          fit: StackFit.expand,
          children: [
            _AmbientBackground(tinyMode: isTinyWindow),
            Column(
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (isLandscape)
                        ColoredBox(
                          color: landscapeNavigationBackground(
                            Theme.of(context).colorScheme,
                          ),
                        ),
                      Row(
                        // Paint the sidebar over the content when wide portrait
                        // animates past its snapped layout slot.
                        textDirection: TextDirection.rtl,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: Align(
                              alignment: Alignment.topLeft,
                              child: ValueListenableBuilder<double?>(
                                valueListenable: _detailWidthPreference,
                                child: regionContent,
                                builder: (context, detailFraction, contentChild) =>
                                    LayoutBuilder(
                                      builder: (context, constraints) {
                                        final contentWidth = splitContent
                                            ? WorkDetailPane.mainPaneWidthFor(
                                                constraints.maxWidth,
                                                detailFraction: detailFraction,
                                              )
                                            : constraints.maxWidth;
                                        return SizedBox(
                                          key: const ValueKey(
                                            'main_content_region',
                                          ),
                                          width: contentWidth,
                                          height: constraints.maxHeight,
                                          child: Builder(
                                            builder: (context) {
                                              // Isolate MediaQuery.of from LayoutBuilder
                                              // so IME frames do not re-run layout
                                              // calculations or rebuild the content shell.
                                              final mediaQuery = MediaQuery.of(
                                                context,
                                              );
                                              return MediaQuery(
                                                data: mediaQuery.copyWith(
                                                  size: Size(
                                                    contentWidth,
                                                    constraints.maxHeight,
                                                  ),
                                                  padding: splitContent
                                                      ? mediaQuery.padding
                                                            .copyWith(right: 0)
                                                      : mediaQuery.padding,
                                                  viewPadding: splitContent
                                                      ? mediaQuery.viewPadding
                                                            .copyWith(right: 0)
                                                      : mediaQuery.viewPadding,
                                                ),
                                                child: contentChild!,
                                              );
                                            },
                                          ),
                                        );
                                      },
                                    ),
                              ),
                            ),
                          ),
                          if (isDesktop && isLandscape)
                            forcedCollapsed
                                ? SizedBox(width: sidebarWidth)
                                : ValueListenableBuilder<double>(
                                    valueListenable: _landscapeSidebarWidth,
                                    builder: (_, animatedWidth, _) =>
                                        SizedBox(width: animatedWidth),
                                  )
                          else if (isDesktop)
                            Consumer(
                              builder: (context, ref, _) {
                                final overlaySessions = ref.watch(
                                  mainOverlayUiProvider.select(
                                    (state) => state.overlaySessions,
                                  ),
                                );
                                return _buildDesktopNavigation(
                                  context,
                                  i18n,
                                  overlaySessions,
                                  isMenuCollapsed: menuCollapsed,
                                );
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const _GlobalUpdateOperationBanner(),
          ],
        );
        final shell = AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: Scaffold(
            resizeToAvoidBottomInset: false,
            backgroundColor: Theme.of(context).colorScheme.surface,
            body: Stack(
              fit: StackFit.expand,
              children: [
                WorkDetailPane(
                  isLandscape: isLandscape,
                  sidebarWidth: sidebarWidth,
                  sidebarWidthListenable:
                      isDesktop && isLandscape && !forcedCollapsed
                      ? _landscapeSidebarWidth
                      : null,
                  detailWidthPreference: _detailWidthPreference,
                  geometry: widget.playbackDockGeometry,
                  child: bodyChild,
                ),
                if (isDesktop &&
                    isLandscape &&
                    forcedCollapsed &&
                    _overlayDrawerExpanded)
                  Positioned.fill(
                    child: GestureDetector(
                      key: const ValueKey<String>(
                        'desktop_overlay_drawer_scrim',
                      ),
                      behavior: HitTestBehavior.opaque,
                      onTap: _dismissOverlayDrawer,
                      child: ColoredBox(
                        color: cs.scrim.withValues(alpha: 0.24),
                      ),
                    ),
                  ),
                if (isDesktop && isLandscape)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    child: _buildDesktopNavigation(
                      context,
                      i18n,
                      const <PlaybackSessionSnapshot>[],
                      isMenuCollapsed: menuCollapsed,
                      isOverlayDrawer: forcedCollapsed,
                    ),
                  ),
              ],
            ),
          ),
        );
        if (isWindows) {
          return WindowsScrollShaderWarmUpHost(
            glassEnabled: AppDesignTokens.of(context).barGlassEnabled,
            child: shell,
          );
        }
        return shell;
      },
    );
    return defaultTargetPlatform == TargetPlatform.windows
        ? CallbackShortcuts(
            bindings: {
              if (_overlayDrawerExpanded)
                const SingleActivator(LogicalKeyboardKey.escape):
                    _dismissOverlayDrawer,
              for (final (index, key) in [
                LogicalKeyboardKey.digit1,
                LogicalKeyboardKey.digit2,
                LogicalKeyboardKey.digit3,
                LogicalKeyboardKey.digit4,
                LogicalKeyboardKey.digit5,
              ].indexed)
                SingleActivator(key, control: true): () {
                  if (_shouldIgnoreShellTabShortcut()) return;
                  _switchPage(index);
                },
              for (final backwards in [false, true])
                SingleActivator(
                  LogicalKeyboardKey.tab,
                  control: true,
                  shift: backwards,
                ): () {
                  if (_shouldIgnoreShellTabShortcut()) return;
                  _cycleNavigationPage(backwards);
                },
            },
            child: Focus(autofocus: true, skipTraversal: true, child: content),
          )
        : content;
  }
}
