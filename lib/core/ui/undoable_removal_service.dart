import 'dart:async';
import 'dart:collection';

typedef UndoableRemovalPrepare = FutureOr<bool> Function();
typedef UndoableRemovalCallback = FutureOr<void> Function();

final class UndoableRemovalKey {
  const UndoableRemovalKey(this.namespace, this.id);

  final String namespace;
  final String id;

  @override
  bool operator ==(Object other) =>
      other is UndoableRemovalKey &&
      other.namespace == namespace &&
      other.id == id;

  @override
  int get hashCode => Object.hash(namespace, id);
}

final class UndoableRemovalAction {
  const UndoableRemovalAction({
    required this.key,
    required this.commit,
    required this.undo,
    this.prepare,
  });

  final UndoableRemovalKey key;
  final UndoableRemovalPrepare? prepare;
  final UndoableRemovalCallback commit;
  final UndoableRemovalCallback undo;
}

final class UndoableRemovalState {
  const UndoableRemovalState({
    this.hiddenKeys = const <UndoableRemovalKey>{},
    this.restoredKeys = const <UndoableRemovalKey>{},
    this.pendingCount = 0,
    this.committingCount = 0,
    this.batchRevision = 0,
  });

  final Set<UndoableRemovalKey> hiddenKeys;
  final Set<UndoableRemovalKey> restoredKeys;
  final int pendingCount;
  final int committingCount;
  final int batchRevision;

  bool isHidden(UndoableRemovalKey key) => hiddenKeys.contains(key);
  bool get hasPending => pendingCount > 0;

  /// Returns [items] excluding any entry whose key is currently hidden by a
  /// staged or committing undoable removal.
  List<T> filterVisible<T>(
    Iterable<T> items,
    UndoableRemovalKey Function(T item) keyOf,
  ) {
    if (hiddenKeys.isEmpty) {
      return items is List<T> ? items : items.toList(growable: false);
    }
    return items
        .where((item) => !hiddenKeys.contains(keyOf(item)))
        .toList(growable: false);
  }
}

typedef _PendingRemoval = ({
  List<UndoableRemovalKey> keys,
  UndoableRemovalCallback commit,
  UndoableRemovalCallback? undo,
});

final class UndoableRemovalService {
  UndoableRemovalService();

  static final UndoableRemovalService instance = UndoableRemovalService();

  final _pending = <_PendingRemoval>[];
  final _pendingKeys = <UndoableRemovalKey>{};
  final Set<UndoableRemovalKey> _preparing = {};
  final Set<UndoableRemovalKey> _committing = {};
  final StreamController<UndoableRemovalState> _changes =
      StreamController<UndoableRemovalState>.broadcast(sync: true);
  UndoableRemovalState _state = const UndoableRemovalState();
  Future<void> _operationTail = Future<void>.value();
  int _generation = 0;
  bool _disposed = false;

  UndoableRemovalState get state => _state;
  Stream<UndoableRemovalState> get changes => _changes.stream;

  Stream<bool> hiddenChangesFor(UndoableRemovalKey key) {
    return changes
        .where(
          (state) => state.isHidden(key) || state.restoredKeys.contains(key),
        )
        .map((state) => state.isHidden(key))
        .distinct();
  }

  Future<bool> stage(UndoableRemovalAction action) async =>
      await stageAll([action]) != 0;

  /// Publish one snapshot for a transaction. Duplicate and already hidden
  /// items must never reach its commit callback.
  List<T> stageTransaction<T>(
    Iterable<T> items, {
    required UndoableRemovalKey Function(T) keyOf,
    required Future<void> Function(List<T>) commit,
  }) {
    if (_disposed) return <T>[];
    final accepted = <UndoableRemovalKey, T>{};
    for (final item in items) {
      final key = keyOf(item);
      if (!_state.isHidden(key)) accepted.putIfAbsent(key, () => item);
    }
    if (accepted.isEmpty) return <T>[];
    final batch = List<T>.unmodifiable(accepted.values);
    final keys = accepted.keys.toList(growable: false);
    _pendingKeys.addAll(keys);
    _pending.add((keys: keys, commit: () => commit(batch), undo: null));
    _emit(batchChanged: true);
    return batch;
  }

  /// Session preparation can pause playback. Reserve all keys before awaiting
  /// it, and roll back prepared sessions if undo interrupts the batch.
  Future<int> stageAll(Iterable<UndoableRemovalAction> actions) async {
    if (_disposed) return 0;
    final generation = _generation;
    final candidates = <UndoableRemovalKey, UndoableRemovalAction>{};
    for (final action in actions) {
      if (!_state.isHidden(action.key)) {
        candidates.putIfAbsent(action.key, () => action);
      }
    }
    if (candidates.isEmpty) return 0;
    _preparing.addAll(candidates.keys);
    _emit();
    final prepared = <UndoableRemovalAction>[];
    final rejected = <UndoableRemovalKey>[];
    for (final action in candidates.values) {
      if (_disposed || generation != _generation) break;
      try {
        if (action.prepare != null && !await action.prepare!()) {
          rejected.add(action.key);
          continue;
        }
        prepared.add(action);
      } catch (_) {
        rejected.add(action.key);
      }
    }
    if (_disposed || generation != _generation) {
      for (final action in prepared.reversed) {
        try {
          await action.undo();
        } catch (_) {
          // Best-effort rollback after undo or disposal.
        }
      }
      _preparing.removeAll(candidates.keys);
      _emit(restoredKeys: candidates.keys);
      return 0;
    }
    _preparing.removeAll(candidates.keys);
    for (final action in prepared) {
      _pendingKeys.add(action.key);
      _pending.add((
        keys: [action.key],
        commit: action.commit,
        undo: action.undo,
      ));
    }
    _emit(batchChanged: prepared.isNotEmpty, restoredKeys: rejected);
    return prepared.length;
  }

  Future<int> undoPending() {
    _generation++;
    final actions = _pending.reversed.toList(growable: false);
    if (actions.isNotEmpty) {
      _pending.clear();
      final restored = _pendingKeys.toList(growable: false);
      _pendingKeys.clear();
      _emit(batchChanged: true, restoredKeys: restored);
    }
    return _serialize(() async {
      var failures = 0;
      for (final action in actions) {
        try {
          if (action.undo != null) await action.undo!();
        } catch (_) {
          failures += action.keys.length;
        }
      }
      return failures;
    });
  }

  Future<int> commitPending() {
    if (_disposed || _pending.isEmpty) return Future<int>.value(0);
    // Snapshot the expiring batch immediately so items staged while an earlier
    // commit is still running keep their own undo window.
    final actions = _pending.toList(growable: false);
    final batchKeys = _pendingKeys.toList(growable: false);
    _pending.clear();
    _pendingKeys.clear();
    _committing.addAll(batchKeys);
    _emit(batchChanged: true);
    return _serialize(() async {
      final failed = <UndoableRemovalKey>[];
      for (final action in actions) {
        try {
          await action.commit();
        } catch (_) {
          failed.addAll(action.keys);
          try {
            if (action.undo != null) await action.undo!();
          } catch (_) {
            // The original failure remains authoritative.
          }
        }
      }
      // Commits run serially. Keep the batch hidden until its last operation
      // settles, and release only this batch's keys so newer batches stay hidden.
      _committing.removeAll(batchKeys);
      _emit(restoredKeys: failed);
      return failed.length;
    });
  }

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = Completer<T>();
    _operationTail = _operationTail.then((_) async {
      try {
        result.complete(await operation());
      } catch (error, stackTrace) {
        result.completeError(error, stackTrace);
      }
    });
    return result.future;
  }

  void _emit({
    bool batchChanged = false,
    Iterable<UndoableRemovalKey> restoredKeys = const [],
  }) {
    if (_disposed) return;
    _state = UndoableRemovalState(
      hiddenKeys: UnmodifiableSetView(<UndoableRemovalKey>{
        ..._preparing,
        ..._pendingKeys,
        ..._committing,
      }),
      restoredKeys: Set<UndoableRemovalKey>.unmodifiable(restoredKeys),
      pendingCount: _pendingKeys.length,
      committingCount: _committing.length,
      batchRevision: _state.batchRevision + (batchChanged ? 1 : 0),
    );
    _changes.add(_state);
  }

  void resetForTest() {
    _pending.clear();
    _pendingKeys.clear();
    _preparing.clear();
    _committing.clear();
    _generation = 0;
    _state = const UndoableRemovalState();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pending.clear();
    _pendingKeys.clear();
    _preparing.clear();
    _committing.clear();
    await _changes.close();
  }
}
