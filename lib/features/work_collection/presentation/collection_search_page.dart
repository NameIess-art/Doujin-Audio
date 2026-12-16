part of 'collection_page.dart';

class CollectionSearchPage extends ConsumerStatefulWidget {
  const CollectionSearchPage({
    super.key,
    required this.groupId,
    this.initialQuery = '',
  });

  final String groupId;
  final String initialQuery;

  @override
  ConsumerState<CollectionSearchPage> createState() =>
      _CollectionSearchPageState();
}

class _CollectionSuggestionSelection {
  const _CollectionSuggestionSelection({
    this.canonicalDraft = '',
    this.selectedLowerTerms = const <String>{},
  });

  final String canonicalDraft;
  final Set<String> selectedLowerTerms;

  @override
  bool operator ==(Object other) =>
      other is _CollectionSuggestionSelection &&
      canonicalDraft == other.canonicalDraft &&
      setEquals(selectedLowerTerms, other.selectedLowerTerms);

  @override
  int get hashCode =>
      Object.hash(canonicalDraft, Object.hashAllUnordered(selectedLowerTerms));
}

class _CollectionSearchPageState extends ConsumerState<CollectionSearchPage> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final _draftQuery = ValueNotifier<String>('');
  final _suggestionSelection = ValueNotifier<_CollectionSuggestionSelection>(
    const _CollectionSuggestionSelection(),
  );
  final _resultsScrollController = WindowsSmoothScrollController(
    keepScrollOffset: false,
  );
  final _suggestionsScrollController = WindowsSmoothScrollController(
    keepScrollOffset: false,
  );

  SearchElements? _parsedDraftElements = emptySearchElements;
  String _canonicalDraftQuery = '';
  SearchElements? _parsedSubmittedElements;
  String? _submittedQuery;
  SearchFilters _filters = emptySearchFilters;
  bool _matchAll = true;
  bool _isSelectionMode = false;
  final _selectedWorkIds = <String>{};

  PlaybackSubtitleService? _observedSubtitleService;
  int? _observedAvailabilityRevision;
  int _subtitleRevision = 0;
  Object? _subtitleProbeKey;
  Map<String, bool>? _subtitleResults;

  WorkGroup? _suggestionsGroup;
  Set<String> _suggestionsHiddenIds = const <String>{};
  int? _suggestionsStructureRevision;
  int? _suggestionsDetailRevision;
  ({List<String> voices, List<String> tags}) _cachedSuggestions = (
    voices: const <String>[],
    tags: const <String>[],
  );

  WorkGroup? _filteredGroup;
  Set<String> _filteredHiddenIds = const <String>{};
  String? _filteredQuery;
  SearchFilters? _filteredFilters;
  int? _filteredStructureRevision;
  int? _filteredDetailRevision;
  int? _filteredSubtitleRevision;
  List<CollectionWork> _cachedFiltered = const <CollectionWork>[];
  int _filteredRevision = 0;

  AppLanguageProvider get _i18n =>
      ref.read(appLanguageProviderInstanceProvider);
  CollectionController? get _collectionController =>
      ref.read(collectionControllerProvider);

  bool _canSubmitElements(SearchElements? elements, SearchFilters filters) =>
      elements != null &&
      (elements.all.isNotEmpty ||
          elements.any.isNotEmpty ||
          filters != emptySearchFilters);

  bool get _canSubmitDraft =>
      _canSubmitElements(_parsedDraftElements, _filters);

  void _syncSuggestionSelection({bool allowDuringComposing = false}) {
    if (!allowDuringComposing) {
      final composing = _controller.value.composing;
      if (composing.isValid && !composing.isCollapsed) return;
    }
    final elements = _parsedDraftElements;
    final selected = _matchAll ? elements?.all : elements?.any;
    final selectedLower = selected == null || selected.isEmpty
        ? const <String>{}
        : <String>{for (final term in selected) term.toLowerCase()};
    final next = _CollectionSuggestionSelection(
      canonicalDraft: _canonicalDraftQuery,
      selectedLowerTerms: selectedLower,
    );
    if (_suggestionSelection.value != next) {
      _suggestionSelection.value = next;
    }
  }

  @override
  void initState() {
    super.initState();
    _controller.addListener(_handleControllerChanged);
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    if (widget.initialQuery.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onSubmitted(legacySearchElements(widget.initialQuery));
      });
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_handleControllerChanged);
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    _controller.dispose();
    _focusNode.dispose();
    _draftQuery.dispose();
    _suggestionSelection.dispose();
    _resultsScrollController.dispose();
    _suggestionsScrollController.dispose();
    _observedSubtitleService?.removeListener(_handleSubtitlesChanged);
    _observedSubtitleService = null;
    super.dispose();
  }

  void _handleControllerChanged() {
    if (_controller.text != _draftQuery.value) return;
    final composing = _controller.value.composing;
    if (!composing.isValid || composing.isCollapsed) {
      _syncSuggestionSelection();
    }
  }

  void _handleSubtitlesChanged() {
    final availabilityRevision = _observedSubtitleService?.availabilityRevision;
    if (availabilityRevision == _observedAvailabilityRevision) return;
    _observedAvailabilityRevision = availabilityRevision;
    _subtitleProbeKey = null;
    _subtitleResults = null;
    if (mounted && _submittedQuery != null && _filters.hasSubtitle != null) {
      setState(() => _subtitleRevision++);
    }
  }

  void _observeSubtitleService(PlaybackSubtitleService subtitles) {
    if (identical(_observedSubtitleService, subtitles)) return;
    _observedSubtitleService?.removeListener(_handleSubtitlesChanged);
    _observedSubtitleService = subtitles;
    _observedAvailabilityRevision = subtitles.availabilityRevision;
    _subtitleProbeKey = null;
    _subtitleResults = null;
    subtitles.addListener(_handleSubtitlesChanged);
  }

  bool _handleHardwareKey(KeyEvent event) {
    if (!mounted ||
        !_isSelectionMode ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        !shouldHandleSelectionEscape(context)) {
      return false;
    }
    _exitSelectionMode();
    return true;
  }

  void _onChanged(String value) {
    final wasEnabled = _canSubmitDraft;
    final parsed = parseSearchElements(value);
    _parsedDraftElements = parsed;
    _canonicalDraftQuery = parsed == null ? '' : formatSearchElements(parsed);
    final enabled = _canSubmitElements(parsed, _filters);
    _draftQuery.value = value;
    _syncSuggestionSelection();
    if (_submittedQuery == null && !_isSelectionMode && enabled == wasEnabled) {
      return;
    }
    setState(() {
      _submittedQuery = null;
      _parsedSubmittedElements = null;
      _clearSelection();
    });
  }

  void _setDraft(String text) {
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _onChanged(text);
  }

  void _toggleTerm(String element) {
    final elements = _parsedDraftElements;
    if (elements == null) return;
    _setDraft(toggleSearchElement(elements, element, matchAll: _matchAll));
  }

  void _removeElement(String query) {
    if (query.isEmpty && _filters == emptySearchFilters) {
      _setDraft('');
    } else {
      _onSubmitted(query, recordHistory: false);
    }
  }

  void _onSubmitted(String value, {bool recordHistory = true}) {
    final parsed = value == _draftQuery.value
        ? _parsedDraftElements
        : parseSearchElements(value);
    if (!_canSubmitElements(parsed, _filters)) return;
    final query = parsed == null ? '' : formatSearchElements(parsed);
    _parsedDraftElements = parsed;
    _canonicalDraftQuery = query;
    _draftQuery.value = query;
    _controller.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    _syncSuggestionSelection(allowDuringComposing: true);
    setState(() {
      _submittedQuery = query;
      _parsedSubmittedElements = query.isEmpty ? null : parsed;
      _clearSelection();
    });
    if (_resultsScrollController.hasClients) {
      _resultsScrollController.jumpTo(0);
    }
    FocusManager.instance.primaryFocus?.unfocus();
    if (!recordHistory || query.isEmpty) return;
    unawaited(
      saveSettingsWithFeedback(
        context,
        () => ref
            .read(settingsRepositoryProvider)
            .recordSearchQuery(query, online: false),
      ),
    );
  }

  void _closeOrClear() {
    if (_submittedQuery == null && _controller.text.isEmpty) {
      Navigator.of(context).maybePop();
      return;
    }
    _controller.clear();
    _onChanged('');
  }

  void _clearSelection() {
    _isSelectionMode = false;
    _selectedWorkIds.clear();
  }

  void _exitSelectionMode() => setState(_clearSelection);

  void _toggleSelection(CollectionWork work) {
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    setState(() {
      if (!_selectedWorkIds.add(work.id)) {
        _selectedWorkIds.remove(work.id);
      }
      _isSelectionMode = _selectedWorkIds.isNotEmpty;
    });
  }

  void _clearFilters() {
    setState(() {
      _filters = emptySearchFilters;
      _clearSelection();
      if (_submittedQuery == '') {
        _submittedQuery = null;
        _parsedSubmittedElements = null;
      }
    });
  }

  void _editSearch() {
    setState(() {
      _submittedQuery = null;
      _parsedSubmittedElements = null;
      _clearSelection();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  Future<void> _bind(CollectionWork work) async {
    final controller = _collectionController;
    if (controller == null) return;
    final picked = await pickCollectionWorks(
      context,
      ref,
      local: true,
      single: true,
    );
    if (!mounted || picked.isEmpty) return;
    if (controller.contains(picked.first)) {
      showAppSnackBar(context, _i18n.tr('collection_duplicate'));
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

  Future<void> _remove(WorkGroup group, List<CollectionWork> works) async {
    final controller = _collectionController;
    if (controller == null || works.isEmpty) return;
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
        message: _i18n.tr('collection_removed'),
        batchMessage: (count) =>
            _i18n.tr('items_removed_count', {'count': count}),
        undoLabel: _i18n.tr('undo'),
        failureMessage: _i18n.tr('removal_failed'),
      );
      if (staged && mounted) {
        setState(() {
          _selectedWorkIds.remove(work.id);
          if (_selectedWorkIds.isEmpty) _isSelectionMode = false;
        });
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
        _i18n.tr('removal_failed'),
        tone: AppFeedbackTone.destructive,
        icon: Icons.error_outline_rounded,
      );
      return;
    }
    setState(() {
      _selectedWorkIds.removeAll(stagedIds);
      if (_selectedWorkIds.isEmpty) _isSelectionMode = false;
    });
    showPendingUndoableRemovalFeedback(
      context,
      service: service,
      message: _i18n.tr('collection_removed'),
      batchMessage: (count) =>
          _i18n.tr('items_removed_count', {'count': count}),
      undoLabel: _i18n.tr('undo'),
      failureMessage: _i18n.tr('removal_failed'),
    );
  }

  ({List<String> voices, List<String> tags}) _rankSuggestions(
    List<CollectionWork> works,
    LibraryFacade library,
  ) {
    final voiceCounts = <String, int>{};
    final tagCounts = <String, int>{};
    void addTerms(Map<String, int> counts, Iterable<String> terms) {
      for (final raw in terms) {
        final term = raw.trim();
        if (term.isEmpty) continue;
        counts[term] = (counts[term] ?? 0) + 1;
      }
    }

    for (final work in works) {
      if (work.online case final online?) {
        addTerms(voiceCounts, online.voiceActors);
        addTerms(tagCounts, online.tags);
      } else if (work.lan case final peer?) {
        addTerms(voiceCounts, peer.voiceActors);
        addTerms(tagCounts, peer.tags);
      } else if (work.target case final target?) {
        final prepared = library.resolvedPreparedWork(target);
        final detail = prepared?.detail ?? library.resolvedAudioDetail(target);
        if (detail != null) {
          addTerms(voiceCounts, detail.voiceActors);
          addTerms(tagCounts, detail.tags);
        }
      }
    }
    List<String> sortTerms(Map<String, int> counts) =>
        counts.keys.toList(growable: false)..sort((a, b) {
          final byCount = counts[b]!.compareTo(counts[a]!);
          return byCount == 0 ? compareNatural(a, b) : byCount;
        });
    return (voices: sortTerms(voiceCounts), tags: sortTerms(tagCounts));
  }

  void _ensureSubtitleProbe(
    List<CollectionWork> works,
    LibraryFacade library,
    PlaybackSubtitleService subtitles,
  ) {
    final key = (
      widget.groupId,
      works.length,
      library.structureRevision,
      _subtitleRevision,
    );
    if (_subtitleProbeKey == key) return;
    _subtitleProbeKey = key;
    unawaited(_runSubtitleProbe(key, works, library, subtitles));
  }

  Future<void> _runSubtitleProbe(
    Object key,
    List<CollectionWork> works,
    LibraryFacade library,
    PlaybackSubtitleService subtitles,
  ) async {
    final customTargets = (await subtitles.localTracksWithCustomSubtitles())
        .map(library.audioDetailTargetForPath)
        .toSet();
    final probe = library.hasPreparedWorkIndex
        ? null
        : subtitles.localSubtitleAvailabilityProbe();
    final results = <String, bool>{};
    for (final work in works) {
      if (work.online case final online?) {
        results[work.id] = online.hasSubtitle;
      } else if (work.target case final target?) {
        final prepared = library.resolvedPreparedWork(target);
        if (prepared?.hasSubtitle == true || customTargets.contains(target)) {
          results[work.id] = true;
        } else if (prepared != null || probe == null) {
          results[work.id] = false;
        } else {
          final tracks = target.isLibraryRootFolder
              ? (await library.loadLibraryFolderTree(
                      target.targetPath,
                    ))?.allTracks ??
                    const []
              : [?library.trackByPath(target.targetPath)];
          results[work.id] = (await probe([
            for (final track in tracks) track.path,
          ])).isNotEmpty;
        }
      } else {
        results[work.id] = false;
      }
    }
    if (!mounted || _subtitleProbeKey != key) return;
    setState(() => _subtitleResults = results);
  }

  bool _matchesWork(
    CollectionWork work,
    SearchElements lowerTerms,
    LibraryFacade library,
  ) {
    final List<String> texts;
    double? rating;
    int? userRating;
    WorkListenStatus? listenStatus;
    Duration? duration;
    DateTime? releaseDate;
    bool hasSubtitle;

    if (work.online case final online?) {
      texts = [
        online.title,
        online.workCode,
        online.circleName,
        ...online.voiceActors,
        ...online.tags,
        online.reviewText,
      ];
      rating = online.rating;
      userRating = online.userRating;
      listenStatus = online.listenStatus;
      duration = online.duration;
      releaseDate = online.releaseDate;
      hasSubtitle = online.hasSubtitle;
    } else if (work.lan case final peer?) {
      texts = [
        peer.title,
        peer.folderName,
        peer.rjCode,
        peer.circleName,
        ...peer.voiceActors,
        ...peer.tags,
        peer.reviewText,
      ];
      rating = peer.rating;
      userRating = peer.userRating;
      listenStatus = WorkListenStatus.tryFromWireValue(peer.listenStatus);
      duration = Duration(milliseconds: peer.durationMs);
      if (peer.releaseDateMs case final date?) {
        releaseDate = DateTime.fromMillisecondsSinceEpoch(date);
      }
      hasSubtitle = peer.hasSubtitle;
    } else if (work.target case final target?) {
      final prepared = library.resolvedPreparedWork(target);
      final detail = prepared?.detail ?? library.resolvedAudioDetail(target);
      final track = target.isLibraryRootFolder
          ? null
          : library.trackByPath(target.targetPath);
      texts = [
        work.title,
        work.folderName,
        work.code,
        if (detail != null) ...[
          detail.workTitle,
          detail.rjCode,
          detail.circleName,
          ...detail.voiceActors,
          ...detail.tags,
          detail.reviewText,
        ],
      ];
      rating = detail?.rating;
      userRating = detail?.userRating;
      listenStatus = detail?.listenStatus;
      duration =
          detail?.duration ??
          (prepared != null
              ? Duration(milliseconds: prepared.durationMs)
              : track?.duration);
      releaseDate = detail?.releaseDate;
      hasSubtitle =
          _subtitleResults?[work.id] ?? prepared?.hasSubtitle ?? false;
    } else {
      texts = [work.title, work.code];
      hasSubtitle = false;
    }

    if ((lowerTerms.all.isNotEmpty || lowerTerms.any.isNotEmpty) &&
        !matchesNormalizedSearchText(normalizeSearchText(texts), lowerTerms)) {
      return false;
    }
    if (_filters.hasSubtitle != null && hasSubtitle != _filters.hasSubtitle) {
      return false;
    }
    return matchesSearchMetadata(
      _filters,
      rating: rating,
      userRating: userRating,
      listenStatus: listenStatus,
      duration: duration,
      releaseDate: releaseDate,
    );
  }

  Widget _buildTile(WorkGroup group, CollectionWork work, double? width) {
    final selecting = _isSelectionMode;
    final selected = _selectedWorkIds.contains(work.id);
    final canPlay = !selecting && work.available;
    final cardActions = work.available
        ? LibraryLikeCardActions(
            compact: width != null,
            addLabel: _i18n.tr('add'),
            playLabel: _i18n.tr('play'),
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
    return UnifiedContextMenuRegion(
      buildEntries: () => _memberActions(
        context,
        ref,
        group,
        [work],
        select: () => _toggleSelection(work),
        bind: () => _bind(work),
        lookup: () => _lookup(work),
        remove: () => _remove(group, [work]),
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
                  _toggleSelection(work);
                } else if (!work.available) {
                  unawaited(_bind(work));
                } else {
                  unawaited(openCollectionWork(context, ref, work));
                }
              },
        onLongPress: work.remoteOffline ? null : () => _toggleSelection(work),
      ),
    );
  }

  Widget _buildSelectionHeader(WorkGroup group, List<CollectionWork> results) {
    final selectable = results.where((work) => !work.remoteOffline);
    final chosen = [
      for (final work in selectable)
        if (_selectedWorkIds.contains(work.id)) work,
    ];
    final actions = _memberActions(
      context,
      ref,
      group,
      chosen,
      select: () => _toggleSelection(chosen.first),
      bind: () => _bind(chosen.first),
      lookup: () => _lookup(chosen.first),
      remove: () => _remove(group, chosen),
      exit: _exitSelectionMode,
    );
    return _selectionHeader(
      context,
      _i18n,
      'collection_search',
      chosen.length,
      selectable.length,
      _exitSelectionMode,
      () => setState(() {
        _selectedWorkIds.addAll(selectable.map((work) => work.id));
        _isSelectionMode = _selectedWorkIds.isNotEmpty;
      }),
      actions,
    );
  }

  Widget _buildSuggestions(
    WorkGroup? group,
    Set<String> hiddenIds,
    List<CollectionWork> scopedWorks,
    LibraryFacade library,
    double topInset,
  ) {
    final i18n = _i18n;
    final history = ref.watch(
      settingsStateProvider.select(
        (state) => state.value?.librarySearchHistory ?? const <String>[],
      ),
    );
    final structureRevision = library.structureRevision;
    final detailRevision = library.detailCacheService.revision;
    if (!identical(_suggestionsGroup, group) ||
        !setEquals(_suggestionsHiddenIds, hiddenIds) ||
        _suggestionsStructureRevision != structureRevision ||
        _suggestionsDetailRevision != detailRevision) {
      _suggestionsGroup = group;
      _suggestionsHiddenIds = hiddenIds;
      _suggestionsStructureRevision = structureRevision;
      _suggestionsDetailRevision = detailRevision;
      _cachedSuggestions = _rankSuggestions(scopedWorks, library);
    }
    final (:voices, :tags) = _cachedSuggestions;
    return CustomScrollView(
      key: const ValueKey('collection_search_suggestions'),
      controller: _suggestionsScrollController,
      slivers: [
        SliverToBoxAdapter(child: SizedBox(height: topInset)),
        SliverToBoxAdapter(
          child: ValueListenableBuilder<String>(
            valueListenable: _draftQuery,
            builder: (context, draft, _) => AppSearchElementTabs(
              draft: draft,
              matchAll: _matchAll,
              onSelected: (value) {
                setState(() => _matchAll = value);
                _syncSuggestionSelection(allowDuringComposing: true);
              },
              translate: i18n.tr,
              filters: _filters,
              onFiltersChanged: (value) => setState(() => _filters = value),
            ),
          ),
        ),
        ValueListenableBuilder<_CollectionSuggestionSelection>(
          valueListenable: _suggestionSelection,
          builder: (context, selection, _) {
            final selectedLowerSet = selection.selectedLowerTerms;
            final canonicalDraft = selection.canonicalDraft;
            bool isSelected(String element) =>
                selectedLowerSet.isNotEmpty &&
                selectedLowerSet.contains(element.toLowerCase());

            AppSearchSuggestionSection section(
              String key,
              String title,
              List<String> items,
              String emptyText, {
              bool isHistory = false,
              VoidCallback? onClear,
            }) => AppSearchSuggestionSection(
              key: ValueKey(key),
              title: title,
              items: items,
              isSelected: isHistory
                  ? (item) => item == canonicalDraft
                  : isSelected,
              onToggle: isHistory ? _onSubmitted : _toggleTerm,
              buildItemMenu: isHistory
                  ? (item) =>
                        buildSearchHistoryMenu(context, item, online: false)
                  : null,
              emptyText: emptyText,
              expandLabel: i18n.tr('expand'),
              collapseLabel: i18n.tr('collapse'),
              onClear: onClear,
              clearLabel: i18n.tr('clear'),
            );

            return SliverMainAxisGroup(
              slivers: [
                section(
                  'collection_search_history',
                  i18n.tr('search_history'),
                  history,
                  i18n.tr('search_history_empty'),
                  isHistory: true,
                  onClear: () => unawaited(
                    clearSearchHistoryWithFeedback(context, online: false),
                  ),
                ),
                section(
                  'collection_search_voices',
                  i18n.tr('library_category_voice_actors'),
                  voices,
                  i18n.tr('library_category_no_voice_actors'),
                ),
                section(
                  'collection_search_tags',
                  i18n.tr('library_category_tags'),
                  tags,
                  i18n.tr('library_category_no_tags'),
                ),
              ],
            );
          },
        ),
        SliverToBoxAdapter(
          child: SizedBox(
            height: AppSearchPageScaffold.contentBottomInset(context),
          ),
        ),
      ],
    );
  }

  Widget _buildResults(
    WorkGroup group,
    List<CollectionWork> filtered,
    String query,
    double topInset,
  ) {
    final i18n = _i18n;
    final hasActiveFilters = _filters != emptySearchFilters;
    if (filtered.isEmpty) {
      return Center(
        child: Padding(
          padding: EdgeInsets.only(top: topInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppEmptyState(
                key: const ValueKey<String>('collection_search_empty'),
                icon: Icons.search_off_rounded,
                title: i18n.tr('no_search_results'),
                message: i18n.tr('search_try_another_term'),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (hasActiveFilters)
                    AppPillButton(
                      key: const ValueKey<String>(
                        'collection_search_clear_filters_button',
                      ),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(112, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                      ),
                      onPressed: _clearFilters,
                      child: Text(i18n.tr('clear_filters')),
                    ),
                  AppPillButton(
                    key: const ValueKey<String>(
                      'collection_search_edit_search_button',
                    ),
                    onPressed: _editSearch,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(112, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      backgroundColor: Theme.of(
                        context,
                      ).colorScheme.secondaryContainer,
                      foregroundColor: Theme.of(
                        context,
                      ).colorScheme.onSecondaryContainer,
                    ),
                    child: Text(i18n.tr('edit_search')),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final displayMode = ref.watch(workLibraryDisplayModeProvider);
    final isGridMode = displayMode == WorkLibraryDisplayMode.grid;
    return SearchHighlightScope(
      query: searchElementHighlight(query),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final innerWidth = math.max(
            0.0,
            constraints.maxWidth -
                LibraryLikeCardMetrics.listHorizontalPadding * 2,
          );
          final columns = isGridMode
              ? responsiveLibraryGridColumnCount(innerWidth)
              : responsiveLibraryCardColumnCount(innerWidth);
          final gridCardWidth = isGridMode
              ? responsiveLibraryGridCardWidth(
                  constraints.maxWidth,
                  columnCount: columns,
                )
              : 0.0;
          final coverLogicalWidth = isGridMode
              ? math.max(
                  1.0,
                  gridCardWidth - LibraryLikeCardMetrics.coverDistance * 2,
                )
              : null;
          final rowCount = isGridMode || columns <= 1
              ? filtered.length
              : (filtered.length / columns).ceil();
          return LibraryCardRenderScope(
            i18n: _i18n,
            language: _i18n.language,
            workNameDisplay: ref.watch(workNameDisplayProvider),
            coverResolution: ref.watch(coverImageResolutionProvider),
            devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
            child: WorkCardThemeScope.provide(
              context,
              listTagLineMaxWidth: isGridMode
                  ? null
                  : LibraryLikeCardMetrics.listTagLineMaxWidth(
                      constraints.maxWidth,
                      columnCount: columns,
                    ),
              child: CustomScrollView(
              key: const ValueKey<String>('collection_search_results'),
              controller: _resultsScrollController,
              cacheExtent: 160,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    LibraryLikeCardMetrics.listHorizontalPadding,
                    topInset,
                    LibraryLikeCardMetrics.listHorizontalPadding,
                    AppSearchPageScaffold.resultsBottomInset(context),
                  ),
                  sliver: isGridMode
                      ? SliverMasonryGrid.builder(
                          crossAxisCount: columns,
                          layoutKey: (group.id, _filteredRevision),
                          estimatedItemExtent:
                              LibraryLikeCardMetrics.estimatedGridTileExtent(
                                coverLogicalWidth!,
                              ),
                          addAutomaticKeepAlives: false,
                          itemCount: filtered.length,
                          itemBuilder: (_, index) => _buildTile(
                            group,
                            filtered[index],
                            coverLogicalWidth,
                          ),
                        )
                      : SliverFixedExtentList.builder(
                          itemExtent: LibraryLikeCardMetrics.rootTileHeight,
                          itemCount: rowCount,
                          itemBuilder: (_, rowIndex) {
                            if (columns <= 1) {
                              return _buildTile(
                                group,
                                filtered[rowIndex],
                                null,
                              );
                            }
                            final start = rowIndex * columns;
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (var col = 0; col < columns; col++) ...[
                                  if (col > 0)
                                    const SizedBox(
                                      width: kResponsiveLibraryCardSpacing,
                                    ),
                                  Expanded(
                                    child: start + col < filtered.length
                                        ? RepaintBoundary(
                                            child: _buildTile(
                                              group,
                                              filtered[start + col],
                                              null,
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
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = _i18n;
    final library = ref.read(libraryFacadeProvider);
    final subtitles = ref.watch(playbackSubtitleServiceProvider);
    _observeSubtitleService(subtitles);
    ref.watch(libraryListUiProvider.select((state) => state.structureRevision));
    ref.watch(libraryDetailRevisionProvider);
    final group = ref.watch(
      collectionControllerProvider.select((c) => c?.group(widget.groupId)),
    );
    final hiddenIds = ref.watch(
      undoableRemovalStateProvider.select(
        (removals) => _CollectionHiddenIds({
          for (final key in removals.hiddenKeys)
            ?_memberWorkIdFromKey(key, widget.groupId),
        }),
      ),
    ).ids;
    final scopedWorks = group == null
        ? const <CollectionWork>[]
        : [
            for (final item in group.items)
              if (!hiddenIds.contains(item.work.id)) item.work,
          ];
    final topInset = AppSearchPageScaffold.controlsTopInset(
      context,
      hasSecondRow: false,
    );
    final query = _submittedQuery;
    if (query != null && _filters.hasSubtitle != null) {
      _ensureSubtitleProbe(scopedWorks, library, subtitles);
    }
    final structureRevision = library.structureRevision;
    final detailRevision = library.detailCacheService.revision;
    final List<CollectionWork> filtered;
    if (query == null) {
      filtered = const <CollectionWork>[];
    } else if (identical(_filteredGroup, group) &&
        setEquals(_filteredHiddenIds, hiddenIds) &&
        _filteredQuery == query &&
        _filteredFilters == _filters &&
        _filteredStructureRevision == structureRevision &&
        _filteredDetailRevision == detailRevision &&
        _filteredSubtitleRevision == _subtitleRevision) {
      filtered = _cachedFiltered;
    } else {
      final parsed = _parsedSubmittedElements ?? emptySearchElements;
      final lowerTerms = (
        all: [for (final term in parsed.all) term.toLowerCase()],
        any: [for (final term in parsed.any) term.toLowerCase()],
      );
      final nextFiltered = <CollectionWork>[
        for (final work in scopedWorks)
          if (_matchesWork(work, lowerTerms, library)) work,
      ];
      if (!listEquals(_cachedFiltered, nextFiltered)) {
        _filteredRevision++;
      }
      _filteredGroup = group;
      _filteredHiddenIds = hiddenIds;
      _filteredQuery = query;
      _filteredFilters = _filters;
      _filteredStructureRevision = structureRevision;
      _filteredDetailRevision = detailRevision;
      _filteredSubtitleRevision = _subtitleRevision;
      _cachedFiltered = nextFiltered;
      filtered = nextFiltered;
    }
    final visibleResultIds = {
      for (final work in filtered)
        if (!work.remoteOffline) work.id,
    };
    _selectedWorkIds.removeWhere((id) => !visibleResultIds.contains(id));
    if (_selectedWorkIds.isEmpty) _isSelectionMode = false;
    final effectiveSelectionMode = _isSelectionMode && group != null;
    final resultsTopInset = effectiveSelectionMode
        ? topInset + AppPageHeaderMetrics.secondRowOffset
        : topInset;

    final scaffold = AppSearchPageScaffold<void>(
      controller: _controller,
      focusNode: _focusNode,
      requestInitialFocus: widget.initialQuery.isEmpty,
      hintText: i18n.tr('search_audio_placeholder'),
      onScrollMetricsChanged: ref
          .read(libraryCoverUiControllerProvider)
          .viewportChanged,
      onChanged: _onChanged,
      onSubmitted: _onSubmitted,
      committedElements: _parsedSubmittedElements,
      onRemoveElement: _removeElement,
      translate: i18n.tr,
      onCloseOrClear: _closeOrClear,
      showConfirmButton: query == null,
      onConfirm: _canSubmitDraft ? () => _onSubmitted(_controller.text) : null,
      confirmLabel: i18n.tr('confirm'),
      controlsOverlay: effectiveSelectionMode
          ? _buildSelectionHeader(group, filtered)
          : null,
      body: PageHeaderInset(
        topInset: topInset,
        child: _buildSuggestions(
          group,
          hiddenIds,
          scopedWorks,
          library,
          topInset,
        ),
      ),
      resultsBody: query == null || group == null
          ? null
          : PageHeaderInset(
              topInset: resultsTopInset,
              child: HeroMode(
                key: const ValueKey('collection_search_hero_mode'),
                enabled: false,
                child: _buildResults(group, filtered, query, resultsTopInset),
              ),
            ),
    );
    return PopScope<void>(
      canPop: !effectiveSelectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && effectiveSelectionMode) {
          _exitSelectionMode();
        }
      },
      child: scaffold,
    );
  }
}

final class _CollectionHiddenIds {
  const _CollectionHiddenIds(this.ids);

  final Set<String> ids;

  @override
  bool operator ==(Object other) =>
      other is _CollectionHiddenIds && setEquals(ids, other.ids);

  @override
  int get hashCode => Object.hashAllUnordered(ids);
}
