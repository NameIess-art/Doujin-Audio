import 'dart:collection';

import '../../../core/media/music_track.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/immutable_collections.dart';

enum WorkNameDisplay {
  workTitle,
  folderName;

  String resolve({String? workTitle, String? folderName}) {
    final title = workTitle?.trim() ?? '';
    final folder = folderName?.trim() ?? '';
    if (this == WorkNameDisplay.folderName && folder.isNotEmpty) return folder;
    return title.isNotEmpty ? title : folder;
  }
}

enum LibrarySortCriterion {
  name,
  voiceActor,
  releaseDate,
  userRating,
  addedAt,
  playbackTime,
}

abstract class LibraryNode {
  String get name;
  String get path;
}

class FolderNode extends LibraryNode {
  FolderNode(this.name, this.path, {this.depth = 0})
    : _children = <LibraryNode>[] {
    _childrenView = UnmodifiableListView<LibraryNode>(_children);
  }

  /// A filtered view shares source children without reparenting them.
  FolderNode.searchResult(FolderNode source, List<LibraryNode> children)
    : name = source.name,
      path = source.path,
      depth = source.depth,
      _children = List.unmodifiable(children) {
    _childrenView = _children;
  }

  @override
  final String name;

  @override
  final String path;
  late final String normalizedPath = PathMatcher.normalize(path);

  final int depth;
  final List<LibraryNode> _children;
  late final List<LibraryNode> _childrenView;
  FolderNode? _parent;
  List<MusicTrack>? _allTracksCache;
  MusicTrack? _firstTrackCache;
  int? _cachedTotalTrackCount;
  int? _cachedLeafFolderCount;
  Duration? _cachedTotalDuration;
  bool _trackDatesCached = false;
  DateTime? _earliestScannedAt;
  DateTime? _latestPlayedAt;

  bool get isModuleNode => depth == 0;
  List<LibraryNode> get children => _childrenView;

  List<MusicTrack> get allTracks {
    final cached = _allTracksCache;
    if (cached != null) {
      return cached;
    }

    final list = <MusicTrack>[];
    for (final child in _children) {
      if (child is TrackNode) {
        list.add(child.track);
      } else if (child is FolderNode) {
        list.addAll(child.allTracks);
      }
    }
    final snapshot = immutableList(list);
    _allTracksCache = snapshot;
    return snapshot;
  }

  MusicTrack? get firstTrack {
    final cached = _firstTrackCache;
    if (cached != null) {
      return cached;
    }

    for (final child in _children) {
      if (child is TrackNode) {
        _firstTrackCache = child.track;
        return child.track;
      }
      if (child is FolderNode) {
        final nested = child.firstTrack;
        if (nested != null) {
          _firstTrackCache = nested;
          return nested;
        }
      }
    }
    return null;
  }

  int get totalTrackCount {
    final cached = _cachedTotalTrackCount;
    if (cached != null) {
      return cached;
    }
    var count = 0;
    for (final child in _children) {
      if (child is TrackNode) count++;
      if (child is FolderNode) count += child.totalTrackCount;
    }
    return _cachedTotalTrackCount = count;
  }

  Duration get totalDuration {
    final cached = _cachedTotalDuration;
    if (cached != null) {
      return cached;
    }
    final duration = allTracks.fold<Duration>(
      Duration.zero,
      (sum, track) => sum + track.duration,
    );
    _cachedTotalDuration = duration;
    return duration;
  }

  DateTime? get earliestScannedAt {
    _cacheTrackDates();
    return _earliestScannedAt;
  }

  DateTime? get latestPlayedAt {
    _cacheTrackDates();
    return _latestPlayedAt;
  }

  void _cacheTrackDates() {
    if (_trackDatesCached) return;
    for (final track in allTracks) {
      final scannedAt = track.scannedAt;
      if (scannedAt != null &&
          (_earliestScannedAt == null ||
              scannedAt.isBefore(_earliestScannedAt!))) {
        _earliestScannedAt = scannedAt;
      }
      final playedAt = track.lastPlayedAt;
      if (playedAt != null &&
          (_latestPlayedAt == null || playedAt.isAfter(_latestPlayedAt!))) {
        _latestPlayedAt = playedAt;
      }
    }
    _trackDatesCached = true;
  }

  int get leafFolderCount {
    final cached = _cachedLeafFolderCount;
    if (cached != null) {
      return cached;
    }
    if (!_children.any((child) => child is FolderNode)) {
      return 1;
    }
    return _children.whereType<FolderNode>().fold<int>(
      0,
      (sum, child) => sum + child.leafFolderCount,
    );
  }

  void cacheTreeMetrics({
    required int totalTrackCount,
    required int leafFolderCount,
    required MusicTrack? firstTrack,
    Duration? totalDuration,
    List<MusicTrack>? allTracks,
    bool trackDatesCached = false,
    DateTime? earliestScannedAt,
    DateTime? latestPlayedAt,
  }) {
    _cachedTotalTrackCount = totalTrackCount;
    _cachedLeafFolderCount = leafFolderCount;
    _firstTrackCache = firstTrack;
    _cachedTotalDuration = totalDuration;
    _allTracksCache = allTracks == null ? null : immutableList(allTracks);
    _trackDatesCached = trackDatesCached;
    _earliestScannedAt = earliestScannedAt;
    _latestPlayedAt = latestPlayedAt;
  }

  void addChild(LibraryNode child) {
    _children.add(child);
    _attachChild(child);
    _invalidateMetrics();
  }

  void addChildren(Iterable<LibraryNode> children) {
    final additions = children.toList(growable: false);
    if (additions.isEmpty) return;
    _children.addAll(additions);
    for (final child in additions) {
      _attachChild(child);
    }
    _invalidateMetrics();
  }

  void sortChildren(int Function(LibraryNode a, LibraryNode b) compare) {
    _children.sort(compare);
    _invalidateMetrics();
  }

  void _attachChild(LibraryNode child) {
    if (child is FolderNode) child._parent = this;
  }

  void _invalidateMetrics() {
    _allTracksCache = null;
    _firstTrackCache = null;
    _cachedTotalTrackCount = null;
    _cachedLeafFolderCount = null;
    _cachedTotalDuration = null;
    _trackDatesCached = false;
    _earliestScannedAt = null;
    _latestPlayedAt = null;
    _parent?._invalidateMetrics();
  }
}

class TrackNode extends LibraryNode {
  TrackNode(this.track);

  final MusicTrack track;

  @override
  String get name => track.displayName;

  @override
  String get path => track.path;
}

class LibraryTreeSnapshot {
  LibraryTreeSnapshot({
    required List<LibraryNode> tree,
    required this.leafFolderCount,
  }) : tree = immutableList(tree);

  final List<LibraryNode> tree;
  final int leafFolderCount;
}
