part of 'settings_tab.dart';

List<_SettingsSectionCard> _buildSettingsUpdateSection({
  required TargetPlatform platform,
  required AppLanguageProvider i18n,
  required SettingsRepository settings,
  required ColorScheme cs,
  required AppUpdateInfo? updateInfo,
  required Future<AppVersionInfo> currentVersion,
  required VoidCallback onCheckForUpdates,
}) {
  return [
    if (platform != TargetPlatform.windows)
      _SettingsSectionCard(
        title: i18n.tr('settings_group_permissions'),
        childrenUseOwnCards: true,
        children: const [PermissionSettingsControls()],
      ),
    _SettingsSectionCard(
      title: i18n.tr('settings_group_updates'),
      children: [
        Consumer(
          builder: (context, ref, _) {
            final updateOperation = ref.watch(
              uiOperationForScopeProvider(UiOperationScope.settingsUpdate),
            );
            final downloading =
                updateOperation.isBusy &&
                updateOperation.labelKey == 'downloading_update';
            return _UpdateSettingsTile(
              checking: updateOperation.isBusy && !downloading,
              downloading: downloading,
              progress: updateOperation.progress,
              updateInfo: updateInfo,
              currentVersion: currentVersion,
              textStyle: null,
              onCheck: onCheckForUpdates,
            );
          },
        ),
        _SettingsSwitchTile(
          title: i18n.tr('auto_check_updates'),
          icon: Icons.update_rounded,
          iconColor: cs.primary,
          select: (s) => s?.autoCheckUpdates ?? false,
          onSave: settings.setAutoCheckUpdates,
          contentPadding: null,
        ),
      ],
    ),
  ];
}
