import '../../../core/media/audio_detail.dart';
import '../../../core/media/music_track.dart';

const int libraryWorkPreparationVersion = 2;

enum LibraryWorkEntryKind { folder, audio, video, text, image }

final class LibraryWorkEntry {
  const LibraryWorkEntry({
    required this.sourcePath,
    required this.relativePath,
    required this.parentPath,
    required this.name,
    required this.kind,
    this.sizeBytes,
    this.modifiedAtMs,
    this.thumbnailPath,
    this.displayPath,
    this.durationMs = 0,
    this.sortOrder = 0,
  });

  final String sourcePath;
  final String relativePath;
  final String parentPath;
  final String name;
  final LibraryWorkEntryKind kind;
  final int? sizeBytes;
  final int? modifiedAtMs;
  final String? thumbnailPath;
  final String? displayPath;
  final int durationMs;
  final int sortOrder;
}

/// A prepared local work. [detail] is a read-only projection of audio_details.
final class LibraryWorkRecord {
  LibraryWorkRecord({
    required this.target,
    required this.sourceRoot,
    required this.title,
    required this.trackCount,
    required this.durationMs,
    required this.hasSubtitle,
    required this.sourceFingerprint,
    this.coverPath,
    this.thumbnailPath,
    this.preparationVersion = libraryWorkPreparationVersion,
    this.generation = 0,
    List<LibraryWorkEntry> entries = const [],
    this.detail,
    this.firstTrack,
    this.addedAtMs,
    this.lastPlayedAtMs,
  }) : entries = List.unmodifiable(entries);

  final AudioDetailTarget target;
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
  final List<LibraryWorkEntry> entries;
  final AudioDetail? detail;
  final MusicTrack? firstTrack;
  final int? addedAtMs;
  final int? lastPlayedAtMs;

  LibraryWorkRecord copyWith({
    AudioDetailTarget? target,
    String? sourceRoot,
    String? title,
    int? trackCount,
    int? durationMs,
    bool? hasSubtitle,
    String? sourceFingerprint,
    ({String? coverPath, String? thumbnailPath})? artwork,
    int? preparationVersion,
    int? generation,
    List<LibraryWorkEntry>? entries,
    AudioDetail? detail,
    MusicTrack? firstTrack,
    int? addedAtMs,
    int? lastPlayedAtMs,
  }) => LibraryWorkRecord(
    target: target ?? this.target,
    sourceRoot: sourceRoot ?? this.sourceRoot,
    title: title ?? this.title,
    trackCount: trackCount ?? this.trackCount,
    durationMs: durationMs ?? this.durationMs,
    hasSubtitle: hasSubtitle ?? this.hasSubtitle,
    sourceFingerprint: sourceFingerprint ?? this.sourceFingerprint,
    coverPath: artwork == null ? coverPath : artwork.coverPath,
    thumbnailPath: artwork == null ? thumbnailPath : artwork.thumbnailPath,
    preparationVersion: preparationVersion ?? this.preparationVersion,
    generation: generation ?? this.generation,
    entries: entries ?? this.entries,
    detail: detail ?? this.detail,
    firstTrack: firstTrack ?? this.firstTrack,
    addedAtMs: addedAtMs ?? this.addedAtMs,
    lastPlayedAtMs: lastPlayedAtMs ?? this.lastPlayedAtMs,
  );
}
