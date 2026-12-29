import 'dart:async';

import '../../core/logging/app_log_service.dart';
import '../../core/platform/windows_desktop_service.dart';
import '../../features/player/application/notification_facade.dart';
import '../../features/player/application/playback_facade.dart';
import '../../features/player/application/timer_facade.dart';
import '../../features/player/application/playback_session.dart';
import '../../features/settings/application/settings_command_controller.dart';
import '../../features/settings/application/settings_repository.dart';
import '../../features/settings/application/settings_state.dart';
import '../localization/app_language_provider.dart';
import 'app_runtime_lifecycle.dart';

/// Owns desktop commands from bootstrap through runtime shutdown.
class WindowsRuntimeBinding {
  static const defaultEndSessionDrainBudget = Duration(milliseconds: 800);
  // Leave time for the channel reply before the runner's four-second deadline.
  static const defaultEndSessionReplyBudget = Duration(seconds: 3);

  WindowsRuntimeBinding({
    WindowsDesktopService? desktop,
    Duration endSessionDrainBudget = defaultEndSessionDrainBudget,
    Duration endSessionReplyBudget = defaultEndSessionReplyBudget,
  }) : _desktop = desktop ?? WindowsDesktopService.instance,
       _endSessionDrainBudget = endSessionDrainBudget,
       _endSessionReplyBudget = endSessionReplyBudget;

  final WindowsDesktopService _desktop;
  final Duration _endSessionDrainBudget;
  final Duration _endSessionReplyBudget;
  AppRuntimeLifecycle? _runtime;
  PlaybackFacade? _playback;
  NotificationFacade? _notifications;
  TimerFacade? _timer;
  SettingsRepository? _settings;
  AppLanguageProvider? _language;
  Duration? Function(String, String)? _readPosition;
  final _desktopSubscriptions = <StreamSubscription<dynamic>>[];
  StreamSubscription<dynamic>? _sessionChanges;
  Timer? _timelineTick;
  PlaybackSession? _selected;
  String? _track;
  int _revision = 1;
  Record? _lastTray;
  Record? _lastTimeline;
  bool? _closeToTray;
  bool Function()? _isSubtitleEnabled;
  FutureOr<void> Function(String? primarySessionId)? _toggleSubtitle;
  StreamSubscription<dynamic>? _subtitleChanges;

  Future<void> setLaunchAtStartup(bool enabled) =>
      _desktop.setLaunchAtStartup(enabled);

  void bindSubtitleControl({
    required bool Function() isEnabled,
    required FutureOr<void> Function(String? primarySessionId) toggle,
    Stream<dynamic>? changes,
  }) {
    _isSubtitleEnabled = isEnabled;
    _toggleSubtitle = toggle;
    unawaited(_subtitleChanges?.cancel());
    _subtitleChanges = changes?.listen((_) => _refreshDesktop());
    _refreshDesktop();
  }

  void unbindSubtitleControl() {
    _isSubtitleEnabled = null;
    _toggleSubtitle = null;
    unawaited(_subtitleChanges?.cancel());
    _subtitleChanges = null;
  }

  void Function()? _invalidateInitialization;
  Future<void>? _attachment;
  Future<void>? _initialization;
  Future<void>? _shutdown;
  Future<void>? _endSessionReply;
  bool _closing = false;
  bool _endingSession = false;
  bool _disposingRuntime = false;
  bool _stateLoaded = false;
  Stopwatch? _endSessionWatch;
  final Completer<void> _endSessionSignal = Completer<void>();
  String? _pendingLifecycleAction;
  final _pausedByTaskbar = <String>{};
  bool _taskbarPauseIncomplete = false;
  final Set<Future<void>> _inFlightActions = <Future<void>>{};

  Future<void> attach() => _attachment ??= _attach();

  Future<void> _attach() async {
    try {
      await _desktop.attach(_onAction);
    } catch (_) {
      _attachment = null;
      rethrow;
    }
  }

  void bindRuntime({
    required AppRuntimeLifecycle runtime,
    required PlaybackFacade playback,
    required NotificationFacade notifications,
    required TimerFacade timer,
    SettingsRepository? settings,
    AppLanguageProvider? language,
    Duration? Function(String, String)? readPosition,
    void Function()? invalidateInitialization,
  }) {
    if (_closing || _runtime != null) {
      throw StateError('Windows runtime is closing or already attached');
    }
    _runtime = runtime;
    _playback = playback;
    _notifications = notifications;
    _timer = timer;
    _settings = settings;
    _language = language;
    _readPosition = readPosition;
    _invalidateInitialization = invalidateInitialization;
  }

  Future<void> initializeStartup(Future<void> Function() initialize) =>
      _initialize(initialize, loadRuntime: false);

  Future<void> initializeRuntime(Future<void> Function() initialize) =>
      _initialize(initialize, loadRuntime: true);

  Future<void> _initialize(
    Future<void> Function() initialize, {
    required bool loadRuntime,
  }) {
    if (_closing) return Future.error(StateError('Windows runtime is closing'));
    final active = _initialization;
    if (active != null) return active;
    late final Future<void> attempt;
    attempt = Future<void>.sync(initialize)
        .then((_) async {
          if (_closing) {
            throw StateError('Windows initialization was invalidated');
          }
          if (loadRuntime) {
            _stateLoaded = true;
            if (_settings != null &&
                _language != null &&
                _desktopSubscriptions.isEmpty) {
              await _startDesktopSync();
            }
            final pendingLifecycle = _pendingLifecycleAction;
            _pendingLifecycleAction = null;
            if (pendingLifecycle != null && _runtime != null) {
              try {
                await _dispatchAction(pendingLifecycle);
              } catch (error, stackTrace) {
                AppLogService.warning(
                  'windows_runtime_deferred_lifecycle_failed',
                  error: error,
                  stackTrace: stackTrace,
                );
              }
            }
          }
        })
        .whenComplete(() {
          if (identical(_initialization, attempt)) _initialization = null;
        });
    return _initialization = attempt;
  }

  Future<void> _startDesktopSync() async {
    final settings = _settings!;
    _desktopSubscriptions.addAll([
      settings.slice.stream.listen((_) => _refreshDesktop()),
      _notifications!.states.listen((_) => _refreshDesktop()),
      _playback!.states.listen((_) => _refreshDesktop()),
      _timer!.states.listen((_) => _refreshDesktop()),
    ]);
    _language!.addListener(_syncLabels);
    _syncLabels();
    try {
      final enabled = await _desktop.getLaunchAtStartup();
      if (!_closing && enabled != settings.windowsLaunchAtStartup) {
        await settings.reconcileWindowsLaunchAtStartup(enabled);
      }
    } catch (_) {
      AppLogService.warning('windows_startup_status_unavailable');
    }
  }

  void _send(Future<void> operation, void Function() invalidate) {
    unawaited(
      operation.catchError((Object error) {
        invalidate();
        AppLogService.warning(
          'windows_desktop_sync_failed',
          error: error.runtimeType,
        );
      }),
    );
  }

  void _syncLabels() {
    final tr = _language!.tr;
    _send(
      _desktop.setTrayLabels({
        'mute': tr('mute'),
        'toggleSubtitle': tr('subtitle_global_display'),
        'toggleMiniPlayer': tr('tray_mini_player'),
        'togglePrivatePlayback': tr('private_playback'),
        'cancelTimer': tr('cancel_timer'),
      }),
      () {},
    );
    _refreshDesktop();
  }

  void _refreshDesktop() {
    if (!_stateLoaded || _closing || _settings == null || _language == null) {
      return;
    }
    final settings = _settings!.slice.state;
    final close =
        settings.windowsCloseBehavior == WindowsCloseBehavior.minimizeToTray;
    if (_closeToTray != close) {
      _closeToTray = close;
      _send(_desktop.setCloseToTray(close), () => _closeToTray = null);
    }
    final session = _notifications!.notificationActionSession;
    if (!identical(session, _selected)) {
      unawaited(_sessionChanges?.cancel());
      _sessionChanges = session == null
          ? null
          : _playback!
                .sessionStates(session.id)
                .listen((_) => _refreshDesktop());
    }
    if (!identical(session, _selected) || _track != session?.currentTrackPath) {
      _selected = session;
      _track = session?.currentTrackPath;
      _revision++;
    }
    final hidden = settings.privatePlayback;
    final playing = session?.state.playing == true;
    final tr = _language!.tr;
    final tip = hidden || session == null
        ? 'Doujin Audio'
        : '${tr(playing ? 'tray_playing' : 'tray_paused')} · ${_notifications!.windowsTrayTitle(session)}';
    final muted = session != null && session.volume <= 0.001;
    final subtitleEnabled = _isSubtitleEnabled?.call() ?? false;
    final timer = _timer!.state;
    final remaining = timer.active ? timer.remaining ?? timer.duration : null;
    final summary = remaining == null
        ? ''
        : remaining.toString().split('.').first;
    final tray = (tip, muted, hidden, summary, subtitleEnabled);
    if (tray != _lastTray) {
      _lastTray = tray;
      _send(
        _desktop.setTrayState(
          tooltip: tip,
          muted: muted,
          privatePlayback: hidden,
          timer: summary,
          subtitleEnabled: subtitleEnabled,
        ),
        () => _lastTray = null,
      );
    }
    if (playing && !hidden) {
      _timelineTick ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => _syncTimeline(),
      );
    } else {
      _timelineTick?.cancel();
      _timelineTick = null;
    }
    _syncTimeline();
  }

  void _syncTimeline() {
    final session = _selected;
    final visible = session != null && !_settings!.privatePlayback;
    final playing = visible && session.state.playing;
    final duration = visible ? session.duration?.inMilliseconds ?? 0 : 0;
    final position = visible && duration > 0
        ? (_readPosition?.call(session.id, session.currentTrackPath) ??
                  session.position)
              .inMilliseconds
              .clamp(0, duration)
        : 0;
    final timeline = (
      _revision,
      playing,
      duration,
      playing ? position ~/ 1000 : position,
    );
    if (_lastTimeline == timeline) return;
    _lastTimeline = timeline;
    _send(
      _desktop.setTimeline(
        revision: _revision,
        positionMs: position,
        durationMs: duration < 0 ? 0 : duration,
        playing: playing,
      ),
      () => _lastTimeline = null,
    );
  }

  void stopDesktopSync() {
    unbindSubtitleControl();
    if (_desktopSubscriptions.isEmpty) return;
    _language?.removeListener(_syncLabels);
    _timelineTick?.cancel();
    _timelineTick = null;
    unawaited(_sessionChanges?.cancel());
    for (final subscription in _desktopSubscriptions) {
      unawaited(subscription.cancel());
    }
    _desktopSubscriptions.clear();
  }

  Future<void> _onAction(String action) async {
    if (action == 'exit' || action == 'endSession') {
      if (action == 'endSession' && !_endingSession) {
        _endingSession = true;
        _endSessionWatch = Stopwatch()..start();
        if (!_endSessionSignal.isCompleted) _endSessionSignal.complete();
        if (_disposingRuntime && _runtime != null) {
          unawaited(
            Future<void>.sync(
              () => _runtime!.dispose(fastShutdown: true),
            ).then<void>((_) {}, onError: (_, _) {}),
          );
        }
      }
      _pendingLifecycleAction = null;
      if (!_closing) {
        _closing = true;
        stopDesktopSync();
        _invalidateInitialization?.call();
      }
      final shutdown = _shutdown ??= _saveAndDispose(
        closeWindow: action == 'exit',
      );
      if (action == 'endSession') {
        await (_endSessionReply ??= shutdown.timeout(
          _endSessionReplyBudget - _endSessionWatch!.elapsed,
          onTimeout: () {
            // Keep the cleanup running in order if the process has time left.
            throw TimeoutException(
              'Windows end-session cleanup exceeded the reply deadline',
              _endSessionReplyBudget,
            );
          },
        ));
      } else {
        await shutdown;
      }
      return;
    }
    if (_closing) return;
    if (!_stateLoaded) {
      if (action == 'background' || action == 'resume') {
        _pendingLifecycleAction = action;
      }
      return;
    }
    await _dispatchAction(action);
  }

  Future<void> _dispatchAction(String action) {
    late final Future<void> task;
    task = _runAction(action).whenComplete(() => _inFlightActions.remove(task));
    _inFlightActions.add(task);
    return task;
  }

  Future<void> _runAction(String action) async {
    final runtime = _runtime!;
    final playback = _playback!;
    final notifications = _notifications!;
    if (action.startsWith('seek:')) {
      final parts = action.split(':');
      final session = notifications.notificationActionSession;
      if (parts.length != 3 ||
          int.tryParse(parts[1]) != _revision ||
          session == null ||
          session != _selected ||
          _track != session.currentTrackPath ||
          _settings?.privatePlayback != false) {
        return;
      }
      final ms = int.tryParse(parts.last);
      final duration = session.duration;
      if (ms == null || duration == null || duration <= Duration.zero) return;
      await notifications.seekSession(
        session.id,
        Duration(milliseconds: ms.clamp(0, duration.inMilliseconds)),
      );
      _refreshDesktop();
      return;
    }
    switch (action) {
      case 'toggleMute':
        final session = notifications.notificationActionSession;
        if (session != null) await playback.toggleSessionMute(session.id);
        _refreshDesktop();
      case 'toggleSubtitle':
        final session = notifications.notificationActionSession;
        await _toggleSubtitle?.call(session?.id);
        _refreshDesktop();
      case 'toggleMiniPlayer':
        await _desktop.setFloatingPlayer(!_desktop.floatingPlayer.value);
      case 'togglePrivatePlayback':
        final settings = _settings;
        if (settings != null) {
          await SettingsCommandController(
            settings: settings,
            playback: playback,
          ).setPrivatePlayback(!settings.privatePlayback);
        }
      case 'cancelTimer':
        if (_timer!.state.active) _timer!.cancelTimer();
      case 'play':
        await notifications.playPrimarySession();
      case 'pause':
        await notifications.pausePrimarySession();
      case 'toggle':
        await notifications.togglePrimarySessionPlayPause();
      case 'taskbarToggle':
        if (playback.hasActivePlayback) {
          if (!_taskbarPauseIncomplete) _pausedByTaskbar.clear();
          await playback.pauseAllSessions(onPaused: _pausedByTaskbar.addAll);
          _taskbarPauseIncomplete = playback.hasActivePlayback;
        } else {
          _taskbarPauseIncomplete = false;
          final resumeIds = _pausedByTaskbar.toList();
          _pausedByTaskbar.clear();
          final toResume = <Future<void>>[
            for (final id in resumeIds)
              if (playback.sessionById(id) case final session?
                  when !session.playbackRequested)
                playback.toggleSessionPlayPause(id),
          ];
          if (toResume.isEmpty) {
            await notifications.playPrimarySession();
          } else {
            await Future.wait<void>(toResume);
          }
        }
      case 'next':
        await notifications.skipPrimarySessionToNext();
      case 'previous':
        await notifications.skipPrimarySessionToPrevious();
      case 'resume':
        await runtime.resumeForeground();
      case 'background':
        await runtime.enterBackground();
      case 'audioOutputChanged':
        await playback.handleAudioDeviceDisconnected(routeChanged: true);
      case 'deviceDisconnected':
        await playback.handleAudioDeviceDisconnected();
    }
  }

  Duration _remainingEndSessionBudget() {
    final watch = _endSessionWatch;
    if (watch == null) return _endSessionDrainBudget;
    return _endSessionDrainBudget - watch.elapsed;
  }

  Future<bool> _drain(Future<void> work) async {
    var done = false;
    final tracked = work.whenComplete(() => done = true);
    if (!_endingSession) {
      await Future.any<void>([tracked, _endSessionSignal.future]);
      if (done) return true;
    }
    final remaining = _remainingEndSessionBudget();
    if (remaining <= Duration.zero) return false;
    var timedOut = false;
    await tracked.timeout(
      remaining,
      onTimeout: () {
        timedOut = true;
      },
    );
    return !timedOut;
  }

  Future<void> _saveAndDispose({required bool closeWindow}) async {
    final initialization = _initialization;
    if (initialization != null) {
      // The bootstrap caller receives the error; shutdown still drains its work.
      await _drain(() async {
        try {
          await initialization;
        } catch (_) {
          // Initialization errors are reported by AppBootstrapController;
          // cleanup must still release the partially created runtime.
        }
      }());
    }
    while (_inFlightActions.isNotEmpty) {
      final batch = _inFlightActions.toList();
      final finished = await _drain(() async {
        await Future.wait<void>(
          batch.map<Future<void>>((action) async {
            try {
              await action;
            } catch (_) {
              // Action errors are returned to their caller; shutdown still drains.
            }
          }),
        );
      }());
      if (!finished) break;
    }
    Object? firstError;
    StackTrace? firstStack;
    Future<void> attempt(Future<void> Function() action) async {
      try {
        await action();
      } catch (error, stack) {
        firstError ??= error;
        firstStack ??= stack;
      }
    }

    if (_stateLoaded) {
      await Future.wait<void>([
        attempt(_playback!.savePersistedState),
        attempt(_timer!.saveRuntime),
      ]);
    }
    if (_runtime != null) {
      _disposingRuntime = true;
      try {
        await attempt(() => _runtime!.dispose(fastShutdown: _endingSession));
      } finally {
        _disposingRuntime = false;
      }
    }
    // Windows needs the channel reply before WM_ENDSESSION returns.
    if (closeWindow && !_endingSession) await attempt(_desktop.exit);
    if (firstError != null) Error.throwWithStackTrace(firstError!, firstStack!);
  }
}
