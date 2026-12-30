import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/path_display.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
import '../application/library_archive_import_service.dart';
import '../application/library_scan_coordinator.dart';
import '../application/library_scanner_service.dart';
import 'library_providers.dart';
import 'library_scan_feedback.dart';

const String _chooseOtherFolderSentinel = '__choose_other_folder__';

String archiveImportErrorKey(ArchiveImportErrorCode code) => switch (code) {
  ArchiveImportErrorCode.unsupportedFormat => 'import_archive_error_unsupported',
  ArchiveImportErrorCode.unsupportedFeature =>
    'import_archive_error_unsupported_feature',
  ArchiveImportErrorCode.corruptArchive => 'import_archive_error_corrupt',
  ArchiveImportErrorCode.emptyArchive => 'import_archive_error_empty',
  ArchiveImportErrorCode.unsafePath => 'import_archive_error_unsafe',
  ArchiveImportErrorCode.tooManyEntries ||
  ArchiveImportErrorCode.tooLarge => 'import_archive_error_too_large',
  ArchiveImportErrorCode.destinationUnavailable ||
  ArchiveImportErrorCode.ioError => 'import_archive_error_failed',
};

Future<String?> _pickDestinationDirectory({
  required TargetPlatform platform,
  required String dialogTitle,
}) async {
  if (platform == TargetPlatform.android) {
    try {
      final folder = await FileCachePlatformGateway.instance.pickAudioFolder();
      if (folder != null && folder.isNotEmpty) return folder;
      return null;
    } on PlatformException {
      // Fall through to FilePicker if the native SAF picker fails.
    }
  }
  return FilePicker.getDirectoryPath(dialogTitle: dialogTitle);
}

Future<String?> _chooseArchiveDestination(
  BuildContext context, {
  required AppLanguageProvider i18n,
  required List<String> watchedLibraries,
}) async {
  final platform = Theme.of(context).platform;
  if (watchedLibraries.isEmpty) {
    return _pickDestinationDirectory(
      platform: platform,
      dialogTitle: i18n.tr('import_archive_choose_destination'),
    );
  }
  final selection = await showAppDialog<String>(
    context: context,
    maxWidth: AppModalWidth.standard,
    builder: (dialogContext) {
      final cs = Theme.of(dialogContext).colorScheme;
      final tilePlatform = Theme.of(dialogContext).platform;
      return AppDialog(
        title: i18n.tr('import_archive_choose_destination'),
        icon: Icons.folder_zip_rounded,
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < watchedLibraries.length; i++) ...[
              if (i > 0) const SizedBox(height: AppSpacing.xxs),
              AppEntryInkWell(
                borderRadius: BorderRadius.circular(
                  AppDesignTokens.of(context).radiusCard,
                ),
                onTap: () =>
                    Navigator.of(dialogContext).pop(watchedLibraries[i]),
                child: ListTile(
                  contentPadding: AppControlMetrics.modalTilePadding,
                  minTileHeight: AppControlMetrics.modalTileMinHeight(
                    tilePlatform,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      AppDesignTokens.of(context).radiusCard,
                    ),
                  ),
                  leading: Icon(Icons.folder_rounded, color: cs.primary),
                  title: Text(
                    PathDisplay.folderName(watchedLibraries[i]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    PathDisplay.displayPathFor(watchedLibraries[i]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.xxs),
            AppEntryInkWell(
              borderRadius: BorderRadius.circular(
                AppDesignTokens.of(context).radiusCard,
              ),
              onTap: () =>
                  Navigator.of(dialogContext).pop(_chooseOtherFolderSentinel),
              child: ListTile(
                contentPadding: AppControlMetrics.modalTilePadding,
                minTileHeight: AppControlMetrics.modalTileMinHeight(
                  tilePlatform,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    AppDesignTokens.of(context).radiusCard,
                  ),
                ),
                leading: Icon(
                  Icons.create_new_folder_rounded,
                  color: cs.primary,
                ),
                title: Text(i18n.tr('import_archive_choose_other_folder')),
              ),
            ),
          ],
        ),
        actions: AppDialogActions(
          children: [
            AppSecondaryButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              label: i18n.tr('cancel'),
            ),
          ],
        ),
      );
    },
  );
  if (selection == null || !context.mounted) return null;
  if (selection == _chooseOtherFolderSentinel) {
    return _pickDestinationDirectory(
      platform: platform,
      dialogTitle: i18n.tr('import_archive_choose_destination'),
    );
  }
  return selection;
}

Future<void> runLibraryArchiveImportFlow({
  required BuildContext context,
  required WidgetRef ref,
  required LibraryScanCoordinator scanCoordinator,
  LibraryArchiveImportService? service,
}) async {
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  final catalog = ref.read(libraryFacadeProvider);
  if (catalog.isScanning) return;

  FilePickerResult? picked;
  try {
    picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['zip'],
      dialogTitle: i18n.tr('import_archive_choose_file'),
    );
  } catch (error, stackTrace) {
    AppLogService.error(
      'library_archive_pick_failed',
      error: error,
      stackTrace: stackTrace,
    );
    if (context.mounted) {
      showAppSnackBar(
        context,
        i18n.tr('import_archive_error_failed'),
        tone: AppFeedbackTone.destructive,
      );
    }
    return;
  }
  if (!context.mounted || picked == null || picked.files.isEmpty) return;

  final archivePath = picked.files.first.path;
  if (archivePath == null || archivePath.trim().isEmpty) {
    showAppSnackBar(
      context,
      i18n.tr('import_archive_error_failed'),
      tone: AppFeedbackTone.destructive,
    );
    return;
  }

  String? destinationRoot;
  try {
    destinationRoot = await _chooseArchiveDestination(
      context,
      i18n: i18n,
      watchedLibraries: catalog.watchedLibraries,
    );
  } catch (error, stackTrace) {
    AppLogService.error(
      'library_archive_destination_failed',
      error: error,
      stackTrace: stackTrace,
    );
    if (context.mounted) {
      showAppSnackBar(
        context,
        i18n.tr('import_archive_error_failed'),
        tone: AppFeedbackTone.destructive,
      );
    }
    return;
  }
  if (!context.mounted ||
      destinationRoot == null ||
      destinationRoot.trim().isEmpty) {
    return;
  }

  final importService = service ?? LibraryArchiveImportService();
  final outcome = await showAppDialog<_ArchiveImportOutcome>(
    context: context,
    barrierDismissible: false,
    maxWidth: AppModalWidth.standard,
    builder: (dialogContext) => _ArchiveImportProgressDialog(
      archivePath: archivePath,
      destinationRoot: destinationRoot!,
      importService: importService,
      i18n: i18n,
    ),
  );
  if (!context.mounted || outcome == null) return;

  if (outcome.cancelled) {
    showAppSnackBar(context, i18n.tr('import_archive_cancelled'));
    return;
  }
  if (outcome.errorKey != null) {
    showAppSnackBar(
      context,
      i18n.tr(outcome.errorKey!),
      tone: AppFeedbackTone.destructive,
    );
    return;
  }

  final result = outcome.result!;
  final labels = LibraryScanPresentationMapper.labels(i18n);
  LibraryScanOutcome? scanOutcome;
  try {
    scanOutcome = await scanCoordinator.registerImportedArchive(
      catalog: catalog,
      labels: labels,
      destinationRoot: result.destinationRoot,
      workFolderPath: result.workFolderPath,
      workFolderName: result.workFolderName,
      detectedRjCode: result.detectedRjCode,
    );
  } catch (error, stackTrace) {
    AppLogService.error(
      'library_archive_scan_failed',
      error: error,
      stackTrace: stackTrace,
    );
    if (context.mounted) {
      showAppSnackBar(
        context,
        i18n.tr('import_failed_next_step'),
        tone: AppFeedbackTone.destructive,
      );
    }
    return;
  }

  if (!context.mounted) return;
  final scanSucceeded =
      scanOutcome != null &&
      switch (scanOutcome.code) {
        LibraryScanOutcomeCode.importAdded ||
        LibraryScanOutcomeCode.libraryImported ||
        LibraryScanOutcomeCode.refreshAdded ||
        LibraryScanOutcomeCode.refreshNoChanges => true,
        _ => false,
      };
  if (!scanSucceeded) {
    final feedback = scanOutcome == null
        ? null
        : LibraryScanPresentationMapper.feedback(scanOutcome, i18n);
    showAppSnackBar(
      context,
      feedback?.message ?? i18n.tr('import_failed_next_step'),
      tone: feedback?.tone ?? AppFeedbackTone.warning,
      icon: feedback?.icon,
    );
    return;
  }

  final message = result.detectedRjCode != null &&
          result.detectedRjCode!.isNotEmpty
      ? i18n.tr('import_archive_success_rj', {
          'name': result.workFolderName,
          'rj': result.detectedRjCode!,
          'files': result.extractedFileCount,
        })
      : i18n.tr('import_archive_success', {
          'name': result.workFolderName,
          'files': result.extractedFileCount,
        });
  showAppSnackBar(context, message, icon: Icons.folder_zip_rounded);
}

final class _ArchiveImportOutcome {
  const _ArchiveImportOutcome.success(this.result)
    : cancelled = false,
      errorKey = null;
  const _ArchiveImportOutcome.cancelled()
    : result = null,
      cancelled = true,
      errorKey = null;
  const _ArchiveImportOutcome.error(this.errorKey)
    : result = null,
      cancelled = false;

  final ArchiveImportResult? result;
  final bool cancelled;
  final String? errorKey;
}

class _ArchiveImportProgressDialog extends StatefulWidget {
  const _ArchiveImportProgressDialog({
    required this.archivePath,
    required this.destinationRoot,
    required this.importService,
    required this.i18n,
  });

  final String archivePath;
  final String destinationRoot;
  final LibraryArchiveImportService importService;
  final AppLanguageProvider i18n;

  @override
  State<_ArchiveImportProgressDialog> createState() =>
      _ArchiveImportProgressDialogState();
}

class _ArchiveImportProgressDialogState
    extends State<_ArchiveImportProgressDialog> {
  final ArchiveImportCancelToken _cancelToken = ArchiveImportCancelToken();
  ArchiveImportProgress _progress = const ArchiveImportProgress(
    extractedFiles: 0,
    totalFiles: 0,
    extractedBytes: 0,
  );
  bool _cancelling = false;
  _ArchiveImportOutcome? _completedOutcome;
  bool _popped = false;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  void _tryClose(_ArchiveImportOutcome outcome) {
    if (!mounted || _popped) return;
    final route = readAppRoute(context);
    if (route?.isCurrent == true) {
      _popped = true;
      Navigator.of(context).pop(outcome);
    }
  }

  Future<void> _run() async {
    _ArchiveImportOutcome outcome;
    try {
      final result = await widget.importService.importZipArchive(
        archivePath: widget.archivePath,
        destinationRoot: widget.destinationRoot,
        cancelToken: _cancelToken,
        onProgress: (progress) {
          if (mounted) {
            setState(() => _progress = progress);
          }
        },
      );
      outcome = _ArchiveImportOutcome.success(result);
    } on ArchiveImportCancelled {
      outcome = const _ArchiveImportOutcome.cancelled();
    } on ArchiveImportException catch (error) {
      outcome = _ArchiveImportOutcome.error(archiveImportErrorKey(error.code));
    } catch (error, stackTrace) {
      AppLogService.error(
        'library_archive_import_failed',
        error: error,
        stackTrace: stackTrace,
      );
      outcome = const _ArchiveImportOutcome.error('import_archive_error_failed');
    }
    if (!mounted) return;
    setState(() => _completedOutcome = outcome);
    _tryClose(outcome);
  }

  @override
  Widget build(BuildContext context) {
    final i18n = widget.i18n;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final archiveName = path.basename(widget.archivePath);
    final finished = _completedOutcome;
    if (finished != null && !_popped && readAppRoute(context)?.isCurrent == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _tryClose(finished));
    }
    return PopScope(
      canPop: finished != null,
      child: AppDialog(
        title: i18n.tr('import_archive_extracting'),
        icon: Icons.folder_zip_rounded,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              archiveName,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            LinearProgressIndicator(
              value: _progress.fraction,
              minHeight: 6,
              borderRadius: BorderRadius.circular(tokens.radiusCapsule),
            ),
            const SizedBox(height: AppSpacing.xs),
            if (_progress.totalFiles > 0)
              Text(
                i18n.tr('import_archive_progress', {
                  'done': _progress.extractedFiles,
                  'total': _progress.totalFiles,
                }),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            if (_progress.currentEntryName.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.micro),
              Text(
                _progress.currentEntryName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
        actions: AppDialogActions(
          children: [
            if (finished != null)
              AppPrimaryButton(
                onPressed: () => _tryClose(finished),
                label: i18n.tr('close'),
              )
            else
              AppSecondaryButton(
                isDestructive: true,
                onPressed: _cancelling
                    ? null
                    : () {
                        setState(() => _cancelling = true);
                        _cancelToken.cancel();
                      },
                label: i18n.tr('cancel'),
              ),
          ],
        ),
      ),
    );
  }
}
