import '../../../core/immutable_collections.dart';
import '../../../core/media/music_track.dart';

enum PlaybackQueueEntryKind { track, work }

typedef PlaybackQueueEntryPreview = ({
  String id,
  PlaybackQueueEntryKind kind,
  String title,
  int trackCount,
  MusicTrack? firstTrack,
});

class PlaybackQueueEntry {
  PlaybackQueueEntry({
    required this.id,
    required this.kind,
    required this.title,
    required List<MusicTrack> tracks,
    this.workRootPath,
  }) : tracks = immutableList(tracks);

  factory PlaybackQueueEntry.forTrack(MusicTrack track) => PlaybackQueueEntry(
    id: '',
    kind: PlaybackQueueEntryKind.track,
    title: track.displayName,
    tracks: [track],
  );

  final String id;
  final PlaybackQueueEntryKind kind;
  final String title;
  final List<MusicTrack> tracks;
  final String? workRootPath;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaybackQueueEntry &&
          id == other.id &&
          kind == other.kind &&
          title == other.title &&
          workRootPath == other.workRootPath &&
          _listEquals(tracks, other.tracks);

  @override
  int get hashCode =>
      Object.hash(id, kind, title, workRootPath, Object.hashAll(tracks));

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'kind': kind.name,
    'title': title,
    'workRootPath': workRootPath,
    'tracks': tracks.map((track) => track.toJson()).toList(growable: false),
  };

  factory PlaybackQueueEntry.fromJson(Map<String, dynamic> json) {
    return PlaybackQueueEntry(
      id: json['id'] as String,
      kind: PlaybackQueueEntryKind.values.firstWhere(
        (kind) => kind.name == json['kind'],
        orElse: () => PlaybackQueueEntryKind.track,
      ),
      title: json['title'] as String? ?? '',
      workRootPath: json['workRootPath'] as String?,
      tracks: (json['tracks'] as List<dynamic>? ?? const <dynamic>[])
          .whereType<Map<String, dynamic>>()
          .map(MusicTrack.fromJson)
          .toList(growable: false),
    );
  }
}

class PlaybackQueueDefinition {
  PlaybackQueueDefinition({
    required this.name,
    required List<PlaybackQueueEntry> entries,
    this.colorValue,
    int? storedEntryCount,
    int? storedTrackCount,
  }) : entries = immutableList(entries),
       _storedEntryCount = storedEntryCount,
       _storedTrackCount = storedTrackCount;

  final String name;
  final int? colorValue;
  final List<PlaybackQueueEntry> entries;
  final int? _storedEntryCount;
  final int? _storedTrackCount;

  int get entryCount => _storedEntryCount ?? entries.length;
  int get trackCount => _storedTrackCount ?? (_trackEnds.lastOrNull ?? 0);
  bool get hasTracks => _storedTrackCount != null
      ? _storedTrackCount > 0
      : entries.any((entry) => entry.tracks.isNotEmpty);

  late final List<int> _trackEnds = () {
    var offset = 0;
    return [for (final entry in entries) offset += entry.tracks.length];
  }();

  ({PlaybackQueueEntry entry, int offset})? locationAt(int index) {
    if (index < 0 || index >= (_trackEnds.lastOrNull ?? 0)) return null;
    var low = 0;
    var high = _trackEnds.length - 1;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_trackEnds[middle] <= index) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return (
      entry: entries[low],
      offset: index - (low == 0 ? 0 : _trackEnds[low - 1]),
    );
  }

  MusicTrack? trackAt(int index) {
    final location = locationAt(index);
    return location?.entry.tracks[location.offset];
  }

  late final List<MusicTrack> expandedTracks = immutableList(
    entries.expand((entry) => entry.tracks),
  );

  late final int contentSignature = Object.hash(
    name,
    Object.hashAll(
      entries.map(
        (entry) => Object.hash(
          entry.id,
          entry.kind,
          entry.title,
          entry.workRootPath,
          Object.hashAll(entry.tracks.map((track) => track.path)),
        ),
      ),
    ),
  );

  PlaybackQueueDefinition copyWith({
    String? name,
    int? colorValue,
    bool clearColor = false,
    List<PlaybackQueueEntry>? entries,
  }) {
    return PlaybackQueueDefinition(
      name: name ?? this.name,
      colorValue: clearColor ? null : (colorValue ?? this.colorValue),
      entries: entries ?? this.entries,
      storedEntryCount: entries == null ? _storedEntryCount : null,
      storedTrackCount: entries == null ? _storedTrackCount : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlaybackQueueDefinition &&
          name == other.name &&
          colorValue == other.colorValue &&
          entryCount == other.entryCount &&
          trackCount == other.trackCount &&
          _listEquals(entries, other.entries);

  @override
  int get hashCode => Object.hash(
    name,
    colorValue,
    entryCount,
    trackCount,
    Object.hashAll(entries),
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'colorValue': colorValue,
    'entries': entries.map((entry) => entry.toJson()).toList(growable: false),
  };

  factory PlaybackQueueDefinition.fromJson(Map<String, dynamic> json) {
    return PlaybackQueueDefinition(
      name: json['name'] as String? ?? '',
      colorValue: (json['colorValue'] as num?)?.toInt(),
      entries: (json['entries'] as List<dynamic>? ?? const <dynamic>[])
          .whereType<Map<String, dynamic>>()
          .map(PlaybackQueueEntry.fromJson)
          .toList(growable: false),
    );
  }
}

bool _listEquals<T>(List<T> first, List<T> second) {
  if (identical(first, second)) return true;
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    if (first[index] != second[index]) return false;
  }
  return true;
}
