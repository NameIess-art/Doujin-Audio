import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/logging/app_log_service.dart';
import '../../core/media/music_track.dart';
import '../../core/media/path_matcher.dart';
import '../../core/media/search_query_utils.dart';
import '../../core/media/time_text_formatters.dart';
import '../../core/ui/ui_interaction_coordinator.dart';
import '../../core/ui/undoable_removal_service.dart';
import '../../core/ui/visual_settings_providers.dart';
import '../../core/widgets/app_buttons.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/confirm_action_dialog.dart';
import '../../core/widgets/app_date_picker_dialog.dart';
import '../../core/widgets/operation_feedback.dart' show AppEmptyState;
import '../../core/widgets/shimmer_loading.dart';
import '../../core/widgets/app_entry_ink_well.dart';
import '../../core/widgets/app_feedback.dart';
import '../../core/widgets/app_search_page.dart' show AppSearchCapsule;
import '../../core/widgets/app_search_suggestions.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/async_cover_image.dart';
import '../../core/widgets/file_tree_row.dart';
import '../../core/widgets/library_like_cards.dart';
import '../../core/widgets/mobile_overlay_inset.dart';
import '../../core/widgets/page_header_inset.dart';
import '../../core/widgets/playlist_icon.dart';
import '../../core/widgets/scroll_activity_gate.dart';
import '../../core/widgets/swipe_reveal_card.dart';
import '../../core/widgets/top_page_header.dart';
import '../../core/widgets/unified_popup_menu.dart';
import '../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../core/widgets/work_listen_status_badge.dart';
import '../../features/asmr/application/asmr_request_cancellation.dart';
import '../../features/asmr/domain/asmr_models.dart';
import '../../features/asmr/domain/asmr_tag_interest.dart';
import '../../features/asmr/presentation/asmr_providers.dart';
import '../../features/asmr/presentation/voice_actor_label.dart';
import '../../features/asmr/presentation/asmr_tab.dart'
    show asmrWorkActions, asmrSelectionActions;
import '../../features/library/presentation/audio_detail_sheet.dart';
import '../../features/library/presentation/library_providers.dart';
import '../../features/library/presentation/library_removal_feedback.dart';
import '../../features/library/presentation/library_tab_ui_helpers.dart';
import '../../features/library/presentation/remote_source_sheets.dart'
    show remoteItemActions;
import '../../features/player/application/playback_session_snapshot.dart';
import '../../features/player/presentation/playback_position_ui_gate.dart';
import '../../features/player/presentation/playback_providers.dart';
import '../../features/player/presentation/queue_picker.dart';
import '../../features/settings/application/settings_state.dart';
import '../../features/settings/presentation/settings_providers.dart';
import '../../features/work_collection/application/collection_playback.dart';
import '../../features/work_collection/presentation/collection_actions.dart';
import '../../features/work_collection/presentation/collection_page.dart';
import '../../features/work_collection/presentation/collection_play_actions.dart';
import '../../features/work_collection/presentation/collection_providers.dart';
import '../../features/work_collection/presentation/collection_tile.dart';
import '../application/my_works.dart';
import '../localization/app_language_provider.dart';
import '../state/app_runtime_providers.dart';
import '../state/listening_activity_provider.dart';
import '../../features/player/domain/listening_insights.dart';
import '../theme/app_design_tokens.dart';
import '../theme/app_styles.dart';

import 'app_presentation_providers.dart';
import 'element_action_menu.dart';
import 'item_actions.dart';
import 'listening_time_chart.dart';
import 'main_tab_state_mixin.dart';
import 'my_tag_management_page.dart';
import '../../features/player/presentation/playlist/session_detail_background.dart'
    show SessionDetailBlurredCoverBackground;
import '../../features/player/presentation/playlist/session_detail_theme.dart';

part 'my_history_page.dart';
part 'my_listening_report_page.dart';
part 'my_recommendation.dart';

class _MyWorksSnapshot {
  _MyWorksSnapshot(this.works);

  final List<MyWork> works;

  late final counts = _countStatuses();
  late final records = works.where((entry) => entry.status != null).toList()
    ..sort((a, b) => b.updated.compareTo(a.updated));
  late final _byStatus = _groupRecords();

  List<MyWork> recordsFor(WorkListenStatus? status) =>
      status == null ? records : _byStatus[status] ?? const <MyWork>[];

  Map<WorkListenStatus, List<MyWork>> _groupRecords() {
    final result = <WorkListenStatus, List<MyWork>>{};
    for (final entry in records) {
      (result[entry.status!] ??= <MyWork>[]).add(entry);
    }
    return result;
  }

  Map<WorkListenStatus, int> _countStatuses() {
    final result = <WorkListenStatus, int>{};
    for (final entry in works) {
      final status = entry.status;
      if (status != null) result[status] = (result[status] ?? 0) + 1;
    }
    return result;
  }
}

final _myWorksProvider = Provider.autoDispose<_MyWorksSnapshot>((ref) {
  final library = ref.watch(libraryFacadeProvider);
  ref.watch(preparedLibraryContentRevisionProvider);
  ref.watch(preparedLibraryRevisionProvider);
  ref.watch(
    libraryStateProvider.select(
      (s) => (
        s.value?.structureRevision,
        s.value?.treeSnapshotRevision,
        s.value?.detailRevision,
        s.value?.contentRevision,
        s.value?.categorySnapshotRevision,
      ),
    ),
  );
  final controller = ref.watch(asmrLibraryControllerProvider);
  ref.watch(
    asmrLibraryGlobalStateProvider.select((_) => controller?.reviewedWorks),
  );
  return _MyWorksSnapshot(
    personalWorks(library, controller?.reviewedWorks ?? const []),
  );
});

final _onlinePicks = FutureProvider.autoDispose
    .family<List<AsmrWork>, (String, int)>((ref, request) async {
      final controller = ref.watch(asmrLibraryControllerProvider);
      if (controller == null) return const [];
      final token = AsmrRequestCancellationToken();
      ref.onDispose(token.cancel);
      return controller.personalRecommendations(request.$1, request.$2, token);
    });

final _interestSources = [
  asmrTagInterestsProvider,
  asmrVoiceActorInterestsProvider,
  asmrCircleInterestsProvider,
];

LibraryLikeElementKind _interestElementKind(MyInterestType type) => switch (type) {
  MyInterestType.tags => LibraryLikeElementKind.tag,
  MyInterestType.voiceActors => LibraryLikeElementKind.voiceActor,
  MyInterestType.circles => LibraryLikeElementKind.circle,
};

class MyPage extends ConsumerStatefulWidget {
  const MyPage({
    super.key,
    required this.tabIndex,
    this.activeTabIndexListenable,
  });
  final int tabIndex;
  final ValueListenable<int>? activeTabIndexListenable;

  @override
  ConsumerState<MyPage> createState() => _MyPageState();
}

class _MyPageState extends ConsumerState<MyPage>
    with MainTabStateMixin<MyPage> {
  final _scrolls = List.generate(5, (_) => WindowsSmoothScrollController());
  WindowsSmoothScrollController get _scroll => _scrolls[_page];
  final _category = ValueNotifier(0);
  int get _page => _category.value;
  final _statusNotifier = ValueNotifier<WorkListenStatus?>(null);
  WorkListenStatus? get _status => _statusNotifier.value;
  final _expandedInterests = <MyInterestType>{};
  final _interestRevisionNotifier = ValueNotifier<int>(0);
  final _selected = <MyInterestType, ({String? key, String? label})>{};
  final _selectedWorkIdsNotifier = ValueNotifier<Set<String>>(const {});
  Set<String> get _selectedWorkIds => _selectedWorkIdsNotifier.value;
  late final Listenable _interestSectionListenable = Listenable.merge([
    _interestRevisionNotifier,
    _selectedWorkIdsNotifier,
  ]);
  late final Listenable _worksSectionListenable = Listenable.merge([
    _statusNotifier,
    _selectedWorkIdsNotifier,
  ]);

  void _exitSelection() {
    if (mounted && _selectedWorkIds.isNotEmpty) {
      _selectedWorkIdsNotifier.value = const {};
    }
  }

  void _toggleWork(String id) {
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    final next = {..._selectedWorkIds};
    if (!next.add(id)) next.remove(id);
    _selectedWorkIdsNotifier.value = next;
  }

  bool _handleKey(KeyEvent event) {
    if (_selectedWorkIds.isEmpty ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        !shouldHandleSelectionEscape(context, active: _isTabActive)) {
      return false;
    }
    _exitSelection();
    return true;
  }

  final _recommendationKey = GlobalKey();
  final _chartKey = GlobalKey();
  void _go(
    int index, {
    ({String? key, String? label})? focus,
    WorkListenStatus? status,
    bool scrollToStart = false,
  }) {
    _selectedWorkIdsNotifier.value = const {};
    _category.value = index;
    if (focus != null) {
      _selected[MyInterestType.values[index - 1]] = focus;
      _interestRevisionNotifier.value++;
    }
    if (index == 4 && status != null) _statusNotifier.value = status;
    if (focus != null || status != null || scrollToStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _page != index) return;
        if (_scroll.hasClients) _scroll.jumpTo(0);
      });
    }
  }

  MyInterestType? _typeForPage(int page) =>
      page > 0 && page <= MyInterestType.values.length
      ? MyInterestType.values[page - 1]
      : null;
  bool _isActive = true;

  AsyncValue<ListeningActivityView>? _cachedActivity;
  late final _refreshCommitKey =
      'my_activity_refresh_${identityHashCode(this)}';
  late final _activeCommitKey = 'my_active_state_${identityHashCode(this)}';
  bool get _isTabActive =>
      widget.activeTabIndexListenable == null ||
      widget.activeTabIndexListenable!.value == widget.tabIndex;
  @override
  int get tabIndex => widget.tabIndex;
  @override
  bool get handlesScrollToTop =>
      _isActive && TickerMode.getValuesNotifier(context).value.enabled;
  @override
  ScrollController get mainScrollController => _scroll;

  @override
  void initState() {
    super.initState();
    _isActive = _isTabActive;
    HardwareKeyboard.instance.addHandler(_handleKey);
    widget.activeTabIndexListenable?.addListener(_handleActiveTabChanged);
    final controller = ref.read(mainScreenControllerProvider);
    initTabState(controller.scrollToTopTab, controller.stopScrollTab);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scheduleActivityRefresh();
    });
  }

  @override
  void didUpdateWidget(covariant MyPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeTabIndexListenable != widget.activeTabIndexListenable) {
      oldWidget.activeTabIndexListenable?.removeListener(
        _handleActiveTabChanged,
      );
      widget.activeTabIndexListenable?.addListener(_handleActiveTabChanged);
    }
    if (oldWidget.activeTabIndexListenable != widget.activeTabIndexListenable ||
        oldWidget.tabIndex != widget.tabIndex) {
      _applyActiveState(_isTabActive, deferSelectionClear: true);
    }
  }

  void _scheduleActivityRefresh() {
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _refreshCommitKey,
      canRun: () =>
          mounted &&
          _isActive &&
          TickerMode.getValuesNotifier(context).value.enabled,
      commit: () => unawaited(_refreshActivity(forceReload: false)),
    );
  }

  bool _applyActiveState(bool nextActive, {bool deferSelectionClear = false}) {
    if (nextActive == _isActive) return false;
    if (!nextActive) {
      if (_selectedWorkIdsNotifier.value.isNotEmpty) {
        if (deferSelectionClear) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_isActive) {
              _selectedWorkIdsNotifier.value = const {};
            }
          });
        } else {
          _selectedWorkIdsNotifier.value = const {};
        }
      }
      _cachedActivity = ref.read(listeningActivityProvider);
    }
    _isActive = nextActive;
    if (nextActive) {
      _scheduleActivityRefresh();
    }
    return true;
  }

  void _handleActiveTabChanged() {
    if (!_applyActiveState(_isTabActive)) return;
    final coordinator = UiInteractionCoordinator.instance;
    if (coordinator.isVisualUpdateDeferred) {
      coordinator.scheduleCommit(
        key: _activeCommitKey,
        commit: () {
          if (mounted) setState(() {});
        },
      );
      return;
    }
    coordinator.cancelCommit(_activeCommitKey);
    setState(() {});
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    widget.activeTabIndexListenable?.removeListener(_handleActiveTabChanged);
    disposeTabState();
    _category.dispose();
    _statusNotifier.dispose();
    _interestRevisionNotifier.dispose();
    _selectedWorkIdsNotifier.dispose();
    UiInteractionCoordinator.instance.cancelCommit(_refreshCommitKey);
    UiInteractionCoordinator.instance.cancelCommit(_activeCommitKey);
    for (final sc in _scrolls) {
      sc.dispose();
    }
    super.dispose();
  }

  void _openTags(MyInterestType type, bool excluded) =>
      Navigator.of(context).push<void>(
        buildAppPageRoute<void>(
          context: context,
          child: MyTagManagementPage(excluded: excluded, type: type),
        ),
      );

  Future<void> _setChartStyle(ListeningChartStyle style) async {
    try {
      await ref.read(settingsRepositoryProvider).setListeningChartStyle(style);
    } catch (error, stack) {
      AppLogService.error(
        'my_chart_style_save_failed',
        error: error,
        stackTrace: stack,
      );
      if (mounted) {
        showAppSnackBar(
          context,
          ref
              .read(appLanguageProviderInstanceProvider)
              .tr('operation_failed_retry'),
        );
      }
    }
  }

  Future<void> _refreshActivity({bool forceReload = true}) async {
    try {
      await ref
          .read(listeningActivityServiceProvider)
          ?.refresh(forceReload: forceReload);
    } catch (error, stack) {
      AppLogService.error(
        'my_activity_refresh_failed',
        error: error,
        stackTrace: stack,
      );
      if (mounted) {
        showAppSnackBar(
          context,
          ref
              .read(appLanguageProviderInstanceProvider)
              .tr('operation_failed_retry'),
        );
      }
    }
  }

  Future<void> _showDay(DateTime day) async {
    final activity = ref.read(listeningDashboardServiceProvider);
    if (activity == null) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final origin = readAppRoute(context);
    late final pending = activity.loadWorkDurationsForDate(day);
    final selected = await showAppDialog<ListeningHistoryEntry>(
      context: context,
      builder: (ctx) => AppDialog(
        title: MaterialLocalizations.of(ctx).formatMediumDate(day),
        icon: Icons.headphones_rounded,
        trailing: IconButton(
          style: appCompactIconButtonStyle(
            size: AppControlMetrics.compactIconButtonSize,
            platform: Theme.of(ctx).platform,
          ),
          tooltip: i18n.tr('close'),
          onPressed: () => Navigator.pop(ctx),
          icon: const Icon(Icons.close_rounded),
        ),
        content: FutureBuilder(
          future: pending,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return AppEmptyState(
                icon: Icons.error_outline_rounded,
                title: i18n.tr('my_load_failed'),
              );
            }
            final works = snapshot.data;
            if (works == null) return const ShimmerContainer(height: 48);
            if (works.isEmpty) {
              return AppEmptyState(
                icon: Icons.history_rounded,
                title: i18n.tr('my_no_history'),
              );
            }
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .48,
              ),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: works.length,
                itemBuilder: (context, index) {
                  final (:entry, :duration) = works[index];
                  final track = entry.track;
                  final title = track.groupTitle.trim().isEmpty
                      ? track.displayName
                      : track.groupTitle;
                  return AppEntryInkWell(
                    borderRadius: AppRadius.borderCard,
                    onTap: () => Navigator.pop(ctx, entry),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: AppControlMetrics.modalTileMinHeight(
                          Theme.of(context).platform,
                        ),
                      ),
                      child: Padding(
                        padding: AppControlMetrics.modalTilePadding.copyWith(
                          top: AppControlMetrics.modalTileMinVerticalPadding,
                          bottom: AppControlMetrics.modalTileMinVerticalPadding,
                        ),
                        child: Row(
                          spacing: AppSpacing.sm,
                          children: [
                            Expanded(
                              child: Text(
                                title.isEmpty
                                    ? i18n.tr('my_untitled_work')
                                    : title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Text(
                              compactListeningTime(
                                i18n,
                                duration.inMilliseconds /
                                    Duration.millisecondsPerMinute,
                              ),
                              style: Theme.of(context).textTheme.labelMedium
                                  ?.copyWith(
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
    bool current() =>
        mounted && origin?.isCurrent != false && _isActive && _page == 0;
    if (selected != null && mounted && current()) {
      await _openListeningWork(context, ref, selected, current);
    }
  }

  Future<void> _copyInterest(String name) async {
    await Clipboard.setData(ClipboardData(text: name));
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    if (!mounted) return;
    showAppSnackBar(
      context,
      ref.read(appLanguageProviderInstanceProvider).tr('copied_to_clipboard', {
        'value': name,
      }),
      icon: Icons.content_copy_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final top = AppPageHeaderMetrics.contentTopInset(
      context,
      contentHeight: AppPageHeaderMetrics.expandedContentHeight,
    );
    final sectionStack = Positioned.fill(
      child: buildScrollToTopTransition(
        AppPageContentTransition(
          child: AppFadeThroughIndexedStack.lazy(
            duration: kAppMotionFast,
            indexListenable: _category,
            itemCount: _scrolls.length,
            // Do not include _page or selection/filter revisions here so
            // overview chart and recommendation stay mounted without rebuilding
            // when toggling multi-select or filtering sub-tabs.
            contentRevision: (_isActive, top),
            itemBuilder: (context, index) {
              if (index == 0) {
                return Consumer(
                  builder: (context, ref, _) =>
                      _buildSection(context, ref, index, top),
                );
              }
              return ListenableBuilder(
                listenable: index == 4
                    ? _worksSectionListenable
                    : _interestSectionListenable,
                builder: (context, _) => Consumer(
                  builder: (context, ref, _) =>
                      _buildSection(context, ref, index, top),
                ),
              );
            },
          ),
        ),
      ),
    );
    return ValueListenableBuilder<Set<String>>(
      valueListenable: _selectedWorkIdsNotifier,
      child: sectionStack,
      builder: (context, selectedWorkIds, stackChild) => PopScope(
        canPop: selectedWorkIds.isEmpty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _exitSelection();
        },
        child: SafeArea(
          top: false,
          bottom: false,
          child: ScrollActivityGate(
            deferVisualUpdates: true,
            child: PageHeaderInset(
              topInset: top,
              child: Stack(
                children: [
                  stackChild!,
                  if (selectedWorkIds.isEmpty)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: ValueListenableBuilder<int>(
                        valueListenable: _category,
                        builder: (context, activePage, _) => TopPageHeader(
                          icon: Icons.person_rounded,
                          topCapsuleTitle: i18n.tr('nav_my'),
                          collapseController: _scrolls[activePage],
                          titleWidget: _MyTabs(
                            labels: [
                              for (final key in [
                                'work_status_all',
                                'my_tags',
                                'my_voices',
                                'my_circles',
                                'my_works',
                              ])
                                i18n.tr(key),
                            ],
                            selected: activePage,
                            onSelect: _go,
                          ),
                          trailing: HeaderFloatingButton(
                            child: IconButton(
                              tooltip: i18n.tr('my_history'),
                              icon: const Icon(Icons.history_rounded),
                              onPressed: () => Navigator.of(context).push<void>(
                                buildAppPageRoute<void>(
                                  context: context,
                                  child: const MyHistoryPage(),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSection(
    BuildContext context,
    WidgetRef ref,
    int page,
    double top,
  ) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final theme = Theme.of(context);
    final titleStyle = theme.textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.w600,
    );
    final windows = theme.platform == TargetPlatform.windows;
    final tokens = AppDesignTokens.of(context);
    final colors = theme.colorScheme;
    final radius = BorderRadius.circular(tokens.radiusSmall);
    Widget section(
      String title,
      Widget child, {
      Widget? trailing,
      bool loading = false,
      bool insetList = false,
      double headerGap = AppSpacing.xxs,
    }) {
      const titleInset = AppSpacing.md;
      final side = insetList ? AppSpacing.xs : titleInset;
      final titleLabel = Text(
        title,
        style: titleStyle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
      return Card(
        margin: const EdgeInsets.only(bottom: AppSpacing.md),
        child: Padding(
          padding: EdgeInsets.fromLTRB(side, 0, side, side),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _MyModuleHeader(
                titleTopInset: titleInset,
                titleStartInset: titleInset - side,
                title: AppLoadingTitle(loading: loading, child: titleLabel),
                trailing: trailing,
              ),
              SizedBox(height: headerGap),
              child,
            ],
          ),
        ),
      );
    }

    Widget sectionError({Key? key, required VoidCallback onRetry}) =>
        AppOperationFeedback(
          key: key,
          active: _isActive,
          message: i18n.tr('my_load_failed'),
          actionLabel: i18n.tr('my_retry'),
          onAction: onRetry,
        );

    Widget listeningChart({bool skeleton = false}) => Consumer(
      builder: (context, ref, _) {
        final chartState = skeleton
            ? null
            : (_isActive
                  ? ref.watch(
                      listeningActivityProvider.select(_selectListeningChart),
                    )
                  : _selectListeningChart(
                      _cachedActivity ?? ref.read(listeningActivityProvider),
                    ));
        final style =
            ref.watch(
              settingsStateProvider.select(
                (state) => state.value?.listeningChartStyle,
              ),
            ) ??
            ref
                .read(settingsRepositoryProvider)
                .slice
                .state
                .listeningChartStyle;
        Widget buildSection(Widget styles, Widget chart) => section(
          i18n.tr('my_listening_time'),
          chart,
          headerGap: 0,
          trailing: ConstrainedBox(
            constraints: const BoxConstraints(
              maxHeight: AppControlMetrics.rowIconButtonSize,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!skeleton) ...[
                  IconButton(
                    key: const ValueKey<String>('my_open_listening_report'),
                    style: appCompactIconButtonStyle(
                      size: AppControlMetrics.compactIconButtonSize,
                      platform: Theme.of(context).platform,
                    ),
                    tooltip: i18n.tr('my_report_title'),
                    onPressed: () async {
                      final result = await Navigator.of(context).push(
                        buildAppPageRoute<_ReportInterest>(
                          context: context,
                          child: const MyListeningReportPage(),
                        ),
                      );
                      if (!mounted || result == null) return;
                      _go(
                        result.type.index + 1,
                        focus: (key: null, label: result.label),
                      );
                    },
                    icon: const Icon(Icons.insights_rounded, size: 18),
                  ),
                  const SizedBox(width: AppSpacing.xxs),
                ],
                styles,
              ],
            ),
          ),
          loading: skeleton,
        );
        if (skeleton) {
          return ListeningTimeChart.skeleton(
            i18n: i18n,
            style: style,
            leading: const _ListeningOverview.skeleton(),
            builder: buildSection,
          );
        }
        if (chartState!.hasError) {
          return section(
            i18n.tr('my_listening_time'),
            sectionError(onRetry: _refreshActivity),
          );
        }
        if (!chartState.hasValue) return const SizedBox.shrink();
        return ListeningTimeChart(
          days: chartState.days!,
          i18n: i18n,
          style: style,
          leading: _ListeningOverview(days: chartState.days!),
          onStyleChanged: _setChartStyle,
          onDaySelected: _showDay,
          builder: buildSection,
        );
      },
    );

    final interests = {
      for (final type in MyInterestType.values)
        if (page == 0 || type == _typeForPage(page))
          type: ref.watch(_interestSources[type.index]),
    };
    final snapshot = page == 0 || page == 4
        ? ref.watch(_myWorksProvider)
        : null;
    final folders = page == 0
        ? ref.watch(
            collectionControllerProvider.select((c) => c?.groups.length ?? 0),
          )
        : 0;
    final counts = snapshot?.counts ?? const <WorkListenStatus, int>{};

    IconData statusIcon(WorkListenStatus? status) => switch (status) {
      null => Icons.filter_list_rounded,
      WorkListenStatus.marked => Icons.bookmark_add_rounded,
      WorkListenStatus.listening => Icons.headphones_rounded,
      WorkListenStatus.listened => Icons.check_circle_outline_rounded,
      WorkListenStatus.replay => Icons.replay_rounded,
      WorkListenStatus.postponed => Icons.pause_circle_outline_rounded,
    };

    Widget statusCard() {
      final overview = page == 0;
      final statuses = <WorkListenStatus?>[
        if (!overview) null,
        ...WorkListenStatus.values,
        if (overview) null,
      ];
      Widget cell(WorkListenStatus? status) {
        final collection = overview && status == null;
        final selected = !overview && _status == status;
        final (count, labelKey, key) = switch (status) {
          null when overview => (
            folders,
            'my_folders',
            'my_collections_button',
          ),
          null => (
            snapshot!.records.length,
            'work_status_all',
            'my-filter-all',
          ),
          _ => (
            counts[status] ?? 0,
            workListenStatusTranslationKey(status),
            overview
                ? 'my-shortcut-${status.name}'
                : 'my-filter-${status.name}',
          ),
        };
        final (background, accent) = switch ((collection, selected)) {
          (true, _) => (tokens.warningContainer, tokens.onWarningContainer),
          (_, true) => (colors.primary.withValues(alpha: .16), colors.primary),
          _ => (Colors.transparent, colors.onSurfaceVariant),
        };
        final needsBorder =
            (selected || collection) &&
            (tokens.highContrast || tokens.pureBlack);
        return Semantics(
          selected: overview ? null : selected,
          child: Material(
            color: background,
            shape: RoundedRectangleBorder(
              borderRadius: radius,
              side: needsBorder
                  ? BorderSide(color: appOverlayBorderColor(colors, tokens))
                  : BorderSide.none,
            ),
            child: AppEntryInkWell(
              key: ValueKey(key),
              borderRadius: radius,
              onTap: () {
                if (collection) {
                  openWorkCollections(context);
                } else if (overview) {
                  _go(4, status: status);
                } else {
                  _selectedWorkIdsNotifier.value = const {};
                  _statusNotifier.value = status;
                  if (_scroll.hasClients) _scroll.jumpTo(0);
                }
              },
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.xs),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '$count',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: collection || selected || count == 0
                            ? accent
                            : colors.onSurface,
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          collection
                              ? Icons.folder_special_rounded
                              : statusIcon(status),
                          size: 15,
                          color: collection ? tokens.folderColor : accent,
                        ),
                        const SizedBox(width: AppSpacing.xxs),
                        Flexible(
                          child: Text(
                            i18n.tr(labelKey),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }

      return Card(
        margin: const EdgeInsets.only(bottom: AppSpacing.md),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xxs),
          child: LayoutBuilder(
            builder: (context, box) {
              final minWidth = MediaQuery.textScalerOf(
                context,
              ).scale(84).clamp(84.0, 112.0);
              final columns = box.maxWidth >= minWidth * 6 + 5 * AppSpacing.xxs
                  ? 6
                  : 3;
              return Column(
                spacing: AppSpacing.xxs,
                children: [
                  for (var i = 0; i < statuses.length; i += columns)
                    IntrinsicHeight(
                      child: Row(
                        spacing: AppSpacing.xxs,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final status in statuses.skip(i).take(columns))
                            Expanded(child: cell(status)),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
    }

    AsmrTag? selectedTag(MyInterestType type) {
      final list = interests[type]!.value ?? const <AsmrTagInterest>[];
      final selection = _selected[type];
      if (selection?.label case final label?) {
        final name = normalizeAsmrTag(label);
        for (final entry in list) {
          if (normalizeAsmrTag(entry.tag.name) == name) return entry.tag;
        }
        for (final entry in list) {
          if (entry.tag.aliases.any((alias) => normalizeAsmrTag(alias) == name)) {
            return entry.tag;
          }
        }
        // A report can include names outside the current interest ranking.
        return AsmrTag(key: 'local:$name', name: label);
      }
      return (list.where((e) => e.tag.key == selection?.key).firstOrNull ??
              list.firstOrNull)
          ?.tag;
    }

    Widget interestBox(
      MyInterestType type, {
      required bool overview,
      AsmrTag? active,
      double? cardWidth,
    }) {
      final state = interests[type]!;
      final ranked = state.value ?? const <AsmrTagInterest>[];
      final list = active != null && !ranked.any((e) => e.tag.key == active.key)
          ? [AsmrTagInterest(tag: active, weight: 0), ...ranked]
          : ranked;
      final voices = type == MyInterestType.voiceActors;
      Widget item(int index, AsmrTag tag) {
        final label = Text(
          tag.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        );
        return ElementActionMenu(
          primaryClickable: true,
          value: tag.name,
          kind: _interestElementKind(type),
          onCopy: () => _copyInterest(tag.name),
          child: overview
              ? AppEntryInkWell(
                  borderRadius: radius,
                  onTap: () => _go(
                    type.index + 1,
                    focus: (key: tag.key, label: null),
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: windows ? 38 : 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xs,
                        vertical: AppSpacing.tight,
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 32,
                            child: Text(
                              '${index + 1}'.padLeft(2, '0'),
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: index < 3
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                                fontWeight: index < 3
                                    ? FontWeight.w600
                                    : FontWeight.normal,
                              ),
                            ),
                          ),
                          Expanded(
                            child: voices
                                ? VoiceActorLabel(
                                    name: tag.name,
                                    aliases: tag.aliases,
                                    child: label,
                                  )
                                : label,
                          ),
                          if (list[index].weight > 0)
                            Text(
                              compactListeningTime(i18n, list[index].weight),
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colors.onSurfaceVariant,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                )
              : AppElementChip(
                  key: ValueKey('my-${type.name}-${tag.key}'),
                  label: tag.name,
                  labelBuilder: voices
                      ? (text) => VoiceActorLabel(
                          name: tag.name,
                          aliases: tag.aliases,
                          size: VoiceActorLabel.chipSize,
                          child: text,
                        )
                      : null,
                  maxWidth: double.infinity,
                  accentColor: colors.primary,
                  selected: active?.key == tag.key,
                  onPressed: () {
                    _selectedWorkIdsNotifier.value = const {};
                    if (active?.key == tag.key) return;
                    _selected[type] = (key: tag.key, label: null);
                    _interestRevisionNotifier.value++;
                  },
                ),
        );
      }

      Widget body() {
        if (state.hasError) {
          return sectionError(
            onRetry: () => ref.invalidate(_interestSources[type.index]),
          );
        }
        if (list.isEmpty) {
          if (state.isLoading) return const SizedBox.shrink();
          return _MyEmptyState(
            i18n.tr(type.emptyKey),
            icon: type.icon,
            action: overview
                ? null
                : TextButton.icon(
                    style: appCompactTextButtonStyle(
                      platform: Theme.of(context).platform,
                    ),
                    icon: const Icon(Icons.add_rounded),
                    label: Text(i18n.tr(type.addKey)),
                    onPressed: () => _openTags(type, false),
                  ),
          );
        }
        if (overview) {
          return Column(
            children: [
              for (final (index, e) in list.take(windows ? 5 : 3).indexed)
                item(index, e.tag),
            ],
          );
        }
        return LayoutBuilder(
          builder: (context, box) {
            const gap = AppSpacing.xs;
            int fit(Iterable<AsmrTag> tags) => AppElementChip.visibleCount(
              context,
              tags.map((tag) => tag.name),
              width: box.maxWidth,
              spacing: gap,
              rows: windows ? 2 : 3,
              leadingWidth: voices
                  ? VoiceActorLabel.chipSize + VoiceActorLabel.gap
                  : 0,
            );
            final tags = list.map((e) => e.tag);
            final count = fit(tags);
            final expanded = _expandedInterests.contains(type);
            Iterable<AsmrTag> visible = expanded ? tags : tags.take(count);
            if (!expanded &&
                count < list.length &&
                active != null &&
                !visible.any((tag) => tag.key == active.key)) {
              final pinned = [active, ...visible];
              visible = pinned.take(fit(pinned));
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final (index, tag) in visible.indexed)
                      item(index, tag),
                  ],
                ),
                if (count < list.length) ...[
                  if (windows) const SizedBox(height: AppSpacing.xxs),
                  Center(
                    child: TextButton.icon(
                      style: appCompactTextButtonStyle(
                        platform: Theme.of(context).platform,
                      ),
                      icon: Icon(
                        expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                      ),
                      label: Text(i18n.tr(expanded ? 'collapse' : 'expand')),
                      onPressed: () {
                        if (expanded) {
                          _expandedInterests.remove(type);
                          if (_scroll.hasClients) _scroll.jumpTo(0);
                        } else {
                          _expandedInterests.add(type);
                        }
                        _interestRevisionNotifier.value++;
                      },
                    ),
                  ),
                ],
              ],
            );
          },
        );
      }

      void viewAll() => _go(type.index + 1, scrollToStart: true);
      final viewAllKey = ValueKey('my-all-${type.name}');
      final viewAllLabel = i18n.tr('my_view_all');
      return section(
        i18n.tr(type.titleKey),
        loading: state.isLoading,
        insetList: overview,
        headerGap: overview ? AppSpacing.tight : AppSpacing.xxs,
        trailing: overview
            ? () {
                const chevron = Icon(Icons.chevron_right_rounded, size: 18);
                final compact =
                    cardWidth != null &&
                    (cardWidth - 32) * 0.45 <
                        MediaQuery.textScalerOf(context).scale(104);
                if (compact) {
                  return IconButton(
                    key: viewAllKey,
                    tooltip: viewAllLabel,
                    onPressed: viewAll,
                    icon: chevron,
                    style: appCompactIconButtonStyle(
                      size: AppControlMetrics.compactIconButtonSize,
                    ),
                  );
                }
                return TextButton.icon(
                  key: viewAllKey,
                  style: appCompactTextButtonStyle(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                      vertical: AppSpacing.tight,
                    ),
                  ),
                  iconAlignment: IconAlignment.end,
                  icon: chevron,
                  label: Text(
                    viewAllLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: viewAll,
                );
              }()
            : UnifiedPopupMenuButton<bool>(
                tooltip: i18n.tr('my_manage_interests'),
                triggerBuilder: (context, onPressed) => IconButton(
                  tooltip: i18n.tr('my_manage_interests'),
                  onPressed: onPressed,
                  style: appCompactIconButtonStyle(
                    size: AppControlMetrics.compactIconButtonSize,
                    platform: Theme.of(context).platform,
                  ),
                  icon: const Icon(Icons.tune_rounded),
                ),
                entries: [
                  for (final excluded in [false, true])
                    UnifiedMenuEntry.action(
                      value: excluded,
                      icon: excluded ? Icons.block_rounded : Icons.add_rounded,
                      label: i18n.tr(
                        excluded
                            ? 'my_add_exclusion_action'
                            : 'my_add_interest_action',
                      ),
                    ),
                ],
                onSelected: (excluded) => _openTags(type, excluded),
              ),
        body(),
      );
    }

    final children = <Widget>[];
    var tiles = <MyWork>[];
    var showEmpty = true;
    if (page == 0) {
      final activityReady = _isActive
          ? ref.watch(
              listeningActivityProvider.select(
                (state) => state.hasValue || state.hasError,
              ),
            )
          : (_cachedActivity?.hasValue == true ||
                _cachedActivity?.hasError == true);

      children.addAll([
        LayoutBuilder(
          builder: (context, box) {
            final recommendation = KeyedSubtree(
              key: _recommendationKey,
              child: ValueListenableBuilder<int>(
                valueListenable: _category,
                builder: (_, activePage, _) =>
                    _Recommendation(active: _isActive && page == activePage),
              ),
            );
            final chart = KeyedSubtree(
              key: _chartKey,
              child: listeningChart(skeleton: !activityReady),
            );
            final stats = statusCard();
            if (box.maxWidth < 920) {
              return Column(children: [recommendation, stats, chart]);
            }
            return Column(
              children: [
                Table(
                  defaultVerticalAlignment:
                      TableCellVerticalAlignment.intrinsicHeight,
                  columnWidths: const {
                    0: FlexColumnWidth(52),
                    1: FixedColumnWidth(AppSpacing.md),
                    2: FlexColumnWidth(48),
                  },
                  children: [
                    TableRow(
                      children: [
                        recommendation,
                        const SizedBox.shrink(),
                        chart,
                      ],
                    ),
                  ],
                ),
                stats,
              ],
            );
          },
        ),
        LayoutBuilder(
          builder: (context, box) {
            final isThreeColumn = box.maxWidth >= 720;
            final cardWidth = isThreeColumn
                ? (box.maxWidth - 2 * AppSpacing.md) / 3
                : box.maxWidth;
            final boxes = [
              for (final type in MyInterestType.values)
                interestBox(type, overview: true, cardWidth: cardWidth),
            ];
            return isThreeColumn
                ? IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: AppSpacing.md,
                      children: [for (final box in boxes) Expanded(child: box)],
                    ),
                  )
                : Column(children: boxes);
          },
        ),
      ]);
    } else if (page == 4) {
      children.add(statusCard());
      tiles = snapshot!.recordsFor(_status);
    } else {
      final type = MyInterestType.values[page - 1];
      final tag = selectedTag(type);
      children.add(interestBox(type, overview: false, active: tag));
      showEmpty = false;
      if (tag != null) {
        final controller = ref.watch(asmrLibraryControllerProvider);
        final works = ref.watch(_myWorksProvider).works;
        final source = _onlinePicks((legacySearchElements(tag.name), 0));
        final remote = ref.watch(source);
        final normalizedAliases = {
          for (final alias in tag.aliases) normalizeAsmrTag(alias),
        };
        final matches = <String, MyWork>{};
        void collectMatching(MyWork entry) {
          if (entry.matches(
                type.index,
                tag,
                normalizedAliases: normalizedAliases,
              ) &&
              (controller?.allowsLocalInterests(
                    entry.tags,
                    entry.voices,
                    entry.circle,
                  ) ??
                  true)) {
            matches.putIfAbsent(entry.key, () => entry);
          }
        }

        for (final entry in works) {
          collectMatching(entry);
        }
        for (final online in remote.value ?? const <AsmrWork>[]) {
          collectMatching(
            MyWork(CollectionWork.online(online), review: online),
          );
        }
        tiles = matches.values.toList(growable: false);
        final state = interests[type]!;
        final loading = state.isLoading || remote.isLoading;
        showEmpty = !loading && !state.hasError && !remote.hasError;
        if (remote.hasError) {
          children.add(sectionError(onRetry: () => ref.invalidate(source)));
        }
        children.insert(
          1,
          Align(
            alignment: Alignment.centerLeft,
            child: AppLoadingTitle(
              loading: loading,
              child: type == MyInterestType.voiceActors
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text("${i18n.tr('my_related')} · ", style: titleStyle),
                        Flexible(
                          child: VoiceActorLabel(
                            name: tag.name,
                            aliases: tag.aliases,
                            child: Text(
                              tag.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: titleStyle,
                            ),
                          ),
                        ),
                      ],
                    )
                  : Text(
                      [i18n.tr('my_related'), tag.name].join(' \u00b7 '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: titleStyle,
                    ),
            ),
          ),
        );
      }
    }
    if (page != 0 && tiles.isEmpty && showEmpty) {
      children.add(_MyEmptyState(i18n.tr('my_no_works')));
    }

    final grid =
        tiles.isNotEmpty &&
        ref.watch(workLibraryDisplayModeProvider) ==
            WorkLibraryDisplayMode.grid;
    final bottom =
        math.max(
          MediaQuery.paddingOf(context).bottom,
          MobileOverlayInset.of(context),
        ) +
        AppSpacing.md;
    final selecting = page == _page && _selectedWorkIds.isNotEmpty;
    final content = LayoutBuilder(
      builder: (context, box) {
        const inset = LibraryLikeCardMetrics.listHorizontalPadding;
        final metrics = ResponsiveLibraryCardGridMetrics.resolve(
          box.maxWidth,
          isGridMode: grid,
        );
        Widget tile(int index) {
          final work = tiles[index].work;
          return _PersonalWorkTile(
            key: ValueKey(work.id),
            work: work,
            gridWidth: metrics.gridContentWidth,
            selecting: selecting,
            selected: selecting && _selectedWorkIds.contains(work.id),
            onSelect: () => _toggleWork(work.id),
          );
        }

        return WorkCardThemeScope.provide(
          context,
          listTagLineMaxWidth: metrics.listTagLineMaxWidth,
          child: CustomScrollView(
            key: PageStorageKey('my-section-$page'),
            controller: _scrolls[page],
            primary: false,
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  top,
                  AppSpacing.md,
                  tiles.isEmpty ? bottom : AppSpacing.xs,
                ),
                sliver: SliverList.builder(
                  itemCount: children.length,
                  itemBuilder: (context, index) => Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: (page == 0 || page == 4)
                            ? AppDesignTokens.of(
                                context,
                              ).readableContentMaxWidth
                            : double.infinity,
                      ),
                      child: children[index],
                    ),
                  ),
                ),
              ),
              if (tiles.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(inset, 0, inset, bottom),
                  sliver: buildResponsiveLibraryCardsSliver(
                    isGridMode: grid,
                    metrics: metrics,
                    addAutomaticKeepAlives: true,
                    wrapMultiColumnWithRepaintBoundary: false,
                    layoutKey: (
                      page,
                      _status,
                      _selected[_typeForPage(page)],
                      tiles.length,
                    ),
                    itemCount: tiles.length,
                    itemBuilder: (_, index) => tile(index),
                  ),
                ),
            ],
          ),
        );
      },
    );
    return Stack(
      children: [
        Positioned.fill(child: content),
        if (selecting)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: _selectionHeader(context, ref, tiles),
          ),
      ],
    );
  }

  Widget _selectionHeader(
    BuildContext context,
    WidgetRef ref,
    List<MyWork> tiles,
  ) {
    final ids = _selectedWorkIds;
    final available = tiles
        .map((entry) => entry.work)
        .where((work) => work.available);
    final chosen = available.where((work) => ids.contains(work.id)).toList();
    if (chosen.length != ids.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(ids, _selectedWorkIds)) {
          _selectedWorkIdsNotifier.value = chosen
              .map((work) => work.id)
              .toSet();
        }
      });
    }
    if (chosen.isEmpty) return const SizedBox.shrink();
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    void exit() {
      if (mounted && identical(ids, _selectedWorkIds)) _exitSelection();
    }

    final local = chosen.where((work) => work.isLocal).toList();
    final online = [for (final work in chosen) ?work.online];
    final localActions = _localWorkActions(context, ref, local, exit: exit);
    final onlineActions = online.isEmpty
        ? const <ItemCommand>[]
        : asmrSelectionActions(
            context,
            ref,
            online,
            exit: exit,
            onPlaylistFinished: (failed) {
              if (!mounted || !identical(ids, _selectedWorkIds)) return;
              _selectedWorkIdsNotifier.value = {
                for (final work in chosen)
                  if (failed.contains(work.online?.workKey)) work.id,
              };
            },
          );
    final List<ItemCommand> actions;
    if (online.isEmpty) {
      actions = localActions;
    } else if (local.isEmpty) {
      actions = onlineActions;
    } else {
      Set<ItemAction> supported(List<ItemCommand> commands) => {
        for (final command in commands)
          command.action == ItemAction.collected
              ? ItemAction.collect
              : command.action,
      };
      final common = supported(
        localActions,
      ).intersection(supported(onlineActions));
      final name = i18n.tr('my_works');
      actions = resolveItemActions(
        i18n,
        {
          if (common.contains(ItemAction.play))
            ItemAction.play: () =>
                playCollection(context, ref, chosen, name: name),
          if (common.contains(ItemAction.playlist))
            ItemAction.playlist: () => addCollectionWorksToPlaylist(
              context,
              ref,
              chosen,
              onAdded: exit,
            ),
          if (common.contains(ItemAction.queue))
            ItemAction.queue: () => addWorksToQueue(
              context,
              ref,
              chosen,
              queueName: name,
              onAdded: exit,
            ),
          if (common.contains(ItemAction.collect))
            ItemAction.collect: () async {
              if (await chooseWorkGroups(context, ref, chosen)) exit();
            },
        },
        count: chosen.length,
        selecting: true,
      );
    }
    return LibrarySelectionHeader(
      keyPrefix: 'my',
      icon: Icons.person_rounded,
      i18n: i18n,
      selectedCount: chosen.length,
      allSelected: chosen.length == available.length,
      onSelectAll: () {
        _selectedWorkIdsNotifier.value = available
            .map((work) => work.id)
            .toSet();
      },
      onExit: _exitSelection,
      leading: ItemActionBar(
        prefix: 'my_',
        actions: actions,
        selectedCount: chosen.length,
      ),
    );
  }
}

class _MyEmptyState extends StatelessWidget {
  const _MyEmptyState(
    this.message, {
    this.icon = Icons.headphones_rounded,
    this.action,
  });
  final IconData icon;
  final Widget? action;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    final isWindows = theme.platform == TargetPlatform.windows;
    return Padding(
      // Parent section cards already add 16px bottom padding; avoid stacking a
      // second 16px gap below the action button.
      padding: EdgeInsets.only(
        top: AppSpacing.md,
        bottom: action == null
            ? AppSpacing.md
            : (isWindows ? AppSpacing.xxs : 0),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color),
            const SizedBox(height: AppSpacing.xs),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: color),
            ),
            if (action != null && isWindows)
              const SizedBox(height: AppSpacing.tight),
            ?action,
          ],
        ),
      ),
    );
  }
}

List<ItemCommand> _localWorkActions(
  BuildContext context,
  WidgetRef ref,
  List<CollectionWork> works, {
  VoidCallback? select,
  VoidCallback? exit,
}) {
  if (works.isEmpty) return const [];
  final library = ref.read(libraryFacadeProvider);
  final items = <LibraryBatchSelection>[];
  for (final work in works) {
    final target = work.target!;
    final folder = target.isLibraryRootFolder;
    items.add(
      LibraryBatchSelection(
        path: target.targetPath,
        firstTrack: folder
            ? library.resolvedLibraryFolderTree(target.targetPath)?.firstTrack
            : library.trackByPath(target.targetPath),
        target: target,
        removalTarget: folder
            ? LibraryRemovalTarget.folder
            : LibraryRemovalTarget.track,
      ),
    );
  }
  final pinned = ref.read(settingsRepositoryProvider).pinnedLibraryPaths;
  return libraryItemActions(
    context,
    ref,
    items,
    select: select,
    exit: exit,
    pinned: (item) => pinned.contains(PathMatcher.normalize(item.path)),
  );
}

class _PersonalWorkTile extends ConsumerWidget {
  const _PersonalWorkTile({
    required super.key,
    required this.work,
    required this.gridWidth,
    required this.selecting,
    required this.selected,
    required this.onSelect,
  });
  final bool selecting, selected;
  final VoidCallback onSelect;
  final CollectionWork work;
  final double? gridWidth;

  /// Mirrors the menu of the source library card so My shows the same actions.
  List<ItemCommand> _sourceActions(BuildContext context, WidgetRef ref) {
    if (work.online case final online?) {
      return asmrWorkActions(context, ref, online, select: onSelect);
    }
    if (work.lan case final lan?) {
      return remoteItemActions(context, ref, [lan], select: onSelect);
    }
    return _localWorkActions(context, ref, [work], select: onSelect);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return UnifiedContextMenuRegion(
      shape: LibraryLikeCardMetrics.cardShape,
      enabled: !selecting && work.available,
      buildEntries: () => _sourceActions(context, ref),
      child: CollectionWorkTile(
        work: work,
        showPlaybackActions: true,
        gridWidth: gridWidth,
        selectionMode: selecting,
        selected: selected,
        onLongPress: work.available ? onSelect : null,
        onTap: selecting
            ? (work.available ? onSelect : null)
            : () => openCollectionWork(context, ref, work),
      ),
    );
  }
}

class _MyTabs extends StatefulWidget {
  const _MyTabs({
    required this.labels,
    required this.selected,
    required this.onSelect,
  });
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelect;
  @override
  State<_MyTabs> createState() => _MyTabsState();
}

class _MyTabsState extends State<_MyTabs> {
  late final _keys = List.generate(widget.labels.length, (_) => GlobalKey());
  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(_MyTabs old) {
    super.didUpdateWidget(old);
    if (old.selected != widget.selected ||
        !listEquals(old.labels, widget.labels)) {
      _reveal();
    }
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _keys[widget.selected].currentContext;
      if (target != null) Scrollable.ensureVisible(target, alignment: 0.5);
    });
  }

  @override
  Widget build(BuildContext context) => HeaderSegmentedCategoryBar<int>(
    items: List.generate(widget.labels.length, (i) => i),
    selected: widget.selected,
    onSelected: widget.onSelect,
    labelBuilder: (i) => widget.labels[i],
    itemKeyBuilder: (i) => _keys[i],
  );
}

class _ListeningOverview extends ConsumerWidget {
  const _ListeningOverview({required this.days}) : _skeleton = false;

  const _ListeningOverview.skeleton() : days = const [], _skeleton = true;

  final List<ListeningDay> days;
  final bool _skeleton;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (_skeleton) {
      return const Column(
        key: ValueKey('listening-overview'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: AppSpacing.xs,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: AppSpacing.xxs,
            children: [
              ShimmerContainer(
                width: 48,
                height: 10,
                borderRadius: AppRadius.micro,
              ),
              ShimmerContainer(
                width: 56,
                height: 16,
                borderRadius: AppRadius.micro,
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: AppSpacing.xxs,
            children: [
              ShimmerContainer(
                width: 48,
                height: 10,
                borderRadius: AppRadius.micro,
              ),
              ShimmerContainer(
                width: 52,
                height: 16,
                borderRadius: AppRadius.micro,
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: AppSpacing.xxs,
            children: [
              ShimmerContainer(
                width: 60,
                height: 10,
                borderRadius: AppRadius.micro,
              ),
              ShimmerContainer(
                width: 32,
                height: 16,
                borderRadius: AppRadius.micro,
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: AppSpacing.xxs,
            children: [
              ShimmerContainer(
                width: 60,
                height: 10,
                borderRadius: AppRadius.micro,
              ),
              ShimmerContainer(
                width: 44,
                height: 16,
                borderRadius: AppRadius.micro,
              ),
            ],
          ),
        ],
      );
    }
    final i18n = ref.watch(appLanguageProviderInstanceProvider);
    final theme = Theme.of(context);
    final otherShare = days.isEmpty
        ? null
        : ref.watch(listeningOtherDeviceShareProvider).value;
    final today = DateUtils.dateOnly(DateTime.now());
    var total = 0;
    var month = 0;
    final dates = <DateTime>{};
    for (final day in days) {
      final date = DateUtils.dateOnly(day.date.toLocal());
      if (day.duration <= Duration.zero || date.isAfter(today)) continue;
      dates.add(date);
      total += day.duration.inMilliseconds;
      if (DateUtils.isSameMonth(date, today)) {
        month += day.duration.inMilliseconds;
      }
    }
    var streak = 0;
    var cursor = dates.contains(today)
        ? today
        : DateUtils.addDaysToDate(today, -1);
    while (dates.contains(cursor)) {
      streak++;
      cursor = DateUtils.addDaysToDate(cursor, -1);
    }
    final stats = [
      (
        'my_time_total',
        compactListeningTime(i18n, total / Duration.millisecondsPerMinute),
      ),
      (
        'my_time_month',
        compactListeningTime(i18n, month / Duration.millisecondsPerMinute),
      ),
      ('my_streak_days', '$streak'),
      if (otherShare case final share?)
        ('my_other_devices', '${(share * 100).toStringAsFixed(1)}%'),
    ];
    final labelStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.2,
    );
    final valueStyle = theme.textTheme.titleSmall?.copyWith(
      color: theme.colorScheme.primary,
      fontWeight: FontWeight.w600,
      height: 1.2,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Column(
      key: const ValueKey('listening-overview'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: stats.length == 4 ? AppSpacing.xs : AppSpacing.sm,
      children: [
        for (final (key, value) in stats)
          Column(
            key: ValueKey('listening-overview-$key'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                i18n.tr(key),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: labelStyle,
              ),
              const SizedBox(height: 1),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(value, maxLines: 1, style: valueStyle),
              ),
            ],
          ),
      ],
    );
  }
}

typedef _ListeningChartSlice = ({
  List<ListeningDay>? days,
  bool hasValue,
  bool hasError,
});

_ListeningChartSlice _selectListeningChart(
  AsyncValue<ListeningActivityView> state,
) => (
  days: state.value?.days,
  hasValue: state.hasValue,
  hasError: state.hasError,
);

/// Positions a module card's title at exact [titleTopInset] from the card top
/// so title top/start margins stay equal regardless of trailing button height,
/// while vertically centering [trailing] on the title.
class _MyModuleHeader extends MultiChildRenderObjectWidget {
  _MyModuleHeader({
    required Widget title,
    Widget? besideTitle,
    Widget? trailing,
    required this.titleTopInset,
    this.titleStartInset = 0,
  }) : hasBesideTitle = besideTitle != null,
       hasTrailing = trailing != null,
       super(children: [title, ?besideTitle, ?trailing]);

  final double titleTopInset;
  final double titleStartInset;
  final bool hasBesideTitle;
  final bool hasTrailing;

  @override
  _RenderMyModuleHeader createRenderObject(BuildContext context) =>
      _RenderMyModuleHeader(
        titleTopInset: titleTopInset,
        titleStartInset: titleStartInset,
        hasBesideTitle: hasBesideTitle,
        hasTrailing: hasTrailing,
        textDirection: Directionality.of(context),
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMyModuleHeader renderObject,
  ) => renderObject.update(
    titleTopInset: titleTopInset,
    titleStartInset: titleStartInset,
    hasBesideTitle: hasBesideTitle,
    hasTrailing: hasTrailing,
    textDirection: Directionality.of(context),
  );
}

class _MyModuleHeaderParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderMyModuleHeader extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _MyModuleHeaderParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _MyModuleHeaderParentData> {
  static const double _spacing = AppSpacing.xs;
  static const double _besideSpacing = AppSpacing.sm;
  static const double _minBesideWidth = 84.0;

  _RenderMyModuleHeader({
    required double titleTopInset,
    required double titleStartInset,
    required bool hasBesideTitle,
    required bool hasTrailing,
    required TextDirection textDirection,
  }) : _titleTopInset = titleTopInset,
       _titleStartInset = titleStartInset,
       _hasBesideTitle = hasBesideTitle,
       _hasTrailing = hasTrailing,
       _textDirection = textDirection;

  double _titleTopInset;
  double _titleStartInset;
  bool _hasBesideTitle;
  bool _hasTrailing;
  TextDirection _textDirection;

  void update({
    required double titleTopInset,
    required double titleStartInset,
    required bool hasBesideTitle,
    required bool hasTrailing,
    required TextDirection textDirection,
  }) {
    if (_titleTopInset == titleTopInset &&
        _titleStartInset == titleStartInset &&
        _hasBesideTitle == hasBesideTitle &&
        _hasTrailing == hasTrailing &&
        _textDirection == textDirection) {
      return;
    }
    _titleTopInset = titleTopInset;
    _titleStartInset = titleStartInset;
    _hasBesideTitle = hasBesideTitle;
    _hasTrailing = hasTrailing;
    _textDirection = textDirection;
    markNeedsLayout();
  }

  (RenderBox?, RenderBox?) _extraChildren(RenderBox title) {
    final second = childAfter(title);
    if (_hasBesideTitle && _hasTrailing) {
      return (second, second == null ? null : childAfter(second));
    }
    if (_hasBesideTitle) return (second, null);
    return (null, second);
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _MyModuleHeaderParentData) {
      child.parentData = _MyModuleHeaderParentData();
    }
  }

  double _trailingTop(double titleHeight, double trailingHeight) =>
      math.max(0.0, _titleTopInset + (titleHeight - trailingHeight) / 2);

  ({
    Size size,
    Size title,
    Size beside,
    double besideTop,
    Size trailing,
    double trailingTop,
  })
  _measure(
    BoxConstraints constraints,
    Size Function(RenderBox child, BoxConstraints childConstraints)
    measureChild,
  ) {
    final title = firstChild!;
    final (beside, trailing) = _extraChildren(title);
    final bounded = constraints.hasBoundedWidth;
    final maxWidth = bounded ? constraints.maxWidth : double.infinity;
    final trailingSize = trailing == null
        ? Size.zero
        : measureChild(
            trailing,
            BoxConstraints(
              maxWidth: bounded
                  ? math.max(0.0, maxWidth - _titleStartInset)
                  : double.infinity,
              maxHeight: constraints.maxHeight,
            ),
          );
    final leftAvail = bounded
        ? math.max(
            0.0,
            maxWidth -
                _titleStartInset -
                (trailing != null ? trailingSize.width + _spacing : 0.0),
          )
        : double.infinity;
    var titleSize = measureChild(
      title,
      BoxConstraints(maxWidth: leftAvail, maxHeight: constraints.maxHeight),
    );
    var besideSize = Size.zero;
    if (beside != null) {
      if (bounded) {
        final reserve = math.min(_minBesideWidth, leftAvail * 0.5);
        final remaining = leftAvail - titleSize.width - _besideSpacing;
        if (remaining < reserve && leftAvail > reserve + _besideSpacing) {
          titleSize = measureChild(
            title,
            BoxConstraints(
              maxWidth: math.max(0.0, leftAvail - reserve - _besideSpacing),
              maxHeight: constraints.maxHeight,
            ),
          );
        }
      }
      final besideMaxWidth = bounded
          ? math.max(0.0, leftAvail - titleSize.width - _besideSpacing)
          : double.infinity;
      besideSize = measureChild(
        beside,
        BoxConstraints(
          maxWidth: besideMaxWidth,
          maxHeight: constraints.maxHeight,
        ),
      );
    }
    final width = bounded
        ? maxWidth
        : _titleStartInset +
              titleSize.width +
              (beside != null ? _besideSpacing + besideSize.width : 0.0) +
              (trailing != null ? _spacing + trailingSize.width : 0.0);
    final trailingTop = trailing == null
        ? 0.0
        : _trailingTop(titleSize.height, trailingSize.height);
    final besideTop = beside == null
        ? 0.0
        : _trailingTop(titleSize.height, besideSize.height);
    final height = math
        .max(
          math.max(
            _titleTopInset + titleSize.height,
            trailing == null ? 0.0 : trailingTop + trailingSize.height,
          ),
          beside == null ? 0.0 : besideTop + besideSize.height,
        )
        .ceilToDouble();
    return (
      size: constraints.constrain(Size(width, height)),
      title: titleSize,
      beside: besideSize,
      besideTop: besideTop,
      trailing: trailingSize,
      trailingTop: trailingTop,
    );
  }

  double _intrinsicWidth(double height, {required bool max}) {
    final title = firstChild;
    if (title == null) return 0;
    final (beside, trailing) = _extraChildren(title);
    double measure(RenderBox box) => max
        ? box.getMaxIntrinsicWidth(height)
        : box.getMinIntrinsicWidth(height);
    return _titleStartInset +
        measure(title) +
        (beside != null ? _besideSpacing + measure(beside) : 0.0) +
        (trailing != null ? _spacing + measure(trailing) : 0.0);
  }

  double _intrinsicHeight(double width, {required bool max}) {
    final title = firstChild;
    if (title == null) return 0;
    final (beside, trailing) = _extraChildren(title);
    var trailingWidth = 0.0;
    var trailingHeight = 0.0;
    if (trailing != null) {
      trailingWidth = max
          ? trailing.getMaxIntrinsicWidth(double.infinity)
          : trailing.getMinIntrinsicWidth(double.infinity);
      trailingHeight = max
          ? trailing.getMaxIntrinsicHeight(trailingWidth)
          : trailing.getMinIntrinsicHeight(trailingWidth);
    }
    final leftAvail = width.isFinite
        ? math.max(
            0.0,
            width -
                _titleStartInset -
                (trailing != null ? trailingWidth + _spacing : 0.0),
          )
        : double.infinity;
    final titleHeight = max
        ? title.getMaxIntrinsicHeight(leftAvail)
        : title.getMinIntrinsicHeight(leftAvail);
    var besideHeight = 0.0;
    if (beside != null) {
      final besideWidth = max
          ? beside.getMaxIntrinsicWidth(double.infinity)
          : beside.getMinIntrinsicWidth(double.infinity);
      besideHeight = max
          ? beside.getMaxIntrinsicHeight(besideWidth)
          : beside.getMinIntrinsicHeight(besideWidth);
    }
    final trailingTop = trailing == null
        ? 0.0
        : _trailingTop(titleHeight, trailingHeight);
    final besideTop = beside == null
        ? 0.0
        : _trailingTop(titleHeight, besideHeight);
    return math
        .max(
          math.max(
            _titleTopInset + titleHeight,
            trailing == null ? 0.0 : trailingTop + trailingHeight,
          ),
          beside == null ? 0.0 : besideTop + besideHeight,
        )
        .ceilToDouble();
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _intrinsicWidth(height, max: false);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _intrinsicWidth(height, max: true);

  @override
  double computeMinIntrinsicHeight(double width) =>
      _intrinsicHeight(width, max: false);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _intrinsicHeight(width, max: true);

  @override
  Size computeDryLayout(BoxConstraints constraints) => firstChild == null
      ? constraints.smallest
      : _measure(constraints, (child, c) => child.getDryLayout(c)).size;

  @override
  void performLayout() {
    final title = firstChild;
    if (title == null) {
      size = constraints.smallest;
      return;
    }
    final result = _measure(constraints, (child, c) {
      child.layout(c, parentUsesSize: true);
      return child.size;
    });
    final (beside, trailing) = _extraChildren(title);
    final isRtl = _textDirection == TextDirection.rtl;
    (title.parentData! as _MyModuleHeaderParentData).offset = Offset(
      isRtl
          ? result.size.width - _titleStartInset - result.title.width
          : _titleStartInset,
      _titleTopInset,
    );
    if (beside != null) {
      (beside.parentData! as _MyModuleHeaderParentData).offset = Offset(
        isRtl
            ? result.size.width -
                  _titleStartInset -
                  result.title.width -
                  _besideSpacing -
                  result.beside.width
            : _titleStartInset + result.title.width + _besideSpacing,
        result.besideTop,
      );
    }
    if (trailing != null) {
      (trailing.parentData! as _MyModuleHeaderParentData).offset = Offset(
        isRtl ? 0.0 : result.size.width - result.trailing.width,
        result.trailingTop,
      );
    }
    size = result.size;
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}
