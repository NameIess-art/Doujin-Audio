part of 'settings_tab.dart';

List<Widget> _buildSettingsLanguageSection({
  required BuildContext context,
  required AppLanguageProvider i18n,
  required SettingsRepository settings,
  required ColorScheme cs,
}) {
  return <Widget>[
    _SettingsSectionCard(
      title: i18n.tr('language'),
      children: [
        ListTile(
          leading: _settingsIcon(Icons.language_rounded, cs.primary),
          title: _settingsDropdownRow(
            label: _settingsTitle(i18n.tr('interface_language')),
            dropdown: _settingsDropdown<AppLanguagePreference>(
              value: i18n.preference,
              onChanged: (value) {
                if (value != null) {
                  unawaited(
                    saveSettingsWithFeedback(
                      context,
                      () => i18n.setLanguagePreference(value),
                    ),
                  );
                }
              },
              items: AppLanguagePreference.values.map((preference) {
                final language = preference.explicitLanguage;
                return DropdownMenuItem<AppLanguagePreference>(
                  value: preference,
                  child: _settingsDropdownText(
                    language == null
                        ? i18n.tr('follow_system')
                        : i18n.languageName(language),
                  ),
                );
              }).toList(),
            ),
          ),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        ),
        _settingsDropdownTile<ContentLanguagePreference>(
          title: i18n.tr('dlsite_metadata_language'),
          icon: Icons.storefront_rounded,
          iconColor: cs.primary,
          select: (s) =>
              s?.dlsiteMetadataLanguage ?? ContentLanguagePreference.followPage,
          values: ContentLanguagePreference.values,
          labelFor: (preference) {
            final language = preference.explicitLanguage;
            return language == null
                ? i18n.tr('follow_interface_language')
                : i18n.languageName(language);
          },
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
            return ListTile(
              leading: _settingsIcon(Icons.translate_rounded, cs.primary),
              title: _settingsDropdownRow(
                label: _settingsTitle(i18n.tr('asmr_page_language')),
                dropdown: _settingsDropdown<ContentLanguagePreference>(
                  value: preference,
                  onChanged: controller == null
                      ? null
                      : (value) {
                          if (value != null) {
                            unawaited(
                              saveSettingsWithFeedback(
                                context,
                                () => controller.setContentLanguagePreference(
                                  value,
                                ),
                              ),
                            );
                          }
                        },
                  items: ContentLanguagePreference.values
                      .map(
                        (value) => DropdownMenuItem<ContentLanguagePreference>(
                          value: value,
                          child: _settingsDropdownText(
                            i18n.tr(asmrLanguageLabelKey(value)),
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
      ],
    ),
  ];
}

List<Widget> _buildSettingsGeneralSection({
  required BuildContext context,
  required AppLanguageProvider i18n,
  required SettingsRepository settings,
  required SettingsCommandController settingsController,
  required ColorScheme cs,
}) {
  return <Widget>[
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
            return ListTile(
              leading: _settingsIcon(Icons.home_rounded, cs.primary),
              title: _settingsDropdownRow(
                label: _settingsTitle(i18n.tr('startup_page')),
                dropdown: _settingsDropdown<StartupPage>(
                  value: effectiveStartupPage,
                  onChanged: (value) {
                    if (value != null) {
                      unawaited(
                        saveSettingsWithFeedback(
                          context,
                          () => settings.setStartupPage(value),
                        ),
                      );
                    }
                  },
                  items: availablePages
                      .map(
                        (page) => DropdownMenuItem<StartupPage>(
                          value: page,
                          child: _settingsDropdownText(
                            i18n.tr('startup_page_${page.name}'),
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
      ],
    ),
    _SettingsSectionCard(
      title: i18n.tr('settings_group_general_behavior'),
      children: [
        _settingsSwitchTile(
          title: i18n.tr('reduce_animations'),
          icon: Icons.animation_rounded,
          iconColor: cs.primary,
          select: (s) => s?.reduceAnimations ?? false,
          onSave: settings.setReduceAnimations,
        ),
        if (defaultTargetPlatform != TargetPlatform.windows)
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

List<Widget> _buildSettingsPageDisplaySection({
  required AppLanguageProvider i18n,
  required SettingsRepository settings,
  required ColorScheme cs,
}) {
  return <Widget>[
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
            return AppSettingsGroupCard(
              children: [
                SwitchListTile(
                  key: const ValueKey<String>('settings_show_asmr_one_switch'),
                  title: _settingsTitle(
                    i18n.tr('show_asmr_one'),
                    color: showLocal ? null : disabledColor,
                  ),
                  value: showAsmr,
                  onChanged: showLocal
                      ? (value) => _saveSettingsSwitch(
                          context,
                          () => settings.setShowAsmrOne(value),
                        )
                      : null,
                  secondary: _settingsIcon(
                    Icons.cloud_rounded,
                    showLocal ? cs.primary : disabledColor,
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                ),
                SwitchListTile(
                  key: const ValueKey<String>(
                    'settings_show_local_library_switch',
                  ),
                  title: _settingsTitle(
                    i18n.tr('show_local_library'),
                    color: showAsmr ? null : disabledColor,
                  ),
                  value: showLocal,
                  onChanged: showAsmr
                      ? (value) => _saveSettingsSwitch(
                          context,
                          () => settings.setShowLocalLibrary(value),
                        )
                      : null,
                  secondary: _settingsIcon(
                    Icons.library_music_rounded,
                    showAsmr ? cs.primary : disabledColor,
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                ),
                SwitchListTile(
                  key: const ValueKey<String>('settings_show_my_page_switch'),
                  title: _settingsTitle(i18n.tr('nav_my')),
                  value: showMyPage,
                  onChanged: (value) => _saveSettingsSwitch(
                    context,
                    () => settings.setShowMyPage(value),
                  ),
                  secondary: _settingsIcon(
                    Icons.person_rounded,
                    cs.primary,
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                ),
                ListTile(
                  leading: _settingsIcon(Icons.title_rounded, cs.primary),
                  title: _settingsDropdownRow(
                    label: _settingsTitle(i18n.tr('work_name_display')),
                    dropdown: _settingsDropdown<WorkNameDisplay>(
                      value: displayMode,
                      onChanged: (value) {
                        if (value != null) {
                          unawaited(
                            saveSettingsWithFeedback(
                              context,
                              () => settings.setWorkNameDisplay(value),
                            ),
                          );
                        }
                      },
                      items: WorkNameDisplay.values
                          .map(
                            (mode) => DropdownMenuItem<WorkNameDisplay>(
                              value: mode,
                              child: _settingsDropdownText(
                                i18n.tr('work_name_display_${mode.name}'),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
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
