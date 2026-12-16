import '../../../../app/presentation/item_actions.dart';
import '../../../../core/logging/app_log_service.dart';
import '../../../../core/widgets/app_dialog.dart';
import '../queue_picker.dart';
import '../playback_providers.dart';
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/application/audio_path_coordinator.dart';
import '../../../../app/presentation/app_presentation_providers.dart';
import '../../../../app/state/app_runtime_providers.dart';
import '../../../../core/widgets/app_feedback.dart';
import '../../application/playback_facade.dart';
import '../../domain/playback_queue.dart';
import 'playlist_shared_helpers.dart';

/// Orchestrates multi-selection batch actions on the playlist.
abstract final class PlaylistBatchActions {
  static List<ItemCommand> actions(
    WidgetRef ref,
    Set<String> ids, {
    required bool Function(String) pinned,
    VoidCallback? exit,
    VoidCallback? edit,
    VoidCallback? select,
    ValueChanged<List<String>>? queue,
    VoidCallback? pin,
    VoidCallback? remove,
  }) {
    if (ids.isEmpty) return const [];
    final selecting = exit != null;
    final playback = ref.read(playbackFacadeProvider);
    final paths = ref.read(audioPathCoordinatorProvider);
    final sessions = [for (final id in ids) ?playback.sessionById(id)];
    if (sessions.length != ids.length) return const [];
    if (selecting) {
      for (final id in ids) {
        ref.watch(
          playbackSessionProvider(id).select(
            (s) => (
              s?.playbackRequested,
              s?.playbackError != null,
              s?.currentTrackPath,
              s?.playbackQueue?.hasTracks,
            ),
          ),
        );
      }
    }
    final playable = hasSelectedPlaybackQueueSource(
      playback: playback,
      paths: paths,
      selectedSessionIds: ids,
    );
    final isPinned = pinned(ids.first);
    final pinnable = sessions.every(
      (s) => !s.isTemporary && pinned(s.id) == isPinned,
    );
    final language = ref.read(appLanguageProviderInstanceProvider);
    return resolveItemActions(
      language,
      {
        if (playable) ...{
          if (sessions.every(
            (s) => !s.playbackRequested || s.playbackError != null,
          ))
            ItemAction.play: () =>
                playSelected(ref: ref, selectedSessionIds: ids),
          if (sessions.every(
            (s) =>
                s.playbackRequested &&
                s.playbackError == null &&
                s.currentTrackPath.isNotEmpty,
          ))
            ItemAction.pause: () =>
                pauseSelected(ref: ref, selectedSessionIds: ids),
          ItemAction.queue: () {
            final ordered = [
              for (final entry in ref.read(playlistSortedEntriesUiProvider))
                if (ids.contains(entry.id)) entry.id,
            ];
            if (ordered.isEmpty) return;
            if (queue != null) {
              queue(ordered);
            } else {
              unawaited(appendToQueue(ref, ordered, onAdded: exit));
            }
          },
        },
        if (pinnable) (isPinned ? ItemAction.unpin : ItemAction.pin): pin,
        if (sessions.length == 1 && sessions.single.isPlaybackQueue)
          ItemAction.edit: edit,
        ItemAction.select: select,
        ItemAction.remove: remove,
      },
      count: ids.length,
      selecting: selecting,
    );
  }

  static Future<void> playSelected({
    required WidgetRef ref,
    required Iterable<String> selectedSessionIds,
  }) async {
    if (selectedSessionIds.isEmpty) return;
    final playback = ref.read(playbackFacadeProvider);
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    final sessionIds = selectedSessionIds.toList(growable: false);
    for (final id in sessionIds) {
      final snapshot = playback.sessionSnapshotById(id);
      if (snapshot != null &&
          (snapshot.playbackError != null || !snapshot.playbackRequested)) {
        await playback.resumeSession(id);
      }
    }
  }

  static Future<void> pauseSelected({
    required WidgetRef ref,
    required Iterable<String> selectedSessionIds,
  }) async {
    if (selectedSessionIds.isEmpty) return;
    final playback = ref.read(playbackFacadeProvider);
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    final sessionIds = selectedSessionIds.toList(growable: false);
    for (final id in sessionIds) {
      final snapshot = playback.sessionSnapshotById(id);
      if (snapshot != null &&
          snapshot.playbackError == null &&
          snapshot.playbackRequested) {
        final session = playback.sessionById(id);
        if (session != null && session.currentTrackPath.isNotEmpty) {
          await playback.pauseSessionForResume(session);
        }
      }
    }
  }

  static Future<void> pinSelected({
    required BuildContext context,
    required WidgetRef ref,
    required Iterable<String> selectedSessionIds,
  }) async {
    if (selectedSessionIds.isEmpty) return;
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    final sessionIds = selectedSessionIds.toList(growable: false);
    await saveSettingsWithFeedback(
      context,
      () => ref
          .read(settingsCommandControllerProvider)
          .togglePlaylistSessionsPinned(sessionIds),
    );
  }

  static Future<void> removeSelected({
    required BuildContext context,
    required WidgetRef ref,
    required Iterable<String> selectedSessionIds,
  }) async {
    if (selectedSessionIds.isEmpty) return;
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.destructive),
    );
    final toRemove = selectedSessionIds.toList(growable: false);
    await stagePlaybackSessionRemovals(context, ref, toRemove);
  }

  static Future<void> appendToQueue(
    WidgetRef ref,
    List<String> ids, {
    VoidCallback? onAdded,
    VoidCallback? onCreated,
  }) {
    final playback = ref.read(playbackFacadeProvider);
    final paths = ref.read(audioPathCoordinatorProvider);
    final language = ref.read(appLanguageProviderInstanceProvider);
    return choosePlaybackQueue(
      ref.context,
      ref,
      () {
        if (ids.length < 2) return _queueEntries(playback, paths, ids);
        return showAppDialog<QueueAddition>(
          context: ref.context,
          barrierDismissible: false,
          builder: (_) => QueuePreparation<QueueAddition>(
            language: language,
            total: ids.length,
            prepare: (cancelled, report) => _queueEntries(
              playback,
              paths,
              ids,
              cancelled: cancelled,
              report: report,
            ),
          ),
        );
      },
      exclude: ids.toSet(),
      onAdded: onAdded,
      onCreated: onCreated,
    );
  }

  static Future<QueueAddition> _queueEntries(
    PlaybackFacade playback,
    AudioPathCoordinator paths,
    List<String> ids, {
    bool Function()? cancelled,
    ValueChanged<int>? report,
  }) async {
    final entries = <PlaybackQueueEntry>[];
    var skipped = 0;
    for (final (index, id) in ids.indexed) {
      if (cancelled?.call() ?? false) break;
      final before = entries.length;
      try {
        entries.addAll(await _sessionEntries(playback, paths, id));
      } catch (error, stack) {
        AppLogService.warning(
          'queue_source_load_failed',
          error: error,
          stackTrace: stack,
        );
      }
      if (cancelled?.call() ?? false) break;
      if (before == entries.length) skipped++;
      report?.call(index + 1);
    }
    return (entries: entries, skipped: skipped);
  }

  static Future<Iterable<PlaybackQueueEntry>> _sessionEntries(
    PlaybackFacade playback,
    AudioPathCoordinator paths,
    String id,
  ) async {
    final session = playback.sessionById(id);
    if (session == null) return const [];
    if (session.isPlaybackQueue) {
      if (!await playback.ensureSessionQueueLoaded(id)) return const [];
      final queue = playback.sessionById(id)?.playbackQueue;
      return queue?.entries.where((entry) => entry.tracks.isNotEmpty) ??
          const [];
    }
    final track = paths.sessionTrackForPath(id, session.currentTrackPath);
    if (track == null) return const [];
    if (track.isSingle) return [PlaybackQueueEntry.forTrack(track)];
    final tracks = await paths.tracksForQueueSource(id, track);
    if (tracks.isEmpty) return const [];
    return [
      PlaybackQueueEntry(
        id: '',
        kind: PlaybackQueueEntryKind.work,
        title: paths.workTitleForTrack(track),
        tracks: tracks,
        workRootPath: paths.workRootForTrack(track.path, knownTrack: track),
      ),
    ];
  }

  static bool hasSelectedPlaybackQueueSource({
    required PlaybackFacade playback,
    required AudioPathCoordinator paths,
    required Set<String> selectedSessionIds,
  }) {
    return selectedSessionIds.isNotEmpty &&
        selectedSessionIds.every((id) {
          final session = playback.sessionById(id);
          if (session == null) return false;
          return session.playbackQueue?.hasTracks ??
              (session.currentTrackPath.isNotEmpty &&
                  paths.sessionTrackForPath(id, session.currentTrackPath) !=
                      null);
        });
  }
}
