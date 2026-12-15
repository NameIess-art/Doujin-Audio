import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../../../core/media/audio_detail.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/natural_sort.dart';
import '../../../core/media/path_display.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';
import '../domain/library_node.dart';
import '../domain/library_work_index.dart';
import 'audio_detail_repository.dart';
import 'cover_artwork_cache_service.dart';
import 'work_text_service.dart';

/// Produces the durable browse data before a local work becomes ready.
final class LibraryWorkPreparationService {
  LibraryWorkPreparationService({
    required WorkTextService workTextService,
    required CoverArtworkCacheService coverArtwork,
  }) : _files = workTextService,
       _covers = coverArtwork;

  final WorkTextService _files;
  final CoverArtworkCacheService _covers;
  static const preparationVersion = 1;

  static List<MusicTrack> _tracks(LibraryNode work) => switch (work) {
    FolderNode() => work.allTracks,
    TrackNode() => [work.track],
    _ => const [],
  };

  static String inputFingerprint(LibraryNode work, AudioDetail detail) {
    final tracks = [..._tracks(work)]..sort((a, b) => a.path.compareTo(b.path));
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              work.name,
              detail.cardCoverPath,
              detail.cardCoverSelected,
              for (final track in tracks)
                [
                  PathMatcher.equivalenceKey(track.path),
                  track.displayName,
                  track.fileSizeBytes,
                  track.modifiedAt?.millisecondsSinceEpoch,
                  track.duration.inMilliseconds,
                  track.manualCoverPath,
                  track.coverCachePath,
                  track.lyricsPath,
                ],
            ]),
          ),
        )
        .toString();
  }

  static Future<bool> validateArtifacts(LibraryWorkRecord record) async {
    for (final artifact in [
      record.coverPath,
      record.thumbnailPath,
      for (final entry in record.entries) entry.thumbnailPath,
    ]) {
      if (artifact == null || artifact.isEmpty) continue;
      if (PathMatcher.isRemoteUri(artifact)) continue;
      if (!await File(artifact).exists()) return false;
    }
    return true;
  }

  Future<LibraryWorkRecord> prepare({
    required LibraryNode work,
    required AudioDetail detail,
    required String sourceRoot,
    required bool Function() isCurrent,
    LibraryWorkRecord? previous,
    bool refreshFiles = false,
  }) async {
    void check() {
      if (!isCurrent()) throw const AudioDetailOperationCancelled();
    }

    check();
    final tracks = _tracks(work);
    final fingerprint = inputFingerprint(work, detail);
    final reusable =
        !refreshFiles &&
        previous != null &&
        previous.preparationVersion == preparationVersion &&
        await validateArtifacts(previous);
    check();
    if (!refreshFiles &&
        reusable &&
        previous.sourceFingerprint == fingerprint) {
      return _record(
        work,
        detail,
        sourceRoot,
        tracks,
        fingerprint,
        previous.entries,
        previous.hasSubtitle,
        previous.coverPath,
        previous.thumbnailPath,
        previous.generation,
      );
    }

    final previousAudio = {
      if (reusable)
        for (final entry in previous.entries)
          if (entry.kind == LibraryWorkEntryKind.audio ||
              entry.kind == LibraryWorkEntryKind.video)
            entry.sourcePath: entry,
    };
    final reuseEntries =
        !refreshFiles &&
        reusable &&
        previousAudio.length == tracks.length &&
        tracks.every((track) {
          final entry = previousAudio[track.path];
          return entry != null &&
              entry.sizeBytes == track.fileSizeBytes &&
              entry.modifiedAtMs == track.modifiedAt?.millisecondsSinceEpoch &&
              entry.durationMs == track.duration.inMilliseconds &&
              entry.name == track.displayName;
        });
    List<WorkTextFile> texts = const [];
    List<CoverImageReference> images = const [];
    List<Map<String, Object?>> sources = const [];
    if (!reuseEntries && work is FolderNode) {
      if (PathMatcher.isContentUri(work.path)) {
        sources = await _files.prepareWorkSourcePaths(work.path);
        check();
      }
      final discovered = await _files.prepareWorkFiles(
        work.path,
        sources: PathMatcher.isContentUri(work.path) ? sources : null,
      );
      texts = discovered.texts;
      images = discovered.images;
    }
    check();
    final entries = reuseEntries
        ? previous.entries
        : await _prepareEntries(work, tracks, texts, images, sources, check);
    final hasSubtitle = reuseEntries
        ? previous.hasSubtitle
        : texts.any((text) => text.isSubtitle) ||
              tracks.any((track) => track.lyricsPath?.isNotEmpty ?? false);
    final hasSingleSubtitle =
        !hasSubtitle &&
        work is TrackNode &&
        await _files.hasTrackSubtitleForPreparation(
          work.path,
          work.track.groupKey,
        );
    final selected = detail.cardCoverPath;
    // The stored record's detail is hydrated from current metadata. Only the
    // fingerprint above describes the inputs that produced its old artwork.
    final cover =
        selected != null &&
            !PathMatcher.isRemoteUri(selected) &&
            await File(selected).exists()
        ? selected
        : work is FolderNode
        ? await _covers.futureForFolder(work.path)
        : await _covers.futureForTrack(tracks.firstOrNull);
    check();
    LibraryWorkEntry? coverEntry;
    if (cover != null && !PathMatcher.isRemoteUri(cover)) {
      for (final entry in entries) {
        if (entry.kind == LibraryWorkEntryKind.image &&
            PathMatcher.equalsNormalized(entry.sourcePath, cover)) {
          coverEntry = entry;
          break;
        }
      }
    }
    final thumbnail = cover == null || PathMatcher.isRemoteUri(cover)
        ? null
        : await _covers.prepareLibraryThumbnail(
            cover,
            maxEdge: 640,
            sizeBytes: coverEntry?.sizeBytes,
            modifiedAtMs: coverEntry?.modifiedAtMs,
          );
    check();
    return _record(
      work,
      detail,
      sourceRoot,
      tracks,
      fingerprint,
      entries,
      hasSubtitle || hasSingleSubtitle,
      cover,
      thumbnail,
      (previous?.generation ?? 0) + 1,
    );
  }

  static LibraryWorkRecord _record(
    LibraryNode work,
    AudioDetail detail,
    String sourceRoot,
    List<MusicTrack> tracks,
    String fingerprint,
    List<LibraryWorkEntry> entries,
    bool hasSubtitle,
    String? cover,
    String? thumbnail,
    int generation,
  ) {
    int? addedAtMs;
    int? lastPlayedAtMs;
    var durationMs = 0;
    for (final track in tracks) {
      final scanned = track.scannedAt?.millisecondsSinceEpoch;
      final played = track.lastPlayedAt?.millisecondsSinceEpoch;
      if (scanned != null && (addedAtMs == null || scanned < addedAtMs)) {
        addedAtMs = scanned;
      }
      if (played != null &&
          (lastPlayedAtMs == null || played > lastPlayedAtMs)) {
        lastPlayedAtMs = played;
      }
      durationMs += track.duration.inMilliseconds;
    }
    return LibraryWorkRecord(
      target: detail.target,
      sourceRoot: sourceRoot,
      title: work.name,
      trackCount: tracks.length,
      durationMs: durationMs,
      hasSubtitle: hasSubtitle,
      sourceFingerprint: fingerprint,
      coverPath: cover,
      thumbnailPath: thumbnail,
      entries: entries,
      generation: generation,
      detail: detail,
      firstTrack: tracks.firstOrNull,
      addedAtMs: addedAtMs,
      lastPlayedAtMs: lastPlayedAtMs,
    );
  }

  Future<List<LibraryWorkEntry>> _prepareEntries(
    LibraryNode work,
    List<MusicTrack> tracks,
    List<WorkTextFile> texts,
    List<CoverImageReference> images,
    List<Map<String, Object?>> sources,
    void Function() check,
  ) async {
    final entries = <String, LibraryWorkEntry>{};
    final sourceByRelative = <String, String>{};
    final relativeBySource = <String, String>{};
    final sourceInfo = <String, Map<String, Object?>>{};
    for (final source in sources) {
      final relative = source['relativePath'] as String;
      final uri = source['path'] as String;
      relativeBySource[PathMatcher.equivalenceKey(uri)] = relative;
      sourceInfo[PathMatcher.equivalenceKey(uri)] = source;
      if (source['isDirectory'] == true) sourceByRelative[relative] = uri;
    }
    void ancestors(String relative) {
      final parts = relative.split('/');
      var parent = '';
      for (final name in parts.take(parts.length - 1)) {
        final next = parent.isEmpty ? name : '$parent/$name';
        final source =
            sourceByRelative[next] ??
            (PathMatcher.isContentUri(work.path)
                ? null
                : PathMatcher.join(work.path, next));
        if (source == null) throw StateError('Missing source directory: $next');
        entries.putIfAbsent(
          'folder:$next',
          () => LibraryWorkEntry(
            sourcePath: source,
            relativePath: next,
            parentPath: parent,
            name: name,
            kind: LibraryWorkEntryKind.folder,
          ),
        );
        parent = next;
      }
    }

    String relative(String source, String fallback, {String? group}) {
      final actual = relativeBySource[PathMatcher.equivalenceKey(source)];
      if (actual != null) return actual;
      final found = PathMatcher.relativeWithin(source, work.path);
      if (found != null && found.isNotEmpty && !found.startsWith('..')) {
        return found.replaceAll(r'\', '/');
      }
      final parent = group == null
          ? null
          : PathMatcher.relativeWithin(group, work.path);
      return parent != null && parent.isNotEmpty && !parent.startsWith('..')
          ? '${parent.replaceAll(r'\', '/')}/$fallback'
          : fallback;
    }

    void add(LibraryWorkEntry entry) {
      ancestors(entry.relativePath);
      entries['${entry.kind.name}:${entry.relativePath}'] = entry;
    }

    String parentOf(String relative) {
      final parent = path.posix.dirname(relative);
      return parent == '.' ? '' : parent;
    }

    for (final directory in sourceByRelative.entries) {
      add(
        LibraryWorkEntry(
          sourcePath: directory.value,
          relativePath: directory.key,
          parentPath: parentOf(directory.key),
          name: path.posix.basename(directory.key),
          kind: LibraryWorkEntryKind.folder,
        ),
      );
    }

    for (final track in tracks) {
      final rel = work is TrackNode
          ? track.displayName
          : relative(track.path, track.displayName, group: track.groupKey);
      add(
        LibraryWorkEntry(
          sourcePath: track.path,
          relativePath: rel,
          parentPath: parentOf(rel),
          name: track.displayName,
          kind: track.isVideo
              ? LibraryWorkEntryKind.video
              : LibraryWorkEntryKind.audio,
          durationMs: track.duration.inMilliseconds,
          sizeBytes: track.fileSizeBytes,
          modifiedAtMs: track.modifiedAt?.millisecondsSinceEpoch,
        ),
      );
    }
    for (final text in texts) {
      if (text.isSubtitle) continue;
      final rel = text.relativePath.replaceAll(r'\', '/');
      add(
        LibraryWorkEntry(
          sourcePath: text.path,
          relativePath: rel,
          parentPath: parentOf(rel),
          name: text.name,
          kind: LibraryWorkEntryKind.text,
          sizeBytes: text.fileSizeBytes,
          modifiedAtMs:
              (sourceInfo[PathMatcher.equivalenceKey(
                        text.path,
                      )]?['modifiedAtMs']
                      as num?)
                  ?.toInt(),
        ),
      );
    }
    if (images.isNotEmpty) {
      final thumbConcurrency = Platform.isWindows ? 4 : 2;
      for (var start = 0; start < images.length; start += thumbConcurrency) {
        check();
        final end = start + thumbConcurrency < images.length
            ? start + thumbConcurrency
            : images.length;
        final batch = images.sublist(start, end);
        final thumbs = await Future.wait([
          for (final image in batch)
            _covers.prepareLibraryThumbnail(
              image.displayPath,
              maxEdge: 160,
              sizeBytes: image.fileSizeBytes,
              modifiedAtMs:
                  sourceInfo[PathMatcher.equivalenceKey(
                        image.sourcePath,
                      )]?['modifiedAtMs']
                      as int?,
            ),
        ]);
        check();
        for (var i = 0; i < batch.length; i++) {
          final image = batch[i];
          final rel = relative(
            image.sourcePath,
            PathDisplay.fileName(image.sourcePath),
          );
          final name = path.posix.basename(rel);
          add(
            LibraryWorkEntry(
              sourcePath: image.sourcePath,
              displayPath: PathMatcher.isContentUri(image.displayPath)
                  ? null
                  : image.displayPath,
              relativePath: rel,
              parentPath: parentOf(rel),
              name: name,
              kind: LibraryWorkEntryKind.image,
              sizeBytes: image.fileSizeBytes,
              modifiedAtMs:
                  (sourceInfo[PathMatcher.equivalenceKey(
                            image.sourcePath,
                          )]?['modifiedAtMs']
                          as num?)
                      ?.toInt(),
              thumbnailPath: thumbs[i],
            ),
          );
        }
      }
    }
    final sorted = entries.values.toList()
      ..sort((a, b) {
        final parentOrder = compareNatural(a.parentPath, b.parentPath);
        if (parentOrder != 0) return parentOrder;
        return compareNaturalTreeEntries(
          leftIsFolder: a.kind == LibraryWorkEntryKind.folder,
          leftName: a.name,
          leftPath: a.relativePath,
          rightIsFolder: b.kind == LibraryWorkEntryKind.folder,
          rightName: b.name,
          rightPath: b.relativePath,
        );
      });
    return [
      for (var i = 0; i < sorted.length; i++)
        LibraryWorkEntry(
          sourcePath: sorted[i].sourcePath,
          displayPath: sorted[i].displayPath,
          relativePath: sorted[i].relativePath,
          parentPath: sorted[i].parentPath,
          name: sorted[i].name,
          kind: sorted[i].kind,
          sizeBytes: sorted[i].sizeBytes,
          durationMs: sorted[i].durationMs,
          modifiedAtMs: sorted[i].modifiedAtMs,
          thumbnailPath: sorted[i].thumbnailPath,
          sortOrder: i,
        ),
    ];
  }
}
