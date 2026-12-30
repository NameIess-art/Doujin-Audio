import 'collection_picker.dart';
import '../../../app/presentation/item_actions.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/presentation/work_page_translation_host.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/search_query_utils.dart';
import '../../../core/ui/undoable_removal_service.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../../core/widgets/animated_reorder.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_edit_panel.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_search_page.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/interaction_effects.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/page_translation_scope.dart';
import '../../../core/widgets/scroll_activity_gate.dart';
import '../../../core/widgets/search_highlight.dart';
import '../../../core/widgets/sort_options_bottom_sheet.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../library/application/library_facade.dart';
import '../../library/application/remote_library_controller.dart';
import '../../library/presentation/library_card_artwork.dart'
    show LibraryCardRenderScope;
import '../../library/presentation/library_providers.dart';
import '../../library/presentation/library_tab_ui_helpers.dart';
import '../../player/application/playback_subtitle_service.dart';
import '../../player/presentation/playback_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import '../application/collection_controller.dart';
import '../application/collection_search_index.dart';
import 'collection_actions.dart';
import 'collection_play_actions.dart';
import 'collection_providers.dart';
import 'collection_tile.dart';

part 'collection_members.dart';
part 'collection_search_page.dart';

typedef _Action = UnifiedMenuEntry<VoidCallback>;

typedef _MemberHeaderInfo = ({
  Widget header,
  Widget? selectionHeader,
  VoidCallback? exitOverlay,
});

typedef _CollectionLayout =
    Widget Function(Widget body, _MemberHeaderInfo header);

_Action _action(
  IconData icon,
  String label,
  VoidCallback? action, {
  bool destructive = false,
}) => UnifiedMenuEntry.action(
  icon: icon,
  label: label,
  value: action,
  enabled: action != null,
  destructive: destructive,
);

Widget _menu(
  String label,
  List<_Action> actions, {
  Key? key,
  IconData icon = Icons.more_vert_rounded,
}) => UnifiedPopupMenuButton<VoidCallback>(
  key: key,
  tooltip: label,
  entries: actions,
  icon: icon,
  iconSize: 20,
  padding: EdgeInsets.zero,
  constraints: const BoxConstraints.tightFor(
    width: AppPageHeaderMetrics.buttonSize,
    height: AppPageHeaderMetrics.buttonSize,
  ),
  onSelected: (action) => action(),
);

const _collectionGroupRemovalNamespace = 'collection_group';
const _collectionMemberRemovalNamespace = 'collection_member';

UndoableRemovalKey _groupRemovalKey(String groupId) =>
    UndoableRemovalKey(_collectionGroupRemovalNamespace, groupId);

UndoableRemovalKey _memberRemovalKey(String groupId, String workId) =>
    UndoableRemovalKey(_collectionMemberRemovalNamespace, '$groupId:$workId');

String? _memberWorkIdFromKey(UndoableRemovalKey key, String groupId) {
  if (key.namespace != _collectionMemberRemovalNamespace) return null;
  final prefix = '$groupId:';
  return key.id.startsWith(prefix) ? key.id.substring(prefix.length) : null;
}

List<T> _stageCollectionRemoval<T>(
  BuildContext context,
  WidgetRef ref,
  Iterable<T> items, {
  required UndoableRemovalKey Function(T) keyOf,
  required Future<void> Function(List<T>) commit,
  required String messageKey,
}) {
  final service = ref.read(undoableRemovalServiceProvider);
  final lang = ref.read(appLanguageProviderInstanceProvider);
  final staged = service.stageTransaction(items, keyOf: keyOf, commit: commit);
  if (staged.isEmpty) {
    showAppSnackBar(
      context,
      lang.tr('removal_failed'),
      tone: AppFeedbackTone.destructive,
      icon: Icons.error_outline_rounded,
    );
  } else {
    showPendingUndoableRemovalFeedback(
      context,
      service: service,
      message: lang.tr(messageKey),
      batchMessage: (count) => lang.tr('items_removed_count', {'count': count}),
      undoLabel: lang.tr('undo'),
      failureMessage: lang.tr('removal_failed'),
    );
  }
  return staged;
}

Iterable<String> _removeMembers(
  BuildContext context,
  WidgetRef ref,
  String groupId,
  List<CollectionWork> works,
) {
  final controller = ref.read(collectionControllerProvider);
  if (controller == null || works.isEmpty) return const [];
  return _stageCollectionRemoval(
    context,
    ref,
    works,
    keyOf: (work) => _memberRemovalKey(groupId, work.id),
    commit: (batch) => controller.setMembership(batch, {groupId: false}),
    messageKey: 'collection_removed',
  ).map((work) => work.id);
}

class _CollectionEntryMotion extends StatefulWidget {
  const _CollectionEntryMotion({
    required this.animate,
    required this.animateSize,
    required this.child,
    this.onComplete,
  });

  final bool animate;
  final bool animateSize;
  final Widget child;
  final VoidCallback? onComplete;

  @override
  State<_CollectionEntryMotion> createState() => _CollectionEntryMotionState();
}

class _CollectionEntryMotionState extends State<_CollectionEntryMotion>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _animation;
  Animation<double>? _scale;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) {
      if (_controller != null &&
          (MediaQuery.disableAnimationsOf(context) ||
              !TickerMode.valuesOf(context).enabled)) {
        _finishImmediately();
      }
      return;
    }
    _initialized = true;
    if (!widget.animate) return;
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onComplete?.call();
      });
      return;
    }
    final effects = AppInteractionEffects.of(context);
    final controller = AnimationController(
      vsync: this,
      duration: effects.overlayEnterDuration,
    );
    final animation = CurvedAnimation(
      parent: controller,
      curve: effects.overlayCurve,
    );
    controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        setState(() {});
        widget.onComplete?.call();
      }
    });
    _controller = controller;
    _animation = animation;
    _scale = Tween<double>(begin: 0.96, end: 1.0).animate(animation);
    controller.forward();
  }

  void _finishImmediately() {
    final controller = _controller;
    if (controller == null || controller.value == 1.0) return;
    controller.value = 1.0;
  }

  @override
  void dispose() {
    _animation?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final animation = _animation;
    if (controller == null || animation == null || controller.isCompleted) {
      return widget.child;
    }
    if (widget.animateSize) {
      return SizeTransition(
        sizeFactor: animation,
        axisAlignment: -1.0,
        child: AppFadeTransition(opacity: animation, child: widget.child),
      );
    }
    return AppFadeTransition(
      opacity: animation,
      child: AppInteractionEffects.of(context).buildScaleTransition(
        scale: _scale!,
        child: widget.child,
      ),
    );
  }
}

Future<void> openWorkCollections(BuildContext context) =>
    Navigator.of(context).push(
      buildAppPageRoute<void>(
        context: context,
        settings: const RouteSettings(name: workCollectionRouteName),
        child: const CollectionPage(),
      ),
    );

class CollectionPage extends ConsumerStatefulWidget {
  const CollectionPage({super.key, this.groupId});
  final String? groupId;
  @override
  ConsumerState<CollectionPage> createState() => _CollectionPageState();
}

class _CollectionPageState extends ConsumerState<CollectionPage> {
  RemoteLibraryController? _remoteController;
  Timer? _lanProbe;
  Timer? _queryDebounce;
  final _selectedGroups = <String>{};
  final _appearingGroupIds = <String>{};
  final _removingGroupIds = <String>{};
  Set<String>? _knownGroupIds;
  List<WorkGroup>? _knownGroups;
  VoidCallback? _activeExitOverlay;

  final _groupsScroll = WindowsSmoothScrollController();
  final _search = TextEditingController();
  final _focus = FocusNode();
  String _query = '';
  var _sort = _defaultGroupSort;
  List<WorkGroup>? _sortedSourceGroups;
  String? _sortedQuery;
  SortSelection<String>? _sortedGroupSort;
  List<WorkGroup> _cachedGroups = const <WorkGroup>[];

  CollectionController get controller =>
      ref.read(collectionControllerProvider)!;
  AppLanguageProvider get lang => ref.read(appLanguageProviderInstanceProvider);

  void _syncLanProbe() {
    final remote = _remoteController;
    if (!mounted || remote == null) return;
    final hasLan = remote.sources.any((s) => s.isLan);
    if (!hasLan) {
      _lanProbe?.cancel();
      _lanProbe = null;
      return;
    }
    if (_lanProbe != null) return;
    unawaited(remote.checkLanCatalogs(refresh: true));
    _lanProbe = Timer.periodic(const Duration(seconds: 8), (_) {
      if (!mounted) return;
      if (!remote.sources.any((s) => s.isLan)) {
        _lanProbe?.cancel();
        _lanProbe = null;
        return;
      }
      if (ModalRoute.of(context)?.isCurrent == true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(remote.checkLanCatalogs());
      }
    });
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final remote = ref.read(remoteLibraryControllerProvider);
      _remoteController = remote;
      remote.addListener(_syncLanProbe);
      if (widget.groupId == null &&
          (remote.sources.isNotEmpty || remote.webDavSyncEnabled)) {
        unawaited(remote.syncAllConfiguredInBackground());
      }
      _syncLanProbe();
    });
  }

  @override
  void dispose() {
    _remoteController?.removeListener(_syncLanProbe);
    _remoteController = null;
    _lanProbe?.cancel();
    _lanProbe = null;
    _queryDebounce?.cancel();
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    _groupsScroll.dispose();
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool _handleHardwareKey(KeyEvent event) {
    if (!mounted ||
        _activeExitOverlay == null ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        !shouldHandleSelectionEscape(context)) {
      return false;
    }
    _activeExitOverlay?.call();
    return true;
  }

  void _toggleGroup(String id) {
    _focus.unfocus();
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    setState(() {
      if (!_selectedGroups.add(id)) _selectedGroups.remove(id);
    });
  }

  Future<void> _pickGroupSort() async {
    final result = await _selectSort(context, lang, _sort, true);
    if (result != null && mounted) setState(() => _sort = result);
  }

  void _handleGroupRemovalChanged(
    UndoableRemovalState? previous,
    UndoableRemovalState next,
  ) {
    var changed = false;
    for (final key in next.hiddenKeys) {
      if (key.namespace == _collectionGroupRemovalNamespace) {
        changed = _removingGroupIds.add(key.id) || changed;
      }
    }
    for (final key in next.restoredKeys) {
      if (key.namespace == _collectionGroupRemovalNamespace) {
        changed = _removingGroupIds.remove(key.id) || changed;
      }
    }
    if (changed && mounted) setState(() {});
  }

  void _delete(List<WorkGroup> groups) {
    if (groups.isEmpty) return;
    final staged = _stageCollectionRemoval(
      context,
      ref,
      groups.map((group) => group.id),
      keyOf: _groupRemovalKey,
      commit: controller.deleteGroups,
      messageKey: 'collection_deleted',
    );
    if (staged.isNotEmpty) setState(() => _selectedGroups.removeAll(staged));
  }

  List<ItemCommand> _groupActions(
    List<WorkGroup> groups, {
    bool selecting = false,
  }) {
    if (groups.isEmpty) return const [];
    final first = groups.first;
    late final works = [
      for (final group in groups)
        for (final item in group.items) item.work,
    ];
    final playable = groups.any(
      (group) => group.items.any((item) => item.work.available),
    );
    return resolveItemActions(
      lang,
      {
        if (playable) ...{
          ItemAction.play: () =>
              playCollection(context, ref, works, name: first.name),
          ItemAction.playlist: () => addCollectionWorksToPlaylist(
            context,
            ref,
            {for (final work in works) work.id: work}.values.toList(),
            onAdded: selecting ? () => setState(_selectedGroups.clear) : null,
          ),
          ItemAction.queue: () => addWorksToQueue(
            context,
            ref,
            works,
            queueName: first.name,
            onAdded: selecting ? () => setState(_selectedGroups.clear) : null,
          ),
        },
        ItemAction.rename: () => editGroupName(context, ref, group: first),
        ItemAction.select: () => _toggleGroup(first.id),
        ItemAction.deleteGroup: () => _delete(groups),
      },
      count: groups.length,
      selecting: selecting,
    );
  }

  Widget _groupCard(WorkGroup g, {required bool animateSize}) {
    final covers = g.items
        .map((m) => m.work)
        .where((w) => w.cover?.isNotEmpty == true)
        .take(4)
        .toList();
    final count = lang.tr('collection_count', {'count': g.items.length});
    final summary = [
      '${lang.tr('collection_local')} ${g.localCount}',
      if (g.remoteCount > 0) '${lang.tr('collection_remote')} ${g.remoteCount}',
      '${lang.tr('collection_online')} ${g.items.length - g.localCount - g.remoteCount}',
    ].join(' · ');
    void open() {
      if (_selectedGroups.isNotEmpty) {
        _toggleGroup(g.id);
        return;
      }
      Navigator.of(context).push(
        buildAppPageRoute<void>(
          context: context,
          settings: const RouteSettings(name: workCollectionRouteName),
          child: CollectionPage(groupId: g.id),
        ),
      );
    }

    final isSelectionSelected = _selectedGroups.contains(g.id);
    final card = UnifiedContextMenuRegion(
      shape: LibraryLikeCardMetrics.cardShapeOf(context),
      buildEntries: () => _groupActions([g]),
      enabled: _selectedGroups.isEmpty,
      skipTraversal: true,
      child: CollectionCardSurface(
        onTap: open,
        onLongPress: () => _toggleGroup(g.id),
        selectionMode: _selectedGroups.isNotEmpty,
        child: LibraryLikeWorkCardContent(
          title: g.name,
          lines: [
            LibraryLikeInfoLineData(
              '',
              count,
              icon: Icons.library_music_rounded,
            ),
            LibraryLikeInfoLineData('', summary, icon: Icons.folder_rounded),
          ],
          coverBuilder: (width) => SelectableCollectionCover(
            id: g.id,
            selected: isSelectionSelected,
            child: _GroupArt(covers, width),
          ),
        ),
      ),
    );
    return AnimatedReorderItem(
      key: ValueKey<String>('collection_group:${g.id}'),
      id: g.id,
      child: UndoableRemovalTransition(
        hidden: _removingGroupIds.contains(g.id),
        child: _CollectionEntryMotion(
          animate: _appearingGroupIds.contains(g.id),
          animateSize: animateSize,
          onComplete: () => _appearingGroupIds.remove(g.id),
          child: card,
        ),
      ),
    );
  }

  Widget _groupSelection(List<WorkGroup> groups) {
    final chosen = groups.where((g) => _selectedGroups.contains(g.id)).toList();
    final actions = _groupActions(chosen, selecting: true);
    return _selectionHeader(
      context,
      lang,
      'collection_groups',
      chosen.length,
      groups.length,
      () => setState(_selectedGroups.clear),
      () => setState(() => _selectedGroups.addAll(groups.map((g) => g.id))),
      actions,
    );
  }

  Widget _groups(List<WorkGroup> groups, double topInset, double bottomInset) {
    final empty = controller.groups.isEmpty;
    final emptyPlaceholder = Padding(
      key: ValueKey(
        empty ? 'collection_groups_empty' : 'collection_groups_no_results',
      ),
      padding: EdgeInsets.only(top: topInset, bottom: bottomInset),
      child: AppEmptyState(
        icon: empty ? Icons.folder_special_rounded : Icons.search_off_rounded,
        title: lang.tr(empty ? 'collection_empty' : 'collection_no_results'),
        actionLabel: empty ? lang.tr('collection_new') : null,
        onAction: empty ? () => editGroupName(context, ref) : null,
      ),
    );
    final groupOrder = [for (final g in groups) g.id];
    final groupIndices = {
      for (var i = 0; i < groups.length; i++)
        'collection_group:${groups[i].id}': i,
    };
    return PlaceholderContentTransition(
      showPlaceholder: groups.isEmpty,
      placeholder: emptyPlaceholder,
      content: LayoutBuilder(
        builder: (context, constraints) {
          final innerWidth = math.max(
            0.0,
            constraints.maxWidth -
                LibraryLikeCardMetrics.listHorizontalPadding * 2,
          );
          final columnCount = responsiveLibraryCardColumnCount(innerWidth);
          final rowCount = (groups.length / columnCount).ceil();
          final renderScope = LibraryCardRenderScope(
            i18n: lang,
            language: lang.language,
            workNameDisplay: ref.watch(workNameDisplayProvider),
            coverResolution: ref.watch(coverImageResolutionProvider),
            devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
            child: WorkCardThemeScope.provide(
              context,
              listTagLineMaxWidth: LibraryLikeCardMetrics.listTagLineMaxWidth(
                constraints.maxWidth,
                columnCount: columnCount,
              ),
              child: AnimatedReorder(
                order: groupOrder,
                child: CustomScrollView(
                  controller: _groupsScroll,
                  primary: false,
                  cacheExtent: 480,
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        LibraryLikeCardMetrics.listHorizontalPadding,
                        topInset,
                        LibraryLikeCardMetrics.listHorizontalPadding,
                        bottomInset,
                      ),
                      sliver: SliverList.builder(
                        addAutomaticKeepAlives: false,
                        itemCount: rowCount,
                        findChildIndexCallback: columnCount == 1
                            ? (key) => key is ValueKey<String>
                                  ? groupIndices[key.value]
                                  : null
                            : null,
                        itemBuilder: (_, rowIndex) {
                          if (columnCount == 1) {
                            return _groupCard(
                              groups[rowIndex],
                              animateSize: true,
                            );
                          }
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (var col = 0; col < columnCount; col++) ...[
                                if (col > 0)
                                  const SizedBox(
                                    width: kResponsiveLibraryCardSpacing,
                                  ),
                                Expanded(
                                  child:
                                      rowIndex * columnCount + col <
                                          groups.length
                                      ? RepaintBoundary(
                                          child: _groupCard(
                                            groups[rowIndex * columnCount +
                                                col],
                                            animateSize: false,
                                          ),
                                        )
                                      : const SizedBox.shrink(),
                                ),
                              ],
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
          return SearchHighlightScope(query: _query, child: renderScope);
        },
      ),
    );
  }

  Widget _buildSearchCapsule() => AppSearchCapsule(
    controller: _search,
    focusNode: _focus,
    hintText: lang.tr('search'),
    onChanged: (value) {
      final normalized = value.trim().toLowerCase();
      _queryDebounce?.cancel();
      if (normalized.isEmpty) {
        if (_query.isNotEmpty) setState(() => _query = '');
        return;
      }
      _queryDebounce = Timer(const Duration(milliseconds: 120), () {
        if (mounted && _query != normalized) {
          setState(() => _query = normalized);
        }
      });
    },
    onSubmitted: (value) {
      _queryDebounce?.cancel();
      final normalized = value.trim().toLowerCase();
      if (_query != normalized) setState(() => _query = normalized);
      _focus.unfocus();
    },
    suffixIcon: ValueListenableBuilder<TextEditingValue>(
      valueListenable: _search,
      builder: (_, value, _) => value.text.isEmpty
          ? const SizedBox.shrink()
          : IconButton(
              style: AppSearchCapsule.clearButtonStyle(context),
              tooltip: lang.tr('clear'),
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: () {
                _queryDebounce?.cancel();
                _search.clear();
                if (_query.isNotEmpty) setState(() => _query = '');
              },
            ),
    ),
  );

  Widget _buildGroupsHeader(
    BuildContext context,
    bool isReady,
    List<WorkGroup> groups,
  ) {
    final cs = Theme.of(context).colorScheme;
    final addGroupButton = HeaderFloatingButton(
      child: IconButton(
        key: const ValueKey('collection_add_group_button'),
        tooltip: lang.tr('collection_new'),
        icon: const Icon(Icons.add_rounded),
        onPressed: isReady
            ? () => unawaited(editGroupName(context, ref))
            : null,
      ),
    );
    final groupSortButton = HeaderFloatingButton(
      child: IconButton(
        key: const ValueKey('collection_group_sort_button'),
        tooltip: lang.tr('sort_by'),
        icon: const Icon(Icons.sort_rounded),
        onPressed: isReady ? _pickGroupSort : null,
      ),
    );
    final topRow = Row(
      children: [
        const HeaderFloatingButton(child: AppHeaderBackButton()),
        TopPageHeader.buttonGap,
        Expanded(
          child: HeaderTopCapsule(
            title: lang.tr('collection_title'),
            leading: Icon(
              Icons.folder_special_rounded,
              color: cs.primary,
              size: AppPageHeaderMetrics.titleIconSize,
            ),
            data: lang.tr('collection_groups'),
            dataCount: groups.length,
            compactData: '${groups.length}',
          ),
        ),
        TopPageHeader.buttonGap,
        addGroupButton,
      ],
    );
    return TopPageHeader(
      topCapsuleChild: topRow,
      titleWidget: _buildSearchCapsule(),
      trailing: groupSortButton,
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final groupId = widget.groupId;
    final detail = groupId != null;
    if (!detail) {
      ref.listen(undoableRemovalStateProvider, _handleGroupRemovalChanged);
    }
    final hasController = ref.watch(
      collectionControllerProvider.select((c) => c != null),
    );
    final isReady = ref.watch(
      collectionControllerProvider.select((c) => c?.ready ?? false),
    );
    final error = ref.watch(
      collectionControllerProvider.select((c) => c?.error),
    );
    final current = detail
        ? ref.watch(
            collectionControllerProvider.select((c) => c?.group(groupId)),
          )
        : null;
    final allGroups = detail
        ? null
        : ref.watch(collectionControllerProvider.select((c) => c?.groups));
    var sourceGroups = allGroups;
    if (allGroups != null) {
      final removals = ref.watch(undoableRemovalStateProvider);
      if (removals.hiddenKeys.any(
        (key) => key.namespace == _collectionMemberRemovalNamespace,
      )) {
        sourceGroups = allGroups.map((group) {
          final items = removals.filterVisible(
            group.items,
            (item) => _memberRemovalKey(group.id, item.work.id),
          );
          return items.length == group.items.length
              ? group
              : WorkGroup(group.id, group.name, group.updated, items);
        }).toList(growable: false);
      }
    }
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (!detail &&
        hasController &&
        isReady &&
        sourceGroups != null &&
        !identical(_knownGroups, sourceGroups)) {
      _knownGroups = sourceGroups;
      final allGroupIds = {for (final g in sourceGroups) g.id};
      _removingGroupIds.addAll(
        ref
            .read(undoableRemovalStateProvider)
            .hiddenKeys
            .where((key) => key.namespace == _collectionGroupRemovalNamespace)
            .map((key) => key.id),
      );
      _removingGroupIds.retainWhere(allGroupIds.contains);
      if (_knownGroupIds case final known?) {
        for (final id in allGroupIds) {
          if (!known.contains(id) && !_removingGroupIds.contains(id)) {
            _appearingGroupIds.add(id);
          }
        }
      }
      _knownGroupIds = allGroupIds;
      _appearingGroupIds.retainWhere(allGroupIds.contains);
    }
    if (disableAnimations) _appearingGroupIds.clear();
    final singleRow =
        detail && (current == null || !isReady || error != null);
    final topInset = AppPageHeaderMetrics.contentTopInset(
      context,
      contentHeight: singleRow
          ? AppPageHeaderMetrics.contentHeight
          : AppPageHeaderMetrics.expandedContentHeight,
    );
    final bottomInset =
        math.max(
          MediaQuery.paddingOf(context).bottom,
          MobileOverlayInset.of(context),
        ) +
        AppSpacing.md;
    final List<WorkGroup> groups;
    if (sourceGroups == null || detail) {
      groups = const <WorkGroup>[];
    } else if (_query.isEmpty &&
        _sort.criterion == 'collection_recent' &&
        !_sort.ascending) {
      groups = sourceGroups;
    } else if (identical(_sortedSourceGroups, sourceGroups) &&
        _sortedQuery == _query &&
        _sortedGroupSort == _sort) {
      groups = _cachedGroups;
    } else {
      final next = sourceGroups
          .where(
            (g) =>
                g.name.toLowerCase().contains(_query) ||
                g.items.any((m) => m.work.matchesNameOrCode(_query)),
          )
          .toList();
      next.sort((a, b) {
        final cmp = _sort.criterion == 'collection_by_name'
            ? a.name.toLowerCase().compareTo(b.name.toLowerCase())
            : a.updated.compareTo(b.updated);
        final resolved = _sort.ascending ? cmp : -cmp;
        return resolved == 0 ? a.id.compareTo(b.id) : resolved;
      });
      _sortedSourceGroups = sourceGroups;
      _sortedQuery = _query;
      _sortedGroupSort = _sort;
      _cachedGroups = next;
      groups = next;
    }
    final activeGroups = _removingGroupIds.isEmpty
        ? groups
        : [
            for (final g in groups)
              if (!_removingGroupIds.contains(g.id)) g,
          ];
    if (_selectedGroups.isNotEmpty) {
      _selectedGroups.retainAll(activeGroups.map((group) => group.id));
    }
    void exitGroups() => setState(_selectedGroups.clear);

    Widget scaffold(Widget body, Widget header, VoidCallback? exitOverlay) {
      final selectingGroups = _selectedGroups.isNotEmpty;
      final resolvedHeader = selectingGroups
          ? _groupSelection(activeGroups)
          : header;
      final resolvedExit = selectingGroups ? exitGroups : exitOverlay;
      _activeExitOverlay = resolvedExit;
      return PopScope(
        canPop: resolvedExit == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) resolvedExit?.call();
        },
        child: WorkPageTranslationHost(
          child: Scaffold(
            body: SafeArea(
              top: false,
              bottom: false,
              child: ScrollActivityGate(
                onMetricsChanged: ref
                    .read(libraryCoverUiControllerProvider)
                    .viewportChanged,
                child: PageHeaderInset(
                  topInset: topInset,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: AppPageContentTransition(child: body),
                      ),
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: AppHeaderTransition(child: resolvedHeader),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final defaultHeader = detail
        ? TopPageHeader(
            topCapsuleChild: Row(
              children: [
                const HeaderFloatingButton(child: AppHeaderBackButton()),
                TopPageHeader.buttonGap,
                Expanded(
                  child: HeaderTopCapsule(
                    title: current?.name ?? '',
                    leading: Icon(
                      Icons.folder_special_rounded,
                      color: Theme.of(context).colorScheme.primary,
                      size: AppPageHeaderMetrics.titleIconSize,
                    ),
                  ),
                ),
              ],
            ),
          )
        : _buildGroupsHeader(context, isReady, activeGroups);

    if (!hasController || error != null) {
      return scaffold(
        Padding(
          padding: EdgeInsets.only(top: topInset, bottom: bottomInset),
          child: AppEmptyState(
            icon: Icons.error_outline_rounded,
            title: lang.tr('operation_failed_retry'),
            actionLabel: lang.tr('retry'),
            actionIcon: Icons.refresh_rounded,
            onAction: hasController
                ? () => ref.read(collectionControllerProvider)?.retry()
                : null,
          ),
        ),
        defaultHeader,
        null,
      );
    }
    if (!isReady) {
      return scaffold(
        LibrarySkeletonListView(
          topInset: topInset,
          bottomInset: bottomInset,
          displayMode: detail
              ? ref.watch(workLibraryDisplayModeProvider)
              : WorkLibraryDisplayMode.list,
        ),
        defaultHeader,
        null,
      );
    }
    if (current == null) {
      return scaffold(
        detail
            ? Padding(
                padding: EdgeInsets.only(top: topInset, bottom: bottomInset),
                child: AppEmptyState(
                  icon: Icons.folder_special_rounded,
                  title: lang.tr('collection_empty'),
                ),
              )
            : _groups(groups, topInset, bottomInset),
        defaultHeader,
        null,
      );
    }
    return _Members(
      key: ValueKey(current.id),
      group: current,
      topInset: topInset,
      bottomInset: bottomInset,
      layout: (body, info) =>
          scaffold(body, info.selectionHeader ?? info.header, info.exitOverlay),
    );
  }
}

Widget _selectionHeader(
  BuildContext context,
  AppLanguageProvider lang,
  String key,
  int count,
  int total,
  VoidCallback exit,
  VoidCallback selectAll,
  List<ItemCommand> actions,
) {
  return LibrarySelectionHeader(
    keyPrefix: key,
    i18n: lang,
    selectedCount: count,
    onExit: exit,
    allSelected: count == total,
    onSelectAll: selectAll,
    leading: ItemActionBar(
      actions: actions,
      prefix: '${key}_',
      selectedCount: count,
    ),
  );
}

List<ItemCommand> _memberActions(
  BuildContext context,
  WidgetRef ref,
  WorkGroup group,
  List<CollectionWork> works, {
  required VoidCallback select,
  required VoidCallback bind,
  required VoidCallback lookup,
  required VoidCallback remove,
  VoidCallback? exit,
}) {
  if (works.isEmpty) return const [];
  final first = works.first;
  final selecting = exit != null;
  final playableWorks = [
    for (final work in works)
      if (!work.remoteOffline && work.available) work,
  ];
  Future<void> chooseGroups() async {
    final changed = await chooseWorkGroups(context, ref, works);
    if (context.mounted && changed) exit?.call();
  }

  return resolveItemActions(
    ref.read(appLanguageProviderInstanceProvider),
    {
      if (playableWorks.isNotEmpty) ...{
        ItemAction.play: () =>
            playCollection(context, ref, playableWorks, name: group.name),
        ItemAction.playlist: () => addCollectionWorksToPlaylist(
          context,
          ref,
          playableWorks,
          onAdded: exit,
        ),
        ItemAction.queue: () => addWorksToQueue(
          context,
          ref,
          playableWorks,
          queueName: group.name,
          onAdded: exit,
        ),
      },
      if (!first.remoteOffline && !first.available && first.isLocal) ...{
        ItemAction.link: bind,
        if (first.code.startsWith('RJ')) ItemAction.lookup: lookup,
      },
      ItemAction.collected: chooseGroups,
      ItemAction.select: select,
      ItemAction.removeMember: remove,
    },
    count: works.length,
    selecting: selecting,
  );
}

class _GroupArt extends StatelessWidget {
  const _GroupArt(this.covers, this.width);
  final List<CollectionWork> covers;
  final double width;
  @override
  Widget build(BuildContext context) {
    final height = width / kStandardCoverAspectRatio;
    final cs = Theme.of(context).colorScheme;
    Widget artwork(int index, {bool quarter = false}) {
      // Full-height halves crop horizontally and need the full decode height.
      return collectionCover(
        covers[index],
        quarter ? (width - 1) / 2 : width,
        artworkOnly: true,
      );
    }

    Widget half(int first, [int? second]) {
      return Expanded(
        child: second == null
            ? artwork(first)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: artwork(first, quarter: true)),
                  const SizedBox(height: 1),
                  Expanded(child: artwork(second, quarter: true)),
                ],
              ),
      );
    }

    return SizedBox(
      width: width,
      height: height,
      child: CoverArtworkFrame(
        showShadow: false,
        showBorder: true,
        borderRadius: BorderRadius.circular(
          LibraryLikeCardMetrics.coverRadiusOf(context),
        ),
        child: switch (covers.length) {
          0 => ColoredBox(
            color: cs.primaryContainer,
            child: Icon(
              Icons.folder_special_rounded,
              color: cs.onPrimaryContainer,
            ),
          ),
          1 => artwork(0),
          _ => ColoredBox(
            color: cs.surface,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                half(0, covers.length == 4 ? 2 : null),
                const SizedBox(width: 1),
                half(1, covers.length >= 3 ? covers.length - 1 : null),
              ],
            ),
          ),
        },
      ),
    );
  }
}

const _defaultGroupSort = SortSelection<String>(
  criterion: 'collection_recent',
  ascending: false,
  groupByLibrary: false,
);

const _defaultMemberSort = SortSelection<String>(
  criterion: 'collection_added',
  ascending: false,
  groupByLibrary: false,
);

Future<SortSelection<String>?> _selectSort(
  BuildContext context,
  AppLanguageProvider lang,
  SortSelection<String> current,
  bool groups,
) => showSortOptionsBottomSheet(
  context: context,
  options: [
    for (final key in [
      groups ? 'collection_recent' : 'collection_added',
      'collection_by_name',
    ])
      SortOption(value: key, label: lang.tr(key)),
  ],
  selectedCriterion: current.criterion,
  ascending: current.ascending,
  groupByLibrary: false,
  title: lang.tr('collection_sort'),
  descriptionLabel: lang.tr('sort_by'),
  ascendingLabel: lang.tr('sort_ascending'),
  descendingLabel: lang.tr('sort_descending'),
  groupByLibraryLabel: '',
  cancelLabel: lang.tr('cancel'),
  confirmLabel: lang.tr('confirm'),
);
