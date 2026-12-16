part of 'collection_page.dart';

Widget _addMenu(BuildContext context, WidgetRef ref, WorkGroup group) {
  final lang = ref.read(appLanguageProviderInstanceProvider);
  Future<void> add({bool? local}) async {
    final List<CollectionWork> works;
    if (local == null) {
      final code = await showAppTextInputPanel<String>(
        context: context,
        header: AppEditPanelHeader(
          icon: Icons.search_rounded,
          title: lang.tr('collection_by_code'),
        ),
        initialValue: '',
        cancelLabel: lang.tr('cancel'),
        submitLabel: lang.tr('search'),
        parse: (s) => s.trim().isEmpty ? null : s.trim(),
      );
      if (!context.mounted || code == null) return;
      works = [?await lookupCollectionWork(context, ref, code)];
    } else {
      works = await pickCollectionWorks(context, ref, local: local);
    }
    if (context.mounted && works.isNotEmpty) {
      await chooseWorkGroups(context, ref, works, preselected: group.id);
    }
  }

  return HeaderFloatingButton(
    child: _menu(
      lang.tr('add'),
      [
        _action(
          Icons.folder_rounded,
          lang.tr('collection_from_local'),
          () => add(local: true),
        ),
        _action(
          Icons.public_rounded,
          lang.tr('collection_from_online'),
          () => add(local: false),
        ),
        _action(
          Icons.search_rounded,
          lang.tr('collection_by_code'),
          () => add(),
        ),
      ],
      key: const ValueKey('collection_member_add_button'),
      icon: Icons.add_rounded,
    ),
  );
}

class _Members extends ConsumerStatefulWidget {
  const _Members({
    super.key,
    required this.group,
    required this.topInset,
    required this.bottomInset,
    required this.layout,
  });
  final WorkGroup group;
  final double topInset;
  final double bottomInset;
  final _CollectionLayout layout;
  @override
  ConsumerState<_Members> createState() => _MembersState();
}

class _MembersState extends ConsumerState<_Members> {
  final _selected = <String>{};
  final _appearingMemberIds = <String>{};
  final _removingMemberIds = <String>{};
  Set<String>? _knownMemberIds;
  final _scroll = WindowsSmoothScrollController();
  String _filter = 'all';
  var _sort = _defaultMemberSort;
  List<Member>? _sortedSourceItems;
  String? _sortedFilter;
  SortSelection<String>? _sortedSort;
  Object? _sortedDisplay;
  List<Member> _cachedItems = const <Member>[];

  WorkGroup get group => widget.group;
  AppLanguageProvider get lang => ref.read(appLanguageProviderInstanceProvider);
  CollectionController get controller =>
      ref.read(collectionControllerProvider)!;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_Members old) {
    super.didUpdateWidget(old);
    if (old.group != group) {
      _selected.removeWhere((id) => !group.workIds.contains(id));
    }
  }

  void _openSearchPage() {
    Navigator.of(context).push(
      buildAppSearchPageRoute(
        context: context,
        child: CollectionSearchPage(groupId: group.id),
      ),
    );
  }

  Future<void> _pickSort() async {
    final next = await _selectSort(context, lang, _sort, false);
    if (mounted && next != null) setState(() => _sort = next);
  }

  void _toggle(CollectionWork work) {
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    setState(() {
      if (!_selected.add(work.id)) _selected.remove(work.id);
    });
  }

  Future<void> _bind(CollectionWork work) async {
    final picked = await pickCollectionWorks(
      context,
      ref,
      local: true,
      single: true,
    );
    if (!mounted || picked.isEmpty) return;
    if (controller.contains(picked.first)) {
      showAppSnackBar(context, lang.tr('collection_duplicate'));
      return;
    }
    await runCollectionEdit(
      context,
      ref,
      () => controller.bind(work, picked.first),
    );
  }

  Future<void> _lookup(CollectionWork work) async {
    final found = await lookupCollectionWork(context, ref, work.code);
    if (mounted && found != null) await openCollectionWork(context, ref, found);
  }

  void _handleMemberRemovalChanged(
    UndoableRemovalState? previous,
    UndoableRemovalState next,
  ) {
    var changed = false;
    for (final key in next.hiddenKeys) {
      final workId = _memberWorkIdFromKey(key, group.id);
      if (workId != null) {
        changed = _removingMemberIds.add(workId) || changed;
      }
    }
    for (final key in next.restoredKeys) {
      final workId = _memberWorkIdFromKey(key, group.id);
      if (workId != null) {
        changed = _removingMemberIds.remove(workId) || changed;
      }
    }
    if (changed && mounted) setState(() {});
  }

  Future<void> _remove(List<CollectionWork> works) async {
    if (works.isEmpty) return;
    final id = group.id;
    final service = ref.read(undoableRemovalServiceProvider);
    if (works.length == 1) {
      final work = works.single;
      final staged = await showUndoableRemovalFeedback(
        context,
        service: service,
        action: UndoableRemovalAction(
          key: _memberRemovalKey(id, work.id),
          commit: () => controller.setMembership([work], {id: false}),
          undo: () {},
        ),
        message: lang.tr('collection_removed'),
        batchMessage: (count) =>
            lang.tr('items_removed_count', {'count': count}),
        undoLabel: lang.tr('undo'),
        failureMessage: lang.tr('removal_failed'),
      );
      if (staged && mounted) {
        setState(() => _selected.remove(work.id));
      }
      return;
    }
    final stagedIds = <String>{};
    for (final work in works) {
      final staged = await service.stage(
        UndoableRemovalAction(
          key: _memberRemovalKey(id, work.id),
          commit: () => controller.setMembership([work], {id: false}),
          undo: () {},
        ),
      );
      if (staged) stagedIds.add(work.id);
    }
    if (!mounted) return;
    if (stagedIds.isEmpty) {
      showAppSnackBar(
        context,
        lang.tr('removal_failed'),
        tone: AppFeedbackTone.destructive,
        icon: Icons.error_outline_rounded,
      );
      return;
    }
    setState(() => _selected.removeAll(stagedIds));
    showPendingUndoableRemovalFeedback(
      context,
      service: service,
      message: lang.tr('collection_removed'),
      batchMessage: (count) => lang.tr('items_removed_count', {'count': count}),
      undoLabel: lang.tr('undo'),
      failureMessage: lang.tr('removal_failed'),
    );
  }

  Widget _tile(
    CollectionWork work,
    double? width, {
    required bool animateSize,
  }) {
    final selecting = _selected.isNotEmpty;
    final selected = _selected.contains(work.id);
    final canPlay = !selecting && work.available;
    final cardActions = work.available
        ? LibraryLikeCardActions(
            compact: width != null,
            addLabel: lang.tr('add'),
            playLabel: lang.tr('play'),
            onAdd: canPlay
                ? () =>
                      unawaited(addCollectionWorkToPlaylist(context, ref, work))
                : null,
            onPlay: canPlay
                ? () => unawaited(
                    playCollection(
                      context,
                      ref,
                      [work],
                      name: work.displayTitle(ref.read(workNameDisplayProvider)),
                    ),
                  )
                : null,
          )
        : null;
    final card = UnifiedContextMenuRegion(
      buildEntries: () => _memberActions(
        context,
        ref,
        group,
        [work],
        select: () => _toggle(work),
        bind: () => _bind(work),
        lookup: () => _lookup(work),
        remove: () => _remove([work]),
      ),
      enabled: !selecting && !work.remoteOffline,
      shape: LibraryLikeCardMetrics.cardShape,
      skipTraversal: true,
      child: CollectionWorkTile(
        work: work,
        gridWidth: width,
        selected: selected,
        selectionMode: selecting,
        trailingActions: cardActions,
        onTap: work.remoteOffline
            ? null
            : () {
                if (selecting) {
                  _toggle(work);
                } else if (!work.available) {
                  unawaited(_bind(work));
                } else {
                  unawaited(openCollectionWork(context, ref, work));
                }
              },
        onLongPress: work.remoteOffline ? null : () => _toggle(work),
      ),
    );
    return AnimatedReorderItem(
      key: ValueKey<String>('collection_member:${work.id}'),
      id: work.id,
      child: UndoableRemovalTransition(
        hidden: _removingMemberIds.contains(work.id),
        child: _CollectionEntryMotion(
          animate: _appearingMemberIds.contains(work.id),
          animateSize: animateSize,
          onComplete: () => _appearingMemberIds.remove(work.id),
          child: card,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(undoableRemovalStateProvider, _handleMemberRemovalChanged);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final all = group.items;
    final allWorkIds = group.workIds;
    _removingMemberIds.addAll(
      ref
          .read(undoableRemovalStateProvider)
          .hiddenKeys
          .map((key) => _memberWorkIdFromKey(key, group.id))
          .whereType<String>(),
    );
    _removingMemberIds.retainWhere(allWorkIds.contains);
    if (_knownMemberIds case final known?) {
      for (final id in allWorkIds) {
        if (!known.contains(id) && !_removingMemberIds.contains(id)) {
          _appearingMemberIds.add(id);
        }
      }
    }
    _knownMemberIds = Set<String>.of(allWorkIds);
    _appearingMemberIds.retainWhere(allWorkIds.contains);
    if (disableAnimations) _appearingMemberIds.clear();
    final display = _sort.criterion == 'collection_by_name'
        ? ref.watch(workNameDisplayProvider)
        : null;
    final List<Member> items;
    if (identical(_sortedSourceItems, all) &&
        _sortedFilter == _filter &&
        _sortedSort == _sort &&
        _sortedDisplay == display) {
      items = _cachedItems;
    } else {
      final next = all
          .where(
            (item) =>
                _filter == 'all' ||
                (_filter == 'local' && item.work.isLocal) ||
                (_filter == 'remote' && item.work.isRemote) ||
                (_filter == 'online' && item.work.online != null),
          )
          .toList();
      final names = display == null
          ? null
          : {
              for (final item in next)
                item.id: item.work.displayTitle(display).toLowerCase(),
            };
      next.sort((a, b) {
        final cmp = names != null
            ? names[a.id]!.compareTo(names[b.id]!)
            : a.created.compareTo(b.created);
        final resolved = _sort.ascending ? cmp : -cmp;
        return resolved == 0 ? a.id.compareTo(b.id) : resolved;
      });
      _sortedSourceItems = all;
      _sortedFilter = _filter;
      _sortedSort = _sort;
      _sortedDisplay = display;
      _cachedItems = next;
      items = next;
    }
    final activeItems = [
      for (final item in items)
        if (!_removingMemberIds.contains(item.work.id)) item,
    ];
    final visibleIds = {
      for (final item in activeItems)
        if (!item.work.remoteOffline) item.work.id,
    };
    _selected.removeWhere((id) => !visibleIds.contains(id));
    final selecting = _selected.isNotEmpty;
    final works = [
      for (final item in activeItems)
        if (!selecting || _selected.contains(item.work.id)) item.work,
    ];
    VoidCallback? play({bool queue = false}) => !works.any((w) => w.available)
        ? null
        : () => playCollection(
            context,
            ref,
            works,
            name: group.name,
            createQueue: queue,
          );
    final grid =
        ref.watch(workLibraryDisplayModeProvider) ==
        WorkLibraryDisplayMode.grid;
    final selectionHeader = selecting
        ? _selectionHeader(
            context,
            lang,
            'collection_works',
            works.length,
            visibleIds.length,
            () => setState(_selected.clear),
            () => setState(() => _selected.addAll(visibleIds)),
            _memberActions(
              context,
              ref,
              group,
              works,
              select: () => _toggle(works.first),
              bind: () => _bind(works.first),
              lookup: () => _lookup(works.first),
              remove: () => _remove(works),
              exit: () => setState(_selected.clear),
            ),
          )
        : null;
    final categoryBar = HeaderSegmentedCategoryBar<String>(
      items: [
        'all',
        'local',
        if (group.remoteCount > 0 || _filter == 'remote') 'remote',
        'online',
      ],
      selected: _filter,
      onSelected: (v) => setState(() => _filter = v),
      labelBuilder: (key) => lang.tr('collection_$key'),
    );
    final addButton = _addMenu(context, ref, group);
    final cs = Theme.of(context).colorScheme;
    final header = TopPageHeader(
      topCapsuleChild: Row(
        children: [
          const HeaderFloatingButton(child: AppHeaderBackButton()),
          const SizedBox(width: 8),
          Expanded(
            child: HeaderTopCapsule(
              title: group.name,
              leading: Icon(
                Icons.folder_special_rounded,
                color: cs.primary,
                size: AppPageHeaderMetrics.titleIconSize,
              ),
              data: lang.tr('collection_count'),
              dataCount: activeItems.length,
              compactData: '${activeItems.length}',
              trailing: Padding(
                padding: const EdgeInsetsDirectional.only(
                  end: HeaderFloatingButton.highlightInset,
                ),
                child: IconButtonTheme(
                  data: IconButtonThemeData(
                    style: appIconButtonStyle(
                      IconButton.styleFrom(
                        foregroundColor: cs.onSurface,
                        minimumSize: const Size(
                          AppPageHeaderMetrics.buttonSize -
                              HeaderFloatingButton.highlightInset * 2,
                          AppPageHeaderMetrics.buttonSize,
                        ),
                        maximumSize: const Size(
                          AppPageHeaderMetrics.buttonSize -
                              HeaderFloatingButton.highlightInset * 2,
                          AppPageHeaderMetrics.buttonSize,
                        ),
                        padding: EdgeInsets.zero,
                        iconSize: 20,
                        visualDensity: VisualDensity.standard,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        shape: HeaderFloatingButton.highlightShape,
                      ),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        key: const ValueKey('collection_play_all_button'),
                        tooltip: lang.tr('collection_play'),
                        icon: const Icon(Icons.play_arrow_rounded),
                        onPressed: play(),
                      ),
                      IconButton(
                        key: const ValueKey('collection_create_queue_button'),
                        tooltip: lang.tr('add_playback_queue'),
                        icon: const Icon(Icons.queue_music_rounded),
                        onPressed: play(queue: true),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      titleWidget: categoryBar,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          HeaderFloatingButton(
            child: IconButton(
              key: const ValueKey('collection_member_search_button'),
              tooltip: lang.tr('search'),
              icon: const Icon(Icons.search_rounded),
              onPressed: _openSearchPage,
            ),
          ),
          const SizedBox(width: 8),
          addButton,
          const SizedBox(width: 8),
          HeaderFloatingButton(
            child: IconButton(
              key: const ValueKey('collection_member_sort_button'),
              tooltip: lang.tr('sort_by'),
              icon: const Icon(Icons.sort_rounded),
              onPressed: _pickSort,
            ),
          ),
        ],
      ),
    );
    final itemOrder = [for (final item in items) item.work.id];
    final itemIndices = {
      for (var i = 0; i < items.length; i++)
        'collection_member:${items[i].work.id}': i,
    };
    final body = PlaceholderContentTransition(
      showPlaceholder: items.isEmpty,
      placeholder: Padding(
        key: ValueKey<bool>(all.isEmpty),
        padding: EdgeInsets.only(
          top: widget.topInset,
          bottom: widget.bottomInset,
        ),
        child: Center(
          child: Text(
            lang.tr(
              all.isEmpty ? 'collection_empty_items' : 'collection_no_results',
            ),
          ),
        ),
      ),
      content: LayoutBuilder(
        builder: (context, box) {
          final innerWidth = math.max(
            0.0,
            box.maxWidth - LibraryLikeCardMetrics.listHorizontalPadding * 2,
          );
          final columns = grid
              ? responsiveLibraryGridColumnCount(innerWidth)
              : responsiveLibraryCardColumnCount(innerWidth);
          final gridCardWidth = grid
              ? responsiveLibraryGridCardWidth(
                  box.maxWidth,
                  columnCount: columns,
                )
              : 0.0;
          final coverLogicalWidth = grid
              ? math.max(
                  1.0,
                  gridCardWidth - LibraryLikeCardMetrics.coverDistance * 2,
                )
              : null;
          final rowCount = (items.length / columns).ceil();
          return LibraryCardRenderScope(
            i18n: lang,
            language: lang.language,
            workNameDisplay: ref.watch(workNameDisplayProvider),
            coverResolution: ref.watch(coverImageResolutionProvider),
            devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
            child: WorkCardThemeScope.provide(
              context,
              listTagLineMaxWidth: grid
                  ? null
                  : LibraryLikeCardMetrics.listTagLineMaxWidth(
                      box.maxWidth,
                      columnCount: columns,
                    ),
              child: AnimatedReorder(
                order: itemOrder,
                child: CustomScrollView(
                  key: PageStorageKey('collection-${group.id}-$_filter'),
                  controller: _scroll,
                  primary: false,
                  cacheExtent: 160,
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        LibraryLikeCardMetrics.listHorizontalPadding,
                        widget.topInset,
                        LibraryLikeCardMetrics.listHorizontalPadding,
                        widget.bottomInset,
                      ),
                      sliver: grid
                          ? SliverMasonryGrid.builder(
                              crossAxisCount: columns,
                              addAutomaticKeepAlives: false,
                              estimatedItemExtent:
                                  LibraryLikeCardMetrics.estimatedGridTileExtent(
                                    coverLogicalWidth!,
                                  ),
                              itemCount: items.length,
                              findChildIndexCallback: (key) =>
                                  key is ValueKey<String>
                                  ? itemIndices[key.value]
                                  : null,
                              layoutKey: (
                                group.id,
                                grid,
                                _filter,
                                _sort,
                                items.length,
                              ),
                              itemBuilder: (_, index) => _tile(
                                items[index].work,
                                coverLogicalWidth,
                                animateSize: true,
                              ),
                            )
                          : SliverList.builder(
                              addAutomaticKeepAlives: false,
                              itemCount: rowCount,
                              findChildIndexCallback: columns == 1
                                  ? (key) => key is ValueKey<String>
                                        ? itemIndices[key.value]
                                        : null
                                  : null,
                              itemBuilder: (_, rowIndex) {
                                if (columns == 1) {
                                  return _tile(
                                    items[rowIndex].work,
                                    null,
                                    animateSize: true,
                                  );
                                }
                                return Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    for (var col = 0; col < columns; col++) ...[
                                      if (col > 0)
                                        const SizedBox(
                                          width: kResponsiveLibraryCardSpacing,
                                        ),
                                      Expanded(
                                        child:
                                            rowIndex * columns + col <
                                                items.length
                                            ? RepaintBoundary(
                                                child: _tile(
                                                  items[rowIndex * columns +
                                                          col]
                                                      .work,
                                                  null,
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
        },
      ),
    );
    return widget.layout(body, (
      header: header,
      selectionHeader: selectionHeader,
      exitOverlay: selecting ? () => setState(_selected.clear) : null,
    ));
  }
}
