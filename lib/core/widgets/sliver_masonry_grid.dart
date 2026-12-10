import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Parent data used by [RenderSliverMasonryGrid].
class SliverMasonryGridParentData extends SliverMultiBoxAdaptorParentData {
  double crossAxisOffset = 0.0;
  int column = 0;
}

/// A lazy multi-column waterfall (masonry) sliver that packs variable-height
/// children into the shortest column without vertical gaps.
class SliverMasonryGrid extends SliverMultiBoxAdaptorWidget {
  const SliverMasonryGrid({
    super.key,
    required super.delegate,
    required this.crossAxisCount,
    this.mainAxisSpacing = 0.0,
    this.crossAxisSpacing = 0.0,
    this.layoutKey,
  }) : assert(crossAxisCount >= 1),
       assert(mainAxisSpacing >= 0.0),
       assert(crossAxisSpacing >= 0.0);

  SliverMasonryGrid.builder({
    super.key,
    required this.crossAxisCount,
    required NullableIndexedWidgetBuilder itemBuilder,
    int? itemCount,
    ChildIndexGetter? findChildIndexCallback,
    bool addAutomaticKeepAlives = true,
    bool addRepaintBoundaries = true,
    bool addSemanticIndexes = true,
    this.mainAxisSpacing = 0.0,
    this.crossAxisSpacing = 0.0,
    this.layoutKey,
  }) : assert(crossAxisCount >= 1),
       assert(mainAxisSpacing >= 0.0),
       assert(crossAxisSpacing >= 0.0),
       super(
         delegate: SliverChildBuilderDelegate(
           itemBuilder,
           childCount: itemCount,
           findChildIndexCallback: findChildIndexCallback,
           addAutomaticKeepAlives: addAutomaticKeepAlives,
           addRepaintBoundaries: addRepaintBoundaries,
           addSemanticIndexes: addSemanticIndexes,
         ),
       );

  final int crossAxisCount;
  final double mainAxisSpacing;
  final double crossAxisSpacing;

  /// Optional token invalidated when offscreen item order or heights may have
  /// changed without altering [crossAxisCount] or viewport width.
  final Object? layoutKey;

  @override
  RenderSliverMasonryGrid createRenderObject(BuildContext context) {
    final element = context as SliverMultiBoxAdaptorElement;
    return RenderSliverMasonryGrid(
      childManager: element,
      crossAxisCount: crossAxisCount,
      mainAxisSpacing: mainAxisSpacing,
      crossAxisSpacing: crossAxisSpacing,
      layoutKey: layoutKey,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderSliverMasonryGrid renderObject,
  ) {
    renderObject
      ..crossAxisCount = crossAxisCount
      ..mainAxisSpacing = mainAxisSpacing
      ..crossAxisSpacing = crossAxisSpacing
      ..layoutKey = layoutKey;
  }
}

class RenderSliverMasonryGrid extends RenderSliverMultiBoxAdaptor {
  RenderSliverMasonryGrid({
    required super.childManager,
    required int crossAxisCount,
    double mainAxisSpacing = 0.0,
    double crossAxisSpacing = 0.0,
    Object? layoutKey,
  }) : _crossAxisCount = crossAxisCount,
       _mainAxisSpacing = mainAxisSpacing,
       _crossAxisSpacing = crossAxisSpacing,
       _layoutKey = layoutKey;

  int _crossAxisCount;
  int get crossAxisCount => _crossAxisCount;
  set crossAxisCount(int value) {
    if (_crossAxisCount == value) return;
    _crossAxisCount = value;
    _invalidateLayoutCache();
    markNeedsLayout();
  }

  double _mainAxisSpacing;
  double get mainAxisSpacing => _mainAxisSpacing;
  set mainAxisSpacing(double value) {
    if (_mainAxisSpacing == value) return;
    _mainAxisSpacing = value;
    _invalidateLayoutCache();
    markNeedsLayout();
  }

  double _crossAxisSpacing;
  double get crossAxisSpacing => _crossAxisSpacing;
  set crossAxisSpacing(double value) {
    if (_crossAxisSpacing == value) return;
    _crossAxisSpacing = value;
    _invalidateLayoutCache();
    markNeedsLayout();
  }

  Object? _layoutKey;
  Object? get layoutKey => _layoutKey;
  set layoutKey(Object? value) {
    if (_layoutKey == value) return;
    _layoutKey = value;
    _invalidateLayoutCache();
    markNeedsLayout();
  }

  double? _lastChildCrossAxisExtent;
  final List<double> _extents = <double>[];
  final List<int> _columns = <int>[];
  final List<double> _offsets = <double>[];
  final List<double> _prefixMaxTrailing = <double>[];
  List<double> _laneEndOffsets = const <double>[];
  List<bool> _laneHasVisible = const <bool>[];
  bool _cacheInvalidated = true;

  void _invalidateLayoutCache() {
    _cacheInvalidated = true;
  }

  void _clearCache(int cols) {
    _extents.clear();
    _columns.clear();
    _offsets.clear();
    _prefixMaxTrailing.clear();
    _laneEndOffsets = List<double>.filled(cols, 0.0);
    _laneHasVisible = List<bool>.filled(cols, false);
    _cacheInvalidated = false;
  }

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! SliverMasonryGridParentData) {
      child.parentData = SliverMasonryGridParentData();
    }
  }

  @override
  double childMainAxisPosition(RenderBox child) {
    return childScrollOffset(child)! - constraints.scrollOffset;
  }

  @override
  double childCrossAxisPosition(RenderBox child) {
    return (child.parentData! as SliverMasonryGridParentData).crossAxisOffset;
  }

  double _crossAxisOffsetForColumn(
    int column,
    double childCrossAxisExtent,
    SliverConstraints constraints,
  ) {
    final offset = column * (childCrossAxisExtent + _crossAxisSpacing);
    if (constraints.crossAxisDirection == AxisDirection.left) {
      return constraints.crossAxisExtent - childCrossAxisExtent - offset;
    }
    return offset;
  }

  int _shortestColumn() {
    var bestColumn = 0;
    var bestOffset = _laneEndOffsets[0];
    for (var col = 1; col < _laneEndOffsets.length; col++) {
      if (_laneEndOffsets[col] < bestOffset) {
        bestOffset = _laneEndOffsets[col];
        bestColumn = col;
      }
    }
    return bestColumn;
  }

  double _nextPlacementOffset() {
    var minNext = _laneHasVisible[0]
        ? _laneEndOffsets[0] + _mainAxisSpacing
        : 0.0;
    for (var col = 1; col < _laneEndOffsets.length; col++) {
      final candidate = _laneHasVisible[col]
          ? _laneEndOffsets[col] + _mainAxisSpacing
          : 0.0;
      if (candidate < minNext) minNext = candidate;
    }
    return minNext;
  }

  bool _needsMoreTrailing(int lastIndex, double targetEndScrollOffset) {
    final nextIndex = lastIndex + 1;
    if (nextIndex < _offsets.length) {
      return _offsets[nextIndex] <= targetEndScrollOffset;
    }
    return _nextPlacementOffset() <= targetEndScrollOffset;
  }

  double _maxLaneEndOffset() {
    var maxEnd = _laneEndOffsets[0];
    for (var col = 1; col < _laneEndOffsets.length; col++) {
      if (_laneEndOffsets[col] > maxEnd) maxEnd = _laneEndOffsets[col];
    }
    return maxEnd;
  }

  void _appendPlacement(double extent) {
    final col = _shortestColumn();
    final double offset;
    if (extent <= 0.0) {
      offset = _laneEndOffsets[col];
    } else {
      offset = _laneHasVisible[col]
          ? _laneEndOffsets[col] + _mainAxisSpacing
          : 0.0;
      _laneEndOffsets[col] = offset + extent;
      _laneHasVisible[col] = true;
    }
    _extents.add(extent);
    _columns.add(col);
    _offsets.add(offset);
    final trailing = offset + extent;
    _prefixMaxTrailing.add(
      _prefixMaxTrailing.isEmpty
          ? trailing
          : math.max(_prefixMaxTrailing.last, trailing),
    );
  }

  void _rebuildPlacements(int cols) {
    _columns.clear();
    _offsets.clear();
    _prefixMaxTrailing.clear();
    _laneEndOffsets = List<double>.filled(cols, 0.0);
    _laneHasVisible = List<bool>.filled(cols, false);
    for (var i = 0; i < _extents.length; i++) {
      final extent = _extents[i];
      final col = _shortestColumn();
      final double offset;
      if (extent <= 0.0) {
        offset = _laneEndOffsets[col];
      } else {
        offset = _laneHasVisible[col]
            ? _laneEndOffsets[col] + _mainAxisSpacing
            : 0.0;
        _laneEndOffsets[col] = offset + extent;
        _laneHasVisible[col] = true;
      }
      _columns.add(col);
      _offsets.add(offset);
      final trailing = offset + extent;
      _prefixMaxTrailing.add(
        _prefixMaxTrailing.isEmpty
            ? trailing
            : math.max(_prefixMaxTrailing.last, trailing),
      );
    }
  }

  int _firstIndexReaching(double scrollOffset) {
    var low = 0;
    var high = _prefixMaxTrailing.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (_prefixMaxTrailing[mid] < scrollOffset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  void _applyParentData(
    RenderBox child,
    int index,
    double childCrossAxisExtent,
    SliverConstraints constraints,
  ) {
    final parentData = child.parentData! as SliverMasonryGridParentData;
    final col = _columns[index];
    parentData
      ..column = col
      ..layoutOffset = _offsets[index]
      ..crossAxisOffset = _crossAxisOffsetForColumn(
        col,
        childCrossAxisExtent,
        constraints,
      );
  }

  @override
  void performLayout() {
    final SliverConstraints constraints = this.constraints;
    childManager.didStartLayout();
    childManager.setDidUnderflow(false);

    final double scrollOffset =
        constraints.scrollOffset + constraints.cacheOrigin;
    assert(scrollOffset >= 0.0);
    final double remainingExtent = constraints.remainingCacheExtent;
    assert(remainingExtent >= 0.0);
    final double targetEndScrollOffset = scrollOffset + remainingExtent;

    final int cols = math.max(1, _crossAxisCount);
    final double usableCrossAxisExtent = math.max(
      0.0,
      constraints.crossAxisExtent - _crossAxisSpacing * (cols - 1),
    );
    final double childCrossAxisExtent = usableCrossAxisExtent / cols;
    final BoxConstraints childConstraints = constraints.asBoxConstraints(
      crossAxisExtent: childCrossAxisExtent,
    );

    final bool widthChanged =
        _lastChildCrossAxisExtent == null ||
        (_lastChildCrossAxisExtent! - childCrossAxisExtent).abs() > 0.01;
    final bool colsChanged = _laneEndOffsets.length != cols;
    if (_cacheInvalidated ||
        colsChanged ||
        _lastChildCrossAxisExtent == null ||
        _lastChildCrossAxisExtent! <= 0 ||
        _extents.isEmpty) {
      if (_cacheInvalidated || widthChanged || colsChanged) {
        _lastChildCrossAxisExtent = childCrossAxisExtent;
        _clearCache(cols);
        if (childCount > 0) {
          collectGarbage(childCount, 0);
        }
      }
    } else if (widthChanged) {
      // Preserve mounted children and proportional height estimates across
      // same-column width changes (e.g., sidebar/split-pane animation or window
      // resize) so the sliver does not unmount and rebuild from index 0 per frame.
      final ratio = childCrossAxisExtent / _lastChildCrossAxisExtent!;
      _lastChildCrossAxisExtent = childCrossAxisExtent;
      for (var i = 0; i < _extents.length; i++) {
        _extents[i] = _extents[i] * ratio;
      }
      _rebuildPlacements(cols);
    }

    final int totalChildCount = childManager.childCount;
    if (totalChildCount == 0) {
      if (childCount > 0) collectGarbage(childCount, 0);
      _clearCache(cols);
      geometry = SliverGeometry.zero;
      childManager.didFinishLayout();
      return;
    }
    if (_extents.length > totalChildCount) {
      _extents.length = totalChildCount;
      _rebuildPlacements(cols);
    }

    // Re-enter measured destinations directly instead of rebuilding every item
    // between disjoint viewports during scrollbar drags or restored positions.
    if (firstChild != null) {
      final firstIndex = indexOf(firstChild!);
      if (firstIndex >= _extents.length) {
        collectGarbage(childCount, 0);
      } else {
        final lastIndex = indexOf(lastChild!);
        final beforeLiveRange = _offsets[firstIndex] > targetEndScrollOffset;
        final afterLiveRange =
            lastIndex < _prefixMaxTrailing.length &&
            _prefixMaxTrailing[lastIndex] < scrollOffset &&
            _firstIndexReaching(scrollOffset) < _extents.length;
        if (beforeLiveRange || afterLiveRange) {
          collectGarbage(childCount, 0);
        }
      }
    }

    bool firstAlreadyLaidOut = false;
    bool cacheNeedsRebuild = false;

    if (firstChild == null) {
      var initialIndex = 0;
      if (_prefixMaxTrailing.isNotEmpty && scrollOffset > 0.0) {
        initialIndex = _firstIndexReaching(scrollOffset);
        if (initialIndex >= totalChildCount) {
          initialIndex = totalChildCount - 1;
        }
      }
      final double initialOffset = initialIndex < _offsets.length
          ? _offsets[initialIndex]
          : 0.0;
      if (!addInitialChild(index: initialIndex, layoutOffset: initialOffset)) {
        if (initialIndex > 0 && _extents.isNotEmpty) {
          final fallbackIndex = _extents.length - 1;
          if (!addInitialChild(
            index: fallbackIndex,
            layoutOffset: _offsets[fallbackIndex],
          )) {
            geometry = SliverGeometry.zero;
            childManager.didFinishLayout();
            return;
          }
          initialIndex = fallbackIndex;
        } else {
          geometry = SliverGeometry.zero;
          childManager.didFinishLayout();
          return;
        }
      }
      firstChild!.layout(childConstraints, parentUsesSize: true);
      firstAlreadyLaidOut = true;
      final extent = paintExtentOf(firstChild!);
      if (initialIndex == _extents.length) {
        _appendPlacement(extent);
      } else if (initialIndex < _extents.length) {
        if ((_extents[initialIndex] - extent).abs() > 0.01) {
          _extents[initialIndex] = extent;
          cacheNeedsRebuild = true;
        }
      }
    }

    // Prepend leading children when scrolling upward into cached items.
    while (indexOf(firstChild!) > 0) {
      final prevIndex = indexOf(firstChild!) - 1;
      if (prevIndex >= _prefixMaxTrailing.length ||
          _prefixMaxTrailing[prevIndex] < scrollOffset) {
        break;
      }
      final RenderBox? leading = insertAndLayoutLeadingChild(
        childConstraints,
        parentUsesSize: true,
      );
      if (leading == null) break;
      final extent = paintExtentOf(leading);
      if ((_extents[prevIndex] - extent).abs() > 0.01) {
        _extents[prevIndex] = extent;
        cacheNeedsRebuild = true;
      }
    }

    // Lay out all currently mounted children and detect dynamic height changes.
    RenderBox? child = firstAlreadyLaidOut
        ? childAfter(firstChild!)
        : firstChild;
    while (child != null) {
      child.layout(childConstraints, parentUsesSize: true);
      final idx = indexOf(child);
      final extent = paintExtentOf(child);
      if (idx == _extents.length) {
        _appendPlacement(extent);
      } else if (idx < _extents.length) {
        if ((_extents[idx] - extent).abs() > 0.01) {
          _extents[idx] = extent;
          cacheNeedsRebuild = true;
        }
      }
      child = childAfter(child);
    }

    if (cacheNeedsRebuild) {
      _rebuildPlacements(cols);
    }

    // Advance trailing children until every column reaches targetEndScrollOffset.
    bool reachedEnd = false;
    bool trailingNeedsRebuild = false;
    while (_needsMoreTrailing(indexOf(lastChild!), targetEndScrollOffset)) {
      final RenderBox? next = insertAndLayoutChild(
        childConstraints,
        after: lastChild,
        parentUsesSize: true,
      );
      if (next == null) {
        reachedEnd = true;
        break;
      }
      final idx = indexOf(next);
      final extent = paintExtentOf(next);
      if (idx == _extents.length) {
        if (trailingNeedsRebuild) {
          _rebuildPlacements(cols);
          trailingNeedsRebuild = false;
        }
        _appendPlacement(extent);
      } else if (idx < _extents.length) {
        final delta = extent - _extents[idx];
        if (delta.abs() > 0.01) {
          _extents[idx] = extent;
          _laneEndOffsets[_columns[idx]] += delta;
          trailingNeedsRebuild = true;
        }
      }

      // Bound live children during large downward jumps (e.g. scrollbar drag).
      if (childCount > cols * 4) {
        if (trailingNeedsRebuild) {
          _rebuildPlacements(cols);
          trailingNeedsRebuild = false;
        }
        var leadingToDrop = 0;
        var scan = firstChild;
        while (scan != null && scan != lastChild) {
          final scanIndex = indexOf(scan);
          if (_prefixMaxTrailing[scanIndex] < scrollOffset) {
            leadingToDrop++;
            scan = childAfter(scan);
          } else {
            break;
          }
        }
        if (leadingToDrop > 0) {
          collectGarbage(leadingToDrop, 0);
        }
      }
    }
    if (trailingNeedsRebuild) {
      _rebuildPlacements(cols);
    }

    // Apply exact positions to every mounted child.
    for (var current = firstChild; current != null; current = childAfter(current)) {
      _applyParentData(current, indexOf(current), childCrossAxisExtent, constraints);
    }

    // Collect leading and trailing garbage while preserving contiguous indices.
    var leadingGarbage = 0;
    for (
      var current = firstChild;
      current != null && current != lastChild;
      current = childAfter(current)
    ) {
      if (_prefixMaxTrailing[indexOf(current)] < scrollOffset) {
        leadingGarbage++;
      } else {
        break;
      }
    }

    var trailingGarbage = 0;
    for (
      var current = lastChild;
      current != null && childCount - leadingGarbage - trailingGarbage > 1;
      current = childBefore(current)
    ) {
      if (_offsets[indexOf(current)] > targetEndScrollOffset) {
        trailingGarbage++;
      } else {
        break;
      }
    }

    collectGarbage(leadingGarbage, trailingGarbage);

    // Re-apply parent data if any leading items remain after GC (no-op when clean).
    final double maxMeasuredScrollOffset = _maxLaneEndOffset();
    final bool atEnd = reachedEnd || _extents.length >= totalChildCount;
    final double endScrollOffset;
    if (atEnd) {
      endScrollOffset = maxMeasuredScrollOffset;
    } else if (_extents.isNotEmpty) {
      endScrollOffset = math.max(
        maxMeasuredScrollOffset,
        maxMeasuredScrollOffset * (totalChildCount / _extents.length),
      );
    } else {
      endScrollOffset = maxMeasuredScrollOffset;
    }

    if (reachedEnd && maxMeasuredScrollOffset < targetEndScrollOffset) {
      childManager.setDidUnderflow(true);
    }

    final double paintExtent = calculatePaintOffset(
      constraints,
      from: 0.0,
      to: endScrollOffset,
    );
    final double cacheExtent = calculateCacheOffset(
      constraints,
      from: 0.0,
      to: endScrollOffset,
    );

    geometry = SliverGeometry(
      scrollExtent: endScrollOffset,
      paintExtent: paintExtent,
      cacheExtent: cacheExtent,
      maxPaintExtent: endScrollOffset,
      hasVisualOverflow:
          endScrollOffset > targetEndScrollOffset ||
          constraints.scrollOffset > 0.0,
    );
    childManager.didFinishLayout();
  }
}
