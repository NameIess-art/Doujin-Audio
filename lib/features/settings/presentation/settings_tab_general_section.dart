part of 'settings_tab.dart';

List<_SettingsSectionCard> _buildSettingsLanguageSection({
  required BuildContext context,
  required AppLanguageProvider i18n,
  required SettingsRepository settings,
  required ColorScheme cs,
}) {
  return [
    _SettingsSectionCard(
      title: i18n.tr('language'),
      children: [
        _settingsChoice<AppLanguagePreference>(
          leading: _settingsIcon(Icons.language_rounded, cs.primary),
          title: i18n.tr('interface_language'),
          value: i18n.preference,
          values: AppLanguagePreference.values,
          labelFor: (preference) {
            final language = preference.explicitLanguage;
            return language == null
                ? i18n.tr('follow_system')
                : i18n.languageName(language);
          },
          onChanged: _saveChoice(context, i18n.setLanguagePreference),
        ),
        _SettingsDropdownTile<ContentLanguagePreference>(
          title: i18n.tr('dlsite_metadata_language'),
          icon: Icons.storefront_rounded,
          iconColor: cs.primary,
          select: (s) =>
              s?.dlsiteMetadataLanguage ?? ContentLanguagePreference.followPage,
          values: ContentLanguagePreference.values,
          labelFor: (preference) => i18n.tr(asmrLanguageLabelKey(preference)),
          onSave: settings.setDlsiteMetadataLanguage,
        ),
        Consumer(
          builder: (context, ref, _) {
            final preference = ref.watch(
              asmrLibraryGlobalStateProvider.select(
                (state) =>
                    state.value?.contentLanguagePreference ??
                    ContentLanguagePreference.followPage,
              ),
            );
            final controller = ref.read(asmrLibraryControllerProvider);
            return _settingsChoice<ContentLanguagePreference>(
              leading: _settingsIcon(Icons.translate_rounded, cs.primary),
              title: i18n.tr('asmr_page_language'),
              value: preference,
              values: ContentLanguagePreference.values,
              labelFor: (value) => i18n.tr(asmrLanguageLabelKey(value)),
              onChanged: controller == null
                  ? null
                  : _saveChoice(
                      context,
                      controller.setContentLanguagePreference,
                    ),
            );
          },
        ),
      ],
    ),
  ];
}

List<_SettingsSectionCard> _buildSettingsGeneralSection({
  required BuildContext context,
  required AppLanguageProvider i18n,
  required SettingsRepository settings,
  required ColorScheme cs,
}) {
  return [
    ..._buildSettingsLanguageSection(
      context: context,
      i18n: i18n,
      settings: settings,
      cs: cs,
    ),
    ..._buildSettingsPageDisplaySection(i18n: i18n, settings: settings, cs: cs),
    _SettingsSectionCard(
      title: i18n.tr('settings_group_startup_behavior'),
      children: [
        if (Theme.of(context).platform == TargetPlatform.windows) ...[
          _SettingsDropdownTile<WindowsCloseBehavior>(
            title: i18n.tr('windows_close_behavior'),
            icon: Icons.close_rounded,
            iconColor: cs.primary,
            select: (s) =>
                s?.windowsCloseBehavior ?? WindowsCloseBehavior.minimizeToTray,
            values: WindowsCloseBehavior.values,
            labelFor: (value) => i18n.tr(
              value == WindowsCloseBehavior.exitApp
                  ? 'windows_exit_app'
                  : 'windows_minimize_to_tray',
            ),
            onSave: settings.setWindowsCloseBehavior,
          ),
          _SettingsSwitchTile(
            title: i18n.tr('windows_launch_at_startup'),
            icon: Icons.power_settings_new_rounded,
            iconColor: cs.primary,
            select: (s) => s?.windowsLaunchAtStartup ?? false,
            onSave: settings.setWindowsLaunchAtStartup,
          ),
        ],
        Consumer(
          builder: (context, ref, _) {
            final (showLocal, showAsmr, showMyPage, startupPage) = ref.watch(
              settingsStateProvider.select(
                (state) => (
                  state.value?.showLocalLibrary ?? true,
                  state.value?.showAsmrOne ?? true,
                  state.value?.showMyPage ?? true,
                  state.value?.startupPage ?? StartupPage.library,
                ),
              ),
            );
            final availablePages = StartupPage.values
                .where((page) {
                  if (page == StartupPage.library) return showLocal;
                  if (page == StartupPage.asmrOne) return showAsmr;
                  if (page == StartupPage.my) return showMyPage;
                  return true;
                })
                .toList(growable: false);
            final effectiveStartupPage = availablePages.contains(startupPage)
                ? startupPage
                : availablePages.first;
            return _settingsChoice<StartupPage>(
              leading: _settingsIcon(Icons.home_rounded, cs.primary),
              title: i18n.tr('startup_page'),
              value: effectiveStartupPage,
              values: availablePages,
              labelFor: (page) => i18n.tr('startup_page_${page.name}'),
              onChanged: _saveChoice(context, settings.setStartupPage),
            );
          },
        ),
      ],
    ),
    _SettingsSectionCard(
      title: i18n.tr('settings_group_general_behavior'),
      children: [
        _SettingsSwitchTile(
          title: i18n.tr('reduce_animations'),
          icon: Icons.animation_rounded,
          iconColor: cs.primary,
          select: (s) => s?.reduceAnimations ?? false,
          onSave: settings.setReduceAnimations,
        ),
        if (Theme.of(context).platform != TargetPlatform.windows)
          Consumer(
            builder: (context, ref, _) {
              final enabled = ref.watch(
                settingsStateProvider.select(
                  (s) => s.value?.hapticFeedbackEnabled ?? true,
                ),
              );
              return SwitchListTile(
                title: _settingsTitle(i18n.tr('haptic_feedback_enabled')),
                value: enabled,
                onChanged: (value) async {
                  final saved = await saveSettingsWithFeedback(
                    context,
                    () => settings.setHapticFeedbackEnabled(value),
                  );
                  if (saved && value) {
                    unawaited(
                      AppInteractionFeedback.trigger(
                        AppInteractionFeedbackType.selection,
                      ),
                    );
                  }
                },
                secondary: _settingsIcon(Icons.vibration_rounded, cs.primary),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              );
            },
          ),
      ],
    ),
  ];
}

List<_SettingsSectionCard> _buildSettingsPageDisplaySection({
  required AppLanguageProvider i18n,
  required SettingsRepository settings,
  required ColorScheme cs,
}) {
  return [
    _SettingsSectionCard(
      title: i18n.tr('settings_group_page_display'),
      childrenUseOwnCards: true,
      children: [
        Consumer(
          builder: (context, ref, _) {
            final (showLocal, showAsmr, showMyPage, displayMode) = ref.watch(
              settingsStateProvider.select(
                (state) => (
                  state.value?.showLocalLibrary ?? true,
                  state.value?.showAsmrOne ?? true,
                  state.value?.showMyPage ?? true,
                  state.value?.workNameDisplay ?? WorkNameDisplay.workTitle,
                ),
              ),
            );
            final disabledColor = cs.onSurface.withValues(alpha: 0.38);
            Widget pageSwitch(
              Key key,
              String title,
              IconData icon,
              bool value,
              Future<void> Function(bool)? save,
            ) => SwitchListTile(
              key: key,
              title: _settingsTitle(
                title,
                color: save == null ? disabledColor : null,
              ),
              value: value,
              onChanged: save == null
                  ? null
                  : (next) => _saveSettingsSwitch(context, () => save(next)),
              secondary: _settingsIcon(
                icon,
                save == null ? disabledColor : cs.primary,
              ),
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            );
            return AppSettingsGroupCard(
              children: [
                pageSwitch(
                  const ValueKey<String>('settings_show_asmr_one_switch'),
                  i18n.tr('show_asmr_one'),
                  Icons.cloud_rounded,
                  showAsmr,
                  showLocal ? settings.setShowAsmrOne : null,
                ),
                pageSwitch(
                  const ValueKey<String>('settings_show_local_library_switch'),
                  i18n.tr('show_local_library'),
                  Icons.library_music_rounded,
                  showLocal,
                  showAsmr ? settings.setShowLocalLibrary : null,
                ),
                pageSwitch(
                  const ValueKey<String>('settings_show_my_page_switch'),
                  i18n.tr('nav_my'),
                  Icons.person_rounded,
                  showMyPage,
                  settings.setShowMyPage,
                ),
                _settingsChoice<WorkNameDisplay>(
                  leading: _settingsIcon(Icons.title_rounded, cs.primary),
                  title: i18n.tr('work_name_display'),
                  value: displayMode,
                  values: WorkNameDisplay.values,
                  labelFor: (mode) => i18n.tr('work_name_display_${mode.name}'),
                  onChanged: _saveChoice(context, settings.setWorkNameDisplay),
                ),
              ],
            );
          },
        ),
      ],
    ),
  ];
}

Widget _settingsIcon(IconData icon, Color color) {
  return Container(
    width: SettingsTileTheme.leadingWidth,
    alignment: Alignment.center,
    child: Icon(
      icon,
      color: color,
      size: AppDesignTokens.opticalIconSize(icon, SettingsTileTheme.iconSize),
    ),
  );
}
