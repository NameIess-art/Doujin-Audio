import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../application/browse_page_state_store.dart';
import '../state/app_runtime_providers.dart';
import '../../core/immutable_collections.dart';
import '../../core/widgets/sliver_masonry_grid.dart';

/// Restores display position without retaining routes or a second data source.
class BrowsePageScroll extends ConsumerStatefulWidget {
  const BrowsePageScroll({
    super.key,
    required this.pageKey,
    required this.controller,
    required this.child,
    this.displayState = const {},
    this.anchorIds = const [],
    this.anchorIndices,
    this.restoreReady = true,
  });
  final String pageKey;
  final ScrollController controller;
  final Widget child;
  final Map<String, Object?> displayState;
  final List<String> anchorIds;
  final Map<String, int>? anchorIndices;
  final bool restoreReady;

  /// A nested tree can supply its current order and layout for restoration.
  /// When the widget already receives indices, only the layout is needed here.
  static void setAnchorIds(
    BuildContext context,
    Iterable<String>? ids, {
    int? columnCount,
    double? rowExtent,
    double topPadding = 0,
    GlobalKey? masonryGridKey,
  }) {
    final owner = context
        .dependOnInheritedWidgetOfExactType<_BrowseAnchors>()
        ?.owner;
    if (owner == null) return;
    if (ids != null) owner._updateAnchorIds(ids);
    owner._masonryGridKey = masonryGridKey;
    owner._prepareColumns(columnCount, rowExtent, topPadding);
    owner._scheduleRestore();
  }

  @override
  ConsumerState<BrowsePageScroll> createState() => _BrowsePageScrollState();
}

class _BrowsePageScrollState extends ConsumerState<BrowsePageScroll>
    with WidgetsBindingObserver {
  static const int _maxRestoreAttempts = 6;

  late final BrowsePageStateStore _store;
  final Map<String, BuildContext> _anchors = {};
  bool _restored = false;
  bool _changingPage = false;
  bool _restoreScheduled = false;
  bool _anchorRestored = false;
  bool _applyingRestore = false;
  int _restoreAttempts = 0;
  late int _epoch;
  List<String> _anchorIds = const [];
  Map<String, int> _anchorIndices = const {};
  (double, double)? _lastDimensions;
  Timer? _metricsRestoreTimer;
  Key? _contentKey;
  int? _columnCount;
  GlobalKey? _masonryGridKey;
  ValueListenable<bool>? _windowResizingListenable;
  bool _pendingResizeAnchorRestore = false;

  bool get _isWindowResizing => _windowResizingListenable?.value ?? false;

  void _handleWindowResizingChanged() {
    if (_isWindowResizing) {
      _metricsRestoreTimer?.cancel();
      _metricsRestoreTimer = null;
      return;
    }
    if (!mounted || !_pendingResizeAnchorRestore) return;
    _pendingResizeAnchorRestore = false;
    _scheduleDebouncedAnchorRestore();
  }

  double? _masonryAnchorDestination(String anchor, double? anchorOffset) {
    final index = _anchorIndices[anchor];
    final masonry = _masonryGridKey?.currentContext?.findRenderObject();
    if (index == null || masonry is! RenderSliverMasonryGrid) return null;
    final offset = masonry.scrollOffsetForIndex(index);
    return offset == null ? null : offset - (anchorOffset ?? 0);
  }

  void _updateAnchorIds(Iterable<String> ids) {
    // Library and online projections already own immutable ordered snapshots.
    // Reuse those identities; mutable callers still receive a defensive copy.
    final next = immutableList(ids);
    if (identical(next, _anchorIds) || listEquals(next, _anchorIds)) return;
    _anchorIds = next;
    final indices = <String, int>{};
    for (var index = 0; index < next.length; index++) {
      indices.putIfAbsent(next[index], () => index);
    }
    _anchorIndices = indices;
  }

  void _prepareColumns(int? columns, double? extent, double topPadding) {
    final previous = _columnCount;
    _columnCount = columns;
    if (previous == null ||
        columns == null ||
        columns == previous ||
        !_restored ||
        !widget.restoreReady ||
        !widget.controller.hasClients) {
      return;
    }
    final position = widget.controller.position;
    if (!position.hasContentDimensions ||
        position.isScrollingNotifier.value ||
        position.pixels <= position.minScrollExtent) {
      return;
    }
    if (extent == null) {
      for (final anchor in _anchors.values) {
        final box = anchor.findRenderObject();
        if (box is RenderBox && box.attached && box.hasSize) {
          extent = box.size.height;
          break;
        }
      }
    }
    if (extent == null || extent <= 0) return;
    _save();
    final saved = _store.stateFor(widget.pageKey);
    final index = _anchorIndices[saved['anchor']];
    final offset = (saved['anchorOffset'] as num?)?.toDouble();
    if (index == null || offset == null) return;
    final destination = (topPadding + (index ~/ columns) * extent - offset)
        .clamp(position.minScrollExtent, double.infinity);
    // Column grouping changes before the viewport lays out. Correct its offset
    // without notifying widgets or painting the old pixel window for one frame.
    position.correctBy(destination - position.pixels);
    _anchorRestored = false;
    _restoreAttempts = 0;
  }

  @override
  void initState() {
    super.initState();
    _store = ref.read(browsePageStateStoreProvider);
    _epoch = _store.epoch;
    if (defaultTargetPlatform == TargetPlatform.windows) {
      final resizing = ref.read(windowsWindowControlsProvider).resizing;
      _windowResizingListenable = resizing;
      resizing.addListener(_handleWindowResizingChanged);
    }
    WidgetsBinding.instance.addObserver(this);
    _store.update(widget.pageKey, widget.displayState, epoch: _epoch);
    _scheduleRestore();
  }

  @override
  void didUpdateWidget(covariant BrowsePageScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pageKey != widget.pageKey) {
      _metricsRestoreTimer?.cancel();
      _metricsRestoreTimer = null;
      _save(key: oldWidget.pageKey, displayState: oldWidget.displayState);
      _epoch = _store.epoch;
      _restored = false;
      _changingPage = true;
      _anchorRestored = false;
      _restoreAttempts = 0;
      _scheduleRestore();
    }
    if (oldWidget.anchorIndices != null && widget.anchorIndices == null) {
      _anchorIndices = const {};
    }
    _store.update(widget.pageKey, widget.displayState, epoch: _epoch);
    if (!oldWidget.restoreReady &&
        widget.restoreReady &&
        !_restored &&
        ((_store.stateFor(widget.pageKey)['offset'] as num?) ?? 0) > 0) {
      // Lazy lists can retain their old extent when only offscreen rows change.
      // Recreate the viewport for pending restoration; retain user scrolling.
      _contentKey = UniqueKey();
    }
  }

  void _scheduleRestore() {
    if (!mounted ||
        !widget.restoreReady ||
        _restoreScheduled ||
        (_restored && _anchorRestored)) {
      return;
    }
    if (_restored && _isWindowResizing) {
      _pendingResizeAnchorRestore = true;
      return;
    }
    _restoreScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreScheduled = false;
      if (!mounted ||
          !widget.restoreReady ||
          _epoch != _store.epoch ||
          !widget.controller.hasClients) {
        return;
      }
      final position = widget.controller.position;
      if ((_restored && _anchorRestored) ||
          position.isScrollingNotifier.value) {
        return;
      }
      if (!position.hasContentDimensions) return;
      final saved = _store.stateFor(widget.pageKey);
      final offset =
          (saved['offset'] as num?)?.toDouble() ??
          (_changingPage ? 0.0 : position.pixels);
      if (!_restored) {
        if (offset > 0 && position.maxScrollExtent == 0) return;
        _restored = true;
        _changingPage = false;
        _applyingRestore = true;
        position.jumpTo(
          offset.clamp(position.minScrollExtent, position.maxScrollExtent),
        );
        _applyingRestore = false;
        _scheduleRestore();
        return;
      }
      // Refresh can insert rows before the saved first item. A page saved at
      // the top must keep showing the new first item instead of following it.
      if (offset <= position.minScrollExtent) {
        _anchorRestored = true;
        return;
      }
      final anchor = saved['anchor'];
      final anchorOffset = (saved['anchorOffset'] as num?)?.toDouble();
      final target = anchor is String ? _anchors[anchor] : null;
      final box = target?.findRenderObject();
      double? destination;
      if (anchorOffset != null && box is RenderBox && box.attached) {
        destination = RenderAbstractViewport.maybeOf(
          box,
        )?.getOffsetToReveal(box, 0).offset;
        if (destination != null) destination -= anchorOffset;
      } else if (anchor is String && _anchorIndices.containsKey(anchor)) {
        destination = _masonryAnchorDestination(anchor, anchorOffset);
        // Lazy lists may put the stable item outside the old pixel window after
        // insertion or a layout change. Estimate from currently mounted rows,
        // then use the item's actual geometry on the next frame.
        if (destination == null) {
          final targetIndex = _anchorIndices[anchor]!;
          (int, RenderBox)? firstEntry;
          (int, RenderBox)? lastEntry;
          for (final entry in _anchors.entries) {
            final index = _anchorIndices[entry.key];
            final render = entry.value.findRenderObject();
            if (index == null || render is! RenderBox || !render.attached) {
              continue;
            }
            if (firstEntry == null || index < firstEntry.$1) {
              firstEntry = (index, render);
            }
            if (lastEntry == null || index >= lastEntry.$1) {
              lastEntry = (index, render);
            }
          }
          if (firstEntry != null &&
              lastEntry != null &&
              lastEntry.$1 > firstEntry.$1) {
            final firstOffset = RenderAbstractViewport.maybeOf(
              firstEntry.$2,
            )?.getOffsetToReveal(firstEntry.$2, 0).offset;
            final lastOffset = RenderAbstractViewport.maybeOf(
              lastEntry.$2,
            )?.getOffsetToReveal(lastEntry.$2, 0).offset;
            if (firstOffset != null &&
                lastOffset != null &&
                lastOffset > firstOffset) {
              final stride =
                  (lastOffset - firstOffset) / (lastEntry.$1 - firstEntry.$1);
              destination =
                  firstOffset +
                  (targetIndex - firstEntry.$1) * stride -
                  (anchorOffset ?? 0);
            }
          }
        }
      }
      if (destination != null) {
        final clamped = destination.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((clamped - position.pixels).abs() > 0.5) {
          _applyingRestore = true;
          position.jumpTo(clamped);
          _applyingRestore = false;
          _restoreAttempts++;
          if (_restoreAttempts < _maxRestoreAttempts) {
            _scheduleRestore();
            return;
          }
        }
      }
      _restoreAttempts = 0;
      _anchorRestored = true;
    });
  }

  void _save({String? key, Map<String, Object?>? displayState}) {
    if (!_restored ||
        _applyingRestore ||
        _epoch != _store.epoch ||
        !widget.controller.hasClients) {
      return;
    }
    final position = widget.controller.position;
    if (!position.hasContentDimensions) return;
    String? firstId;
    double? firstOffset;
    final viewport = context.findRenderObject();
    if (viewport is RenderBox && viewport.attached && viewport.hasSize) {
      RenderAbstractViewport? abstractViewport;
      for (final entry in _anchors.entries) {
        final box = entry.value.findRenderObject();
        if (box is! RenderBox || !box.attached || !box.hasSize) continue;
        abstractViewport ??= RenderAbstractViewport.maybeOf(box);
        final reveal = abstractViewport?.getOffsetToReveal(box, 0);
        if (reveal == null) continue;
        final top = reveal.offset - position.pixels;
        if (top + box.size.height <= 0 || top >= viewport.size.height) continue;
        if (firstOffset == null || top < firstOffset) {
          firstId = entry.key;
          firstOffset = top;
        }
      }
    }
    _store.update(key ?? widget.pageKey, {
      'offset': position.pixels,
      'anchor': firstId,
      'anchorOffset': firstOffset,
      ...(displayState ?? widget.displayState),
    }, epoch: _epoch);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _save();
    }
  }

  static const _viewportResizeDebounce = Duration(milliseconds: 64);

  void _scheduleDebouncedAnchorRestore() {
    _metricsRestoreTimer?.cancel();
    _metricsRestoreTimer = Timer(_viewportResizeDebounce, () {
      _metricsRestoreTimer = null;
      if (!mounted ||
          !_restored ||
          (widget.controller.hasClients &&
              widget.controller.position.isScrollingNotifier.value)) {
        return;
      }
      _anchorRestored = false;
      _restoreAttempts = 0;
      _scheduleRestore();
    });
  }

  @override
  void dispose() {
    _metricsRestoreTimer?.cancel();
    _metricsRestoreTimer = null;
    _windowResizingListenable?.removeListener(_handleWindowResizingChanged);
    _windowResizingListenable = null;
    _save();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.anchorIndices case final indices?) {
      _anchorIds = const [];
      _anchorIndices = indices;
    } else if (widget.anchorIds.isNotEmpty) {
      _updateAnchorIds(widget.anchorIds);
    }
    _scheduleRestore();
    return _BrowseAnchors(
      owner: this,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) {
            final dimensions = (
              notification.metrics.viewportDimension,
              notification.metrics.maxScrollExtent,
            );
            final previous = _lastDimensions;
            _lastDimensions = dimensions;
            if (previous != null &&
                previous != dimensions &&
                _restored &&
                !(widget.controller.hasClients &&
                    widget.controller.position.isScrollingNotifier.value)) {
              if (_isWindowResizing) {
                // Defer scroll-anchor jumps until the live window drag ends so
                // horizontal and vertical resizes do not bounce list content.
                _metricsRestoreTimer?.cancel();
                _metricsRestoreTimer = null;
                _pendingResizeAnchorRestore = true;
              } else if (previous.$1 != dimensions.$1) {
                // Debounce viewport height drags so continuous window resizing
                // does not issue a next-frame jumpTo on every resize frame.
                _scheduleDebouncedAnchorRestore();
              } else {
                _metricsRestoreTimer?.cancel();
                _metricsRestoreTimer = null;
                _anchorRestored = false;
                _restoreAttempts = 0;
                _scheduleRestore();
              }
            } else {
              _scheduleRestore();
            }
          }
          return false;
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            // Loading placeholders may scroll before this page's controller
            // attaches. Their gestures must not cancel the pending restoration.
            if (notification.depth != 0 || !widget.controller.hasClients) {
              return false;
            }
            if (notification is ScrollStartNotification && !_applyingRestore) {
              _metricsRestoreTimer?.cancel();
              _metricsRestoreTimer = null;
              _pendingResizeAnchorRestore = false;
              if (widget.controller.position.isScrollingNotifier.value) {
                // A fresh interaction after clearing begins a new snapshot.
                _epoch = _store.epoch;
              }
              _restored = _anchorRestored = true;
              _restoreAttempts = 0;
            }
            if (notification is ScrollEndNotification) _save();
            return false;
          },
          child: Listener(
            onPointerDown: (_) {
              if (!widget.restoreReady && widget.controller.hasClients) {
                _restored = _anchorRestored = true;
              _restoreAttempts = 0;
              }
            },
            child: KeyedSubtree(key: _contentKey, child: widget.child),
          ),
        ),
      ),
    );
  }
}

class _BrowseAnchors extends InheritedWidget {
  const _BrowseAnchors({required this.owner, required super.child});
  final _BrowsePageScrollState owner;
  @override
  bool updateShouldNotify(_BrowseAnchors oldWidget) => owner != oldWidget.owner;
}

class BrowseAnchor extends StatefulWidget {
  const BrowseAnchor({super.key, required this.id, required this.child});
  final String id;
  final Widget child;
  @override
  State<BrowseAnchor> createState() => _BrowseAnchorState();
}

class _BrowseAnchorState extends State<BrowseAnchor> {
  _BrowsePageScrollState? _owner;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _owner?._anchors.remove(widget.id);
    _owner = context
        .getInheritedWidgetOfExactType<_BrowseAnchors>()
        ?.owner;
    final owner = _owner;
    if (owner != null) {
      owner._anchors[widget.id] = context;
      if (!owner._restored || !owner._anchorRestored) {
        owner._scheduleRestore();
      }
    }
  }

  @override
  void didUpdateWidget(covariant BrowseAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final owner = _owner;
    if (owner != null) {
      if (oldWidget.id != widget.id) owner._anchors.remove(oldWidget.id);
      owner._anchors[widget.id] = context;
      if (!owner._restored || !owner._anchorRestored) {
        owner._scheduleRestore();
      }
    }
  }

  @override
  void dispose() {
    if (identical(_owner?._anchors[widget.id], context)) {
      _owner?._anchors.remove(widget.id);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
