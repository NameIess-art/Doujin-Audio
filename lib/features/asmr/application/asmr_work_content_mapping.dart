import 'dart:io';
import 'package:path/path.dart' as path;

import '../../../core/media/music_track.dart';
import '../../../core/media/playback_media_reference.dart';
import '../../../core/media/path_display.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/work_text_document.dart';
import '../domain/asmr_models.dart';
import 'asmr_api_service.dart';
import 'asmr_download_manager.dart';
import 'asmr_download_planner.dart';

List<MusicTrack> flattenAsmrPlayableTracks(
  AsmrWork work,
  Iterable<AsmrTrackFile> roots,
) {
  final result = <MusicTrack>[];
  final workMetadata = work.toJson();
  final scripts = <Map<String, String>>[];
  final available = <Map<String, String>>[];
  final subtitleByStem = <String, AsmrTrackFile>{};
  final subtitlesByBaseName = <String, List<AsmrTrackFile>>{};

  void indexSubtitles(Iterable<AsmrTrackFile> nodes) {
    for (final node in nodes) {
      final url = node.streamUrl ?? node.downloadUrl;
      if (url != null && PathMatcher.isRemoteUri(url)) {
        final entry = {
          'url': url,
          'name': node.title,
          'path': node.relativePath,
        };
        if (node.isSubtitle) available.add(entry);
        if (const {
          '.txt',
          '.md',
        }.contains(path.extension(node.title).toLowerCase())) {
          scripts.add(entry);
        }
      }
      if (node.isSubtitle) {
        subtitleByStem.putIfAbsent(node.stemKey, () => node);
        subtitlesByBaseName
            .putIfAbsent(node.baseNameStem, () => <AsmrTrackFile>[])
            .add(node);
      }
      if (node.children.isNotEmpty) {
        indexSubtitles(node.children);
      }
    }
  }

  Map<String, Object?> remoteMetadataForTrack(
    AsmrTrackFile node,
    PlaybackMediaReference reference,
  ) {
    final metadata = Map<String, Object?>.from(workMetadata);
    if (reference.isHls || reference.isChapter) {
      metadata['mediaReference'] = reference.toJson();
    }
    if (scripts.isNotEmpty) metadata['availableScripts'] = scripts;
    if (available.isNotEmpty) metadata['availableSubtitles'] = available;
    metadata['trackRelativePath'] = node.relativePath;
    metadata['trackStableKey'] = node.stableKey;
    metadata['trackDirectoryPath'] = path.dirname(node.relativePath);
    final subtitle =
        subtitleByStem[node.stemKey] ??
        switch (subtitlesByBaseName[node.baseNameStem]) {
          final List<AsmrTrackFile> matches when matches.length == 1 =>
            matches.first,
          _ => null,
        };
    final subtitleUrl = (subtitle?.streamUrl ?? subtitle?.downloadUrl ?? '')
        .trim();
    if (subtitleUrl.isEmpty) {
      return metadata;
    }
    metadata['subtitleUrl'] = subtitleUrl;
    metadata['subtitleExtension'] = subtitle!.resolvedExtension;
    metadata['subtitleSourcePath'] = subtitle.relativePath;
    metadata['subtitleTitle'] = subtitle.title;
    return metadata;
  }

  indexSubtitles(roots);

  void visit(Iterable<AsmrTrackFile> nodes) {
    for (final node in nodes) {
      if (node.isAudio) {
        final usesOfficialMedia = <String?>[
          node.streamUrl,
          node.downloadUrl,
          node.lowQualityUrl,
        ].any(AsmrApiService.isOfficialMediaUrl);
        final reference = PlaybackMediaReference.parse(node.streamUrl ?? '');
        final metadata = remoteMetadataForTrack(node, reference);
        if (reference.isHls) {
          // The original download is already one chapter. It cannot be a
          // candidate for a whole-work HLS URI carrying chapter offsets.
          metadata['playbackUrls'] = [node.streamUrl!];
          metadata['fullQualityPlaybackUrls'] = [node.streamUrl!];
        }
        final track = node.toMusicTrack(
          groupTitleOverride: work.title,
          remoteCoverUrl: work.preferredCoverUrl,
          remoteMetadataKind:
              reference.isHls ||
                  work.preferredResource.source ==
                      AsmrCatalogSource.japaneseAsmr
              ? 'jp-asmr'
              : 'asmr.one',
          remoteMetadata: metadata,
          preferredPlaybackUrls: usesOfficialMedia
              ? AsmrApiService.mediaStreamUrlsForHash(node.hash)
              : const <String>[],
        );
        if (track.path.isNotEmpty) {
          result.add(track);
        }
        continue;
      }
      if (node.children.isNotEmpty) {
        visit(node.children);
      }
    }
  }

  visit(roots);
  return result;
}

List<WorkTextFile> collectAsmrWorkTextFiles(
  Iterable<AsmrTrackFile> tree, {
  AsmrDownloadManager? downloadManager,
  String? workKey,
}) {
  final result = <WorkTextFile>[];
  final task = workKey != null ? downloadManager?.getTask(workKey) : null;
  final destinationRoot = task?.destinationRoot;
  final workFolderName = task?.workFolderName;

  void visit(Iterable<AsmrTrackFile> nodes) {
    for (final node in nodes) {
      if (node.isFolder) {
        visit(node.children);
      } else if (node.isText) {
        String? localPath;
        if (destinationRoot != null &&
            destinationRoot.isNotEmpty &&
            workFolderName != null &&
            workFolderName.isNotEmpty &&
            !PathMatcher.isContentUri(destinationRoot)) {
          try {
            // Match new flattened outputs and files saved by older tasks.
            final flattened = PathDisplay.withoutJapaneseAsmrSiteFolder(
              node.relativePath,
            );
            for (final relativePath in {
              ?task!.actualOutputPaths[node.relativePath],
              task.actualOutputPaths[flattened] ?? flattened,
              node.relativePath,
            }) {
              final candidate = const AsmrDownloadPlanner()
                  .resolveLocalPathWithin(task.workRootPath, relativePath);
              if (File(candidate).existsSync()) {
                localPath = candidate;
                break;
              }
            }
          } on FormatException {
            // A malformed remote filename can still be opened through its URL.
          }
        }

        final usesOfficialMedia = <String?>[
          node.streamUrl,
          node.downloadUrl,
          node.lowQualityUrl,
        ].any(AsmrApiService.isOfficialMediaUrl);

        final urls = <String>[
          node.downloadUrl ?? '',
          node.streamUrl ?? '',
          if (usesOfficialMedia)
            ...AsmrApiService.mediaDownloadUrlsForHash(node.hash),
          if (usesOfficialMedia)
            ...AsmrApiService.mediaStreamUrlsForHash(node.hash),
        ].where((url) => url.trim().isNotEmpty).toSet().toList(growable: false);

        final resolvedPath = localPath ?? urls.firstOrNull ?? '';
        if (resolvedPath.isNotEmpty) {
          result.add(
            WorkTextFile(
              name: node.title,
              relativePath: node.relativePath,
              path: resolvedPath,
              fallbackUrls: localPath == null
                  ? urls.skip(1).toList(growable: false)
                  : const [],
            ),
          );
        }
      }
    }
  }

  visit(tree);
  return result;
}
