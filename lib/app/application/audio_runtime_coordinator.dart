import 'dart:async';

import '../../core/logging/app_log_service.dart';
import '../../features/player/application/native_playback_bridge.dart';
import 'app_runtime_lifecycle.dart';

typedef AudioRuntimeAction = FutureOr<void> Function();

/// Owns application-wide audio runtime startup, lifecycle, and shutdown.
final class AudioRuntimeCoordinator implements AppRuntimeLifecycle {
  AudioRuntimeCoordinator({
    required Stream<NativePlaybackSnapshot> snapshots,
    required Stream<NativePlaybackProgressUpdate> progressUpdates,
    required void Function() startListening,
    required Future<void> Function() stopListening,
    required void Function(NativePlaybackSnapshot snapshot) onSnapshot,
    required void Function(NativePlaybackProgressUpdate progress) onProgress,
    required AudioRuntimeAction onStart,
    required AudioRuntimeAction onEnterBackground,
    required AudioRuntimeAction onResumeForeground,
    required AudioRuntimeAction onDispose,
    AudioRuntimeAction? onMemoryPressure,
  }) : _snapshots = snapshots,
       _progressUpdates = progressUpdates,
       _startListening = startListening,
       _stopListening = stopListening,
       _onSnapshot = onSnapshot,
       _onProgress = onProgress,
       _onStart = onStart,
       _onEnterBackground = onEnterBackground,
       _onResumeForeground = onResumeForeground,
       _onDispose = onDispose,
       _onMemoryPressure = onMemoryPressure;

  final Stream<NativePlaybackSnapshot> _snapshots;
  final Stream<NativePlaybackProgressUpdate> _progressUpdates;
  final void Function() _startListening;
  final Future<void> Function() _stopListening;
  final void Function(NativePlaybackSnapshot snapshot) _onSnapshot;
  final void Function(NativePlaybackProgressUpdate progress) _onProgress;
  final AudioRuntimeAction _onStart;
  final AudioRuntimeAction _onEnterBackground;
  final AudioRuntimeAction _onResumeForeground;
  final AudioRuntimeAction _onDispose;
  final AudioRuntimeAction? _onMemoryPressure;

  StreamSubscription<NativePlaybackSnapshot>? _snapshotSubscription;
  StreamSubscription<NativePlaybackProgressUpdate>? _progressSubscription;
  Future<void>? _startFuture;
  Future<void>? _lifecycleFuture;
  bool? _lifecycleBackground;
  bool _lifecycleKeepListening = true;
  bool? _pendingLifecycleBackground;
  bool _pendingLifecycleKeepListening = true;
  bool _listenersStarted = false;
  bool _started = false;
  bool _disposed = false;
  Future<void>? _disposeFuture;
  final _fastShutdownSignal = Completer<void>();

  @override
  Future<void> start() {
    if (_started || _disposed) return Future<void>.value();
    final active = _startFuture;
    if (active != null) return active;
    late final Future<void> attempt;
    attempt = _start().whenComplete(() {
      if (identical(_startFuture, attempt)) _startFuture = null;
    });
    return _startFuture = attempt;
  }

  Future<void> _start() async {
    if (!_listenersStarted) {
      _listenersStarted = true;
      _startListening();
      _snapshotSubscription = _snapshots.listen(_onSnapshot);
      _progressSubscription = _progressUpdates.listen(_onProgress);
    }
    await _onStart();
    if (_disposed) return;
    _started = true;
    final pendingBackground = _pendingLifecycleBackground;
    final pendingKeepListening = _pendingLifecycleKeepListening;
    _pendingLifecycleBackground = null;
    _pendingLifecycleKeepListening = true;
    if (pendingBackground != null) {
      try {
        await _queueLifecycle(
          background: pendingBackground,
          keepListening: pendingKeepListening,
        );
      } catch (error, stackTrace) {
        AppLogService.warning(
          'audio_runtime_deferred_lifecycle_failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  @override
  Future<void> initializeSecondaryData() => start();

  @override
  Future<void> enterBackground({bool keepListening = true}) =>
      _queueLifecycle(background: true, keepListening: keepListening);

  @override
  Future<void> resumeForeground() =>
      _queueLifecycle(background: false, keepListening: true);

  Future<void> _queueLifecycle({
    required bool background,
    required bool keepListening,
  }) {
    if (_disposed) return Future<void>.value();
    if (!_started) {
      _pendingLifecycleBackground = background;
      _pendingLifecycleKeepListening = keepListening;
      return Future<void>.value();
    }
    final active = _lifecycleFuture;
    if (active != null &&
        _lifecycleBackground == background &&
        (!background || _lifecycleKeepListening == keepListening)) {
      return active;
    }

    Future<void> run() async {
      if (_disposed) return;
      if (background) {
        await _onEnterBackground();
        if (!_disposed && _listenersStarted && !keepListening) {
          await _stopListening();
        }
      } else {
        _startListening();
        await _onResumeForeground();
      }
    }

    late final Future<void> queued;
    queued = (active ?? Future<void>.value())
        .then<void>(
          (_) => run(),
          // A failed transition reaches its caller without blocking the next.
          onError: (Object error, StackTrace stackTrace) => run(),
        )
        .whenComplete(() {
          if (!identical(_lifecycleFuture, queued)) return;
          _lifecycleFuture = null;
          _lifecycleBackground = null;
          _lifecycleKeepListening = true;
        });
    _lifecycleBackground = background;
    _lifecycleKeepListening = keepListening;
    return _lifecycleFuture = queued;
  }

  @override
  Future<void> handleMemoryPressure() async {
    if (_disposed) return;
    await _onMemoryPressure?.call();
  }

  @override
  Future<void> dispose({bool fastShutdown = false}) {
    if (fastShutdown && !_fastShutdownSignal.isCompleted) {
      _fastShutdownSignal.complete();
    }
    return _disposeFuture ??= _dispose();
  }

  Future<void> _dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pendingLifecycleBackground = null;
    Object? firstError;
    StackTrace? firstStack;
    Future<void> attempt(AudioRuntimeAction action) async {
      try {
        await action();
      } catch (error, stack) {
        firstError ??= error;
        firstStack ??= stack;
      }
    }

    await attempt(() => _snapshotSubscription?.cancel());
    await attempt(() => _progressSubscription?.cancel());
    if (_listenersStarted) await attempt(_stopListening);
    final start = _startFuture;
    if (start != null) {
      try {
        await start;
      } catch (_) {
        // Startup reports the failure to its caller; partial owners still need
        // cleanup after their pending restore work has stopped.
      }
    }
    final lifecycle = _lifecycleFuture;
    if (lifecycle != null) {
      // A normal exit drains native replies. During OS shutdown, the closing
      // lifecycle binding discards late reconciliation results instead.
      await Future.any<void>([
        lifecycle.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        _fastShutdownSignal.future,
      ]);
    }
    await attempt(_onDispose);
    if (firstError != null) Error.throwWithStackTrace(firstError!, firstStack!);
  }
}
