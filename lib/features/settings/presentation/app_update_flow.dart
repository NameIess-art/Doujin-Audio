import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../../app/theme/app_design_tokens.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/platform/app_platform.dart';
import '../../../core/ui/permission_action_controller.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/top_page_header.dart' show AppLoadingTitle;
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_feedback.dart';
import '../application/app_update_service.dart';

class AppUpdateFlow {
  AppUpdateFlow({
    PermissionActionController? permissionController,
    required AppLanguageProvider languageProvider,
    required AppUpdateService updateService,
    Future<AppUpdateInfo> Function()? checkLatest,
  }) : _permissionController = permissionController,
       _languageProvider = languageProvider,
       _updateService = updateService,
       _checkLatest = checkLatest ?? updateService.checkLatest;

  final PermissionActionController? _permissionController;
  final AppLanguageProvider _languageProvider;
  final AppUpdateService _updateService;
  final Future<AppUpdateInfo> Function() _checkLatest;

  Future<void> checkAndPresent({
    required BuildContext context,
    required UiOperationService operations,
    bool automatic = false,
    ValueChanged<AppUpdateInfo>? onInfo,
  }) async {
    if (operations.isBusy(UiOperationScope.settingsUpdate)) return;
    final i18n = _languageProvider;
    AppUpdateInfo info;
    try {
      info = await operations.run<AppUpdateInfo>(
        scope: UiOperationScope.settingsUpdate,
        labelKey: 'loading_dot',
        cancelPrevious: false,
        task: (_) => _checkLatest(),
      );
      onInfo?.call(info);
    } catch (error, stackTrace) {
      AppLogService.warning(
        'update_check_failed automatic=$automatic',
        error: error,
        stackTrace: stackTrace,
      );
      if (!automatic && context.mounted) {
        showAppSnackBar(
          context,
          i18n.tr('update_check_failed_next_step'),
          tone: AppFeedbackTone.destructive,
          title: i18n.tr('update_check_failed'),
          icon: Icons.cloud_off_rounded,
          actionLabel: i18n.tr('retry'),
          onAction: () => unawaited(
            checkAndPresent(
              context: context,
              operations: operations,
              onInfo: onInfo,
            ),
          ),
          duration: const Duration(seconds: 6),
        );
      }
      return;
    }

    if (!context.mounted) return;
    if (!info.isUpdateAvailable) {
      if (!automatic) _showNoUpdateFeedback(context, info, i18n);
      return;
    }
    await _showUpdateDialog(context, operations, info);
  }

  void _showNoUpdateFeedback(
    BuildContext context,
    AppUpdateInfo info,
    AppLanguageProvider i18n,
  ) {
    final messageKey = switch (info.status) {
      AppUpdateStatus.noCompatibleRelease => 'update_no_compatible_release',
      AppUpdateStatus.missingAsset => 'update_missing_asset',
      AppUpdateStatus.missingChecksum => 'update_missing_checksum',
      _ => 'no_updates_available',
    };
    showAppSnackBar(
      context,
      i18n.tr(messageKey),
      tone: info.status == AppUpdateStatus.upToDate
          ? AppFeedbackTone.success
          : AppFeedbackTone.warning,
      icon: info.status == AppUpdateStatus.upToDate
          ? Icons.verified_rounded
          : Icons.info_outline_rounded,
    );
  }

  Future<void> _showUpdateDialog(
    BuildContext context,
    UiOperationService operations,
    AppUpdateInfo info,
  ) async {
    final i18n = _languageProvider;
    final asset = info.assetName?.trim() ?? '';
    final name = info.releaseName?.trim() ?? '';
    final published = info.publishedAt?.toLocal();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    String version(String value) => value.startsWith('v') ? value : 'v$value';
    final shouldDownload = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AppDialog(
        title: i18n.tr('latest_version_available'),
        icon: Icons.system_update_rounded,
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(
              '${version(info.currentVersion.versionName)} → ${version(info.latestVersionName)}',
              style: theme.textTheme.titleLarge?.copyWith(
                color: cs.primary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (published != null)
              Text(
                MaterialLocalizations.of(
                  dialogContext,
                ).formatMediumDate(published),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            if (name.isNotEmpty &&
                name != info.tagName &&
                name != info.latestVersionName)
              Text(name, maxLines: 3, overflow: TextOverflow.ellipsis),
            if (asset.isNotEmpty)
              DecoratedBox(
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(
                    AppDesignTokens.of(dialogContext).radiusCapsule,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Text(asset, style: theme.textTheme.bodySmall),
                ),
              ),
            if (info.releaseUrl.trim().isNotEmpty)
              AppLabelledButton(
                TextButton.icon,
                style: appCompactTextButtonStyle(platform: theme.platform),
                onPressed: () => unawaited(
                  _openReleasePageWithFeedback(dialogContext, info.releaseUrl),
                ),
                label: Text(i18n.tr('open_release_page')),
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
              ),
          ],
        ),
        actions: AppDialogActions(
          children: [
            AppSecondaryButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              label: i18n.tr('later'),
            ),
            AppPrimaryButton(
              onPressed: info.canDownload && asset.isNotEmpty
                  ? () => Navigator.of(dialogContext).pop(true)
                  : null,
              label: i18n.tr('download_update'),
              icon: Icons.download_rounded,
            ),
          ],
        ),
      ),
    );
    if (shouldDownload != true || !context.mounted || !info.canDownload) {
      return;
    }
    if (AppPlatform.isAndroid) {
      await _ensureInstallPermission(
        context,
        () => _downloadAndInstall(context, operations, info),
      );
      return;
    }
    await _downloadAndInstall(context, operations, info);
  }

  Future<bool> _ensureInstallPermission(
    BuildContext context,
    Future<void> Function() onGranted, {
    VoidCallback? onCancelled,
  }) {
    final controller = _permissionController;
    if (controller == null) return Future<bool>.value(false);
    final i18n = _languageProvider;
    return controller.ensureGrantedAndRun(
      context: context,
      title: i18n.tr('install_permission_title'),
      message: i18n.tr('install_permission_message'),
      confirmLabel: i18n.tr('go_settings'),
      cancelLabel: i18n.tr('cancel'),
      isGranted: _updateService.canInstallUnknownApps,
      openSettings: _updateService.openInstallPermissionSettings,
      onGranted: onGranted,
      onCancelled: onCancelled,
    );
  }

  Future<void> _downloadAndInstall(
    BuildContext context,
    UiOperationService operations,
    AppUpdateInfo info,
  ) async {
    final i18n = _languageProvider;
    if (operations.isBusy(UiOperationScope.settingsUpdate)) return;
    VoidCallback? dismissProgress;
    var downloadFinished = false;
    final progressChanges = operations.changes.where(
      (scope) => scope == UiOperationScope.settingsUpdate,
    );
    unawaited(
      showAppDialog<void>(
        context: context,
        barrierDismissible: false,
        onDismissReady: (dismiss) {
          if (downloadFinished) {
            WidgetsBinding.instance.addPostFrameCallback((_) => dismiss());
            return;
          }
          dismissProgress = dismiss;
        },
        builder: (dialogContext) => PopScope<void>(
          canPop: false,
          child: StreamBuilder<UiOperationScope>(
            stream: progressChanges,
            builder: (context, _) {
              final progress = operations
                  .operationFor(UiOperationScope.settingsUpdate)
                  .progress;
              return AppDialog(
                icon: Icons.download_rounded,
                title: i18n.tr('downloading_update', {
                  'percent': progress == null
                      ? '--'
                      : '${(progress * 100).round()}',
                }),
                scrollable: true,
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 12,
                  children: [
                    AppLoadingTitle(
                      loading: progress == null,
                      child: Text(
                        info.assetName?.trim() ?? '',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    LinearProgressIndicator(
                      value: progress,
                      minHeight: 4,
                      borderRadius: BorderRadius.circular(
                        AppDesignTokens.of(dialogContext).radiusCapsule,
                      ),
                    ),
                  ],
                ),
                actions: AppDialogActions(
                  children: [
                    AppSecondaryButton(
                      label: i18n.tr('update_cancel_download'),
                      onPressed: () {
                        if (!downloadFinished) _updateService.cancelDownload();
                      },
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
    File updateFile;
    try {
      updateFile = await operations
          .run<File>(
            scope: UiOperationScope.settingsUpdate,
            labelKey: 'downloading_update',
            task: (progress) => _updateService.downloadUpdate(
              info,
              onProgress: (value) {
                if (value != null) progress.report(value);
              },
            ),
          )
          .whenComplete(() {
            downloadFinished = true;
            dismissProgress?.call();
          });
    } on AppUpdateDownloadCancelledException {
      operations.clear(UiOperationScope.settingsUpdate);
      if (context.mounted) {
        showAppSnackBar(
          context,
          i18n.tr('update_download_cancelled'),
          duration: const Duration(seconds: 3),
        );
      }
      return;
    } catch (error, stackTrace) {
      final checksumFailed = error is AppUpdateChecksumException;
      AppLogService.error(
        'update_download_or_verification_failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (!context.mounted) {
        operations.clear(UiOperationScope.settingsUpdate);
        return;
      }
      operations.clear(UiOperationScope.settingsUpdate);
      showAppSnackBar(
        context,
        i18n.tr(
          checksumFailed
              ? 'update_checksum_failed_next_step'
              : 'update_download_failed_next_step',
        ),
        title: i18n.tr(
          checksumFailed ? 'update_checksum_failed' : 'update_download_failed',
        ),
        tone: AppFeedbackTone.destructive,
        icon: Icons.error_outline_rounded,
        duration: const Duration(seconds: 8),
        actionLabel: i18n.tr('retry'),
        onAction: () {
          if (context.mounted) {
            unawaited(_downloadAndInstall(context, operations, info));
          }
        },
        secondaryActionLabel: i18n.tr('open_release_page'),
        onSecondaryAction: () =>
            unawaited(_openReleasePageWithFeedback(context, info.releaseUrl)),
      );
      return;
    }

    if (!context.mounted) {
      _updateService.releaseDownloadedUpdate(updateFile);
      return;
    }
    final displayFileName = info.assetName?.trim().isNotEmpty == true
        ? info.assetName!.trim()
        : updateFile.path.split(RegExp(r'[\\/]')).last;
    showAppSnackBar(
      context,
      i18n.tr('update_install_preparing_message', {
        'version': info.latestVersionName,
        'path': displayFileName,
      }),
      title: i18n.tr('update_install_preparing_title'),
      icon: Icons.system_update_alt_rounded,
      duration: const Duration(seconds: 8),
    );
    await _install(context, operations, updateFile);
  }

  Future<void> _install(
    BuildContext context,
    UiOperationService operations,
    File updateFile,
  ) async {
    final i18n = _languageProvider;
    try {
      final result = await _updateService.installUpdate(updateFile);
      if (!context.mounted) {
        if (result.needsPermission) {
          _updateService.releaseDownloadedUpdate(updateFile);
        }
        return;
      }
      if (result.needsPermission) {
        await _ensureInstallPermission(
          context,
          () => _install(context, operations, updateFile),
          onCancelled: () => _updateService.releaseDownloadedUpdate(updateFile),
        );
        return;
      }
      if (!result.ok) {
        _showInstallFailure(context, i18n);
        return;
      }
      showAppSnackBar(
        context,
        i18n.tr('update_ready_install'),
        tone: AppFeedbackTone.success,
        icon: Theme.of(context).platform == TargetPlatform.windows
            ? Icons.install_desktop_rounded
            : Icons.install_mobile_rounded,
      );
    } catch (error, stackTrace) {
      AppLogService.error(
        'update_install_failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (context.mounted) _showInstallFailure(context, i18n);
    }
  }

  Future<void> _openReleasePageWithFeedback(
    BuildContext context,
    String url,
  ) async {
    final opened = await _updateService.openReleasePage(url);
    if (opened || !context.mounted) return;
    showAppSnackBar(
      context,
      _languageProvider.tr('about_github_open_failed'),
      tone: AppFeedbackTone.warning,
      icon: Icons.open_in_new_rounded,
    );
  }

  void _showInstallFailure(BuildContext context, AppLanguageProvider i18n) {
    showAppSnackBar(
      context,
      i18n.tr('update_install_failed_next_step'),
      tone: AppFeedbackTone.destructive,
      title: i18n.tr('update_install_failed'),
      icon: Icons.error_outline_rounded,
      duration: const Duration(seconds: 8),
    );
  }
}
