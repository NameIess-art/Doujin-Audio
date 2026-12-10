import 'package:flutter/foundation.dart';

import '../../../core/media/music_track.dart';
import '../domain/library_node.dart';
import '../domain/library_work_index.dart';

Future<List<LibraryNode>> prepareIndexedLibraryTree(
  List<LibraryWorkRecord> works, {
  Map<String, MusicTrack> tracks = const {},
  Map<String, List<String>> trackTagsByPath = const {},
}) => compute(_buildIndexedLibraryTree, (works, tracks, trackTagsByPath));

List<LibraryNode> _buildIndexedLibraryTree(
  (
    List<LibraryWorkRecord>,
    Map<String, MusicTrack>,
    Map<String, List<String>>,
  )
  payload,
) {
  final (works, tracks, trackTagsByPath) = payload;
  final result = <LibraryNode>[];
  for (final work in works) {
    if (!work.target.isLibraryRootFolder) {
      final first =
          tracks[work.target.targetPath] ??
          work.firstTrack ??
          (work.entries.isEmpty
              ? null
              : _preparedTrack(
                  work,
                  work.entries.first,
                  work.sourceRoot,
                  tags: trackTagsByPath[work.entries.first.sourcePath],
                ));
      if (first != null) result.add(TrackNode(first));
      continue;
    }
    final root = FolderNode(work.title, work.target.targetPath);
    final folders = <String, FolderNode>{'': root};
    for (final entry in work.entries) {
      if (entry.kind == LibraryWorkEntryKind.folder) {
        folders[entry.relativePath] = FolderNode(
          entry.name,
          entry.sourcePath,
          depth: entry.relativePath.split('/').length,
        );
      }
    }
    for (final entry in work.entries) {
      final parent = folders[entry.parentPath];
      if (parent == null) continue;
      if (entry.kind == LibraryWorkEntryKind.folder) {
        parent.addChild(folders[entry.relativePath]!);
      } else if (entry.kind == LibraryWorkEntryKind.audio ||
          entry.kind == LibraryWorkEntryKind.video) {
        parent.addChild(
          TrackNode(
            tracks[entry.sourcePath] ??
                _preparedTrack(
                  work,
                  entry,
                  parent.path,
                  tags: trackTagsByPath[entry.sourcePath],
                ),
          ),
        );
      }
    }
    // Attachment-only folders are browsable in details. Audio search has
    // always matched tracks and their containing folders.
    FolderNode? audioOnly(FolderNode folder) {
      final children = <LibraryNode>[
        for (final node in folder.children)
          if (node is FolderNode) ?audioOnly(node) else node,
      ];
      return children.isEmpty
          ? null
          : FolderNode.searchResult(folder, children);
    }

    if (audioOnly(root) case final folder?) result.add(folder);
  }
  return result;
}

MusicTrack _preparedTrack(
  LibraryWorkRecord work,
  LibraryWorkEntry entry,
  String groupKey, {
  List<String>? tags,
}) => MusicTrack(
  path: entry.sourcePath,
  displayName: entry.name,
  groupKey: groupKey,
  groupTitle: work.title,
  groupSubtitle: entry.parentPath,
  isSingle: !work.target.isLibraryRootFolder,
  isVideo: entry.kind == LibraryWorkEntryKind.video,
  duration: Duration(milliseconds: entry.durationMs),
  fileSizeBytes: entry.sizeBytes,
  tags: tags ?? const <String>[],
);
