import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../application/audio_state_services.dart';
import '../application/notification_facade.dart';
import '../application/playback_facade.dart';
import '../application/playback_session.dart';
import '../application/playback_session_snapshot.dart';
import '../application/playback_subtitle_service.dart';
import '../application/subtitle_overlay_controller.dart';
import '../application/timer_facade.dart';
import '../domain/playback_mode.dart';

export '../application/notification_facade.dart'
    show NotificationFacadeSubtitles, NotificationFacadeSync;
export '../application/playback_command_coordinator.dart'
    show
        PlaybackCommandPreparation,
        PlaybackCommandQueueSync,
        PlaybackCommandRestore,
        PlaybackCommandTransport;
export '../application/playback_facade.dart'
    show
        PlaybackEffectsCoordinator,
        PlaybackNativeStateCoordinator,
        PlaybackQueuePathCoordinator,
        PlaybackSessionPersistenceCoordinator;
export '../application/timer_facade.dart' show TimerPersistenceExtension;

final playbackFacadeProvider = Provider<PlaybackFacade>((ref) {
  throw UnimplementedError(
    'playbackFacadeProvider must be overridden in ProviderScope.',
  );
});

final playbackSubtitleServiceProvider = Provider<PlaybackSubtitleService>((
  ref,
) {
  throw UnimplementedError(
    'playbackSubtitleServiceProvider must be overridden in ProviderScope.',
  );
});

final subtitleOverlayControllerProvider = Provider<SubtitleOverlayController>((
  ref,
) {
  final controller = SubtitleOverlayController(
    onRuntimeActiveChanged: (active) {
      if (!ref.mounted) return;
      try {
        ref
            .read(playbackFacadeProvider)
            .nativeRepository
            .setBackgroundProgressRequired(active);
      } on UnimplementedError {
        // Standalone test containers may read subtitleOverlayControllerProvider
        // without mounting PlaybackFacade.
      }
    },
  );
  ref.onDispose(controller.dispose);
  return controller;
});

final timerFacadeProvider = Provider<TimerFacade>((ref) {
  throw UnimplementedError(
    'timerFacadeProvider must be overridden in ProviderScope.',
  );
});

final notificationFacadeProvider = Provider<NotificationFacade>((ref) {
  throw UnimplementedError(
    'notificationFacadeProvider must be overridden in ProviderScope.',
  );
});

final playbackStateProvider = StreamProvider<PlaybackAggregateState>((ref) {
  return ref.watch(playbackFacadeProvider).states;
});

final playbackCatalogProvider = StreamProvider<PlaybackCatalogState>((ref) {
  return ref.watch(playbackFacadeProvider).catalogStates;
});

final playbackSessionStateProvider = StreamProvider.autoDispose
    .family<PlaybackSessionSnapshot?, String>((ref, sessionId) {
      return ref.watch(playbackFacadeProvider).sessionStates(sessionId);
    });

final playbackSessionProvider = Provider.autoDispose
    .family<PlaybackSessionSnapshot?, String>((ref, sessionId) {
      return ref.watch(playbackSessionStateProvider(sessionId)).value ??
          ref.read(playbackFacadeProvider).sessionSnapshotById(sessionId);
    });

final timerStateProvider = StreamProvider<TimerStateSliceData>((ref) {
  return ref.watch(timerFacadeProvider).states;
});

typedef TimerConfigurationUiState = ({
  TimerMode? mode,
  Duration? duration,
  TimerMode draftMode,
  Duration selectedDuration,
  bool active,
  bool expired,
  bool waitingTrigger,
  bool autoResumeEnabled,
  int autoResumeHour,
  int autoResumeMinute,
  DateTime? autoResumeAt,
  int pausedSessionCount,
  bool stopAfterCurrentTrack,
});

// Countdown ticks belong to the time text, while configuration and phase
// changes must still update the surrounding controls immediately.
final timerConfigurationUiProvider = Provider<TimerConfigurationUiState>((ref) {
  final state =
      ref.watch(timerStateProvider).value ??
      ref.read(timerFacadeProvider).state;
  final expired =
      state.duration != null &&
      !state.active &&
      state.remaining != null &&
      state.remaining! <= Duration.zero;
  return (
    mode: state.mode,
    duration: state.duration,
    draftMode: state.draftMode,
    selectedDuration: expired
        ? state.draftDuration
        : state.duration ?? state.remaining ?? state.draftDuration,
    active: state.active,
    expired: expired,
    waitingTrigger:
        state.duration != null &&
        !state.active &&
        state.mode == TimerMode.trigger &&
        state.remaining != null &&
        state.remaining! > Duration.zero,
    autoResumeEnabled: state.autoResumeEnabled,
    autoResumeHour: state.autoResumeHour,
    autoResumeMinute: state.autoResumeMinute,
    autoResumeAt: state.autoResumeAt,
    pausedSessionCount: state.pausedByTimerSessionIds.length,
    stopAfterCurrentTrack: state.stopAfterCurrentTrack,
  );
});

final activeSessionDetailIdsProvider =
    NotifierProvider<ActiveSessionDetailIdsNotifier, List<String>>(
      ActiveSessionDetailIdsNotifier.new,
    );

class ActiveSessionDetailIdsNotifier extends Notifier<List<String>> {
  @override
  List<String> build() => const [];

  void push(String sessionId) {
    if (!ref.mounted) return;
    if (state.isNotEmpty && state.last == sessionId) return;
    state = [...state, sessionId];
  }

  void pop(String sessionId) {
    if (!ref.mounted) return;
    if (!state.contains(sessionId)) return;
    final updated = List<String>.from(state)..remove(sessionId);
    state = updated;
  }
}

final activeVisibleSessionCardIdProvider =
    NotifierProvider<ActiveVisibleSessionCardIdNotifier, String?>(
      ActiveVisibleSessionCardIdNotifier.new,
    );

class ActiveVisibleSessionCardIdNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void setVisible(String? sessionId) {
    if (!ref.mounted) return;
    if (state != sessionId) {
      state = sessionId;
    }
  }
}

final focusedPlaybackSessionProvider = Provider<PlaybackSession?>((ref) {
  final detailSessionIds = ref.watch(activeSessionDetailIdsProvider);
  final playback = ref.watch(playbackFacadeProvider);
  final activeDetailId = detailSessionIds.lastOrNull;
  if (activeDetailId != null) {
    final session = playback.sessionById(activeDetailId);
    if (session != null) return session;
  }

  final cardSessionId = ref.watch(activeVisibleSessionCardIdProvider);
  if (cardSessionId != null) {
    final session = playback.sessionById(cardSessionId);
    if (session != null) return session;
  }

  return null;
});
