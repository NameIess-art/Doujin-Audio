import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../media/music_track.dart' show MusicTrack;
import '../media/cover_image_resolution.dart';
import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import '../ui/visual_settings_providers.dart';
import '../ui/cover_image_retention.dart';
import '../ui/ui_interaction_coordinator.dart';
import '../ui/warmup_scheduler.dart';
import 'app_brand_icon.dart';
import 'app_transitions.dart';
import 'scroll_activity_gate.dart';

// Path resolution swaps immediately; the decoded frame owns the visible fade.
const Duration kCoverImageTransitionDuration = Duration.zero;
const double kStandardCoverAspectRatio = 4 / 3;

const _browsePrefetchPriority = 1 << 29;
const _inactiveBrowsePriority = 1 << 30;
final _browseDecodes = WarmupScheduler(maxConcurrent: 5, maxQueueSize: 64);
final _browseLoads = <ImageProvider<Object>, _BrowseThumbnailLoad>{};
int _browseLoadId = 0;
int _visibleBrowseDecodeCount = 0;
int _prefetchBrowseDecodeCount = 0;
Duration? _browseDecodeFrameStamp;
Zone? _browseDecodeZone;
int _browseDecodeStartsThisFrame = 0;
Future<void>? _nextBrowseDecodeFrame;

int get _maxVisibleBrowseDecodes =>
    defaultTargetPlatform == TargetPlatform.windows ? 4 : 2;
int get _maxBrowseDecodeStartsPerFrame =>
    defaultTargetPlatform == TargetPlatform.windows ? 4 : 2;

@visibleForTesting
Future<void> get browseThumbnailDecodesIdle => _browseDecodes.idle;

/// Prefetch uses one separate slot and shares the visible frame budget.
Future<void> warmBrowseThumbnail(
  ImageProvider<Object> provider,
  ImageConfiguration configuration, {
  required bool Function() isActive,
  bool Function()? isQueuedEligible,
  int priority = 1000,
  bool prefetch = false,
}) {
  if (!isCurrentCoverImage(provider)) return Future<void>.value();
  final request = (
    priority: prefetch
        ? _browsePrefetchPriority
        : math.min(priority, _browsePrefetchPriority - 1),
    isQueuedEligible: isQueuedEligible,
  );
  final existing = _browseLoads[provider];
  if (existing != null) {
    existing.requesters[isActive] = request;
    if (!prefetch) _browseDecodes.reconsiderPending();
    return existing.result.future;
  }
  final load = _BrowseThumbnailLoad(provider, configuration, ++_browseLoadId);
  load.requesters[isActive] = request;
  _browseLoads[provider] = load;
  unawaited(load.enqueue());
  return load.result.future;
}

Future<void> _waitForNextBrowseDecodeFrame(SchedulerBinding scheduler) {
  if (_nextBrowseDecodeFrame case final pending?) return pending;
  final next = Completer<void>();
  _nextBrowseDecodeFrame = next.future;
  scheduler.scheduleFrameCallback((_) {
    _nextBrowseDecodeFrame = null;
    _browseDecodeFrameStamp = null;
    _browseDecodeStartsThisFrame = 0;
    next.complete();
  });
  return next.future;
}

class _BrowseThumbnailLoad {
  _BrowseThumbnailLoad(this.provider, this.configuration, this.id);

  final ImageProvider<Object> provider;
  final ImageConfiguration configuration;
  final int id;
  final result = Completer<void>();
  final requesters =
      <bool Function(), ({int priority, bool Function()? isQueuedEligible})>{};

  // Avoid O(N^2) viewport matrix traversals during queue priority scans;
  // full viewport visibility is re-checked right before decoding starts.
  int get queuedPriority {
    var best = _inactiveBrowsePriority;
    for (final entry in requesters.entries) {
      final eligible = entry.value.isQueuedEligible;
      if (eligible != null ? eligible() : entry.key()) {
        if (entry.value.priority < best) best = entry.value.priority;
      }
    }
    return best;
  }

  bool _canStart(int priority) {
    // Let stale tasks drain even while all visible slots are occupied.
    if (priority == _inactiveBrowsePriority) return true;
    if (priority < _browsePrefetchPriority) {
      return _visibleBrowseDecodeCount < _maxVisibleBrowseDecodes;
    }
    return _prefetchBrowseDecodeCount == 0 && _visibleBrowseDecodeCount == 0;
  }

  Future<void> enqueue() async {
    while (true) {
      final priority = queuedPriority;
      if (priority == _inactiveBrowsePriority) break;
      final admitted = _browseDecodes.schedule(
        key: 'browse_decode_$id',
        priority: priority,
        priorityResolver: () => queuedPriority,
        canStart: _canStart,
        generation: _browseDecodes.currentGeneration,
        onDiscard: finish,
        task: decode,
      );
      if (admitted) return;
      await _browseDecodes.capacityAvailable;
    }
    finish();
  }

  void finish() {
    if (identical(_browseLoads[provider], this)) _browseLoads.remove(provider);
    if (!result.isCompleted) result.complete();
  }

  Future<void> decode() async {
    final scheduler = SchedulerBinding.instance;
    final priority = queuedPriority;
    if (priority == _inactiveBrowsePriority) return finish();
    final usesVisibleSlot = priority < _browsePrefetchPriority;
    if (usesVisibleSlot) {
      _visibleBrowseDecodeCount++;
    } else {
      _prefetchBrowseDecodeCount++;
    }
    VoidCallback? stopWatching;
    try {
      if (!identical(_browseDecodeZone, Zone.current)) {
        _browseDecodeZone = Zone.current;
        _browseDecodeFrameStamp = null;
        _browseDecodeStartsThisFrame = 0;
      }
      if (_browseDecodeFrameStamp == null &&
          scheduler.schedulerPhase != SchedulerPhase.postFrameCallbacks) {
        await _waitForNextBrowseDecodeFrame(scheduler);
      }
      // Allow a bounded batch of visible decodes to start per vsync frame
      // (2 on mobile, 4 on Windows) so grids populate smoothly without stalling
      // one-by-one across 20+ frames.
      while (true) {
        if (queuedPriority == _inactiveBrowsePriority) return;
        final currentStamp = scheduler.currentSystemFrameTimeStamp;
        if (_browseDecodeFrameStamp != currentStamp) {
          _browseDecodeFrameStamp = currentStamp;
          _browseDecodeStartsThisFrame = 0;
        }
        final frameLimit = usesVisibleSlot ? _maxBrowseDecodeStartsPerFrame : 1;
        if (_nextBrowseDecodeFrame == null &&
            _browseDecodeStartsThisFrame < frameLimit) {
          break;
        }
        await _waitForNextBrowseDecodeFrame(scheduler);
      }
      // Only the selected load may walk render transforms. A visible owner
      // can join an already admitted prefetch while it waits for vsync.
      final visible = requesters.entries.any(
        (entry) =>
            entry.value.priority < _browsePrefetchPriority && entry.key(),
      );
      if (!visible) {
        if (usesVisibleSlot || _visibleBrowseDecodeCount > 0) return;
        final nearby = requesters.entries.any(
          (entry) =>
              entry.value.priority == _browsePrefetchPriority && entry.key(),
        );
        if (!nearby) return;
      }
      if (!isCurrentCoverImage(provider)) return;
      if (hasRetainedCoverImage(provider)) {
        restoreRetainedCoverImage(provider);
        return;
      }
      _browseDecodeStartsThisFrame++;
      final ready = Completer<void>();
      stopWatching = watchCoverRevision(provider, () {
        unawaited(provider.evict(configuration: configuration));
        if (!ready.isCompleted) ready.complete();
      });
      // A repair frees the slot immediately. Keep listening until the first
      // result so a late one-frame decoder does not complete into a disposed stream.
      final stream = provider.resolve(configuration);
      late final ImageStreamListener listener;
      listener = ImageStreamListener(
        (info, _) {
          try {
            retainCoverImage(
              provider,
              configuration,
              stream: stream,
              info: info,
            );
          } finally {
            info.dispose();
            stream.removeListener(listener);
          }
          if (!ready.isCompleted) ready.complete();
        },
        onError: (Object error, StackTrace? stack) {
          stream.removeListener(listener);
          if (!ready.isCompleted) ready.completeError(error, stack);
        },
      );
      stream.addListener(listener);
      await ready.future;
    } catch (error, stack) {
      if (!result.isCompleted && isCurrentCoverImage(provider)) {
        result.completeError(error, stack);
      }
    } finally {
      stopWatching?.call();
      if (usesVisibleSlot) {
        _visibleBrowseDecodeCount--;
      } else {
        _prefetchBrowseDecodeCount--;
      }
      finish();
    }
  }
}

/// Keeps the cover's shadow outside its rounded image clip.
class CoverArtworkFrame extends StatelessWidget {
  const CoverArtworkFrame({
    super.key,
    required this.child,
    this.borderRadius,
    this.clipBehavior = Clip.antiAlias,
    this.showShadow = true,
    this.showBorder = false,
    this.borderColor,
  });

  final Widget child;
  final BorderRadius? borderRadius;
  final Clip clipBehavior;
  final bool showShadow;
  final bool showBorder;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final resolvedBorderRadius =
        borderRadius ??
        BorderRadius.circular(AppDesignTokens.of(context).coverRadius);
    final clipped = ClipRRect(
      borderRadius: resolvedBorderRadius,
      clipBehavior: clipBehavior,
      child: child,
    );
    final framed = !showBorder
        ? clipped
        : DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: resolvedBorderRadius,
              border: Border.all(
                color:
                    borderColor ??
                    appOverlayBorderColor(
                      Theme.of(context).colorScheme,
                      AppDesignTokens.of(context),
                    ),
                width: 0.75,
              ),
            ),
            child: clipped,
          );
    if (!showShadow) return framed;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: resolvedBorderRadius,
        boxShadow: [
          BoxShadow(
            color: Theme.of(context).brightness == Brightness.dark
                ? const Color(0x70000000)
                : const Color(0x3D000000),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: framed,
    );
  }
}

// Full-size artwork follows the selected quality; thumbnails use display pixels.
int? coverCacheWidthForResolution(CoverImageResolution resolution) {
  switch (resolution) {
    case CoverImageResolution.memorySaver:
      return 300;
    case CoverImageResolution.balanced:
      return 600;
    case CoverImageResolution.high:
      return 900;
    case CoverImageResolution.ultraHigh:
      return 1200;
    case CoverImageResolution.original:
      return null;
  }
}

int? coverCacheWidth({
  CoverImageResolution resolution = CoverImageResolution.balanced,
  int? cacheWidth,
  bool useDefaultCacheWidth = true,
}) {
  if (cacheWidth != null) return cacheWidth;
  if (!useDefaultCacheWidth) return null;
  return coverCacheWidthForResolution(resolution);
}

int coverThumbnailCacheWidth({
  required double logicalWidth,
  required double devicePixelRatio,
  required CoverImageResolution resolution,
}) {
  assert(logicalWidth.isFinite && logicalWidth > 0);
  assert(devicePixelRatio.isFinite && devicePixelRatio > 0);
  // Nearby layout sizes share a decode without undersampling the display.
  final width = math.max(
    64,
    (logicalWidth * devicePixelRatio / 64).ceil() * 64,
  );
  final maximumWidth = coverCacheWidthForResolution(resolution);
  return maximumWidth == null ? width : math.min(width, maximumWidth);
}

bool hasDisplayableCoverArtwork(MusicTrack? track, String? resolvedCoverPath) {
  if (resolvedCoverPath?.trim().isNotEmpty == true) return true;
  if (track?.manualCoverPath?.trim().isNotEmpty == true) return true;
  if (track?.coverCachePath?.trim().isNotEmpty == true) return true;
  if (track?.remoteCoverUrl?.trim().isNotEmpty == true) return true;
  return track?.isVideo == true;
}

bool shouldShowPlaylistCoverArtwork(
  MusicTrack? track,
  String? resolvedCoverPath,
) {
  if (track?.isSingle == true && track?.isVideo != true) {
    return hasDisplayableCoverArtwork(track, resolvedCoverPath);
  }
  return track != null;
}

class AsyncCoverImage extends StatefulWidget {
  const AsyncCoverImage({
    super.key,
    required this.future,
    this.requestKey,
    this.initialPath,
    required this.imageBuilder,
    required this.fallbackBuilder,
    this.retryFutureBuilder,
    this.loadingBuilder,
    this.duration = kCoverImageTransitionDuration,
    this.retryDelay = const Duration(seconds: 2),
    this.maxRetryAttempts = 12,
    this.browseThumbnail = false,
  });

  final Future<String?> future;
  final Object? requestKey;
  final String? initialPath;
  final Widget Function(BuildContext context, String path) imageBuilder;
  final WidgetBuilder fallbackBuilder;
  final Future<String?> Function()? retryFutureBuilder;
  final WidgetBuilder? loadingBuilder;
  final Duration duration;
  final Duration retryDelay;
  final int maxRetryAttempts;
  final bool browseThumbnail;

  @override
  State<AsyncCoverImage> createState() => _AsyncCoverImageState();
}

class _AsyncCoverImageState extends State<AsyncCoverImage> {
  String? _resolvedPath;
  bool _isResolved = false;
  int _token = 0;
  int _retryAttempt = 0;
  Timer? _retryTimer;
  ValueListenable<TickerModeData>? _tickerMode;
  bool get _isVisible => _tickerMode?.value.enabled ?? true;

  String get _commitKey => 'async_cover_${identityHashCode(this)}';
  String get _retryCommitKey => '${_commitKey}_retry';

  @override
  void initState() {
    super.initState();
    if (widget.initialPath?.isNotEmpty == true) {
      _resolvedPath = widget.initialPath;
      _isResolved = true;
    }
    _bindFuture(widget.future, keepState: _isResolved);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tickerMode = TickerMode.getValuesNotifier(context);
    if (!identical(tickerMode, _tickerMode)) {
      _tickerMode?.removeListener(_handleVisibilityChanged);
      _tickerMode = tickerMode..addListener(_handleVisibilityChanged);
    }
    _handleVisibilityChanged();
  }

  void _handleVisibilityChanged() {
    if (_isVisible) UiInteractionCoordinator.instance.scheduleCommitFrame();
  }

  @override
  void didUpdateWidget(covariant AsyncCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.future, widget.future)) {
      _retryAttempt = 0;
      final sameRequest =
          widget.requestKey != null &&
          oldWidget.requestKey == widget.requestKey;
      final initialPath = widget.initialPath;
      final hasInitialPath = initialPath != null && initialPath.isNotEmpty;
      if (hasInitialPath &&
          (!sameRequest ||
              oldWidget.initialPath != initialPath ||
              _resolvedPath == null)) {
        _resolvedPath = initialPath;
        _isResolved = true;
      }
      _bindFuture(
        widget.future,
        keepState:
            hasInitialPath ||
            (sameRequest && _resolvedPath != null && _resolvedPath!.isNotEmpty),
      );
    }
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    _tickerMode?.removeListener(_handleVisibilityChanged);
    UiInteractionCoordinator.instance.cancelCommit(_commitKey);
    UiInteractionCoordinator.instance.cancelCommit(_retryCommitKey);
    super.dispose();
  }

  void _bindFuture(
    Future<String?> future, {
    bool keepState = false,
    bool resetRetry = true,
  }) {
    final token = ++_token;
    final preserveResolvedPath =
        keepState && _resolvedPath != null && _resolvedPath!.isNotEmpty;
    _retryTimer?.cancel();
    if (resetRetry) {
      _retryAttempt = 0;
    }
    if (!keepState) {
      // Only initState and didUpdateWidget reset the path, before build.
      _resolvedPath = null;
      _isResolved = false;
    }
    var bindingSynchronously = true;
    void resolve(String? path, {bool failed = false}) {
      if (!mounted || token != _token) return;
      final hasPath = path != null && path.isNotEmpty;
      void applyPath() {
        if (!mounted || token != _token) return;
        final nextPath = hasPath || !preserveResolvedPath
            ? path
            : _resolvedPath;
        if (!_isResolved || _resolvedPath != nextPath) {
          setState(() {
            _resolvedPath = nextPath;
            _isResolved = true;
          });
        }
        if (hasPath) {
          _retryAttempt = 0;
        } else {
          _scheduleRetry(token);
        }
      }

      // A synchronous cache hit must be visible on the first build.
      if (bindingSynchronously && !failed) {
        applyPath();
        return;
      }
      if (_isResolved &&
          hasPath &&
          _resolvedPath == path &&
          _retryAttempt == 0) {
        return;
      }
      UiInteractionCoordinator.instance.scheduleCommit(
        key: _commitKey,
        priority: 20,
        canRun: () => _isVisible,
        allowDuringScroll: true,
        structural: !widget.browseThumbnail && hasPath && _resolvedPath != path,
        commit: applyPath,
      );
    }

    future.then<void>(resolve).catchError((_) => resolve(null, failed: true));
    bindingSynchronously = false;
  }

  void _scheduleRetry(int token) {
    final retryFutureBuilder = widget.retryFutureBuilder;
    if (retryFutureBuilder == null || _retryTimer?.isActive == true) {
      return;
    }
    if (_retryAttempt >= widget.maxRetryAttempts) {
      return;
    }
    final nextAttempt = _retryAttempt + 1;
    _retryTimer = Timer(widget.retryDelay, () {
      if (!mounted || token != _token) return;
      void retry() {
        if (!mounted || token != _token) return;
        if (widget.browseThumbnail &&
            ScrollActivityGate.isFastScrollingWithoutDependencyOf(context)) {
          _retryTimer = null;
          _scheduleRetry(token);
          return;
        }
        _retryAttempt = nextAttempt;
        _bindFuture(retryFutureBuilder(), keepState: true, resetRetry: false);
      }

      UiInteractionCoordinator.instance.scheduleCommit(
        key: _retryCommitKey,
        priority: 20,
        allowDuringScroll: true,
        canRun: () => _isVisible,
        commit: retry,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    Widget content;
    if (_resolvedPath != null && _resolvedPath!.isNotEmpty) {
      content = widget.imageBuilder(context, _resolvedPath!);
    } else if (!_isResolved) {
      content =
          widget.loadingBuilder?.call(context) ??
          CoverLoadingArtwork(placeholder: widget.fallbackBuilder(context));
    } else {
      content = widget.fallbackBuilder(context);
    }

    final child = SizedBox.expand(
      key: ValueKey('$_resolvedPath$_isResolved'),
      child: content,
    );
    if (widget.duration == Duration.zero) return child;

    final duration =
        MediaQuery.disableAnimationsOf(context) ||
            ScrollActivityGate.isScrollingWithoutDependencyOf(context)
        ? Duration.zero
        : kAppFadeDuration;
    // Keep the image element mounted when scrolling changes the duration.
    return AnimatedSwitcher(
      duration: duration,
      switchInCurve: kAppFadeCurve,
      switchOutCurve: kAppFadeCurve,
      transitionBuilder: (child, animation) {
        return FadeTransition(opacity: animation, child: child);
      },
      child: child,
    );
  }
}

class CoverLoadingArtwork extends StatelessWidget {
  const CoverLoadingArtwork({super.key, required this.placeholder});

  final Widget placeholder;

  @override
  Widget build(BuildContext context) => placeholder;
}

class LocalCoverImage extends StatelessWidget {
  const LocalCoverImage({
    super.key,
    this.onImageError,
    this.path,
    this.cacheWidth,
    this.cacheHeight,
    this.useDefaultCacheWidth = true,
    this.browseThumbnail = false,
    this.loadDuringFastScroll = false,
    this.deferLoadDuringInteraction = false,
    this.fit,
    this.alignment = Alignment.center,
    this.color,
    this.colorBlendMode,
    this.filterQuality = FilterQuality.medium,
    this.fallbackBuilder,
    this.resolvedFrameBuilder,
  });

  final String? path;
  final int? cacheWidth;
  final int? cacheHeight;
  final bool useDefaultCacheWidth;
  final bool browseThumbnail;

  /// Admit visible thumbnails through the decode budget during a fast scroll.
  final bool loadDuringFastScroll;
  final bool deferLoadDuringInteraction;
  final BoxFit? fit;
  final AlignmentGeometry alignment;
  final Color? color;
  final BlendMode? colorBlendMode;
  final FilterQuality filterQuality;
  final WidgetBuilder? fallbackBuilder;
  final ImageFrameBuilder? resolvedFrameBuilder;

  final ValueChanged<String>? onImageError;

  @override
  Widget build(BuildContext context) {
    final resolvedPath = path;
    if (resolvedPath == null || resolvedPath.isEmpty) {
      return fallbackBuilder?.call(context) ?? const CoverFallbackArtwork();
    }
    return RetryingFileImage(
      path: resolvedPath,
      onImageError: onImageError,
      cacheWidth: cacheWidth,
      cacheHeight: cacheHeight,
      useDefaultCacheWidth: useDefaultCacheWidth,
      browseThumbnail: browseThumbnail,
      loadDuringFastScroll: loadDuringFastScroll,
      deferLoadDuringInteraction: deferLoadDuringInteraction,
      fit: fit,
      alignment: alignment,
      color: color,
      colorBlendMode: colorBlendMode,
      filterQuality: filterQuality,
      fallbackBuilder: fallbackBuilder ?? (_) => const CoverFallbackArtwork(),
      resolvedFrameBuilder: resolvedFrameBuilder,
    );
  }
}

class AsyncLocalCoverImage extends StatelessWidget {
  const AsyncLocalCoverImage({
    super.key,
    this.onImageError,
    required this.future,
    this.requestKey,
    this.initialPath,
    this.retryFutureBuilder,
    this.cacheWidth,
    this.cacheHeight,
    this.useDefaultCacheWidth = true,
    this.browseThumbnail = false,
    this.loadDuringFastScroll = false,
    this.deferLoadDuringInteraction = false,
    this.fit,
    this.alignment = Alignment.center,
    this.color,
    this.colorBlendMode,
    this.filterQuality = FilterQuality.medium,
    this.duration = kCoverImageTransitionDuration,
    this.fallbackBuilder,
    this.loadingBuilder,
    this.resolvedFrameBuilder,
  });

  final Future<String?> future;
  final Object? requestKey;
  final String? initialPath;
  final Future<String?> Function()? retryFutureBuilder;
  final int? cacheWidth;
  final int? cacheHeight;
  final bool useDefaultCacheWidth;
  final bool browseThumbnail;
  final bool loadDuringFastScroll;
  final bool deferLoadDuringInteraction;
  final BoxFit? fit;
  final AlignmentGeometry alignment;
  final Color? color;
  final BlendMode? colorBlendMode;
  final FilterQuality filterQuality;
  final Duration duration;
  final WidgetBuilder? fallbackBuilder;
  final WidgetBuilder? loadingBuilder;
  final ImageFrameBuilder? resolvedFrameBuilder;

  Widget _cover(String? path) {
    return LocalCoverImage(
      path: path,
      onImageError: onImageError,
      cacheWidth: cacheWidth,
      cacheHeight: cacheHeight,
      useDefaultCacheWidth: useDefaultCacheWidth,
      browseThumbnail: browseThumbnail,
      loadDuringFastScroll: loadDuringFastScroll,
      deferLoadDuringInteraction: deferLoadDuringInteraction,
      fit: fit,
      alignment: alignment,
      color: color,
      colorBlendMode: colorBlendMode,
      filterQuality: filterQuality,
      fallbackBuilder: fallbackBuilder,
      resolvedFrameBuilder: resolvedFrameBuilder,
    );
  }

  final ValueChanged<String>? onImageError;

  @override
  Widget build(BuildContext context) {
    final fallback = fallbackBuilder ?? (_) => const CoverFallbackArtwork();
    return AsyncCoverImage(
      future: future,
      browseThumbnail: browseThumbnail,
      requestKey: requestKey,
      initialPath: initialPath,
      retryFutureBuilder: retryFutureBuilder,
      duration: duration,
      fallbackBuilder: fallback,
      loadingBuilder:
          loadingBuilder ??
          (_) => CoverLoadingArtwork(placeholder: fallback(context)),
      imageBuilder: (_, coverPath) => _cover(coverPath),
    );
  }
}

class CoverFallbackArtwork extends StatelessWidget {
  const CoverFallbackArtwork({
    super.key,
    this.iconSize,
    this.primaryColor,
    this.devicePixelRatio,
  });

  final double? iconSize;
  final Color? primaryColor;
  final double? devicePixelRatio;

  @override
  Widget build(BuildContext context) {
    final primary = primaryColor ?? Theme.of(context).colorScheme.primary;
    final knownSize = iconSize;
    return ColoredBox(
      color: primary.withValues(alpha: 0.08),
      child: knownSize != null
          ? Center(
              child: AppBrandIcon(
                size: knownSize,
                color: primary,
                devicePixelRatio: devicePixelRatio,
              ),
            )
          : LayoutBuilder(
              builder: (context, constraints) => Center(
                child: AppBrandIcon(
                  size: constraints.biggest.shortestSide,
                  color: primary,
                  devicePixelRatio: devicePixelRatio,
                ),
              ),
            ),
    );
  }
}

class AsyncRemoteCoverImage extends StatelessWidget {
  const AsyncRemoteCoverImage({
    super.key,
    this.onImageError,
    required this.url,
    required this.future,
    this.initialPath,
    required this.fallbackBuilder,
    this.retryFutureBuilder,
    this.loadingBuilder,
    this.fit,
    this.alignment = Alignment.center,
    this.cacheWidth,
    this.cacheHeight,
    this.resizePolicy = ResizeImagePolicy.exact,
    this.color,
    this.colorBlendMode,
    this.useDefaultCacheWidth = true,
    this.browseThumbnail = false,
    this.deferLoadDuringInteraction = false,
    this.retainInImageCache,
    this.filterQuality = FilterQuality.medium,
    this.duration = kCoverImageTransitionDuration,
    this.retryDelay = const Duration(seconds: 2),
    this.maxRetryAttempts = 12,
  });

  final String url;
  final Future<String?> future;
  final String? initialPath;
  final WidgetBuilder fallbackBuilder;
  final Future<String?> Function()? retryFutureBuilder;
  final WidgetBuilder? loadingBuilder;
  final BoxFit? fit;
  final AlignmentGeometry alignment;
  final int? cacheWidth;
  final int? cacheHeight;
  final ResizeImagePolicy resizePolicy;
  final Color? color;
  final BlendMode? colorBlendMode;
  final bool useDefaultCacheWidth;
  final bool browseThumbnail;
  final bool deferLoadDuringInteraction;
  final bool? retainInImageCache;
  final FilterQuality filterQuality;
  final Duration duration;
  final Duration retryDelay;
  final int maxRetryAttempts;

  final ValueChanged<String>? onImageError;

  @override
  Widget build(BuildContext context) {
    final trimmedUrl = url.trim();
    if (trimmedUrl.isEmpty) {
      return fallbackBuilder(context);
    }
    return AsyncCoverImage(
      future: future,
      browseThumbnail: browseThumbnail,
      requestKey: trimmedUrl,
      initialPath: initialPath,
      retryFutureBuilder: retryFutureBuilder,
      retryDelay: retryDelay,
      maxRetryAttempts: maxRetryAttempts,
      loadingBuilder: loadingBuilder,
      fallbackBuilder: fallbackBuilder,
      duration: duration,
      imageBuilder: (context, coverPath) {
        return RetryingFileImage(
          path: coverPath,
          onImageError: onImageError,
          fit: fit,
          alignment: alignment,
          cacheWidth: cacheWidth,
          cacheHeight: cacheHeight,
          resizePolicy: resizePolicy,
          color: color,
          colorBlendMode: colorBlendMode,
          useDefaultCacheWidth: useDefaultCacheWidth,
          browseThumbnail: browseThumbnail,
          deferLoadDuringInteraction: deferLoadDuringInteraction,
          retainInImageCache: retainInImageCache,
          filterQuality: filterQuality,
          loadingBuilder: loadingBuilder,
          fallbackBuilder: fallbackBuilder,
        );
      },
    );
  }
}

class RetryingFileImage extends StatelessWidget {
  const RetryingFileImage({
    super.key,
    this.onImageError,
    required this.path,
    required this.fallbackBuilder,
    this.loadingBuilder,
    this.resolvedFrameBuilder,
    this.fit,
    this.alignment = Alignment.center,
    this.cacheWidth,
    this.cacheHeight,
    this.resizePolicy = ResizeImagePolicy.exact,
    this.color,
    this.colorBlendMode,
    this.useDefaultCacheWidth = true,
    this.browseThumbnail = false,
    this.loadDuringFastScroll = false,
    this.deferLoadDuringInteraction = false,
    this.retainInImageCache,
    this.filterQuality = FilterQuality.medium,
    this.gaplessPlayback = true,
    this.gaplessAcrossRetryKey = false,
    this.retryDelay = const Duration(seconds: 2),
    this.maxRetryAttempts = 12,
  });

  final String path;
  final WidgetBuilder fallbackBuilder;
  final WidgetBuilder? loadingBuilder;
  final ImageFrameBuilder? resolvedFrameBuilder;
  final BoxFit? fit;
  final AlignmentGeometry alignment;
  final int? cacheWidth;
  final int? cacheHeight;
  final ResizeImagePolicy resizePolicy;
  final Color? color;
  final BlendMode? colorBlendMode;
  final bool useDefaultCacheWidth;
  final bool browseThumbnail;
  final bool loadDuringFastScroll;
  final bool deferLoadDuringInteraction;
  final bool? retainInImageCache;
  final FilterQuality filterQuality;
  final bool gaplessPlayback;
  final bool gaplessAcrossRetryKey;
  final Duration retryDelay;
  final int maxRetryAttempts;

  final ValueChanged<String>? onImageError;

  Widget _buildRetrying(int? effectiveCacheWidth) {
    final revision = coverPathRevision(path);
    return RetryingImage(
      retryKey: (
        path,
        effectiveCacheWidth,
        cacheHeight,
        resizePolicy,
        revision,
      ),
      onImageError: () => onImageError?.call(path),
      imageProviderBuilder: () => resizeFileImageIfNeeded(
        path: path,
        cacheWidth: effectiveCacheWidth,
        cacheHeight: cacheHeight,
        resizePolicy: resizePolicy,
        useDefaultCacheWidth: false,
      ),
      fallbackBuilder: fallbackBuilder,
      loadingBuilder: loadingBuilder,
      resolvedFrameBuilder: resolvedFrameBuilder,
      fit: fit,
      alignment: alignment,
      color: color,
      colorBlendMode: colorBlendMode,
      filterQuality: filterQuality,
      gaplessPlayback: gaplessPlayback,
      gaplessAcrossRetryKey: gaplessAcrossRetryKey,
      retryDelay: retryDelay,
      maxRetryAttempts: maxRetryAttempts,
      browseThumbnail: browseThumbnail,
      loadDuringFastScroll: loadDuringFastScroll,
      deferLoadDuringInteraction: deferLoadDuringInteraction,
      retainInImageCache:
          retainInImageCache ??
          (defaultTargetPlatform == TargetPlatform.windows ||
              defaultTargetPlatform == TargetPlatform.android),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (path.isEmpty) {
      return fallbackBuilder(context);
    }
    if (cacheWidth != null || !useDefaultCacheWidth) {
      return _buildRetrying(cacheWidth);
    }
    return _DefaultResolutionRetryingFileImage(buildRetrying: _buildRetrying);
  }
}

class _DefaultResolutionRetryingFileImage extends ConsumerWidget {
  const _DefaultResolutionRetryingFileImage({required this.buildRetrying});

  final Widget Function(int? effectiveCacheWidth) buildRetrying;

  @override
  Widget build(BuildContext context, WidgetRef ref) => buildRetrying(
    coverCacheWidthForResolution(ref.watch(coverImageResolutionProvider)),
  );
}

class RetryingImage extends StatefulWidget {
  const RetryingImage({
    super.key,
    this.onImageError,
    required this.retryKey,
    required this.imageProviderBuilder,
    required this.fallbackBuilder,
    this.loadingBuilder,
    this.resolvedFrameBuilder,
    this.fit,
    this.alignment = Alignment.center,
    this.color,
    this.colorBlendMode,
    this.filterQuality = FilterQuality.medium,
    this.gaplessPlayback = true,
    this.gaplessAcrossRetryKey = false,
    this.retryDelay = const Duration(seconds: 2),
    this.maxRetryAttempts = 12,
    this.browseThumbnail = false,
    this.loadDuringFastScroll = false,
    this.deferLoadDuringInteraction = true,
    this.retainInImageCache = false,
  });

  final Object retryKey;
  final VoidCallback? onImageError;
  final ImageProvider<Object> Function() imageProviderBuilder;
  final WidgetBuilder fallbackBuilder;
  final WidgetBuilder? loadingBuilder;

  /// Replaces the default frame transition. Cached preview frames are reported
  /// as pending and errors use [fallbackBuilder].
  final ImageFrameBuilder? resolvedFrameBuilder;
  final BoxFit? fit;
  final AlignmentGeometry alignment;
  final Color? color;
  final BlendMode? colorBlendMode;
  final FilterQuality filterQuality;
  final bool gaplessPlayback;
  final bool gaplessAcrossRetryKey;
  final Duration retryDelay;
  final int maxRetryAttempts;
  final bool browseThumbnail;
  final bool loadDuringFastScroll;
  final bool deferLoadDuringInteraction;
  final bool retainInImageCache;

  @override
  State<RetryingImage> createState() => _RetryingImageState();
}

final _browseDecodeViewports = Expando<_BrowseDecodeViewport>();

// During a drag the mounted cards already choose the nearest file by geometry.
// Idle lookahead can still fill the cache extent before the first gesture.
bool hasMountedBrowseThumbnail(
  ScrollPosition position,
  ImageProvider<Object> provider,
) =>
    _browseDecodeViewports[position]?._pending.any(
      (state) => state._requestedProvider == provider,
    ) ??
    false;

/// A lazy viewport can mount many cold cards before any of them is visible.
/// Read their geometry together after layout and listen only while work waits.
class _BrowseDecodeViewport {
  _BrowseDecodeViewport(this.position);

  static const double _scrollRecheckThreshold = 24.0;
  // Bound viewport transforms so the first scroll does not process the full
  // cache extent in one frame.
  static const int _maxGeometryChecksPerFrame = 24;

  final ScrollPosition position;
  final _pending = <_RetryingImageState>{};
  final _sweepPending = <_RetryingImageState>{};
  bool _scheduled = false;
  double? _lastEvaluatedPixels;
  double? _previousPixels;
  bool? _increasing;
  bool _warming = false;

  void add(_RetryingImageState state) {
    if (_pending.add(state) && _pending.length == 1) {
      _previousPixels = position.hasPixels ? position.pixels : null;
      position.addListener(_handleScroll);
      position.isScrollingNotifier.addListener(_handleScrollActivity);
    }
    _sweepPending.add(state);
    schedule();
  }

  void remove(_RetryingImageState state) {
    _sweepPending.remove(state);
    if (_pending.remove(state) && _pending.isEmpty) {
      position.removeListener(_handleScroll);
      position.isScrollingNotifier.removeListener(_handleScrollActivity);
      _lastEvaluatedPixels = null;
      _increasing = null;
    }
  }

  void _handleScroll() {
    if (_pending.isEmpty) return;
    final currentPixels = position.hasPixels ? position.pixels : null;
    final previous = _previousPixels;
    _previousPixels = currentPixels;
    if (previous != null &&
        currentPixels != null &&
        previous != currentPixels) {
      _increasing = currentPixels > previous;
    }
    final lastPixels = _lastEvaluatedPixels;
    if (currentPixels != null && lastPixels != null) {
      final delta = (currentPixels - lastPixels).abs();
      if (position.isScrollingNotifier.value) {
        if (delta < _scrollRecheckThreshold) return;
      } else if (delta < 0.01) {
        return;
      }
    }
    _sweepPending.addAll(_pending);
    schedule();
  }

  void _handleScrollActivity() {
    // A row can enter the viewport on the last few pixels of a fling, below
    // the normal distance threshold.
    // Earlier batches may have sampled a different offset from the last one.
    if (!position.isScrollingNotifier.value && position.hasPixels) {
      _sweepPending.addAll(_pending);
      schedule();
    }
  }

  void schedule({bool requestFrame = false}) {
    if (_scheduled || _sweepPending.isEmpty) return;
    if (!_sweepPending.any((state) => state._canStartLoad)) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_sweepPending.isEmpty) return;
      _lastEvaluatedPixels = position.hasPixels ? position.pixels : null;
      final batch = <_RetryingImageState>[];
      for (final state in _sweepPending) {
        if (!state._canStartLoad) continue;
        batch.add(state);
        if (batch.length >= _maxGeometryChecksPerFrame) break;
      }
      if (batch.isEmpty) return;
      for (final state in batch) {
        _sweepPending.remove(state);
      }
      RenderBox? sharedViewport;
      _RetryingImageState? nearest;
      var distance = double.infinity;
      for (final state in batch) {
        if (!_pending.contains(state)) continue;
        sharedViewport = state._startBrowseDecode(
          cachedViewport: sharedViewport,
        );
        if (!_warming &&
            position.isScrollingNotifier.value &&
            state._aheadDistance < distance &&
            state._canWarmNearby) {
          nearest = state;
          distance = state._aheadDistance;
        }
      }
      if (nearest != null) {
        _warming = true;
        unawaited(nearest._warmNearby().whenComplete(() => _warming = false));
      }
      if (_sweepPending.isNotEmpty) {
        schedule(requestFrame: true);
      }
    });
    if (requestFrame ||
        SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }
}

class _RetryingImageState extends State<RetryingImage> {
  final UiInteractionCoordinator _interaction =
      UiInteractionCoordinator.instance;
  int _retryAttempt = 0;
  int _gaplessImageEpoch = 0;
  Timer? _retryTimer;
  late bool _loadEnabled;
  Object? _cacheCheckKey;
  ImageProvider<Object>? _requestedProvider;
  Object? _requestedProviderKey;
  VoidCallback? _stopWatchingRevision;
  ImageProvider<Object>? _resolvedProvider;
  ImageProvider<Object>? _retainedProvider;
  ImageProvider<Object>? _previewProvider;
  bool _hasDisplayedFrame = false;
  bool _startedWithPlaceholder = false;
  bool _skipBrowseFade = false;
  double _aheadDistance = double.infinity;
  double _visibleFrom = double.negativeInfinity;
  double _visibleUntil = double.infinity;
  ValueListenable<bool>? _fastScrolling;
  ValueListenable<TickerModeData>? _tickerMode;
  ScrollPosition? _scrollPosition;
  _BrowseDecodeViewport? _decodeViewport;
  Object _decodeToken = Object();
  bool _interactionListening = false;
  bool _hasCheckedBuildCache = false;
  bool _decodeQueued = false;
  bool _admissionScheduled = false;
  Object? _decodeError;
  String get _retryCommitKey =>
      'retrying_image_${identityHashCode(this)}_retry';
  String get _loadCommitKey => 'retrying_image_${identityHashCode(this)}_load';

  bool get _canStartLoad =>
      (!widget.deferLoadDuringInteraction ||
          !_interaction.isVisualUpdateDeferred) &&
      (!widget.browseThumbnail ||
          ((widget.loadDuringFastScroll || !(_fastScrolling?.value ?? false)) &&
              (_tickerMode?.value.enabled ?? true)));

  // Budget cold images even before the first gesture. Otherwise the initial
  // cache extent can start every decode together just as scrolling begins.
  // Decoded covers still bypass this queue in build.
  bool get _canLoadImmediately =>
      !widget.deferLoadDuringInteraction && !widget.browseThumbnail;

  void _ensureDeferredListeners() {
    if (widget.deferLoadDuringInteraction && !_interactionListening) {
      _interactionListening = true;
      _interaction.addListener(_scheduleLoadWhenAllowed);
    }
    final fastScrolling = widget.browseThumbnail && !widget.loadDuringFastScroll
        ? ScrollActivityGate.fastScrollingListenableOf(context)
        : null;
    if (!identical(fastScrolling, _fastScrolling)) {
      _fastScrolling?.removeListener(_scheduleLoadWhenAllowed);
      _fastScrolling = fastScrolling;
      _fastScrolling?.addListener(_scheduleLoadWhenAllowed);
    }
    _bindTickerMode();
    final position = widget.browseThumbnail
        ? context.findAncestorStateOfType<ScrollableState>()?.position
        : null;
    if (!identical(position, _scrollPosition)) {
      _stopWatchingDecodeViewport();
      _scrollPosition = position;
    }
  }

  void _bindTickerMode() {
    final tickerMode = TickerMode.getValuesNotifier(context);
    if (identical(tickerMode, _tickerMode)) return;
    _tickerMode?.removeListener(_handleTickerModeChanged);
    _tickerMode = tickerMode;
    tickerMode.addListener(_handleTickerModeChanged);
  }

  void _detachDeferredListeners() {
    if (_interactionListening) {
      _interactionListening = false;
      _interaction.removeListener(_scheduleLoadWhenAllowed);
    }
    _fastScrolling?.removeListener(_scheduleLoadWhenAllowed);
    _fastScrolling = null;
    if (_retryTimer == null) {
      _tickerMode?.removeListener(_handleTickerModeChanged);
      _tickerMode = null;
    }
    _stopWatchingDecodeViewport();
    _scrollPosition = null;
  }

  @override
  void initState() {
    super.initState();
    _loadEnabled = _canLoadImmediately;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hasCheckedBuildCache && !_loadEnabled) {
      _ensureDeferredListeners();
      _scheduleLoadWhenAllowed();
    }
  }

  @override
  void didUpdateWidget(covariant RetryingImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.retryKey != widget.retryKey) {
      _resetRequest(
        keepLiveFrame: widget.gaplessAcrossRetryKey && _hasDisplayedFrame,
      );
    } else if (oldWidget.retainInImageCache != widget.retainInImageCache) {
      _resolvedProvider = null;
      _retainedProvider = null;
    }
    if (_canLoadImmediately) _loadEnabled = true;
    if (_hasCheckedBuildCache && !_loadEnabled) {
      _ensureDeferredListeners();
      _scheduleLoadWhenAllowed();
    }
  }

  void _resetDecode() {
    _stopWatchingRevision?.call();
    _stopWatchingRevision = null;
    _cacheCheckKey = null;
    _requestedProvider = null;
    _requestedProviderKey = null;
    _resolvedProvider = null;
    _retainedProvider = null;
    _decodeToken = Object();
    _decodeQueued = false;
    _decodeError = null;
  }

  void _onCoverRepair() {
    final old = _requestedProvider;
    if (old == null || isCurrentCoverImage(old)) return;
    unawaited(old.evict());
    // A live background can keep its decoded frame until the new revision
    // arrives. Browse thumbnails must drop invalidated pixels immediately.
    final keepFrame = widget.gaplessAcrossRetryKey &&
        !widget.browseThumbnail &&
        _hasDisplayedFrame;
    if (!keepFrame) _gaplessImageEpoch++;
    _resetRequest(keepLiveFrame: keepFrame);
    setState(() {});
  }

  void _resetRequest({required bool keepLiveFrame}) {
    _retryTimer?.cancel();
    _retryTimer = null;
    _interaction.cancelCommit(_retryCommitKey);
    _interaction.cancelCommit(_loadCommitKey);
    _stopWatchingDecodeViewport();
    _resetDecode();
    _retryAttempt = 0;
    _loadEnabled = keepLiveFrame || _canLoadImmediately;
    _previewProvider = null;
    _hasDisplayedFrame = keepLiveFrame;
    _hasCheckedBuildCache = false;
    _startedWithPlaceholder = false;
    _skipBrowseFade = false;
  }

  ImageProvider<Object> _resolveRequestedProvider() {
    final key = (widget.retryKey, _retryAttempt);
    final cached = _requestedProvider;
    if (cached != null && _requestedProviderKey == key) {
      return cached;
    }
    final built = currentCoverImage(widget.imageProviderBuilder());
    _stopWatchingRevision = watchCoverRevision(built, _onCoverRepair);
    _requestedProvider = built;
    _requestedProviderKey = key;
    return built;
  }

  @override
  void dispose() {
    _stopWatchingRevision?.call();
    _retryTimer?.cancel();
    _retryTimer = null;
    _interaction.cancelCommit(_retryCommitKey);
    _interaction.cancelCommit(_loadCommitKey);
    _detachDeferredListeners();
    super.dispose();
  }

  void _handleTickerModeChanged() {
    if (_tickerMode?.value.enabled == true) {
      _interaction.scheduleCommitFrame();
    }
    _scheduleLoadWhenAllowed();
  }

  void _scheduleLoadWhenAllowed() {
    if (!mounted || !_canStartLoad || _loadEnabled) {
      return;
    }
    if (widget.browseThumbnail) {
      _scheduleBrowseDecode();
      return;
    }
    // Starting Image builds/decodes can exceed a short notification's budget.
    // Resume deferred covers one per frame, including during an active scroll.
    _interaction.scheduleCommit(
      key: _loadCommitKey,
      priority: 20,
      allowDuringScroll: true,
      structural: true,
      commit: () {
        if (mounted && !_loadEnabled && _canStartLoad) {
          setState(() => _loadEnabled = true);
        }
      },
    );
  }

  (int?, RenderBox?) _visiblePriorityWithViewport({RenderBox? cachedViewport}) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) {
      return (null, cachedViewport);
    }
    RenderBox? viewport = cachedViewport;
    if (viewport == null || !viewport.attached || !viewport.hasSize) {
      final ancestor = RenderAbstractViewport.maybeOf(box);
      viewport = ancestor is RenderBox ? ancestor as RenderBox : null;
    }
    if (viewport == null || !viewport.hasSize) {
      _visibleFrom = double.negativeInfinity;
      _visibleUntil = double.infinity;
      return (-2000, viewport);
    }
    final bounds = MatrixUtils.transformRect(
      box.getTransformTo(viewport),
      Offset.zero & box.size,
    );
    final viewportBounds = viewport.paintBounds;
    final visible = bounds.overlaps(viewportBounds);
    final position = _decodeViewport?.position;
    if (position != null && position.hasPixels) {
      // Project the overlap interval onto scroll pixels. Queue scans can
      // reject rows that have left either edge without walking the tree.
      final vertical = position.axis == Axis.vertical;
      final reversed = axisDirectionIsReversed(position.axisDirection);
      final before = vertical
          ? viewportBounds.top - bounds.bottom
          : viewportBounds.left - bounds.right;
      final after = vertical
          ? bounds.top - viewportBounds.bottom
          : bounds.left - viewportBounds.right;
      _visibleFrom = position.pixels + (reversed ? before : after);
      _visibleUntil = position.pixels - (reversed ? after : before);
      final increasing = _decodeViewport?._increasing;
      if (!visible && increasing != null) {
        final gap = increasing
            ? _visibleFrom - position.pixels
            : position.pixels - _visibleUntil;
        if (gap >= 0 && gap < position.viewportDimension / 2) {
          _aheadDistance = gap;
        }
      }
    }
    final priority = visible
        ? -2000 +
              ((bounds.center - viewportBounds.center).distance *
                      1000 /
                      viewportBounds.longestSide)
                  .round()
                  .clamp(0, 999)
        : null;
    return (priority, viewport);
  }

  int? _visiblePriority() => _visiblePriorityWithViewport().$1;

  bool get _canWarmNearby {
    final provider = _resolveRequestedProvider();
    final source = provider is ResizeImage ? provider.imageProvider : provider;
    return source is FileImage &&
        retainedCoverImageFor(provider)?.isAdequate != true;
  }

  Future<void> _warmNearby() async {
    final provider = _resolveRequestedProvider();
    final token = _decodeToken;
    final viewport = _decodeViewport!;
    final direction = viewport._increasing;
    // Leave the card watching the viewport so it can promote this same load.
    await warmBrowseThumbnail(
      provider,
      ImageConfiguration.empty,
      prefetch: true,
      isActive: () =>
          mounted &&
          identical(token, _decodeToken) &&
          _canStartLoad &&
          identical(viewport, _decodeViewport) &&
          viewport.position.isScrollingNotifier.value &&
          direction == viewport._increasing &&
          (direction == true
              ? viewport.position.pixels <= _visibleFrom
              : viewport.position.pixels >= _visibleUntil),
    ).catchError((Object _) {
      // A visible request owns error reporting and retries.
    });
  }

  void _scheduleBrowseDecode() {
    if (_decodeQueued || _admissionScheduled || _decodeError != null) return;
    if (!isCurrentCoverImage(_resolveRequestedProvider())) return;
    final position = _scrollPosition;
    if (position != null) {
      final viewport = _decodeViewport ??= _browseDecodeViewports[position] ??=
          _BrowseDecodeViewport(position);
      viewport.add(this);
      return;
    }
    _admissionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _admissionScheduled = false;
      _startBrowseDecode();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _stopWatchingDecodeViewport() {
    _decodeViewport?.remove(this);
    _decodeViewport = null;
  }

  ImageConfiguration _configurationFor(
    BuildContext context,
    ImageProvider<Object> provider,
  ) {
    if (provider is FileImage ||
        (provider is ResizeImage && provider.imageProvider is FileImage)) {
      return ImageConfiguration.empty;
    }
    return createLocalImageConfiguration(context);
  }

  RenderBox? _startBrowseDecode({RenderBox? cachedViewport}) {
    _aheadDistance = double.infinity;
    if (!mounted ||
        _loadEnabled ||
        _decodeQueued ||
        _decodeError != null ||
        !_canStartLoad) {
      return cachedViewport;
    }
    final (priority, resolvedViewport) = _visiblePriorityWithViewport(
      cachedViewport: cachedViewport,
    );
    if (priority == null) return resolvedViewport;
    final position = _scrollPosition;
    _stopWatchingDecodeViewport();
    final token = _decodeToken;
    final provider = _resolveRequestedProvider();
    _decodeQueued = true;
    // Enqueue can synchronously check eligibility and start the decode. Reuse
    // the geometry we just read, then require a fresh check after this call.
    var admitting = true;
    final decode = warmBrowseThumbnail(
      provider,
      _configurationFor(context, provider),
      priority: priority,
      isQueuedEligible: () =>
          mounted &&
          identical(token, _decodeToken) &&
          _canStartLoad &&
          (position == null ||
              (identical(position, _scrollPosition) &&
                  position.pixels > _visibleFrom &&
                  position.pixels < _visibleUntil)),
      isActive: () =>
          mounted &&
          identical(token, _decodeToken) &&
          _canStartLoad &&
          (admitting || _visiblePriority() != null),
    );
    admitting = false;
    unawaited(
      decode.then(
        (_) {
          if (!mounted || !identical(token, _decodeToken)) return;
          _decodeQueued = false;
          // A request may have been discarded while its row left the view.
          _cacheCheckKey = null;
          if (widget.retainInImageCache && hasRetainedCoverImage(provider)) {
            _loadEnabled = true;
            _resolvedProvider = provider;
          }
          setState(() {});
          if (!_loadEnabled) _scheduleLoadWhenAllowed();
        },
        onError: (Object error, StackTrace stack) {
          if (!mounted || !identical(token, _decodeToken)) return;
          _decodeQueued = false;
          _stopWatchingDecodeViewport();
          setState(() => _decodeError = error);
        },
      ),
    );
    return resolvedViewport;
  }

  ImageProvider<Object>? _cachedProviderForBuild(
    BuildContext context,
    ImageProvider<Object> provider,
  ) {
    if (!isCurrentCoverImage(provider)) return null;
    final checkKey = (widget.retryKey, _retryAttempt);
    if (_cacheCheckKey == checkKey) return null;
    _cacheCheckKey = checkKey;

    final configuration = _configurationFor(context, provider);
    var callbackIsSynchronous = true;
    var cachedSynchronously = false;
    unawaited(
      provider.obtainKey(configuration).then<void>((key) {
        if (!isCurrentCoverImage(provider)) {
          PaintingBinding.instance.imageCache.evict(key);
          return;
        }
        final status = PaintingBinding.instance.imageCache.statusForKey(key);
        // A pending decode is tracked too, but has no pixels ready to reuse.
        final hasDecodedImage = !status.pending && status.tracked;
        if (callbackIsSynchronous) {
          cachedSynchronously = hasDecodedImage;
          return;
        }
        if (!hasDecodedImage ||
            !mounted ||
            _loadEnabled ||
            _cacheCheckKey != checkKey) {
          return;
        }
        setState(() => _loadEnabled = true);
      }, onError: (Object error, StackTrace stackTrace) {}),
    );
    callbackIsSynchronous = false;
    if (!cachedSynchronously) return null;

    _loadEnabled = true;
    return provider;
  }

  void _scheduleRetry(ImageProvider<Object> provider) {
    if (_retryAttempt >= widget.maxRetryAttempts || _retryTimer != null) {
      return;
    }
    _bindTickerMode();
    final nextAttempt = _retryAttempt + 1;
    _retryTimer = Timer(widget.retryDelay, () {
      if (!mounted) return;
      void retry() {
        if (!mounted) return;
        _retryTimer = null;
        if (widget.browseThumbnail && !_canStartLoad) {
          _scheduleRetry(provider);
          return;
        }
        if (widget.retainInImageCache) {
          releaseRetainedCoverImage(provider);
        }
        provider.evict().ignore();
        setState(() {
          _retryAttempt = nextAttempt;
          if (widget.gaplessAcrossRetryKey) {
            _gaplessImageEpoch++;
          }
          _hasDisplayedFrame = false;
          _resetDecode();
          if (_previewProvider != null || widget.browseThumbnail) {
            _loadEnabled = false;
          }
        });
        if (_previewProvider != null || widget.browseThumbnail) {
          _ensureDeferredListeners();
          _scheduleLoadWhenAllowed();
        }
      }

      _interaction.scheduleCommit(
        key: _retryCommitKey,
        priority: 20,
        allowDuringScroll: true,
        canRun: () => _tickerMode?.value.enabled ?? true,
        commit: retry,
      );
    });
  }

  Widget _loadingArtwork(BuildContext context) =>
      widget.loadingBuilder?.call(context) ??
      CoverLoadingArtwork(placeholder: widget.fallbackBuilder(context));

  Widget _transition(
    BuildContext context,
    Widget content, {
    required bool loading,
  }) => PlaceholderContentTransition(
    key: ValueKey(_gaplessImageEpoch),
    // The decoder has already produced a frame before mounting Image.
    // Keep this host through admission so cold images can still fade in;
    // cached cards start at the final opacity without replaying the fade.
    showPlaceholder: loading,
    duration: _skipBrowseFade
        ? Duration.zero
        : kPlaceholderContentTransitionDuration,
    protectInteraction: false,
    excludeFocus: false,
    placeholder: _loadingArtwork(context),
    content: content,
  );

  @override
  Widget build(BuildContext context) {
    final requested = _resolveRequestedProvider();
    final resolvedFrameBuilder = widget.resolvedFrameBuilder;
    Widget onFailure(
      BuildContext context,
      ImageProvider<Object> failed, {
      bool decode = false,
    }) {
      if (_retryAttempt == 0 && _retryTimer?.isActive != true) {
        widget.onImageError?.call();
      }
      _scheduleRetry(failed);
      final preview = resolvedFrameBuilder == null ? _previewProvider : null;
      if (preview == null ||
          !isCurrentCoverImage(preview) ||
          (!decode && preview == failed)) {
        return widget.fallbackBuilder(context);
      }
      if (!decode) restoreRetainedCoverImage(preview);
      return _image(
        preview,
        errorBuilder: (inner, _, _) =>
            widget.fallbackBuilder(decode ? context : inner),
      );
    }

    Widget showContent(Widget child) =>
        widget.browseThumbnail && _startedWithPlaceholder
        ? _transition(context, child, loading: false)
        : child;

    if (_decodeError != null) {
      return showContent(onFailure(context, requested, decode: true));
    }
    ImageProvider<Object>? provider = _loadEnabled ? _resolvedProvider : null;
    if (!_loadEnabled) provider = _cachedProviderForBuild(context, requested);
    if (provider == null && widget.retainInImageCache && _retryAttempt == 0) {
      final retained = retainedCoverImageFor(requested);
      if (retained != null) {
        if (retained.isAdequate) {
          provider = retained.provider;
          if (provider != requested) _previewProvider ??= provider;
          _loadEnabled = true;
        } else if (_previewProvider == null && !_hasDisplayedFrame) {
          _previewProvider = retained.provider;
          _loadEnabled = false;
        }
      }
    }
    _hasCheckedBuildCache = true;
    if (_loadEnabled) {
      if (widget.browseThumbnail &&
          !_hasDisplayedFrame &&
          (_scrollPosition?.isScrollingNotifier.value == true ||
              ScrollActivityGate.isScrollingWithoutDependencyOf(context))) {
        _skipBrowseFade = true;
      }
      _interaction.cancelCommit(_loadCommitKey);
      _detachDeferredListeners();
    } else {
      _ensureDeferredListeners();
      _scheduleLoadWhenAllowed();
    }
    if (!_loadEnabled) provider ??= _previewProvider;
    if (!_loadEnabled && provider == null) {
      if (widget.browseThumbnail) {
        _startedWithPlaceholder = true;
        return _transition(context, const SizedBox.shrink(), loading: true);
      }
      return _loadingArtwork(context);
    }
    final imageProvider = provider != null && isCurrentCoverImage(provider)
        ? provider
        : requested;
    final isResolvedProvider = _loadEnabled;
    if (isResolvedProvider) _resolvedProvider = imageProvider;
    if (widget.retainInImageCache &&
        !identical(_retainedProvider, imageProvider)) {
      restoreRetainedCoverImage(imageProvider);
      if (_startedWithPlaceholder && hasRetainedCoverImage(imageProvider)) {
        _retainedProvider = imageProvider;
      }
    }
    final image = _image(
      imageProvider,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (!isCurrentCoverImage(imageProvider)) {
          return _loadingArtwork(context);
        }
        if (wasSynchronouslyLoaded || frame != null) {
          _hasDisplayedFrame = true;
          if (widget.retainInImageCache &&
              !identical(_retainedProvider, imageProvider)) {
            _retainedProvider = imageProvider;
            retainCoverImage(
              imageProvider,
              _configurationFor(context, imageProvider),
            );
          }
        }
        if (resolvedFrameBuilder != null) {
          return resolvedFrameBuilder(
            context,
            child,
            isResolvedProvider ? frame : null,
            isResolvedProvider && wasSynchronouslyLoaded,
          );
        }
        // Image keeps its previous pixels during an upgrade (gaplessPlayback).
        // Do not cover those pixels with a placeholder while the new decode runs.
        if (widget.browseThumbnail ||
            wasSynchronouslyLoaded ||
            (_previewProvider != null && _hasDisplayedFrame)) {
          return child;
        }
        return _transition(context, child, loading: frame == null);
      },
      errorBuilder: (context, _, _) => onFailure(context, imageProvider),
    );
    return showContent(image);
  }

  Image _image(
    ImageProvider<Object> provider, {
    ImageFrameBuilder? frameBuilder,
    ImageErrorWidgetBuilder? errorBuilder,
  }) => Image(
    key: ValueKey(
      widget.gaplessAcrossRetryKey
          ? 'gapless#$_gaplessImageEpoch'
          : '${widget.retryKey}#$_retryAttempt#$_gaplessImageEpoch',
    ),
    image: provider,
    fit: widget.fit ?? BoxFit.cover,
    alignment: widget.alignment,
    color: widget.color,
    colorBlendMode: widget.colorBlendMode,
    filterQuality: widget.filterQuality,
    gaplessPlayback: widget.gaplessPlayback,
    frameBuilder: frameBuilder,
    errorBuilder: errorBuilder,
  );
}

ImageProvider<Object> resizeFileImageIfNeeded({
  required String path,
  int? cacheWidth,
  int? cacheHeight,
  ResizeImagePolicy resizePolicy = ResizeImagePolicy.exact,
  bool useDefaultCacheWidth = true,
  bool allowUnboundedOriginal = false,
  int? revision,
}) {
  final provider = coverFileImage(path, revision: revision);
  final width =
      cacheWidth ??
      (useDefaultCacheWidth
          ? coverCacheWidthForResolution(CoverImageResolution.balanced)
          : null);
  if (width == null && cacheHeight == null) {
    if (allowUnboundedOriginal) return provider;
    // Cap non-zoomable original artwork at 2048px per edge so 8K-12K files do
    // not allocate 100-300 MB RGBA textures and OOM cards or headers.
    return ResizeImage(
      provider,
      width: 2048,
      height: 2048,
      policy: ResizeImagePolicy.fit,
    );
  }
  // When only width is specified, bound tall vertical-strip images with fit
  // policy so extreme aspect ratios cannot blow past GPU memory budgets.
  if (width != null &&
      cacheHeight == null &&
      resizePolicy == ResizeImagePolicy.exact) {
    return ResizeImage(
      provider,
      width: width,
      height: (width * 2).clamp(256, 2048),
      policy: ResizeImagePolicy.fit,
    );
  }
  return ResizeImage(
    provider,
    width: width,
    height: cacheHeight,
    policy: resizePolicy,
  );
}
