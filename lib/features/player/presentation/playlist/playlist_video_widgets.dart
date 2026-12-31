import '../../../../core/widgets/interaction_effects.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../library/presentation/library_providers.dart';
import '../playback_providers.dart';
import '../../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/presentation/app_orientation_controller.dart';
import '../../../../app/presentation/app_presentation_providers.dart';
import '../../../../app/state/app_runtime_providers.dart';
import '../../../../app/state/subtitle_settings_provider.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../core/media/music_track.dart';
import '../../../../core/media/path_matcher.dart';
import '../../../../core/media/time_text_formatters.dart';
import '../../../../core/ui/ui_interaction_coordinator.dart';
import '../../../../core/widgets/app_feedback.dart';
import '../../../../core/widgets/app_buttons.dart';
import '../../../../core/widgets/async_cover_image.dart';
import '../../../../core/widgets/subtitle_window_visual.dart';
import '../../application/playback_facade.dart';
import '../../application/playback_session_snapshot.dart';
import '../playback_error_text.dart';
import '../playback_position_ui_gate.dart';
import '../session_video_surface.dart';
import '../session_video_viewport.dart';
import 'playlist_shared_helpers.dart';
import 'playlist_progress_widgets.dart';
import 'playlist_subtitle_panel.dart';
import 'playlist_transport_controls.dart';
import 'session_detail_theme.dart';

bool isSessionVideoReady(PlaybackSessionSnapshot session, MusicTrack? track) {
  final loadedPath = session.loadedPath;
  return (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.windows) &&
      track?.isVideo == true &&
      loadedPath != null &&
      PathMatcher.equalsNormalized(loadedPath, track!.path);
}

bool shouldKeepSessionVideoFullscreen({
  required bool sessionExists,
  required bool currentTrackIsVideo,
}) => sessionExists && currentTrackIsVideo;

Rect _resizeVideoRect(Rect rect, Size from, Size to) {
  if (from.isEmpty) return rect;
  final scaleX = to.width / from.width;
  final scaleY = to.height / from.height;
  return Rect.fromLTRB(
    rect.left * scaleX,
    rect.top * scaleY,
    rect.right * scaleX,
    rect.bottom * scaleY,
  );
}

Future<void> showSessionVideoFullscreen(
  BuildContext context,
  WidgetRef ref, {
  required String sessionId,
  required String trackPath,
  SessionVideoFullscreenHandoff? handoff,
}) async {
  final navigator = Navigator.of(context);
  final reducedMotion = MediaQuery.disableAnimationsOf(context);
  final orientationController = ref.read(appOrientationControllerProvider);
  final lease = await orientationController.enterVideoFullscreen(
    deferPlatformSetup: true,
  );
  if (!context.mounted || !navigator.mounted) {
    await lease.release();
    return;
  }
  final navigatorContext = navigator.context;
  if (!navigatorContext.mounted) {
    await lease.release();
    return;
  }
  final navigatorRenderObject = navigatorContext.findRenderObject();
  final initialInlineRect = handoff?.resolveInlineRect(
    ancestor: navigatorRenderObject,
  );
  final initialNavigatorSize =
      navigatorRenderObject is RenderBox && navigatorRenderObject.hasSize
      ? navigatorRenderObject.size
      : null;
  var cachedInlineRect = initialInlineRect;
  var cachedNavigatorSize = initialNavigatorSize;
  if (handoff != null && !handoff.borrowSurface()) {
    await lease.release();
    return;
  }

  late final _SessionVideoFullscreenRoute route;
  Rect? resolveInlineRect(Size viewportSize) {
    if (handoff == null) return null;
    if (route.animation?.status == AnimationStatus.forward) {
      if (initialInlineRect == null || initialNavigatorSize == null) {
        return null;
      }
      return _resizeVideoRect(
        initialInlineRect,
        initialNavigatorSize,
        viewportSize,
      );
    }
    RenderObject? targetAncestor;
    if (navigator.mounted) {
      final currentNavigatorContext = navigator.context;
      if (currentNavigatorContext.mounted) {
        targetAncestor = currentNavigatorContext.findRenderObject();
      }
    }
    final liveRect = handoff.resolveInlineRect(ancestor: targetAncestor);
    if (liveRect != null) {
      cachedInlineRect = liveRect;
      cachedNavigatorSize = viewportSize;
      return liveRect;
    }
    final previousRect = cachedInlineRect;
    final previousSize = cachedNavigatorSize;
    if (previousRect == null || previousSize == null) return null;
    return _resizeVideoRect(previousRect, previousSize, viewportSize);
  }

  try {
    route = _SessionVideoFullscreenRoute(
      transitionDuration: reducedMotion
          ? Duration.zero
          : AppInteractionEffects.of(context).pagePushDuration,
      reverseTransitionDuration: reducedMotion
          ? Duration.zero
          : AppInteractionEffects.of(context).pagePopDuration,
      onExitFinalized: handoff?.restoreSurface,
      pageBuilder: (context, animation) => SessionVideoFullscreenPage(
        sessionId: sessionId,
        trackPath: trackPath,
        fullscreenLease: lease,
        videoSurfaceKey: handoff?.surfaceKey,
        inlineBorderRadius: handoff?.inlineBorderRadius ?? 0,
        resolveInlineRect: handoff == null ? null : resolveInlineRect,
        routeAnimation: animation,
      ),
    );
    await navigator.push<void>(route);
    // Keep the inline surface detached until the fullscreen surface is removed.
    await route.completed;
  } finally {
    handoff?.restoreSurface();
    await lease.release();
  }
}

class _SessionVideoFullscreenRoute extends AppPreparedPageRoute<void> {
  _SessionVideoFullscreenRoute({
    required Widget Function(BuildContext, Animation<double>) pageBuilder,
    required super.transitionDuration,
    required super.reverseTransitionDuration,
    this.onExitFinalized,
  }) : super(
         fullscreenDialog: true,
         slide: false,
         pageBuilder: (context, animation, _) =>
             pageBuilder(context, animation),
         transitionsBuilder: (_, _, _, child) => child,
       );

  final VoidCallback? onExitFinalized;
  bool _exitFinalized = false;

  void _notifyExitFinalized() {
    if (_exitFinalized) return;
    _exitFinalized = true;
    onExitFinalized?.call();
  }

  void _handleExitStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !isActive) {
      _notifyExitFinalized();
    }
  }

  @override
  void install() {
    super.install();
    animation?.addStatusListener(_handleExitStatus);
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final covered = secondaryAnimation.status != AnimationStatus.dismissed;
    final interactive =
        animation.status == AnimationStatus.completed && !covered;
    return TickerMode(
      enabled: !covered,
      child: ExcludeFocus(
        excluding: !interactive,
        child: ExcludeSemantics(
          excluding: !interactive,
          child: IgnorePointer(ignoring: !interactive, child: child),
        ),
      ),
    );
  }

  @override
  void dispose() {
    animation?.removeStatusListener(_handleExitStatus);
    _notifyExitFinalized();
    super.dispose();
  }
}

enum _FullscreenVideoPanMode { horizontalSeek, brightness, volume, ignored }

class SessionVideoFullscreenPage extends ConsumerStatefulWidget {
  const SessionVideoFullscreenPage({
    super.key,
    required this.sessionId,
    required this.trackPath,
    required this.fullscreenLease,
    this.videoSurfaceKey,
    this.inlineBorderRadius = 0,
    this.resolveInlineRect,
    this.routeAnimation,
  });

  final String sessionId;
  final String trackPath;
  final AppVideoFullscreenLease fullscreenLease;
  final GlobalKey? videoSurfaceKey;
  final double inlineBorderRadius;
  final Rect? Function(Size viewportSize)? resolveInlineRect;
  final Animation<double>? routeAnimation;

  @override
  ConsumerState<SessionVideoFullscreenPage> createState() =>
      _SessionVideoFullscreenPageState();
}

class _SessionVideoFullscreenPageState
    extends ConsumerState<SessionVideoFullscreenPage>
    with WidgetsBindingObserver {
  static const _controlsTimeout = Duration(seconds: 3);
  static const _feedbackTimeout = Duration(milliseconds: 550);
  static const _panReleaseFeedbackTimeout = Duration(milliseconds: 400);
  static const _skipAccumulationWindow = Duration(milliseconds: 900);
  static const _gestureThreshold = 4.0;
  static const _controlRowHeight = 48.0;
  static const _utilityRowHeight = 36.0;
  static const _volumeCapsuleHeight = 44.0;
  static const _controlRowSpacing = 8.0;
  static const _bottomScrimOverhang = 36.0;
  static const _stackVolumeBreakpoint = 420.0;
  static const _stackUtilityBreakpoint = 312.0;

  late final PlaybackFacade _playback;
  late final GlobalKey _effectiveSurfaceKey =
      widget.videoSurfaceKey ??
      GlobalKey(debugLabel: 'fullscreen_video_surface');
  Animation<double>? _boundRouteAnimation;
  CurvedAnimation? _curvedRouteGeometry;
  Animation<double> _routeFade = kAlwaysCompleteAnimation;
  Animation<double> get _routeGeometry =>
      _curvedRouteGeometry ?? kAlwaysCompleteAnimation;
  Rect? _lastVideoRect;
  Rect? _lastVideoInlineRect;
  Size? _lastVideoViewport;
  ({Rect rect, double progress})? _videoTransitionAnchor;
  bool _videoTransitionExiting = false;
  final ValueNotifier<bool> _routeTransitionActive = ValueNotifier<bool>(false);
  bool _routeOpaque = true;
  PlaybackSessionSnapshot? _initialSession;
  PlaybackPositionUiGate? _positionGate;
  late Future<String?> _coverFuture;
  String? _activeTrackPath;
  String? _activeCoverScope;
  ({int epoch, int revision})? _activeCoverRevision;
  Timer? _controlsTimer;
  Timer? _feedbackTimer;
  Timer? _skipAccumulationTimer;
  bool _controlsVisible = true;
  bool _tickerModeEnabled = true;
  bool _subtitleEnabled = false;
  bool _exitScheduled = false;
  bool _exitRunning = false;
  bool _allowPop = false;
  bool _sliderInteracting = false;
  bool _controlsHovered = false;
  final _pageFocus = FocusNode();
  final _pastRestartThreshold = ValueNotifier<bool>(false);
  double? _brightness;
  final _volumePreview = ValueNotifier<double?>(null);
  final _feedback =
      ValueNotifier<
        ({IconData icon, double? progress, String? label, Alignment alignment})?
      >(null);

  Offset _panDelta = Offset.zero;
  _FullscreenVideoPanMode? _panMode;
  SessionVideoVerticalGestureSide? _panVerticalSide;
  Duration _panStartPosition = Duration.zero;
  Duration? _panSeekTarget;
  Duration? _pendingSkipTarget;
  double _panStartVolumeDisplayValue = 1;
  double _panStartBrightness = 0.5;
  Size _panViewportSize = Size.zero;
  Offset? _doubleTapPosition;
  double _doubleTapViewportWidth = 1;
  Offset? _lastPointerPosition;
  Offset? _hiddenAtPointerPosition;

  String get _volumeCommitKey =>
      SessionVolumeControls.commitKey(widget.sessionId);

  bool get _controlsInteracting =>
      _sliderInteracting ||
      _controlsHovered ||
      (_pageFocus.hasFocus && !_pageFocus.hasPrimaryFocus);

  bool _temporarySpeedRequested = false;
  int _temporarySpeedGeneration = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _playback = ref.read(playbackFacadeProvider);
    _syncRouteAnimation(widget.routeAnimation);
    _initialSession = _playback.sessionSnapshotById(widget.sessionId);
    final session = _initialSession;
    if (session != null) {
      _positionGate = PlaybackPositionUiGate(
        session: session,
        deferDuringInteraction: false,
      )..addListener(_handlePositionGateChanged);
      _pastRestartThreshold.value = _positionGate!.value.position.inSeconds > 3;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scheduleControlsHide();
    });
  }

  @override
  void didUpdateWidget(covariant SessionVideoFullscreenPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.routeAnimation, widget.routeAnimation)) {
      _syncRouteAnimation(widget.routeAnimation);
    }
  }

  void _syncRouteAnimation(Animation<double>? next) {
    if (identical(_boundRouteAnimation, next)) return;
    _boundRouteAnimation?.removeStatusListener(_handleRouteStatusChanged);
    _curvedRouteGeometry?.dispose();
    _curvedRouteGeometry = null;
    _boundRouteAnimation = next;
    if (next == null) {
      _routeFade = kAlwaysCompleteAnimation;
      _routeTransitionActive.value = false;
      _routeOpaque = true;
      return;
    }
    next.addStatusListener(_handleRouteStatusChanged);
    _routeFade = next.drive(CurveTween(curve: kAppFadeCurve));
    _curvedRouteGeometry = CurvedAnimation(
      parent: next,
      curve: Curves.fastOutSlowIn,
      reverseCurve: Curves.fastOutSlowIn.flipped,
    );
    final settled = next.status == AnimationStatus.completed;
    _routeTransitionActive.value = !settled;
    _routeOpaque = settled;
  }

  AnimationStatus? _cachedInlineRectStatus;
  Size? _cachedInlineRectViewport;
  Rect? _cachedInlineRect;
  bool _hasCachedInlineRect = false;

  Rect? _resolveCachedInlineRect(Size viewportSize) {
    final resolver = widget.resolveInlineRect;
    if (resolver == null) return null;
    final status = _boundRouteAnimation?.status;
    if (!_hasCachedInlineRect ||
        _cachedInlineRectViewport != viewportSize ||
        _cachedInlineRectStatus != status) {
      _cachedInlineRect = resolver(viewportSize);
      _cachedInlineRectViewport = viewportSize;
      _cachedInlineRectStatus = status;
      _hasCachedInlineRect = true;
    }
    return _cachedInlineRect;
  }

  void _handleRouteStatusChanged(AnimationStatus status) {
    _hasCachedInlineRect = false;
    final opaque = status == AnimationStatus.completed;
    _routeTransitionActive.value = !opaque;
    if (_routeOpaque == opaque || !mounted) return;
    setState(() => _routeOpaque = opaque);
  }

  Rect _resolveVideoGeometry(
    Size viewportSize,
    Rect fullscreenRect,
    Rect? inlineRect,
    double t,
  ) {
    final exiting = _boundRouteAnimation?.status == AnimationStatus.reverse;
    final progress = exiting ? 1.0 - t : t;
    if (_videoTransitionExiting != exiting) {
      _videoTransitionExiting = exiting;
      _videoTransitionAnchor = null;
      _lastVideoInlineRect = null;
    }
    final previousRect = _lastVideoRect;
    final previousViewport = _lastVideoViewport;
    if (previousRect != null &&
        previousViewport != null &&
        progress < 1 &&
        (previousViewport != viewportSize ||
            (exiting &&
                _lastVideoInlineRect != null &&
                _lastVideoInlineRect != inlineRect))) {
      // Continue from the last painted geometry when rotation changes both
      // the viewport and the inline target beneath the fullscreen route.
      _videoTransitionAnchor = (
        rect: _resizeVideoRect(previousRect, previousViewport, viewportSize),
        progress: progress,
      );
    }
    final anchor = _videoTransitionAnchor;
    final rect = anchor == null
        ? Rect.lerp(inlineRect ?? fullscreenRect, fullscreenRect, t)!
        : Rect.lerp(
            anchor.rect,
            exiting ? inlineRect ?? fullscreenRect : fullscreenRect,
            ((progress - anchor.progress) / (1.0 - anchor.progress)).clamp(
              0.0,
              1.0,
            ),
          )!;
    _lastVideoRect = rect;
    _lastVideoViewport = viewportSize;
    _lastVideoInlineRect = inlineRect;
    return rect;
  }

  void _handlePositionGateChanged() {
    final past = (_positionGate?.value.position.inSeconds ?? 0) > 3;
    if (_pastRestartThreshold.value != past) {
      _pastRestartThreshold.value = past;
    }
  }

  void _syncPositionGateTickerMode() {
    _positionGate?.tickerModeEnabled =
        _tickerModeEnabled && (_controlsVisible || _subtitleEnabled);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextTickerMode = TickerMode.valuesOf(context).enabled;
    if (_tickerModeEnabled == nextTickerMode) return;
    _tickerModeEnabled = nextTickerMode;
    _syncPositionGateTickerMode();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      unawaited(_restoreTemporarySpeed(showFailure: false));
    }
  }

  @override
  void dispose() {
    _exitRunning = true;
    WidgetsBinding.instance.removeObserver(this);
    _boundRouteAnimation?.removeStatusListener(_handleRouteStatusChanged);
    _curvedRouteGeometry?.dispose();
    _curvedRouteGeometry = null;
    _routeTransitionActive.dispose();
    _controlsTimer?.cancel();
    _feedbackTimer?.cancel();
    _skipAccumulationTimer?.cancel();
    _pageFocus.dispose();
    UiInteractionCoordinator.instance
      ..cancelThrottledCommit('video_brightness:${widget.sessionId}')
      ..cancelThrottledCommit(_volumeCommitKey);
    AppInteractionFeedback.resetContinuous();
    final pendingVolume = _volumePreview.value;
    if (pendingVolume != null) {
      unawaited(_playback.setSessionVolume(widget.sessionId, pendingVolume));
    }
    unawaited(_restoreTemporarySpeed(showFailure: false));
    _positionGate?.removeListener(_handlePositionGateChanged);
    _positionGate?.dispose();
    _pastRestartThreshold.dispose();
    _volumePreview.dispose();
    _feedback.dispose();
    super.dispose();
  }

  void _exitAfterBuild() {
    if (_exitScheduled) return;
    _exitScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _requestExit();
    });
  }

  void _requestExit() {
    if (_exitRunning) return;
    _exitRunning = true;
    _controlsTimer?.cancel();
    UiInteractionCoordinator.instance
      ..cancelThrottledCommit('video_brightness:${widget.sessionId}')
      ..cancelThrottledCommit(_volumeCommitKey);
    final pendingVolume = _volumePreview.value;
    if (pendingVolume != null) {
      _volumePreview.value = null;
      unawaited(_playback.setSessionVolume(widget.sessionId, pendingVolume));
    }
    unawaited(_restoreTemporarySpeed(showFailure: false));
    // PopScope may call this while Navigator is still handling an attempted pop.
    scheduleMicrotask(() {
      if (!mounted) return;
      setState(() => _allowPop = true);
      Navigator.of(context).pop();
    });
  }

  void _scheduleControlsHide() {
    _controlsTimer?.cancel();
    if (!sessionVideoShouldAutoHideControls(
      controlsVisible: _controlsVisible,
      controlsInteracting: _controlsInteracting,
    )) {
      return;
    }
    _controlsTimer = Timer(_controlsTimeout, () {
      if (!mounted ||
          !sessionVideoShouldAutoHideControls(
            controlsVisible: _controlsVisible,
            controlsInteracting: _controlsInteracting,
          )) {
        return;
      }
      _setControlsVisible(false);
    });
  }

  void _setControlsVisible(bool visible) {
    if (_controlsVisible == visible) return;
    if (!visible) {
      _hiddenAtPointerPosition = _lastPointerPosition;
    } else {
      _hiddenAtPointerPosition = null;
    }
    setState(() => _controlsVisible = visible);
    // Keep the shared gate active while subtitles are enabled, and pause
    // notifications whenever both controls and subtitles are inactive.
    _syncPositionGateTickerMode();
  }

  void _showControls() {
    _setControlsVisible(true);
    _scheduleControlsHide();
  }

  void _setControlsHovered(bool hovered) {
    if (_controlsHovered == hovered) return;
    _controlsHovered = hovered;
    if (hovered) {
      _controlsTimer?.cancel();
    } else {
      _scheduleControlsHide();
    }
  }

  void _handleMouseHover(PointerHoverEvent event) {
    _lastPointerPosition = event.localPosition;
    if (!_controlsVisible) {
      final hiddenAt = _hiddenAtPointerPosition;
      if (hiddenAt != null &&
          (event.localPosition - hiddenAt).distance <= 16.0) {
        return;
      }
    }
    _showControls();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) {
        _requestExit();
      }
      return KeyEventResult.handled;
    }
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext?.findAncestorStateOfType<EditableTextState>() != null) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isMetaPressed &&
        (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight)) {
      final forward = key == LogicalKeyboardKey.arrowRight;
      if (event is KeyDownEvent &&
          (_playback.hasSessionAdjacentTrack(
                widget.sessionId,
                forward: forward,
              ) ||
              (!forward && _pastRestartThreshold.value))) {
        _showControls();
        unawaited(
          forward
              ? _playback.seekSessionToNext(widget.sessionId)
              : _playback.seekSessionToPrev(widget.sessionId),
        );
      }
      return KeyEventResult.handled;
    }
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyF) {
      if (event is KeyDownEvent) {
        _requestExit();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      final playing =
          _playback.sessionSnapshotById(widget.sessionId)?.playbackRequested ==
          true;
      _setFeedback(playing ? Icons.pause_rounded : Icons.play_arrow_rounded);
      unawaited(_playback.toggleSessionPlayPause(widget.sessionId));
      _scheduleControlsHide();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      final forward = key == LogicalKeyboardKey.arrowRight;
      _skipBy(
        Duration(seconds: forward ? 5 : -5),
        alignment: Alignment(forward ? 0.55 : -0.55, 0),
        allowUnknownDurationOffset: true,
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      _stepVolume(key == LogicalKeyboardKey.arrowUp ? 0.05 : -0.05);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      if (event is! KeyDownEvent) return KeyEventResult.handled;
      final wasMuted =
          (_playback.sessionById(widget.sessionId)?.volume ?? 1.0) <= 0;
      unawaited(
        _playback.toggleSessionMute(widget.sessionId).then((_) {
          if (!mounted) return;
          final nextGain =
              _playback.sessionById(widget.sessionId)?.volume ??
              (wasMuted ? 1.0 : 0.0);
          final display = sessionVolumeDisplayValueFromGain(nextGain);
          _setFeedback(
            sessionVolumeIcon(nextGain),
            progress: display / sessionVolumeDisplayMaximum,
            label: '${(display * 100).round()}%',
          );
        }),
      );
      _scheduleControlsHide();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _toggleControls() {
    _controlsTimer?.cancel();
    _setControlsVisible(
      sessionVideoControlsVisibleAfterBlankTap(_controlsVisible),
    );
    if (_controlsVisible) _scheduleControlsHide();
  }

  void _setFeedback(
    IconData icon, {
    double? progress,
    String? label,
    Alignment alignment = Alignment.center,
    bool persistent = false,
    Duration timeout = _feedbackTimeout,
  }) {
    _feedbackTimer?.cancel();
    if (mounted) {
      _feedback.value = (
        icon: icon,
        progress: progress?.clamp(0.0, 1.0),
        label: label,
        alignment: alignment,
      );
    }
    if (!persistent) {
      _feedbackTimer = Timer(timeout, () {
        if (mounted) _feedback.value = null;
      });
    }
  }

  void _clearFeedback() {
    _feedbackTimer?.cancel();
    if (mounted && _feedback.value != null) {
      _feedback.value = null;
    }
  }

  IconData _brightnessIcon(double value) {
    if (value < 0.35) return Icons.brightness_low_rounded;
    if (value < 0.7) return Icons.brightness_medium_rounded;
    return Icons.brightness_high_rounded;
  }

  void _stepVolume(double displayDelta) {
    final currentGain =
        _playback.sessionById(widget.sessionId)?.volume ??
        _initialSession?.volume ??
        1.0;
    final currentDisplay = sessionVolumeDisplayValueFromGain(currentGain);
    final nextDisplay = (currentDisplay + displayDelta).clamp(
      0.0,
      sessionVolumeDisplayMaximum,
    );
    final nextGain = sessionVolumeGainFromDisplayValue(nextDisplay);
    _setFeedback(
      sessionVolumeIcon(nextGain),
      progress: nextDisplay / sessionVolumeDisplayMaximum,
      label: '${(nextDisplay * 100).round()}%',
    );
    unawaited(_playback.setSessionVolume(widget.sessionId, nextGain));
    _scheduleControlsHide();
  }

  void _handlePointerSignal(PointerSignalEvent signal) {
    if (defaultTargetPlatform != TargetPlatform.windows ||
        _sliderInteracting ||
        signal is! PointerScrollEvent ||
        signal.scrollDelta.dy == 0) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(signal, (event) {
      if (!mounted || _sliderInteracting || event is! PointerScrollEvent) {
        return;
      }
      _stepVolume(event.scrollDelta.dy < 0 ? 0.05 : -0.05);
    });
  }

  void _skipBy(
    Duration delta, {
    required Alignment alignment,
    bool allowUnknownDurationOffset = false,
  }) {
    final gate = _positionGate;
    final duration = gate?.value.duration ?? Duration.zero;
    Duration? resolvedTarget;
    if (gate != null && duration > Duration.zero) {
      final base = _pendingSkipTarget ?? gate.value.position;
      final target = sessionVideoSkipTarget(
        position: base,
        duration: duration,
        delta: delta,
      );
      resolvedTarget = target;
      _pendingSkipTarget = target;
      _skipAccumulationTimer?.cancel();
      _skipAccumulationTimer = Timer(_skipAccumulationWindow, () {
        _pendingSkipTarget = null;
      });
      unawaited(_playback.seekSession(widget.sessionId, target));
    } else if (allowUnknownDurationOffset) {
      unawaited(_playback.seekSessionByOffset(widget.sessionId, delta));
    } else {
      return;
    }
    final sign = delta.isNegative ? '-' : '+';
    final offsetText = '$sign${delta.inSeconds.abs()}s';
    _setFeedback(
      delta.isNegative ? Icons.replay_5_rounded : Icons.forward_5_rounded,
      label: resolvedTarget != null
          ? '${formatDurationCompact(resolvedTarget)} ($offsetText)'
          : offsetText,
      alignment: alignment,
    );
    _scheduleControlsHide();
  }

  void _clearSkipTarget() {
    _skipAccumulationTimer?.cancel();
    _pendingSkipTarget = null;
  }

  void _showOperationFailure() {
    if (!mounted) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    showAppSnackBar(
      context,
      i18n.tr('operation_failed_retry'),
      tone: AppFeedbackTone.destructive,
    );
  }

  void _handlePanStart(DragStartDetails details, Size viewportSize) {
    if (_sliderInteracting || _temporarySpeedRequested) return;
    _controlsTimer?.cancel();
    _panDelta = Offset.zero;
    _panMode = null;
    _panVerticalSide = sessionVideoVerticalGestureSide(
      details.localPosition.dx,
      viewportSize.width,
    );
    _panStartPosition =
        _positionGate?.value.position ??
        _initialSession?.position ??
        Duration.zero;
    _panSeekTarget = null;
    _panStartVolumeDisplayValue = sessionVolumeDisplayValueFromGain(
      _playback.sessionById(widget.sessionId)?.volume ??
          _initialSession?.volume ??
          1,
    );
    _panStartBrightness =
        _brightness ?? widget.fullscreenLease.initialBrightness ?? 0.5;
    _panViewportSize = viewportSize;
  }

  void _handlePanUpdate(DragUpdateDetails details) {
    if (_sliderInteracting || _temporarySpeedRequested) return;
    _panDelta += details.delta;
    if (_panMode == null) {
      if (_panDelta.distance < _gestureThreshold) return;
      if (_panDelta.dx.abs() >= _panDelta.dy.abs()) {
        _panMode = _FullscreenVideoPanMode.horizontalSeek;
      } else {
        _panMode = _panVerticalSide == SessionVideoVerticalGestureSide.left
            ? widget.fullscreenLease.initialBrightness == null
                  ? _FullscreenVideoPanMode.ignored
                  : _FullscreenVideoPanMode.brightness
            : _FullscreenVideoPanMode.volume;
      }
      _panDelta -= Offset.fromDirection(_panDelta.direction, _gestureThreshold);
    }

    switch (_panMode!) {
      case _FullscreenVideoPanMode.horizontalSeek:
        final duration = _positionGate?.value.duration ?? Duration.zero;
        if (duration <= Duration.zero) return;
        final target = sessionVideoHorizontalSeekTarget(
          startPosition: _panStartPosition,
          duration: duration,
          dragDx: _panDelta.dx,
          viewportWidth: _panViewportSize.width,
        );
        _panSeekTarget = target;
        final delta = target - _panStartPosition;
        final deltaSec = delta.inSeconds;
        final sign = deltaSec >= 0 ? '+' : '-';
        _setFeedback(
          delta.isNegative
              ? Icons.fast_rewind_rounded
              : Icons.fast_forward_rounded,
          progress: target.inMilliseconds / duration.inMilliseconds,
          label: '${formatDurationCompact(target)} ($sign${deltaSec.abs()}s)',
          persistent: true,
        );
        break;
      case _FullscreenVideoPanMode.brightness:
        final next = sessionVideoVerticalGestureValue(
          startValue: _panStartBrightness,
          dragDy: _panDelta.dy,
          viewportHeight: _panViewportSize.height,
          minimum: 0.05,
          maximum: 1,
        );
        _brightness = next;
        AppInteractionFeedback.continuous((next * 100).round());
        _setFeedback(
          _brightnessIcon(next),
          progress: (next - 0.05) / 0.95,
          label: '${(next * 100).round()}%',
          persistent: true,
        );
        UiInteractionCoordinator.instance.scheduleThrottledCommit(
          key: 'video_brightness:${widget.sessionId}',
          commit: () async {
            await widget.fullscreenLease.setBrightness(next);
          },
        );
        break;
      case _FullscreenVideoPanMode.volume:
        final displayValue = sessionVideoVerticalGestureValue(
          startValue: _panStartVolumeDisplayValue,
          dragDy: _panDelta.dy,
          viewportHeight: _panViewportSize.height,
          minimum: 0,
          maximum: sessionVolumeDisplayMaximum,
        );
        final volumeGain = sessionVolumeGainFromDisplayValue(displayValue);
        _volumePreview.value = volumeGain;
        AppInteractionFeedback.continuous((displayValue * 100).round());
        _setFeedback(
          sessionVolumeIcon(volumeGain),
          progress: displayValue / sessionVolumeDisplayMaximum,
          label: '${(displayValue * 100).round()}%',
          persistent: true,
        );
        UiInteractionCoordinator.instance.scheduleThrottledCommit(
          key: _volumeCommitKey,
          commit: () => _playback.setSessionVolume(
            widget.sessionId,
            volumeGain,
            persist: false,
          ),
        );
        break;
      case _FullscreenVideoPanMode.ignored:
        break;
    }
  }

  void _handlePanEnd({required bool cancelled}) {
    final mode = _panMode;
    final target = _panSeekTarget;
    _panMode = null;
    _panSeekTarget = null;
    AppInteractionFeedback.resetContinuous();
    switch (mode) {
      case _FullscreenVideoPanMode.horizontalSeek:
        if (!cancelled && target != null) {
          _clearSkipTarget();
          unawaited(_playback.seekSession(widget.sessionId, target));
        }
        break;
      case _FullscreenVideoPanMode.brightness:
        UiInteractionCoordinator.instance.cancelThrottledCommit(
          'video_brightness:${widget.sessionId}',
        );
        unawaited(_commitBrightness());
        break;
      case _FullscreenVideoPanMode.volume:
        UiInteractionCoordinator.instance.cancelThrottledCommit(
          _volumeCommitKey,
        );
        final volume = _volumePreview.value;
        _volumePreview.value = null;
        if (volume != null) {
          unawaited(_commitVolume(volume));
        }
        break;
      case _FullscreenVideoPanMode.ignored:
        break;
      case null:
        break;
    }
    if (cancelled) {
      _clearFeedback();
    } else {
      final feedback = _feedback.value;
      if (feedback != null) {
        _setFeedback(
          feedback.icon,
          progress: feedback.progress,
          label: feedback.label,
          alignment: feedback.alignment,
          timeout: _panReleaseFeedbackTimeout,
        );
      }
    }
    _scheduleControlsHide();
  }

  Future<void> _commitBrightness() async {
    final brightness = _brightness;
    if (brightness == null) return;
    final ok = await widget.fullscreenLease.setBrightness(brightness);
    if (!ok) _showOperationFailure();
  }

  Future<void> _commitVolume(double volume) async {
    final ok = await _playback.setSessionVolume(widget.sessionId, volume);
    if (!ok) _showOperationFailure();
  }

  void _handleDoubleTap() {
    final position = _doubleTapPosition;
    if (position == null) return;
    final zone = sessionVideoGestureZone(position.dx, _doubleTapViewportWidth);
    if (zone == SessionVideoGestureZone.center) {
      final playing =
          _playback.sessionSnapshotById(widget.sessionId)?.playbackRequested ==
          true;
      unawaited(
        AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
      );
      _setFeedback(playing ? Icons.pause_rounded : Icons.play_arrow_rounded);
      unawaited(_playback.toggleSessionPlayPause(widget.sessionId));
      _scheduleControlsHide();
      return;
    }
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    final isLeft = zone == SessionVideoGestureZone.left;
    _skipBy(
      Duration(seconds: isLeft ? -5 : 5),
      alignment: Alignment(isLeft ? -0.55 : 0.55, 0),
    );
  }

  Future<void> _startTemporarySpeed() async {
    if (_exitRunning ||
        _sliderInteracting ||
        _temporarySpeedRequested ||
        _panMode != null) {
      return;
    }
    _temporarySpeedRequested = true;
    final generation = ++_temporarySpeedGeneration;
    _controlsTimer?.cancel();
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.confirmation),
    );
    _setFeedback(Icons.speed_rounded, persistent: true);
    final ok = await _playback.setSessionTemporarySpeed(widget.sessionId, 2.0);
    if (!mounted || generation != _temporarySpeedGeneration) {
      return;
    }
    if (!ok) {
      _temporarySpeedRequested = false;
      _setFeedback(Icons.error_outline_rounded);
      _showOperationFailure();
    }
  }

  Future<void> _restoreTemporarySpeed({bool showFailure = true}) async {
    if (!_temporarySpeedRequested) return;
    _temporarySpeedRequested = false;
    final generation = ++_temporarySpeedGeneration;
    if (mounted && !_exitRunning) {
      _clearFeedback();
      _scheduleControlsHide();
    }
    final ok = await _playback.setSessionTemporarySpeed(widget.sessionId, null);
    if (!ok && showFailure && generation == _temporarySpeedGeneration) {
      _showOperationFailure();
    }
  }

  void _beginControlInteraction() {
    _sliderInteracting = true;
    _controlsTimer?.cancel();
    _setControlsVisible(true);
  }

  void _endControlInteraction() {
    _sliderInteracting = false;
    if (mounted) {
      _scheduleControlsHide();
    }
  }

  EdgeInsets _controlBarPadding(BuildContext context) {
    final safeInsets = MediaQuery.viewPaddingOf(context);
    return EdgeInsets.fromLTRB(
      max(16, safeInsets.left + 8),
      8,
      max(16, safeInsets.right + 8),
      max(12, 8 + safeInsets.bottom),
    );
  }

  double _bottomControlsHeight({
    required bool stackVolumeControls,
    required bool stackUtilityControls,
  }) {
    if (!stackVolumeControls) return _controlRowHeight;
    return _controlRowHeight +
        _controlRowSpacing +
        _volumeCapsuleHeight +
        (stackUtilityControls ? _controlRowSpacing + _utilityRowHeight : 0);
  }

  double _controlBarHeight(
    BuildContext context,
    EdgeInsets padding, {
    required bool stackVolumeControls,
    required bool stackUtilityControls,
  }) {
    final inlineTimecodes =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final timelineHeight = SessionProgressBar.preferredHeight(
      context,
      inlineTimecodes: inlineTimecodes,
    );
    return timelineHeight +
        _controlRowSpacing +
        _bottomControlsHeight(
          stackVolumeControls: stackVolumeControls,
          stackUtilityControls: stackUtilityControls,
        ) +
        padding.vertical;
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final transport = ref.watch(
      sessionDetailTransportProvider(widget.sessionId).select(
        (state) => (
          playing: state?.isPlaying == true,
          loading: state?.isPlaybackLoading == true,
          playbackError: state?.playbackError,
        ),
      ),
    );
    final subtitleEnabled = ref.watch(
      subtitleSettingsProvider.select(
        (state) => state.isShowEnabled(widget.sessionId),
      ),
    );
    ref.watch(
      playbackSessionProvider(widget.sessionId).select(
        (session) => (
          session?.queueVersion,
          session?.currentQueueIndex,
          session?.currentTrackPath,
          session?.loadedPath,
          session?.loopMode,
        ),
      ),
    );
    ref.watch(
      libraryStateProvider.select((state) => state.value?.contentRevision),
    );
    final paths = ref.read(audioPathCoordinatorProvider);
    final allowVideoPlayback = ref.watch(
      settingsStateProvider.select(
        (state) => state.value?.allowVideoPlayback ?? true,
      ),
    );
    final session = _playback.sessionSnapshotById(widget.sessionId);
    final activeSession = session;
    final track = activeSession == null
        ? null
        : paths.trackByPath(activeSession.currentTrackPath);
    if (!allowVideoPlayback ||
        activeSession == null ||
        !shouldKeepSessionVideoFullscreen(
          sessionExists: true,
          currentTrackIsVideo: track?.isVideo == true,
        )) {
      _exitAfterBuild();
      return FadeTransition(
        opacity: _routeFade,
        child: const ColoredBox(color: Colors.black),
      );
    }
    _subtitleEnabled = subtitleEnabled;
    if (_positionGate == null) {
      _positionGate = PlaybackPositionUiGate(
        session: activeSession,
        deferDuringInteraction: false,
      )..addListener(_handlePositionGateChanged);
    } else {
      _positionGate!.updateSession(activeSession);
    }
    _syncPositionGateTickerMode();
    final library = ref.read(libraryFacadeProvider);
    final coverCache = library.coverArtworkCacheService;
    final coverScope =
        coverCache.coverSearchKeyForTrack(
          track,
          trackPath: activeSession.currentTrackPath,
        ) ??
        activeSession.currentTrackPath;
    final coverRevision = ref.watch(
      coverGenerationProvider.select(
        (_) => coverCache.revisionForScope(coverScope),
      ),
    );
    if (coverRevision != _activeCoverRevision ||
        coverScope != _activeCoverScope ||
        _activeTrackPath == null ||
        !PathMatcher.equalsNormalized(
          activeSession.currentTrackPath,
          _activeTrackPath!,
        )) {
      _activeTrackPath = activeSession.currentTrackPath;
      _activeCoverScope = coverScope;
      _activeCoverRevision = coverRevision;
      _clearSkipTarget();
      _coverFuture = library.playbackCoverPathFutureForTrack(track);
    }
    final languageProvider = ref.read(appLanguageProviderInstanceProvider);
    final baseControlTheme = ref
        .read(themeProviderInstanceProvider)
        .darkThemeFor(
          highContrast:
              AppDesignTokens.of(context).highContrast ||
              MediaQuery.highContrastOf(context),
          locale: languageProvider.locale,
        );
    final controlsLabel = languageProvider.tr('video_controls');

    return Theme(
      data: baseControlTheme,
      child: SessionDetailTheme(
        coverPathFuture: _coverFuture,
        initialCoverPath: library.resolvedPlaybackCoverPathForTrack(track),
        requestKey: activeSession.currentTrackPath,
        coverRevision: (
          scope: coverScope,
          epoch: coverRevision.epoch,
          revision: coverRevision.revision,
        ),
        queueColorValue: activeSession.playbackQueue?.colorValue,
        transitionActive: _routeTransitionActive,
        child: PopScope<void>(
          canPop: _allowPop,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _requestExit();
          },
          child: Focus(
            focusNode: _pageFocus,
            autofocus: true,
            onKeyEvent: _handleKeyEvent,
            onFocusChange: (_) => _scheduleControlsHide(),
            child: Scaffold(
              backgroundColor: _routeOpaque ? Colors.black : Colors.transparent,
              body: AppPageContentTransition(
                child: MouseRegion(
                  cursor: _controlsVisible
                      ? MouseCursor.defer
                      : SystemMouseCursors.none,
                  onEnter: (event) =>
                      _lastPointerPosition = event.localPosition,
                  onHover: _handleMouseHover,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final viewportSize = constraints.biggest;
                      final fullscreenRect = Offset.zero & viewportSize;
                      final controlBarPadding = _controlBarPadding(context);
                      final availableWidth =
                          viewportSize.width - controlBarPadding.horizontal;
                      // A separate row keeps the track usable beside the mute button.
                      final stackVolumeControls =
                          availableWidth < _stackVolumeBreakpoint;
                      // Very narrow portrait widths stack speed/subtitle actions
                      // cleanly below volume so transport stays optically centered.
                      final stackUtilityControls =
                          stackVolumeControls &&
                          availableWidth < _stackUtilityBreakpoint;
                      final controlBarHeight = _controlBarHeight(
                        context,
                        controlBarPadding,
                        stackVolumeControls: stackVolumeControls,
                        stackUtilityControls: stackUtilityControls,
                      );
                      final gestureRect = sessionVideoFullscreenGestureRect(
                        viewportSize: viewportSize,
                        controlsVisible: _controlsVisible,
                        controlBarHeight: controlBarHeight,
                      );
                      final videoReady = isSessionVideoReady(
                        activeSession,
                        track,
                      );
                      final viewPadding = MediaQuery.viewPaddingOf(context);
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          FadeTransition(
                            key: const ValueKey<String>(
                              'fullscreen_video_backdrop_fade',
                            ),
                            opacity: _routeFade,
                            child: ColoredBox(
                              color: Colors.black,
                              child: SessionVideoBlurredBackdrop(
                                sourceKey: (
                                  activeSession.currentTrackPath,
                                  coverRevision,
                                ),
                                child: TickerMode(
                                  enabled: true,
                                  child: AsyncLocalCoverImage(
                                    onImageError: library
                                        .coverArtworkCacheService
                                        .reportArtworkReadFailure,
                                    future: _coverFuture,
                                    requestKey: (
                                      activeSession.currentTrackPath,
                                      coverRevision,
                                    ),
                                    initialPath: library
                                        .resolvedPlaybackCoverPathForTrack(
                                          track,
                                        ),
                                    retryFutureBuilder: () => library
                                        .playbackCoverPathFutureForTrack(track),
                                    cacheWidth: 200,
                                    useDefaultCacheWidth: false,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (videoReady)
                            AnimatedBuilder(
                              animation: _routeGeometry,
                              child: KeyedSubtree(
                                key: _effectiveSurfaceKey,
                                child: NativeSessionVideoSurface(
                                  sessionId: widget.sessionId,
                                  nativeRepository: ref
                                      .read(playbackFacadeProvider)
                                      .nativeRepository,
                                ),
                              ),
                              builder: (context, child) {
                                final t = _routeGeometry.value.clamp(0.0, 1.0);
                                final fromRect = t >= 0.999
                                    ? null
                                    : _resolveCachedInlineRect(viewportSize);
                                final rect = _resolveVideoGeometry(
                                  viewportSize,
                                  fullscreenRect,
                                  fromRect,
                                  t,
                                );
                                final radius = fromRect == null
                                    ? 0.0
                                    : widget.inlineBorderRadius * (1.0 - t);
                                return Positioned.fromRect(
                                  rect: rect,
                                  child: ClipRRect(
                                    clipBehavior: radius <= 0.05
                                        ? Clip.none
                                        : Clip.antiAlias,
                                    borderRadius: radius <= 0.05
                                        ? BorderRadius.zero
                                        : BorderRadius.circular(radius),
                                    child: child,
                                  ),
                                );
                              },
                            ),
                          Positioned.fill(
                            child: FadeTransition(
                              key: const ValueKey<String>(
                                'fullscreen_video_chrome_fade',
                              ),
                              opacity: _routeFade,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Positioned.fromRect(
                                    rect: gestureRect,
                                    child: Listener(
                                      behavior: HitTestBehavior.translucent,
                                      onPointerSignal: _handlePointerSignal,
                                      child: MouseRegion(
                                        cursor: _controlsVisible
                                            ? (defaultTargetPlatform ==
                                                      TargetPlatform.windows
                                                  ? SystemMouseCursors.basic
                                                  : SystemMouseCursors.click)
                                            : SystemMouseCursors.none,
                                        child: GestureDetector(
                                          key: const ValueKey<String>(
                                            'fullscreen_video_gesture_surface',
                                          ),
                                          excludeFromSemantics: true,
                                          behavior: HitTestBehavior.opaque,
                                          onTapDown: (details) =>
                                              _lastPointerPosition =
                                                  gestureRect.topLeft +
                                                  details.localPosition,
                                          onTap: _toggleControls,
                                          onDoubleTapDown: (details) {
                                            _doubleTapPosition =
                                                details.localPosition;
                                            _doubleTapViewportWidth = max(
                                              1,
                                              gestureRect.width,
                                            );
                                          },
                                          onDoubleTap: _handleDoubleTap,
                                          onLongPressStart: (_) =>
                                              unawaited(_startTemporarySpeed()),
                                          onLongPressEnd: (_) => unawaited(
                                            _restoreTemporarySpeed(),
                                          ),
                                          onLongPressCancel: () => unawaited(
                                            _restoreTemporarySpeed(),
                                          ),
                                          onPanStart: (details) =>
                                              _handlePanStart(
                                                details,
                                                Size(
                                                  max(1, viewportSize.width),
                                                  max(1, viewportSize.height),
                                                ),
                                              ),
                                          onPanUpdate: _handlePanUpdate,
                                          onPanEnd: (_) =>
                                              _handlePanEnd(cancelled: false),
                                          onPanCancel: () =>
                                              _handlePanEnd(cancelled: true),
                                          child: SessionVideoControlsTarget(
                                            label: controlsLabel,
                                            controlsVisible: _controlsVisible,
                                            onToggle: _toggleControls,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (subtitleEnabled)
                                    AnimatedPositioned(
                                      left: max(24.0, viewPadding.left + 12),
                                      right: max(24.0, viewPadding.right + 12),
                                      bottom: _controlsVisible
                                          ? controlBarHeight + 16
                                          : 24 + viewPadding.bottom,
                                      duration:
                                          MediaQuery.disableAnimationsOf(
                                            context,
                                          )
                                          ? Duration.zero
                                          : kAppFadeDuration,
                                      curve: kAppFadeCurve,
                                      child: IgnorePointer(
                                        child: _FullscreenVideoSubtitleOverlay(
                                          session: activeSession,
                                          positionGate: _positionGate!,
                                        ),
                                      ),
                                    ),
                                  _buildFeedback(),
                                  if (transport.playbackError != null)
                                    AppOperationFeedback(
                                      key: const ValueKey<String>(
                                        'fullscreen_video_error_feedback',
                                      ),
                                      message: localizedPlaybackErrorText(
                                        languageProvider,
                                        transport.playbackError!,
                                        useAsmrOneText:
                                            track?.isRemoteAsmr ?? false,
                                      ),
                                      actionLabel: languageProvider.tr('retry'),
                                      onAction: () {
                                        _showControls();
                                        unawaited(
                                          _playback.toggleSessionPlayPause(
                                            widget.sessionId,
                                          ),
                                        );
                                      },
                                    ),
                                  Builder(
                                    builder: (context) => _buildControls(
                                      context,
                                      activeSession,
                                      playing: transport.playing,
                                      loading: transport.loading,
                                      hasError: transport.playbackError != null,
                                      title:
                                          track?.displayName ??
                                          activeSession.currentTrackPath,
                                      padding: controlBarPadding,
                                      height: controlBarHeight,
                                      stackVolumeControls: stackVolumeControls,
                                      stackUtilityControls:
                                          stackUtilityControls,
                                    ),
                                  ),
                                ],
                              ),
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
        ),
      ),
    );
  }

  Widget _buildFeedback() {
    return IgnorePointer(
      child:
          ValueListenableBuilder<
            ({
              IconData icon,
              double? progress,
              String? label,
              Alignment alignment,
            })?
          >(
            valueListenable: _feedback,
            builder: (context, feedback, _) {
              final reducedMotion = MediaQuery.disableAnimationsOf(context);
              final primaryColor = Theme.of(context).colorScheme.primary;
              return AnimatedSwitcher(
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: AppInteractionEffects.of(context).buildScaleTransition(
                    scale: Tween<double>(
                      begin: 0.88,
                      end: 1.0,
                    ).animate(animation),
                    child: child,
                  ),
                ),
                key: const ValueKey<String>(
                  'fullscreen_video_gesture_feedback',
                ),
                duration: reducedMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 180),
                child: feedback == null
                    ? const SizedBox.shrink(
                        key: ValueKey<String>(
                          'fullscreen_video_feedback_empty',
                        ),
                      )
                    : Align(
                        key: ValueKey<Alignment>(feedback.alignment),
                        alignment: feedback.alignment,
                        child: feedback.label == null
                            ? Material(
                                key: const ValueKey<String>(
                                  'fullscreen_video_feedback_card',
                                ),
                                color: Colors.black.withValues(alpha: 0.70),
                                shape: const CircleBorder(),
                                clipBehavior: Clip.antiAlias,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.white.withValues(
                                        alpha: 0.14,
                                      ),
                                      width: 0.75,
                                    ),
                                  ),
                                  child: SizedBox.square(
                                    dimension: 68,
                                    child: Stack(
                                      fit: StackFit.expand,
                                      alignment: Alignment.center,
                                      children: [
                                        if (feedback.progress != null)
                                          Padding(
                                            padding: const EdgeInsets.all(4),
                                            child: CircularProgressIndicator(
                                              value: feedback.progress!,
                                              strokeWidth: 3,
                                              strokeCap: StrokeCap.round,
                                              backgroundColor: Colors.white
                                                  .withValues(alpha: 0.18),
                                              valueColor:
                                                  AlwaysStoppedAnimation<Color>(
                                                    primaryColor,
                                                  ),
                                            ),
                                          ),
                                        Center(
                                          child: Icon(
                                            feedback.icon,
                                            color: Colors.white,
                                            size: 30,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              )
                            : Material(
                                key: const ValueKey<String>(
                                  'fullscreen_video_feedback_card',
                                ),
                                color: Colors.black.withValues(alpha: 0.74),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    AppDesignTokens.of(context).radiusSection,
                                  ),
                                  side: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.14),
                                    width: 0.75,
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 12,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      SizedBox.square(
                                        dimension: 44,
                                        child: Stack(
                                          fit: StackFit.expand,
                                          alignment: Alignment.center,
                                          children: [
                                            if (feedback.progress != null)
                                              CircularProgressIndicator(
                                                value: feedback.progress!,
                                                strokeWidth: 3,
                                                strokeCap: StrokeCap.round,
                                                backgroundColor: Colors.white
                                                    .withValues(alpha: 0.18),
                                                valueColor:
                                                    AlwaysStoppedAnimation<
                                                      Color
                                                    >(primaryColor),
                                              ),
                                            Center(
                                              child: Icon(
                                                feedback.icon,
                                                color: Colors.white,
                                                size: 24,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        feedback.label!,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          fontFeatures: [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                      ),
              );
            },
          ),
    );
  }

  Widget _buildControls(
    BuildContext context,
    PlaybackSessionSnapshot session, {
    required bool playing,
    required bool loading,
    required bool hasError,
    required String title,
    required EdgeInsets padding,
    required double height,
    required bool stackVolumeControls,
    required bool stackUtilityControls,
  }) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final playLabel = i18n.tr(
      hasError
          ? 'retry_playback'
          : playing
          ? 'pause'
          : 'play',
    );
    final primaryColor = cs.primary;
    final onPrimaryColor = cs.onPrimary;
    final subtitles = ref.read(playbackSubtitleServiceProvider);
    final hasPrevious = _playback.hasSessionAdjacentTrack(
      widget.sessionId,
      forward: false,
    );
    final hasNext = _playback.hasSessionAdjacentTrack(
      widget.sessionId,
      forward: true,
    );
    const exitButtonSize = 48.0;
    const exitButtonOffset =
        (AppPageHeaderMetrics.buttonSize - exitButtonSize) / 2;
    const utilityButtonSize = 38.0;
    const speedButtonHeight = 36.0;
    final exitTooltip = i18n.tr('exit_fullscreen');
    final exitCorner = tokens.iconButtonRadiusFor(exitButtonSize);
    final titleLeftInset = max(
      16.0,
      MediaQuery.paddingOf(context).left + AppPageHeaderMetrics.padding.left,
    );
    final overlayBorderColor = Colors.white.withValues(alpha: 0.14);
    final overlayFillColor = Colors.white.withValues(alpha: 0.10);

    Widget trackButton({
      required bool previous,
      required bool enabled,
    }) => PrimaryTransportButton(
      key: previous
          ? const ValueKey<String>('fullscreen_video_previous')
          : const ValueKey<String>('fullscreen_video_next'),
      shortcut: previous ? 'Ctrl + ←' : 'Ctrl + →',
      tooltip: i18n.tr(previous ? 'previous_track' : 'next_track'),
      enabled: enabled,
      onPressed: () {
        _showControls();
        unawaited(
          AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
        );
        unawaited(
          previous
              ? _playback.seekSessionToPrev(widget.sessionId)
              : _playback.seekSessionToNext(widget.sessionId),
        );
      },
      iconSize: 26,
      constraints: const BoxConstraints.tightFor(width: 44, height: 44),
      icon: previous ? Icons.skip_previous_rounded : Icons.skip_next_rounded,
    );

    final speedButton = Consumer(
      builder: (context, ref, _) {
        final speed = ref.watch(
          playbackSessionProvider(session.id).select(
            (value) => value?.effectiveSpeed ?? session.effectiveSpeed,
          ),
        );
        final isDefaultSpeed = (speed - 1.0).abs() < 0.001;
        final label = formatSpeedValue(speed);
        return Tooltip(
          message: '${i18n.tr('playback_speed')} $label',
          child: TextButton(
            key: const ValueKey('fullscreen_video_speed'),
            onPressed: () {
              _showControls();
              const options = PlaybackFacade.playbackSpeedOptions;
              final current = _playback.sessionById(session.id)?.speed;
              final next = options.firstWhere(
                (value) => value > (current ?? speed) + 0.001,
                orElse: () => options.first,
              );
              unawaited(_playback.setSessionSpeed(session.id, next));
            },
            style: appCompactTextButtonStyle(
              shape: tokens.buttonShape.copyWith(
                side: BorderSide(
                  color: isDefaultSpeed
                      ? overlayBorderColor
                      : primaryColor.withValues(alpha: 0.45),
                  width: 0.75,
                ),
              ),
              minWidth: 54,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              foregroundColor: isDefaultSpeed ? Colors.white : primaryColor,
              textStyle: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ).copyWith(
              maximumSize: const WidgetStatePropertyAll(
                Size(88, speedButtonHeight),
              ),
              backgroundColor: WidgetStatePropertyAll(
                isDefaultSpeed
                    ? overlayFillColor
                    : primaryColor.withValues(alpha: 0.22),
              ),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label, maxLines: 1),
            ),
          ),
        );
      },
    );

    Widget buildSubtitleSlot({EdgeInsetsGeometry padding = EdgeInsets.zero}) =>
        ListenableBuilder(
          listenable: subtitles,
          builder: (context, _) {
            if (!subtitles.hasKnownSubtitle(session.currentTrackPath)) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: padding,
              child: IconButton(
                key: const ValueKey('fullscreen_video_subtitle_toggle'),
                tooltip: i18n.tr(
                  _subtitleEnabled ? 'turn_off_subtitle' : 'turn_on_subtitle',
                ),
                isSelected: _subtitleEnabled,
                selectedIcon: const Icon(Icons.closed_caption_rounded),
                icon: const Icon(Icons.closed_caption_off_rounded),
                style: appCompactIconButtonStyle(
                  size: utilityButtonSize,
                  foregroundColor: _subtitleEnabled
                      ? primaryColor
                      : Colors.white.withValues(alpha: 0.90),
                  backgroundColor: _subtitleEnabled
                      ? primaryColor.withValues(alpha: 0.24)
                      : overlayFillColor,
                  shape: tokens
                      .iconButtonShapeFor(utilityButtonSize)
                      .copyWith(
                        side: BorderSide(
                          color: _subtitleEnabled
                              ? primaryColor.withValues(alpha: 0.48)
                              : overlayBorderColor,
                          width: 0.75,
                        ),
                      ),
                ),
                onPressed: () {
                  _showControls();
                  ref
                      .read(subtitleSettingsProvider.notifier)
                      .toggleShowSubtitles(session.id);
                },
              ),
            );
          },
        );

    final transportCluster = IconButtonTheme(
      data: IconButtonThemeData(
        style: appButtonPressInk(
          appCompactIconButtonStyle(size: 44, iconSize: 26),
          appPressedTint(cs),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ValueListenableBuilder<bool>(
            valueListenable: _pastRestartThreshold,
            builder: (context, pastRestartThreshold, _) => trackButton(
              previous: true,
              enabled: hasPrevious || pastRestartThreshold,
            ),
          ),
          const SizedBox(width: 4),
          Container(
            decoration: sessionDetailPlayButtonDecoration(
              context,
              primaryColor,
              enabled: true,
              buttonSize: 48,
            ),
            child: AppPlaybackTooltip(
              message: playLabel,
              shortcut: 'Space',
              child: IconButton(
                key: const ValueKey<String>('fullscreen_video_play_pause'),
                tooltip: playLabel,
                onPressed: () {
                  _showControls();
                  unawaited(
                    AppInteractionFeedback.trigger(
                      AppInteractionFeedbackType.confirmation,
                    ),
                  );
                  unawaited(_playback.toggleSessionPlayPause(widget.sessionId));
                },
                style: appTransportIconButtonStyle(
                  playbackIconColors(foregroundColor: onPrimaryColor).copyWith(
                    fixedSize: const WidgetStatePropertyAll(Size.square(48)),
                    minimumSize: const WidgetStatePropertyAll(Size.square(48)),
                    shape: WidgetStatePropertyAll(
                      tokens.iconButtonShapeFor(48),
                    ),
                    padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                  ),
                ),
                iconSize: 30,
                constraints: const BoxConstraints.tightFor(
                  width: 48,
                  height: 48,
                ),
                icon: RepaintBoundary(
                  child: AppPlaybackIconTransition(
                    child: loading && !hasError
                        ? SizedBox.square(
                            key: const ValueKey('loading'),
                            dimension: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 3,
                              color: onPrimaryColor,
                            ),
                          )
                        : Icon(
                            hasError
                                ? Icons.refresh_rounded
                                : playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            key: ValueKey((hasError, playing)),
                          ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          trackButton(previous: false, enabled: hasNext),
        ],
      ),
    );

    final volumeCapsule = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: stackVolumeControls
            ? 280.0
            : playbackSecondaryControlsWidth -
                  playbackSecondaryControlButtonWidth +
                  4.0,
      ),
      child: SizedBox(
        height: _volumeCapsuleHeight,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: Colors.white.withValues(alpha: 0.08),
            shape: tokens.buttonShape.copyWith(
              side: BorderSide(
                color: Colors.white.withValues(alpha: 0.10),
                width: 0.75,
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: SessionVolumeControls(
              session: session,
              playback: _playback,
              volumePreview: _volumePreview,
              onInteractionStart: _beginControlInteraction,
              onInteractionEnd: _endControlInteraction,
              onOperationFailure: _showOperationFailure,
            ),
          ),
        ),
      ),
    );

    final bottomControlsRow = stackVolumeControls
        ? Column(
            children: [
              SizedBox(
                height: _controlRowHeight,
                width: double.infinity,
                child: stackUtilityControls
                    ? Center(child: transportCluster)
                    : Stack(
                        alignment: Alignment.center,
                        children: [
                          Align(
                            alignment: Alignment.centerLeft,
                            child: buildSubtitleSlot(),
                          ),
                          transportCluster,
                          Align(
                            alignment: Alignment.centerRight,
                            child: speedButton,
                          ),
                        ],
                      ),
              ),
              const SizedBox(height: _controlRowSpacing),
              Center(child: volumeCapsule),
              if (stackUtilityControls) ...[
                const SizedBox(height: _controlRowSpacing),
                SizedBox(
                  height: _utilityRowHeight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      speedButton,
                      buildSubtitleSlot(
                        padding: const EdgeInsets.only(left: 8),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          )
        : SizedBox(
            height: _controlRowHeight,
            child: Row(
              children: [
                transportCluster,
                const SizedBox(width: 12),
                Container(
                  width: 1,
                  height: 20,
                  color: Colors.white.withValues(alpha: 0.22),
                ),
                const SizedBox(width: 12),
                speedButton,
                buildSubtitleSlot(padding: const EdgeInsets.only(left: 6)),
                const SizedBox(width: 12),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: volumeCapsule,
                  ),
                ),
              ],
            ),
          );

    final controls = AnimatedOpacity(
      curve: kAppFadeCurve,
      key: const ValueKey<String>('fullscreen_video_controls'),
      opacity: _controlsVisible ? 1 : 0,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : kAppFadeDuration,
      child: IgnorePointer(
        ignoring: !_controlsVisible,
        child: Stack(
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: MouseRegion(
                onEnter: (_) => _setControlsHovered(true),
                onExit: (_) => _setControlsHovered(false),
                child: AppPageHeaderTransition(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: 0.72),
                          Colors.black.withValues(alpha: 0.36),
                          Colors.transparent,
                        ],
                        stops: const [0.0, 0.55, 1.0],
                      ),
                    ),
                    // The app retains system-bar insets while immersive mode is
                    // active, so use the same top origin as other page headers.
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: max(
                          12.0,
                          MediaQuery.paddingOf(context).right +
                              AppPageHeaderMetrics.padding.right +
                              exitButtonOffset,
                        ),
                        top: max(
                          12.0,
                          MediaQuery.paddingOf(context).top +
                              AppPageHeaderMetrics.padding.top +
                              exitButtonOffset,
                        ),
                        bottom: 20,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(
                                left: titleLeftInset,
                                right: 12,
                              ),
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                  shadows: AppOverlayIconButton.iconShadows,
                                ),
                              ),
                            ),
                          ),
                          Semantics(
                            container: true,
                            label: TooltipVisibility.of(context)
                                ? null
                                : exitTooltip,
                            child: DecoratedBox(
                              key: const ValueKey<String>(
                                'fullscreen_video_exit_plate',
                              ),
                              decoration: BoxDecoration(
                                shape: exitCorner == null
                                    ? BoxShape.circle
                                    : BoxShape.rectangle,
                                borderRadius: exitCorner == null
                                    ? null
                                    : BorderRadius.circular(exitCorner),
                                color: Colors.black.withValues(alpha: 0.42),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.18),
                                  width: 0.75,
                                ),
                              ),
                              child: AppOverlayIconButton(
                                key: const ValueKey<String>(
                                  'fullscreen_video_exit',
                                ),
                                tooltip: exitTooltip,
                                onPressed: _requestExit,
                                buttonSize: exitButtonSize,
                                icon: const Icon(Icons.fullscreen_exit_rounded),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: height + _bottomScrimOverhang,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.32),
                        Colors.black.withValues(alpha: 0.72),
                        Colors.black.withValues(alpha: 0.90),
                      ],
                      stops: const [0.0, 0.34, 0.70, 1.0],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: height,
              child: MouseRegion(
                onEnter: (_) => _setControlsHovered(true),
                onExit: (_) => _setControlsHovered(false),
                child: SizedBox.expand(
                  key: const ValueKey<String>('fullscreen_video_control_bar'),
                  child: Padding(
                    padding: padding,
                    child: Column(
                      children: [
                        SliderTheme(
                          data: sessionDetailProgressSliderTheme(
                            context,
                            primaryColor,
                          ),
                          child: TickerMode(
                            enabled: _controlsVisible,
                            child: SessionProgressBar(
                              key: const ValueKey('fullscreen_video_progress'),
                              session: session,
                              playback: _playback,
                              inlineTimecodes:
                                  MediaQuery.orientationOf(context) ==
                                  Orientation.landscape,
                              onSeekStart: _beginControlInteraction,
                              onSeekCancel: _endControlInteraction,
                              onManualSeek: (_) {
                                _clearSkipTarget();
                                _endControlInteraction();
                              },
                            ),
                          ),
                        ),
                        const SizedBox(height: _controlRowSpacing),
                        bottomControlsRow,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return ExcludeFocus(
      excluding: !_controlsVisible,
      child: ExcludeSemantics(excluding: !_controlsVisible, child: controls),
    );
  }
}

class _FullscreenVideoSubtitleOverlay extends ConsumerWidget {
  const _FullscreenVideoSubtitleOverlay({
    required this.session,
    required this.positionGate,
  });

  final PlaybackSessionSnapshot session;
  final PlaybackPositionUiGate positionGate;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(subtitleSettingsProvider);
    return PlaybackSubtitleCueBuilder(
      session: session,
      positionGate: positionGate,
      builder: (context, text) => LayoutBuilder(
        builder: (context, constraints) {
          final maxTextWidth = max(
            0.0,
            min(720.0, constraints.maxWidth) - 40.0,
          );
          return Center(
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 140),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              child: text == null
                  ? const SizedBox.shrink(
                      key: ValueKey<String>('fullscreen_video_subtitle_empty'),
                    )
                  : KeyedSubtree(
                      key: ValueKey<String>('fullscreen_video_subtitle_$text'),
                      child: KeyedSubtree(
                        key: const ValueKey<String>(
                          'fullscreen_video_subtitle_overlay',
                        ),
                        child: SubtitleWindowVisual(
                          settings: settings,
                          text: text,
                          maxTextWidth: maxTextWidth,
                          animateChanges: false,
                        ),
                      ),
                    ),
            ),
          );
        },
      ),
    );
  }
}
