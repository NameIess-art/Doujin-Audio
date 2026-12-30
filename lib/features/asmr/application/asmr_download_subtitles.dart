import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../../../core/media/path_matcher.dart';
import '../../../core/media/subtitle_parser.dart';
import '../domain/asmr_download.dart';
import 'asmr_download_cleanup.dart';
import 'asmr_download_io.dart';
import 'asmr_download_models.dart';
import 'asmr_download_planner.dart';

typedef DownloadSubtitle = ({
  String audio,
  String extension,
  Uint8List bytes,
  bool primary,
});
typedef DownloadSubtitleReader =
    Stream<DownloadSubtitle> Function(AsmrDownloadTaskSnapshot task);

extension DownloadSubtitleOutput on AsmrDownloadOutputStore {
  // The subtitle writer chooses the primary or alternate filename and adds
  // only newly created paths. Bind that choice to the original source bytes.
  Stream<DownloadSubtitle> trackSubtitles(
    AsmrDownloadTaskSnapshot task,
    DownloadSubtitleReader read,
  ) async* {
    final id = task.work.workKey;
    final paths = createdOutputPaths[id]!;
    await for (final subtitle in read(task)) {
      final count = paths.length;
      yield subtitle;
      if (paths.length > count) {
        recordCreatedBytes(id, paths.last, subtitle.bytes);
      }
    }
  }

  Future<void> saveDownloadSubtitles(
    AsmrDownloadTaskSnapshot task,
    DownloadSubtitleReader read,
    void Function() checkCancelled,
  ) async {
    const planner = AsmrDownloadPlanner();
    final root = task.workRootPath;
    final saf = PathMatcher.isContentUri(root);
    final seen = <(String, String)>{};
    Map<String, String>? documents;
    await for (final file in read(task)) {
      checkCancelled();
      if (!supportedSubtitleExtensions.contains(file.extension)) {
        throw const FormatException('Invalid subtitle extension');
      }
      final audio = planner.validatedDownloadRelativePath(file.audio);
      final digest = sha256.convert(file.bytes).toString();
      if (!seen.add((audio, digest))) continue;
      // Derive the stem after local filename sanitization and truncation.
      final stem = path.posix.withoutExtension(
        saf ? audio : planner.localRelativePath(audio),
      );
      final alternate =
          '$stem.online.${digest.substring(0, 12)}${file.extension}';
      for (final relative in ['$stem${file.extension}', alternate]) {
        final target = saf
            ? planner.joinFolderPath(root, relative)
            : path.join(root, relative.replaceAll('/', path.separator));
        final local = saf ? null : localDownloadFile(target);
        final exists = local != null
            ? await local.exists()
            : await gateway.documentPathExists(target);
        if (exists) {
          if (local != null) {
            if (await local.length() == file.bytes.length &&
                listEquals(await local.readAsBytes(), file.bytes)) {
              break;
            }
          } else {
            documents ??= {
              for (final entry in await gateway.discoverWorkTexts(root))
                if (entry['relativePath'] != null && entry['path'] != null)
                  entry['relativePath']!.toLowerCase(): entry['path']!,
            };
            final uri = documents[relative.toLowerCase()];
            if (uri != null &&
                listEquals(await gateway.readDocumentBytes(uri), file.bytes)) {
              break;
            }
          }
          if (relative != alternate) continue;
          throw FileSystemException(
            'Subtitle already exists with different content',
            target,
          );
        }

        if (!file.primary && relative != alternate) continue;
        final parent =
            local?.parent ??
            (await persistentStagingFile(root, relative)).parent;
        await parent.create(recursive: true);
        final temp = await parent.createTemp('.subtitle-');
        try {
          final staging = await File(
            path.join(temp.path, 'subtitle'),
          ).writeAsBytes(file.bytes, flush: true);
          checkCancelled();
          final created = local != null
              ? await commitLocalDownloadedFile(
                  staging: staging,
                  target: local,
                  conflictPolicy: AsmrDownloadConflictPolicy.skip,
                )
              : await gateway.copyFileToFolder(
                  sourcePath: staging.path,
                  folder: root,
                  relativePath: relative,
                  overwrite: false,
                );
          if (!created) {
            throw FileSystemException(
              'Cannot save downloaded subtitle',
              target,
            );
          }
          createdOutputPaths[task.work.workKey]!.add(target);
        } finally {
          await temp.delete(recursive: true);
        }
        break;
      }
    }
  }
}
