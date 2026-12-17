import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as path;

import '../../../core/logging/app_log_service.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/path_display.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/ui/undoable_removal_service.dart';
import '../../asmr/application/asmr_playback_coordinator.dart';
import '../../library/application/library_facade.dart';
import '../../library/application/remote_library_controller.dart';
import '../../library/domain/library_node.dart';
import '../../player/application/playback_facade.dart';
import '../../player/domain/playback_mode.dart';
import '../../player/domain/playback_queue.dart';
import '../domain/collection_work.dart';

CollectionWork localCollectionWork(
  AudioDetailTarget target,
  String title,
  String? cover,
  AudioDetail? detail,
) {
  final label = detail?.workTitle.trim() ?? '';
  final name = label.isEmpty ? title : label;
  final isPath =
      name == target.targetPath ||
      path.windows.isAbsolute(name) ||
      path.posix.isAbsolute(name) ||
      PathMatcher.isContentUri(name) ||
      name.startsWith('file://');
  return CollectionWork.local(
    target,
    title: isPath || name.trim().isEmpty
        ? PathDisplay.folderName(target.targetPath)
        : name,
    code:
        AudioDetail.findRjCodeInText(detail?.rjCode ?? '') ??
        AudioDetail.findRjCodeInText(title) ??
        AudioDetail.findRjCodeInText(target.targetPath) ??
        AudioDetail.findRjCodeInText(label) ??
        '',
    cover: cover ?? detail?.cardCoverPath,
  );
}

List<CollectionWork> localCollectionWorks(LibraryFacade library) {
  if (library.hasPreparedWorkIndex) {
    return [
      for (final work in library.preparedWorkHeaders)
        localCollectionWork(
          work.target,
          work.title,
          work.thumbnailPath ?? work.coverPath,
          work.detail ?? library.resolvedAudioDetail(work.target),
        ),
    ];
  }
  return library.libraryCards
      .map((node) {
        final target = node is TrackNode
            ? AudioDetailTarget.singleAudioFile(node.path)
            : AudioDetailTarget.libraryRootFolder(node.path);
        return localCollectionWork(
          target,
          node.name,
          null,
          library.resolvedAudioDetail(target),
        );
      })
      .toList(growable: false);
}

Future<List<MusicTrack>> collectionTracks(
  CollectionWork work,
  LibraryFacade library,
  AsmrPlaybackSource? online,
  UndoableRemovalState removals, {
  bool firstOnly = false,
}) async {
  if (work.online case final remote?) {
    return online == null ? const [] : await online.loadPlayableTracks(remote);
  }
  final target = work.target;
  if (target == null) return const [];
  final List<MusicTrack> tracks;
  if (library.resolvedPreparedWork(target) != null) {
    tracks = await library.loadPreparedWorkTracks(target);
  } else if (target.targetType == AudioDetailTargetType.singleAudioFile) {
    tracks = [?library.trackByPath(target.targetPath)];
  } else {
    tracks =
        (await library.loadLibraryFolderTree(target.targetPath))?.allTracks ??
        const [];
  }
  final available = <MusicTrack>[];
  for (final track in tracks) {
    if (removals.hiddenKeys.any(
      (key) =>
          key.namespace == 'library' &&
          PathMatcher.isWithinOrEqual(track.path, key.id),
    )) {
      continue;
    }
    // SAF paths are content URIs, so only probe native file paths here.
    final file = File(track.path);
    if (file.isAbsolute && !await file.exists()) {
      continue;
    }
    available.add(track);
    if (firstOnly) break;
  }
  return available;
}

Future<({int added, String label})> addCollectionSessions(
  List<CollectionWork> works, {
  required LibraryFacade library,
  required UndoableRemovalService removals,
  required PlaybackFacade playback,
  required RemoteLibraryController remote,
  required AsmrPlaybackCoordinator? online,
}) async {
  var added = 0;
  var label = works.first.title;
  for (final work in works) {
    if (!work.available) continue;
    try {
      if (work.lan case final peer?) {
        added += await remote.launchBatchWorksQueue([peer]);
      } else if (work.online case final entry?) {
        if (online == null) continue;
        await online.playWork(entry, autoPlay: false);
        added++;
      } else {
        final tracks = await collectionTracks(
          work,
          library,
          null,
          removals.state,
          firstOnly: true,
        );
        if (tracks.isEmpty) continue;
        label = tracks.first.displayName;
        if (await playback.spawnSession(tracks.first)) added++;
      }
    } catch (error, stack) {
      AppLogService.warning(
        'collection_add_playlist_failed',
        error: error,
        stackTrace: stack,
      );
    }
  }
  return (added: added, label: label);
}

/// Each worker fills the original position, regardless of network completion order.
Future<List<PlaybackQueueEntry>> resolveCollectionEntries(
  List<CollectionWork> works, {
  WorkNameDisplay display = WorkNameDisplay.workTitle,
  required Future<List<MusicTrack>> Function(CollectionWork) load,
  required bool Function() cancelled,
  required void Function(int completed) report,
}) async {
  final slots = List<PlaybackQueueEntry?>.filled(works.length, null);
  var next = 0;
  var completed = 0;
  Future<void> worker() async {
    while (!cancelled() && next < works.length) {
      final index = next++;
      final work = works[index];
      try {
        final tracks = work.available ? await load(work) : const <MusicTrack>[];
        if (cancelled()) return;
        if (tracks.isNotEmpty) {
          slots[index] =
              work.target?.targetType == AudioDetailTargetType.singleAudioFile
              ? PlaybackQueueEntry.forTrack(tracks.first)
              : PlaybackQueueEntry(
                  id: '',
                  kind: PlaybackQueueEntryKind.work,
                  title: work.displayTitle(display),
                  tracks: tracks,
                  workRootPath:
                      work.target?.targetType ==
                          AudioDetailTargetType.libraryRootFolder
                      ? work.target!.targetPath
                      : null,
                );
        }
      } catch (error, stack) {
        AppLogService.warning(
          'collection_work_load_failed',
          error: error,
          stackTrace: stack,
        );
      }
      if (!cancelled()) report(++completed);
    }
  }

  await Future.wait(List.generate(math.min(3, works.length), (_) => worker()));
  return cancelled() ? const [] : slots.nonNulls.toList(growable: false);
}

typedef CollectionQueueOptions = ({String name, bool autoPlay});

Future<bool> launchCollection(
  PlaybackFacade playback,
  Future<List<PlaybackQueueEntry>?> pending, {
  CollectionQueueOptions? queue,
}) async {
  if (queue == null) {
    // Register immediately so subsequent direct-play requests take precedence.
    return playback.playDirect(
      pending.then(
        (entries) => [
          for (final entry in entries ?? const <PlaybackQueueEntry>[])
            ...entry.tracks,
        ],
      ),
      loopMode: SessionLoopMode.crossSequential,
    );
  }
  final entries = await pending;
  if (entries == null || entries.isEmpty) return false;
  final session = playback.createPlaybackQueue(queue.name);
  try {
    await playback.addPlaybackQueueEntries(session.id, entries);
  } catch (_) {
    await playback.removeSession(session.id);
    rethrow;
  }
  return !queue.autoPlay || await playback.resumeSession(session.id);
}
