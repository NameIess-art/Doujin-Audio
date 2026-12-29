import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../../../core/media/music_track.dart';
import '../../../core/media/natural_sort.dart';
import '../../../core/media/path_display.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';
import '../application/work_text_service.dart';
import '../domain/library_node.dart';
import '../domain/library_work_index.dart';
import 'work_image_viewer_page.dart';

enum WorkEntryType { folder, audio, text, subtitle, image }

enum WorkEntryAction {
  open,
  play,
  add,
  appendQueue,
  remove,
  rename,
  setCover,
  copy,
  openContainingFolder,
}

class WorkEntryItem {
  const WorkEntryItem({
    required this.name,
    required this.relativePath,
    required this.type,
    this.fullPathOrUrl = '',
    this.duration,
    this.fileSizeBytes,
    this.track,
    this.localFolder,
    this.remoteReference,
    this.remoteExtension,
    this.isRemoteVideo = false,
    this.thumbnailPath,
    this.textFile,
    this.imageItem,
  });

  final String name;
  final String relativePath;
  final WorkEntryType type;
  final String fullPathOrUrl;
  final Duration? duration;
  final int? fileSizeBytes;
  final MusicTrack? track;
  final FolderNode? localFolder;
  final Object? remoteReference;
  final String? remoteExtension;
  final bool isRemoteVideo;
  final String? thumbnailPath;
  final WorkTextFile? textFile;
  final WorkImageItem? imageItem;

  String? get removalPath =>
      type == WorkEntryType.folder && fullPathOrUrl.isNotEmpty
      ? fullPathOrUrl
      : track?.path;

  String get extension =>
      remoteExtension ??
      path.posix.extension(PathDisplay.fileName(track?.path ?? relativePath));

  String get id => '${type.name}:$relativePath';
  ValueKey<String> get rowKey => ValueKey('work_detail_entry_fade_$id');

  String get displayName {
    final suffix = extension;
    if (type == WorkEntryType.folder ||
        suffix.isEmpty ||
        !name.toLowerCase().endsWith(suffix.toLowerCase())) {
      return name;
    }
    return name.substring(0, name.length - suffix.length);
  }
}

// The page can reuse a prepared directory without knowing its data source.
abstract interface class WorkDirectorySource {
  WorkDirectorySnapshot? get resolved;
  Future<WorkDirectorySnapshot> load();
}

abstract interface class BrowsableWorkDirectory implements WorkDirectorySource {
  WorkDirectorySource atPath(List<String> segments);
  Future<WorkDirectorySnapshot> loadComplete();
}

/// Reads the prepared directory a folder at a time, without touching its source.
class IndexedLocalWorkDirectory implements BrowsableWorkDirectory {
  IndexedLocalWorkDirectory({
    required this.work,
    required this.loadEntries,
    required this.loadCompleteEntries,
    this.trackForPath,
  });

  final LibraryWorkRecord work;
  final Future<List<LibraryWorkEntry>> Function(String parentPath) loadEntries;
  final Future<List<LibraryWorkEntry>> Function() loadCompleteEntries;
  final MusicTrack? Function(String path)? trackForPath;
  final _snapshots = <String, WorkDirectorySnapshot>{};
  final _requests = <String, Future<WorkDirectorySnapshot>>{};
  Future<WorkDirectorySnapshot>? _complete;

  @override
  WorkDirectorySnapshot? get resolved => _snapshots[''];

  @override
  Future<WorkDirectorySnapshot> load() => _load('');

  @override
  WorkDirectorySource atPath(List<String> segments) =>
      _IndexedLocalDirectoryPath(this, segments.join('/'));

  Future<WorkDirectorySnapshot> _load(String parent) {
    final cached = _snapshots[parent];
    if (cached != null) return Future.value(cached);
    return _requests.putIfAbsent(parent, () async {
      try {
        final entries = await loadEntries(parent);
        final snapshot = _snapshots[parent] = _build(entries, parent: parent);
        if (_snapshots.length > 16) _snapshots.remove(_snapshots.keys.first);
        return snapshot;
      } finally {
        unawaited(_requests.remove(parent));
      }
    });
  }

  @override
  Future<WorkDirectorySnapshot> loadComplete() =>
      _complete ??= loadCompleteEntries().then((entries) => _build(entries));

  WorkDirectorySnapshot _build(
    List<LibraryWorkEntry> entries, {
    String? parent,
  }) {
    final directories = <String, List<WorkEntryItem>>{parent ?? '': [], '': []};
    final images = <WorkImageItem>[];
    final texts = <WorkTextFile>[];
    for (final entry in entries) {
      final siblings = directories.putIfAbsent(entry.parentPath, () => []);
      var type = switch (entry.kind) {
        LibraryWorkEntryKind.folder => WorkEntryType.folder,
        LibraryWorkEntryKind.audio ||
        LibraryWorkEntryKind.video => WorkEntryType.audio,
        LibraryWorkEntryKind.text => WorkEntryType.text,
        LibraryWorkEntryKind.image => WorkEntryType.image,
      };
      MusicTrack? track;
      WorkTextFile? text;
      WorkImageItem? image;
      if (type == WorkEntryType.audio) {
        track =
            trackForPath?.call(entry.sourcePath) ??
            MusicTrack(
              path: entry.sourcePath,
              displayName: entry.name,
              groupKey: work.target.targetPath,
              groupTitle: work.title,
              groupSubtitle: '',
              isSingle: !work.target.isLibraryRootFolder,
              isVideo: entry.kind == LibraryWorkEntryKind.video,
              duration: Duration(milliseconds: entry.durationMs),
              fileSizeBytes: entry.sizeBytes,
            );
      } else if (type == WorkEntryType.text) {
        text = WorkTextFile(
          name: entry.name,
          relativePath: entry.relativePath,
          path: entry.sourcePath,
          fileSizeBytes: entry.sizeBytes,
        );
        if (text.isSubtitle) {
          type = WorkEntryType.subtitle;
        } else {
          texts.add(text);
        }
      } else if (type == WorkEntryType.image) {
        image = WorkImageItem(
          name: entry.name,
          path: entry.displayPath ?? entry.sourcePath,
          sourceFolder: entry.displayPath == null ? work.target.targetPath : null,
          relativePath: entry.relativePath,
          sourcePath: entry.sourcePath,
        );
        images.add(image);
      } else {
        directories.putIfAbsent(entry.relativePath, () => []);
      }
      siblings.add(
        WorkEntryItem(
          name: entry.name,
          relativePath: entry.relativePath,
          type: type,
          fullPathOrUrl: entry.sourcePath,
          duration: track?.duration,
          fileSizeBytes: entry.sizeBytes,
          track: track,
          textFile: text,
          imageItem: image,
          // An empty prepared preview keeps the row from decoding its original.
          thumbnailPath: type == WorkEntryType.image
              ? (entry.thumbnailPath ?? '')
              : null,
        ),
      );
    }
    return WorkDirectorySnapshot(
      directories: directories,
      images: images,
      texts: texts,
      hasSubtitle: work.hasSubtitle,
      entriesAlreadySorted: true,
    );
  }
}

class _IndexedLocalDirectoryPath implements WorkDirectorySource {
  const _IndexedLocalDirectoryPath(this.source, this.path);
  final IndexedLocalWorkDirectory source;
  final String path;
  @override
  WorkDirectorySnapshot? get resolved => source._snapshots[path];
  @override
  Future<WorkDirectorySnapshot> load() => source._load(path);
}

// Weak keys release derived directories with their source snapshots.
final _directoryBuilds = Expando<_WorkDirectoryBuild>();

WorkDirectorySnapshot? resolvedWorkDirectory(Object owner, Object sources) {
  final build = _directoryBuilds[owner];
  return build?.sources == sources ? build?.snapshot : null;
}

Future<WorkDirectorySnapshot> prepareWorkDirectory<T>(
  Object owner,
  Object sources,
  T input,
  WorkDirectorySnapshot Function(T) buildSnapshot,
) {
  final previous = _directoryBuilds[owner];
  if (previous?.sources == sources) return previous!.future;
  final build = _WorkDirectoryBuild(sources);
  _directoryBuilds[owner] = build;
  build.future = compute(buildSnapshot, input).then(
    (snapshot) {
      build.snapshot = snapshot;
      return snapshot;
    },
    onError: (Object error, StackTrace stack) {
      if (identical(_directoryBuilds[owner], build)) {
        _directoryBuilds[owner] = null;
      }
      Error.throwWithStackTrace(error, stack);
    },
  );
  return build.future;
}

class _WorkDirectoryBuild {
  _WorkDirectoryBuild(this.sources);
  final Object sources;
  late final Future<WorkDirectorySnapshot> future;
  WorkDirectorySnapshot? snapshot;
}

class WorkDirectoryInput implements WorkDirectorySource {
  const WorkDirectoryInput.local({
    required this.root,
    required this.texts,
    required this.images,
    required this.folderPath,
  });

  final FolderNode? root;
  final List<WorkTextFile> texts;
  final List<CoverImageReference> images;
  final String folderPath;

  Object get _owner =>
      root ?? (texts.isNotEmpty ? texts : (images.isNotEmpty ? images : this));
  Object get _sources => (root, texts, images, folderPath);

  @override
  WorkDirectorySnapshot? get resolved =>
      resolvedWorkDirectory(_owner, _sources);

  @override
  Future<WorkDirectorySnapshot> load() =>
      prepareWorkDirectory(_owner, _sources, this, buildWorkDirectorySnapshot);
}

class WorkDirectorySnapshot {
  WorkDirectorySnapshot({
    required Map<String, List<WorkEntryItem>> directories,
    required List<WorkImageItem> images,
    List<WorkTextFile> texts = const [],
    required this.hasSubtitle,
    bool entriesAlreadySorted = false,
  }) : _directories = Map.unmodifiable(
         directories.map((path, entries) {
           if (!entriesAlreadySorted) {
             entries.sort(
               (a, b) => compareNaturalTreeEntries(
                 leftIsFolder: a.type == WorkEntryType.folder,
                 leftName: a.name,
                 leftPath: a.relativePath,
                 rightIsFolder: b.type == WorkEntryType.folder,
                 rightName: b.name,
                 rightPath: b.relativePath,
               ),
             );
           }
           return MapEntry(path, List<WorkEntryItem>.unmodifiable(entries));
         }),
       ),
       images = List.unmodifiable(images),
       texts = List.unmodifiable(texts) {
    _entryIndices = Map.unmodifiable(
      _directories.map(
        (path, entries) => MapEntry(
          path,
          Map<Key, int>.unmodifiable({
            for (var index = 0; index < entries.length; index++)
              entries[index].rowKey: index,
          }),
        ),
      ),
    );
    _removalPaths = Map.unmodifiable(
      _directories.map(
        (path, entries) => MapEntry(
          path,
          Set<String>.unmodifiable({
            for (final entry in entries)
              if (entry.removalPath case final path?)
                PathMatcher.normalize(path),
          }),
        ),
      ),
    );
  }

  final Map<String, List<WorkEntryItem>> _directories;
  late final Map<String, Map<Key, int>> _entryIndices;
  late final Map<String, Set<String>> _removalPaths;
  final List<WorkImageItem> images;
  final List<WorkTextFile> texts;
  final bool hasSubtitle;

  List<WorkEntryItem> entriesAt(List<String> segments) =>
      _directories[segments.join('/')] ?? const [];

  Map<Key, int> indicesAt(List<String> segments) =>
      _entryIndices[segments.join('/')] ?? const {};

  bool containsRemovalPath(List<String> segments, String normalizedPath) =>
      _removalPaths[segments.join('/')]?.contains(normalizedPath) ?? false;

  int validDepth(List<String> segments) {
    var path = '';
    var depth = 0;
    for (final segment in segments) {
      path = path.isEmpty ? segment : '$path/$segment';
      if (!_directories.containsKey(path)) break;
      depth++;
    }
    return depth;
  }
}

WorkDirectorySnapshot buildWorkDirectorySnapshot(WorkDirectoryInput input) {
  final directories = <String, List<WorkEntryItem>>{'': []};
  final images = <WorkImageItem>[];
  final texts = <WorkTextFile>[];
  var hasSubtitle = false;

  String childPath(String parent, String name) =>
      parent.isEmpty ? name : '$parent/$name';

  void localTree(FolderNode folder, String path) {
    final entries = directories.putIfAbsent(path, () => []);
    for (final child in folder.children) {
      if (child is FolderNode) {
        final relative = childPath(path, child.name);
        entries.add(
          WorkEntryItem(
            name: child.name,
            relativePath: relative,
            type: WorkEntryType.folder,
            fullPathOrUrl: child.path,
            localFolder: child,
          ),
        );
        localTree(child, relative);
      } else if (child is TrackNode) {
        final track = child.track;
        entries.add(
          WorkEntryItem(
            name: track.displayName,
            relativePath: track.path,
            type: WorkEntryType.audio,
            fullPathOrUrl: track.path,
            duration: track.duration,
            fileSizeBytes: track.fileSizeBytes,
            track: track,
          ),
        );
      }
    }
  }

  // File-only folders have no audio FolderNode. Insert each ancestor once,
  // instead of rescanning every discovered file for every visited directory.
  final folderRoot = PathMatcher.normalize(input.folderPath);
  final String? documentPrefix = PathMatcher.isContentUri(folderRoot)
      ? folderRoot + (folderRoot.contains('::') ? '/' : '::')
      : null;
  List<WorkEntryItem> fileParent(String relative) {
    final segments = relative.replaceAll(r'\', '/').trim().split('/');
    var path = '';
    for (final name in segments.take(segments.length - 1)) {
      if (name.trim().isEmpty) continue;
      final next = childPath(path, name);
      if (!directories.containsKey(next)) {
        directories[path]!.add(
          WorkEntryItem(
            name: name,
            relativePath: next,
            type: WorkEntryType.folder,
            fullPathOrUrl: documentPrefix == null
                ? PathMatcher.join(folderRoot, next)
                : '$documentPrefix$next',
          ),
        );
        directories[next] = [];
      }
      path = next;
    }
    return directories[path]!;
  }

  if (input.root != null) localTree(input.root!, '');
  for (final text in input.texts) {
    final isSubtitle = text.isSubtitle;
    if (isSubtitle) {
      hasSubtitle = true;
    } else {
      texts.add(text);
    }
    fileParent(text.relativePath).add(
      WorkEntryItem(
        name: text.name,
        relativePath: text.relativePath,
        type: isSubtitle ? WorkEntryType.subtitle : WorkEntryType.text,
        fullPathOrUrl: text.path,
        fileSizeBytes: text.fileSizeBytes,
        textFile: text,
      ),
    );
  }
  for (final reference in input.images) {
    final name = PathDisplay.folderName(reference.sourcePath);
    final relative =
        PathMatcher.relativeWithin(reference.sourcePath, input.folderPath) ??
        name;
    final image = WorkImageItem(
      name: name,
      path: reference.displayPath,
      relativePath: relative.startsWith('..') ? name : relative,
      sourcePath: reference.sourcePath,
    );
    images.add(image);
    fileParent(image.relativePath).add(
      WorkEntryItem(
        name: name,
        relativePath: image.relativePath,
        type: WorkEntryType.image,
        fullPathOrUrl: image.path,
        fileSizeBytes: reference.fileSizeBytes,
        imageItem: image,
      ),
    );
  }
  return WorkDirectorySnapshot(
    directories: directories,
    images: images,
    texts: texts,
    hasSubtitle: hasSubtitle,
  );
}
