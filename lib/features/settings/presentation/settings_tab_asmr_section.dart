part of 'settings_tab.dart';

List<Widget> _buildSettingsAsmrSection({
  required AppLanguageProvider i18n,
  required SettingsRepository settings,
  required ColorScheme cs,
  required VoidCallback onChooseAsmrDownloadDestination,
}) {
  return <Widget>[
    _SettingsSectionCard(
      title: i18n.tr('settings_group_download'),
      children: [
        Consumer(
          builder: (context, ref, _) {
            final destinationRoot = ref.watch(
              settingsStateProvider.select(
                (s) => s.value?.asmrDownloadDestinationRoot,
              ),
            );
            final asmrDownloadPathOperation = ref.watch(
              uiOperationForScopeProvider(
                UiOperationScope.settingsAsmrDownloadPath,
              ),
            );
            final enabled = !asmrDownloadPathOperation.isBusy;
            final disabledColor = cs.onSurface.withValues(alpha: 0.38);
            return AppEntryInkWell(
              borderRadius: AppRadius.borderCard,
              onTap: enabled ? onChooseAsmrDownloadDestination : null,
              child: ListTile(
                enabled: enabled,
                title: _SettingsTitleBlock(
                  title: i18n.tr('asmr_download_path_setting'),
                  titleColor: enabled ? null : disabledColor,
                  subtitle: Text(
                    destinationRoot == null || destinationRoot.trim().isEmpty
                        ? i18n.tr('asmr_download_path_not_set')
                        : PathDisplay.displayPathFor(destinationRoot),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                leading: _settingsIcon(
                  Icons.folder_rounded,
                  enabled ? cs.primary : disabledColor,
                ),
                trailing: SizedBox(
                  width: 40,
                  height: 40,
                  child: Center(
                    child: AnimatedSwitcher(
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : kAppMotionFast,
                      switchInCurve: kAppFadeCurve,
                      switchOutCurve: kAppFadeCurve,
                      child: asmrDownloadPathOperation.isBusy
                          ? const SizedBox.square(
                              key: ValueKey('busy'),
                              dimension: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                              ),
                            )
                          : Icon(
                              Icons.folder_open_rounded,
                              key: const ValueKey('idle'),
                              size: 20,
                              color: enabled
                                  ? cs.onSurfaceVariant
                                  : disabledColor,
                            ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        _settingsDropdownTile<AsmrDownloadConflictPolicy>(
          title: i18n.tr('asmr_download_conflict_setting'),
          icon: Icons.rule_folder_rounded,
          iconColor: cs.primary,
          select: (s) =>
              s?.asmrDownloadConflictPolicy ??
              AsmrDownloadConflictPolicy.overwrite,
          values: AsmrDownloadConflictPolicy.values,
          labelFor: (value) => i18n.tr(
            value == AsmrDownloadConflictPolicy.overwrite
                ? 'asmr_download_conflict_overwrite'
                : 'asmr_download_conflict_skip',
          ),
          onSave: settings.setAsmrDownloadConflictPolicy,
        ),
        _settingsDropdownTile<int>(
          title: i18n.tr('asmr_download_retry_count'),
          icon: Icons.refresh_rounded,
          iconColor: cs.primary,
          select: (s) =>
              s?.asmrDownloadRetryCount ?? kDefaultAsmrDownloadRetryCount,
          values: [
            for (
              var value = kMinAsmrDownloadRetryCount;
              value <= kMaxAsmrDownloadRetryCount;
              value++
            )
              value,
          ],
          labelFor: (value) => value.toString(),
          onSave: settings.setAsmrDownloadRetryCount,
        ),
        _settingsDropdownTile<int>(
          title: i18n.tr('asmr_download_thread_count'),
          icon: Icons.alt_route_rounded,
          iconColor: cs.primary,
          select: (s) =>
              s?.asmrDownloadThreadCount ?? kDefaultAsmrDownloadThreadCount,
          values: [
            for (
              var value = kMinAsmrDownloadThreadCount;
              value <= kMaxAsmrDownloadThreadCount;
              value++
            )
              value,
          ],
          labelFor: (value) => value.toString(),
          onSave: settings.setAsmrDownloadThreadCount,
        ),
      ],
    ),
    _SettingsSectionCard(
      title: i18n.tr('settings_group_download_files'),
      children: [
        _settingsSwitchTile(
          title: i18n.tr('asmr_download_save_metadata_setting'),
          icon: Icons.description_outlined,
          iconColor: cs.primary,
          select: (s) => s?.asmrDownloadSaveMetadata ?? true,
          onSave: settings.setAsmrDownloadSaveMetadata,
        ),
        _settingsSwitchTile(
          title: i18n.tr('asmr_download_save_cover'),
          icon: Icons.image_outlined,
          iconColor: cs.primary,
          select: (s) => s?.asmrDownloadSaveCover ?? true,
          onSave: settings.setAsmrDownloadSaveCover,
        ),
        Consumer(
          builder: (context, ref, _) {
            final fields = ref.watch(
              settingsStateProvider.select(
                (s) =>
                    s.value?.asmrDownloadFolderNameFields ??
                    kDefaultAsmrDownloadFolderNameFields,
              ),
            );
            return AppEntryInkWell(
              borderRadius: AppRadius.borderCard,
              onTap: () => AppBottomSheet.show<void>(
                context: context,
                builder: (_) => const AsmrDownloadFolderNameSettingsSheet(),
              ),
              child: ListTile(
                title: _SettingsTitleBlock(
                  title: i18n.tr('asmr_download_folder_name_setting'),
                  subtitle: Text(
                    fields
                        .map(
                          (field) =>
                              asmrDownloadFolderNameFieldLabel(i18n, field),
                        )
                        .join(' - '),
                    softWrap: true,
                  ),
                ),
                leading: _settingsIcon(
                  Icons.drive_file_rename_outline_rounded,
                  cs.primary,
                ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: cs.onSurfaceVariant,
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              ),
            );
          },
        ),
      ],
    ),
  ];
}
