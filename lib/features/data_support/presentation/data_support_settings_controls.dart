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
    show AppControlMetrics, AppSpacing, appFloatingSurfaceColor;
import '../../../app/theme/theme_provider.dart' show appReadableOnColor;
import '../../../core/logging/app_log_service.dart';
import '../application/cross_platform_sync_service.dart';
import '../application/data_backup_service.dart';
import '../../../core/media/time_text_formatters.dart';
import '../application/data_support_file_service.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/media/path_display.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../app/presentation/onboarding_page.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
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
  bool _startingSync = false;
  bool _exportingSyncFile = false;
  bool _importingSyncFile = false;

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

  String _channelName(SyncChannel channel) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    return channel == SyncChannel.lan
        ? i18n.tr('cross_platform_sync_lan_name')
        : i18n.tr('cross_platform_sync_webdav_name');
  }

  String _syncSummary(SyncChannelResult result) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final remote = ref.read(remoteLibraryControllerProvider);
    final channel = _channelName(result.channel);
    final failures = result.failedSources
        .map((id) => remote.sourceById(id)?.name ?? channel)
        .toSet();
    return [
      if (result.summaries.isNotEmpty)
        i18n.tr('cross_platform_sync_count', {
          'count': '${result.mergedCount}',
        }),
      if (failures.isNotEmpty)
        i18n.tr('cross_platform_sync_failed_sources', {
          'sources': failures.join(', '),
        }),
    ].join(' · ');
  }

  Future<void> _syncNow() async {
    if (_startingSync || ref.read(crossPlatformSyncServiceProvider).isSyncing) {
      return;
    }
    setState(() => _startingSync = true);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    try {
      final results = await ref.read(remoteLibraryControllerProvider).syncNow();
      if (!mounted) return;
      final failed = results.any((r) => r.failedSources.isNotEmpty);
      showAppSnackBar(
        context,
        results.isEmpty
            ? i18n.tr('cross_platform_sync_no_sources')
            : results
                  .map((r) => '${_channelName(r.channel)} · ${_syncSummary(r)}')
                  .join('\n'),
        tone: failed || results.isEmpty
            ? AppFeedbackTone.warning
            : AppFeedbackTone.success,
        duration: const Duration(seconds: 5),
      );
    } catch (error, stack) {
      AppLogService.warning(
        'manual_sync_failed',
        error: error,
        stackTrace: stack,
      );
      if (mounted) {
        showAppSnackBar(
          context,
          i18n.tr('operation_failed_retry'),
          tone: AppFeedbackTone.warning,
        );
      }
    } finally {
      if (mounted) setState(() => _startingSync = false);
    }
  }

  String _syncStatus(SyncChannelResult? result, {int? lastSuccessMs}) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final localizations = MaterialLocalizations.of(context);
    String stamp(DateTime date) =>
        '${formatDateYmd(date)} ${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(date), alwaysUse24HourFormat: true)}';
    return [
      if (lastSuccessMs != null &&
          (result == null || result.failedSources.isNotEmpty))
        i18n.tr('cross_platform_sync_last_success', {
          'time': stamp(DateTime.fromMillisecondsSinceEpoch(lastSuccessMs)),
        }),
      if (result != null)
        '${stamp(result.finishedAt.toLocal())} · ${_syncSummary(result)}',
    ].join('\n');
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

  Future<({bool confirmed, String? passphrase})?> _confirmBackupExport() async {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final passController = TextEditingController();
    final confirmController = TextEditingController();
    var obscure = true;
    String? errorText;
    try {
      return await showAppDialog<({bool confirmed, String? passphrase})>(
        context: context,
        maxWidth: AppModalWidth.standard,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setModalState) => AppDialog(
            title: i18n.tr('export_backup'),
            icon: Icons.security_rounded,
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(i18n.tr('backup_sensitive_warning')),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('backup-export-passphrase'),
                  controller: passController,
                  obscureText: obscure,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) {
                    if (errorText != null) {
                      setModalState(() => errorText = null);
                    }
                  },
                  decoration: InputDecoration(
                    labelText: i18n.tr('backup_passphrase_optional'),
                    hintText: i18n.tr('backup_passphrase_optional_hint'),
                    suffixIcon: IconButton(
                      style: appCompactIconButtonStyle(
                        size: AppControlMetrics.compactIconButtonSize,
                        platform: Theme.of(context).platform,
                      ),
                      tooltip: i18n.tr(
                        obscure ? 'show_password' : 'hide_password',
                      ),
                      icon: Icon(
                        obscure
                            ? Icons.visibility_rounded
                            : Icons.visibility_off_rounded,
                      ),
                      onPressed: () => setModalState(() => obscure = !obscure),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('backup-export-passphrase-confirm'),
                  controller: confirmController,
                  obscureText: obscure,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) {
                    if (errorText != null) {
                      setModalState(() => errorText = null);
                    }
                  },
                  decoration: InputDecoration(
                    labelText: i18n.tr('backup_passphrase_confirm'),
                    errorText: errorText,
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
                AppPrimaryButton(
                  key: const ValueKey('backup-export-confirm'),
                  onPressed: () {
                    final rawPass = passController.text;
                    final rawConfirm = confirmController.text;
                    if (rawPass.isEmpty && rawConfirm.isEmpty) {
                      Navigator.of(dialogContext).pop((
                        confirmed: true,
                        passphrase: null,
                      ));
                      return;
                    }
                    if (rawPass.trim().isEmpty || rawPass != rawConfirm) {
                      setModalState(
                        () => errorText = i18n.tr('backup_passphrase_mismatch'),
                      );
                      return;
                    }
                    Navigator.of(dialogContext).pop((
                      confirmed: true,
                      passphrase: rawPass,
                    ));
                  },
                  label: i18n.tr('confirm'),
                ),
              ],
            ),
          ),
        ),
      );
    } finally {
      passController.dispose();
      confirmController.dispose();
    }
  }

  Future<String?> _promptBackupPassphrase({bool wrongPassphrase = false}) async {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final controller = TextEditingController();
    var obscure = true;
    try {
      return await showAppDialog<String>(
        context: context,
        maxWidth: AppModalWidth.standard,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setModalState) => AppDialog(
            title: i18n.tr('backup_passphrase_prompt_title'),
            icon: Icons.lock_outline_rounded,
            content: TextField(
              key: const ValueKey('backup-restore-passphrase'),
              controller: controller,
              obscureText: obscure,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: i18n.tr('backup_passphrase_label'),
                errorText: wrongPassphrase
                    ? i18n.tr('backup_invalid_passphrase')
                    : null,
                suffixIcon: IconButton(
                  style: appCompactIconButtonStyle(
                    size: AppControlMetrics.compactIconButtonSize,
                    platform: Theme.of(context).platform,
                  ),
                  tooltip: i18n.tr(obscure ? 'show_password' : 'hide_password'),
                  icon: Icon(
                    obscure
                        ? Icons.visibility_rounded
                        : Icons.visibility_off_rounded,
                  ),
                  onPressed: () => setModalState(() => obscure = !obscure),
                ),
              ),
              onSubmitted: (_) {
                final text = controller.text.trim();
                if (text.isNotEmpty) Navigator.of(dialogContext).pop(text);
              },
            ),
            actions: AppDialogActions(
              children: [
                AppSecondaryButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  label: i18n.tr('cancel'),
                ),
                AppPrimaryButton(
                  onPressed: () {
                    final text = controller.text.trim();
                    if (text.isNotEmpty) {
                      Navigator.of(dialogContext).pop(text);
                    }
                  },
                  label: i18n.tr('confirm'),
                ),
              ],
            ),
          ),
        ),
      );
    } finally {
      controller.dispose();
    }
  }

  Future<void> _exportBackup() async {
    if (!mounted) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final decision = await _confirmBackupExport();
    if (decision == null || !decision.confirmed || !mounted) return;
    await _run(
      scope: UiOperationScope.dataSupportBackupExport,
      labelKey: 'export_backup',
      action: () async {
        final savedPath = await _fileService.exportBackup(
          dialogTitle: i18n.tr('export_backup'),
          passphrase: decision.passphrase,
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

  Future<void> _exportSyncFile() async {
    if (!mounted || _exportingSyncFile) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    setState(() => _exportingSyncFile = true);
    try {
      await _run(
        scope: UiOperationScope.dataSupportBackupExport,
        labelKey: 'sync_export_file',
        action: () async {
          final bytes = await ref
              .read(crossPlatformSyncServiceProvider)
              .exportSyncBytes();
          final savedPath = await _fileService.exportSyncFile(
            bytes: bytes,
            dialogTitle: i18n.tr('sync_export_file'),
          );
          if (savedPath != null && mounted) {
            _showSuccess(
              'sync_file_exported',
              titleKey: 'operation_completed',
              detail: savedPath,
              duration: const Duration(seconds: 5),
            );
          }
        },
      );
    } finally {
      if (mounted) setState(() => _exportingSyncFile = false);
    }
  }

  Future<void> _importSyncFile() async {
    if (!mounted || _importingSyncFile) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    setState(() => _importingSyncFile = true);
    try {
      await _run(
        scope: UiOperationScope.dataSupportBackupRestore,
        labelKey: 'sync_import_file',
        action: () async {
          final bytes = await _fileService.pickAndReadSyncFile(
            dialogTitle: i18n.tr('sync_import_file'),
          );
          if (bytes == null || !mounted) return;
          final summary = await ref
              .read(crossPlatformSyncServiceProvider)
              .importSyncBytes(bytes);
          if (!mounted) return;
          showAppSnackBar(
            context,
            i18n.tr('cross_platform_sync_completed', {
              'tracks': '${summary.trackStatesMerged}',
              'days': '${summary.listeningDaysUpdated}',
              'segments': '${summary.timeSegmentsMerged}',
            }),
            tone: AppFeedbackTone.success,
            title: i18n.tr('operation_completed'),
            icon: Icons.check_circle_outline_rounded,
            duration: const Duration(seconds: 5),
          );
        },
      );
    } finally {
      if (mounted) setState(() => _importingSyncFile = false);
    }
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
            String? passphrase;
            late BackupInspectionResult inspection;
            while (true) {
              try {
                inspection = await _fileService.inspectBackupPath(
                  resolvedPath,
                  passphrase: passphrase,
                );
                break;
              } on FormatException catch (error) {
                if (error.message != 'backup_passphrase_required' &&
                    error.message != 'backup_invalid_passphrase') {
                  rethrow;
                }
                hideProgress();
                if (!mounted) return;
                final entered = await _promptBackupPassphrase(
                  wrongPassphrase: error.message == 'backup_invalid_passphrase',
                );
                if (entered == null || !mounted) return;
                passphrase = entered;
                dismissProgress = showAppProgressFeedback(
                  context,
                  i18n.tr('loading_dot'),
                  title: i18n.tr('restore_backup'),
                  icon: Icons.restore_rounded,
                );
                progressVisible = true;
              }
            }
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
                passphrase: passphrase,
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
              passphrase: passphrase,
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
        'backup_invalid_passphrase' => 'backup_invalid_passphrase',
        'invalid_encrypted_backup' => 'backup_invalid_manifest',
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
    final (lastLan, lastWebDav) = ref.watch(
      crossPlatformSyncServiceProvider.select((s) => (s.lastLan, s.lastWebDav)),
    );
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
        diagnosticsBusy ||
        backupExportBusy ||
        backupRestoreBusy ||
        isSyncing ||
        _startingSync;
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
            busy: backupExportBusy && !_exportingSyncFile,
            onTap: dataOperationBusy ? null : _exportBackup,
          ),
          AppSettingsActionTile(
            key: const ValueKey('data-support-restore-backup'),
            title: i18n.tr('restore_backup'),
            icon: Icons.settings_backup_restore_rounded,
            busy: backupRestoreBusy && !_importingSyncFile,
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
            subtitle: lanSyncEnabled && lastLan != null
                ? Text(_syncStatus(lastLan))
                : null,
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
                subtitle:
                    webDavSyncEnabled &&
                        (lastWebDav != null || webDav.lastSyncedAtMs != null)
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          webDavSubtitle,
                          Text(
                            _syncStatus(
                              lastWebDav,
                              lastSuccessMs: webDav.lastSyncedAtMs,
                            ),
                          ),
                        ],
                      )
                    : webDavSubtitle,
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
          if (lanSyncEnabled || webDavSyncEnabled)
            AppSettingsActionTile(
              key: const ValueKey('data-support-sync-now'),
              title: i18n.tr('cross_platform_sync_now'),
              icon: Icons.sync_rounded,
              busy: _startingSync || isSyncing,
              onTap: dataOperationBusy || _changingSync != null
                  ? null
                  : _syncNow,
            ),
          AppSettingsActionTile(
            key: const ValueKey('data-support-export-sync-file'),
            title: i18n.tr('sync_export_file'),
            icon: Icons.file_upload_outlined,
            busy: _exportingSyncFile,
            onTap: dataOperationBusy ? null : _exportSyncFile,
          ),
          AppSettingsActionTile(
            key: const ValueKey('data-support-import-sync-file'),
            title: i18n.tr('sync_import_file'),
            icon: Icons.file_download_outlined,
            busy: _importingSyncFile,
            onTap: dataOperationBusy ? null : _importSyncFile,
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
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(tokens.radiusControl),
            ),
            child: Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.inspection.previewStats.encrypted)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.lock_rounded, size: 14, color: cs.primary),
                      const SizedBox(width: 4),
                      Text(
                        i18n.tr('backup_encrypted_badge'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: cs.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                Text(
                  i18n.tr('backup_preview_stats', {
                    'works': '${widget.inspection.previewStats.workCount}',
                    'reviews': '${widget.inspection.previewStats.reviewCount}',
                    'days': '${widget.inspection.previewStats.listeningDays}',
                    'hours': (widget.inspection.previewStats.totalListeningMs /
                            3600000.0)
                        .toStringAsFixed(1),
                  }),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (isSamePlatform) ...[
            RadioGroup<_BackupImportMode>(
              groupValue: _mode,
              onChanged: (next) {
                if (next != null) setState(() => _mode = next);
              },
              child: Theme(
                data: AppEntryInkWell.entryTheme(context),
                child: ListTileTheme.merge(
                  minTileHeight: AppControlMetrics.modalTileMinHeight(
                    theme.platform,
                  ),
                  minVerticalPadding:
                      AppControlMetrics.modalTileMinVerticalPadding,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      AppDesignTokens.of(context).radiusCard,
                    ),
                  ),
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
            ),
            const SizedBox(height: 8),
          ] else ...[
            Container(
              padding: AppControlMetrics.cardContentPadding,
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
            const SizedBox(height: AppSpacing.xs),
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
            Theme(
              data: AppEntryInkWell.entryTheme(context),
              child: ListTileTheme.merge(
                minTileHeight: AppControlMetrics.modalTileMinHeight(
                  theme.platform,
                ),
                minVerticalPadding:
                    AppControlMetrics.modalTileMinVerticalPadding,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    AppDesignTokens.of(context).radiusCard,
                  ),
                ),
                child: CheckboxListTile(
                  key: const ValueKey('backup-import-sync-portable-settings'),
                  contentPadding: AppControlMetrics.modalTilePadding,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _syncAccountAndPortableSettings,
                  onChanged: (v) => setState(
                    () => _syncAccountAndPortableSettings = v ?? false,
                  ),
                  title: Text(i18n.tr('backup_import_sync_account_settings')),
                  subtitle: accountName != null
                      ? Text(
                          i18n.tr('backup_import_account_included', {
                            'account': accountName,
                          }),
                        )
                      : null,
                ),
              ),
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
