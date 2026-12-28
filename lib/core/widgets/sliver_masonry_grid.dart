import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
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
    this.estimatedItemExtent,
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
    this.estimatedItemExtent,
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

  /// Typical item height for navigating beyond the measured range. The
  /// destination still uses its actual child sizes once laid out.
  final double? estimatedItemExtent;

  @override
  RenderSliverMasonryGrid createRenderObject(BuildContext context) {
    final element = context as SliverMultiBoxAdaptorElement;
    return RenderSliverMasonryGrid(
      childManager: element,
      crossAxisCount: crossAxisCount,
      mainAxisSpacing: mainAxisSpacing,
      crossAxisSpacing: crossAxisSpacing,
      layoutKey: layoutKey,
      estimatedItemExtent: estimatedItemExtent,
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
      ..layoutKey = layoutKey
      ..estimatedItemExtent = estimatedItemExtent;
  }
}

class RenderSliverMasonryGrid extends RenderSliverMultiBoxAdaptor {
  RenderSliverMasonryGrid({
    required super.childManager,
    required int crossAxisCount,
    double mainAxisSpacing = 0.0,
    double crossAxisSpacing = 0.0,
    Object? layoutKey,
    double? estimatedItemExtent,
  }) : _crossAxisCount = crossAxisCount,
       _mainAxisSpacing = mainAxisSpacing,
       _crossAxisSpacing = crossAxisSpacing,
       _layoutKey = layoutKey,
       _estimatedItemExtent = estimatedItemExtent;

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

  double? _estimatedItemExtent;
  set estimatedItemExtent(double? value) {
    if (_estimatedItemExtent == value) return;
    _estimatedItemExtent = value;
    markNeedsLayout();
  }

  final _placements = ListQueue<_MasonryPlacement>();
  int _placedCount = 0;
  double _maxTrailing = 0;
  List<double> _laneEndOffsets = const <double>[];
  List<bool> _laneHasVisible = const <bool>[];
  double? _lastLayoutWidth;
  double? _visibleExtentEstimate;
  bool _cacheInvalidated = true;

  double? get _typicalExtent => _visibleExtentEstimate ?? _estimatedItemExtent;

  /// The current paint window, excluding mounted children in the cache area.
  ({int first, int last})? get visibleItemRange {
    if (!attached || geometry == null || firstChild == null) return null;
    final start = constraints.scrollOffset;
    final end = start + constraints.remainingPaintExtent;
    if (end <= start) return null;
    int? first;
    int? last;
    for (var child = firstChild; child != null; child = childAfter(child)) {
      final offset = childScrollOffset(child)!;
      if (offset >= end) continue;
      final extent = paintExtentOf(child);
      if (extent <= 0 || offset + extent <= start) continue;
      final index = indexOf(child);
      first ??= index;
      last = index;
    }
    return first == null ? null : (first: first, last: last!);
  }

  /// Scroll position for restoring an anchor outside the live children.
  double? scrollOffsetForIndex(int index) {
    if (!attached || geometry == null || index < 0) return null;
    final preceding = constraints.precedingScrollExtent;
    if (index < _placedCount) return preceding + _placementAt(index).offset;
    final extent = _typicalExtent;
    if (extent == null || _laneEndOffsets.isEmpty) return null;
    return preceding +
        _nextPlacementOffset() +
        ((index - _placedCount) ~/ _crossAxisCount) *
            (extent + _mainAxisSpacing);
  }

  void _invalidateLayoutCache() {
    _cacheInvalidated = true;
  }

  void _clearCache(int cols) {
    _placements.clear();
    _placedCount = 0;
    _maxTrailing = 0;
    _visibleExtentEstimate = null;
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

  bool _needsMoreTrailing(
    int lastIndex,
    int runIndex,
    double targetEndScrollOffset,
    int totalChildCount,
  ) {
    final nextIndex = lastIndex + 1;
    if (nextIndex < _placedCount) {
      final run = _placements.elementAt(runIndex);
      final next = nextIndex < run.end
          ? run
          : _placements.elementAt(runIndex + 1);
      if (next.minOffsetAt(nextIndex) <= targetEndScrollOffset) return true;
      return _placedCount < totalChildCount &&
          _nextPlacementOffset() <= targetEndScrollOffset;
    }
    return _nextPlacementOffset() <= targetEndScrollOffset;
  }

  void _propagateMinOffsetBackward(int fromRunIndex, double offset) {
    for (var i = fromRunIndex; i >= 0; i--) {
      final entry = _placements.elementAt(i);
      if (entry.isEstimated || entry.minOffsetFromHere <= offset) break;
      entry.minOffsetFromHere = offset;
    }
  }

  _MasonryPlacement _appendPlacement(double extent) {
    final col = _shortestColumn();
    final offset = extent > 0.0 && _laneHasVisible[col]
        ? _laneEndOffsets[col] + _mainAxisSpacing
        : _laneEndOffsets[col];
    if (extent > 0.0) {
      _laneEndOffsets[col] = offset + extent;
      _laneHasVisible[col] = true;
    }
    final placement = _MasonryPlacement(
      start: _placedCount++,
      column: col,
      offset: offset,
      extent: extent,
      precedingTrailing: _maxTrailing,
    );
    _placements.add(placement);
    if (_placements.length > 1) {
      _propagateMinOffsetBackward(_placements.length - 2, offset);
    }
    if (_placements.length % 64 == 0) {
      placement.lanes = (List.of(_laneEndOffsets), List.of(_laneHasVisible));
    }
    _maxTrailing = math.max(_maxTrailing, offset + extent);
    return placement;
  }

  void _extendEstimates(double extent, double offset, int childLimit) {
    while (_placedCount < childLimit &&
        _laneHasVisible.contains(false) &&
        _nextPlacementOffset() <= offset) {
      _appendPlacement(extent);
    }
    if (_placedCount == childLimit || _nextPlacementOffset() > offset) return;
    final run = _EstimatedMasonryRun(
      start: _placedCount,
      extent: extent,
      spacing: _mainAxisSpacing,
      laneEnds: _laneEndOffsets,
      precedingTrailing: _maxTrailing,
      offsetLimit: offset,
      childLimit: childLimit,
    );
    _placements.add(run);
    _placedCount = run.end;
    run.restoreLaneEnds(_laneEndOffsets);
    _maxTrailing = run.trailingAt(run.end - 1);
  }

  int _runIndexFor(int index) {
    var low = 0;
    var high = _placements.length - 1;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_placements.elementAt(middle).end <= index) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  ({int column, double offset}) _placementAt(int index) =>
      _placements.elementAt(_runIndexFor(index)).at(index);

  double _trailingAt(int index) =>
      _placements.elementAt(_runIndexFor(index)).trailingAt(index);

  void _restoreLaneEndsBefore(
    int index,
    List<double> ends,
    List<bool> visible,
  ) {
    ends.fillRange(0, ends.length, 0.0);
    visible.fillRange(0, visible.length, false);
    final capped = math.min(index, _placedCount);
    if (capped <= 0 || _placements.isEmpty) return;
    final lastRunIndex = _runIndexFor(capped - 1);
    for (var i = lastRunIndex; i >= 0; i--) {
      final placement = _placements.elementAt(i);
      if (placement is _EstimatedMasonryRun) {
        placement.restoreLaneEndsAt(capped - 1, ends, visible);
        break;
      }
      if (placement is _AnchoredPrefixRun) {
        placement.restoreLaneEnds(ends, visible);
        break;
      }
      if (placement.lanes case (final offsets, final has)) {
        for (var col = 0; col < ends.length; col++) {
          if (visible[col]) continue;
          ends[col] = offsets[col];
          visible[col] = has[col];
        }
        break;
      }
      if (placement.extent > 0 && !visible[placement.column]) {
        ends[placement.column] = placement.offset + placement.extent;
        visible[placement.column] = true;
        if (!visible.contains(false)) break;
      }
    }
  }

  void _discardPlacementsFrom(int index) {
    if (index == 0) {
      _clearCache(_crossAxisCount);
      return;
    }
    final lastRunIndex = _runIndexFor(index - 1);
    final last = _placements.elementAt(lastRunIndex);
    if (last is _EstimatedMasonryRun || last is _AnchoredPrefixRun) {
      last.end = index;
    }
    while (_placements.length > lastRunIndex + 1) {
      _placements.removeLast();
    }
    _placedCount = index;
    _maxTrailing = last.trailingAt(index - 1);
    _restoreLaneEndsBefore(index, _laneEndOffsets, _laneHasVisible);
    // Recompute suffix minima for any non-monotonic anchored tail.
    if (!last.isEstimated && last.minOffsetFromHere < last.offset) {
      var runningMin = double.infinity;
      for (var i = lastRunIndex; i >= 0; i--) {
        final entry = _placements.elementAt(i);
        if (entry.isEstimated) break;
        final nextMin = math.min(entry.offset, runningMin);
        if (nextMin == entry.minOffsetFromHere &&
            entry.offset == entry.minOffsetFromHere) {
          break;
        }
        entry.minOffsetFromHere = nextMin;
        runningMin = nextMin;
      }
    }
  }

  int _firstIndexReaching(double scrollOffset) {
    if (_placements.isEmpty || _maxTrailing < scrollOffset) return _placedCount;
    var low = 0;
    var high = _placements.length - 1;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      final placement = _placements.elementAt(middle);
      if (placement.trailingAt(placement.end - 1) < scrollOffset) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return _placements.elementAt(low).firstReaching(scrollOffset);
  }

  int _layoutChildPlacement(
    RenderBox child,
    int runIndex,
    double childCrossAxisExtent,
    SliverConstraints constraints,
  ) {
    final index = indexOf(child);
    final extent = paintExtentOf(child);
    final _MasonryPlacement placement;
    if (index < _placedCount) {
      while (_placements.elementAt(runIndex).end <= index) {
        runIndex++;
      }
      final cached = _placements.elementAt(runIndex);
      if (!cached.isEstimated && (cached.extent - extent).abs() <= 0.01) {
        placement = cached;
      } else {
        // Changing a height can move subsequent cards between columns.
        _discardPlacementsFrom(index);
        placement = _appendPlacement(extent);
        runIndex = _placements.length - 1;
      }
    } else {
      placement = _appendPlacement(extent);
      runIndex = _placements.length - 1;
    }
    final (column: col, :offset) = placement.at(index);
    final parentData = child.parentData! as SliverMasonryGridParentData;
    parentData
      ..column = col
      ..layoutOffset = offset
      ..crossAxisOffset = _crossAxisOffsetForColumn(
        col,
        childCrossAxisExtent,
        constraints,
      );
    return runIndex;
  }

  ({int runIndex, double? scrollCorrection}) _anchorLeadingUpward({
    required RenderBox firstExistingChild,
    required int cols,
    required BoxConstraints childConstraints,
    required double childCrossAxisExtent,
    required SliverConstraints constraints,
    required double scrollOffset,
  }) {
    final firstExistingIndex = indexOf(firstExistingChild);
    final colTop = List<double>.filled(cols, 0.0);
    final colBottom = List<double>.filled(cols, 0.0);
    final colHasCard = List<bool>.filled(cols, false);

    // Keep already-visible cards in their current columns and relative offsets.
    final liveRecords =
        ListQueue<
          ({
            RenderBox child,
            int index,
            int column,
            double offset,
            double extent,
          })
        >();
    for (
      RenderBox? child = firstExistingChild;
      child != null;
      child = childAfter(child)
    ) {
      child.layout(childConstraints, parentUsesSize: true);
      final pd = child.parentData! as SliverMasonryGridParentData;
      final col = pd.column.clamp(0, cols - 1);
      final ext = paintExtentOf(child);
      final double offset;
      if (!colHasCard[col]) {
        offset = pd.layoutOffset ?? 0.0;
        colTop[col] = offset;
        colBottom[col] = offset + ext;
        colHasCard[col] = true;
      } else {
        offset = ext > 0.0 ? colBottom[col] + _mainAxisSpacing : colBottom[col];
        if (ext > 0.0) colBottom[col] = offset + ext;
      }
      liveRecords.addLast((
        child: child,
        index: indexOf(child),
        column: col,
        offset: offset,
        extent: ext,
      ));
    }

    // Seed columns with no mounted existing child from the lane state before E.
    if (colHasCard.contains(false)) {
      final priorEnds = List<double>.filled(cols, 0.0);
      final priorVisible = List<bool>.filled(cols, false);
      _restoreLaneEndsBefore(firstExistingIndex, priorEnds, priorVisible);
      double fallbackTop = scrollOffset;
      for (var c = 0; c < cols; c++) {
        if (colHasCard[c]) {
          fallbackTop = colTop[c];
          break;
        }
      }
      for (var c = 0; c < cols; c++) {
        if (colHasCard[c]) continue;
        if (priorVisible[c]) {
          colTop[c] = priorEnds[c] + _mainAxisSpacing;
          colHasCard[c] = true;
        } else {
          colTop[c] = fallbackTop;
        }
      }
    }

    // Pack prepended leading children upward directly above the deepest column
    // top so no visible card changes column or jumps vertically.
    void placeUpward(RenderBox child) {
      final ext = paintExtentOf(child);
      var bestCol = cols - 1;
      var bestTop = colTop[bestCol];
      for (var c = cols - 2; c >= 0; c--) {
        if (colTop[c] > bestTop) {
          bestTop = colTop[c];
          bestCol = c;
        }
      }
      final double offset;
      if (ext <= 0.0) {
        offset = colTop[bestCol];
      } else {
        offset = colHasCard[bestCol]
            ? colTop[bestCol] - _mainAxisSpacing - ext
            : colTop[bestCol] - ext;
        colTop[bestCol] = offset;
        colHasCard[bestCol] = true;
      }
      liveRecords.addFirst((
        child: child,
        index: indexOf(child),
        column: bestCol,
        offset: offset,
        extent: ext,
      ));
    }

    for (
      RenderBox? child = childBefore(firstExistingChild);
      child != null;
      child = childBefore(child)
    ) {
      placeUpward(child);
    }

    while (indexOf(firstChild!) > 0 &&
        colTop.reduce(math.max) - _mainAxisSpacing > scrollOffset) {
      final RenderBox? leading = insertAndLayoutLeadingChild(
        childConstraints,
        parentUsesSize: true,
      );
      if (leading == null) break;
      placeUpward(leading);
    }

    final firstIndex = liveRecords.first.index;
    final lastIndex = liveRecords.last.index;

    final colShift = List<double>.filled(cols, 0.0);
    double? scrollCorrection;
    if (firstIndex == 0) {
      for (var c = 0; c < cols; c++) {
        if (colHasCard[c]) colShift[c] = -colTop[c];
      }
      if (colShift.any((s) => s.abs() > 0.01)) {
        double anchorShift = colShift[liveRecords.first.column];
        for (final rec in liveRecords) {
          if (rec.offset + rec.extent > constraints.scrollOffset) {
            anchorShift = colShift[rec.column];
            break;
          }
        }
        if (anchorShift.abs() > 0.01) {
          final clamped = constraints.scrollOffset + anchorShift < 0.0
              ? -constraints.scrollOffset
              : anchorShift;
          if (clamped.abs() > 0.01) scrollCorrection = clamped;
        }
        for (var c = 0; c < cols; c++) {
          if (colHasCard[c]) colTop[c] = 0.0;
        }
      }
    } else {
      final minTop = colTop.reduce(math.min);
      if (minTop < 0.0) {
        final typical = _typicalExtent ?? 200.0;
        final estimatedAbove =
            ((firstIndex + cols - 1) ~/ cols) * (typical + _mainAxisSpacing);
        final shift = math.max(-minTop, estimatedAbove - minTop);
        colShift.fillRange(0, cols, shift);
        scrollCorrection = shift;
        for (var c = 0; c < cols; c++) {
          colTop[c] += shift;
        }
      }
    }

    // A deque lets us replace just the anchored prefix. Keep the measured
    // suffix (including its lane checkpoints) if the seam is unchanged.
    final rebuilt = <_MasonryPlacement>[];
    final oldCount = _placedCount;
    final oldTrailing = _maxTrailing;
    final oldEnds = _laneEndOffsets;
    final oldVisible = _laneHasVisible;
    final seamEnds = List<double>.filled(cols, 0);
    final seamVisible = List<bool>.filled(cols, false);
    if (lastIndex + 1 < oldCount) {
      _restoreLaneEndsBefore(lastIndex + 1, seamEnds, seamVisible);
    }
    while (_placements.isNotEmpty && _placements.first.start <= lastIndex) {
      _placements.removeFirst();
    }

    _placedCount = 0;
    _maxTrailing = 0;
    _laneEndOffsets = List<double>.filled(cols, 0.0);
    _laneHasVisible = List<bool>.filled(cols, false);

    if (firstIndex > 0) {
      final maxTop = colTop.reduce(math.max);
      final span = math.max(0.0, maxTop - _mainAxisSpacing);
      final prefixLaneEnds = <double>[
        for (var c = 0; c < cols; c++)
          math.max(0.0, colTop[c] - (colHasCard[c] ? _mainAxisSpacing : 0.0)),
      ];
      final prefix = _AnchoredPrefixRun(
        end: firstIndex,
        span: span,
        crossAxisCount: cols,
        laneEnds: prefixLaneEnds,
      );
      rebuilt.add(prefix);
      _placedCount = firstIndex;
      _maxTrailing = span;
      prefix.restoreLaneEnds(_laneEndOffsets, _laneHasVisible);
    }

    void recordPlacement(int index, int column, double offset, double extent) {
      final placement = _MasonryPlacement(
        start: index,
        column: column,
        offset: offset,
        extent: extent,
        precedingTrailing: _maxTrailing,
      );
      if (extent > 0.0) {
        _laneEndOffsets[column] = math.max(
          _laneEndOffsets[column],
          offset + extent,
        );
        _laneHasVisible[column] = true;
      }
      rebuilt.add(placement);
      if (rebuilt.length % 64 == 0) {
        placement.lanes = (List.of(_laneEndOffsets), List.of(_laneHasVisible));
      }
      _placedCount = index + 1;
      _maxTrailing = math.max(_maxTrailing, offset + extent);
    }

    final firstAnchoredRun = rebuilt.length;
    for (final rec in liveRecords) {
      final shiftedOffset = rec.offset + colShift[rec.column];
      final pd = rec.child.parentData! as SliverMasonryGridParentData;
      pd
        ..column = rec.column
        ..layoutOffset = shiftedOffset
        ..crossAxisOffset = _crossAxisOffsetForColumn(
          rec.column,
          childCrossAxisExtent,
          constraints,
        );
      recordPlacement(rec.index, rec.column, shiftedOffset, rec.extent);
    }

    final lastLiveRunIndex = rebuilt.length - 1;

    final reuseTail =
        _placements.isNotEmpty &&
        _placements.first.start == lastIndex + 1 &&
        !_placements.first.isEstimated &&
        _placements.first.precedingTrailing == _maxTrailing &&
        listEquals(seamEnds, _laneEndOffsets) &&
        listEquals(seamVisible, _laneHasVisible);
    if (reuseTail) {
      _placedCount = oldCount;
      _maxTrailing = oldTrailing;
      _laneEndOffsets = oldEnds;
      _laneHasVisible = oldVisible;
    } else {
      while (_placements.isNotEmpty) {
        final tail = _placements.removeFirst();
        if (tail.isEstimated || tail.start != _placedCount) {
          _placements.clear();
          break;
        }
        final shiftedOffset = tail.extent > 0.0
            ? (_laneHasVisible[tail.column]
                  ? _laneEndOffsets[tail.column] + _mainAxisSpacing
                  : 0.0)
            : _laneEndOffsets[tail.column];
        recordPlacement(tail.start, tail.column, shiftedOffset, tail.extent);
      }
    }
    var runningMin = reuseTail
        ? _placements.first.minOffsetFromHere
        : double.infinity;
    for (var i = rebuilt.length - 1; i >= 0; i--) {
      final entry = rebuilt[i];
      if (i >= firstAnchoredRun) {
        runningMin = math.min(runningMin, entry.offset);
        entry.minOffsetFromHere = runningMin;
      }
      _placements.addFirst(entry);
    }

    return (runIndex: lastLiveRunIndex, scrollCorrection: scrollCorrection);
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
    if (childCrossAxisExtent != _lastLayoutWidth) {
      _lastLayoutWidth = childCrossAxisExtent;
      // Keep the cached prefix as an anchor across width changes. Estimates
      // beyond it must use the new width, and live cards are measured below.
      _visibleExtentEstimate = null;
    }

    final bool colsChanged = _laneEndOffsets.length != cols;
    if (_cacheInvalidated || colsChanged) {
      _clearCache(cols);
      if (childCount > 0 && _estimatedItemExtent == null) {
        collectGarbage(childCount, 0);
      }
    }

    final int totalChildCount = childManager.childCount;
    if (totalChildCount == 0) {
      if (childCount > 0) collectGarbage(childCount, 0);
      _clearCache(cols);
      geometry = SliverGeometry.zero;
      childManager.didFinishLayout();
      return;
    }
    if (_placedCount > totalChildCount) _discardPlacementsFrom(totalChildCount);

    // Nearby scrolls keep the exact sequential geometry. A distant jump only
    // extends the position index, so intervening cards incur no widget work.
    final estimate = _typicalExtent;
    if (_estimatedItemExtent != null &&
        estimate != null &&
        estimate.isFinite &&
        estimate > 0 &&
        scrollOffset - _nextPlacementOffset() >
            constraints.viewportMainAxisExtent) {
      _extendEstimates(estimate, scrollOffset, totalChildCount);
    }

    // Reuse children if they still cover the indexed destination, including
    // after recalculating positions for a new layout key.
    if (firstChild != null) {
      final firstIndex = indexOf(firstChild!);
      final lastIndex = indexOf(lastChild!);
      // Keyed children can move to nonconsecutive indices after a delegate
      // rebuild. Placements must be measured in index order without gaps.
      if (lastIndex >= totalChildCount ||
          lastIndex - firstIndex + 1 != childCount ||
          firstIndex > _placedCount) {
        collectGarbage(childCount, 0);
      } else if (firstIndex < _placedCount) {
        var beforeLiveRange = true;
        for (var c = firstChild; c != null; c = childAfter(c)) {
          final idx = indexOf(c);
          if (idx >= _placedCount ||
              _placementAt(idx).offset <= targetEndScrollOffset) {
            beforeLiveRange = false;
            break;
          }
        }
        final afterLiveRange =
            lastIndex < _placedCount &&
            _trailingAt(lastIndex) < scrollOffset &&
            _firstIndexReaching(scrollOffset) < _placedCount;
        if (beforeLiveRange || afterLiveRange) {
          collectGarbage(childCount, 0);
        }
      }
    }

    final bool hadExistingChildren = firstChild != null;
    if (firstChild == null) {
      var initialIndex = 0;
      if (_placedCount > 0 && scrollOffset > 0.0) {
        initialIndex = _firstIndexReaching(scrollOffset);
        if (initialIndex >= totalChildCount) {
          initialIndex = totalChildCount - 1;
        }
      }
      final initialOffset = initialIndex < _placedCount
          ? _placementAt(initialIndex).offset
          : _nextPlacementOffset();
      if (!addInitialChild(index: initialIndex, layoutOffset: initialOffset)) {
        if (initialIndex > 0 && _placedCount > 0) {
          final fallbackIndex = _placedCount - 1;
          if (!addInitialChild(
            index: fallbackIndex,
            layoutOffset: _placementAt(fallbackIndex).offset,
          )) {
            geometry = SliverGeometry.zero;
            childManager.didFinishLayout();
            return;
          }
        } else {
          geometry = SliverGeometry.zero;
          childManager.didFinishLayout();
          return;
        }
      }
    }

    // The adaptor already lays out children inserted above the live window.
    final firstExistingChild = firstChild;
    var needsAnchor = false;
    while (indexOf(firstChild!) > 0) {
      final prevIndex = indexOf(firstChild!) - 1;
      if (prevIndex >= _placedCount) break;
      final cached = _placements.elementAt(_runIndexFor(prevIndex));
      if (cached.trailingAt(prevIndex) < scrollOffset) break;
      final RenderBox? leading = insertAndLayoutLeadingChild(
        childConstraints,
        parentUsesSize: true,
      );
      if (leading == null) break;
      needsAnchor |=
          cached.isEstimated ||
          (cached.extent - paintExtentOf(leading)).abs() > 0.01;
    }

    // The mounted children are contiguous. If prepended leading children above
    // existing visible cards came from estimates or changed heights, anchor the
    // visible cards in place and pack leading children upward to avoid reflow.
    late int runIndex;
    if (hadExistingChildren && firstExistingChild != null && needsAnchor) {
      final anchored = _anchorLeadingUpward(
        firstExistingChild: firstExistingChild,
        cols: cols,
        childConstraints: childConstraints,
        childCrossAxisExtent: childCrossAxisExtent,
        constraints: constraints,
        scrollOffset: scrollOffset,
      );
      if (anchored.scrollCorrection != null) {
        geometry = SliverGeometry(
          scrollOffsetCorrection: anchored.scrollCorrection,
        );
        childManager.didFinishLayout();
        return;
      }
      runIndex = anchored.runIndex;
    } else {
      final firstIndex = indexOf(firstChild!);
      runIndex = firstIndex < _placedCount ? _runIndexFor(firstIndex) : 0;
      var needsLayout = false;
      RenderBox? child = firstChild;
      while (child != null) {
        needsLayout |= identical(child, firstExistingChild);
        if (needsLayout) child.layout(childConstraints, parentUsesSize: true);
        runIndex = _layoutChildPlacement(
          child,
          runIndex,
          childCrossAxisExtent,
          constraints,
        );
        child = childAfter(child);
      }
    }

    // Advance trailing children until every column reaches targetEndScrollOffset.
    bool reachedEnd = false;
    while (_needsMoreTrailing(
      indexOf(lastChild!),
      runIndex,
      targetEndScrollOffset,
      totalChildCount,
    )) {
      final RenderBox? next = insertAndLayoutChild(
        childConstraints,
        after: lastChild,
        parentUsesSize: true,
      );
      if (next == null) {
        reachedEnd = true;
        break;
      }
      runIndex = _layoutChildPlacement(
        next,
        runIndex,
        childCrossAxisExtent,
        constraints,
      );

      // Bound live children during large downward jumps (e.g. scrollbar drag).
      if (childCount > cols * 4 &&
          _trailingAt(indexOf(firstChild!)) < scrollOffset) {
        var leadingToDrop = 0;
        var scan = firstChild;
        while (scan != null && scan != lastChild) {
          final scanIndex = indexOf(scan);
          if (_trailingAt(scanIndex) < scrollOffset) {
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

    // Sample all live heights before collection. Only the final consecutive
    // offscreen suffix is garbage, since anchored offsets can be unordered.
    var extentTotal = 0.0;
    var extentCount = 0;
    var leadingGarbage = 0;
    var trailingGarbage = 0;
    var beforeViewport = true;
    for (
      var current = firstChild;
      current != null;
      current = childAfter(current)
    ) {
      final extent = paintExtentOf(current);
      if (extent > 0) {
        extentTotal += extent;
        extentCount++;
      }
      if (beforeViewport &&
          current != lastChild &&
          _trailingAt(indexOf(current)) < scrollOffset) {
        leadingGarbage++;
        continue;
      }
      beforeViewport = false;
      trailingGarbage = childScrollOffset(current)! > targetEndScrollOffset
          ? trailingGarbage + 1
          : 0;
    }
    if (extentCount > 0) _visibleExtentEstimate = extentTotal / extentCount;
    trailingGarbage = math.min(
      trailingGarbage,
      childCount - leadingGarbage - 1,
    );

    collectGarbage(leadingGarbage, trailingGarbage);

    final maxMeasuredScrollOffset = _maxTrailing;
    final bool atEnd = reachedEnd || _placedCount >= totalChildCount;
    final double endScrollOffset;
    if (atEnd) {
      endScrollOffset = maxMeasuredScrollOffset;
    } else if (_placedCount > 0) {
      endScrollOffset = math.max(
        maxMeasuredScrollOffset,
        maxMeasuredScrollOffset * (totalChildCount / _placedCount),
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

class _MasonryPlacement {
  _MasonryPlacement({
    required this.start,
    required this.column,
    required this.offset,
    required this.extent,
    required this.precedingTrailing,
  }) : end = start + 1,
       minOffsetFromHere = offset;

  final int start;
  int end;
  final int column;
  final double offset;
  final double extent;
  final double precedingTrailing;
  double minOffsetFromHere;
  (List<double>, List<bool>)? lanes;

  bool get isEstimated => false;

  ({int column, double offset}) at(int index) =>
      (column: column, offset: offset);

  double minOffsetAt(int index) => minOffsetFromHere;

  double trailingAt(int index) =>
      math.max(precedingTrailing, at(index).offset + extent);

  int firstReaching(double scrollOffset) => start;
}

/// A cold gap is a merge of the columns' equally spaced placement sequences.
/// Order by cycle and then phase to seek any item without visiting the gap.
class _EstimatedMasonryRun extends _MasonryPlacement {
  _EstimatedMasonryRun({
    required super.start,
    required super.extent,
    required this.spacing,
    required List<double> laneEnds,
    required super.precedingTrailing,
    required double offsetLimit,
    required int childLimit,
  }) : stride = extent + spacing,
       super(column: 0, offset: 0) {
    final origin = laneEnds.reduce(math.min);
    var count = 0;
    for (var col = 0; col < laneEnds.length; col++) {
      final firstEnd = laneEnds[col];
      final delta = firstEnd - origin;
      final cycle = (delta / stride).floor();
      _lanes.add((
        column: col,
        firstEnd: firstEnd,
        cycle: cycle,
        phase: delta - cycle * stride,
      ));
      final available = offsetLimit - (firstEnd + spacing);
      if (available >= 0) count += (available / stride).floor() + 1;
    }
    _lanes.sort((a, b) {
      final byPhase = a.phase.compareTo(b.phase);
      return byPhase == 0 ? a.column.compareTo(b.column) : byPhase;
    });
    end = math.min(childLimit, start + count);
  }

  final double spacing;
  final double stride;
  final _lanes = <({int column, double firstEnd, int cycle, double phase})>[];

  @override
  bool get isEstimated => true;

  @override
  double minOffsetAt(int index) => at(index).offset;

  (int cycle, int laneIndex) _locate(int index) {
    final rank = index - start;
    var low = 0;
    var high = rank + 1;
    while (low + 1 < high) {
      final cycle = (low + high) ~/ 2;
      final before = _placementsBefore(cycle);
      if (before <= rank) {
        low = cycle;
      } else {
        high = cycle;
      }
    }
    var inCycle = rank - _placementsBefore(low);
    for (var lane = 0; lane < _lanes.length; lane++) {
      if (_lanes[lane].cycle <= low && inCycle-- == 0) return (low, lane);
    }
    throw StateError('Estimated masonry index out of bounds: $index');
  }

  int _placementsBefore(int cycle) {
    var count = 0;
    for (final lane in _lanes) {
      count += math.max(0, cycle - lane.cycle);
    }
    return count;
  }

  @override
  ({int column, double offset}) at(int index) {
    final (cycle, laneIndex) = _locate(index);
    final lane = _lanes[laneIndex];
    return (
      column: lane.column,
      offset: lane.firstEnd + (cycle - lane.cycle) * stride + spacing,
    );
  }

  @override
  int firstReaching(double scrollOffset) {
    if (scrollOffset <= precedingTrailing) return start;
    var count = 0;
    for (final lane in _lanes) {
      final before = (scrollOffset - (lane.firstEnd + stride)) / stride;
      if (before > 0) count += before.ceil();
    }
    final index = math.min(start + count, end - 1);
    // The arithmetic and offsets may round differently at a row boundary.
    if (index > start && trailingAt(index - 1) >= scrollOffset) return index - 1;
    if (index < end - 1 && trailingAt(index) < scrollOffset) return index + 1;
    return index;
  }

  void restoreLaneEnds(List<double> offsets, [List<bool>? filled]) =>
      restoreLaneEndsAt(end - 1, offsets, filled);

  void restoreLaneEndsAt(
    int targetIndex,
    List<double> offsets, [
    List<bool>? filled,
  ]) {
    final (cycle, lastLaneIndex) = _locate(targetIndex);
    for (var index = 0; index < _lanes.length; index++) {
      final lane = _lanes[index];
      if (filled?[lane.column] == true) continue;
      final count = math.max(
        0,
        cycle - lane.cycle + (index <= lastLaneIndex ? 1 : 0),
      );
      offsets[lane.column] = lane.firstEnd + count * stride;
      filled?[lane.column] = true;
    }
  }
}

/// Represents an unmeasured leading range `[0, end)` above an upward-anchored
/// viewport while scrolling from bottom to top.
class _AnchoredPrefixRun extends _MasonryPlacement {
  _AnchoredPrefixRun({
    required int end,
    required this.span,
    required this.crossAxisCount,
    required this.laneEnds,
  }) : super(
         start: 0,
         column: 0,
         offset: 0,
         extent: -1,
         precedingTrailing: 0,
       ) {
    this.end = end;
  }

  final double span;
  final int crossAxisCount;
  final List<double> laneEnds;

  @override
  bool get isEstimated => true;

  @override
  double minOffsetAt(int index) => at(index).offset;

  @override
  ({int column, double offset}) at(int index) {
    final offset = end <= 0 ? 0.0 : span * (index / end);
    return (column: index % crossAxisCount, offset: offset);
  }

  @override
  double trailingAt(int index) => end <= 0 ? 0.0 : span * ((index + 1) / end);

  @override
  int firstReaching(double scrollOffset) {
    if (end <= 0 || span <= 0 || scrollOffset <= 0) return 0;
    return ((scrollOffset / span) * end).floor().clamp(0, end - 1);
  }

  void restoreLaneEnds(List<double> offsets, [List<bool>? filled]) {
    for (var col = 0; col < laneEnds.length && col < offsets.length; col++) {
      if (filled?[col] == true) continue;
      offsets[col] = laneEnds[col];
      filled?[col] = laneEnds[col] > 0.0;
    }
  }
}
