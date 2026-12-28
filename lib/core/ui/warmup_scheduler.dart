import 'dart:async';

class WarmupScheduler {
  WarmupScheduler({this.maxConcurrent = 1, this.maxQueueSize = 12});

  final int maxConcurrent;
  final int maxQueueSize;

  final List<_QueuedWarmupTask> _pending = <_QueuedWarmupTask>[];
  final Set<String> _queuedKeys = <String>{};
  final Set<String> _activeKeys = <String>{};
  Timer? _cooldownTimer;
  Completer<void>? _idleCompleter;
  Completer<void>? _capacityCompleter;

  int _currentGeneration = 0;
  bool _isCoolingDown = false;
  bool _isPaused = false;
  bool _isShutDown = false;

  int get currentGeneration => _currentGeneration;
  int get pendingCount => _pending.length;
  int get activeCount => _activeKeys.length;
  bool get isPaused => _isPaused;
  bool get isIdle => _pending.isEmpty && _activeKeys.isEmpty && !_isCoolingDown;

  Future<void> get idle {
    if (isIdle) return Future<void>.value();
    return (_idleCompleter ??= Completer<void>()).future;
  }

  Future<void> get capacityAvailable {
    if (_isShutDown || _pending.length < maxQueueSize) {
      return Future<void>.value();
    }
    return (_capacityCompleter ??= Completer<void>()).future;
  }

  void setPaused(bool value) {
    if (_isShutDown) return;
    if (_isPaused == value) return;
    _isPaused = value;
    if (!value) _pump();
  }

  /// Reconsider work whose priority or admission changed while it was queued.
  void reconsiderPending() => _pump();

  void beginGeneration(int generation, {Duration cooldown = Duration.zero}) {
    if (_isShutDown) return;
    _currentGeneration = generation;
    _dropStalePending();
    _cooldownTimer?.cancel();
    _isCoolingDown = cooldown > Duration.zero;
    if (_isCoolingDown) {
      _markBusy();
      _cooldownTimer = Timer(cooldown, () {
        _cooldownTimer = null;
        _isCoolingDown = false;
        _pump();
        _completeIdleIfNeeded();
      });
    }
    _pump();
    _completeIdleIfNeeded();
  }

  bool schedule({
    required String key,
    required int priority,
    int Function()? priorityResolver,
    bool Function(int priority)? canStart,
    required int generation,
    void Function()? onDiscard,
    required Future<void> Function() task,
  }) {
    if (_isShutDown) return false;
    if (generation != _currentGeneration) return false;
    if (_queuedKeys.contains(key) || _activeKeys.contains(key)) return false;

    final queuedTask = _QueuedWarmupTask(
      key: key,
      priority: priority,
      priorityResolver: priorityResolver,
      canStart: canStart,
      generation: generation,
      onDiscard: onDiscard,
      task: task,
    );

    if (_pending.length >= maxQueueSize) {
      if (_pending.isEmpty) return false;
      var worstIndex = 0;
      var worstPriority = _pending.first.effectivePriority;
      for (var index = 1; index < _pending.length; index++) {
        final priority = _pending[index].effectivePriority;
        if (priority > worstPriority) {
          worstIndex = index;
          worstPriority = priority;
        }
      }
      if (worstPriority <= queuedTask.effectivePriority) return false;
      final worstTask = _pending.removeAt(worstIndex);
      _queuedKeys.remove(worstTask.key);
      worstTask.onDiscard?.call();
    }

    _pending.add(queuedTask);
    _markBusy();
    _queuedKeys.add(key);
    _pump();
    return true;
  }

  void clear() {
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _isCoolingDown = false;
    final discarded = List<_QueuedWarmupTask>.of(_pending);
    _pending.clear();
    _queuedKeys.clear();
    for (final task in discarded) {
      task.onDiscard?.call();
    }
    _completeCapacityIfAvailable();
    _completeIdleIfNeeded();
  }

  Future<void> shutdown() {
    _isShutDown = true;
    clear();
    return idle;
  }

  void _dropStalePending() {
    final discarded = <_QueuedWarmupTask>[];
    _pending.removeWhere((task) {
      if (task.generation == _currentGeneration) {
        return false;
      }
      _queuedKeys.remove(task.key);
      discarded.add(task);
      return true;
    });
    for (final task in discarded) {
      task.onDiscard?.call();
    }
    _completeCapacityIfAvailable();
  }

  void _pump() {
    if (_isShutDown || _isCoolingDown || _isPaused) return;
    while (_activeKeys.length < maxConcurrent && _pending.isNotEmpty) {
      var nextIndex = -1;
      var nextPriority = 0;
      for (var index = 0; index < _pending.length; index++) {
        final candidate = _pending[index];
        final priority = candidate.effectivePriority;
        if (candidate.canStart?.call(priority) == false) continue;
        if (nextIndex == -1 || priority < nextPriority) {
          nextIndex = index;
          nextPriority = priority;
        }
      }
      if (nextIndex == -1) break;
      final nextTask = _pending.removeAt(nextIndex);
      _queuedKeys.remove(nextTask.key);
      _completeCapacityIfAvailable();
      if (nextTask.generation != _currentGeneration) {
        nextTask.onDiscard?.call();
        continue;
      }
      _activeKeys.add(nextTask.key);
      unawaited(_runTask(nextTask));
    }
  }

  Future<void> _runTask(_QueuedWarmupTask task) async {
    try {
      if (task.generation == _currentGeneration) {
        await task.task();
      }
    } finally {
      _activeKeys.remove(task.key);
      _pump();
      _completeIdleIfNeeded();
    }
  }

  void _markBusy() {
    if (_idleCompleter?.isCompleted ?? false) {
      _idleCompleter = null;
    }
  }

  void _completeCapacityIfAvailable() {
    if (!_isShutDown && _pending.length >= maxQueueSize) return;
    final completer = _capacityCompleter;
    _capacityCompleter = null;
    completer?.complete();
  }

  void _completeIdleIfNeeded() {
    if (!isIdle) return;
    final completer = _idleCompleter;
    _idleCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }
}

class _QueuedWarmupTask {
  const _QueuedWarmupTask({
    required this.key,
    required this.priority,
    this.priorityResolver,
    this.canStart,
    required this.generation,
    this.onDiscard,
    required this.task,
  });

  final String key;
  final int priority;
  final int Function()? priorityResolver;
  final bool Function(int priority)? canStart;
  final int generation;
  final void Function()? onDiscard;
  final Future<void> Function() task;

  int get effectivePriority => priorityResolver?.call() ?? priority;
}
