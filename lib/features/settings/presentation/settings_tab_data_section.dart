part of 'settings_tab.dart';

const List<int> _settingsCacheLimitOptions = <int>[
  100 * 1024 * 1024,
  300 * 1024 * 1024,
  500 * 1024 * 1024,
  1024 * 1024 * 1024,
  2 * 1024 * 1024 * 1024,
];

List<_SettingsSectionCard> _buildSettingsDataSection({
  required AppLanguageProvider i18n,
  required SettingsCommandController settingsController,
  required ColorScheme cs,
  required VoidCallback onClearApplicationCache,
  DataSupportRegisterLeaveGuard? onRegisterLeaveGuard,
}) {
  return [
    _SettingsSectionCard(
      title: i18n.tr('settings_group_data'),
      leadingContent: defaultTargetPlatform == TargetPlatform.windows
          ? null
          : const StorageUsageCard(),
      childrenUseOwnCards: true,
      children: [
        DataSupportSettingsControls(onRegisterLeaveGuard: onRegisterLeaveGuard),
      ],
    ),
    if (defaultTargetPlatform != TargetPlatform.windows)
      _SettingsSectionCard(
        title: i18n.tr('settings_group_cache'),
        children: [
          Consumer(
            builder: (context, ref, _) {
              final maxCacheBytes = ref.watch(
                settingsStateProvider.select(
                  (s) =>
                      s.value?.maxCacheBytes ??
                      AppCacheService.defaultMaxCacheBytes,
                ),
              );
              return _settingsChoice<int>(
                leading: _settingsIcon(Icons.storage_rounded, cs.primary),
                title: i18n.tr('max_cache_size'),
                value: _settingsCacheLimitOptions.contains(maxCacheBytes)
                    ? maxCacheBytes
                    : AppCacheService.defaultMaxCacheBytes,
                values: _settingsCacheLimitOptions,
                labelFor: AppCacheService.formatBytes,
                onChanged: _saveChoice(
                  context,
                  settingsController.setMaxCacheBytes,
                ),
              );
            },
          ),
          Consumer(
            builder: (context, ref, _) {
              final cacheOperation = ref.watch(
                uiOperationForScopeProvider(UiOperationScope.settingsCache),
              );
              final enabled = !cacheOperation.isBusy;
              final disabledColor = cs.onSurface.withValues(alpha: 0.38);
              return AppEntryInkWell(
                borderRadius: AppRadius.borderCard,
                onTap: enabled ? onClearApplicationCache : null,
                child: ListTile(
                  enabled: enabled,
                  title: _settingsTitle(
                    i18n.tr('clear_app_cache'),
                    color: enabled ? null : disabledColor,
                  ),
                  leading: _settingsIcon(
                    Icons.cleaning_services_rounded,
                    enabled ? cs.primary : disabledColor,
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                  trailing: AnimatedSwitcher(
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : kAppMotionFast,
                    switchInCurve: kAppFadeCurve,
                    switchOutCurve: kAppFadeCurve,
                    child: cacheOperation.isBusy
                        ? const SizedBox.square(
                            key: ValueKey('busy'),
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          )
                        : Icon(
                            Icons.chevron_right_rounded,
                            key: const ValueKey('idle'),
                            size: 20,
                            color: enabled
                                ? cs.onSurfaceVariant
                                : disabledColor,
                          ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
  ];
}
