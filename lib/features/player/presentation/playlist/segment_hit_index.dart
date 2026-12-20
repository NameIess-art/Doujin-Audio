import '../../../../core/media/time_segment_label.dart';

/// Point queries for the progress tooltip. Labels may overlap and must be
/// returned in their original display order, including both endpoints.
class SegmentHitIndex {
  SegmentHitIndex(this._labels);

  final List<TimeSegmentLabel> _labels;
  // Persistent labels arrive in start order. If ends are monotonic too,
  // every hit set is a contiguous slice, even for overlapping intervals.
  late final bool _ordered = _hasOrderedBounds();
  late final List<int> _order = List.generate(_labels.length, (i) => i)
    ..sort((a, b) => _labels[a].start.compareTo(_labels[b].start));
  late final List<Duration> _latestEnd = _prefixEnds();
  late final List<Duration> _ends = [for (final label in _labels) label.end]
    ..sort();

  bool _hasOrderedBounds() {
    for (var i = 1; i < _labels.length; i++) {
      final previous = _labels[i - 1];
      final current = _labels[i];
      if (current.start < previous.start || current.end < previous.end) {
        return false;
      }
    }
    return true;
  }

  Duration _startAt(int i) => _labels[_ordered ? i : _order[i]].start;
  Duration _endAt(int i) => _ordered ? _labels[i].end : _ends[i];

  Duration? _lower;
  Duration? _upper;
  List<TimeSegmentLabel>? _hits;

  List<Duration> _prefixEnds() {
    var latest = _labels[_order.first].end;
    final ends = <Duration>[];
    for (final index in _order) {
      final end = _labels[index].end;
      if (end > latest) latest = end;
      ends.add(latest);
    }
    return ends;
  }

  List<TimeSegmentLabel> at(Duration position) {
    if (_labels.isEmpty) return const [];
    // A short list is cheaper to scan than to build and sort an index for.
    if (_labels.length <= 16) {
      return [
        for (final label in _labels)
          if (label.contains(position)) label,
      ];
    }
    final cached = _hits;
    if (cached != null &&
        (_lower == null || position >= _lower!) &&
        (_upper == null || position <= _upper!)) {
      return cached;
    }

    var low = 0;
    var high = _labels.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_startAt(mid) <= position) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    final started = low;
    low = 0;
    high = _labels.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_endAt(mid) < position) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    // Cache only the interval containing no start or end event. A one
    // microsecond step preserves Duration precision for adjacent endpoints.
    const step = Duration(microseconds: 1);
    final start = started == 0 ? null : _startAt(started - 1);
    final expired = low == 0 ? null : _endAt(low - 1) + step;
    _lower = expired == null || (start != null && start > expired)
        ? start
        : expired;
    final next = started == _labels.length ? null : _startAt(started) - step;
    final end = low == _labels.length ? null : _endAt(low);
    _upper = next == null || (end != null && end < next) ? end : next;

    if (_ordered) {
      if (low >= started) return _hits = const [];
      return _hits = List.unmodifiable(_labels.getRange(low, started));
    }
    final indexes = <int>[];
    for (var i = started - 1; i >= 0 && _latestEnd[i] >= position; i--) {
      final index = _order[i];
      if (_labels[index].end >= position) indexes.add(index);
    }
    if (indexes.isEmpty) return _hits = const [];
    indexes.sort();
    return _hits = List.unmodifiable(indexes.map((i) => _labels[i]));
  }
}
