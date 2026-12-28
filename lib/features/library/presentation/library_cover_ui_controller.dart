import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../core/media/music_track.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/ui/cover_image_retention.dart';
import '../../../core/ui/warmup_scheduler.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/sliver_masonry_grid.dart';
import '../application/library_facade.dart';

final class LibraryCoverUiController {
  static int get defaultMaxConcurrent =>
      defaultTargetPlatform == TargetPlatform.windows ? 6 : 3;

  LibraryCoverUiController({
    required LibraryFacade library,
    WarmupScheduler? scheduler,
  }) : _library = library,
       _scheduler =
           scheduler ??
           WarmupScheduler(
             maxConcurrent: defaultMaxConcurrent,
             maxQueueSize: 32,
           ),
       _interactionPaused = scheduler?.isPaused ?? false;

  final LibraryFacade _library;
  final WarmupScheduler _scheduler;
  final Map<String, _DeferredCoverLookup> _deferredLookups = {};
  final Map<Object, String> _tokenKeys = {};
  final Set<ScrollPosition> _scrollPositions = {};
  final Map<Object, _BrowseCoverPrefetch> _browsePrefetches = {};
  bool _scheduleBatchPending = false;
  bool _scrollUpdateScheduled = false;
  bool _waitingForCapacity = false;
  bool _interactionPaused;
  bool _disposed = false;

  static final _snapshotOnly = Object();

  /// [coverAt] must read prepared or already resolved paths only. A missing
  /// snapshot is a miss, never a request to discover artwork offscreen.
  void updateBrowsePrefetch({
    required Object owner,
    required BuildContext context,
    required ScrollController scrollController,
    required Object source,
    required int itemCount,
    required int columnCount,
    required double topPadding,
    double rowExtent = 1,
    List<double>? rowOffsets,
    GlobalKey? masonryGridKey,
    required int cacheWidth,
    bool preparedThumbnails = false,
    required Future<String?>? Function(int index) coverAt,
    required bool Function() isActive,
  }) {
    if (_disposed) return;
    final request = _browsePrefetches.putIfAbsent(
      owner,
      _BrowseCoverPrefetch.new,
    );
    final changed =
        !identical(request.source, source) ||
        request.itemCount != itemCount ||
        request.columnCount != columnCount ||
        request.rowExtent != rowExtent ||
        request.masonryGridKey != masonryGridKey ||
        request.cacheWidth != cacheWidth ||
        request.preparedThumbnails != preparedThumbnails ||
        request.topPadding != topPadding ||
        !identical(request.rowOffsets, rowOffsets);
    request
      ..context = context
      ..tickerMode = TickerMode.getValuesNotifier(context)
      ..scrollController = scrollController
      ..source = source
      ..itemCount = itemCount
      ..columnCount = columnCount
      ..topPadding = topPadding
      ..rowExtent = rowExtent
      ..rowOffsets = rowOffsets
      ..masonryGridKey = masonryGridKey
      ..cacheWidth = cacheWidth
      ..preparedThumbnails = preparedThumbnails
      ..coverAt = coverAt
      ..isActive = isActive;
    if (changed) _invalidateBrowsePrefetch(request);
    if (request.attachScheduled) return;
    request.attachScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      request.attachScheduled = false;
      if (_disposed || !identical(_browsePrefetches[owner], request)) return;
      if (!request.context.mounted || !request.scrollController.hasClients) {
        return;
      }
      final position = request.scrollController.position;
      if (!identical(request.position, position)) {
        request.detach();
        request.position = position;
        request.offset = position.pixels;
        request.listener = () {
          final delta = position.pixels - request.offset;
          if (delta != 0) request.direction = delta.sign.toInt();
          request.offset = position.pixels;
          _invalidateBrowsePrefetch(request);
          _scheduleBrowsePrefetch(owner, request);
        };
        position.addListener(request.listener!);
        position.isScrollingNotifier.addListener(request.listener!);
      }
      _scheduleBrowsePrefetch(owner, request);
    });
  }

  void cancelBrowsePrefetch(Object owner) {
    final request = _browsePrefetches.remove(owner);
    if (request == null) return;
    _invalidateBrowsePrefetch(request);
    request.detach();
  }

  void refreshBrowsePrefetch(Object owner) {
    final request = _browsePrefetches[owner];
    if (request == null) return;
    if (!_canPrefetch(owner, request)) {
      _invalidateBrowsePrefetch(request);
      request.suspended = true;
      return;
    }
    if (request.suspended) {
      request.suspended = false;
      _invalidateBrowsePrefetch(request);
    }
    _scheduleBrowsePrefetch(owner, request);
  }

  void _invalidateBrowsePrefetch(_BrowseCoverPrefetch request) {
    request.generation++;
    request.timer?.cancel();
    request.timer = null;
  }

  bool _canPrefetch(Object owner, _BrowseCoverPrefetch request) {
    if (_disposed ||
        _interactionPaused ||
        request.position?.hasContentDimensions != true ||
        (!request.preparedThumbnails &&
            request.position!.isScrollingNotifier.value) ||
        !identical(_browsePrefetches[owner], request) ||
        !request.context.mounted ||
        !request.tickerMode.value.enabled ||
        !request.isActive()) {
      return false;
    }
    return true;
  }

  void _scheduleBrowsePrefetch(Object owner, _BrowseCoverPrefetch request) {
    if (!_canPrefetch(owner, request) ||
        request.timer != null ||
        request.completedGeneration == request.generation) {
      return;
    }
    if (request.position!.isScrollingNotifier.value) {
      // Only prepared snapshots can be read during motion. Coalesce pointer
      // updates and wait for masonry layout before selecting the next row.
      if (request.frameScheduled || request.running) return;
      request.frameScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        request.frameScheduled = false;
        if (!request.running &&
            request.position?.isScrollingNotifier.value == true) {
          unawaited(_runBrowsePrefetch(owner, request));
        }
      });
      return;
    }
    request.timer = Timer(const Duration(milliseconds: 160), () {
      request.timer = null;
      if (!request.running) unawaited(_runBrowsePrefetch(owner, request));
    });
  }

  Future<void> _runBrowsePrefetch(
    Object owner,
    _BrowseCoverPrefetch request,
  ) async {
    if (!_canPrefetch(owner, request)) return;
    final generation = request.generation;
    bool isCurrent() =>
        generation == request.generation && _canPrefetch(owner, request);
    final position = request.position!;
    final viewport = position.viewportDimension;
    if (viewport <= 0 || request.itemCount == 0) return;
    final rowCount = (request.itemCount / request.columnCount).ceil();
    int rowAt(double offset) {
      final offsets = request.rowOffsets;
      if (offsets == null) {
        return (offset / request.rowExtent).floor().clamp(0, rowCount - 1);
      }
      var low = 0;
      var high = offsets.length - 1;
      while (low < high) {
        final middle = (low + high + 1) ~/ 2;
        if (offsets[middle] <= offset) {
          low = middle;
        } else {
          high = middle - 1;
        }
      }
      return low.clamp(0, rowCount - 1);
    }

    int first;
    int last;
    if (request.masonryGridKey case final key?) {
      final render = key.currentContext?.findRenderObject();
      if (render is! RenderSliverMasonryGrid) return;
      final visible = render.visibleItemRange;
      if (visible == null) return;
      first = visible.first;
      last = visible.last;
    } else {
      final firstRow = rowAt(position.pixels - request.topPadding);
      final lastRow = rowAt(
        position.pixels + viewport - request.topPadding - 0.01,
      );
      first = firstRow * request.columnCount;
      last = ((lastRow + 1) * request.columnCount - 1).clamp(
        first,
        request.itemCount - 1,
      );
    }
    final start = request.direction > 0 ? last + 1 : first - 1;
    final visibleCount = last - first + 1;
    final count = position.isScrollingNotifier.value
        ? request.columnCount.clamp(1, 4)
        : request.preparedThumbnails
        ? (visibleCount * 3).clamp(24, 48)
        : visibleCount.clamp(0, 24);
    const configuration = ImageConfiguration.empty;
    final cacheWidth = request.cacheWidth;
    final coverAt = request.coverAt;
    // Keep the restriction local to this callback, including async continuations.
    // Visible cards may submit discovery while a snapshot is being awaited.
    final snapshotZone = request.preparedThumbnails
        ? Zone.current
        : Zone.current.fork(zoneValues: {_snapshotOnly: true});
    request.running = true;
    try {
      for (var step = 0; step < count && isCurrent(); step++) {
        final index = start + step * request.direction;
        if (index < 0 || index >= request.itemCount) break;
        try {
          final future = snapshotZone.runUnary(coverAt, index);
          if (future == null) continue;
          final path = await future;
          if (!isCurrent()) break;
          if (path == null || path.isEmpty) continue;
          final provider = resizeFileImageIfNeeded(
            path: path,
            revision: coverPathRevision(path),
            cacheWidth: cacheWidth,
            useDefaultCacheWidth: false,
          );
          if (position.isScrollingNotifier.value &&
              hasMountedBrowseThumbnail(position, provider)) {
            continue;
          }
          if (retainedCoverImageFor(provider)?.isAdequate == true) continue;
          await warmBrowseThumbnail(
            provider,
            configuration,
            isActive: isCurrent,
            prefetch: true,
          );
        } catch (error, stackTrace) {
          // Optional lookahead must never turn a missing/corrupt cover into a
          // list error; ordinary visible requests retain their own retry path.
          AppLogService.warning(
            'Browse cover prefetch failed',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
    } finally {
      request.running = false;
      if (generation == request.generation) {
        request.completedGeneration = generation;
      } else {
        _scheduleBrowsePrefetch(owner, request);
      }
    }
  }

  Future<String?> deferredFolderCover(
    String folderPath, {
    BuildContext? context,
  }) {
    final normalizedPath = PathMatcher.normalize(folderPath);
    final revision = _library.coverArtworkCacheService.revisionForScope(
      normalizedPath,
    );
    return _deferredLookup(
      key: 'folder:$normalizedPath:$revision',
      cached: _library.coverArtworkCacheService.cachedFutureForFolder(
        folderPath,
      ),
      context: context,
      lookup: () => _library.coverPathFutureForFolder(folderPath),
    );
  }

  Future<String?> deferredTrackCover(
    MusicTrack track, {
    BuildContext? context,
    Object? cancelToken,
  }) {
    final coverKey =
        _library.coverArtworkCacheService.coverSearchKeyForTrack(track) ??
        track.path;
    final revision = _library.coverArtworkCacheService.revisionForScope(
      coverKey,
    );
    return _deferredLookup(
      key: 'track:$coverKey:$revision',
      cached: _library.coverArtworkCacheService.cachedFutureForTrack(track),
      context: context,
      cancelToken: cancelToken,
      lookup: () => _library.coverPathFutureForTrack(track),
    );
  }

  Future<String?> deferredPlaybackCover(
    MusicTrack? track, {
    BuildContext? context,
  }) {
    if (track == null) return SynchronousFuture(null);
    final cache = _library.coverArtworkCacheService;
    final coverKey = cache.coverSearchKeyForTrack(track) ?? track.path;
    final revision = cache.revisionForScope(coverKey);
    return _deferredLookup(
      key: 'playback:$coverKey:$revision',
      cached: cache.cachedFutureForPlaybackTrack(track),
      context: context,
      lookup: () => _library.playbackCoverPathFutureForTrack(track),
    );
  }

  Future<String?> deferredRemoteCover(String url, {BuildContext? context}) {
    final normalizedUrl = url.trim();
    final revision = _library.coverArtworkCacheService.revisionForScope(
      normalizedUrl,
    );
    return _deferredLookup(
      key: 'remote:$normalizedUrl:$revision',
      cached: _library.coverArtworkCacheService.cachedFutureForRemoteCover(
        normalizedUrl,
      ),
      context: context,
      lookup: () => _library.coverPathFutureForRemoteCover(normalizedUrl),
    );
  }

  void cancelDeferredLookup(Object token) {
    final key = _tokenKeys.remove(token);
    if (key == null) return;
    final request = _deferredLookups[key];
    if (request == null) return;
    request.activeTokens.remove(token);
    if (!request.submitted &&
        !request.started &&
        !request.hasUnscopedRequest &&
        request.activeTokens.isEmpty &&
        !request.contextPositions.keys.any((context) => context.mounted)) {
      _deferredLookups.remove(key);
      if (!request.result.isCompleted) request.result.complete(null);
    }
  }

  Future<String?> _deferredLookup({
    required String key,
    required Future<String?>? cached,
    required BuildContext? context,
    Object? cancelToken,
    required Future<String?> Function() lookup,
  }) {
    if (_disposed) return Future<String?>.value();
    if (cached != null) return cached;
    if (Zone.current[_snapshotOnly] == true) return SynchronousFuture(null);
    final request = _deferredLookups.putIfAbsent(
      key,
      () => _DeferredCoverLookup(lookup),
    );
    if (context is Element) {
      final position = Scrollable.maybeOf(context)?.position;
      request.contextPositions[context] = (
        position: position,
        tickerMode: TickerMode.getValuesNotifier(context),
      );
      if (position != null && _scrollPositions.add(position)) {
        position.addListener(viewportChanged);
      }
    } else if (cancelToken != null) {
      request.activeTokens.add(cancelToken);
      _tokenKeys[cancelToken] = key;
    } else {
      request.hasUnscopedRequest = true;
    }
    _schedulePendingLookups();
    return request.result.future;
  }

  void viewportChanged() {
    for (final entry in _browsePrefetches.entries) {
      final request = entry.value;
      final position = request.position;
      if (position == null || !position.hasContentDimensions) continue;
      final dimensions = (position.viewportDimension, position.maxScrollExtent);
      if (dimensions == request.dimensions) continue;
      request.dimensions = dimensions;
      _invalidateBrowsePrefetch(request);
      _scheduleBrowsePrefetch(entry.key, request);
    }
    if (_disposed || _scrollUpdateScheduled || _deferredLookups.isEmpty) return;
    _scrollUpdateScheduled = true;
    // Scroll offsets change before rows lay out. Admit requests once the new
    // viewport is known, sharing one listener/frame across all its cards.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollUpdateScheduled = false;
      _schedulePendingLookups();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _pruneScrollPositions() {
    if (_scrollPositions.isEmpty) return;
    final active = <ScrollPosition>{
      for (final request in _deferredLookups.values)
        for (final entry in request.contextPositions.entries)
          if (entry.key.mounted) ?entry.value.position,
    };
    _scrollPositions.removeWhere((position) {
      if (active.contains(position)) return false;
      position.removeListener(viewportChanged);
      return true;
    });
  }

  final Map<_DeferredCoverLookup, int> _priorityPassCache =
      Map<_DeferredCoverLookup, int>.identity();
  bool _priorityPassCacheScheduledClear = false;

  void _invalidatePriorityPassCache() {
    _priorityPassCache.clear();
  }

  int _cachedPriorityForRequest(_DeferredCoverLookup request) {
    final cached = _priorityPassCache[request];
    if (cached != null) return cached;
    final computed = _priorityForRequest(request);
    _priorityPassCache[request] = computed;
    if (!_priorityPassCacheScheduledClear) {
      _priorityPassCacheScheduledClear = true;
      scheduleMicrotask(() {
        _priorityPassCacheScheduledClear = false;
        _priorityPassCache.clear();
      });
    }
    return computed;
  }

  void _schedulePendingLookups() {
    if (_disposed || _interactionPaused || _scheduleBatchPending) return;
    _scheduleBatchPending = true;
    scheduleMicrotask(() {
      _scheduleBatchPending = false;
      if (_disposed || _interactionPaused) return;
      _invalidatePriorityPassCache();
      // A fling can recycle many rows while slow artwork occupies every slot.
      // Retire unsubmitted requests before sorting the next viewport's candidates.
      _deferredLookups.removeWhere((_, request) {
        request.contextPositions.removeWhere((context, _) => !context.mounted);
        // Queued keys still belong to the scheduler. Keep their request so a
        // returning row reuses it instead of retrying a duplicate key forever.
        if (request.submitted ||
            request.started ||
            request.hasUnscopedRequest ||
            request.activeTokens.isNotEmpty ||
            request.contextPositions.isNotEmpty) {
          return false;
        }
        request.result.complete(null);
        return true;
      });
      _pruneScrollPositions();
      if (!_deferredLookups.values.any((request) => !request.submitted)) {
        return;
      }
      // Admit this frame's cards together after layout, so the first built
      // cache-extent item cannot start before the viewport's center is known.
      _scheduler.setPaused(true);
      final requests =
          _deferredLookups.entries
              .where(
                (entry) =>
                    !entry.value.submitted &&
                    (entry.value.hasUnscopedRequest ||
                        entry.value.activeTokens.isNotEmpty ||
                        !_scrollUpdateScheduled),
              )
              .map(
                (entry) => (
                  key: entry.key,
                  request: entry.value,
                  priority: _cachedPriorityForRequest(entry.value),
                ),
              )
              .where((entry) => entry.priority < 0)
              .toList()
            ..sort((left, right) => left.priority.compareTo(right.priority));
      for (final entry in requests) {
        final request = entry.request;
        request.submitted = _scheduler.schedule(
          key: 'visible_library_cover:${entry.key}',
          priority: entry.priority,
          priorityResolver: () => _cachedPriorityForRequest(request),
          generation: _scheduler.currentGeneration,
          onDiscard: () => request.submitted = false,
          task: () => _runLookup(entry.key, request),
        );
      }
      _scheduler.setPaused(_interactionPaused);
      if (_deferredLookups.values.any(
        (request) => !request.submitted && _canRunLookup(request),
      )) {
        unawaited(_waitForCapacity());
      }
    });
  }

  Future<void> _waitForCapacity() async {
    if (_waitingForCapacity) return;
    _waitingForCapacity = true;
    await _scheduler.capacityAvailable;
    _waitingForCapacity = false;
    if (!_disposed) _schedulePendingLookups();
  }

  Future<void> _runLookup(String key, _DeferredCoverLookup request) async {
    if (request.result.isCompleted) return;
    // A cached page can become hidden while its request is queued. Keep the
    // same future for its return, without starting invisible cover discovery.
    if (!_disposed && !_canRunLookup(request)) {
      request.submitted = false;
      return;
    }
    final completer = request.result;
    request.started = true;
    try {
      final hasMountedRequester =
          request.hasUnscopedRequest ||
          request.activeTokens.isNotEmpty ||
          request.contextPositions.keys.any((context) => context.mounted);
      final value = !_disposed && hasMountedRequester
          ? await request.lookup()
          : null;
      if (!completer.isCompleted) completer.complete(value);
    } catch (error, stackTrace) {
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    } finally {
      if (identical(_deferredLookups[key], request)) {
        _deferredLookups.remove(key);
        for (final token in request.activeTokens) {
          _tokenKeys.remove(token);
        }
      }
      _pruneScrollPositions();
    }
  }

  bool _canRunLookup(_DeferredCoverLookup request) =>
      request.hasUnscopedRequest ||
      request.activeTokens.isNotEmpty ||
      !request.contextPositions.keys.any((context) => context.mounted) ||
      (!_scrollUpdateScheduled && _priorityForRequest(request) < 0);

  int _priorityForRequest(_DeferredCoverLookup request) {
    var priority =
        (request.hasUnscopedRequest || request.activeTokens.isNotEmpty)
        ? -2000
        : 1 << 30;
    for (final entry in request.contextPositions.entries) {
      if (!entry.key.mounted || !entry.value.tickerMode.value.enabled) continue;
      // Queued work can be reprioritized during a route's deactivation.
      final box = entry.key.renderObject;
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final ancestor = RenderAbstractViewport.maybeOf(box);
      final viewport = ancestor is RenderBox ? ancestor as RenderBox : null;
      if (viewport == null || !viewport.hasSize) {
        if (priority > -2000) priority = -2000;
        continue;
      }
      final bounds = MatrixUtils.transformRect(
        box.getTransformTo(viewport),
        Offset.zero & box.size,
      );
      final viewportBounds = viewport.paintBounds;
      final distance = (bounds.center - viewportBounds.center).distance;
      final extent = viewportBounds.longestSide;
      if (extent <= 0 || !distance.isFinite) continue;
      final candidate =
          (bounds.overlaps(viewportBounds) ? -2000 : 1000) +
          (distance * 1000 / extent).round().clamp(0, 999);
      if (candidate < priority) priority = candidate;
    }
    return priority;
  }

  void setInteractionPaused(bool paused) {
    _interactionPaused = paused;
    if (!paused && _deferredLookups.isNotEmpty) _schedulePendingLookups();
    _scheduler.setPaused(paused || _scheduleBatchPending);
    for (final entry in _browsePrefetches.entries) {
      if (paused) {
        _invalidateBrowsePrefetch(entry.value);
      } else {
        _scheduleBrowsePrefetch(entry.key, entry.value);
      }
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final owner in _browsePrefetches.keys.toList()) {
      cancelBrowsePrefetch(owner);
    }
    for (final position in _scrollPositions) {
      position.removeListener(viewportChanged);
    }
    _scrollPositions.clear();
    for (final request in _deferredLookups.values) {
      final completer = request.result;
      if (!completer.isCompleted) completer.complete(null);
    }
    _deferredLookups.clear();
    _tokenKeys.clear();
    await _scheduler.shutdown();
  }
}

final class _BrowseCoverPrefetch {
  late BuildContext context;
  late ValueListenable<TickerModeData> tickerMode;
  late ScrollController scrollController;
  Object? source;
  int itemCount = 0;
  int columnCount = 1;
  double topPadding = 0;
  double rowExtent = 1;
  List<double>? rowOffsets;
  GlobalKey? masonryGridKey;
  int cacheWidth = 0;
  bool preparedThumbnails = false;
  late Future<String?>? Function(int) coverAt;
  late bool Function() isActive;
  ScrollPosition? position;
  VoidCallback? listener;
  double offset = 0;
  (double, double)? dimensions;
  int direction = 1;
  int generation = 0;
  int completedGeneration = -1;
  bool running = false;
  bool attachScheduled = false;
  bool frameScheduled = false;
  bool suspended = false;
  Timer? timer;

  void detach() {
    final callback = listener;
    if (callback != null) {
      position?.removeListener(callback);
      position?.isScrollingNotifier.removeListener(callback);
    }
    position = null;
    listener = null;
  }
}

final class _DeferredCoverLookup {
  _DeferredCoverLookup(this.lookup);

  final Future<String?> Function() lookup;
  final result = Completer<String?>();
  final contextPositions =
      <
        Element,
        ({ScrollPosition? position, ValueListenable<TickerModeData> tickerMode})
      >{};
  final activeTokens = <Object>{};
  bool hasUnscopedRequest = false;
  bool submitted = false;
  bool started = false;
}
