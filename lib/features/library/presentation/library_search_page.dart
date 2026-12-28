import 'dart:async';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/media/natural_sort.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/search_query_utils.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/app_search_page.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/search_highlight.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../player/application/playback_subtitle_service.dart';
import '../../player/presentation/playback_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import '../application/library_facade.dart';
import '../domain/audio_library_category.dart';
import '../domain/library_node.dart';
import '../domain/remote_media_source.dart';
import 'library_card_artwork.dart' show LibraryCardRenderScope;
import 'library_providers.dart';
import 'library_removal_feedback.dart';
import 'library_search_all_results.dart';
import 'library_tab_empty_scan.dart';
import 'library_tab_ui_helpers.dart';
import 'library_view_models.dart';
import 'remote_source_sheets.dart';

class LibrarySearchPage extends ConsumerStatefulWidget {
  const LibrarySearchPage({super.key, this.initialQuery = ''});

  final String initialQuery;

  @override
  ConsumerState<LibrarySearchPage> createState() => _LibrarySearchPageState();
}

typedef _SelectionTreeKey = (LibraryFacade, int, SearchFilters, int, int, int);
final _remoteSuggestionsProvider = FutureProvider.autoDispose
    .family<({List<String> voices, List<String> tags}), String>((
      ref,
      sourceId,
    ) {
      final works = ref.watch(
        remoteLibraryControllerProvider.select((c) => c.worksFor(sourceId)),
      );
      if (works.isEmpty) {
        return (voices: const <String>[], tags: const <String>[]);
      }
      return works.length < 128
          ? Future(() => _rankRemoteSuggestions(works))
          : compute(
              _rankRemoteSuggestions,
              works,
              debugLabel: 'remote_library_suggestions',
            );
    });

({List<String> voices, List<String> tags}) _rankRemoteSuggestions(
  List<RemoteLibraryWork> works,
) {
  List<String> rank(Iterable<List<String>> groups) {
    final counts = <String, int>{};
    for (final group in groups) {
      for (final raw in group) {
        final term = raw.trim();
        if (term.isEmpty) continue;
        counts[term] = (counts[term] ?? 0) + 1;
      }
    }
    return counts.keys.toList(growable: false)..sort((a, b) {
      final byCount = counts[b]!.compareTo(counts[a]!);
      return byCount == 0 ? compareNatural(a, b) : byCount;
    });
  }

  return (
    voices: rank(works.map((work) => work.voiceActors)),
    tags: rank(works.map((work) => work.tags)),
  );
}

class _LibrarySearchPageState extends ConsumerState<LibrarySearchPage> {
  final _draft = AppSearchDraftController();
  final _resultsScrollController = WindowsSmoothScrollController(
    keepScrollOffset: false,
  );
  late final _resultsScrollPhysics = _LibrarySearchResultsPhysics(() {
    final shift = _pendingHeaderShift;
    _pendingHeaderShift = 0;
    return shift;
  });
  final _suggestionsScrollController = WindowsSmoothScrollController(
    keepScrollOffset: false,
  );
  final _searchIndex = LibrarySearchIndex();
  PlaybackSubtitleService? _observedSubtitleService;
  int? _observedAvailabilityRevision;
  int _subtitleRevision = 0;
  int _queryRevision = 0;
  bool _isSelectionMode = false;
  ({int queryRevision, String? sourceId, bool selecting})? _resultsHeader;
  double _pendingHeaderShift = 0;
  Set<String> _selectedLibraryPaths = const {};
  Set<String> _selectedRemoteWorkIds = const {};
  (_SelectionTreeKey, List<LibraryNode>)? _searchSelection;
  Future<AudioLibraryCategorySnapshot>? _categorySnapshotFuture;
  int? _categorySnapshotStructureRevision;
  int? _categorySnapshotDetailRevision;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    // Warm up local category suggestions concurrently with the push transition
    // when opening the suggestions view, keeping FutureBuilder error handling.
    if (widget.initialQuery.isEmpty) {
      final library = ref.read(libraryFacadeProvider);
      if (library.categorySnapshot == null && library.library.isNotEmpty) {
        final structureRevision = library.structureRevision;
        final detailRevision = library.state.detailRevision;
        _categorySnapshotStructureRevision = structureRevision;
        _categorySnapshotDetailRevision = detailRevision;
        _categorySnapshotFuture = library.audioLibraryCategorySnapshot(
          isActive: () =>
              mounted &&
              _categorySnapshotStructureRevision == structureRevision &&
              _categorySnapshotDetailRevision == detailRevision,
        )..ignore();
      }
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onSubmitted(legacySearchElements(widget.initialQuery));
    });
  }

  void _handleSubtitlesChanged() {
    final availabilityRevision = _observedSubtitleService?.availabilityRevision;
    if (availabilityRevision == _observedAvailabilityRevision) return;
    _observedAvailabilityRevision = availabilityRevision;
    _searchIndex.invalidateSubtitleCache();
    if (!mounted) return;
    if (_draft.submittedQuery != null && _draft.filters.hasSubtitle != null) {
      setState(() => _subtitleRevision++);
    }
  }

  void _observeSubtitleService(PlaybackSubtitleService subtitles) {
    if (identical(_observedSubtitleService, subtitles)) return;
    final previous = _observedSubtitleService;
    if (previous != null) {
      previous.removeListener(_handleSubtitlesChanged);
      _searchIndex.invalidateSubtitleCache();
      _subtitleRevision++;
    }
    _observedSubtitleService = subtitles;
    _observedAvailabilityRevision = subtitles.availabilityRevision;
    subtitles.addListener(_handleSubtitlesChanged);
  }

  LibraryFacade? _observedFacade;

  void _syncObservedFacade(LibraryFacade library) {
    if (identical(_observedFacade, library)) return;
    final previous = _observedFacade;
    _observedFacade = library;
    if (previous == null) return;
    _searchSelection = null;
    _selectedLibraryPaths = <String>{};
    _isSelectionMode = false;
  }

  _SelectionTreeKey _selectionKey(LibraryFacade library) => (
    library,
    _queryRevision,
    _draft.filters,
    library.structureRevision,
    library.detailCacheService.revision,
    _draft.filters.hasSubtitle == null ? 0 : _subtitleRevision,
  );

  List<LibraryNode> get _currentSearchTree {
    final selection = _searchSelection;
    if (_draft.submittedQuery == null ||
        selection == null ||
        selection.$1 != _selectionKey(ref.read(libraryFacadeProvider))) {
      return const [];
    }
    return selection.$2;
  }

  void _acceptSearchTree(_SelectionTreeKey key, List<LibraryNode> tree) {
    if (_draft.submittedQuery == null ||
        key != _selectionKey(ref.read(libraryFacadeProvider))) {
      return;
    }
    setState(() {
      _searchSelection = (key, tree);
      if (_selectedLibraryPaths.isNotEmpty) {
        _selectedLibraryPaths = {
          for (final node in tree)
            if (isSelectableLibraryNode(node) &&
                _selectedLibraryPaths.contains(
                  selectionKeyForLibraryNode(node),
                ))
              selectionKeyForLibraryNode(node),
        };
        if (_selectedLibraryPaths.isEmpty) _isSelectionMode = false;
      }
    });
  }

  bool _handleHardwareKey(KeyEvent event) => handleSelectionEscapeKey(
    event,
    mounted: mounted,
    isSelectionMode: _isSelectionMode,
    context: context,
    onExit: _exitSelectionMode,
  );

  void _onChanged(String value) {
    final needsRebuild = _draft.updateDraft(value);
    if (!needsRebuild && !_isSelectionMode) return;
    setState(() {
      _queryRevision++;
      _searchSelection = null;
      _clearSelection();
    });
  }

  void _setDraft(String text) {
    _draft.setTextValue(text);
    _onChanged(text);
  }

  void _toggleTerm(String element) {
    final next = _draft.toggleElementText(element);
    if (next != null) _setDraft(next);
  }

  void _removeElement(String query) {
    if (query.isEmpty && !_draft.hasActiveFilters) {
      _setDraft('');
    } else {
      _onSubmitted(query, recordHistory: false);
    }
  }

  void _onSubmitted(String value, {bool recordHistory = true}) {
    final query = _draft.commitSubmit(value);
    if (query == null) return;
    setState(() {
      _queryRevision++;
      _searchSelection = null;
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

  void _closeOrClear() => _draft.closeOrClear(context, () => _onChanged(''));

  void _clearSelection() {
    _isSelectionMode = false;
    _selectedLibraryPaths = const {};
    _selectedRemoteWorkIds = const {};
  }

  void _enterSelectionMode(LibraryNode node) {
    if (_isSelectionMode) return _toggleLibrarySelection(node);
    if (!isSelectableLibraryNode(node)) return;
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    setState(() {
      _isSelectionMode = true;
      _selectedRemoteWorkIds = const {};
      _selectedLibraryPaths = {selectionKeyForLibraryNode(node)};
    });
  }

  void _enterRemoteSelectionMode(RemoteLibraryWork work) {
    if (_isSelectionMode) return _toggleRemoteSelection(work);
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    setState(() {
      _isSelectionMode = true;
      _selectedLibraryPaths = const {};
      _selectedRemoteWorkIds = {work.workId};
    });
  }

  void _exitSelectionMode() {
    setState(_clearSelection);
  }

  void _toggleLibrarySelection(LibraryNode node) {
    if (!isSelectableLibraryNode(node)) return;
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    setState(() {
      final paths = Set<String>.of(_selectedLibraryPaths);
      final key = selectionKeyForLibraryNode(node);
      if (!paths.remove(key)) paths.add(key);
      _selectedLibraryPaths = paths;
      if (paths.isEmpty) _isSelectionMode = false;
    });
  }

  void _toggleRemoteSelection(RemoteLibraryWork work) {
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    setState(() {
      final ids = Set<String>.of(_selectedRemoteWorkIds);
      if (!ids.remove(work.workId)) ids.add(work.workId);
      _selectedRemoteWorkIds = ids;
      if (ids.isEmpty) _isSelectionMode = false;
    });
  }

  void _selectAllRemoteSearchResults(List<RemoteLibraryWork> visible) {
    setState(() {
      _selectedRemoteWorkIds = {for (final work in visible) work.workId};
    });
  }

  void _selectAllSearchResults(List<LibraryNode> selectableNodes) {
    setState(() {
      _selectedLibraryPaths = selectableNodes
          .map(selectionKeyForLibraryNode)
          .toSet();
    });
  }

  void _clearFilters() {
    setState(() {
      final wasEmptySubmit = _draft.submittedQuery == '';
      _draft.clearFilters();
      _queryRevision++;
      _clearSelection();
      if (wasEmptySubmit) _searchSelection = null;
    });
  }

  void _editSearch() {
    setState(() {
      _draft.clearSubmitted();
      _searchSelection = null;
      _clearSelection();
    });
    _draft.requestFocusPostFrame(() => mounted);
  }

  @override
  void dispose() {
    _draft.dispose();
    _resultsScrollController.dispose();
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    _suggestionsScrollController.dispose();
    _observedSubtitleService?.removeListener(_handleSubtitlesChanged);
    _observedSubtitleService = null;
    _searchIndex.dispose();
    super.dispose();
  }

  void _updateResultsHeader(String? sourceId) {
    final previous = _resultsHeader;
    if (previous != null && previous.sourceId != sourceId) _clearSelection();
    final current = _draft.submittedQuery == null
        ? null
        : (
            queryRevision: _queryRevision,
            sourceId: sourceId,
            selecting: _isSelectionMode,
          );
    _resultsHeader = current;
    if (previous == null ||
        current == null ||
        previous.queryRevision != current.queryRevision ||
        previous.sourceId != current.sourceId) {
      _pendingHeaderShift = 0;
      return;
    }
    if (previous.selecting == current.selecting ||
        !_resultsScrollController.hasClients) {
      return;
    }
    final position = _resultsScrollController.position;
    if (!position.hasContentDimensions) return;
    _pendingHeaderShift += current.selecting
        ? AppPageHeaderMetrics.secondRowOffset
        : -AppPageHeaderMetrics.secondRowOffset;
    // Apply the shift against the new extents before the viewport paints.
    position.correctBy(0);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final libraryFacade = ref.watch(libraryFacadeProvider);
    _syncObservedFacade(libraryFacade);
    _observeSubtitleService(ref.watch(playbackSubtitleServiceProvider));
    ref.watch(libraryListUiProvider.select((state) => state.structureRevision));
    ref.watch(libraryDetailRevisionProvider);
    final selectedRemoteSource = ref.watch(
      remoteLibraryControllerProvider.select((c) => c.selectedSource),
    );
    final isRemote = selectedRemoteSource != null;
    if (_isSelectionMode && !isRemote) {
      final removals = ref.watch(undoableRemovalStateProvider);
      if (removals.hiddenKeys.isNotEmpty) {
        _selectedLibraryPaths = _selectedLibraryPaths.difference({
          for (final key in removals.hiddenKeys)
            if (key.namespace == 'library') key.id,
        });
        if (_selectedLibraryPaths.isEmpty) _isSelectionMode = false;
      }
    }
    _updateResultsHeader(selectedRemoteSource?.id);
    final effectiveSelectionMode = _isSelectionMode;
    final structureRevision = libraryFacade.structureRevision;
    final detailRevision = libraryFacade.detailCacheService.revision;
    final cached = libraryFacade.categorySnapshot;
    final topInset = AppSearchPageScaffold.controlsTopInset(
      context,
      hasSecondRow: false,
    );
    final resultsTopInset = effectiveSelectionMode
        ? topInset + AppPageHeaderMetrics.secondRowOffset
        : topInset;
    final query = _draft.submittedQuery;
    final remoteProvider = selectedRemoteSource != null && query != null
        ? remoteLibrarySearchProjectionProvider((
            sourceId: selectedRemoteSource.id,
            query: query,
            filters: _draft.filters,
          ))
        : null;
    final remoteResults = remoteProvider == null
        ? null
        : ref.watch(remoteProvider);
    final selectionKey = _selectionKey(libraryFacade);
    Widget scaffold = AppSearchPageScaffold<AudioLibraryCategoryType>(
      controller: _draft.textController,
      focusNode: _draft.focusNode,
      requestInitialFocus: widget.initialQuery.isEmpty,
      hintText: i18n.tr('search_audio_placeholder'),
      onScrollMetricsChanged: ref
          .read(libraryCoverUiControllerProvider)
          .viewportChanged,
      onChanged: _onChanged,
      onSubmitted: _onSubmitted,
      committedElements: _draft.parsedSubmittedElements,
      onRemoveElement: _removeElement,
      translate: i18n.tr,
      onCloseOrClear: _closeOrClear,
      showConfirmButton: query == null,
      onConfirm: _draft.canSubmitDraft
          ? () => _onSubmitted(_draft.textController.text)
          : null,
      confirmLabel: i18n.tr('confirm'),
      controlsOverlay: effectiveSelectionMode
          ? (isRemote
                ? _buildRemoteSelectionHeader(
                    i18n,
                    selectedRemoteSource,
                    remoteResults?.asData?.value ??
                        emptyRemoteLibraryProjection,
                  )
                : _buildSelectionHeader(i18n))
          : null,
      body: PageHeaderInset(
        topInset: topInset,
        child: isRemote
            ? _buildRemoteSuggestions(selectedRemoteSource, topInset)
            : AppDeferredContent(
                // A cold snapshot loads metadata for the entire library. Keep
                // that query out of entrance frames while retaining warm
                // suggestions.
                prepared:
                    cached?.structureRevision == structureRevision &&
                    cached?.detailRevision == detailRevision,
                placeholder: const SizedBox.shrink(),
                builder: (_) => _buildSuggestions(
                  libraryFacade,
                  structureRevision,
                  detailRevision,
                  topInset,
                ),
              ),
      ),
      resultsBody: query == null
          ? null
          : PageHeaderInset(
              topInset: resultsTopInset,
              child: HeroMode(
                key: ValueKey(
                  isRemote
                      ? 'remote_library_search_hero_mode'
                      : 'library_search_hero_mode',
                ),
                enabled: false,
                child: isRemote
                    ? _buildRemoteSearchResults(
                        results: remoteResults!,
                        query: query,
                        topInset: resultsTopInset,
                        onRetry: () => ref.invalidate(remoteProvider!),
                      )
                    : LibrarySearchAllResults(
                        key: const ValueKey('library_search_confirmed'),
                        query: query,
                        filters: _draft.filters,
                        queryRevision: _queryRevision,
                        structureRevision: structureRevision,
                        detailRevision: detailRevision,
                        subtitleRevision: _subtitleRevision,
                        scrollController: _resultsScrollController,
                        physics: _resultsScrollPhysics,
                        topPadding: resultsTopInset,
                        isSelectionMode: _isSelectionMode,
                        selectedPaths: _selectedLibraryPaths,
                        onEnterSelectionMode: _enterSelectionMode,
                        onToggleSelection: _toggleLibrarySelection,
                        onTreeChanged: (tree) =>
                            _acceptSearchTree(selectionKey, tree),
                        searchIndex: _searchIndex,
                        onClearFilters: _clearFilters,
                        onEditSearch: _editSearch,
                      ),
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

  Widget _buildSuggestionsList({
    required ValueKey<String> key,
    required AppLanguageProvider i18n,
    required double topInset,
    required List<String> history,
    required List<String> voiceTerms,
    required List<String> tagTerms,
    required bool isLoading,
    required bool failed,
    required VoidCallback onRetry,
  }) => AppSearchSuggestionsView(
    scrollViewKey: key,
    scrollController: _suggestionsScrollController,
    topInset: topInset,
    draft: _draft,
    translate: i18n.tr,
    keyPrefix: 'library_search',
    history: history,
    voiceTerms: voiceTerms,
    tagTerms: tagTerms,
    onSubmitHistory: _onSubmitted,
    onToggleTerm: _toggleTerm,
    onClearHistory: () =>
        unawaited(clearSearchHistoryWithFeedback(context, online: false)),
    buildHistoryMenu: (item) =>
        buildSearchHistoryMenu(context, item, online: false),
    onMatchAllChanged: (value) => setState(() => _draft.setMatchAll(value)),
    onFiltersChanged: (value) => setState(() => _draft.filters = value),
    isLoading: isLoading,
    failed: failed,
    onRetry: onRetry,
  );

  Widget _buildRemoteSuggestions(RemoteMediaSource source, double topInset) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final (works, loading, error) = ref.watch(
      remoteLibraryControllerProvider.select(
        (controller) => (
          controller.worksFor(source.id),
          controller.isLoading(source.id),
          controller.errorFor(source.id),
        ),
      ),
    );
    final history = ref.watch(
      settingsStateProvider.select(
        (state) => state.value?.librarySearchHistory ?? const <String>[],
      ),
    );
    final provider = _remoteSuggestionsProvider(source.id);
    final suggestions = ref.watch(provider);
    final (voices: voiceTerms, tags: tagTerms) =
        suggestions.value ?? (voices: const <String>[], tags: const <String>[]);
    return _buildSuggestionsList(
      key: const ValueKey('remote_library_search_suggestions'),
      i18n: i18n,
      topInset: topInset,
      history: history,
      voiceTerms: voiceTerms,
      tagTerms: tagTerms,
      isLoading:
          (loading && works.isEmpty) ||
          (suggestions.isLoading && !suggestions.hasValue),
      failed:
          (error != null && works.isEmpty) ||
          (suggestions.hasError && !suggestions.hasValue),
      onRetry: () {
        if (suggestions.hasError) ref.invalidate(provider);
        if (error != null && works.isEmpty) {
          unawaited(
            ref.read(remoteLibraryControllerProvider).refreshSource(source.id),
          );
        }
      },
    );
  }

  Widget _buildRemoteSearchResults({
    required AsyncValue<RemoteLibraryProjection> results,
    required String query,
    required double topInset,
    required VoidCallback onRetry,
  }) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final hasActiveFilters = _draft.hasActiveFilters;
    if (!results.hasValue && !results.hasError) {
      return LibraryLoadingSkeleton(
        topInset: topInset,
        bottomInset: AppSearchPageScaffold.contentBottomInset(context),
      );
    }
    if (!results.hasValue) {
      return Center(
        child: Padding(
          padding: EdgeInsets.only(top: topInset),
          child: AppEmptyState(
            key: const ValueKey<String>('library_remote_search_error_state'),
            icon: Icons.cloud_off_rounded,
            title: i18n.tr('operation_failed_retry'),
            actionLabel: i18n.tr('retry'),
            actionIcon: Icons.refresh_rounded,
            onAction: onRetry,
          ),
        ),
      );
    }
    final filtered = results.requireValue.works;
    final displayMode = ref.watch(workLibraryDisplayModeProvider);
    final isGridMode = displayMode == WorkLibraryDisplayMode.grid;
    final language =
        ref.watch(appLanguageStateProvider).value?.language ?? i18n.language;
    final workNameDisplay = ref.watch(workNameDisplayProvider);
    final coverResolution = ref.watch(coverImageResolutionProvider);
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);

    Widget buildCard(RemoteLibraryWork work, {double? gridContentWidth}) =>
        RemoteWorkCardTile(
          work: work,
          displayMode: displayMode,
          gridContentWidth: gridContentWidth,
          isSelectionMode: _isSelectionMode,
          isSelected: _selectedRemoteWorkIds.contains(work.workId),
          onLongPress: () => _enterRemoteSelectionMode(work),
          onToggleSelect: () => _toggleRemoteSelection(work),
        );

    if (filtered.isEmpty) {
      return AppSearchEmptyResults(
        keyPrefix: 'library_search',
        topInset: topInset,
        bottomInset: AppSearchPageScaffold.resultsBottomInset(context),
        title: i18n.tr('no_search_results'),
        message: i18n.tr('search_try_another_term'),
        hasActiveFilters: hasActiveFilters,
        clearFiltersLabel: i18n.tr('clear_filters'),
        onClearFilters: _clearFilters,
        editSearchLabel: i18n.tr('edit_search'),
        onEditSearch: _editSearch,
      );
    }

    final highlightQuery = searchElementHighlight(query);
    return SearchHighlightScope(
      query: highlightQuery,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final metrics = ResponsiveLibraryCardGridMetrics.resolve(
            constraints.maxWidth,
            isGridMode: isGridMode,
          );
          return WorkCardThemeScope.provide(
            context,
            listTagLineMaxWidth: metrics.listTagLineMaxWidth,
            child: LibraryCardRenderScope(
              i18n: i18n,
              language: language,
              workNameDisplay: workNameDisplay,
              coverResolution: coverResolution,
              devicePixelRatio: devicePixelRatio,
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (_) {
                  ref.read(libraryCoverUiControllerProvider).viewportChanged();
                  return false;
                },
                child: CustomScrollView(
                  key: const ValueKey<String>(
                    'remote_library_search_results_all',
                  ),
                  controller: _resultsScrollController,
                  cacheExtent: 480,
                  physics: _resultsScrollPhysics,
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        LibraryLikeCardMetrics.listHorizontalPadding,
                        topInset,
                        LibraryLikeCardMetrics.listHorizontalPadding,
                        AppSearchPageScaffold.resultsBottomInset(context),
                      ),
                      sliver: buildResponsiveLibraryCardsSliver(
                        isGridMode: isGridMode,
                        metrics: metrics,
                        layoutKey: filtered,
                        itemCount: filtered.length,
                        itemBuilder: (_, index) => buildCard(
                          filtered[index],
                          gridContentWidth: metrics.gridContentWidth,
                        ),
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
  }

  Widget _buildSuggestions(
    LibraryFacade libraryFacade,
    int structureRevision,
    int detailRevision,
    double topInset,
  ) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    Future<AudioLibraryCategorySnapshot> loadSnapshot() =>
        libraryFacade.audioLibraryCategorySnapshot(
          isActive: () =>
              mounted &&
              _categorySnapshotStructureRevision == structureRevision &&
              _categorySnapshotDetailRevision == detailRevision,
        );
    if (_categorySnapshotFuture == null ||
        _categorySnapshotStructureRevision != structureRevision ||
        _categorySnapshotDetailRevision != detailRevision) {
      _categorySnapshotStructureRevision = structureRevision;
      _categorySnapshotDetailRevision = detailRevision;
      _categorySnapshotFuture = loadSnapshot();
    }
    final cached = libraryFacade.categorySnapshot;
    return FutureBuilder<AudioLibraryCategorySnapshot>(
      future: _categorySnapshotFuture,
      initialData:
          cached?.structureRevision == structureRevision &&
              cached?.detailRevision == detailRevision
          ? cached
          : null,
      builder: (context, state) => Consumer(
        builder: (context, ref, _) => _buildSuggestionsList(
          key: const ValueKey('library_search_suggestions'),
          i18n: i18n,
          topInset: topInset,
          history: ref.watch(
            settingsStateProvider.select(
              (state) => state.value?.librarySearchHistory ?? const <String>[],
            ),
          ),
          voiceTerms: state.data?.voiceActorTerms ?? const [],
          tagTerms: state.data?.tagTerms ?? const [],
          isLoading:
              state.connectionState == ConnectionState.waiting &&
              state.data == null,
          failed: state.hasError,
          onRetry: () => setState(() {
            _categorySnapshotFuture = loadSnapshot();
          }),
        ),
      ),
    );
  }

  Widget _buildSelectionHeader(AppLanguageProvider i18n) {
    final pinnedLibraryPaths = ref
        .watch(
          settingsStateProvider.select(
            (state) => state.value?.pinnedLibraryPaths ?? const <String>[],
          ),
        )
        .toSet();
    final selectionTree = ref.watch(undoableRemovalStateProvider).filterVisible(
      _currentSearchTree,
      (node) => libraryRemovalKey(node.path),
    );
    final selectableNodes = selectionTree
        .where(isSelectableLibraryNode)
        .toList(growable: false);
    final selectedSelections = selectedLibraryNodeSelections(
      selectionTree,
      _selectedLibraryPaths,
    );
    final allSelected =
        selectableNodes.isNotEmpty &&
        selectedSelections.length >= selectableNodes.length;
    return LibraryBatchSelectionHeader(
      keyPrefix: 'library_search',
      i18n: i18n,
      selectedCount: selectedSelections.length,
      allSelected: allSelected,
      onSelectAll: selectableNodes.isEmpty
          ? null
          : () => _selectAllSearchResults(selectableNodes),
      actions: libraryItemActions(
        context,
        ref,
        selectedSelections,
        pinned: (item) =>
            pinnedLibraryPaths.contains(PathMatcher.normalize(item.path)),
        exit: _exitSelectionMode,
      ),
      onExit: _exitSelectionMode,
    );
  }

  Widget _buildRemoteSelectionHeader(
    AppLanguageProvider i18n,
    RemoteMediaSource source,
    RemoteLibraryProjection projection,
  ) {
    final (works: visible, :indexById) = projection;
    final selectedIndices = [
      for (final id in _selectedRemoteWorkIds) ?indexById[id],
    ]..sort();
    final selectedWorks = [for (final index in selectedIndices) visible[index]];
    final allSelected =
        visible.isNotEmpty && selectedWorks.length >= visible.length;
    return LibraryBatchSelectionHeader(
      keyPrefix: 'library_search',
      i18n: i18n,
      selectedCount: selectedWorks.length,
      allSelected: allSelected,
      onSelectAll: visible.isEmpty
          ? null
          : () => _selectAllRemoteSearchResults(visible),
      actions: remoteItemActions(
        context,
        ref,
        selectedWorks,
        exit: _exitSelectionMode,
      ),
      onExit: _exitSelectionMode,
    );
  }
}

class _LibrarySearchResultsPhysics extends ClampingScrollPhysics {
  const _LibrarySearchResultsPhysics(this.takeHeaderShift, {super.parent});

  final double Function() takeHeaderShift;

  @override
  _LibrarySearchResultsPhysics applyTo(ScrollPhysics? ancestor) =>
      _LibrarySearchResultsPhysics(
        takeHeaderShift,
        parent: buildParent(ancestor),
      );

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    final shift = takeHeaderShift();
    if (shift != 0) {
      return (newPosition.pixels + shift).clamp(
        newPosition.minScrollExtent,
        newPosition.maxScrollExtent,
      );
    }
    return super.adjustPositionForNewDimensions(
      oldPosition: oldPosition,
      newPosition: newPosition,
      isScrolling: isScrolling,
      velocity: velocity,
    );
  }
}
