part of 'settings_tab.dart';

List<_SettingsSectionCard> _buildSettingsAsmrSection({
  required AppLanguageProvider i18n,
  required SettingsRepository settings,
  required ColorScheme cs,
  required VoidCallback onChooseAsmrDownloadDestination,
}) {
  return [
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
              borderRadius: BorderRadius.circular(
                AppDesignTokens.of(context).radiusCard,
              ),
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
        _SettingsDropdownTile<int>(
          title: i18n.tr('asmr_download_speed_limit'),
          icon: Icons.speed_rounded,
          iconColor: cs.primary,
          select: (s) => s?.asmrDownloadSpeedLimitMB ?? 0,
          values: asmrDownloadSpeedLimits,
          labelFor: (v) =>
              v == 0 ? i18n.tr('asmr_download_unlimited') : '$v MB/s',
          onSave: settings.setAsmrDownloadSpeedLimitMB,
        ),
        _SettingsDropdownTile<AsmrDownloadConflictPolicy>(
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
        _SettingsDropdownTile<int>(
          title: i18n.tr('asmr_download_retry_count'),
          icon: Icons.refresh_rounded,
          iconColor: cs.primary,
          select: (s) =>
              s?.asmrDownloadRetryCount ?? kDefaultAsmrDownloadRetryCount,
          values: List.generate(
            kMaxAsmrDownloadRetryCount - kMinAsmrDownloadRetryCount + 1,
            (i) => kMinAsmrDownloadRetryCount + i,
          ),
          labelFor: (value) => value.toString(),
          onSave: settings.setAsmrDownloadRetryCount,
        ),
        _SettingsDropdownTile<int>(
          title: i18n.tr('asmr_download_thread_count'),
          icon: Icons.alt_route_rounded,
          iconColor: cs.primary,
          select: (s) =>
              s?.asmrDownloadThreadCount ?? kDefaultAsmrDownloadThreadCount,
          values: List.generate(
            kMaxAsmrDownloadThreadCount - kMinAsmrDownloadThreadCount + 1,
            (i) => kMinAsmrDownloadThreadCount + i,
          ),
          labelFor: (value) => value.toString(),
          onSave: settings.setAsmrDownloadThreadCount,
        ),
      ],
    ),
    _SettingsSectionCard(
      title: i18n.tr('settings_group_download_files'),
      children: [
        Consumer(
          builder: (context, ref, _) {
            final value = ref.watch(
              settingsStateProvider.select(
                (s) => s.value?.asmrDownloadGroups ?? 'all',
              ),
            );
            final preset = AsmrDownloadPreset.values
                .where((p) => p.groups == value)
                .firstOrNull;
            String groupLabel(AsmrDownloadFileGroup group) => switch (group) {
              AsmrDownloadFileGroup.image => i18n.tr(
                'asmr_download_file_group_image',
              ),
              AsmrDownloadFileGroup.subtitle => i18n.tr('subtitles'),
              _ => group.name.toUpperCase(),
            };
            String formatCustomGroups(String raw) {
              final names = raw.split(',').toSet();
              final labels = [
                for (final group in AsmrDownloadFileGroup.values)
                  if (names.contains(group.name)) groupLabel(group),
              ];
              return labels.isEmpty ? raw.toUpperCase() : labels.join(', ');
            }

            return AppEntryInkWell(
              borderRadius: BorderRadius.circular(
                AppDesignTokens.of(context).radiusCard,
              ),
              onTap: () async {
                var groups = value;
                final platform = Theme.of(context).platform;
                final android = platform == TargetPlatform.android;
                Widget buildPicker(BuildContext context) => StatefulBuilder(
                  builder: (context, update) {
                    final names = groups.split(',').toSet();
                    final title = i18n.tr('asmr_download_preset');
                    const icon = Icons.checklist_rounded;
                    const fileTypes = AsmrDownloadFileGroup.values;
                    const columns = 4;
                    Widget fileTypeRow(Iterable<AsmrDownloadFileGroup> row) =>
                        Row(
                          spacing: 8,
                          children: [
                            for (final group in row)
                              Expanded(
                                child: appNoPointerInkTheme(
                                  context: context,
                                  androidPressHighlight: true,
                                  child: FilterChip(
                                    materialTapTargetSize:
                                        AppControlMetrics.compactTapTargetSize(
                                          platform,
                                        ),
                                    labelPadding: EdgeInsets.zero,
                                    label: Center(
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(groupLabel(group)),
                                      ),
                                    ),
                                    selected:
                                        groups == 'all' ||
                                        names.contains(group.name),
                                    onSelected: (checked) => update(() {
                                      if (groups == 'all') {
                                        names.addAll(
                                          AsmrDownloadFileGroup.values.map(
                                            (g) => g.name,
                                          ),
                                        );
                                      }
                                      names.remove('all');
                                      if (checked) {
                                        names.add(group.name);
                                      } else {
                                        names.remove(group.name);
                                      }
                                      groups = names.isEmpty
                                          ? ''
                                          : normalizeDownloadGroups(
                                              names.join(','),
                                            );
                                    }),
                                  ),
                                ),
                              ),
                          ],
                        );

                    final content = SingleChildScrollView(
                      padding: android ? AppBottomSheet.contentPadding : null,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Theme(
                            data: AppEntryInkWell.entryTheme(context),
                            child: ListTileTheme.merge(
                              minTileHeight:
                                  AppControlMetrics.modalTileMinHeight(
                                    platform,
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
                                  for (final option
                                      in AsmrDownloadPreset.values)
                                    ListTile(
                                      contentPadding:
                                          AppControlMetrics.modalTilePadding,
                                      title: Text(
                                        i18n.tr('asmr_preset_${option.name}'),
                                      ),
                                      trailing: groups == option.groups
                                          ? Icon(
                                              Icons.check_rounded,
                                              color: cs.primary,
                                            )
                                          : null,
                                      onTap: () =>
                                          update(() => groups = option.groups),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          fileTypeRow(fileTypes.take(columns)),
                          if (!android) const SizedBox(height: 8),
                          fileTypeRow(fileTypes.skip(columns)),
                        ],
                      ),
                    );
                    final actions = AppBottomSheetActions(
                      cancelLabel: i18n.tr('cancel'),
                      confirmLabel: i18n.tr('confirm'),
                      onCancel: () => Navigator.of(context).pop(),
                      onConfirm: groups.isEmpty
                          ? null
                          : () => Navigator.of(context).pop(groups),
                    );
                    if (!android) {
                      return AppDialog(
                        title: title,
                        icon: icon,
                        content: content,
                        actions: actions,
                      );
                    }
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: AppBottomSheet.headerPadding,
                          child: AppBottomSheetHeader(icon: icon, title: title),
                        ),
                        Flexible(child: content),
                        Padding(
                          padding: AppBottomSheet.contentPadding,
                          child: actions,
                        ),
                      ],
                    );
                  },
                );
                final picker = android
                    ? AppBottomSheet.show<String>(
                        context: context,
                        builder: buildPicker,
                      )
                    : showAppDialog<String>(
                        context: context,
                        builder: buildPicker,
                      );
                final result = await picker;
                if (result != null && result != value) {
                  await settings.setAsmrDownloadGroups(result);
                }
              },
              child: ListTile(
                title: _SettingsTitleBlock(
                  title: i18n.tr('asmr_download_preset'),
                  subtitle: Text(
                    preset == null
                        ? formatCustomGroups(value)
                        : i18n.tr('asmr_preset_${preset.name}'),
                    softWrap: true,
                  ),
                ),
                leading: _settingsIcon(Icons.checklist_rounded, cs.primary),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  size: AppControlMetrics.standardIconSize,
                  color: cs.onSurfaceVariant,
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              ),
            );
          },
        ),
        _SettingsSwitchTile(
          title: i18n.tr('asmr_download_save_metadata_setting'),
          icon: Icons.description_outlined,
          iconColor: cs.primary,
          select: (s) => s?.asmrDownloadSaveMetadata ?? true,
          onSave: settings.setAsmrDownloadSaveMetadata,
        ),
        _SettingsSwitchTile(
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
              borderRadius: BorderRadius.circular(
                AppDesignTokens.of(context).radiusCard,
              ),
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
