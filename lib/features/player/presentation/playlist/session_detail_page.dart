import '../../../../core/widgets/operation_feedback.dart';
import 'dart:async';
import '../../../library/presentation/library_providers.dart';
import '../playback_providers.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/presentation/app_presentation_providers.dart';
import '../../../../app/state/app_runtime_providers.dart';
import '../../../../core/media/music_track.dart';
import '../../../../core/ui/ui_interaction_coordinator.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/marquee_text.dart';
import '../../../../core/widgets/top_page_header.dart';
import '../../application/playback_session_snapshot.dart';

import 'session_detail_controls.dart';
import 'session_detail_scaffold.dart';
import 'session_detail_theme.dart';

class SessionDetailPage extends ConsumerStatefulWidget {
  const SessionDetailPage({
    super.key,
    required this.sessionId,
    this.routeAnimation,
  });

  final String sessionId;
  final Animation<double>? routeAnimation;

  @override
  ConsumerState<SessionDetailPage> createState() => _SessionDetailPageState();
}

// A projection of the existing snapshot; transport changes belong to controls.
class _DetailStructure {
  const _DetailStructure(this.session);

  final PlaybackSessionSnapshot? session;

  @override
  bool operator ==(Object other) =>
      other is _DetailStructure &&
      session?.id == other.session?.id &&
      session?.currentTrackPath == other.session?.currentTrackPath &&
      session?.loadedPath == other.session?.loadedPath &&
      session?.currentQueueIndex == other.session?.currentQueueIndex &&
      session?.queueVersion == other.session?.queueVersion &&
      session?.playbackQueue == other.session?.playbackQueue &&
      session?.positionStream == other.session?.positionStream &&
      (identical(
            session?.customQueueTracks,
            other.session?.customQueueTracks,
          ) ||
          ((session?.queueVersion ?? 0) != 0 &&
              session?.queueVersion == other.session?.queueVersion) ||
          listEquals(
            session?.customQueueTracks,
            other.session?.customQueueTracks,
          ));

  @override
  int get hashCode => Object.hash(
    session?.id,
    session?.currentTrackPath,
    session?.loadedPath,
    session?.currentQueueIndex,
    session?.queueVersion,
    session?.playbackQueue?.contentSignature ?? session?.playbackQueue,
    session?.positionStream,
  );
}

class _SessionDetailPageState extends ConsumerState<SessionDetailPage>
    with WidgetsBindingObserver {
  Animation<double>? _routeAnimation;
  final ValueNotifier<bool> _transitionActive = ValueNotifier(true);
  final ValueNotifier<bool> _inputLocked = ValueNotifier(true);
  final ValueNotifier<bool> _segmentPanelExpandedNotifier = ValueNotifier(
    false,
  );
  String? _cachedTrackPath;
  MusicTrack? _cachedTrack;
  String? _cachedCoverScope;
  ({int epoch, int revision})? _cachedCoverRevision;
  String? _initialCoverPath;
  Future<String?>? _cachedCoverFuture;
  int _coverResolveGeneration = 0;
  String get _coverCommitKey =>
      'session_detail_${identityHashCode(this)}_cover';
  String get _focusNotificationCommitKey =>
      'session_detail_${identityHashCode(this)}_focus';
  late final ActiveSessionDetailIdsNotifier _activeSessionDetailIdsNotifier;

  SessionDetailControls? _boundDetailRoute;

  void _bindDetailRoute() {
    final appRoute = readAppRoute(context);
    final route = appRoute is SessionDetailControls ? appRoute : null;
    if (identical(_boundDetailRoute, route)) return;
    if (_boundDetailRoute?.segmentPanelExpandedNotifier ==
        _segmentPanelExpandedNotifier) {
      _boundDetailRoute?.segmentPanelExpandedNotifier = null;
    }
    _boundDetailRoute = route;
    route?.segmentPanelExpandedNotifier = _segmentPanelExpandedNotifier;
  }

  @override
  void initState() {
    super.initState();
    _activeSessionDetailIdsNotifier = ref.read(
      activeSessionDetailIdsProvider.notifier,
    );
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _activeSessionDetailIdsNotifier.push(widget.sessionId);
        final notifications = ref.read(notificationFacadeProvider);
        if (notifications.focusedSessionId != widget.sessionId) {
          UiInteractionCoordinator.instance.scheduleCommit(
            key: _focusNotificationCommitKey,
            canRun: () => mounted && !_transitionActive.value,
            commit: () {
              if (mounted) {
                notifications.setFocusedSession(widget.sessionId);
              }
            },
          );
        }
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bindDetailRoute();
    _syncRouteAnimation();
  }

  @override
  void didUpdateWidget(covariant SessionDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.routeAnimation, widget.routeAnimation)) {
      _syncRouteAnimation();
    }
  }

  void _syncRouteAnimation() {
    final animation = MediaQuery.disableAnimationsOf(context)
        ? null
        : widget.routeAnimation;
    if (!identical(animation, _routeAnimation)) {
      _routeAnimation?.removeStatusListener(_handleEnterStatus);
      _routeAnimation?.removeListener(_updateTransitionFlags);
      _routeAnimation = animation;
      animation?.addStatusListener(_handleEnterStatus);
      animation?.addListener(_updateTransitionFlags);
    }
    _updateTransitionFlags();
  }

  void _handleEnterStatus(AnimationStatus _) => _updateTransitionFlags();

  void _updateTransitionFlags() {
    final animation = _routeAnimation;
    final status = animation?.status ?? AnimationStatus.completed;
    final isTransitioning = status != AnimationStatus.completed;
    final isInputLocked =
        isTransitioning &&
        !(status == AnimationStatus.forward &&
            (animation?.value ?? 0.0) >=
                SessionDetailControls.interactiveReadyThreshold);
    if (_transitionActive.value != isTransitioning) {
      _transitionActive.value = isTransitioning;
      if (!isTransitioning) {
        UiInteractionCoordinator.instance.scheduleCommitFrame();
      }
    }
    if (_inputLocked.value != isInputLocked) {
      _inputLocked.value = isInputLocked;
    }
  }

  @override
  void dispose() {
    if (_boundDetailRoute?.segmentPanelExpandedNotifier ==
        _segmentPanelExpandedNotifier) {
      _boundDetailRoute?.segmentPanelExpandedNotifier = null;
    }
    _boundDetailRoute = null;
    _coverResolveGeneration++;
    UiInteractionCoordinator.instance.cancelCommit(_coverCommitKey);
    UiInteractionCoordinator.instance.cancelCommit(_focusNotificationCommitKey);
    WidgetsBinding.instance.removeObserver(this);
    _segmentPanelExpandedNotifier.dispose();
    _transitionActive.dispose();
    _inputLocked.dispose();
    _routeAnimation?.removeStatusListener(_handleEnterStatus);
    _routeAnimation?.removeListener(_updateTransitionFlags);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _activeSessionDetailIdsNotifier.pop(widget.sessionId);
    });
    super.dispose();
  }

  @override
  void didChangeMetrics() => _boundDetailRoute?.didChangeMetrics();

  void _close() {
    final route = _boundDetailRoute;
    if (route == null) {
      Navigator.of(context).pop();
    } else {
      route.requestClose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final playback = ref.read(playbackFacadeProvider);
    final paths = ref.read(audioPathCoordinatorProvider);
    final structure = ref
        .watch(
          playbackSessionProvider(
            widget.sessionId,
          ).select((value) => _DetailStructure(value)),
        )
        .session;
    if (structure == null) {
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      return Scaffold(
        body: Column(
          children: [
            TopPageHeader(
              title: i18n.tr('playback_unavailable'),
              showFadeMask: false,
              leading: IconButton(
                key: const ValueKey('session_detail_close_button'),
                onPressed: _close,
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                icon: const Icon(Icons.keyboard_arrow_down_rounded),
              ),
            ),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: AppEmptyState(
                    icon: Icons.music_off_rounded,
                    title: i18n.tr('playback_session_unavailable'),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final session = playback.sessionSnapshotById(widget.sessionId) ?? structure;
    final trackPath = session.currentTrackPath;
    final library = ref.read(libraryFacadeProvider);
    // MusicTrack equality omits remote credits, covers and subtitle URLs.
    ref.watch(
      libraryStateProvider.select(
        (state) => (
          ObjectKey(paths.trackByPath(trackPath)),
          session.isPlaybackQueue ? null : state.value?.structureRevision,
        ),
      ),
    );
    final detailTrack = paths.trackByPath(trackPath);
    final coverCache = library.coverArtworkCacheService;
    final coverScope =
        coverCache.coverSearchKeyForTrack(detailTrack, trackPath: trackPath) ??
        trackPath;
    final coverRevision = ref.watch(
      coverGenerationProvider.select(
        (_) => coverCache.revisionForScope(coverScope),
      ),
    );
    if (_cachedCoverFuture == null ||
        _cachedTrackPath != trackPath ||
        !identical(_cachedTrack, detailTrack) ||
        _cachedCoverScope != coverScope ||
        _cachedCoverRevision != coverRevision) {
      _cachedTrackPath = trackPath;
      _cachedTrack = detailTrack;
      _cachedCoverScope = coverScope;
      _cachedCoverRevision = coverRevision;
      final resolveGeneration = ++_coverResolveGeneration;
      _initialCoverPath = library.resolvedPlaybackCoverPathForTrack(
        detailTrack,
      );
      final cachedPlaybackFuture = detailTrack == null
          ? null
          : coverCache.cachedFutureForPlaybackTrack(detailTrack);
      final coordinator = UiInteractionCoordinator.instance;
      coordinator.cancelCommit(_coverCommitKey);
      if (cachedPlaybackFuture != null) {
        _cachedCoverFuture = cachedPlaybackFuture;
      } else {
        final initialPath = _initialCoverPath;
        _cachedCoverFuture = SynchronousFuture(initialPath);
        // Display indexed artwork first; discovery and extraction must
        // not compete with the route's moving first frames.
        if (detailTrack != null) {
          coordinator.scheduleCommit(
            key: _coverCommitKey,
            canRun: () => mounted && !_transitionActive.value,
            commit: () {
              if (!mounted || resolveGeneration != _coverResolveGeneration) {
                return;
              }
              final coverFuture = library.playbackCoverPathFutureForTrack(
                detailTrack,
              );
              if (initialPath == null || initialPath.isEmpty) {
                setState(() {
                  _cachedCoverFuture = coverFuture;
                });
                return;
              }
              // Avoid replacing the Future (and rebuilding theme/background/cover)
              // when background verification confirms the already displayed cover.
              unawaited(
                coverFuture.then(
                  (resolvedPath) {
                    if (!mounted ||
                        resolveGeneration != _coverResolveGeneration ||
                        resolvedPath == _initialCoverPath) {
                      return;
                    }
                    setState(() {
                      _initialCoverPath = resolvedPath;
                      _cachedCoverFuture = SynchronousFuture(resolvedPath);
                    });
                  },
                  onError: (_, _) {
                    // Keep the already displayed initial artwork on lookup error.
                  },
                ),
              );
            },
          );
        }
      }
    }
    final coverPathFuture = _cachedCoverFuture!;

    final detailContent = SessionDetailTheme(
      coverPathFuture: coverPathFuture,
      initialCoverPath: _initialCoverPath,
      requestKey: (session.id, trackPath),
      coverRevision: (
        scope: coverScope,
        epoch: coverRevision.epoch,
        revision: coverRevision.revision,
      ),
      queueColorValue: session.playbackQueue?.colorValue,
      transitionActive: _transitionActive,
      child: ValueListenableBuilder<bool>(
        valueListenable: _inputLocked,
        builder: (context, isInputLocked, child) =>
            IgnorePointer(ignoring: isInputLocked, child: child),
        child: ValueListenableBuilder<bool>(
          valueListenable: _transitionActive,
          builder: (context, isTransitioning, child) => TickerMode(
            enabled: !isTransitioning,
            child: MarqueePauseScope(isPaused: isTransitioning, child: child!),
          ),
          child: SessionDetailScaffold(
            session: session,
            track: detailTrack,
            initialCoverPath: _initialCoverPath,
            coverPathFuture: coverPathFuture,
            transitionActive: _transitionActive,
            detailCoverKey: _boundDetailRoute?.detailCoverKey,
            coverPreview: _boundDetailRoute?.coverPreviewFor(trackPath),
            deferCoverOverlays: _routeAnimation != null,
            segmentPanelExpandedNotifier: _segmentPanelExpandedNotifier,
            onClose: _close,
          ),
        ),
      ),
    );
    if (_boundDetailRoute != null) {
      return detailContent;
    }
    return ValueListenableBuilder<bool>(
      valueListenable: _segmentPanelExpandedNotifier,
      child: detailContent,
      builder: (context, expanded, child) => PopScope<void>(
        canPop: !expanded,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (ModalRoute.of(context)?.willHandlePopInternally == true) {
            Navigator.of(context).pop();
            return;
          }
          if (_segmentPanelExpandedNotifier.value) {
            _segmentPanelExpandedNotifier.value = false;
          }
        },
        child: child!,
      ),
    );
  }
}
