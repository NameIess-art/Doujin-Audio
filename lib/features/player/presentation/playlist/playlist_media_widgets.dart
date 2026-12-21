import 'dart:math' as math;
import 'dart:ui' as ui show Image, PathMetric;

import '../../../library/presentation/library_providers.dart';
import '../../../settings/presentation/settings_providers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/presentation/app_presentation_providers.dart';
import '../../../../app/state/app_runtime_providers.dart';
import '../../../../core/media/music_track.dart';
import '../../../../core/ui/visual_settings_providers.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/async_cover_image.dart';
import '../../application/playback_session_snapshot.dart';
import '../playback_position_ui_gate.dart';
import '../playback_providers.dart';
import '../session_video_surface.dart';
import '../session_video_viewport.dart';
import 'playlist_shared_helpers.dart';
import 'playlist_video_widgets.dart';
import 'session_cover_transition.dart';

class SessionHeroArtwork extends ConsumerWidget {
  const SessionHeroArtwork({
    super.key,
    required this.session,
    required this.height,
    required this.track,
    required this.coverPathFuture,
    this.initialCoverPath,
    this.coverAnchorKey,
    this.coverPreview,
    this.coverPreviewHighRes = false,
    this.coverLanded = true,
    this.mountVideoSurface = true,
  });

  final PlaybackSessionSnapshot session;
  final double height;
  final MusicTrack? track;
  final Future<String?> coverPathFuture;
  final String? initialCoverPath;
  final GlobalKey<SessionCoverAnchorState>? coverAnchorKey;
  final ui.Image? coverPreview;
  final bool coverPreviewHighRes;
  final bool coverLanded;
  final bool mountVideoSurface;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.read(libraryFacadeProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final sessionId = session.id;
    final cs = Theme.of(context).colorScheme;
    final allowVideoPlayback = ref.watch(
      settingsStateProvider.select((s) => s.value?.allowVideoPlayback ?? true),
    );
    final videoReady =
        allowVideoPlayback && isSessionVideoReady(session, track);
    final showVideoSurface = videoReady && mountVideoSurface;
    final coverResolution = ref.watch(coverImageResolutionProvider);
    final preview = coverPreview == null
        ? null
        : RawImage(
            key: const ValueKey('session_detail_cover_preview'),
            image: coverPreview,
            fit: BoxFit.cover,
          );
    Widget buildCoverFrame(
      BuildContext context,
      Widget child,
      int? frame,
      bool synchronous,
    ) {
      final ready = coverLanded && (synchronous || frame != null);
      if (ready && coverPreviewHighRes) return child;
      return _SessionCoverUpgradeFade(
        ready: ready,
        preview: preview!,
        child: child,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final displayWidth = constraints.maxWidth;
        final isVideoBackdrop = allowVideoPlayback && track?.isVideo == true;
        final coverCacheWidth = isVideoBackdrop
            ? 200
            : coverCacheWidthForResolution(coverResolution);
        final coverPoster = Stack(
          fit: StackFit.expand,
          children: [
            TickerMode(
              // Do not freeze a cover image's loading fade mid-frame while the
              // detail route is transitioning.
              enabled: true,
              child: AsyncLocalCoverImage(
                deferLoadDuringInteraction: true,
                onImageError:
                    library.coverArtworkCacheService.reportArtworkReadFailure,
                future: coverPathFuture,
                requestKey: (
                  sessionId,
                  track?.path ?? session.currentTrackPath,
                ),
                initialPath: initialCoverPath,
                cacheWidth: coverCacheWidth,
                useDefaultCacheWidth: false,
                fit: BoxFit.cover,
                fallbackBuilder: preview == null ? null : (_) => preview,
                resolvedFrameBuilder: preview == null ? null : buildCoverFrame,
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  key: const ValueKey('session_detail_cover_vignette_fade'),
                  opacity: coverLanded ? 1 : 0,
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : kAppMotionSlow,
                  curve: Curves.easeOutQuad,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: 0.1),
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.2),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );

        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: height),
          child: Container(
            key: ValueKey('session_detail_cover_$sessionId'),
            width: displayWidth,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: cs.onSurface.withValues(alpha: 0.12),
                width: 0.5,
              ),
            ),
            child: Material(
              type: MaterialType.transparency,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: RepaintBoundary(
                // Match the pixels inside the frame's border padding.
                child: SessionCoverAnchor(
                  key: coverAnchorKey,
                  sessionId: sessionId,
                  radius: 16,
                  enabled: !videoReady,
                  child: SessionVideoViewport(
                    videoReady: showVideoSurface,
                    inlineBorderRadius: 16,
                    surfaceBuilder: (_) => NativeSessionVideoSurface(
                      sessionId: sessionId,
                      nativeRepository: ref
                          .read(playbackFacadeProvider)
                          .nativeRepository,
                    ),
                    onFullscreen: (handoff) => showSessionVideoFullscreen(
                      context,
                      ref,
                      sessionId: sessionId,
                      trackPath: track!.path,
                      handoff: handoff,
                    ),
                    fullscreenTooltip: i18n.tr('fullscreen'),
                    controlsLabel: i18n.tr('video_controls'),
                    poster: isVideoBackdrop
                        ? SessionVideoBlurredBackdrop(child: coverPoster)
                        : coverPoster,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class SessionCoverThumbnail extends ConsumerStatefulWidget {
  const SessionCoverThumbnail({
    super.key,
    required this.sessionId,
    required this.track,
    required this.coverCacheWidth,
    this.dimension = playlistCoverSize,
  });

  final String sessionId;
  final MusicTrack? track;
  final int? coverCacheWidth;
  final double dimension;

  @override
  ConsumerState<SessionCoverThumbnail> createState() =>
      _SessionCoverThumbnailState();
}

class _SessionCoverThumbnailState extends ConsumerState<SessionCoverThumbnail> {
  Future<String?>? _coverFuture;
  MusicTrack? _lastTrack;
  Object? _lastCoverRevision;
  String? _initialPath;

  @override
  Widget build(BuildContext context) {
    final library = ref.read(libraryFacadeProvider);
    final cache = library.coverArtworkCacheService;
    final track = widget.track;
    final scope = track == null
        ? null
        : cache.coverSearchKeyForTrack(track) ?? track.path;
    final folderScope = track == null
        ? null
        : cache.coverScopeFolderForTrack(track);
    final revision = scope == null
        ? null
        : ref.watch(
            coverGenerationProvider.select(
              (_) => (
                cache.revisionForScope(scope),
                folderScope == null ? null : cache.revisionForScope(folderScope),
              ),
            ),
          );
    if (_coverFuture == null ||
        !identical(_lastTrack, track) ||
        _lastCoverRevision != revision) {
      _lastTrack = track;
      _lastCoverRevision = revision;
      _initialPath = track == null
          ? null
          : library.resolvedPlaybackCoverPathForTrack(track);
      // Admit discovery through the same bounded queue as library artwork;
      // deferring image decode alone still starts source work during layout.
      _coverFuture = ref
          .read(libraryCoverUiControllerProvider)
          .deferredPlaybackCover(track, context: context);
    }
    final cover = AsyncLocalCoverImage(
      browseThumbnail: true,
      deferLoadDuringInteraction: true,
      onImageError: cache.reportArtworkReadFailure,
      future: _coverFuture!,
      requestKey: (widget.sessionId, track?.path),
      initialPath: _initialPath,
      retryFutureBuilder: () => ref
          .read(libraryCoverUiControllerProvider)
          .deferredPlaybackCover(widget.track, context: context),
      cacheWidth: widget.coverCacheWidth,
      useDefaultCacheWidth: widget.coverCacheWidth != null,
      fit: BoxFit.cover,
      fallbackBuilder: (_) => CoverFallbackArtwork(iconSize: widget.dimension),
    );
    return SizedBox.square(
      key: ValueKey<String>('playlist_cover_${widget.sessionId}'),
      dimension: widget.dimension,
      child: SessionCoverAnchor(
        sessionId: widget.sessionId,
        radius: widget.dimension / 2,
        location: SessionCoverLocation.playlist,
        child: CoverArtworkFrame(
          borderRadius: BorderRadius.circular(widget.dimension / 2),
          child: cover,
        ),
      ),
    );
  }
}

const double kCoverProgressStrokeWidth = 2.5;
const double kCoverProgressGap = 0.0;

double coverProgressInnerDimension(
  double outerDimension, {
  double strokeWidth = kCoverProgressStrokeWidth,
  double gap = kCoverProgressGap,
}) {
  return (outerDimension - 2 * (strokeWidth + gap)).clamp(0.0, double.infinity);
}

class SessionCoverProgressRing extends ConsumerStatefulWidget {
  const SessionCoverProgressRing({
    super.key,
    this.session,
    this.sessionId,
    this.size,
    this.width,
    this.height,
    this.borderRadius,
    required this.child,
    this.activeColor,
    this.trackColor,
    this.strokeWidth = kCoverProgressStrokeWidth,
    this.gap = kCoverProgressGap,
  });

  final PlaybackSessionSnapshot? session;
  final String? sessionId;
  final double? size;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final Widget child;
  final Color? activeColor;
  final Color? trackColor;
  final double strokeWidth;
  final double gap;

  @override
  ConsumerState<SessionCoverProgressRing> createState() =>
      _SessionCoverProgressRingState();
}

class _CoverRingGeometryCache {
  (Size, double, double)? key;
  RRect? rrect;
  Path? basePath;
  ui.PathMetric? firstMetric;
  final Paint trackPaint = Paint()..style = PaintingStyle.stroke;
  final Paint progressPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
}

class _SessionCoverProgressRingState
    extends ConsumerState<SessionCoverProgressRing> {
  PlaybackPositionUiGate? _positionGate;
  PlaybackSessionSnapshot? _lastSession;
  final ValueNotifier<int> _quantizedStep = ValueNotifier<int>(0);
  final _CoverRingGeometryCache _geometryCache = _CoverRingGeometryCache();
  int _stepResolution = 720;
  bool _positionAnimationEnabled = true;
  bool get _animatePosition => defaultTargetPlatform == TargetPlatform.android;

  PlaybackSessionSnapshot? _resolveSession() {
    final id = widget.sessionId;
    if (id != null && (_animatePosition || widget.session == null)) {
      return ref.read(playbackFacadeProvider).sessionSnapshotById(id) ??
          widget.session;
    }
    return widget.session;
  }

  int _computeQuantizedStep() {
    final snapshot = _positionGate?.value;
    final duration = snapshot?.duration;
    if (snapshot == null || duration == null || duration.inMilliseconds <= 0) {
      return 0;
    }
    final clamped =
        (_positionGate!.displayPosition.inMilliseconds /
                duration.inMilliseconds)
            .clamp(0.0, 1.0);
    if (clamped <= 0.0) return 0;
    if (clamped >= 0.999) return _stepResolution + 1;
    return 1 + (clamped * _stepResolution).round();
  }

  void _handlePositionTick() {
    _quantizedStep.value = _computeQuantizedStep();
  }

  void _syncGate(PlaybackSessionSnapshot? session) {
    if (session == null) {
      _positionGate?.removeListener(_handlePositionTick);
      _positionGate?.dispose();
      _positionGate = null;
      _lastSession = null;
      _quantizedStep.value = 0;
      return;
    }

    if (_positionGate == null) {
      _positionGate = PlaybackPositionUiGate(
        session: session,
        includeBufferedPosition: false,
        minUpdateInterval: const Duration(milliseconds: 50),
        animatePosition: _animatePosition,
        animationStepResolution: _stepResolution,
      )..addListener(_handlePositionTick);
      _positionGate!
        ..positionAnimationEnabled = _positionAnimationEnabled
        ..tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    } else if (_lastSession != session) {
      _positionGate!.updateSession(session);
    }
    _lastSession = session;
    _handlePositionTick();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _positionAnimationEnabled = !MediaQuery.disableAnimationsOf(context);
    if (_positionGate == null) {
      _syncGate(_resolveSession());
    } else {
      _positionGate!
        ..positionAnimationEnabled = _positionAnimationEnabled
        ..tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    }
  }

  @override
  void didUpdateWidget(covariant SessionCoverProgressRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncGate(_resolveSession());
  }

  @override
  void dispose() {
    _positionGate?.removeListener(_handlePositionTick);
    _positionGate?.dispose();
    _positionGate = null;
    _quantizedStep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sessionId = widget.sessionId;
    if (_animatePosition && sessionId != null) {
      ref.listen(playbackSessionProvider(sessionId), (_, session) {
        _syncGate(session ?? widget.session);
      });
    }
    final cs = Theme.of(context).colorScheme;
    final activeColor = widget.activeColor ?? cs.primary;
    final trackColor = widget.trackColor ??
        activeColor.withValues(alpha: 0.18);

    final w = widget.width ?? widget.size ?? playlistCoverSize;
    final h = widget.height ?? widget.size ?? playlistCoverSize;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final circumference = math.max(w, h) * 4.0;
    final nextResolution = (circumference * dpr).round().clamp(180, 360);
    if (_stepResolution != nextResolution) {
      _stepResolution = nextResolution;
      _positionGate?.animationStepResolution = nextResolution;
      final nextStep = _computeQuantizedStep();
      if (_quantizedStep.value != nextStep) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final currentStep = _computeQuantizedStep();
          if (_quantizedStep.value != currentStep) {
            _quantizedStep.value = currentStep;
          }
        });
      }
    }
    final insets = 2 * (widget.strokeWidth + widget.gap);
    final innerW = (w - insets).clamp(0.0, double.infinity);
    final innerH = (h - insets).clamp(0.0, double.infinity);

    return SizedBox(
      width: w,
      height: h,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(width: innerW, height: innerH, child: widget.child),
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _CoverProgressRingPainter(
                    positionGate: _positionGate,
                    quantizedStep: _quantizedStep,
                    geometryCache: _geometryCache,
                    activeColor: activeColor,
                    trackColor: trackColor,
                    strokeWidth: widget.strokeWidth,
                    borderRadius: widget.borderRadius,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CoverProgressRingPainter extends CustomPainter {
  _CoverProgressRingPainter({
    required this.positionGate,
    required this.quantizedStep,
    required this.geometryCache,
    required this.activeColor,
    required this.trackColor,
    required this.strokeWidth,
    this.borderRadius,
  }) : super(repaint: quantizedStep);

  final PlaybackPositionUiGate? positionGate;
  final ValueNotifier<int> quantizedStep;
  final _CoverRingGeometryCache geometryCache;
  final Color activeColor;
  final Color trackColor;
  final double strokeWidth;
  final BorderRadius? borderRadius;

  double get fraction {
    final snapshot = positionGate?.value;
    final duration = snapshot?.duration;
    if (snapshot == null || duration == null || duration.inMilliseconds <= 0) {
      return 0;
    }
    return positionGate!.displayPosition.inMilliseconds /
        duration.inMilliseconds;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final trackPaint = geometryCache.trackPaint
      ..color = trackColor
      ..strokeWidth = strokeWidth;
    final br = borderRadius;
    if (br == null) {
      final center = Offset(size.width / 2, size.height / 2);
      final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
      if (radius <= 0) return;

      canvas.drawCircle(center, radius, trackPaint);

      final clamped = fraction.clamp(0.0, 1.0);
      if (clamped <= 0.0) return;

      final progressPaint = geometryCache.progressPaint
        ..color = activeColor
        ..strokeWidth = strokeWidth;

      if (clamped >= 0.999) {
        canvas.drawCircle(center, radius, progressPaint);
      } else {
        final sweepAngle = clamped * 2 * math.pi;
        const startAngle = -math.pi / 2;
        final rect = Rect.fromCircle(center: center, radius: radius);
        canvas.drawArc(rect, startAngle, sweepAngle, false, progressPaint);
      }
      return;
    }

    // Rounded rectangle progress ring
    final halfStroke = strokeWidth / 2;
    final rectW = math.max(0.0, size.width - strokeWidth);
    final rectH = math.max(0.0, size.height - strokeWidth);
    if (rectW <= 0 || rectH <= 0) return;

    final maxRadius = math.min(rectW, rectH) / 2;
    final r = (br.topLeft.x - halfStroke).clamp(0.0, maxRadius);
    final cacheKey = (size, strokeWidth, r);
    if (geometryCache.key != cacheKey) {
      final rect = Rect.fromLTWH(halfStroke, halfStroke, rectW, rectH);
      final rrect = RRect.fromRectAndRadius(rect, Radius.circular(r));
      final top = rect.top;
      final bottom = rect.bottom;
      final left = rect.left;
      final right = rect.right;
      final cx = rect.center.dx;

      final path = Path()
        ..moveTo(cx, top)
        ..lineTo(right - r, top);
      if (r > 0) {
        path.arcToPoint(Offset(right, top + r), radius: Radius.circular(r));
      }
      path.lineTo(right, bottom - r);
      if (r > 0) {
        path.arcToPoint(Offset(right - r, bottom), radius: Radius.circular(r));
      }
      path.lineTo(left + r, bottom);
      if (r > 0) {
        path.arcToPoint(Offset(left, bottom - r), radius: Radius.circular(r));
      }
      path.lineTo(left, top + r);
      if (r > 0) {
        path.arcToPoint(Offset(left + r, top), radius: Radius.circular(r));
      }
      path.lineTo(cx, top);
      path.close();

      final metrics = path.computeMetrics();
      geometryCache
        ..key = cacheKey
        ..rrect = rrect
        ..basePath = path
        ..firstMetric = metrics.isEmpty ? null : metrics.first;
    }

    final rrect = geometryCache.rrect!;
    canvas.drawRRect(rrect, trackPaint);

    final clamped = fraction.clamp(0.0, 1.0);
    if (clamped <= 0.0) return;

    final progressPaint = geometryCache.progressPaint
      ..color = activeColor
      ..strokeWidth = strokeWidth;

    if (clamped >= 0.999) {
      canvas.drawRRect(rrect, progressPaint);
    } else {
      final metric = geometryCache.firstMetric;
      if (metric != null) {
        final extract = metric.extractPath(0.0, metric.length * clamped);
        canvas.drawPath(extract, progressPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CoverProgressRingPainter oldDelegate) {
    return oldDelegate.positionGate != positionGate ||
        oldDelegate.quantizedStep != quantizedStep ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.borderRadius != borderRadius;
  }
}

class _SessionCoverUpgradeFade extends StatefulWidget {
  const _SessionCoverUpgradeFade({
    required this.ready,
    required this.preview,
    required this.child,
  });

  final bool ready;
  final Widget preview;
  final Widget child;

  @override
  State<_SessionCoverUpgradeFade> createState() =>
      _SessionCoverUpgradeFadeState();
}

class _SessionCoverUpgradeFadeState extends State<_SessionCoverUpgradeFade>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Animation<double>? _opacity;
  bool _completed = false;

  void _syncAnimation({required bool disableAnimations}) {
    if (!widget.ready) {
      _completed = false;
      _controller?.value = 0;
      return;
    }
    if (disableAnimations) {
      _completed = true;
      _controller?.value = 1;
      return;
    }
    if (_completed) return;
    final controller = _controller ??= AnimationController(
      vsync: this,
      duration: kAppMotionFast,
      value: 0,
    )..addStatusListener(_handleStatusChanged);
    _opacity ??= CurvedAnimation(parent: controller, curve: kAppFadeCurve);
    if (!controller.isAnimating && controller.value < 1) {
      controller.forward();
    }
  }

  void _handleStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed && !_completed && mounted) {
      setState(() => _completed = true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation(disableAnimations: MediaQuery.disableAnimationsOf(context));
  }

  @override
  void didUpdateWidget(covariant _SessionCoverUpgradeFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ready != widget.ready) {
      _syncAnimation(
        disableAnimations: MediaQuery.disableAnimationsOf(context),
      );
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_completed) return widget.child;
    return Stack(
      fit: StackFit.expand,
      children: [
        // Keep the thumbnail opaque under the upgrade.
        widget.preview,
        FadeTransition(
          key: const ValueKey('session_detail_cover_upgrade'),
          opacity: _opacity ?? kAlwaysDismissedAnimation,
          child: widget.child,
        ),
      ],
    );
  }
}
