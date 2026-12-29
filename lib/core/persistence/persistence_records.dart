import '../media/music_track.dart';

final class LibraryWorkEntryRecord {
  const LibraryWorkEntryRecord({
    required this.sourcePath,
    required this.relativePath,
    required this.parentPath,
    required this.name,
    required this.kind,
    this.sizeBytes,
    this.modifiedAtMs,
    this.sortOrder = 0,
    this.thumbnailPath,
    this.displayPath,
    this.durationMs = 0,
  });
  final String sourcePath;
  final String relativePath;
  final String parentPath;
  final String name;
  final String kind;
  final int? sizeBytes;
  final int? modifiedAtMs;
  final int sortOrder;
  final String? thumbnailPath;
  final String? displayPath;
  final int durationMs;
}

final class LibraryWorkIndexRecord {
  LibraryWorkIndexRecord({
    required this.targetType,
    required this.targetPath,
    required this.sourceRoot,
    required this.title,
    required this.trackCount,
    required this.durationMs,
    required this.hasSubtitle,
    required this.sourceFingerprint,
    this.coverPath,
    this.thumbnailPath,
    this.preparationVersion = 1,
    this.generation = 0,
    this.entries = const [],
    this.detail,
    this.firstTrack,
    this.addedAtMs,
    this.lastPlayedAtMs,
  });
  final String targetType;
  final String targetPath;
  final String sourceRoot;
  final String title;
  final int trackCount;
  final int durationMs;
  final bool hasSubtitle;
  final String sourceFingerprint;
  final String? coverPath;
  final String? thumbnailPath;
  final int preparationVersion;
  final int generation;
  final List<LibraryWorkEntryRecord> entries;
  final AudioDetailRecord? detail;
  final MusicTrack? firstTrack;
  final int? addedAtMs;
  final int? lastPlayedAtMs;
}

final class ListeningWorkRecord {
  const ListeningWorkRecord({
    required this.workKey,
    required this.track,
    required this.milliseconds,
    required this.lastPlayedAtMs,
  });
  final String workKey;
  final MusicTrack track;
  final int milliseconds;
  final int lastPlayedAtMs;
}

final class ListeningDayRecord {
  const ListeningDayRecord({
    required this.date,
    required this.totalMs,
    required this.works,
  });
  final String date;
  final int totalMs;
  final List<ListeningWorkRecord> works;
}

final class AudioEffectsRecord {
  AudioEffectsRecord({
    this.skipSilenceEnabled = false,
    this.noiseReductionEnabled = false,
    this.volumeNormalizationEnabled = false,
    this.eqEnabled = false,
    this.eqPresetId,
    Map<int, double> eqBandLevels = const <int, double>{},
    this.panning = 0,
    this.frontBack = 0,
    this.pitch = 1.0,
    this.stereoWidth = 1.0,
    this.peakLimiterEnabled = false,
    this.autoOrbitEnabled = false,
    this.autoOrbitSpeed = 1.0,
  }) : eqBandLevels = Map<int, double>.unmodifiable(eqBandLevels);

  final bool skipSilenceEnabled;
  final bool noiseReductionEnabled;
  final bool volumeNormalizationEnabled;
  final bool eqEnabled;
  final String? eqPresetId;
  final Map<int, double> eqBandLevels;
  final double panning;
  final double frontBack;
  final double pitch;
  final double stereoWidth;
  final bool peakLimiterEnabled;
  final bool autoOrbitEnabled;
  final double autoOrbitSpeed;
}

final class PlaybackQueueEntryRecord {
  PlaybackQueueEntryRecord({
    required this.id,
    required this.kind,
    required this.title,
    required List<MusicTrack> tracks,
    this.workRootPath,
  }) : tracks = List<MusicTrack>.unmodifiable(tracks);

  final String id;
  final String kind;
  final String title;
  final List<MusicTrack> tracks;
  final String? workRootPath;
}

final class PlaybackQueueRecord {
  PlaybackQueueRecord({
    required this.name,
    required List<PlaybackQueueEntryRecord> entries,
    this.colorValue,
  }) : entries = List<PlaybackQueueEntryRecord>.unmodifiable(entries);

  final String name;
  final int? colorValue;
  final List<PlaybackQueueEntryRecord> entries;
}

typedef PlaybackQueueEntryPreviewRecord = ({
  String id,
  String kind,
  String title,
  int trackCount,
  MusicTrack? firstTrack,
});

typedef PlaybackQueueDeltaRecord = ({
  ({String name, int? colorValue, int entryCount, int trackCount})? header,
  List<String> deleted,
  List<({PlaybackQueueEntryRecord entry, int position, bool writeTracks})>
  upserted,
  Map<String, int> moved,
  bool replaceCustomTracks,
  List<MusicTrack>? customTracks,
});

final class PlaybackSessionRecord {
  PlaybackSessionRecord({
    required this.id,
    required this.trackPath,
    this.isTemporary = false,
    required this.loopModeIndex,
    required this.volume,
    this.speed = 1,
    required this.positionMs,
    required this.durationMs,
    required List<MusicTrack>? customQueueTracks,
    this.playbackQueue,
    this.currentQueueIndex = 0,
    required this.channelSwapEnabled,
    AudioEffectsRecord? audioEffects,
    required this.sortOrder,
    this.createdAtMs,
    this.updatedAtMs,
    this.lastPlayedAtMs,
  }) : customQueueTracks = customQueueTracks == null
           ? null
           : List<MusicTrack>.unmodifiable(customQueueTracks),
       audioEffects = audioEffects ?? AudioEffectsRecord();

  final String id;
  final String trackPath;
  final bool isTemporary;
  final int loopModeIndex;
  final double volume;
  final double speed;
  final int positionMs;
  final int durationMs;
  final List<MusicTrack>? customQueueTracks;
  final PlaybackQueueRecord? playbackQueue;
  final int currentQueueIndex;
  final bool channelSwapEnabled;
  final AudioEffectsRecord audioEffects;
  final int sortOrder;
  final int? createdAtMs;
  final int? updatedAtMs;
  final int? lastPlayedAtMs;
}

final class LibraryEntryRecord {
  const LibraryEntryRecord({
    required this.libraryPath,
    required this.path,
    required this.kind,
    required this.state,
    this.parentPath,
    this.displayName = '',
    this.groupKey = '',
    this.groupTitle = '',
    this.groupSubtitle = '',
    this.isSingle = false,
    this.isVideo = false,
    this.scannedAt,
    this.fileSizeBytes,
    this.modifiedAt,
  });

  final String libraryPath;
  final String path;
  final String kind;
  final String state;
  final String? parentPath;
  final String displayName;
  final String groupKey;
  final String groupTitle;
  final String groupSubtitle;
  final bool isSingle;
  final bool isVideo;
  final DateTime? scannedAt;
  final int? fileSizeBytes;
  final DateTime? modifiedAt;
}

final class AudioDetailRecord {
  AudioDetailRecord({
    required this.targetType,
    required this.targetPath,
    required this.rjCode,
    required this.workTitle,
    required this.circleName,
    required List<String> voiceActors,
    required List<String> tags,
    this.cardCoverPath,
    required this.cardCoverSelected,
    this.releaseDate,
    this.duration,
    this.salesCount,
    this.rating,
    this.listenStatus,
    this.userRating,
    this.reviewText = '',
    this.reviewUpdatedAt,
    this.createdAt,
    this.updatedAt,
  }) : voiceActors = List<String>.unmodifiable(voiceActors),
       tags = List<String>.unmodifiable(tags);

  final String targetType;
  final String targetPath;
  final String rjCode;
  final String workTitle;
  final String circleName;
  final List<String> voiceActors;
  final List<String> tags;
  final String? cardCoverPath;
  final bool cardCoverSelected;
  final DateTime? releaseDate;
  final Duration? duration;
  final int? salesCount;
  final double? rating;
  final String? listenStatus;
  final int? userRating;
  final String reviewText;
  final DateTime? reviewUpdatedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
}

final class AsmrWorkRecord {
  AsmrWorkRecord({
    required this.id,
    String? workKey,
    this.resourcesJson,
    required this.title,
    required this.circleName,
    required this.sourceId,
    required this.sourceType,
    required this.sourceUrl,
    required this.coverUrl,
    required this.thumbnailUrl,
    required this.mainCoverUrl,
    required this.releaseDate,
    required this.createDate,
    required this.duration,
    required this.dlCount,
    required this.reviewCount,
    required this.rating,
    required List<String> voiceActors,
    required List<String> tags,
    required this.hasSubtitle,
    required this.isFavorite,
    this.listenStatus,
    this.userRating,
    this.reviewText = '',
    this.reviewUpdatedAt,
  }) : workKey = workKey ?? asmrLegacyWorkKey(sourceId, id),
       voiceActors = List<String>.unmodifiable(voiceActors),
       tags = List<String>.unmodifiable(tags);

  final int id;
  final String workKey;
  final String? resourcesJson;
  final String title;
  final String circleName;
  final String sourceId;
  final String sourceType;
  final String sourceUrl;
  final String coverUrl;
  final String thumbnailUrl;
  final String mainCoverUrl;
  final DateTime? releaseDate;
  final DateTime? createDate;
  final Duration duration;
  final int dlCount;
  final int reviewCount;
  final double rating;
  final List<String> voiceActors;
  final List<String> tags;
  final bool hasSubtitle;
  final bool isFavorite;
  final String? listenStatus;
  final int? userRating;
  final String reviewText;
  final DateTime? reviewUpdatedAt;
}

final class AsmrSyncOperationRecord {
  const AsmrSyncOperationRecord({
    required this.type,
    required this.workId,
    required this.sourceId,
    required this.createdAt,
    required this.retryCount,
    this.progress,
    this.userRating,
    this.reviewText,
    this.hasReviewPayload = false,
  });

  final String type;
  final int workId;
  final String sourceId;
  final DateTime createdAt;
  final int retryCount;
  final String? progress;
  final int? userRating;
  final String? reviewText;
  final bool hasReviewPayload;
}

final class TimeSegmentLabelRecord {
  const TimeSegmentLabelRecord({
    required this.id,
    required this.trackKey,
    required this.name,
    required this.startMs,
    required this.endMs,
    required this.colorValue,
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  final String id;
  final String trackKey;
  final String name;
  final int startMs;
  final int endMs;
  final int colorValue;
  final int createdAtMs;
  final int updatedAtMs;

  Map<String, Object?> toRow() => <String, Object?>{
    'id': id,
    'track_key': trackKey,
    'name': name,
    'start_ms': startMs,
    'end_ms': endMs,
    'color_value': colorValue,
    'created_at_ms': createdAtMs,
    'updated_at_ms': updatedAtMs,
  };

  factory TimeSegmentLabelRecord.fromRow(Map<String, Object?> row) {
    return TimeSegmentLabelRecord(
      id: row['id'] as String,
      trackKey: row['track_key'] as String,
      name: row['name'] as String,
      startMs: (row['start_ms'] as num).toInt(),
      endMs: (row['end_ms'] as num).toInt(),
      colorValue: (row['color_value'] as num).toInt(),
      createdAtMs: (row['created_at_ms'] as num).toInt(),
      updatedAtMs: (row['updated_at_ms'] as num).toInt(),
    );
  }
}

/// Identity conversion for pre-online-library database records.
String asmrLegacyWorkKey(String sourceId, int id) {
  final code = sourceId.trim().toUpperCase();
  final match = RegExp(r'^(RJ|UND|UN)[-_ ]?(\d+)$').firstMatch(code);
  if (match != null) {
    final digits = match[1] == 'RJ' ? match[2]!.padLeft(6, '0') : match[2]!;
    return 'code:${match[1]}$digits';
  }
  final dmm = RegExp(r'^D_(\d+)$').firstMatch(code);
  return dmm == null ? 'source:asmrOne:$id' : 'code:UND${dmm[1]}';
}
