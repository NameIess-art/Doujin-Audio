part of 'settings_tab.dart';

const List<int> _settingsCacheLimitOptions = <int>[
  100 * 1024 * 1024,
  300 * 1024 * 1024,
  500 * 1024 * 1024,
  1024 * 1024 * 1024,
  2 * 1024 * 1024 * 1024,
];

List<Widget> _buildSettingsDataSection({
  required AppLanguageProvider i18n,
  required SettingsCommandController settingsController,
  required ColorScheme cs,
  required VoidCallback onClearApplicationCache,
}) {
  return <Widget>[
    _SettingsSectionCard(
      title: i18n.tr('settings_group_data'),
      leadingContent: defaultTargetPlatform == TargetPlatform.windows
          ? null
          : const StorageUsageCard(),
      childrenUseOwnCards: true,
      children: const [DataSupportSettingsControls()],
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
              return ListTile(
                leading: _settingsIcon(Icons.storage_rounded, cs.primary),
                title: _settingsDropdownRow(
                  label: _settingsTitle(i18n.tr('max_cache_size')),
                  dropdown: _settingsDropdown<int>(
                    value: _settingsCacheLimitOptions.contains(maxCacheBytes)
                        ? maxCacheBytes
                        : AppCacheService.defaultMaxCacheBytes,
                    onChanged: (value) {
                      if (value != null) {
                        unawaited(
                          saveSettingsWithFeedback(
                            context,
                            () => settingsController.setMaxCacheBytes(value),
                          ),
                        );
                      }
                    },
                    items: _settingsCacheLimitOptions
                        .map(
                          (value) => DropdownMenuItem<int>(
                            value: value,
                            child: _settingsDropdownText(
                              AppCacheService.formatBytes(value),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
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
                        : const SizedBox.shrink(key: ValueKey('idle')),
                  ),
                ),
              );
            },
          ),
        ],
      ),
  ];
}
