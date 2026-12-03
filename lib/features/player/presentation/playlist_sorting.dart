import '../../../app/application/audio_path_coordinator.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/list_sorting_utils.dart';
import '../../../core/media/natural_sort.dart';
import '../../../core/media/music_track.dart';
import '../../library/application/library_facade.dart';
import '../../settings/application/settings_state.dart';
import '../application/audio_state_services.dart';

List<PlaybackDirectoryEntry> sortPlaylistSessions({
  required List<PlaybackDirectoryEntry> sessions,
  required PlaylistSortCriterion criterion,
  required bool ascending,
  required bool groupByLibrary,
  required AudioPathCoordinator paths,
  required MusicTrack? Function(PlaybackDirectoryEntry session) trackForSession,
  WorkNameDisplay workNameDisplay = WorkNameDisplay.workTitle,
  Set<String> pinnedSessionIds = const <String>{},
}) {
  if (sessions.length < 2) return sessions;
  final items = [
    for (final session in sessions)
      if (!session.isTemporary)
        (
          session: session,
          value: _playlistSortValue(
            session,
            criterion,
            groupByLibrary,
            paths,
            trackForSession,
            workNameDisplay,
          ),
          pinned: pinnedSessionIds.contains(session.id),
        ),
  ];
  items.sort((left, right) {
    if (left.pinned != right.pinned) {
      return left.pinned ? -1 : 1;
    }
    final leftValue = left.value;
    final rightValue = right.value;
    if (groupByLibrary) {
      final groupResult = compareGroupedSortStrings(
        leftValue.libraryKey,
        rightValue.libraryKey,
        ascending,
      );
      if (groupResult != 0) return groupResult;
    }
    final valueResult = comparePlaylistSortValues(
      leftValue,
      rightValue,
      criterion,
      ascending,
    );
    if (valueResult != 0) return valueResult;
    final nameResult = compareNatural(leftValue.name, rightValue.name);
    if (nameResult != 0) return nameResult;
    return compareNatural(
      left.session.id,
      right.session.id,
      caseSensitive: true,
    );
  });
  return List<PlaybackDirectoryEntry>.unmodifiable([
    ...sessions.where((session) => session.isTemporary),
    ...items.map((e) => e.session),
  ]);
}

String? playlistSessionWorkName(
  AudioPathCoordinator paths,
  String trackPath,
  MusicTrack? track, {
  required WorkNameDisplay display,
  String? workTitle,
}) {
  if (track != null && !track.isSingle) {
    return paths.workTitleForTrack(
      track,
      display: display,
      workTitle: workTitle,
    );
  }
  final folderName = paths.rootFolderName(trackPath, knownTrack: track);
  if (folderName.isNotEmpty) return folderName;
  return null;
}

class PlaylistSortValue {
  const PlaylistSortValue({
    required this.name,
    required this.libraryKey,
    required this.voiceActor,
    required this.releaseDate,
    required this.addedAt,
    required this.lastPlayedAt,
    this.workName,
  });

  final String name;
  final String? workName;
  final String? libraryKey;
  final String? voiceActor;
  final DateTime? releaseDate;
  final DateTime addedAt;
  final DateTime? lastPlayedAt;
}

PlaylistSortValue _playlistSortValue(
  PlaybackDirectoryEntry session,
  PlaylistSortCriterion criterion,
  bool groupByLibrary,
  AudioPathCoordinator paths,
  MusicTrack? Function(PlaybackDirectoryEntry session) trackForSession,
  WorkNameDisplay workNameDisplay,
) {
  final queueName = session.queueName;
  final hasQueueName = queueName?.trim().isNotEmpty == true;
  final needsDetail =
      criterion == PlaylistSortCriterion.voiceActor ||
      criterion == PlaylistSortCriterion.releaseDate;
  final needsTrack = groupByLibrary || needsDetail || !hasQueueName;
  final track = needsTrack ? trackForSession(session) : null;
  final detail = needsDetail && track != null
      ? _detailForTrack(track, paths.library)
      : null;
  final workName = criterion == PlaylistSortCriterion.name && !hasQueueName
      ? playlistSessionWorkName(
          paths,
          session.currentTrackPath,
          track,
          display: workNameDisplay,
        )
      : null;
  final voiceActors = criterion == PlaylistSortCriterion.voiceActor
      ? detail?.voiceActors ??
            stringListFromSortMetadata(track?.remoteMetadata?['voiceActors'])
      : const <String>[];
  return PlaylistSortValue(
    name: hasQueueName
        ? queueName!
        : track?.displayName ?? session.currentTrackPath,
    workName: workName,
    libraryKey: groupByLibrary && track != null
        ? paths.library.libraryRootForPath(track.path)
        : null,
    voiceActor: voiceActors.isEmpty ? null : voiceActors.join('\u0000'),
    releaseDate: criterion == PlaylistSortCriterion.releaseDate
        ? detail?.releaseDate ??
              dateTimeFromSortMetadata(track?.remoteMetadata?['releaseDate'])
        : null,
    addedAt: session.createdAt,
    lastPlayedAt: session.lastPlayedAt,
  );
}

AudioDetail? _detailForTrack(MusicTrack track, LibraryFacade library) {
  final target = library.audioDetailTargetForTrack(track);
  return library.resolvedAudioDetail(target) ??
      library.categorySnapshot?.detailFor(target);
}

int comparePlaylistSortValues(
  PlaylistSortValue left,
  PlaylistSortValue right,
  PlaylistSortCriterion criterion,
  bool ascending,
) {
  final result = switch (criterion) {
    PlaylistSortCriterion.name => compareNatural(
      left.workName ?? left.name,
      right.workName ?? right.name,
    ),
    PlaylistSortCriterion.voiceActor => compareOptionalSortStrings(
      left.voiceActor,
      right.voiceActor,
    ),
    PlaylistSortCriterion.releaseDate => compareOptionalSortValues(
      left.releaseDate,
      right.releaseDate,
      (a, b) => a.compareTo(b),
    ),
    PlaylistSortCriterion.addedAt => left.addedAt.compareTo(right.addedAt),
    PlaylistSortCriterion.playbackTime => comparePlaybackTimeSortValues(
      left.lastPlayedAt,
      right.lastPlayedAt,
      leftAddedAt: left.addedAt,
      rightAddedAt: right.addedAt,
    ),
  };
  final ordered = result == 0 && criterion == PlaylistSortCriterion.name
      ? compareNatural(left.name, right.name)
      : result;
  return ascending ? ordered : -ordered;
}
