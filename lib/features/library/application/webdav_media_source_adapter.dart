import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:path/path.dart' as path;

import '../../../core/media/audio_detail.dart';
import '../../../core/media/audio_detail_json_codec.dart';
import '../../../core/media/cover_image_format.dart';
import '../../../core/media/dlsite_metadata.dart';
import '../../../core/media/media_file_support.dart';
import '../../../core/media/natural_sort.dart';
import '../../../core/media/remote_media_file.dart';
import '../../../core/network/webdav_client.dart';
import '../domain/remote_media_source.dart';
import 'library_facade.dart' show AudioDetailRenameException;

// Keep the validated server projection separate from local review overlays.
typedef WebDavSidecar = ({String etag, AudioDetail detail});

typedef WebDavWorkDirectory = ({
  List<RemoteMediaFile> entries,
  String? discoveredCoverUrl,
  bool hasSubtitle,
});

const Set<String> _webDavTextExts = <String>{
  '.txt',
  '.md',
  '.markdown',
  '.pdf',
};

final RegExp _leadingBracketCirclePattern = RegExp(
  r'^\s*\[([^\]]+)\]\s*(.+)$',
);

final RegExp _illegalRemoteEntryNamePattern = RegExp(r'[\\/:*?"<>|\x00]');

class WebDavMediaSourceAdapter {
  const WebDavMediaSourceAdapter();

  static const AudioDetailJsonCodec _jsonCodec = AudioDetailJsonCodec();

  static List<int> _titleOrder(List<String> titles) =>
      List.generate(titles.length, (i) => i)
        ..sort((a, b) => compareNatural(titles[a], titles[b]));

  static Future<List<RemoteLibraryWork>> _ordered(
    List<RemoteLibraryWork> works,
  ) async {
    if (works.length < 512) {
      return works..sort((a, b) => compareNatural(a.title, b.title));
    }
    // Only titles cross the isolate boundary. Retain the hydrated objects,
    // including reviews and artwork, in the caller.
    final order = await compute(_titleOrder, [
      for (final work in works) work.title,
    ]);
    return [for (final index in order) works[index]];
  }

  Future<List<RemoteLibraryWork>> fetchWorks({
    required RemoteMediaSource source,
    required WebDavClient client,
    Iterable<RemoteLibraryWork> cachedWorks = const [],
    Map<String, WebDavSidecar>? sidecars,
    int? indexedAtMs,
    void Function(List<RemoteLibraryWork>)? onDirectory,
    bool Function()? isActive,
  }) async {
    final rootUris = <Uri>[client.baseUri];
    for (final extra in source.extraRootPaths) {
      final trimmed = extra.trim();
      if (trimmed.isEmpty) continue;
      try {
        Uri? resolved;
        if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
          final parsed = WebDavClient.normalizeDirectoryUri(Uri.parse(trimmed));
          // Strictly enforce same-origin so credentials are never sent to another host.
          if (WebDavClient.isSameOrigin(parsed, client.baseUri)) {
            resolved = parsed;
          }
        } else if (trimmed.startsWith('/')) {
          final segments = trimmed
              .replaceAll('\\', '/')
              .split('/')
              .where((s) => s.isNotEmpty && s != '.')
              .toList(growable: false);
          if (!segments.any((s) => s == '..')) {
            final encoded = segments.isEmpty
                ? '/'
                : '/${segments.map(Uri.encodeComponent).join('/')}/';
            resolved = client.baseUri.replace(path: encoded);
          }
        } else {
          resolved = client.resolveRelativePath(trimmed, isDirectory: true);
        }
        if (resolved != null &&
            !rootUris.any((u) => u.toString() == resolved.toString())) {
          rootUris.add(resolved);
        }
      } on Object {
        // Ignore malformed extra root path entries.
      }
    }

    final excludedSet = source.excludedWorkIds.toSet();
    final pinnedSet = source.pinnedWorkIds.toSet();
    final worksById = <String, RemoteLibraryWork>{};
    final listedSidecars = <String, WebDavEntry?>{};
    void recordListing(String id, List<WebDavEntry> entries) {
      listedSidecars[id] = entries
          .where(
            (entry) =>
                !entry.isDirectory && entry.name == audioDetailDocumentName,
          )
          .firstOrNull;
    }

    final slice = Stopwatch()..start();

    for (var rootIndex = 0; rootIndex < rootUris.length; rootIndex++) {
      final rootUri = rootUris[rootIndex];
      final List<WebDavEntry> topEntries;
      try {
        topEntries = await client.listDirectory(rootUri);
      } on Object {
        if (rootIndex == 0) rethrow;
        continue;
      }
      if (isActive?.call() == false) return const [];
      final directories = topEntries
          .where(
            (e) =>
                e.isDirectory &&
                !e.name.startsWith('.') &&
                e.name != 'DoujinAudioSync',
          )
          .toList(growable: false);

      final nonRjDirs = <WebDavEntry>[];
      for (final dir in directories) {
        if (slice.elapsedMicroseconds >= 2000) {
          await Future<void>.delayed(Duration.zero);
          if (isActive?.call() == false) return const [];
          slice.reset();
        }
        final parsed = parseFolderWorkMetadata(dir.name);
        if (parsed.rjCode.isNotEmpty) {
          final work = _workFromEntry(
            source.id,
            dir,
            parsed,
            pinnedIds: pinnedSet,
          );
          worksById.putIfAbsent(work.workId, () => work);
        } else {
          nonRjDirs.add(dir);
        }
      }

      // Support 1-level category directories (e.g. /WebDAV/ASMR/RJ123456) while
      // keeping non-RJ direct work folders if they have no child work folders.
      if (nonRjDirs.isNotEmpty) {
        final inspectLimit = nonRjDirs.length <= 48 ? nonRjDirs.length : 0;
        for (var i = 0; i < nonRjDirs.length; i++) {
          if (isActive?.call() == false) return const [];
          final dir = nonRjDirs[i];
          if (slice.elapsedMicroseconds >= 2000) {
            await Future<void>.delayed(Duration.zero);
            if (isActive?.call() == false) return const [];
            slice.reset();
          }
          if (i < inspectLimit) {
            try {
              final children = await client.listDirectory(dir.uri);
              final childDirs = children
                  .where((c) => c.isDirectory && !c.name.startsWith('.'))
                  .toList(growable: false);
              if (childDirs.any(
                (c) => AudioDetail.findRjCodeInText(c.name) != null,
              )) {
                for (final child in childDirs) {
                  if (slice.elapsedMicroseconds >= 2000) {
                    await Future<void>.delayed(Duration.zero);
                    if (isActive?.call() == false) return const [];
                    slice.reset();
                  }
                  final childWork = _workFromEntry(
                    source.id,
                    child,
                    parseFolderWorkMetadata(child.name),
                    pinnedIds: pinnedSet,
                  );
                  worksById.putIfAbsent(childWork.workId, () => childWork);
                }
                continue;
              }
              final coverCandidate = _pickPreferredCoverUrl(children);
              final hasSub = children.any(
                (c) =>
                    !c.isDirectory &&
                    remoteMediaSubtitleExtensions.contains(
                      path.posix.extension(c.name).toLowerCase(),
                    ),
              );
              final work = _workFromEntry(
                source.id,
                dir,
                parseFolderWorkMetadata(dir.name),
                coverUrl: coverCandidate,
                hasSubtitle: hasSub,
                pinnedIds: pinnedSet,
              );
              recordListing(work.workId, children);
              worksById.putIfAbsent(work.workId, () => work);
              continue;
            } on Object {
              // Fall through and keep the top-level folder entry.
            }
          }
          final fallbackWork = _workFromEntry(
            source.id,
            dir,
            parseFolderWorkMetadata(dir.name),
            pinnedIds: pinnedSet,
          );
          worksById.putIfAbsent(fallbackWork.workId, () => fallbackWork);
        }
      }

      // If primary root itself directly holds loose audio/video files and no subfolders.
      if (rootIndex == 0 && worksById.isEmpty) {
        final looseMedia = topEntries
            .where((e) => !e.isDirectory && isSupportedMediaFile(e.name))
            .toList(growable: false);
        if (looseMedia.isNotEmpty) {
          final rootWorkId = _stableWorkId(rootUri.toString());
          recordListing(rootWorkId, topEntries);
          worksById[rootWorkId] = RemoteLibraryWork(
            sourceId: source.id,
            workId: rootWorkId,
            rjCode: AudioDetail.findRjCodeInText(source.name) ?? '',
            title: source.name,
            folderName: source.name,
            circleName: '',
            trackCount: looseMedia.length,
            isPinned: pinnedSet.contains(rootWorkId),
            coverUrl: _pickPreferredCoverUrl(topEntries),
            directoryUri: rootUri.toString(),
          );
        }
      }
    }
    final works = worksById.values.toList(growable: false);

    final cachedById = {for (final work in cachedWorks) work.workId: work};
    final firstIndexedAtMs =
        indexedAtMs ?? DateTime.now().millisecondsSinceEpoch;
    final visibleWorks = [
      for (final work in works)
        if (!excludedSet.contains(work.workId))
          work.copyWith(
            addedAtMs: cachedById[work.workId]?.addedAtMs ?? firstIndexedAtMs,
          ),
    ];
    if (sidecars != null && sidecars.isNotEmpty) {
      final visibleIds = {for (final work in visibleWorks) work.workId};
      sidecars.removeWhere((id, _) => !visibleIds.contains(id));
    }
    if (onDirectory != null) {
      final directory = await _ordered([
        for (final work in visibleWorks)
          cachedById[work.workId]?.copyWith(
                isPinned: work.isPinned,
                addedAtMs: work.addedAtMs,
              ) ??
              work,
      ]);
      if (isActive?.call() == false) return const [];
      onDirectory(directory);
    }
    var nextIndex = 0;
    Future<void> hydrateWorks() async {
      while (nextIndex < visibleWorks.length) {
        if (isActive?.call() == false) return;
        final index = nextIndex++;
        final work = visibleWorks[index];
        final id = work.workId;
        if (listedSidecars.containsKey(id) && listedSidecars[id] == null) {
          sidecars?.remove(id);
          continue;
        }
        visibleWorks[index] = await _hydrateFromFolderJson(
          work,
          client,
          cached: cachedById[id],
          sidecars: sidecars,
          listedEtag: listedSidecars[id]?.etag,
        );
      }
    }

    const concurrency = 4;
    await Future.wait([
      for (var i = 0; i < concurrency && i < visibleWorks.length; i++)
        hydrateWorks(),
    ]);
    if (isActive?.call() == false) return const [];
    return _ordered(visibleWorks);
  }

  Future<RemoteLibraryWork> _hydrateFromFolderJson(
    RemoteLibraryWork base,
    WebDavClient client, {
    RemoteLibraryWork? cached,
    Map<String, WebDavSidecar>? sidecars,
    String? listedEtag,
  }) async {
    final dirRaw = base.directoryUri;
    if (dirRaw == null || dirRaw.isEmpty) return base;
    try {
      final dirUri = WebDavClient.normalizeDirectoryUri(Uri.parse(dirRaw));
      final previous = sidecars?[base.workId];
      // The folder ETag says nothing about edits to an existing child file.
      final AudioDetail detail;
      if (previous != null && previous.etag == listedEtag) {
        detail = previous.detail;
      } else {
        final response = await client.getFile(
          dirUri.resolve(audioDetailDocumentName),
          maxBytes: 2 * 1024 * 1024,
          ifNoneMatch: previous?.etag,
        );
        if (response.notModified && previous != null) {
          detail = previous.detail;
        } else {
          sidecars?.remove(base.workId);
          final jsonBytes = response.bytes;
          if (jsonBytes == null) return base;
          final target = AudioDetailTarget.libraryRootFolder(dirUri.path);
          detail = _jsonCodec.decode(jsonBytes, target);
          final etag = response.etag;
          if (etag != null && etag.isNotEmpty) {
            sidecars?[base.workId] = (etag: etag, detail: detail);
          }
        }
      }
      String? resolvedCover = base.coverUrl;
      final relCover = detail.cardCoverPath?.trim() ?? '';
      if (relCover.isNotEmpty && !relCover.contains('://')) {
        final cleanRel = relCover.replaceAll('\\', '/');
        final segments = cleanRel
            .split('/')
            .where((s) => s.isNotEmpty && s != '.' && s != '..')
            .toList(growable: false);
        if (segments.isNotEmpty) {
          resolvedCover = dirUri
              .resolve(segments.map(Uri.encodeComponent).join('/'))
              .toString();
        }
      }
      return base.copyWith(
        rjCode: detail.rjCode.trim().isNotEmpty ? detail.rjCode.trim() : base.rjCode,
        title: detail.workTitle.trim().isNotEmpty
            ? detail.workTitle.trim()
            : base.title,
        circleName: detail.circleName.trim().isNotEmpty
            ? detail.circleName.trim()
            : base.circleName,
        voiceActors: detail.voiceActors.isNotEmpty
            ? detail.voiceActors
            : base.voiceActors,
        tags: detail.tags.isNotEmpty ? detail.tags : base.tags,
        releaseDateMs:
            detail.releaseDate?.millisecondsSinceEpoch ?? base.releaseDateMs,
        durationMs:
            detail.duration != null && detail.duration! > Duration.zero
            ? detail.duration!.inMilliseconds
            : base.durationMs,
        salesCount: detail.salesCount ?? base.salesCount,
        rating: detail.rating ?? base.rating,
        listenStatus: detail.listenStatus?.wireValue,
        userRating: detail.userRating,
        reviewText: detail.reviewText,
        hasReviewNote: detail.reviewText.trim().isNotEmpty,
        reviewUpdatedAtMs: detail.reviewUpdatedAt?.millisecondsSinceEpoch ?? 0,
        detailUpdatedAtMs: detail.updatedAt?.millisecondsSinceEpoch ?? 0,
        coverUrl: resolvedCover,
        updatedAtMs:
            detail.updatedAt?.millisecondsSinceEpoch ?? base.updatedAtMs,
      );
    } on Exception {
      return cached?.copyWith(
            isPinned: base.isPinned,
            addedAtMs: base.addedAtMs,
          ) ??
          base;
    }
  }

  Future<RemoteLibraryWork> saveWorkDetail({
    required RemoteLibraryWork work,
    required WebDavClient client,
    required DlsiteMetadata metadata,
    String? newFolderName,
    Uint8List? coverBytes,
    String coverExtension = 'jpg',
    bool preserveDuration = false,
  }) async {
    final rawDir = work.directoryUri;
    if (rawDir == null || rawDir.isEmpty) {
      throw StateError('Missing WebDAV directory URI');
    }
    final originalDir = WebDavClient.normalizeDirectoryUri(Uri.parse(rawDir));
    final existing = await client.getFile(
      originalDir.resolve(audioDetailDocumentName),
      maxBytes: 2 * 1024 * 1024,
    );
    final existingBytes = existing.bytes;
    var currentDirUri = originalDir;
    var currentWork = work;

    final trimmedFolder = newFolderName?.trim() ?? '';
    if (trimmedFolder.isNotEmpty && trimmedFolder != work.folderName) {
      _validateRemoteEntryName(trimmedFolder);
      currentDirUri = _siblingUri(
        currentDirUri,
        trimmedFolder,
        isDirectory: true,
      );
      currentWork = currentWork.copyWith(
        workId: _stableWorkId(currentDirUri.toString()),
        folderName: trimmedFolder,
        directoryUri: currentDirUri.toString(),
      );
    }

    String? savedRelCover;
    String? nextCoverUrl = _movedCover(
      work.coverUrl,
      originalDir,
      currentDirUri,
    );
    if (coverBytes != null) {
      final mime = await validatedRemoteCoverMime(coverBytes);
      if (mime == null) throw const FormatException('invalid_cover');
      final extension = mime == 'image/jpeg' && coverExtension.toLowerCase() == 'jpeg'
          ? 'jpeg'
          : extensionForCoverMimeType(mime);
      final fileName = 'cover-${sha256.convert(coverBytes)}.$extension';
      final coverUri = currentDirUri.resolve(Uri.encodeComponent(fileName));
      savedRelCover = fileName;
      nextCoverUrl = coverUri.toString();
    }

    final jsonUri = currentDirUri.resolve(audioDetailDocumentName);
    final target = AudioDetailTarget.libraryRootFolder(currentDirUri.path);
    final baseDetail = existingBytes == null
        ? _detailFromRemoteWork(currentWork, target)
        : _jsonCodec.decode(existingBytes, target).copyWith(target: target);

    final now = DateTime.now();
    final effectiveDuration = preserveDuration && baseDetail.duration != null
        ? baseDetail.duration
        : metadata.duration;
    final nextDetail = baseDetail.copyWith(
      rjCode: metadata.rjCode.trim(),
      workTitle: metadata.workTitle.trim(),
      circleName: metadata.circleName.trim(),
      voiceActors: AudioDetail.normalizeList(metadata.voiceActors),
      tags: AudioDetail.normalizeList(metadata.tags),
      cardCoverPath: savedRelCover ?? baseDetail.cardCoverPath,
      cardCoverSelected: savedRelCover != null || baseDetail.cardCoverSelected,
      releaseDate: metadata.releaseDate,
      duration: effectiveDuration,
      salesCount: metadata.salesCount ?? baseDetail.salesCount,
      rating: metadata.rating,
      createdAt: baseDetail.createdAt ?? now,
      updatedAt: now,
    );

    final encoded = _encodeSidecar(existingBytes, nextDetail);
    if (originalDir != currentDirUri) {
      try {
        await client.moveUri(
          sourceUri: originalDir,
          destinationUri: currentDirUri,
        );
      } on WebDavException catch (error) {
        if (error.statusCode == 412 || error.statusCode == 409) {
          throw const AudioDetailRenameException('nameConflict');
        }
        throw const AudioDetailRenameException('renameFailed');
      }
    }
    try {
      if (savedRelCover != null && coverBytes != null) {
        await client.putBytesAtomic(
          currentDirUri.resolve(savedRelCover),
          coverBytes,
        );
      }
      await client.putBytesAtomic(
        jsonUri,
        encoded,
        expectedEtag: existing.etag,
        createOnly: existingBytes == null,
      );
    } catch (_) {
      if (originalDir != currentDirUri) {
        await client.moveUri(
          sourceUri: currentDirUri,
          destinationUri: originalDir,
        );
      }
      rethrow;
    }

    return currentWork.copyWith(
      rjCode: nextDetail.rjCode,
      title: nextDetail.workTitle.isNotEmpty
          ? nextDetail.workTitle
          : currentWork.folderName,
      circleName: nextDetail.circleName,
      voiceActors: nextDetail.voiceActors,
      tags: nextDetail.tags,
      releaseDateMs: nextDetail.releaseDate?.millisecondsSinceEpoch,
      durationMs:
          nextDetail.duration?.inMilliseconds ??
          (preserveDuration ? currentWork.durationMs : 0),
      salesCount: nextDetail.salesCount,
      rating: nextDetail.rating,
      coverUrl: nextCoverUrl,
      detailUpdatedAtMs: now.millisecondsSinceEpoch,
      updatedAtMs: now.millisecondsSinceEpoch,
    );
  }

  Future<RemoteLibraryWork> saveWorkReview({
    required RemoteLibraryWork work,
    required WebDavClient client,
    required WorkListenStatus? listenStatus,
    required int? userRating,
    required String reviewText,
  }) async {
    final rawDir = work.directoryUri;
    if (rawDir == null || rawDir.isEmpty) {
      throw StateError('Missing WebDAV directory URI');
    }
    final dirUri = WebDavClient.normalizeDirectoryUri(Uri.parse(rawDir));
    final jsonUri = dirUri.resolve(audioDetailDocumentName);
    final existing = await client.getFile(jsonUri, maxBytes: 2 * 1024 * 1024);
    final existingBytes = existing.bytes;
    final target = AudioDetailTarget.libraryRootFolder(dirUri.path);
    final baseDetail = existingBytes == null
        ? _detailFromRemoteWork(work, target)
        : _jsonCodec.decode(existingBytes, target);

    final now = DateTime.now();
    final trimmedReview = reviewText.trim();
    final nextDetail = baseDetail.copyWith(
      listenStatus: listenStatus,
      userRating: userRating,
      reviewText: trimmedReview,
      reviewUpdatedAt: now,
      createdAt: baseDetail.createdAt ?? now,
      updatedAt: baseDetail.updatedAt ?? now,
    );

    final encoded = _encodeSidecar(existingBytes, nextDetail);
    await client.putBytesAtomic(
      jsonUri,
      encoded,
      expectedEtag: existing.etag,
      createOnly: existingBytes == null,
    );

    return work.copyWith(
      listenStatus: listenStatus?.wireValue,
      userRating: userRating,
      reviewText: trimmedReview,
      hasReviewNote: trimmedReview.isNotEmpty,
      reviewUpdatedAtMs: now.millisecondsSinceEpoch,
    );
  }

  static String? _movedCover(String? cover, Uri source, Uri destination) {
    if (cover == null || source == destination) return cover;
    final uri = Uri.tryParse(cover);
    if (uri == null ||
        uri.scheme != source.scheme ||
        uri.authority != source.authority ||
        !(uri.path == source.path ||
            source.path.endsWith('/') && uri.path.startsWith(source.path))) {
      return cover;
    }
    return uri
        .replace(
          path: destination.path + uri.path.substring(source.path.length),
        )
        .toString();
  }

  Future<RemoteLibraryWork> renameWorkEntry({
    required RemoteLibraryWork work,
    required WebDavClient client,
    required String relativePath,
    required String newName,
    required bool isDirectory,
  }) async {
    final rawDir = work.directoryUri;
    if (rawDir == null || rawDir.isEmpty) {
      throw StateError('Missing WebDAV directory URI');
    }
    final trimmedName = newName.trim();
    _validateRemoteEntryName(trimmedName);
    final dirUri = WebDavClient.normalizeDirectoryUri(Uri.parse(rawDir));
    final relSegments = relativePath
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList(growable: false);
    if (relSegments.isEmpty) {
      throw const AudioDetailRenameException('renameFailed');
    }
    final encodedRel = relSegments.map(Uri.encodeComponent).join('/');
    final sourceUri = dirUri.resolve(isDirectory ? '$encodedRel/' : encodedRel);
    final parentSegments = relSegments.sublist(0, relSegments.length - 1);
    final extension = isDirectory ? '' : path.posix.extension(relSegments.last);
    final newEntryName =
        extension.isNotEmpty &&
            !trimmedName.toLowerCase().endsWith(extension.toLowerCase())
        ? '$trimmedName$extension'
        : trimmedName;
    final destSegments = <String>[...parentSegments, newEntryName];
    final encodedDest = destSegments.map(Uri.encodeComponent).join('/');
    final destUri = dirUri.resolve(isDirectory ? '$encodedDest/' : encodedDest);
    if (sourceUri == destUri) return work;

    final jsonUri = dirUri.resolve(audioDetailDocumentName);
    final existing = await client.getFile(jsonUri, maxBytes: 2 * 1024 * 1024);
    final bytes = existing.bytes;
    final detail = bytes == null
        ? null
        : _jsonCodec.decode(
            bytes,
            AudioDetailTarget.libraryRootFolder(dirUri.path),
          );
    final old = detail?.cardCoverPath?.replaceAll('\\', '/');
    final from = relSegments.join('/');
    final changed =
        old != null && (old == from || isDirectory && old.startsWith('$from/'));
    final now = DateTime.now();
    final replacement = changed
        ? destSegments.join('/') + old.substring(from.length)
        : null;
    final encoded = replacement == null
        ? null
        : _encodeSidecar(
            bytes,
            detail!.copyWith(cardCoverPath: replacement, updatedAt: now),
          );

    try {
      await client.moveUri(
        sourceUri: sourceUri,
        destinationUri: destUri,
      );
    } on WebDavException catch (error) {
      if (error.statusCode == 412 || error.statusCode == 409) {
        throw const AudioDetailRenameException('nameConflict');
      }
      throw const AudioDetailRenameException('renameFailed');
    }
    if (encoded != null) {
      try {
        await client.putBytesAtomic(
          jsonUri,
          encoded,
          expectedEtag: existing.etag,
        );
      } catch (_) {
        await client.moveUri(sourceUri: destUri, destinationUri: sourceUri);
        rethrow;
      }
    }
    return work.copyWith(
      coverUrl: _movedCover(work.coverUrl, sourceUri, destUri),
      detailUpdatedAtMs: changed
          ? now.millisecondsSinceEpoch
          : work.detailUpdatedAtMs,
    );
  }

  Future<RemoteLibraryWork> setWorkCoverFromRelativePath({
    required RemoteLibraryWork work,
    required WebDavClient client,
    required String relativeImagePath,
  }) async {
    final rawDir = work.directoryUri;
    if (rawDir == null || rawDir.isEmpty) {
      throw StateError('Missing WebDAV directory URI');
    }
    final dirUri = WebDavClient.normalizeDirectoryUri(Uri.parse(rawDir));
    final relSegments = relativeImagePath
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList(growable: false);
    if (relSegments.isEmpty) return work;
    final cleanRel = relSegments.join('/');
    final coverUri = dirUri.resolve(
      relSegments.map(Uri.encodeComponent).join('/'),
    );

    final jsonUri = dirUri.resolve(audioDetailDocumentName);
    final existing = await client.getFile(jsonUri, maxBytes: 2 * 1024 * 1024);
    final existingBytes = existing.bytes;
    final target = AudioDetailTarget.libraryRootFolder(dirUri.path);
    final baseDetail = existingBytes == null
        ? _detailFromRemoteWork(work, target)
        : _jsonCodec.decode(existingBytes, target);

    final now = DateTime.now();
    final nextDetail = baseDetail.copyWith(
      cardCoverPath: cleanRel,
      cardCoverSelected: true,
      createdAt: baseDetail.createdAt ?? now,
      updatedAt: now,
    );
    final encoded = _encodeSidecar(existingBytes, nextDetail);
    await client.putBytesAtomic(
      jsonUri,
      encoded,
      expectedEtag: existing.etag,
      createOnly: existingBytes == null,
    );

    return work.copyWith(
      coverUrl: coverUri.toString(),
      detailUpdatedAtMs: now.millisecondsSinceEpoch,
      updatedAtMs: now.millisecondsSinceEpoch,
    );
  }

  static Uint8List _encodeSidecar(
    Uint8List? existingBytes,
    AudioDetail nextDetail,
  ) => existingBytes == null
      ? _jsonCodec.encodeNew(nextDetail)
      : _jsonCodec.merge(existingBytes, nextDetail);

  static AudioDetail _detailFromRemoteWork(
    RemoteLibraryWork work,
    AudioDetailTarget target,
  ) => AudioDetail(
    target: target,
    rjCode: work.rjCode,
    workTitle: work.title,
    circleName: work.circleName,
    voiceActors: work.voiceActors,
    tags: work.tags,
    releaseDate: work.releaseDateMs == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(work.releaseDateMs!),
    duration: work.durationMs > 0
        ? Duration(milliseconds: work.durationMs)
        : null,
    salesCount: work.salesCount,
    rating: work.rating,
    listenStatus: WorkListenStatus.tryFromWireValue(work.listenStatus),
    userRating: work.userRating,
    reviewText: work.reviewText,
    reviewUpdatedAt: work.reviewUpdatedAtMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(work.reviewUpdatedAtMs)
        : null,
    updatedAt: work.detailUpdatedAtMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(work.detailUpdatedAtMs)
        : null,
  );

  static void _validateRemoteEntryName(String name) {
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        _illegalRemoteEntryNamePattern.hasMatch(name)) {
      throw const AudioDetailRenameException('invalidName');
    }
  }

  static Uri _siblingUri(
    Uri currentDirUri,
    String newName, {
    required bool isDirectory,
  }) {
    final segments = currentDirUri.pathSegments
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) {
      throw const AudioDetailRenameException('renameFailed');
    }
    final parentSegments = segments.sublist(0, segments.length - 1);
    final nextSegments = <String>[...parentSegments, newName];
    final encodedPath =
        '/${nextSegments.map(Uri.encodeComponent).join('/')}${isDirectory ? '/' : ''}';
    return currentDirUri.replace(path: encodedPath);
  }

  Future<WebDavWorkDirectory> fetchWorkDirectory({
    required RemoteLibraryWork work,
    required WebDavClient client,
    required String relativePath,
  }) async {
    final root = WebDavClient.normalizeDirectoryUri(
      work.directoryUri == null || work.directoryUri!.isEmpty
          ? client.baseUri
          : Uri.parse(work.directoryUri!),
    );
    final segments = relativePath.isEmpty
        ? const <String>[]
        : relativePath.split('/');
    if (segments.length > 10 ||
        segments.any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw ArgumentError.value(relativePath, 'relativePath');
    }
    final uri = segments.isEmpty
        ? root
        : root.resolve('${segments.map(Uri.encodeComponent).join('/')}/');
    final entries = await client.listDirectory(uri);
    final cover = _pickPreferredCoverUrl(entries);
    final sorted =
        entries.where((entry) => !entry.name.startsWith('.')).toList()
          ..sort((a, b) {
            if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
            return compareNatural(a.name, b.name);
          });

    final nodes = <RemoteMediaFile>[];
    var hasSubtitle = false;
    for (final entry in sorted) {
      if (entry.name == audioDetailDocumentName) continue;
      final ext = path.posix.extension(entry.name).toLowerCase();
      final String? type;
      if (entry.isDirectory) {
        if (segments.length >= 10) continue;
        type = 'folder';
      } else if (isVideoMediaFile(entry.name)) {
        type = 'video';
      } else if (isSupportedMediaFile(entry.name)) {
        type = 'audio';
      } else if (remoteMediaSubtitleExtensions.contains(ext)) {
        type = 'text';
        hasSubtitle = true;
      } else if (_webDavTextExts.contains(ext)) {
        type = ext == '.pdf' ? 'pdf' : 'text';
      } else if (remoteMediaImageExtensions.contains(ext)) {
        type = 'image';
      } else {
        continue;
      }

      final url = entry.uri.toString();
      nodes.add(
        RemoteMediaFile(
          hash: _stableWorkId(url),
          title: entry.name,
          type: type,
          streamUrl: entry.isDirectory ? null : url,
          downloadUrl: entry.isDirectory ? null : url,
          lowQualityUrl: null,
          duration: Duration.zero,
          size: entry.isDirectory ? 0 : (entry.contentLength ?? 0),
          children: const <RemoteMediaFile>[],
          workId: 0,
          workTitle: work.title,
          sourceId: work.rjCode,
          relativePath: relativePath.isEmpty
              ? entry.name
              : '$relativePath/${entry.name}',
          workKey: work.uniqueKey,
        ),
      );
    }
    return (
      entries: List<RemoteMediaFile>.unmodifiable(nodes),
      discoveredCoverUrl: cover,
      hasSubtitle: hasSubtitle,
    );
  }

  Future<WebDavWorkDirectory> fetchWorkTree(
    Future<WebDavWorkDirectory> Function(String) loadDirectory,
  ) async {
    const maxConcurrentDirectories = 4;
    final directories = <String, WebDavWorkDirectory>{};
    final pendingPaths = <String>[''];
    for (var start = 0; start < pendingPaths.length;) {
      final end = start + maxConcurrentDirectories;
      final paths = pendingPaths.sublist(
        start,
        end < pendingPaths.length ? end : pendingPaths.length,
      );
      final loaded = await Future.wait(paths.map(loadDirectory));
      for (var index = 0; index < paths.length; index++) {
        final directory = directories[paths[index]] = loaded[index];
        pendingPaths.addAll(
          directory.entries
              .where((entry) => entry.isFolder)
              .map((entry) => entry.relativePath),
        );
      }
      start += paths.length;
    }

    var cover = directories['']!.discoveredCoverUrl;
    var hasSubtitle = false;
    List<RemoteMediaFile> build(String relativePath) {
      final directory = directories[relativePath]!;
      hasSubtitle |= directory.hasSubtitle;
      final tree = <RemoteMediaFile>[];
      for (final entry in directory.entries) {
        if (entry.isFolder) {
          final children = build(entry.relativePath);
          if (children.isNotEmpty) tree.add(entry.withChildren(children));
        } else {
          if (entry.isImage) cover ??= entry.streamUrl;
          tree.add(entry);
        }
      }
      return tree;
    }

    return (
      entries: build(''),
      discoveredCoverUrl: cover,
      hasSubtitle: hasSubtitle,
    );
  }

  static ({String rjCode, String circleName, String title})
  parseFolderWorkMetadata(String folderName) {
    final trimmed = folderName.trim();
    final rjCode = AudioDetail.findRjCodeInText(trimmed) ?? '';
    var working = trimmed;
    var circle = '';

    final circleMatch = _leadingBracketCirclePattern.firstMatch(working);
    if (circleMatch != null) {
      final candidateCircle = circleMatch.group(1)!.trim();
      if (AudioDetail.findRjCodeInText(candidateCircle) == null) {
        circle = candidateCircle;
        working = circleMatch.group(2)!.trim();
      }
    }

    if (rjCode.isNotEmpty) {
      working = working
          .replaceAll(
            RegExp('\\[?\\b${RegExp.escape(rjCode)}\\b\\]?', caseSensitive: false),
            '',
          )
          .trim();
      working = working.replaceFirst(RegExp(r'^[-_–—:\s]+'), '').trim();
    }
    return (
      rjCode: rjCode,
      circleName: circle,
      title: working.isEmpty ? trimmed : working,
    );
  }

  static RemoteLibraryWork _workFromEntry(
    String sourceId,
    WebDavEntry dir,
    ({String rjCode, String circleName, String title}) meta, {
    String? coverUrl,
    bool hasSubtitle = false,
    required Set<String> pinnedIds,
  }) {
    final uri = dir.uri.toString();
    final id = _stableWorkId(uri);
    return RemoteLibraryWork(
      sourceId: sourceId,
      workId: id,
      rjCode: meta.rjCode,
      title: meta.title,
      folderName: dir.name,
      circleName: meta.circleName,
      isPinned: pinnedIds.contains(id),
      coverUrl: coverUrl,
      hasSubtitle: hasSubtitle,
      directoryUri: uri,
      updatedAtMs: dir.lastModified?.millisecondsSinceEpoch ?? 0,
    );
  }

  static String? _pickPreferredCoverUrl(List<WebDavEntry> entries) {
    final images = entries
        .where(
          (e) =>
              !e.isDirectory &&
              remoteMediaImageExtensions.contains(
                path.posix.extension(e.name).toLowerCase(),
              ),
        )
        .toList(growable: false);
    if (images.isEmpty) return null;
    for (final keyword in const ['cover', 'main', 'folder', 'jacket', 'sam']) {
      for (final img in images) {
        if (img.name.toLowerCase().contains(keyword)) {
          return img.uri.toString();
        }
      }
    }
    return images.first.uri.toString();
  }

  static String syncWorkId(String workId, String username) =>
      username.trim().isEmpty
          ? workId
          : _stableWorkId('${username.trim()}\u0000$workId');

  static String _stableWorkId(String raw) =>
      sha256.convert(utf8.encode(raw)).toString().substring(0, 24);
}
