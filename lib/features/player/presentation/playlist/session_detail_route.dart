import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/presentation/app_orientation_controller.dart';
import '../../../../app/presentation/app_presentation_providers.dart';
import '../../../../app/presentation/audio_ui_controllers.dart';
import '../../../../app/state/app_runtime_providers.dart';
import '../../../../core/ui/cover_image_retention.dart';
import '../../../../core/ui/ui_interaction_coordinator.dart';
import '../../../../core/ui/visual_settings_providers.dart';
import '../../../../core/widgets/app_dialog.dart' show ModalScrimPainter;
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/interaction_effects.dart';
import '../../../library/presentation/library_providers.dart';
import '../../../settings/presentation/settings_providers.dart';
import '../playback_providers.dart';
import 'playlist_video_widgets.dart' show isSessionVideoReady;
import 'session_cover_transition.dart';
import 'session_detail_controls.dart';
import 'session_detail_page.dart';

PageRoute<void> buildSessionDetailRoute({
  required String sessionId,
  BuildContext? coverOrigin,
}) {
  final source =
      coverOrigin == null || MediaQuery.disableAnimationsOf(coverOrigin)
      ? null
      : findSessionCoverAnchor(coverOrigin, sessionId);
  var effectiveSource = source;
  String? sourceTrackPath;
  ImageProvider<Object>? detailCoverProvider;
  if (effectiveSource != null) {
    final container = ProviderScope.containerOf(
      effectiveSource.context,
      listen: false,
    );
    final session = container
        .read(playbackFacadeProvider)
        .sessionSnapshotById(sessionId);
    sourceTrackPath = session?.currentTrackPath;
    if (sourceTrackPath != null) {
      final track = container
          .read(audioPathCoordinatorProvider)
          .trackByPath(sourceTrackPath);
      final allowVideo =
          container.read(settingsStateProvider).value?.allowVideoPlayback ??
          true;
      final isVideoBackdrop = allowVideo && track?.isVideo == true;
      if (isVideoBackdrop &&
          session != null &&
          isSessionVideoReady(session, track)) {
        // Video detail has no cover anchor to land on; skip cloning/decoding
        // and use the smooth sheet-lift entrance immediately.
        effectiveSource = null;
      } else {
        final coverPath = container
            .read(libraryFacadeProvider)
            .resolvedPlaybackCoverPathForTrack(track);
        if (coverPath != null && coverPath.isNotEmpty) {
          detailCoverProvider = detailCoverImageProvider(
            coverPath: coverPath,
            resolution: container.read(coverImageResolutionProvider),
            isVideoBackdrop: isVideoBackdrop,
          );
        }
      }
    }
  }
  return SessionDetailRoute(
    sessionId: sessionId,
    source: effectiveSource,
    sourceTrackPath: sourceTrackPath,
    detailCoverProvider: detailCoverProvider,
  );
}

class SessionDetailRoute extends AppPreparedPageRoute<void>
    implements SessionDetailControls {
  static const _portraitRestoreTimeout = Duration(milliseconds: 500);
  static const double _sheetEntranceLiftFraction = 0.038;
  static const double _minMidFlightUpgradeSpan = 0.12;
  static const double interactiveReadyThreshold =
      SessionDetailControls.interactiveReadyThreshold;

  SessionDetailRoute({
    required this.sessionId,
    SessionCoverAnchorState? source,
    String? sourceTrackPath,
    ImageProvider<Object>? detailCoverProvider,
  }) : _source = source,
       _sourceTrackPath = sourceTrackPath,
       super(
         slide: false,
         transitionDuration: AppInteractionEffects.forPlatform(
           defaultTargetPlatform,
         ).sessionDetailPushDuration,
         reverseTransitionDuration: AppInteractionEffects.forPlatform(
           defaultTargetPlatform,
         ).sessionDetailPopDuration,
         pageBuilder: (context, animation, secondaryAnimation) =>
             SessionDetailPage(sessionId: sessionId, routeAnimation: animation),
         transitionsBuilder: (_, animation, secondaryAnimation, child) => child,
       ) {
    final bounds = source?.bounds();
    _sourceImage = bounds == null ? null : source?.decodedImage?.clone();
    // A laid-out placeholder cannot fly. Use the regular sheet entrance and
    // let the page load its own cover after the transition.
    _sourceBounds = _sourceImage == null ? null : bounds;
    if (_sourceBounds != null && detailCoverProvider != null) {
      _startDetailCoverResolution(detailCoverProvider);
    }
  }

  final String sessionId;
  final SessionCoverAnchorState? _source;
  final String? _sourceTrackPath;
  Rect? _sourceBounds;
  late final ui.Image? _sourceImage;
  ui.Image? _detailHighResImage;
  ImageStream? _detailCoverStream;
  ImageStreamListener? _detailCoverListener;
  bool _disposed = false;
  @override
  final detailCoverKey = GlobalKey<SessionCoverAnchorState>();
  final _viewportKey = GlobalKey();
  final _fadeKey = GlobalKey();
  final _flight = ValueNotifier<SessionCoverFlight?>(null);
  final _dismissBackdrop = ProxyAnimation();
  @override
  ValueNotifier<bool>? segmentPanelExpandedNotifier;
  SessionCoverAnchorState? _flightStart;
  SessionCoverAnchorState? _flightEnd;
  final ProxyAnimation _progressProxy = ProxyAnimation();
  CurvedAnimation? _progressCurve;
  bool _interactiveExit = false;
  Animation<Offset>? _sheetSlide;
  Animation<double> get _progress {
    if (_progressProxy.parent == null ||
        identical(_progressProxy.parent, kAlwaysDismissedAnimation)) {
      final parent = animation;
      if (parent != null) {
        _progressProxy.parent = _interactiveExit
            ? parent
            : (_progressCurve ??= CurvedAnimation(
                parent: parent,
                curve: kAppSpringCurve,
                reverseCurve: Curves.easeInCubic,
              ));
      }
    }
    return _progressProxy;
  }

  Animation<Offset> get _sheetOffset => _sheetSlide ??=
      _SheetEntranceOffsetAnimation(_progress, _sheetEntranceLiftFraction);

  @override
  void setExitReleaseVelocity(double velocityFraction) {
    _interactiveExit = true;
    final parent = animation;
    if (parent != null) {
      _progressProxy.parent = parent;
    }
    super.setExitReleaseVelocity(velocityFraction);
  }

  bool _reducedMotion = false;
  bool _revealBehind = false;
  bool _entryPrepared = false;
  bool _entryFlightEnded = false;
  bool _closing = false;
  ui.FlutterView? _view;
  (Size, double)? _viewMetrics;
  AppOrientationController? _orientationController;
  late PlaylistUiController _playlist;
  late Set<SessionCoverAnchorState> _coverTargets;
  final _restoringPortrait = ValueNotifier(false);
  final _closePreparation = Object();
  Completer<void>? _portraitReady;
  Future<void>? _exitPreparation;
  Future<void>? _returnFrame;
  bool _portraitRestoreTimedOut = false;
  bool _popPending = false;

  @override
  ui.Image? coverPreviewFor(String trackPath) => _sourceTrackPath == trackPath
      ? (_detailHighResImage ?? _sourceImage)
      : null;

  @override
  bool hasHighResCoverPreview(String trackPath) =>
      _sourceTrackPath == trackPath && _detailHighResImage != null;

  void _startDetailCoverResolution(ImageProvider<Object> requested) {
    final retained = retainedCoverImageFor(requested);
    final provider = retained != null && retained.isAdequate
        ? retained.provider
        : requested;
    restoreRetainedCoverImage(provider);
    final stream = provider.resolve(ImageConfiguration.empty);
    var resolvedSynchronously = false;
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, synchronousCall) {
        retainCoverImage(
          provider,
          ImageConfiguration.empty,
          stream: stream,
          info: info,
        );
        final decoded = info.image.clone();
        info.dispose();
        stream.removeListener(listener);
        if (identical(_detailCoverStream, stream)) {
          _detailCoverStream = null;
          _detailCoverListener = null;
        }
        if (synchronousCall) {
          resolvedSynchronously = true;
          if (_detailHighResImage == null && !_disposed) {
            _detailHighResImage = decoded;
          } else {
            decoded.dispose();
          }
          return;
        }
        _applyMidFlightHighResCover(decoded);
      },
      onError: (_, _) {
        stream.removeListener(listener);
        if (identical(_detailCoverStream, stream)) {
          _detailCoverStream = null;
          _detailCoverListener = null;
        }
      },
    );
    _detailCoverStream = stream;
    _detailCoverListener = listener;
    stream.addListener(listener);
    if (resolvedSynchronously) {
      _detailCoverStream = null;
      _detailCoverListener = null;
    }
  }

  void _applyMidFlightHighResCover(ui.Image decoded) {
    if (_disposed || _detailHighResImage != null || _entryFlightEnded) {
      decoded.dispose();
      return;
    }
    final flight = _flight.value;
    if (flight == null) {
      _detailHighResImage = decoded;
      return;
    }
    if (flight.reverse) {
      decoded.dispose();
      return;
    }
    final start = animation?.value ?? 0.0;
    final remaining = (1.0 - start).clamp(0.0, 1.0);
    if (!_reducedMotion && remaining < _minMidFlightUpgradeSpan) {
      // Avoid a 1-2 frame sharpness snap right at landing; let the landed
      // cover crossfade smoothly from the retained high-res image instead.
      decoded.dispose();
      return;
    }
    _detailHighResImage = decoded;
    final coverDuration = AppInteractionEffects.forPlatform(
      defaultTargetPlatform,
    ).sessionDetailPushDuration;
    final span = (120 / coverDuration.inMilliseconds).clamp(0.0, remaining);
    final upgradeOpacity = _reducedMotion || span <= 0.02
        ? kAlwaysCompleteAnimation
        : animation!.drive(
            CurveTween(
              curve: Interval(
                start,
                (start + span).clamp(start, 1.0),
                curve: kAppFadeCurve,
              ),
            ),
          );
    flight.upgradedImage?.dispose();
    _flight.value = SessionCoverFlight(
      image: flight.image,
      upgradedImage: decoded.clone(),
      upgradeOpacity: upgradeOpacity,
      from: flight.from,
      to: flight.to,
      fromRadius: flight.fromRadius,
      toRadius: flight.toRadius,
      progress: flight.progress,
      reverse: false,
    );
  }

  bool get preparingForExit => _exitPreparation != null;

  @override
  bool get requiresPortraitRestore {
    final view = _view;
    if (defaultTargetPlatform != TargetPlatform.android || view == null) {
      return false;
    }
    return view.physicalSize.width > view.physicalSize.height;
  }

  @override
  Future<void> prepareForExit() {
    final pending = _exitPreparation;
    if (pending != null) return pending;
    if (!requiresPortraitRestore || _portraitRestoreTimedOut) {
      return Future<void>.value();
    }
    return _exitPreparation = _restorePortrait();
  }

  Future<void> _restorePortrait() async {
    final ready = _portraitReady = Completer<void>();
    _restoringPortrait.value = true;
    try {
      try {
        // Android can acknowledge the request without changing view metrics.
        await Future.wait([
          _orientationController!.setPlaybackDetailVisible(false),
          ready.future,
        ]).timeout(_portraitRestoreTimeout);
      } on TimeoutException {
        _portraitRestoreTimedOut = requiresPortraitRestore;
      }
      if (isActive && !requiresPortraitRestore) {
        // Lay out the returning page in the same portrait frame that confirms
        // the resize. The detail is still fully opaque within its own content.
        await (_closing && isCurrent
            ? (_returnFrame ??= _paintReturnPage())
            : WidgetsBinding.instance.endOfFrame);
      }
    } finally {
      if (!ready.isCompleted) ready.complete();
      _portraitReady = null;
      _exitPreparation = null;
      if (!_disposed) _restoringPortrait.value = false;
    }
  }

  bool get _canRequestClose {
    final anim = animation;
    if (anim == null || anim.status == AnimationStatus.completed) return true;
    return anim.status == AnimationStatus.forward &&
        anim.value >= interactiveReadyThreshold;
  }

  Future<void> _paintReturnPage() {
    _playlist.requestCarouselSnap(sessionId, immediately: true);
    if (_reducedMotion) return Future<void>.value();
    _setRevealBehind(true);
    return WidgetsBinding.instance.endOfFrame;
  }

  @override
  Future<void> requestClose() async {
    if (_closing || !isCurrent || !_canRequestClose) {
      return;
    }
    if (willHandlePopInternally) {
      navigator?.pop();
      return;
    }
    _closing = true;
    final interaction = UiInteractionCoordinator.instance;
    interaction.beginInteraction(_closePreparation, deferVisualUpdates: true);
    var popped = false;
    try {
      _clearFlight();
      await prepareForExit();
      if (!isCurrent) return;
      await (_returnFrame ??= _paintReturnPage());
      if (!isCurrent) return;
      if (!_reducedMotion && !requiresPortraitRestore) _prepareCoverExit();
      final nav = navigator;
      if (nav != null) {
        popped = true;
        nav.pop();
      }
    } finally {
      _returnFrame = null;
      if (!_disposed && (!popped || isCurrent)) {
        _clearFlight();
        _closing = false;
        _setRevealBehind(false);
      }
      interaction.cancelInteraction(_closePreparation);
    }
  }

  @override
  void didChangeMetrics() {
    final view = _view;
    if (view != null) {
      final metrics = (view.physicalSize, view.devicePixelRatio);
      // Android also sends metrics when orientation policy/insets are applied
      // without resizing the view. Those events must not cancel the flight.
      if (_viewMetrics != metrics) {
        _viewMetrics = metrics;
        _sourceBounds = null;
        _clearFlight();
      }
    }
    if (!requiresPortraitRestore) {
      _portraitRestoreTimedOut = false;
      final ready = _portraitReady;
      if (ready != null && !ready.isCompleted) ready.complete();
    }
  }

  @override
  bool didPop(void result) {
    if (willHandlePopInternally) return super.didPop(result);
    if (_exitPreparation == null &&
        (!requiresPortraitRestore || _portraitRestoreTimedOut)) {
      final didPop = super.didPop(result);
      if (didPop && _dismissBackdrop.value > 0) {
        _dismissBackdrop.parent = animation!.drive(
          Tween<double>(begin: 0, end: _dismissBackdrop.value),
        );
      }
      return didPop;
    }
    if (!_popPending) {
      _popPending = true;
      unawaited(
        prepareForExit().then((_) {
          _popPending = false;
          if (isCurrent) navigator?.pop();
        }),
      );
    }
    return false;
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    _view = View.of(context);
    _viewMetrics ??= (_view!.physicalSize, _view!.devicePixelRatio);
    final container = ProviderScope.containerOf(context, listen: false);
    _orientationController = container.read(appOrientationControllerProvider);
    _playlist = container.read(playlistUiControllerProvider);
    _coverTargets = container.read(sessionCoverTargetsProvider);
    _reducedMotion = MediaQuery.disableAnimationsOf(context);
    if (!_entryPrepared) {
      _entryPrepared = true;
      animation.addStatusListener(_handleFlightStatus);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!isActive) return;
        if (_sourceBounds != null) {
          _prepareCoverEntry(
            container
                .read(playbackFacadeProvider)
                .sessionById(sessionId)
                ?.currentTrackPath,
          );
        }
        if (animation.status == AnimationStatus.completed) {
          _entryFlightEnded = true;
        }
      });
    }
    final page = PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (willHandlePopInternally) {
          navigator?.pop();
          return;
        }
        final panelExpanded = segmentPanelExpandedNotifier;
        if (panelExpanded != null && panelExpanded.value) {
          panelExpanded.value = false;
          return;
        }
        // Use the same preparation as the close button before popping.
        unawaited(requestClose());
      },
      child: super.buildPage(context, animation, secondaryAnimation),
    );
    // Keep the fade and flight on the cached page subtree. ModalRoute rebuilds
    // its buildTransitions wrapper on every tick.
    return _buildMotion(page);
  }

  Widget _buildMotion(
    Widget child,
  ) => ValueListenableBuilder<SessionCoverFlight?>(
    valueListenable: _flight,
    child: AppPreparedFadeTransition(
      key: _fadeKey,
      opacity: _progress,
      child: child,
    ),
    builder: (context, flight, fadedPage) => SizedBox.expand(
      key: _viewportKey,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Paint a pure translucent scrim outside the page fade instead of a
          // full-screen live BackdropFilter during drag-to-dismiss and exit.
          IgnorePointer(
            child: CustomPaint(
              painter: ModalScrimPainter(
                kSecondaryOverlayConfig.scrimColor(context, 1.0),
                _dismissBackdrop,
              ),
            ),
          ),
          AppSlideTransition(
            position:
                (_reducedMotion ||
                    flight != null ||
                    (_sourceBounds != null && !_entryFlightEnded))
                ? const AlwaysStoppedAnimation<Offset>(Offset.zero)
                : _sheetOffset,
            child: fadedPage,
          ),
          if (flight != null)
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  key: const ValueKey('session_detail_cover_flight'),
                  painter: flight,
                ),
              ),
            ),
          _buildPortraitRestoreFeedback(),
        ],
      ),
    ),
  );

  Widget _buildPortraitRestoreFeedback() => ValueListenableBuilder<bool>(
    valueListenable: _restoringPortrait,
    builder: (context, restoring, _) => IgnorePointer(
      ignoring: !restoring,
      child: AbsorbPointer(
        child: AnimatedOpacity(
          key: const ValueKey('session_detail_restoring_portrait'),
          duration: _reducedMotion ? Duration.zero : kAppMotionFast,
          opacity: restoring ? 1 : 0,
          child: ColoredBox(
            color: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.18),
          ),
        ),
      ),
    ),
  );

  void _prepareCoverEntry(String? trackPath) {
    final source = _source;
    final sourceBounds = _sourceBounds;
    final image = trackPath == null ? null : coverPreviewFor(trackPath);
    if (_reducedMotion ||
        animation?.status != AnimationStatus.forward ||
        source == null ||
        sourceBounds == null ||
        image == null) {
      return;
    }
    final detail = detailCoverKey.currentState;
    final detailBounds = detail?.bounds(
      within: _fadeKey.currentContext?.findRenderObject(),
    );
    if (detail == null || detailBounds == null) {
      _sourceBounds = null;
      _entryFlightEnded = true;
      final detailStream = _detailCoverStream;
      final detailListener = _detailCoverListener;
      if (detailStream != null && detailListener != null) {
        detailStream.removeListener(detailListener);
      }
      _detailCoverStream = null;
      _detailCoverListener = null;
      changedInternalState();
      return;
    }
    // The destination can use the same decoded thumbnail while its own
    // image request is deferred or waiting for a larger decode.
    _startFlight(source, sourceBounds, detail, detailBounds, image.clone());
  }

  SessionCoverAnchorState? _findCoverExitTarget() {
    final source = _source;
    final mountedSource = source?.mounted == true ? source : null;
    final candidates = {
      if (mountedSource?.widget.isDock == true) mountedSource!,
      ..._targetsAt(SessionCoverLocation.routedDock),
      ..._targetsAt(SessionCoverLocation.dock),
      if (mountedSource?.widget.location == SessionCoverLocation.playlist)
        mountedSource!,
      ..._targetsAt(SessionCoverLocation.playlist),
    };
    for (final target in candidates) {
      if (!target.mounted || target.widget.sessionId != sessionId) continue;
      final bounds = target.bounds();
      if (bounds == null || target.decodedImage == null) continue;
      return target;
    }
    return null;
  }

  void _prepareCoverExit() {
    final detail = detailCoverKey.currentState;
    final detailBounds = detail?.bounds();
    final image = detail?.decodedImage;
    if (detail == null || detailBounds == null || image == null) return;
    final target = _findCoverExitTarget();
    final bounds = target?.bounds();
    if (target == null || bounds == null) return;
    _startFlight(
      detail,
      detailBounds,
      target,
      bounds,
      image.clone(),
      reverse: true,
    );
  }

  Iterable<SessionCoverAnchorState> _targetsAt(SessionCoverLocation location) =>
      _coverTargets.where((anchor) => anchor.widget.location == location);

  void _startFlight(
    SessionCoverAnchorState start,
    Rect from,
    SessionCoverAnchorState end,
    Rect to,
    ui.Image image, {
    bool reverse = false,
  }) {
    final viewport =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null || !viewport.attached) {
      image.dispose();
      return;
    }
    Rect toViewport(Rect bounds) => Rect.fromPoints(
      viewport.globalToLocal(bounds.topLeft),
      viewport.globalToLocal(bounds.bottomRight),
    );
    _flightStart = start;
    _flightEnd = end;
    start.setInFlight(true);
    end.setInFlight(true);
    _flight.value = SessionCoverFlight(
      image: image,
      from: toViewport(from),
      to: toViewport(to),
      fromRadius: start.widget.radius,
      toRadius: end.widget.radius,
      progress: _progress,
      reverse: reverse,
    );
  }

  void _handleFlightStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _entryFlightEnded = true;
      _clearFlight();
    } else if (status == AnimationStatus.dismissed) {
      _clearFlight();
    }
  }

  void _clearFlight() {
    final flight = _flight.value;
    if (flight == null) return;
    if (!flight.reverse) {
      _entryFlightEnded = true;
    }
    _flightStart?.setInFlight(false);
    _flightEnd?.setInFlight(false);
    _flightStart = null;
    _flightEnd = null;
    _flight.value = null;
    flight.image.dispose();
    flight.upgradedImage?.dispose();
  }

  @override
  void beginInteractiveDismiss(Animation<double> dragProgress) {
    if (!isCurrent || _closing || requiresPortraitRestore) return;
    _setRevealBehind(true);
    _dismissBackdrop.parent = dragProgress;
  }

  @override
  void endInteractiveDismiss() {
    if (_closing) return;
    _setRevealBehind(false);
  }

  void _setRevealBehind(bool value) {
    if (_revealBehind == value) return;
    _revealBehind = value;
    if (!value) _dismissBackdrop.parent = kAlwaysDismissedAnimation;
    if (overlayEntries.isNotEmpty) overlayEntries.first.opaque = opaque;
  }

  @override
  bool get opaque => !_revealBehind;

  @override
  void dispose() {
    _disposed = true;
    UiInteractionCoordinator.instance.cancelInteraction(_closePreparation);
    final detailStream = _detailCoverStream;
    final detailListener = _detailCoverListener;
    if (detailStream != null && detailListener != null) {
      detailStream.removeListener(detailListener);
    }
    _detailCoverStream = null;
    _detailCoverListener = null;
    final ready = _portraitReady;
    if (ready != null && !ready.isCompleted) ready.complete();
    animation?.removeStatusListener(_handleFlightStatus);
    _sheetSlide = null;
    _progressProxy.parent = null;
    _progressCurve?.dispose();
    _progressCurve = null;
    _sourceImage?.dispose();
    _detailHighResImage?.dispose();
    _detailHighResImage = null;
    _clearFlight();
    _flight.dispose();
    _restoringPortrait.dispose();
    unawaited(_orientationController?.setPlaybackDetailVisible(false));
    super.dispose();
  }
}

class _SheetEntranceOffsetAnimation extends Animation<Offset>
    with AnimationWithParentMixin<double> {
  _SheetEntranceOffsetAnimation(this.parent, this.liftFraction);

  @override
  final Animation<double> parent;
  final double liftFraction;

  @override
  Offset get value {
    final status = parent.status;
    if (status == AnimationStatus.dismissed) {
      return Offset.zero;
    }
    if (status == AnimationStatus.reverse) {
      // Continue gliding softly downward during dismiss instead of freezing
      // midair at the release pixel.
      return Offset(0, liftFraction * 0.65 * (1.0 - parent.value));
    }
    return Offset(0, liftFraction * (1.0 - parent.value));
  }
}
