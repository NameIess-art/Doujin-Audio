import 'dart:isolate';

import 'package:path/path.dart' as path;
import '../../../core/media/music_track.dart';
import '../../../core/media/natural_sort.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/path_display.dart';
import '../application/library_state_models.dart' show LibraryExclusionMatcher;
import '../domain/library_entry.dart';

// Only immutable models and disk snapshots cross the isolate boundary. Never
// capture a facade, provider container or Widget State in the worker closure.
class LibraryEditTreeRequest {
  const LibraryEditTreeRequest({
    required this.libraryPath,
    required this.tracks,
    required this.diskTrackPaths,
    required this.diskTrackPathSet,
    required this.diskTrackParents,
    required this.liveFolders,
    required this.authoritative,
    required this.excludedTracks,
    required this.excludedFolders,
    required this.entries,
    required this.childFolders,
    required this.restoringFolders,
  });

  final String libraryPath;
  final List<MusicTrack> tracks;
  final List<String> diskTrackPaths;
  final Set<String> diskTrackPathSet;
  final Map<String, String> diskTrackParents;
  final Set<String> liveFolders;
  final bool authoritative;
  final List<String> excludedTracks;
  final List<String> excludedFolders;
  final List<LibraryEntry> entries;
  final List<String> childFolders;
  final List<LibraryEditFolderTreeNode> restoringFolders;

  Future<LibraryEditTreeSnapshot> project() {
    if (tracks.length + diskTrackPaths.length + entries.length < 512) {
      return Future.value(_projectLibraryEditTree(this));
    }
    return Isolate.run(() => _projectLibraryEditTree(this));
  }
}

class LibraryEditTreeSnapshot {
  const LibraryEditTreeSnapshot(
    this.libraryPath,
    this.nodes,
    this.searchText, {
    this.includedCounts = const {},
    Set<String> excluded = const {},
  }) : _excluded = excluded;

  final String libraryPath;
  final List<LibraryEditTreeNode> nodes;
  final Map<String, String> searchText;

  final Map<String, int> includedCounts;
  final Set<String> _excluded;

  Future<List<LibraryEditTreeNode>> filter(String query) async =>
      (await visibleTree(query)).nodes;

  Future<({List<LibraryEditTreeNode> nodes, Map<String, int> counts})>
  visibleTree(String query) {
    if (query.isEmpty) {
      return Future.value((nodes: nodes, counts: includedCounts));
    }
    if (searchText.length < 512) return Future.value(_filter(query));
    return Isolate.run(() => _filter(query));
  }

  ({List<LibraryEditTreeNode> nodes, Map<String, int> counts}) _filter(
    String query,
  ) {
    final projection = LibraryEditTreeProjection(libraryPath);
    final filtered = projection.filterEditTree(
      nodes,
      query,
      (track, normalizedQuery) =>
          (searchText[track] ?? '').contains(normalizedQuery),
    );
    return (
      nodes: filtered,
      counts: projection.includedTrackCounts(
        filtered,
        (track) => !_excluded.contains(track),
      ),
    );
  }
}

LibraryEditTreeSnapshot _projectLibraryEditTree(
  LibraryEditTreeRequest request,
) {
  final projection = LibraryEditTreeProjection(request.libraryPath);
  final diskTrackKeys = request.diskTrackPathSet
      .map(PathMatcher.equivalenceKey)
      .toSet();
  final diskTrackParentsByKey = <String, String>{
    for (final entry in request.diskTrackParents.entries)
      PathMatcher.equivalenceKey(entry.key): entry.value,
  };
  final liveFolderKeys = request.liveFolders
      .map(PathMatcher.equivalenceKey)
      .toSet();
  bool trackExists(String track) =>
      !request.authoritative ||
      diskTrackKeys.contains(PathMatcher.equivalenceKey(track));
  bool belongs(String track) =>
      diskTrackParentsByKey.containsKey(PathMatcher.equivalenceKey(track)) ||
      PathMatcher.isWithinOrEqual(track, request.libraryPath);
  bool folderExists(String folder) =>
      !request.authoritative ||
      PathMatcher.equalsNormalized(folder, request.libraryPath) ||
      liveFolderKeys.contains(PathMatcher.equivalenceKey(folder));
  final entries = request.entries
      .where(
        (entry) => entry.isFolder
            ? folderExists(projection.folderPathForLibraryChild(entry.path))
            : trackExists(entry.path),
      )
      .toList(growable: false);
  final tracksByPath = <String, MusicTrack>{};
  final pathsByKey = <String, String>{};
  for (final track in request.tracks) {
    if (!belongs(track.path) || !trackExists(track.path)) continue;
    final normalized = PathMatcher.normalize(track.path);
    final key = PathMatcher.equivalenceKey(normalized);
    pathsByKey.putIfAbsent(key, () => normalized);
    tracksByPath[key] = track;
  }
  for (final track in <String>[
    for (final entry in entries)
      if (entry.isTrack) entry.path,
    ...request.diskTrackPaths,
    ...request.excludedTracks.where(trackExists),
  ]) {
    if (!belongs(track)) continue;
    final normalized = PathMatcher.normalize(track);
    pathsByKey.putIfAbsent(
      PathMatcher.equivalenceKey(normalized),
      () => normalized,
    );
  }
  final persistentFoldersByKey = <String, String>{};
  for (final folder in [
    ...request.childFolders,
    ...request.excludedFolders,
  ]) {
    final childFolder = projection.folderPathForLibraryChild(folder);
    if (folderExists(childFolder)) {
      persistentFoldersByKey.putIfAbsent(
        PathMatcher.equivalenceKey(childFolder),
        () => childFolder,
      );
    }
  }
  for (final entry in entries) {
    if (!entry.isFolder) continue;
    final childFolder = projection.folderPathForLibraryChild(entry.path);
    persistentFoldersByKey.putIfAbsent(
      PathMatcher.equivalenceKey(childFolder),
      () => childFolder,
    );
  }
  final nodes = projection.buildEditTree(
    pathsByKey.values.toList(growable: false),
    persistentFoldersByKey.values.toList(growable: false),
    request.restoringFolders
        .where((node) => folderExists(node.folderPath))
        .toList(growable: false),
    trackParentPaths: {
      for (final entry in entries)
        if (entry.isTrack)
          PathMatcher.normalize(entry.path):
              entry.parentPath ?? request.libraryPath,
      ...request.diskTrackParents,
    },
  );
  final searchText = <String, String>{};
  final exclusions = LibraryExclusionMatcher(
    libraryPath: request.libraryPath,
    excludedTrackPaths: request.excludedTracks,
    excludedFolderPaths: request.excludedFolders,
  );
  final excluded = <String>{};
  final counts = <String, int>{};
  final safParents =
      PathMatcher.isContentUri(request.libraryPath) &&
          exclusions.hasExcludedFolders
      ? {
          for (final entry in entries)
            if (entry.isTrack)
              PathMatcher.equivalenceKey(entry.path): entry.parentPath,
        }
      : const <String, String?>{};
  int index(List<LibraryEditTreeNode> nodes) {
    var count = 0;
    for (final node in nodes) {
      if (node is LibraryEditFolderTreeNode) {
        final total = index(node.children);
        counts[node.folderPath] = total;
        count += total;
      } else {
        final key = PathMatcher.equivalenceKey(node.pathValue);
        final track = tracksByPath[key];
        if (exclusions.hasExclusions &&
            exclusions.isTrackPathExcluded(
              node.pathValue,
              parentPath: diskTrackParentsByKey[key] ?? safParents[key],
            )) {
          excluded.add(node.pathValue);
        } else {
          count++;
        }
        searchText[node.pathValue] = <String>[
          path.basenameWithoutExtension(node.pathValue),
          node.pathValue,
          if (track != null) ...[
            track.displayName,
            track.groupTitle,
            track.groupSubtitle,
          ],
        ].join('\u0000').toLowerCase();
      }
    }
    return count;
  }

  index(nodes);
  return LibraryEditTreeSnapshot(
    request.libraryPath,
    nodes,
    searchText,
    includedCounts: counts,
    excluded: excluded,
  );
}

abstract class LibraryEditTreeNode {
  String get name;
  String get pathValue;
}

class LibraryEditFolderTreeNode extends LibraryEditTreeNode {
  LibraryEditFolderTreeNode({
    required this.folderPath,
    required this.depth,
    List<LibraryEditTreeNode>? children,
  }) : name = PathDisplay.folderName(folderPath),
       children = children ?? <LibraryEditTreeNode>[];

  final String folderPath;
  final int depth;
  @override
  final String name;
  final List<LibraryEditTreeNode> children;

  @override
  String get pathValue => folderPath;
}

class LibraryEditTrackTreeNode extends LibraryEditTreeNode {
  LibraryEditTrackTreeNode(this.trackPath)
    : name = PathDisplay.fileName(trackPath, withoutExtension: true);

  final String trackPath;

  @override
  final String name;

  @override
  String get pathValue => trackPath;
}

class LibraryEditTreeProjection {
  const LibraryEditTreeProjection(this.libraryPath);
  final String libraryPath;

  static final RegExp _leadingSlashPattern = RegExp(r'^/+');
  static final RegExp _trailingSlashPattern = RegExp(r'/+$');
  static final RegExp _pathSeparatorPattern = RegExp(r'[\\/]+');

  Map<String, int> includedTrackCounts(
    List<LibraryEditTreeNode> nodes,
    bool Function(String) isTrackIncluded,
  ) {
    final counts = <String, int>{};
    int count(LibraryEditTreeNode node) {
      if (node is LibraryEditTrackTreeNode) {
        return isTrackIncluded(node.trackPath) ? 1 : 0;
      }
      final folder = node as LibraryEditFolderTreeNode;
      final included = folder.children.fold<int>(
        0,
        (total, child) => total + count(child),
      );
      counts[folder.folderPath] = included;
      return included;
    }

    for (final node in nodes) {
      count(node);
    }
    return counts;
  }

  List<LibraryEditTreeNode> buildEditTree(
    List<String> trackPaths,
    List<String> persistentFolderPaths,
    List<LibraryEditFolderTreeNode> restoringFolderSnapshots, {
    Map<String, String> trackParentPaths = const <String, String>{},
  }) {
    final rootPath = PathMatcher.normalize(libraryPath);
    final folderByKey = <String, LibraryEditFolderTreeNode>{};
    final roots = <LibraryEditTreeNode>[];
    final insertedTrackKeys = <String>{};
    final trackParentsByKey = <String, String>{
      for (final entry in trackParentPaths.entries)
        PathMatcher.equivalenceKey(entry.key): entry.value,
    };

    LibraryEditFolderTreeNode? ensureFolder(String folderPath) {
      final normalizedFolderPath = PathMatcher.normalize(folderPath);
      if (PathMatcher.equalsNormalized(normalizedFolderPath, rootPath) ||
          !PathMatcher.isWithinOrEqual(normalizedFolderPath, rootPath)) {
        return null;
      }

      final folderKey = PathMatcher.equivalenceKey(normalizedFolderPath);
      final existing = folderByKey[folderKey];
      if (existing != null) return existing;

      final parentPath = parentFolderPath(normalizedFolderPath, rootPath);
      final parent = parentPath == null ? null : ensureFolder(parentPath);
      final folder = LibraryEditFolderTreeNode(
        folderPath: normalizedFolderPath,
        depth: relativeFolderDepth(normalizedFolderPath),
      );
      folderByKey[folderKey] = folder;
      if (parent == null) {
        roots.add(folder);
      } else {
        parent.children.add(folder);
      }
      return folder;
    }

    void addTrackNode(String trackPath, {String? snapshotParent}) {
      final normalizedTrackPath = PathMatcher.normalize(trackPath);
      if (PathMatcher.isContentUri(rootPath) &&
          PathMatcher.contentPathSegmentAfter(normalizedTrackPath, 'tree') !=
              null &&
          !PathMatcher.hasSameContentTree(normalizedTrackPath, rootPath)) {
        return;
      }
      final trackKey = PathMatcher.equivalenceKey(normalizedTrackPath);
      final confirmedParent = trackParentsByKey[trackKey] ?? snapshotParent;
      final hasConfirmedParent =
          confirmedParent != null &&
          PathMatcher.hasSameContentTree(normalizedTrackPath, rootPath) &&
          PathMatcher.isWithinOrEqual(confirmedParent, rootPath);
      if ((!PathMatcher.isWithinOrEqual(normalizedTrackPath, libraryPath) &&
              !hasConfirmedParent) ||
          !insertedTrackKeys.add(trackKey)) {
        return;
      }
      final trackNode = LibraryEditTrackTreeNode(normalizedTrackPath);
      final folderPath = hasConfirmedParent
          ? confirmedParent
          : folderPathForTrack(normalizedTrackPath);
      final folder = folderPath == null ? null : ensureFolder(folderPath);
      if (folder == null) {
        roots.add(trackNode);
      } else {
        folder.children.add(trackNode);
      }
    }

    void mergeFolderSnapshot(LibraryEditFolderTreeNode snapshot) {
      final folder = ensureFolder(snapshot.folderPath);
      if (folder == null) return;
      for (final child in snapshot.children) {
        if (child is LibraryEditFolderTreeNode) {
          mergeFolderSnapshot(child);
        } else if (child is LibraryEditTrackTreeNode) {
          addTrackNode(child.trackPath, snapshotParent: snapshot.folderPath);
        }
      }
    }

    for (final folderPath in persistentFolderPaths) {
      ensureFolder(folderPath);
    }
    for (final snapshot in restoringFolderSnapshots) {
      mergeFolderSnapshot(snapshot);
    }

    for (final trackPath in trackPaths) {
      addTrackNode(trackPath);
    }

    _sortEditTree(roots);
    return roots;
  }

  String? parentFolderPath(String folderPath, String rootPath) {
    final normalizedFolderPath = PathMatcher.normalize(folderPath);
    if (PathMatcher.equalsNormalized(normalizedFolderPath, rootPath)) {
      return null;
    }

    if (PathMatcher.isContentUri(normalizedFolderPath)) {
      final markerIndex = normalizedFolderPath.indexOf('::');
      if (markerIndex >= 0) {
        final base = normalizedFolderPath.substring(0, markerIndex);
        final relative = normalizedFolderPath
            .substring(markerIndex + 2)
            .replaceAll('\\', '/')
            .replaceFirst(_leadingSlashPattern, '')
            .replaceFirst(_trailingSlashPattern, '');
        final parentRelative = path.posix.dirname(relative);
        if (parentRelative == '.' || parentRelative.isEmpty) {
          return base;
        }
        return '$base::$parentRelative';
      }
    }

    return path.dirname(normalizedFolderPath);
  }

  int relativeFolderDepth(String folderPath) {
    final relative = PathMatcher.relativeWithin(
      PathMatcher.normalize(folderPath),
      PathMatcher.normalize(libraryPath),
    );
    if (relative == null || relative.isEmpty) {
      return 0;
    }
    return relative
            .split(_pathSeparatorPattern)
            .where((segment) => segment.isNotEmpty)
            .length -
        1;
  }

  String? folderPathForTrack(String trackPath) {
    final normalizedTrackPath = PathMatcher.normalize(trackPath);
    final rootPath = PathMatcher.normalize(libraryPath);
    final relativeTrackPath = PathMatcher.relativeWithin(
      normalizedTrackPath,
      rootPath,
    );
    if (relativeTrackPath == null || relativeTrackPath.isEmpty) {
      final parentPath = path.dirname(normalizedTrackPath);
      if (parentPath == '.' ||
          parentPath.isEmpty ||
          PathMatcher.equalsNormalized(parentPath, rootPath)) {
        return null;
      }
      return parentPath;
    }

    final normalizedRelativeTrackPath = relativeTrackPath.replaceAll('\\', '/');
    final relativeFolderPath = path.posix.dirname(normalizedRelativeTrackPath);
    if (relativeFolderPath == '.' || relativeFolderPath.isEmpty) {
      return null;
    }
    if (PathMatcher.isContentUri(rootPath)) {
      return '$rootPath::$relativeFolderPath';
    }
    return path.normalize(path.join(rootPath, relativeFolderPath));
  }

  String folderPathForLibraryChild(String folderPath) {
    final normalizedFolderPath = PathMatcher.normalize(folderPath);
    final rootPath = PathMatcher.normalize(libraryPath);
    if (!PathMatcher.isContentUri(rootPath)) {
      return normalizedFolderPath;
    }

    final relativeFolderPath = PathMatcher.relativeWithin(
      normalizedFolderPath,
      rootPath,
    );
    if (relativeFolderPath == null || relativeFolderPath.isEmpty) {
      return normalizedFolderPath;
    }
    return '$rootPath::${relativeFolderPath.replaceAll('\\', '/')}';
  }

  void _sortEditTree(List<LibraryEditTreeNode> nodes) {
    nodes.sort((a, b) {
      if (a is LibraryEditFolderTreeNode && b is LibraryEditTrackTreeNode) {
        return -1;
      }
      if (a is LibraryEditTrackTreeNode && b is LibraryEditFolderTreeNode) {
        return 1;
      }
      return compareNatural(a.name, b.name);
    });
    for (final node in nodes) {
      if (node is LibraryEditFolderTreeNode) {
        _sortEditTree(node.children);
      }
    }
  }

  List<LibraryEditTreeNode> filterEditTree(
    List<LibraryEditTreeNode> nodes,
    String query,
    bool Function(String, String) matchesQuery,
  ) {
    if (query.isEmpty) return nodes;
    final normalizedQuery = query.toLowerCase();
    final result = <LibraryEditTreeNode>[];

    for (final node in nodes) {
      if (node is LibraryEditFolderTreeNode) {
        final filteredChildren = filterEditTree(
          node.children,
          query,
          matchesQuery,
        );
        if (filteredChildren.isEmpty) continue;
        result.add(
          LibraryEditFolderTreeNode(
            folderPath: node.folderPath,
            depth: node.depth,
            children: filteredChildren,
          ),
        );
      } else if (node is LibraryEditTrackTreeNode &&
          matchesQuery(node.trackPath, normalizedQuery)) {
        result.add(node);
      }
    }

    return result;
  }
}
