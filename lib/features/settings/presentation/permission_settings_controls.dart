import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/presentation/app_settings_group_card.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_settings_action_tile.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/confirm_action_dialog.dart';
import '../../../core/widgets/shimmer_loading.dart';
import '../application/permission_status_service.dart';

class PermissionSettingsControls extends ConsumerStatefulWidget {
  const PermissionSettingsControls({super.key, this.statusService});

  final PermissionStatusService? statusService;

  @override
  ConsumerState<PermissionSettingsControls> createState() =>
      _PermissionSettingsControlsState();
}

class _PermissionSettingsControlsState
    extends ConsumerState<PermissionSettingsControls>
    with WidgetsBindingObserver {
  late final PermissionStatusService _statusService;
  Future<PermissionStatusSnapshot>? _statusRequest;
  PermissionStatusSnapshot? _status;
  bool _recentlyOpenedSettings = false;
  bool _refreshNeeded = true;
  late final _loadKey = 'permission_status_load_${identityHashCode(this)}';
  late final _resultKey = 'permission_status_result_${identityHashCode(this)}';

  @override
  void initState() {
    super.initState();
    _statusService =
        widget.statusService ?? ref.read(permissionStatusServiceProvider);
    WidgetsBinding.instance.addObserver(this);
  }

  ModalRoute<dynamic>? _route;

  @override
  void dispose() {
    UiInteractionCoordinator.instance.cancelCommit(_loadKey);
    UiInteractionCoordinator.instance.cancelCommit(_resultKey);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _refreshStatus();
    if (_recentlyOpenedSettings) {
      _recentlyOpenedSettings = false;
      Future<void>.delayed(const Duration(seconds: 1), _refreshStatus);
      Future<void>.delayed(const Duration(milliseconds: 2500), _refreshStatus);
    }
  }

  void _refreshStatus() {
    if (!mounted) return;
    _refreshNeeded = true;
    final coordinator = UiInteractionCoordinator.instance;
    coordinator.scheduleCommit(
      key: _loadKey,
      commit: () {
        if (!mounted || !(_route?.isCurrent ?? true)) return;
        _refreshNeeded = false;
        final request = _statusService.load();
        _statusRequest = request;
        unawaited(
          request.then((status) {
            if (!mounted || !identical(_statusRequest, request)) return;
            coordinator.scheduleCommit(
              key: _resultKey,
              commit: () {
                if (!mounted || !identical(_statusRequest, request)) return;
                setState(() => _status = status);
              },
            );
          }),
        );
      },
    );
  }

  Future<void> _open({
    required String title,
    required String description,
    required PermissionCapability capability,
  }) async {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final confirmed = await showConfirmActionDialog(
      context: context,
      title: title,
      message: description,
      cancelLabel: i18n.tr('cancel'),
      confirmLabel: i18n.tr('go_settings'),
      icon: Icons.admin_panel_settings_outlined,
      confirmIcon: Icons.settings_rounded,
      isDestructive: false,
    );
    if (!mounted || !confirmed) return;

    _recentlyOpenedSettings = true;
    final opened = await ref
        .read(uiOperationServiceProvider)
        .run<bool>(
          scope: UiOperationScope.settingsPermissionStatus,
          labelKey: 'settings_group_permissions',
          task: (_) => _statusService.openSettings(capability),
        );
    if (!mounted) return;
    if (!opened) {
      _recentlyOpenedSettings = false;
      showAppSnackBar(
        context,
        ref
            .read(appLanguageProviderInstanceProvider)
            .tr('system_settings_open_failed'),
        tone: AppFeedbackTone.warning,
        icon: Icons.settings_applications_rounded,
      );
      return;
    }
    Future<void>.delayed(const Duration(milliseconds: 800), _refreshStatus);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final status = _status;
    final hasSleepStandbyRisk =
        status?.sleepStandbyOptimizationEnabled == true;
    final oemGuidanceKey = PermissionStatusService.oemBackgroundGuidanceKey(
      status?.manufacturer,
    );
    final backgroundDescriptionParts = <String>[
      i18n.tr('permission_background_description'),
      if (oemGuidanceKey != null) i18n.tr(oemGuidanceKey),
      if (hasSleepStandbyRisk) i18n.tr('permission_sleep_standby_warning'),
    ];
    final backgroundDescription = backgroundDescriptionParts.join('\n\n');
    final content = AppSettingsGroupCard(
      children: [
        _PermissionActionTile(
          title: i18n.tr('allow_background_run'),
          icon: Icons.battery_saver_rounded,
          enabled: status?.backgroundRunAllowed,
          enabledLabel: i18n.tr('permission_enabled'),
          disabledLabel: i18n.tr('permission_not_enabled'),
          warning: hasSleepStandbyRisk,
          warningText: hasSleepStandbyRisk
              ? i18n.tr('permission_sleep_standby_inline_warning')
              : null,
          onTap: () => _open(
            title: i18n.tr('allow_background_run'),
            description: backgroundDescription,
            capability: PermissionCapability.backgroundRun,
          ),
        ),
        _PermissionActionTile(
          title: i18n.tr('notification_permission_title'),
          icon: Icons.notifications_rounded,
          enabled: status?.notificationsAllowed,
          enabledLabel: i18n.tr('permission_enabled'),
          disabledLabel: i18n.tr('permission_not_enabled'),
          onTap: () => _open(
            title: i18n.tr('notification_permission_title'),
            description: i18n.tr('permission_notification_description'),
            capability: PermissionCapability.notifications,
          ),
        ),
        _PermissionActionTile(
          title: i18n.tr('exact_alarm_permission_title'),
          icon: Icons.alarm_rounded,
          enabled: status?.exactAlarmsAllowed,
          enabledLabel: i18n.tr('permission_enabled'),
          disabledLabel: i18n.tr('permission_not_enabled'),
          onTap: () => _open(
            title: i18n.tr('exact_alarm_permission_title'),
            description: i18n.tr('permission_exact_alarms_description'),
            capability: PermissionCapability.exactAlarms,
          ),
        ),
        _PermissionActionTile(
          title: i18n.tr('manage_files_permission_title'),
          icon: Icons.folder_open_rounded,
          enabled: status?.manageFilesAllowed,
          enabledLabel: i18n.tr('permission_enabled'),
          disabledLabel: i18n.tr('permission_not_enabled'),
          onTap: () => _open(
            title: i18n.tr('manage_files_permission_title'),
            description: i18n.tr('permission_manage_files_description'),
            capability: PermissionCapability.manageFiles,
          ),
        ),
        _PermissionActionTile(
          title: i18n.tr('overlay_permission_title'),
          icon: Icons.layers_rounded,
          enabled: status?.overlayAllowed,
          enabledLabel: i18n.tr('permission_enabled'),
          disabledLabel: i18n.tr('permission_not_enabled'),
          onTap: () => _open(
            title: i18n.tr('overlay_permission_title'),
            description: i18n.tr('permission_overlay_description'),
            capability: PermissionCapability.overlay,
          ),
        ),
        _PermissionActionTile(
          title: i18n.tr('install_permission_title'),
          icon: Icons.install_mobile_rounded,
          enabled: status?.updateInstallsAllowed,
          enabledLabel: i18n.tr('permission_enabled'),
          disabledLabel: i18n.tr('permission_not_enabled'),
          onTap: () => _open(
            title: i18n.tr('install_permission_title'),
            description: i18n.tr('permission_update_install_description'),
            capability: PermissionCapability.updateInstalls,
          ),
        ),
      ],
    );
    return Builder(
      builder: (context) {
        _route = ModalRoute.of(context);
        if (_refreshNeeded && (_route?.isCurrent ?? true)) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _refreshStatus());
        }
        return content;
      },
    );
  }
}

class _PermissionActionTile extends StatelessWidget {
  const _PermissionActionTile({
    required this.title,
    required this.icon,
    required this.enabled,
    required this.enabledLabel,
    required this.disabledLabel,
    required this.onTap,
    this.warning = false,
    this.warningText,
  });

  final String title;
  final IconData icon;
  final bool? enabled;
  final String enabledLabel;
  final String disabledLabel;
  final VoidCallback onTap;
  final bool warning;
  final String? warningText;

  @override
  Widget build(BuildContext context) {
    final tile = AppSettingsActionTile(
      title: title,
      icon: icon,
      onTap: onTap,
      trailing: PermissionStatusBadge(
        enabled: enabled,
        enabledLabel: enabledLabel,
        disabledLabel: disabledLabel,
        warning: warning,
      ),
    );
    if (warningText == null) return tile;
    final theme = Theme.of(context);
    final tokens = AppDesignTokens.of(context);
    final cs = theme.colorScheme;
    final radius = BorderRadius.circular(tokens.radiusControl);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        tile,
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            0,
            AppSpacing.md,
            AppSpacing.sm,
          ),
          child: Material(
            key: const ValueKey('permission_sleep_standby_inline_warning'),
            color: tokens.warningContainer,
            shape: RoundedRectangleBorder(
              borderRadius: radius,
              side: tokens.highContrast || tokens.pureBlack
                  ? BorderSide(color: appOverlayBorderColor(cs, tokens))
                  : BorderSide.none,
            ),
            clipBehavior: Clip.antiAlias,
            child: AppEntryInkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xs,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpacing.micro),
                      child: Icon(
                        Icons.warning_amber_rounded,
                        size: 16,
                        color: tokens.onWarningContainer,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Text(
                        warningText!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: tokens.onWarningContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class PermissionStatusBadge extends StatelessWidget {
  const PermissionStatusBadge({
    super.key,
    required this.enabled,
    required this.enabledLabel,
    required this.disabledLabel,
    this.warning = false,
  });

  final bool? enabled;
  final String enabledLabel;
  final String disabledLabel;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final placeholderLabel = disabledLabel.length >= enabledLabel.length
        ? disabledLabel
        : enabledLabel;
    final isEnabled = enabled == true;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final Color color;
    final Color backgroundColor;
    if (!isEnabled) {
      color = cs.onErrorContainer;
      backgroundColor = cs.errorContainer;
    } else if (warning) {
      color = tokens.onWarningContainer;
      backgroundColor = tokens.warningContainer;
    } else {
      color = tokens.onSuccessContainer;
      backgroundColor = tokens.successContainer;
    }
    final label = isEnabled ? enabledLabel : disabledLabel;
    return PlaceholderContentTransition(
      showPlaceholder: enabled == null,
      fit: StackFit.loose,
      alignment: AlignmentDirectional.centerEnd,
      protectInteraction: false,
      placeholder: _PermissionStatusPlaceholder(label: placeholderLabel),
      content: DecoratedBox(
        key: const ValueKey('permission_status_badge_content'),
        decoration: ShapeDecoration(
          color: backgroundColor,
          shape: AppDesignTokens.of(context).badgeShape.copyWith(
            side: tokens.highContrast || tokens.pureBlack
                ? BorderSide(color: appOverlayBorderColor(cs, tokens))
                : BorderSide.none,
          ),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppControlMetrics.chipMinHeight,
          ),
          child: Padding(
            padding: AppControlMetrics.chipPadding,
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: theme.platform == TargetPlatform.windows
                      ? FontWeight.w600
                      : FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PermissionStatusPlaceholder extends StatelessWidget {
  const _PermissionStatusPlaceholder({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tokens = AppDesignTokens.of(context);
    final baseColor = isDark
        ? cs.surfaceContainerHigh
        : cs.surfaceContainerHighest;

    return ExcludeSemantics(
      child: ShimmerLoader(
        child: Container(
          constraints: const BoxConstraints(
            minHeight: AppControlMetrics.chipMinHeight,
          ),
          padding: AppControlMetrics.chipPadding,
          decoration: BoxDecoration(
            color: baseColor,
            borderRadius: BorderRadius.circular(tokens.badgeRadius),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Visibility(
                visible: false,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    fontWeight:
                        Theme.of(context).platform == TargetPlatform.windows
                        ? FontWeight.w600
                        : FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
