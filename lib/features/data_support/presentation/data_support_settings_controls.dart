import 'dart:async';

import '../../asmr/presentation/asmr_providers.dart';
import '../../library/presentation/library_providers.dart';
import '../../library/domain/remote_media_source.dart';
import '../../player/presentation/playback_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import '../../settings/presentation/settings_tile_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/presentation/app_settings_group_card.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/state/listening_activity_provider.dart';
import '../../../app/state/subtitle_settings_provider.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart'
    show AppControlMetrics, appFloatingSurfaceColor;
import '../../../app/theme/theme_provider.dart' show appReadableOnColor;
import '../../../core/logging/app_log_service.dart';
import '../application/data_backup_service.dart';
import '../application/data_support_file_service.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/media/path_display.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../app/presentation/onboarding_page.dart';
import '../../../core/widgets/confirm_action_dialog.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/top_page_header.dart' show AppLoadingTitle;
import '../../../core/widgets/app_settings_action_tile.dart';

typedef DataSupportLeaveGuard = Future<bool> Function();
typedef DataSupportRegisterLeaveGuard =
    void Function(Object owner, DataSupportLeaveGuard? guard);

class DataSupportSettingsControls extends ConsumerStatefulWidget {
  const DataSupportSettingsControls({super.key, this.onRegisterLeaveGuard});

  final DataSupportRegisterLeaveGuard? onRegisterLeaveGuard;

  @override
  ConsumerState<DataSupportSettingsControls> createState() =>
      _DataSupportSettingsControlsState();
}

class _DataSupportSettingsControlsState
    extends ConsumerState<DataSupportSettingsControls> {
  UiOperationService get _operationService =>
      ref.read(uiOperationServiceProvider);
  late final DataSupportFileService _fileService;
  ({bool lan, String? sourceId})? _changingSync;

  @override
  void initState() {
    super.initState();
    widget.onRegisterLeaveGuard?.call(this, _canLeave);
    _fileService = ref.read(dataSupportFileServiceProvider);
    UiInteractionCoordinator.instance.scheduleCommit(
      key: 'data_support_sync_init_${identityHashCode(this)}',
      commit: () {
        if (!mounted) return;
        unawaited(ref.read(crossPlatformSyncServiceProvider).initialize());
      },
    );
  }

  @override
  void dispose() {
    widget.onRegisterLeaveGuard?.call(this, null);
    super.dispose();
  }

  Future<bool> _canLeave() async {
    final busy = ref
        .read(
          uiOperationForScopeProvider(
            UiOperationScope.dataSupportBackupRestore,
          ),
        )
        .isBusy;
    return !busy;
  }

  Future<void> _exportDiagnostics() async {
    final dialogTitle = ref
        .read(appLanguageProviderInstanceProvider)
        .tr('export_diagnostics');
    await _run(
      scope: UiOperationScope.dataSupportDiagnosticsExport,
      labelKey: 'export_diagnostics',
      action: () async {
        final savedPath = await _fileService.exportDiagnostics(
          dialogTitle: dialogTitle,
        );
        if (savedPath != null && mounted) {
          _showSuccess(
            'diagnostics_exported',
            titleKey: 'operation_completed',
            detail: savedPath,
            duration: const Duration(seconds: 5),
          );
        }
      },
    );
  }

  String _syncDestination(String url, String username) {
    final uri = Uri.tryParse(url);
    if (uri == null) return '';
    final account = username.isEmpty ? '' : '$username · ';
    return '$account${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}${uri.path}';
  }

  Future<void> _setSync(
    bool enabled, {
    bool lan = false,
    RemoteMediaSource? source,
  }) async {
    if (_changingSync != null) return;
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    final remoteLibrary = ref.read(remoteLibraryControllerProvider);
    setState(() => _changingSync = (lan: lan, sourceId: source?.id));
    try {
      await saveSettingsWithFeedback(context, () {
        if (source != null) {
          return remoteLibrary.setWebDavSourceSync(source, enabled);
        }
        if (lan) return remoteLibrary.setLanSyncEnabled(enabled);
        return remoteLibrary.setWebDavSyncEnabled(enabled);
      });
    } finally {
      if (mounted) setState(() => _changingSync = null);
    }
  }

  Future<void> _exportBackup() async {
    if (!mounted) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final confirmed = await showConfirmActionDialog(
      context: context,
      title: i18n.tr('export_backup'),
      message: i18n.tr('backup_sensitive_warning'),
      cancelLabel: i18n.tr('cancel'),
      confirmLabel: i18n.tr('confirm'),
      icon: Icons.security_rounded,
    );
    if (!confirmed || !mounted) return;
    await _run(
      scope: UiOperationScope.dataSupportBackupExport,
      labelKey: 'export_backup',
      action: () async {
        final savedPath = await _fileService.exportBackup(
          dialogTitle: i18n.tr('export_backup'),
        );
        if (savedPath != null && mounted) {
          _showSuccess(
            'backup_exported',
            titleKey: 'operation_completed',
            detail: savedPath,
            duration: const Duration(seconds: 5),
          );
        }
      },
      retry: _exportBackup,
    );
  }

  Future<void> _restoreBackup() async {
    if (!mounted) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final navigator = Navigator.of(context, rootNavigator: true);
    final lifecycle = ref.read(appLifecyclePlatformServiceProvider);
    await _run(
      scope: UiOperationScope.dataSupportBackupRestore,
      labelKey: 'restore_backup',
      action: () async {
        if (!mounted) return;
        final syncService = ref.read(crossPlatformSyncServiceProvider);
        final selected = await _fileService.pickBackupFile(
          dialogTitle: i18n.tr('restore_backup'),
        );
        if (selected == null || !mounted) return;

        var dismissProgress = showAppProgressFeedback(
          context,
          i18n.tr('loading_dot'),
          title: i18n.tr('restore_backup'),
          icon: Icons.restore_rounded,
        );
        var progressVisible = true;
        void hideProgress() {
          if (!progressVisible) return;
          progressVisible = false;
          dismissProgress();
        }

        var staged = false;
        BackupInspectionResult? prepared;
        try {
          await _fileService.withBackupFilePath<void>(selected, (
            resolvedPath,
          ) async {
            final inspection = await _fileService.inspectBackupPath(
              resolvedPath,
            );
            prepared = inspection;
            hideProgress();
            if (!mounted) return;

            final decision = await showAppDialog<_BackupImportDecision>(
              context: context,
              maxWidth: AppModalWidth.standard,
              builder: (_) =>
                  _BackupImportConfirmDialog(inspection: inspection),
            );
            if (decision == null || !mounted) return;

            dismissProgress = showAppProgressFeedback(
              context,
              i18n.tr('loading_dot'),
              title: i18n.tr('restore_backup'),
              icon: Icons.restore_rounded,
            );
            progressVisible = true;

            if (decision.mode == _BackupImportMode.fullRestore) {
              final playback = ref.read(playbackFacadeProvider);
              final listeningActivity = ref.read(
                listeningActivityServiceProvider,
              );
              await _fileService.stageRestorePath(
                resolvedPath,
                inspection: inspection,
              );
              staged = true;
              final cleared = await playback.clearAllSessions();
              if (!cleared) {
                AppLogService.warning('backup_restore_playback_clear_failed');
              }
              await listeningActivity?.refresh(forceReload: false);
              return;
            }

            final container = ProviderScope.containerOf(context, listen: false);
            final mergeResult = await _fileService.mergeBackupPath(
              resolvedPath,
              syncService: syncService,
              inspection: inspection,
              syncAccountAndPortableSettings:
                  decision.syncAccountAndPortableSettings,
            );
            if (mergeResult.portableSettingsSynced) {
              await Future.wait<void>([
                container
                    .read(appLanguageProviderInstanceProvider)
                    .reloadPersistedState(),
                container
                    .read(themeProviderInstanceProvider)
                    .reloadPersistedState(),
                container
                    .read(subtitleSettingsProvider.notifier)
                    .reloadPersistedState(),
                container.read(settingsRepositoryProvider).loadPersistedState(),
              ]);
            }
            if (mergeResult.accountSynced ||
                mergeResult.portableSettingsSynced) {
              await container
                  .read(asmrLibraryControllerProvider)
                  ?.reloadPersistedState();
            }
            hideProgress();
            if (!mounted) return;
            final summary = mergeResult.syncSummary;
            final messageKey = mergeResult.settingsSyncFailed
                ? 'backup_merge_completed_settings_failed'
                : (mergeResult.accountSynced ||
                      mergeResult.portableSettingsSynced)
                ? 'backup_merge_completed_with_settings'
                : 'cross_platform_sync_completed';
            showAppSnackBar(
              context,
              i18n.tr(messageKey, {
                'tracks': '${summary.trackStatesMerged}',
                'days': '${summary.listeningDaysUpdated}',
                'segments': '${summary.timeSegmentsMerged}',
              }),
              tone: AppFeedbackTone.success,
              title: i18n.tr('operation_completed'),
              icon: Icons.check_circle_outline_rounded,
              duration: const Duration(seconds: 5),
            );
          });
        } finally {
          hideProgress();
          await prepared?.dispose();
          // A staged backup requires a restart even if playback cleanup fails.
          if (staged && navigator.mounted) {
            await showAppDialog<void>(
              context: mounted ? context : navigator.context,
              barrierDismissible: false,
              builder: (dialogContext) => PopScope(
                canPop: false,
                child: AppDialog(
                  title: i18n.tr('backup_ready_to_restore'),
                  icon: Icons.restart_alt_rounded,
                  content: Text(i18n.tr('backup_restart_required')),
                  actions: AppDialogActions(
                    children: [
                      AppPrimaryButton(
                        onPressed: () async {
                          final terminated = await lifecycle
                              .terminateForPendingRestore();
                          if (terminated || !dialogContext.mounted) return;
                          showAppSnackBar(
                            dialogContext,
                            i18n.tr('operation_failed_retry'),
                            tone: AppFeedbackTone.destructive,
                            icon: Icons.error_outline_rounded,
                          );
                        },
                        icon: Icons.close_rounded,
                        label: i18n.tr('close_app'),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
        }
      },
      retry: _restoreBackup,
    );
  }

  Future<void> _run({
    required UiOperationScope scope,
    required String labelKey,
    required Future<void> Function() action,
    VoidCallback? retry,
  }) async {
    if (_operationService.operationFor(scope).isBusy) return;
    try {
      await _operationService.run<void>(
        scope: scope,
        labelKey: labelKey,
        task: (_) async {
          await ref.read(audioRuntimeCoordinatorProvider).start();
          await action();
        },
        cancelPrevious: false,
      );
    } catch (error, stackTrace) {
      AppLogService.error(
        'data_support_operation_failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) return;
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      final formatCode = error is FormatException ? error.message : null;
      final incompatible =
          formatCode == 'incompatible_backup' ||
          formatCode == 'unsupported_database_schema';
      final messageKey = switch (formatCode) {
        'incompatible_backup' ||
        'unsupported_database_schema' => 'backup_incompatible',
        'backup_checksum_mismatch' => 'backup_checksum_mismatch',
        'backup_too_large' => 'backup_too_large',
        'invalid_backup_manifest' ||
        'backup_invalid_manifest' ||
        'invalid_backup_entries' ||
        'invalid_backup_entry_length' ||
        'invalid_preferences_backup' ||
        'invalid_account_backup' ||
        'invalid_database' ||
        'missing_database_tables' ||
        'invalid_database_columns' ||
        'invalid_database_primary_key' ||
        'invalid_database_unique_constraints' => 'backup_invalid_manifest',
        _ => 'operation_failed_diagnostics_hint',
      };
      showAppSnackBar(
        context,
        i18n.tr(messageKey),
        tone: AppFeedbackTone.destructive,
        title: i18n.tr('operation_failed'),
        icon: Icons.error_outline_rounded,
        actionLabel: incompatible || retry == null ? null : i18n.tr('retry'),
        onAction: incompatible || retry == null
            ? null
            : () {
                if (mounted) retry();
              },
        duration: const Duration(seconds: 6),
      );
    }
  }

  void _showSuccess(
    String key, {
    String? titleKey,
    String? detail,
    Duration? duration,
  }) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final displayDetail = detail == null
        ? null
        : PathDisplay.displayPathFor(detail);
    showAppSnackBar(
      context,
      displayDetail == null
          ? i18n.tr(key)
          : i18n.tr(key, {'path': displayDetail}),
      tone: AppFeedbackTone.success,
      title: titleKey == null ? null : i18n.tr(titleKey),
      icon: Icons.check_circle_outline_rounded,
      duration: duration,
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final diagnosticsBusy = ref
        .watch(
          uiOperationForScopeProvider(
            UiOperationScope.dataSupportDiagnosticsExport,
          ),
        )
        .isBusy;
    final backupExportBusy = ref
        .watch(
          uiOperationForScopeProvider(UiOperationScope.dataSupportBackupExport),
        )
        .isBusy;
    final backupRestoreBusy = ref
        .watch(
          uiOperationForScopeProvider(
            UiOperationScope.dataSupportBackupRestore,
          ),
        )
        .isBusy;
    final (isSyncing, lanBusy, webDavBusy) = ref.watch(
      crossPlatformSyncServiceProvider.select(
        (s) => (s.isSyncing, s.isLanSyncing, s.isWebDavSyncing),
      ),
    );
    final sources = ref.watch(
      remoteLibraryControllerProvider.select((c) => c.sources),
    );
    final webDav = ref.watch(
      crossPlatformSyncServiceProvider.select((s) => s.webDavSettings),
    );
    final webDavSources = sources
        .where((s) => s.isWebDav)
        .toList(growable: false);
    final (lanSyncEnabled, webDavSyncEnabled, canEnableWebDavSync) = ref.watch(
      remoteLibraryControllerProvider.select(
        (c) => (c.lanSyncEnabled, c.webDavSyncEnabled, c.canEnableWebDavSync),
      ),
    );
    final dataOperationBusy =
        diagnosticsBusy || backupExportBusy || backupRestoreBusy || isSyncing;
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final disabledColor = cs.onSurface.withValues(alpha: 0.38);
    final canChangeLanSync = !dataOperationBusy && _changingSync == null;
    final canChangeWebDavSync =
        !dataOperationBusy &&
        _changingSync == null &&
        (webDavSyncEnabled || canEnableWebDavSync);
    final Widget webDavSubtitle = webDavSources.isNotEmpty
        ? Text(i18n.tr('webdav_sync_targets'))
        : webDav.hasLegacyEndpoint
        ? Text(
            _syncDestination(webDav.url, webDav.username),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          )
        : Text(
            i18n.tr('cross_platform_sync_webdav_empty_hint'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          );
    return PopScope(
      canPop: !backupRestoreBusy,
      child: AppSettingsGroupCard(
        children: [
          AppSettingsActionTile(
            key: const ValueKey('data-support-export-backup'),
            title: i18n.tr('export_backup'),
            icon: Icons.archive_outlined,
            busy: backupExportBusy,
            onTap: dataOperationBusy ? null : _exportBackup,
          ),
          AppSettingsActionTile(
            key: const ValueKey('data-support-restore-backup'),
            title: i18n.tr('restore_backup'),
            icon: Icons.settings_backup_restore_rounded,
            busy: backupRestoreBusy,
            onTap: dataOperationBusy ? null : _restoreBackup,
          ),
          SwitchListTile(
            key: const ValueKey('data-support-lan-sync'),
            secondary: SizedBox(
              width: SettingsTileTheme.leadingWidth,
              child: Icon(
                Icons.lan_outlined,
                size: AppDesignTokens.opticalIconSize(
                  Icons.lan_outlined,
                  SettingsTileTheme.iconSize,
                ),
                color: canChangeLanSync ? cs.primary : disabledColor,
              ),
            ),
            title: AppLoadingTitle(
              loading: lanBusy || _changingSync?.lan == true,
              child: Text(i18n.tr('cross_platform_sync_lan')),
            ),
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            value: lanSyncEnabled,
            onChanged: canChangeLanSync
                ? (value) => _setSync(value, lan: true)
                : null,
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SwitchListTile(
                key: const ValueKey('data-support-webdav-sync'),
                secondary: SizedBox(
                  width: SettingsTileTheme.leadingWidth,
                  child: Icon(
                    Icons.cloud_sync_outlined,
                    size: AppDesignTokens.opticalIconSize(
                      Icons.cloud_sync_outlined,
                      SettingsTileTheme.iconSize,
                    ),
                    color: canChangeWebDavSync ? cs.primary : disabledColor,
                  ),
                ),
                title: AppLoadingTitle(
                  loading:
                      webDavBusy ||
                      _changingSync == (lan: false, sourceId: null),
                  child: Text(i18n.tr('cross_platform_sync_webdav')),
                ),
                subtitle: webDavSubtitle,
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                value: webDavSyncEnabled,
                onChanged: canChangeWebDavSync
                    ? (value) => _setSync(value)
                    : null,
              ),
              AnimatedSectionReveal(
                visible: webDavSources.isNotEmpty,
                builder: (context) => AnimatedOpacity(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : kAppMotionFast,
                  opacity: webDavSyncEnabled ? 1.0 : 0.78,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Divider(
                        height: 1,
                        indent: 16,
                        endIndent: 16,
                        color: cs.outlineVariant.withValues(
                          alpha: tokens.subtleBorderAlpha,
                        ),
                      ),
                      for (final source in webDavSources)
                        CheckboxListTile(
                          key: ValueKey('webdav-sync-source-${source.id}'),
                          contentPadding: const EdgeInsetsDirectional.only(
                            start: 32,
                            end: 16,
                          ),
                          secondary: SizedBox(
                            width: 32,
                            child: Icon(
                              Icons.cloud_rounded,
                              size: AppDesignTokens.opticalIconSize(
                                Icons.cloud_rounded,
                                22,
                              ),
                              color: dataOperationBusy || _changingSync != null
                                  ? disabledColor
                                  : cs.primary,
                            ),
                          ),
                          title: AppLoadingTitle(
                            loading: _changingSync?.sourceId == source.id,
                            child: Text(source.name),
                          ),
                          subtitle: Text(
                            _syncDestination(source.baseUrl, source.username),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          value: source.allowSync,
                          onChanged: dataOperationBusy || _changingSync != null
                              ? null
                              : (value) => _setSync(value!, source: source),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          AppSettingsActionTile(
            key: const ValueKey('data-support-export-diagnostics'),
            title: i18n.tr('export_diagnostics'),
            icon: Icons.bug_report_outlined,
            busy: diagnosticsBusy,
            onTap: dataOperationBusy ? null : _exportDiagnostics,
          ),
          AppSettingsActionTile(
            key: const ValueKey('data-support-privacy-summary'),
            title: i18n.tr('privacy_summary_title'),
            icon: Icons.privacy_tip_outlined,
            onTap: backupRestoreBusy
                ? null
                : () => Navigator.of(context).push(
                    buildAppPageRoute<void>(
                      context: context,
                      child: const PrivacySummaryPage(),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

enum _BackupImportMode { fullRestore, mergeSync }

class _BackupImportDecision {
  const _BackupImportDecision({
    required this.mode,
    this.syncAccountAndPortableSettings = false,
  });

  final _BackupImportMode mode;
  final bool syncAccountAndPortableSettings;
}

class _BackupImportConfirmDialog extends ConsumerStatefulWidget {
  const _BackupImportConfirmDialog({required this.inspection});

  final BackupInspectionResult inspection;

  @override
  ConsumerState<_BackupImportConfirmDialog> createState() =>
      _BackupImportConfirmDialogState();
}

class _BackupImportConfirmDialogState
    extends ConsumerState<_BackupImportConfirmDialog> {
  late _BackupImportMode _mode;
  bool _syncAccountAndPortableSettings = false;

  @override
  void initState() {
    super.initState();
    _mode = widget.inspection.isSamePlatform
        ? _BackupImportMode.fullRestore
        : _BackupImportMode.mergeSync;
  }

  static String _displayPlatform(String raw) => switch (raw.toLowerCase()) {
    'windows' => 'Windows',
    'android' => 'Android',
    _ => raw,
  };

  static String _formatTimestamp(DateTime utcTime) {
    final local = utcTime.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isSamePlatform = widget.inspection.isSamePlatform;
    final isMerge = _mode == _BackupImportMode.mergeSync;
    final accountName = widget.inspection.accountName;
    final hintBackground = Color.alphaBlend(
      cs.secondaryContainer.withValues(alpha: 0.55),
      appFloatingSurfaceColor(cs),
    );

    return AppDialog(
      title: i18n.tr('restore_backup'),
      icon: Icons.restore_rounded,
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            i18n.tr('backup_import_source_info', {
              'platform': _displayPlatform(widget.inspection.manifest.platform),
              'time': _formatTimestamp(widget.inspection.manifest.createdAt),
            }),
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          if (isSamePlatform) ...[
            RadioGroup<_BackupImportMode>(
              groupValue: _mode,
              onChanged: (next) {
                if (next != null) setState(() => _mode = next);
              },
              child: ListTileTheme.merge(
                minTileHeight: AppControlMetrics.modalTileMinHeight(
                  theme.platform,
                ),
                minVerticalPadding:
                    AppControlMetrics.modalTileMinVerticalPadding,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RadioListTile<_BackupImportMode>(
                      key: const ValueKey('backup-import-mode-full'),
                      contentPadding: AppControlMetrics.modalTilePadding,
                      value: _BackupImportMode.fullRestore,
                      title: Text(i18n.tr('backup_import_mode_full')),
                    ),
                    RadioListTile<_BackupImportMode>(
                      key: const ValueKey('backup-import-mode-merge'),
                      contentPadding: AppControlMetrics.modalTilePadding,
                      value: _BackupImportMode.mergeSync,
                      title: Text(i18n.tr('backup_import_mode_merge')),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
          ] else ...[
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: hintBackground,
                borderRadius: BorderRadius.circular(tokens.radiusControl),
              ),
              child: Text(
                i18n.tr('backup_import_cross_platform_hint'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: appReadableOnColor(hintBackground),
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          Text(
            i18n.tr(
              isMerge
                  ? 'backup_import_merge_description'
                  : 'restore_backup_warning',
            ),
            style: theme.textTheme.bodyMedium,
          ),
          if (isMerge) ...[
            const SizedBox(height: 8),
            CheckboxListTile(
              key: const ValueKey('backup-import-sync-portable-settings'),
              contentPadding: AppControlMetrics.modalTilePadding,
              controlAffinity: ListTileControlAffinity.leading,
              value: _syncAccountAndPortableSettings,
              onChanged: (v) =>
                  setState(() => _syncAccountAndPortableSettings = v ?? false),
              title: Text(i18n.tr('backup_import_sync_account_settings')),
              subtitle: accountName != null
                  ? Text(
                      i18n.tr('backup_import_account_included', {
                        'account': accountName,
                      }),
                    )
                  : null,
            ),
          ],
        ],
      ),
      actions: AppDialogActions(
        children: [
          AppSecondaryButton(
            onPressed: () => Navigator.of(context).pop(),
            label: i18n.tr('cancel'),
          ),
          AppPrimaryButton(
            key: const ValueKey('backup-import-confirm'),
            onPressed: () => Navigator.of(context).pop(
              _BackupImportDecision(
                mode: _mode,
                syncAccountAndPortableSettings:
                    isMerge && _syncAccountAndPortableSettings,
              ),
            ),
            icon: isMerge ? Icons.sync_rounded : Icons.restore_rounded,
            label: i18n.tr('confirm'),
          ),
        ],
      ),
    );
  }
}
