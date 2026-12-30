import 'subtitle_window_settings_sheet.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/app_settings_action_tile.dart';
import 'dart:convert';
import '../application/network_service_probe.dart';
import '../../../core/network/network_route_settings.dart';
import '../../asmr/domain/asmr_media_sources.dart';
import 'asmr_download_folder_name_settings_sheet.dart';
import '../../asmr/presentation/asmr_providers.dart';
import 'settings_providers.dart';
import 'dart:async';
import 'dart:math' show min;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../library/application/lan_pairing.dart';
import '../../library/presentation/library_providers.dart'
    show lanMediaServerServiceProvider;
import '../../player/application/playback_subtitle_service.dart';
import '../../player/application/subtitle_generation.dart';
import '../../player/application/subtitle_model_store.dart';
import '../../player/presentation/playback_providers.dart'
    show playbackSubtitleServiceProvider;
import '../../../core/translation/text_translation_service.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/presentation/app_settings_group_card.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/cache/app_cache_service.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/platform/windows_desktop_service.dart';
import '../application/settings_command_controller.dart';
import '../application/app_update_service.dart';
import '../application/settings_repository.dart';
import '../application/settings_state.dart';
import '../../../core/media/path_display.dart';
import '../../../core/ui/permission_action_controller.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/theme/theme_provider.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_slider_themes.dart';
import '../../../core/widgets/confirm_action_dialog.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/scroll_activity_gate.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../../core/widgets/unified_dropdown.dart';
import '../../../core/widgets/app_bottom_sheet.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../data_support/presentation/data_support_settings_controls.dart';
import '../../data_support/presentation/storage_usage_card.dart';
import '../../asmr/domain/asmr_download.dart';
import '../../asmr/presentation/asmr_language_labels.dart';
import 'permission_settings_controls.dart';
import 'app_update_flow.dart';
import 'about_page.dart';
import 'settings_tile_theme.dart';
import '../../../app/presentation/main_tab_state_mixin.dart';
import '../../../core/widgets/unified_popup_menu.dart';

part 'settings_tab_actions.dart';
part 'settings_tab_ai_section.dart';
part 'settings_tab_network_section.dart';
part 'settings_tab_general_section.dart';
part 'settings_tab_appearance_section.dart';
part 'settings_tab_playback_section.dart';
part 'settings_tab_asmr_section.dart';
part 'settings_tab_data_section.dart';
part 'settings_tab_update_section.dart';
part 'settings_tab_widgets.dart';

class SettingsTab extends ConsumerStatefulWidget {
  const SettingsTab({super.key, this.tabIndex = 3});

  final int tabIndex;

  @override
  ConsumerState<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends ConsumerState<SettingsTab>
    with WidgetsBindingObserver, MainTabStateMixin<SettingsTab> {
  final ValueNotifier<AppUpdateInfo?> _updateInfoNotifier =
      ValueNotifier<AppUpdateInfo?>(null);
  Future<AppVersionInfo>? _appVersionFuture;
  late final PermissionActionController? _permissionActionController =
      defaultTargetPlatform == TargetPlatform.windows
      ? null
      : PermissionActionController();
  late final AppUpdateFlow _updateFlow = AppUpdateFlow(
    permissionController: _permissionActionController,
    languageProvider: ref.read(appLanguageProviderInstanceProvider),
    updateService: ref.read(appUpdateServiceProvider),
  );
  bool _observingLifecycle = false;

  final ScrollController _scrollController = WindowsSmoothScrollController();
  final ScrollController _aboutDetailScrollController =
      WindowsSmoothScrollController();
  Object? _detailScrollOwner;
  ScrollController? _activeDetailScrollController;
  _SettingsCategory _selectedCategory = _SettingsCategory.common;
  Object? _detailLeaveGuardOwner;
  _SettingsLeaveGuard? _detailLeaveGuard;
  _AiSettingsDraft? _aiDraft;
  _NetworkSettingsDraft? _networkDraft;

  static const double _masterDetailBreakpoint = 880;
  static const double _masterRailWidth = 248;
  static const double _masterDetailContentMaxWidth = 660;

  void _preserveAiDraft(_AiSettingsDraft? draft) {
    _aiDraft = draft;
  }

  void _preserveNetworkDraft(_NetworkSettingsDraft? draft) {
    _networkDraft = draft;
  }

  void _registerDetailLeaveGuard(Object owner, _SettingsLeaveGuard? guard) {
    if (guard != null) {
      _detailLeaveGuardOwner = owner;
      _detailLeaveGuard = guard;
    } else if (identical(_detailLeaveGuardOwner, owner)) {
      _detailLeaveGuardOwner = null;
      _detailLeaveGuard = null;
    }
  }

  Future<void> _selectMasterCategory(_SettingsCategory category) async {
    if (category == _selectedCategory) return;
    final guard = _detailLeaveGuard;
    if (guard != null) {
      final canLeave = await guard();
      if (!canLeave || !mounted) return;
    }
    setState(() {
      _detailLeaveGuardOwner = null;
      _detailLeaveGuard = null;
      _selectedCategory = category;
    });
  }

  @override
  int get tabIndex => widget.tabIndex;
  @override
  bool get handlesScrollToTop =>
      TickerMode.getValuesNotifier(context).value.enabled;

  void _registerDetailScrollController(
    Object owner,
    ScrollController? controller,
  ) {
    if (controller != null) {
      _detailScrollOwner = owner;
      _activeDetailScrollController = controller;
    } else if (identical(_detailScrollOwner, owner)) {
      _detailScrollOwner = null;
      _activeDetailScrollController = null;
    }
  }

  @override
  ScrollController get mainScrollController {
    final active = _activeDetailScrollController;
    if (active != null && active.hasClients) return active;
    if (_aboutDetailScrollController.hasClients) {
      return _aboutDetailScrollController;
    }
    return _scrollController;
  }

  Future<T> _runSettingsOperation<T>({
    required UiOperationScope scope,
    required String labelKey,
    required UiOperationTask<T> task,
  }) {
    return ref
        .read(uiOperationServiceProvider)
        .run<T>(scope: scope, labelKey: labelKey, task: task);
  }

  @override
  void initState() {
    super.initState();
    if (_permissionActionController != null) {
      WidgetsBinding.instance.addObserver(this);
      _observingLifecycle = true;
    }
    final controller = ref.read(mainScreenControllerProvider);
    initTabState(controller.scrollToTopTab, controller.stopScrollTab);
  }

  Future<AppVersionInfo> _ensureAppVersionFuture() {
    return _appVersionFuture ??= ref
        .read(appUpdateServiceProvider)
        .currentAppVersion();
  }

  @override
  void dispose() {
    disposeTabState();
    _scrollController.dispose();
    _aboutDetailScrollController.dispose();
    _activeDetailScrollController = null;
    _detailScrollOwner = null;
    _updateInfoNotifier.dispose();
    _permissionActionController?.dispose();
    if (_observingLifecycle) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _permissionActionController;
    if (controller != null && state == AppLifecycleState.resumed) {
      unawaited(controller.handleAppResumed());
    }
  }

  void _openAboutPage() {
    final versionFuture = _ensureAppVersionFuture();
    Navigator.of(context).push(
      buildAppPageRoute<void>(
        context: context,
        child: AboutPage(versionFuture: versionFuture),
      ),
    );
  }

  void _showSubtitleWindowSettings(BuildContext context) {
    AppBottomSheet.show<void>(
      context: context,
      builder: (_) => const SubtitleWindowSettingsSheet(),
    );
  }

  Future<void> _chooseAsmrDownloadDestination() async {
    final operations = ref.read(uiOperationServiceProvider);
    const scope = UiOperationScope.settingsAsmrDownloadPath;
    if (operations.isBusy(scope)) return;
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    try {
      await operations.run<void>(
        scope: scope,
        labelKey: 'loading_dot',
        cancelPrevious: false,
        task: (_) async {
          final manager = ref.read(asmrDownloadManagerProvider);
          if (manager == null) return;
          final folder = await manager.pickDestinationFolder(
            dialogTitle: i18n.tr('asmr_download_choose_path'),
          );
          if (!mounted || folder == null || folder.trim().isEmpty) return;
          await saveSettingsWithFeedback(
            context,
            () => ref
                .read(settingsRepositoryProvider)
                .setAsmrDownloadDestinationRoot(folder),
          );
        },
      );
    } catch (error, stackTrace) {
      AppLogService.error(
        'download_destination_selection_failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) return;
      showAppSnackBar(
        context,
        i18n.tr('operation_failed_retry'),
        tone: AppFeedbackTone.destructive,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final mediaPadding = MediaQuery.paddingOf(context);
    final bottomInset = mediaPadding.bottom + MobileOverlayInset.of(context);
    final leftInset = 16 + mediaPadding.left;
    final rightInset = 16 + mediaPadding.right;
    final contentTopInset = AppPageHeaderMetrics.contentTopInset(context);
    final tokens = AppDesignTokens.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return ScrollActivityGate(
      child: PageHeaderInset(
        topInset: contentTopInset,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isMasterDetail =
                constraints.maxWidth >= _masterDetailBreakpoint &&
                (theme.platform == TargetPlatform.windows ||
                    constraints.maxWidth > constraints.maxHeight);
            if (isMasterDetail) {
              return Stack(
                key: const ValueKey('settings_master_detail_layout'),
                children: [
                  Positioned.fill(
                    child: buildScrollToTopTransition(
                      AppPageContentTransition(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              width: _masterRailWidth + mediaPadding.left,
                              child: ListView(
                                key: const ValueKey(
                                  'settings_master_rail_list',
                                ),
                                controller: _scrollController,
                                padding: EdgeInsets.fromLTRB(
                                  12 + mediaPadding.left,
                                  contentTopInset,
                                  12,
                                  bottomInset + AppSpacing.sm,
                                ),
                                children: [
                                  for (final category
                                      in _SettingsCategory.values)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 4),
                                      child: _SettingsMasterRailTile(
                                        category: category,
                                        i18n: i18n,
                                        selected: category == _selectedCategory,
                                        onTap: () => unawaited(
                                          _selectMasterCategory(category),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            Padding(
                              padding: EdgeInsets.only(top: contentTopInset),
                              child: VerticalDivider(
                                width: 1,
                                thickness: 1,
                                color: cs.outlineVariant.withValues(
                                  alpha: tokens.subtleBorderAlpha,
                                ),
                              ),
                            ),
                            Expanded(
                              child: KeyedSubtree(
                                key: ValueKey<String>(
                                  'settings_master_detail_${_selectedCategory.name}',
                                ),
                                child:
                                    _selectedCategory == _SettingsCategory.about
                                    ? AboutPage(
                                        versionFuture:
                                            _ensureAppVersionFuture(),
                                        embedded: true,
                                        maxContentWidth:
                                            _masterDetailContentMaxWidth,
                                        scrollController:
                                            _aboutDetailScrollController,
                                      )
                                    : _SettingsCategoryBody(
                                        category: _selectedCategory,
                                        maxContentWidth:
                                            _masterDetailContentMaxWidth,
                                        useLeftMediaPadding: false,
                                        onRegisterScrollController:
                                            _registerDetailScrollController,
                                        updateInfoListenable:
                                            _updateInfoNotifier,
                                        currentVersion:
                                            _selectedCategory ==
                                                _SettingsCategory
                                                    .updatesPermissions
                                            ? _ensureAppVersionFuture()
                                            : null,
                                        onShowSubtitleWindowSettings: () =>
                                            _showSubtitleWindowSettings(
                                              context,
                                            ),
                                        onChooseAsmrDownloadDestination:
                                            _chooseAsmrDownloadDestination,
                                        onClearApplicationCache: () =>
                                            _clearApplicationCache(context),
                                        onCheckForUpdates: () =>
                                            _checkForUpdates(context),
                                        onRegisterLeaveGuard:
                                            _registerDetailLeaveGuard,
                                        aiDraft: _aiDraft,
                                        onPreserveAiDraft: _preserveAiDraft,
                                        networkDraft: _networkDraft,
                                        onPreserveNetworkDraft:
                                            _preserveNetworkDraft,
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: TopPageHeader(
                      icon: Icons.settings_rounded,
                      topCapsuleTitle: i18n.tr('settings'),
                    ),
                  ),
                ],
              );
            }

            return Stack(
              children: [
                Positioned.fill(
                  child: buildScrollToTopTransition(
                    AppPageContentTransition(
                      child: ListView(
                        controller: _scrollController,
                        padding: EdgeInsets.fromLTRB(
                          leftInset,
                          contentTopInset,
                          rightInset,
                          bottomInset + AppSpacing.sm,
                        ),
                        clipBehavior: Clip.none,
                        children: [
                          Center(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: tokens.compactContentMaxWidth,
                              ),
                              child: SettingsTileTheme.categories(
                                child: AppSettingsGroupCard(
                                  children: [
                                    for (final category
                                        in _SettingsCategory.values)
                                      _SettingsCategoryTile(
                                        category: category,
                                        i18n: i18n,
                                        onTap: () =>
                                            _openSettingsCategory(category),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: TopPageHeader(
                    icon: Icons.settings_rounded,
                    topCapsuleTitle: i18n.tr('settings'),
                    collapseController: _scrollController,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  void _openSettingsCategory(_SettingsCategory category) {
    if (category == _SettingsCategory.about) {
      _openAboutPage();
      return;
    }
    Navigator.of(context).push(
      buildAppPageRoute<void>(
        context: context,
        child: _SettingsCategoryPage(
          category: category,
          updateInfoListenable: _updateInfoNotifier,
          currentVersion: category == _SettingsCategory.updatesPermissions
              ? _ensureAppVersionFuture()
              : null,
          onShowSubtitleWindowSettings: () =>
              _showSubtitleWindowSettings(context),
          onChooseAsmrDownloadDestination: _chooseAsmrDownloadDestination,
          onClearApplicationCache: () => _clearApplicationCache(context),
          onCheckForUpdates: () => _checkForUpdates(context),
          aiDraft: _aiDraft,
          onPreserveAiDraft: _preserveAiDraft,
          networkDraft: _networkDraft,
          onPreserveNetworkDraft: _preserveNetworkDraft,
        ),
      ),
    );
  }
}

enum _SettingsCategory {
  common('section_common', 'section_common_subtitle', Icons.tune_rounded),
  appearance(
    'section_appearance',
    'section_appearance_subtitle',
    Icons.palette_outlined,
  ),
  playback(
    'section_playback',
    'section_playback_subtitle',
    Icons.play_circle_outline_rounded,
  ),
  aiModels(
    'section_ai_models',
    'section_ai_models_subtitle',
    Icons.auto_awesome_outlined,
  ),
  asmrDownload(
    'section_asmr_download',
    'section_asmr_download_subtitle',
    Icons.download_rounded,
  ),
  network('section_network', 'section_network_subtitle', Icons.public_rounded),
  dataStorage(
    'section_data_storage',
    'section_data_storage_subtitle',
    Icons.storage_rounded,
  ),
  updatesPermissions(
    'section_updates_permissions',
    'section_updates_permissions_subtitle',
    Icons.system_update_alt_rounded,
  ),
  about('about', 'about_subtitle', Icons.info_outline_rounded);

  const _SettingsCategory(this.labelKey, this.subtitleKey, this.icon);

  final String labelKey;
  final String subtitleKey;
  final IconData icon;

  String labelKeyFor(TargetPlatform platform) {
    if (platform == TargetPlatform.windows) {
      return switch (this) {
        _SettingsCategory.updatesPermissions => 'settings_group_updates',
        _ => labelKey,
      };
    }
    return labelKey;
  }

  String subtitleKeyFor(TargetPlatform platform) {
    if (platform == TargetPlatform.windows) {
      return switch (this) {
        _SettingsCategory.dataStorage =>
          'section_data_storage_windows_subtitle',
        _SettingsCategory.updatesPermissions =>
          'section_updates_permissions_windows_subtitle',
        _ => subtitleKey,
      };
    }
    return subtitleKey;
  }
}

class _SettingsCategoryTile extends StatelessWidget {
  const _SettingsCategoryTile({
    required this.category,
    required this.i18n,
    required this.onTap,
  });

  final _SettingsCategory category;
  final AppLanguageProvider i18n;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final listTileTheme = ListTileTheme.of(context);
    return AppEntryInkWell(
      borderRadius: BorderRadius.circular(
        AppDesignTokens.of(context).radiusCard,
      ),
      onTap: onTap,
      child: ListTile(
        leading: _settingsIcon(category.icon, cs.primary),
        trailing: Icon(
          Icons.chevron_right_rounded,
          color: cs.onSurfaceVariant,
          size: 20,
        ),
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              i18n.tr(category.labelKeyFor(theme.platform)),
              maxLines: 2,
              softWrap: true,
              overflow: TextOverflow.ellipsis,
              style:
                  listTileTheme.titleTextStyle ?? theme.textTheme.titleMedium,
            ),
            Text(
              i18n.tr(category.subtitleKeyFor(theme.platform)),
              maxLines: 2,
              softWrap: true,
              overflow: TextOverflow.ellipsis,
              style:
                  listTileTheme.subtitleTextStyle ?? theme.textTheme.bodyMedium,
            ),
          ],
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        minTileHeight: SettingsTileTheme.minTileHeight,
        titleAlignment: ListTileTitleAlignment.center,
      ),
    );
  }
}

class _SettingsMasterRailTile extends StatelessWidget {
  const _SettingsMasterRailTile({
    required this.category,
    required this.i18n,
    required this.selected,
    required this.onTap,
  });

  final _SettingsCategory category;
  final AppLanguageProvider i18n;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusCard);
    final label = i18n.tr(category.labelKeyFor(theme.platform));
    final needsBorder =
        tokens.highContrast ||
        tokens.pureBlack ||
        MediaQuery.highContrastOf(context);
    final foreground = selected ? cs.onSecondaryContainer : cs.onSurface;
    final iconColor = selected ? cs.primary : cs.onSurfaceVariant;

    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        key: ValueKey<String>('settings_master_rail_${category.name}'),
        color: selected ? cs.secondaryContainer : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: selected && needsBorder
              ? BorderSide(color: appOverlayBorderColor(cs, tokens))
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: AppEntryInkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs,
            ),
            child: Row(
              children: [
                Icon(
                  category.icon,
                  color: iconColor,
                  size: AppDesignTokens.opticalIconSize(category.icon, 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 2,
                    softWrap: true,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: foreground,
                      fontWeight: selected
                          ? (theme.platform == TargetPlatform.windows
                                ? FontWeight.w600
                                : FontWeight.w700)
                          : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsCategoryPage extends ConsumerWidget {
  const _SettingsCategoryPage({
    required this.category,
    required this.updateInfoListenable,
    required this.currentVersion,
    required this.onShowSubtitleWindowSettings,
    required this.onChooseAsmrDownloadDestination,
    required this.onClearApplicationCache,
    required this.onCheckForUpdates,
    this.aiDraft,
    this.onPreserveAiDraft,
    this.networkDraft,
    this.onPreserveNetworkDraft,
  }) : assert(category != _SettingsCategory.about);

  final _SettingsCategory category;
  final ValueListenable<AppUpdateInfo?> updateInfoListenable;
  final Future<AppVersionInfo>? currentVersion;
  final VoidCallback onShowSubtitleWindowSettings;
  final VoidCallback onChooseAsmrDownloadDestination;
  final VoidCallback onClearApplicationCache;
  final VoidCallback onCheckForUpdates;
  final _AiSettingsDraft? aiDraft;
  final ValueChanged<_AiSettingsDraft?>? onPreserveAiDraft;
  final _NetworkSettingsDraft? networkDraft;
  final ValueChanged<_NetworkSettingsDraft?>? onPreserveNetworkDraft;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final contentTopInset = AppPageHeaderMetrics.contentTopInset(context);

    return ScrollActivityGate(
      child: Scaffold(
        backgroundColor: cs.surface,
        body: PageHeaderInset(
          topInset: contentTopInset,
          child: Stack(
            children: [
              AppPageContentTransition(
                child: _SettingsCategoryBody(
                  category: category,
                  maxContentWidth: tokens.compactContentMaxWidth,
                  useLeftMediaPadding: true,
                  updateInfoListenable: updateInfoListenable,
                  currentVersion: currentVersion,
                  onShowSubtitleWindowSettings: onShowSubtitleWindowSettings,
                  onChooseAsmrDownloadDestination:
                      onChooseAsmrDownloadDestination,
                  onClearApplicationCache: onClearApplicationCache,
                  onCheckForUpdates: onCheckForUpdates,
                  aiDraft: aiDraft,
                  onPreserveAiDraft: onPreserveAiDraft,
                  networkDraft: networkDraft,
                  onPreserveNetworkDraft: onPreserveNetworkDraft,
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: TopPageHeader(
                  icon: category.icon,
                  title: i18n.tr(
                    category.labelKeyFor(Theme.of(context).platform),
                  ),
                  leading: const AppHeaderBackButton(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsCategoryBody extends ConsumerStatefulWidget {
  const _SettingsCategoryBody({
    required this.category,
    required this.maxContentWidth,
    required this.useLeftMediaPadding,
    required this.updateInfoListenable,
    required this.currentVersion,
    required this.onShowSubtitleWindowSettings,
    required this.onChooseAsmrDownloadDestination,
    required this.onClearApplicationCache,
    required this.onCheckForUpdates,
    this.onRegisterLeaveGuard,
    this.onRegisterScrollController,
    this.aiDraft,
    this.onPreserveAiDraft,
    this.networkDraft,
    this.onPreserveNetworkDraft,
  }) : assert(category != _SettingsCategory.about);

  final _SettingsCategory category;
  final double maxContentWidth;
  final bool useLeftMediaPadding;
  final ValueListenable<AppUpdateInfo?> updateInfoListenable;
  final Future<AppVersionInfo>? currentVersion;
  final VoidCallback onShowSubtitleWindowSettings;
  final VoidCallback onChooseAsmrDownloadDestination;
  final VoidCallback onClearApplicationCache;
  final VoidCallback onCheckForUpdates;
  final _RegisterLeaveGuard? onRegisterLeaveGuard;
  final void Function(Object owner, ScrollController? controller)?
  onRegisterScrollController;
  final _AiSettingsDraft? aiDraft;
  final ValueChanged<_AiSettingsDraft?>? onPreserveAiDraft;
  final _NetworkSettingsDraft? networkDraft;
  final ValueChanged<_NetworkSettingsDraft?>? onPreserveNetworkDraft;

  @override
  ConsumerState<_SettingsCategoryBody> createState() =>
      _SettingsCategoryBodyState();
}

class _SettingsCategoryBodyState extends ConsumerState<_SettingsCategoryBody> {
  final ScrollController _scrollController = WindowsSmoothScrollController();
  final Map<int, GlobalKey> _sectionTitleKeys = <int, GlobalKey>{};
  final _sectionTitleLayerKey = GlobalKey();
  final BackdropKey _sectionTitleBackdropKey = BackdropKey();
  final ValueNotifier<int> _sectionLayoutRevision = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    widget.onRegisterScrollController?.call(this, _scrollController);
  }

  @override
  void didUpdateWidget(covariant _SettingsCategoryBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onRegisterScrollController !=
        widget.onRegisterScrollController) {
      oldWidget.onRegisterScrollController?.call(this, null);
      widget.onRegisterScrollController?.call(this, _scrollController);
    }
  }

  @override
  void dispose() {
    widget.onRegisterScrollController?.call(this, null);
    _scrollController.dispose();
    _sectionLayoutRevision.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final settings = ref.read(settingsRepositoryProvider);
    final settingsController = ref.read(settingsCommandControllerProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final platform = theme.platform;
    final contentTopInset = AppPageHeaderMetrics.contentTopInset(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final bottomInset = mediaPadding.bottom + MobileOverlayInset.of(context);
    final leftInset =
        16.0 + (widget.useLeftMediaPadding ? mediaPadding.left : 0.0);
    final rightInset = 16.0 + mediaPadding.right;

    Widget buildSections(List<_SettingsSectionCard> rawSections) {
      final sections = <Widget>[];
      final titles = <Widget>[];
      final titleKeys = <GlobalKey>[];
      for (final section in rawSections) {
        final index = titles.length;
        final sectionId = '${widget.category.name}_$index';
        final titleKey = _sectionTitleKeys.putIfAbsent(index, GlobalKey.new);
        titleKeys.add(titleKey);
        titles.add(
          _SettingsSectionTitlePill(
            key: ValueKey('settings_section_pill_$sectionId'),
            title: section.title,
          ),
        );
        sections.add(
          SizeChangedLayoutNotifier(
            key: ValueKey('settings_section_slot_$sectionId'),
            child: section.buildCard(titleKey),
          ),
        );
      }
      final titleLayer = Flow(
        key: _sectionTitleLayerKey,
        delegate: _SettingsSectionTitleLayout(
          _sectionTitleLayerKey,
          titleKeys,
          _scrollController,
          _sectionLayoutRevision,
        ),
        children: titles,
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          NotificationListener<SizeChangedLayoutNotification>(
            onNotification: (_) {
              _sectionLayoutRevision.value++;
              _sectionTitleLayerKey.currentContext
                  ?.findRenderObject()
                  ?.markNeedsPaint();
              return false;
            },
            child: ListView(
              controller: _scrollController,
              padding: EdgeInsets.fromLTRB(
                leftInset,
                contentTopInset,
                rightInset,
                bottomInset + 24,
              ),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: widget.maxContentWidth,
                    ),
                    child: SettingsTileTheme(child: Column(children: sections)),
                  ),
                ),
              ],
            ),
          ),
          Positioned(
            top: contentTopInset,
            bottom: 0,
            left: leftInset,
            right: rightInset,
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: widget.maxContentWidth),
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: platform == TargetPlatform.android
                        ? titleLayer
                        : BackdropGroup(
                            backdropKey: _sectionTitleBackdropKey,
                            child: titleLayer,
                          ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    if (widget.category == _SettingsCategory.updatesPermissions) {
      return ValueListenableBuilder<AppUpdateInfo?>(
        valueListenable: widget.updateInfoListenable,
        builder: (context, updateInfo, _) => buildSections(
          _buildSettingsUpdateSection(
            platform: platform,
            i18n: i18n,
            settings: settings,
            cs: cs,
            updateInfo: updateInfo,
            currentVersion: widget.currentVersion!,
            onCheckForUpdates: widget.onCheckForUpdates,
          ),
        ),
      );
    }

    final normalSections = switch (widget.category) {
      _SettingsCategory.common => _buildSettingsGeneralSection(
        context: context,
        i18n: i18n,
        settings: settings,
        cs: cs,
      ),
      _SettingsCategory.appearance => _buildSettingsAppearanceSection(
        context: context,
        ref: ref,
        i18n: i18n,
        settings: settings,
        settingsController: settingsController,
        cs: cs,
        onShowSubtitleWindowSettings: widget.onShowSubtitleWindowSettings,
      ),
      _SettingsCategory.playback => _buildSettingsPlaybackSection(
        platform: platform,
        i18n: i18n,
        settings: settings,
        settingsController: settingsController,
        cs: cs,
      ),
      _SettingsCategory.aiModels => null,
      _SettingsCategory.asmrDownload => _buildSettingsAsmrSection(
        i18n: i18n,
        settings: settings,
        cs: cs,
        onChooseAsmrDownloadDestination: widget.onChooseAsmrDownloadDestination,
      ),
      _SettingsCategory.network => null,
      _SettingsCategory.dataStorage => _buildSettingsDataSection(
        i18n: i18n,
        settingsController: settingsController,
        cs: cs,
        onClearApplicationCache: widget.onClearApplicationCache,
        onRegisterLeaveGuard: widget.onRegisterLeaveGuard,
      ),
      _SettingsCategory.updatesPermissions => null,
      _SettingsCategory.about => const <_SettingsSectionCard>[],
    };

    if (normalSections != null) {
      return buildSections(normalSections);
    }
    return switch (widget.category) {
      _SettingsCategory.network => _NetworkSettingsControls(
        buildSections: buildSections,
        onRegisterLeaveGuard: widget.onRegisterLeaveGuard,
        initialDraft: widget.networkDraft,
        onPreserveDraft: widget.onPreserveNetworkDraft,
      ),
      _SettingsCategory.aiModels => _AiSettingsControls(
        buildSections: buildSections,
        onRegisterLeaveGuard: widget.onRegisterLeaveGuard,
        initialDraft: widget.aiDraft,
        onPreserveDraft: widget.onPreserveAiDraft,
      ),
      _ => const SizedBox.shrink(),
    };
  }
}

class _SettingsSectionTitleLayout extends FlowDelegate {
  _SettingsSectionTitleLayout(
    this.layerKey,
    this.titleKeys,
    this.scroll,
    this.layoutRevision,
  ) : super(repaint: Listenable.merge([scroll, layoutRevision]));

  final GlobalKey layerKey;
  final List<GlobalKey> titleKeys;
  final ScrollController scroll;
  final ValueListenable<int> layoutRevision;

  List<double?>? _cachedScrollContentTops;
  int _cachedRevision = -1;
  Size? _cachedLayerSize;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints(maxWidth: constraints.maxWidth);

  List<double?> _resolveContentTops(RenderBox layer, double scrollOffset) {
    final revision = layoutRevision.value;
    final cached = _cachedScrollContentTops;
    if (cached != null &&
        cached.length == titleKeys.length &&
        _cachedRevision == revision &&
        _cachedLayerSize == layer.size) {
      return cached;
    }
    final next = List<double?>.filled(titleKeys.length, null);
    var allResolved = true;
    for (var i = 0; i < titleKeys.length; i++) {
      final box = titleKeys[i].currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) {
        allResolved = false;
        continue;
      }
      final top = layer.globalToLocal(box.localToGlobal(Offset.zero)).dy;
      next[i] = top + scrollOffset;
    }
    if (allResolved) {
      _cachedScrollContentTops = next;
      _cachedRevision = revision;
      _cachedLayerSize = layer.size;
    }
    return next;
  }

  @override
  void paintChildren(FlowPaintingContext context) {
    final layer = layerKey.currentContext?.findRenderObject();
    if (layer is! RenderBox) return;
    final scrollOffset = scroll.hasClients ? scroll.offset : 0.0;
    final contentTops = _resolveContentTops(layer, scrollOffset);

    // Derive viewport positions from cached content offsets instead of walking
    // globalToLocal/localToGlobal transforms on every scroll frame.
    final positions = <({int index, double top})>[];
    int? pinned;
    for (var i = 0; i < contentTops.length; i++) {
      final contentTop = contentTops[i];
      if (contentTop == null) continue;
      final top = contentTop - scrollOffset;
      if (top <= 0) {
        pinned = i;
      } else if (top < context.size.height) {
        positions.add((index: i, top: top));
      }
    }
    if (pinned != null) {
      final pinnedHeight = context.getChildSize(pinned)?.height ?? 0.0;
      const gap = AppSpacing.xs;
      var pinnedOffsetY = 0.0;
      if (positions.isNotEmpty) {
        final nextTop = positions.first.top;
        if (nextTop < pinnedHeight + gap) {
          pinnedOffsetY = min(0.0, nextTop - pinnedHeight - gap);
        }
      }
      context.paintChild(
        pinned,
        transform: Matrix4.translationValues(0, pinnedOffsetY, 0),
      );
    }
    for (final position in positions) {
      context.paintChild(
        position.index,
        transform: Matrix4.translationValues(0, position.top, 0),
      );
    }
  }

  @override
  bool shouldRepaint(_SettingsSectionTitleLayout oldDelegate) =>
      layerKey != oldDelegate.layerKey ||
      !listEquals(titleKeys, oldDelegate.titleKeys) ||
      layoutRevision.value != oldDelegate.layoutRevision.value;
}
