import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/path_display.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../asmr/presentation/asmr_download_page.dart';
import 'library_providers.dart';
import 'package:path/path.dart' as path;
import '../../../core/media/path_matcher.dart';

({String destinationRoot, String workFolderName}) resolveWorkFolderDestination(
  AudioDetailTarget target,
) {
  final isWindows =
      RegExp(r'^(?:[A-Za-z]:[\\/]|\\\\)').hasMatch(target.targetPath) ||
      target.targetPath.contains(r'\');
  final pContext = isWindows ? path.windows : path.context;
  final folderPath = target.isLibraryRootFolder
      ? target.targetPath
      : (PathMatcher.parentPath(target.targetPath) ??
            pContext.dirname(target.targetPath));

  if (PathMatcher.isContentUri(folderPath)) {
    if (folderPath.contains('::')) {
      final marker = folderPath.indexOf('::');
      final base = folderPath.substring(0, marker);
      final rel = folderPath
          .substring(marker + 2)
          .replaceAll(r'\', '/')
          .replaceAll(RegExp(r'/+$'), '');
      if (rel.contains('/')) {
        final lastSlash = rel.lastIndexOf('/');
        final parentRel = rel.substring(0, lastSlash);
        final folderName = rel.substring(lastSlash + 1);
        return (
          destinationRoot: parentRel.isEmpty ? base : '$base::$parentRel',
          workFolderName: folderName,
        );
      }
      return (destinationRoot: base, workFolderName: rel);
    }
    final parent = PathMatcher.parentPath(folderPath) ?? folderPath;
    final folderName = PathDisplay.folderName(folderPath);
    return (destinationRoot: parent, workFolderName: folderName);
  }

  var sanitized = folderPath.trim();
  while (sanitized.length > 1 &&
      (sanitized.endsWith('/') || sanitized.endsWith(r'\')) &&
      !sanitized.endsWith(':/') &&
      !sanitized.endsWith(r':\')) {
    sanitized = sanitized.substring(0, sanitized.length - 1);
  }
  final normalized = pContext.normalize(sanitized);
  final destinationRoot = pContext.dirname(normalized);
  final workFolderName = pContext.basename(normalized);
  return (
    destinationRoot: destinationRoot,
    workFolderName: workFolderName.isEmpty ? normalized : workFolderName,
  );
}

String? resolveAudioTargetRjCode(
  AudioDetailTarget target,
  AudioDetail? detail,
) =>
    AudioDetail.findRjCodeInText(detail?.rjCode ?? '') ??
    AudioDetail.findRjCodeInText(PathDisplay.folderName(target.targetPath)) ??
    AudioDetail.findRjCodeInText(target.targetPath) ??
    AudioDetail.findRjCodeInText(detail?.workTitle ?? '');

Future<void> downloadAudioTargetFromAsmr({
  required BuildContext context,
  required WidgetRef ref,
  required AudioDetailTarget target,
}) async {
  final origin = readAppRoute(context);
  final i18n = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(appLanguageProviderInstanceProvider);

  final detail = ref.read(libraryFacadeProvider).resolvedAudioDetail(target);
  var rjCode = resolveAudioTargetRjCode(target, detail);

  if (rjCode == null) {
    try {
      final loaded = await ref
          .read(libraryFacadeProvider)
          .loadAudioDetail(target);
      rjCode = resolveAudioTargetRjCode(target, loaded.detail);
    } catch (_) {
      // Best-effort load.
    }
  }

  if (!context.mounted || origin?.isCurrent == false) return;

  if (rjCode == null || rjCode.isEmpty) {
    showAppSnackBar(
      context,
      i18n.tr('audio_detail_missing_rj_for_download'),
      tone: AppFeedbackTone.warning,
    );
    return;
  }

  final effectiveRjCode = rjCode;
  final destination = resolveWorkFolderDestination(target);

  await Navigator.of(context).push<AsmrDownloadPageResult>(
    buildAppPageRoute<AsmrDownloadPageResult>(
      context: context,
      child: AsmrDownloadPage(
        initialRjCode: effectiveRjCode,
        customDestinationRoot: destination.destinationRoot,
        customWorkFolderName: destination.workFolderName,
      ),
    ),
  );
}
