import 'package:flutter/material.dart';

import 'app_transitions.dart';

/// Updates the changed branch and the indices shifted by its new length.
/// Closing animations only need the parent and the rows that can be revealed.
List<Entry>? replaceFileTreeDescendants<Entry, RowKey extends Object>(
  List<Entry> rows,
  Map<RowKey, int> indices, {
  required int parent,
  required RowKey Function(Entry) keyOf,
  required int Function(Entry) depthOf,
  required List<Entry> children,
  required int outgoingRowLimit,
}) {
  final depth = depthOf(rows[parent]);
  final start = parent + 1;
  var end = start;
  while (end < rows.length && depthOf(rows[end]) > depth) {
    indices.remove(keyOf(rows[end++]));
  }
  final outgoing = end == start || outgoingRowLimit == 0
      ? null
      : rows.sublist(parent, (start + outgoingRowLimit).clamp(start, end));
  rows.replaceRange(start, end, children);
  final reindexEnd = children.length == end - start
      ? start + children.length
      : rows.length;
  for (var i = start; i < reindexEnd; i++) {
    indices[keyOf(rows[i])] = i;
  }
  return outgoing;
}

/// Keeps each changing branch visible until its own transition settles.
final class FileTreeExpansionMotion<Branch extends Object, Entry> {
  FileTreeExpansionMotion(this._vsync, this._onSettled);

  final TickerProvider _vsync;
  final VoidCallback _onSettled;
  final _branches = <Branch, _BranchMotion<Entry>>{};
  final _projected = <Object?, Map<int, List<_BranchMotion<Entry>>>>{};

  bool get hasActiveMotion => _branches.isNotEmpty;
  bool isClosing(Branch branch) => _branches[branch]?.outgoing != null;

  void start(
    Branch branch, {
    Object? scope,
    List<Entry>? outgoing,
    VoidCallback? onFinish,
  }) {
    final opening = outgoing == null;
    final motion = _branches.putIfAbsent(branch, () {
      final controller = AnimationController(
        vsync: _vsync,
        value: opening ? 0 : 1,
      );
      controller.addStatusListener((status) {
        final closing = isClosing(branch);
        if (closing ? status.isDismissed : status.isCompleted) {
          finishBranch(branch);
          _onSettled();
        }
      });
      return _BranchMotion(scope, controller);
    });
    motion
      ..outgoing = outgoing
      ..onFinish = onFinish;
    final target = opening ? 1.0 : 0.0;
    final distance = (motion.controller.value - target).abs();
    if (distance == 0) {
      finishBranch(branch);
      return;
    }
    if (opening) {
      motion.controller.animateTo(
        target,
        duration: kAppFadeDuration * distance,
        curve: kAppSpringCurve,
      );
    } else {
      motion.controller.animateBack(
        target,
        duration: kAppMotionFast * distance,
        curve: Curves.easeInCubic.flipped,
      );
    }
  }

  static int outgoingRowLimit(BuildContext context, double minRowHeight) =>
      MediaQuery.disableAnimationsOf(context)
      ? 0
      : (MediaQuery.sizeOf(context).height / minRowHeight).ceil() + 2;

  /// A parent index of -1 animates the entire projection. Null means the
  /// branch is absent from the supplied rows.
  List<Entry> project(
    BuildContext context,
    List<Entry> rows, {
    Object? scope,
    required int? Function(List<Entry>, Branch) parentIndex,
    required int Function(Entry) depth,
    required double minRowHeight,
  }) {
    final active = _branches.entries.where(
      (entry) => entry.value.scope == scope,
    );
    if (active.isEmpty) {
      _projected.remove(scope);
      return rows;
    }
    final screenRows =
        (MediaQuery.sizeOf(context).height / minRowHeight).ceil() + 2;

    int childEnd(List<Entry> list, int parent, [int? maxChildren]) {
      final first = parent + 1;
      final limit = maxChildren == null
          ? list.length
          : (first + maxChildren).clamp(0, list.length);
      if (parent == -1) return limit;
      final parentDepth = depth(list[parent]);
      var end = first;
      while (end < limit && depth(list[end]) > parentDepth) {
        end++;
      }
      return end;
    }

    var projected = rows;
    // Copy only retained rows on the first edit. A newly opened branch can
    // contain thousands of descendants beyond the animated viewport.
    void splice(int start, int end, Iterable<Entry> insert) {
      if (identical(projected, rows)) {
        projected = [
          ...rows.getRange(0, start),
          ...insert,
          ...rows.getRange(end, rows.length),
        ];
      } else {
        projected.replaceRange(start, end, insert);
      }
    }

    final closing =
        <({Branch branch, List<Entry> rows, int parent, int depth})>[];
    for (final entry in active) {
      final outgoing = entry.value.outgoing;
      if (outgoing == null) continue;
      final parent = parentIndex(outgoing, entry.key);
      if (parent != null) {
        closing.add((
          branch: entry.key,
          rows: outgoing,
          parent: parent,
          depth: parent < 0 ? -1 : depth(outgoing[parent]),
        ));
      }
    }
    closing.sort((first, second) => first.depth.compareTo(second.depth));
    for (final branch in closing) {
      final parent = parentIndex(projected, branch.branch);
      if (parent == null) continue;
      final first = branch.parent + 1;
      final end = childEnd(branch.rows, branch.parent, screenRows);
      if (parent == -1) {
        // A queue root owns its own projection until its close callback.
        projected = branch.rows.sublist(first, end);
      } else if (end > first) {
        splice(parent + 1, parent + 1, branch.rows.getRange(first, end));
      }
    }

    for (final entry in active) {
      final parent = parentIndex(projected, entry.key);
      if (parent == null) continue;
      final firstHidden = parent + 1 + screenRows;
      if (firstHidden >= projected.length) continue;
      final end = childEnd(projected, parent);
      // Near-zero heights must not make the sliver mount a large subtree.
      if (end > firstHidden) splice(firstHidden, end, const []);
    }

    final rowMotions = <int, List<_BranchMotion<Entry>>>{};
    for (final entry in active) {
      final parent = parentIndex(projected, entry.key);
      if (parent == null) continue;
      final end = childEnd(projected, parent, screenRows);
      for (var index = parent + 1; index < end; index++) {
        (rowMotions[index] ??= []).add(entry.value);
      }
    }
    _projected[scope] = rowMotions;
    return projected;
  }

  Widget wrap(int index, Widget child, {Key? key, Object? scope}) {
    final motions = _projected[scope]?[index];
    final Animation<double> factor = switch (motions?.length) {
      null => kAlwaysCompleteAnimation,
      1 => motions!.single.controller,
      _ => _NestedBranchProgress([
        for (final motion in motions!) motion.controller,
      ]),
    };
    final collapsing =
        motions?.any((motion) => motion.outgoing != null) ?? false;
    return SizeTransition(
      key: key ?? child.key,
      axisAlignment: -1,
      sizeFactor: factor,
      child: FadeTransition(
        opacity: factor,
        child: IgnorePointer(
          ignoring: collapsing,
          child: ExcludeSemantics(excluding: collapsing, child: child),
        ),
      ),
    );
  }

  void pause() {
    for (final motion in _branches.values) {
      motion.controller.stop();
    }
  }

  void finishBranch(Branch branch, {bool complete = true}) {
    final motion = _branches.remove(branch);
    if (motion == null) return;
    if (!_branches.values.any((other) => other.scope == motion.scope)) {
      _projected.remove(motion.scope);
    }
    motion.controller.dispose();
    if (complete) motion.onFinish?.call();
  }

  void finish({bool complete = true}) {
    for (final branch in _branches.keys.toList()) {
      finishBranch(branch, complete: complete);
    }
  }

  void dispose() => finish(complete: false);
}

final class _BranchMotion<Entry> {
  _BranchMotion(this.scope, this.controller);

  final Object? scope;
  final AnimationController controller;
  List<Entry>? outgoing;
  VoidCallback? onFinish;
}

final class _NestedBranchProgress extends Animation<double> {
  _NestedBranchProgress(this._parts) : _changes = Listenable.merge(_parts);

  final List<Animation<double>> _parts;
  final Listenable _changes;

  @override
  double get value => _parts.fold(1, (product, part) => product * part.value);

  @override
  AnimationStatus get status => _parts.first.status;

  @override
  void addListener(VoidCallback listener) => _changes.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _changes.removeListener(listener);

  @override
  void addStatusListener(AnimationStatusListener listener) =>
      _parts.first.addStatusListener(listener);

  @override
  void removeStatusListener(AnimationStatusListener listener) =>
      _parts.first.removeStatusListener(listener);
}
