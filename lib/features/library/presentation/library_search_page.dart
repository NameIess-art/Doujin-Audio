import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show compute, setEquals;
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
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_search_page.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/sliver_masonry_grid.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/search_highlight.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../player/application/playback_subtitle_service.dart';
import '../../player/presentation/playback_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import '../application/library_facade.dart';
import '../domain/audio_library_category.dart';
import '../domain/library_node.dart';
import '../domain/remote_media_source.dart';
import 'audio_detail_sheet.dart' show showAudioDetailEditor;
import 'dlsite_metadata_batch_page.dart';
import 'library_providers.dart';
import 'library_search_all_results.dart';
import 'library_tab_ui_helpers.dart';
import 'library_view_models.dart';
import 'remote_library_work_detail.dart';
import 'remote_source_sheets.dart';

class LibrarySearchPage extends ConsumerStatefulWidget {
  const LibrarySearchPage({super.key, this.initialQuery = ''});

  final String initialQuery;

  @override
  ConsumerState<LibrarySearchPage> createState() => _LibrarySearchPageState();
}

typedef _SelectionTreeKey = (int, SearchFilters, int, int, int);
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
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final _draftQuery = ValueNotifier<String>('');
  final _suggestionSelection = ValueNotifier<_LibrarySuggestionSelection>(
    const _LibrarySuggestionSelection(),
  );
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
  SearchElements? _parsedDraftElements = emptySearchElements;
  String _canonicalDraftQuery = '';
  SearchElements? _parsedSubmittedElements;
  String? _submittedQuery;
  SearchFilters _filters = emptySearchFilters;
  bool _matchAll = true;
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
    final next = _LibrarySuggestionSelection(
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
    _searchIndex.invalidateSubtitleCache();
    if (!mounted) return;
    if (_submittedQuery != null && _filters.hasSubtitle != null) {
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

  _SelectionTreeKey _selectionKey(LibraryFacade library) => (
    _queryRevision,
    _filters,
    library.structureRevision,
    library.detailCacheService.revision,
    _filters.hasSubtitle == null ? 0 : _subtitleRevision,
  );

  List<LibraryNode> get _currentSearchTree {
    final selection = _searchSelection;
    if (_submittedQuery == null ||
        selection == null ||
        selection.$1 != _selectionKey(ref.read(libraryFacadeProvider))) {
      return const [];
    }
    return selection.$2;
  }

  void _acceptSearchTree(_SelectionTreeKey key, List<LibraryNode> tree) {
    if (_submittedQuery == null ||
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

  bool _handleHardwareKey(KeyEvent event) {
    if (!mounted ||
        !_isSelectionMode ||
        ModalRoute.of(context)?.isCurrent == false ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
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
      _queryRevision++;
      _searchSelection = null;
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
    _selectedLibraryPaths = const {};
    _selectedRemoteWorkIds = const {};
  }

  void _enterSelectionMode(LibraryNode node) {
    if (!isSelectableLibraryNode(node)) return;
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    setState(() {
      _isSelectionMode = true;
      _selectedRemoteWorkIds = const {};
      _selectedLibraryPaths = {selectionKeyForLibraryNode(node)};
    });
  }

  void _enterRemoteSelectionMode(RemoteLibraryWork work) {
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

  void _toggleSelectAllRemoteSearchResults(List<RemoteLibraryWork> visible) {
    if (visible.isEmpty) return;
    final ids = <String>[for (final w in visible) w.workId];
    final allSelected = ids.every(_selectedRemoteWorkIds.contains);
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    setState(() {
      _selectedRemoteWorkIds = allSelected ? const <String>{} : ids.toSet();
    });
  }

  void _toggleSelectAllSearchResults() {
    final selectableKeys = <String>[
      for (final node in _currentSearchTree)
        if (isSelectableLibraryNode(node)) selectionKeyForLibraryNode(node),
    ];
    if (selectableKeys.isEmpty) return;
    final allSelected = selectableKeys.every(_selectedLibraryPaths.contains);
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    setState(() {
      _selectedLibraryPaths = allSelected
          ? const <String>{}
          : selectableKeys.toSet();
    });
  }

  void _clearFilters() {
    setState(() {
      _filters = emptySearchFilters;
      _queryRevision++;
      _clearSelection();
      if (_submittedQuery == '') {
        _submittedQuery = null;
        _parsedSubmittedElements = null;
        _searchSelection = null;
      }
    });
  }

  void _editSearch() {
    setState(() {
      _submittedQuery = null;
      _parsedSubmittedElements = null;
      _searchSelection = null;
      _clearSelection();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  List<LibraryBatchSelection> _currentSelections() =>
      selectedLibraryNodeSelections(_currentSearchTree, _selectedLibraryPaths);

  Future<void> _addCurrentSelectionsToPlaylist() async {
    final selections = _currentSelections();
    if (selections.isEmpty) return;
    await addLibraryBatchSelectionsToPlaylist(
      context: context,
      ref: ref,
      selections: selections,
      exitSelectionMode: _exitSelectionMode,
    );
  }

  Future<void> _completeCurrentSelectionsMetadata() async {
    final selections = _currentSelections();
    if (selections.isEmpty) return;
    await completeLibraryBatchSelectionsMetadata(
      context: context,
      ref: ref,
      selections: selections,
      exitSelectionMode: _exitSelectionMode,
    );
  }

  Future<void> _toggleCurrentSelectionsPinned() async {
    final selections = _currentSelections();
    if (selections.isEmpty) return;
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    final paths = selections
        .map((selection) => selection.path)
        .toList(growable: false);
    _exitSelectionMode();
    await saveSettingsWithFeedback(
      context,
      () =>
          ref.read(settingsRepositoryProvider).toggleLibraryPathsPinned(paths),
    );
  }

  Future<void> _removeCurrentSelections() async {
    final selections = _currentSelections();
    if (selections.isEmpty) return;
    await removeLibraryBatchSelections(
      context: context,
      ref: ref,
      selections: selections,
      exitSelectionMode: _exitSelectionMode,
    );
  }

  @override
  void dispose() {
    _controller.removeListener(_handleControllerChanged);
    _controller.dispose();
    _focusNode.dispose();
    _draftQuery.dispose();
    _suggestionSelection.dispose();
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
    final current = _submittedQuery == null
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
    final libraryFacade = ref.read(libraryFacadeProvider);
    _observeSubtitleService(ref.watch(playbackSubtitleServiceProvider));
    ref.watch(libraryListUiProvider.select((state) => state.structureRevision));
    ref.watch(libraryDetailRevisionProvider);
    final selectedRemoteSource = ref.watch(
      remoteLibraryControllerProvider.select((c) => c.selectedSource),
    );
    final isRemote = selectedRemoteSource != null;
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
    final query = _submittedQuery;
    final remoteProvider = selectedRemoteSource != null && query != null
        ? remoteLibrarySearchProjectionProvider((
            sourceId: selectedRemoteSource.id,
            query: query,
            filters: _filters,
          ))
        : null;
    final remoteResults = remoteProvider == null
        ? null
        : ref.watch(remoteProvider);
    final selectionKey = _selectionKey(libraryFacade);
    Widget scaffold = AppSearchPageScaffold<AudioLibraryCategoryType>(
      controller: _controller,
      focusNode: _focusNode,
      requestInitialFocus: widget.initialQuery.isEmpty,
      hintText: i18n.tr('search_audio_placeholder'),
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
                        filters: _filters,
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
    final isLoading =
        (loading && works.isEmpty) ||
        (suggestions.isLoading && !suggestions.hasValue);
    final failed =
        (error != null && works.isEmpty) ||
        (suggestions.hasError && !suggestions.hasValue);
    final (voices: voiceTerms, tags: tagTerms) =
        suggestions.value ?? (voices: const <String>[], tags: const <String>[]);

    return CustomScrollView(
      key: const ValueKey('remote_library_search_suggestions'),
      controller: _suggestionsScrollController,
      physics: const ClampingScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.only(
            top: topInset,
            bottom: AppSearchPageScaffold.contentBottomInset(context),
          ),
          sliver: SliverMainAxisGroup(
            slivers: [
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
                    onFiltersChanged: (value) =>
                        setState(() => _filters = value),
                  ),
                ),
              ),
              ValueListenableBuilder<_LibrarySuggestionSelection>(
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
                    bool metadata = false,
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
                        ? (item) => buildSearchHistoryMenu(
                            context,
                            item,
                            online: false,
                          )
                        : null,
                    emptyText: emptyText,
                    expandLabel: i18n.tr('expand'),
                    collapseLabel: i18n.tr('collapse'),
                    onClear: onClear,
                    clearLabel: i18n.tr('clear'),
                    isLoading: metadata && isLoading,
                    errorText: metadata && failed
                        ? i18n.tr('operation_failed_retry')
                        : null,
                    retryLabel: i18n.tr('retry'),
                    onRetry: metadata && failed
                        ? () {
                            if (suggestions.hasError) ref.invalidate(provider);
                            if (error != null && works.isEmpty) {
                              unawaited(
                                ref
                                    .read(remoteLibraryControllerProvider)
                                    .refreshSource(source.id),
                              );
                            }
                          }
                        : null,
                  );

                  return SliverMainAxisGroup(
                    slivers: [
                      section(
                        'library_search_history',
                        i18n.tr('search_history'),
                        history,
                        i18n.tr('search_history_empty'),
                        isHistory: true,
                        onClear: () => unawaited(
                          clearSearchHistoryWithFeedback(
                            context,
                            online: false,
                          ),
                        ),
                      ),
                      section(
                        'library_search_voices',
                        i18n.tr('library_category_voice_actors'),
                        voiceTerms,
                        i18n.tr('library_category_no_voice_actors'),
                        metadata: true,
                      ),
                      section(
                        'library_search_tags',
                        i18n.tr('library_category_tags'),
                        tagTerms,
                        i18n.tr('library_category_no_tags'),
                        metadata: true,
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildRemoteSearchResults({
    required AsyncValue<RemoteLibraryProjection> results,
    required String query,
    required double topInset,
    required VoidCallback onRetry,
  }) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final hasActiveFilters = _filters != emptySearchFilters;
    if (!results.hasValue) {
      return Center(
        child: Padding(
          padding: EdgeInsets.only(top: topInset),
          child: results.hasError
              ? OperationStatusBanner(
                  label: i18n.tr('operation_failed_retry'),
                  error: results.error,
                  onRetry: onRetry,
                )
              : const CircularProgressIndicator(),
        ),
      );
    }
    final filtered = results.requireValue.works;
    final displayMode = ref.watch(workLibraryDisplayModeProvider);
    final isGridMode = displayMode == WorkLibraryDisplayMode.grid;

    Widget buildCard(RemoteLibraryWork work) => RemoteWorkCardTile(
      work: work,
      displayMode: displayMode,
      isSelectionMode: _isSelectionMode,
      isSelected: _selectedRemoteWorkIds.contains(work.workId),
      onLongPress: () => _enterRemoteSelectionMode(work),
      onToggleSelect: () => _toggleRemoteSelection(work),
    );

    if (filtered.isEmpty) {
      return Center(
        child: Padding(
          padding: EdgeInsets.only(top: topInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppEmptyState(
                key: const ValueKey<String>('library_search_empty'),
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
                        'library_search_clear_filters_button',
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
                      'library_search_edit_search_button',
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

    final highlightQuery = searchElementHighlight(query);
    return SearchHighlightScope(
      query: highlightQuery,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final innerWidth = math.max(
            0.0,
            constraints.maxWidth -
                LibraryLikeCardMetrics.listHorizontalPadding * 2,
          );
          final columns = isGridMode
              ? responsiveLibraryGridColumnCount(innerWidth)
              : responsiveLibraryCardColumnCount(constraints.maxWidth);
          final rowCount = isGridMode || columns <= 1
              ? filtered.length
              : (filtered.length / columns).ceil();
          return CustomScrollView(
            key: const ValueKey<String>('remote_library_search_results_all'),
            controller: _resultsScrollController,
            cacheExtent: 320,
            physics: _resultsScrollPhysics,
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
                        layoutKey: filtered,
                        itemCount: filtered.length,
                        itemBuilder: (context, index) =>
                            buildCard(filtered[index]),
                      )
                    : SliverFixedExtentList.builder(
                        itemExtent: LibraryLikeCardMetrics.rootTileHeight,
                        itemCount: rowCount,
                        itemBuilder: (context, rowIndex) {
                          if (columns <= 1) {
                            return buildCard(filtered[rowIndex]);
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
                                      ? buildCard(filtered[start + col])
                                      : const SizedBox.shrink(),
                                ),
                              ],
                            ],
                          );
                        },
                      ),
              ),
            ],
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
        builder: (context, ref, _) {
          final history = ref.watch(
            settingsStateProvider.select(
              (state) => state.value?.librarySearchHistory ?? const <String>[],
            ),
          );
          return CustomScrollView(
            key: const ValueKey('library_search_suggestions'),
            controller: _suggestionsScrollController,
            physics: const ClampingScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.only(
                  top: topInset,
                  bottom: AppSearchPageScaffold.contentBottomInset(context),
                ),
                sliver: SliverMainAxisGroup(
                  slivers: [
                    SliverToBoxAdapter(
                      child: ValueListenableBuilder<String>(
                        valueListenable: _draftQuery,
                        builder: (context, draft, _) => AppSearchElementTabs(
                          draft: draft,
                          matchAll: _matchAll,
                          onSelected: (value) {
                            setState(() => _matchAll = value);
                            _syncSuggestionSelection(
                              allowDuringComposing: true,
                            );
                          },
                          translate: i18n.tr,
                          filters: _filters,
                          onFiltersChanged: (value) =>
                              setState(() => _filters = value),
                        ),
                      ),
                    ),
                    ValueListenableBuilder<_LibrarySuggestionSelection>(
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
                          bool metadata = false,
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
                              ? (item) => buildSearchHistoryMenu(
                                  context,
                                  item,
                                  online: false,
                                )
                              : null,
                          emptyText: emptyText,
                          expandLabel: i18n.tr('expand'),
                          collapseLabel: i18n.tr('collapse'),
                          onClear: onClear,
                          clearLabel: i18n.tr('clear'),
                          isLoading:
                              metadata &&
                              state.connectionState ==
                                  ConnectionState.waiting &&
                              state.data == null,
                          errorText: metadata && state.hasError
                              ? i18n.tr('operation_failed_retry')
                              : null,
                          retryLabel: i18n.tr('retry'),
                          onRetry: metadata && state.hasError
                              ? () => setState(() {
                                  _categorySnapshotFuture = loadSnapshot();
                                })
                              : null,
                        );

                        return SliverMainAxisGroup(
                          slivers: [
                            section(
                              'library_search_history',
                              i18n.tr('search_history'),
                              history,
                              i18n.tr('search_history_empty'),
                              isHistory: true,
                              onClear: () => unawaited(
                                clearSearchHistoryWithFeedback(
                                  context,
                                  online: false,
                                ),
                              ),
                            ),
                            section(
                              'library_search_voices',
                              i18n.tr('library_category_voice_actors'),
                              state.data?.voiceActorTerms ?? const [],
                              i18n.tr('library_category_no_voice_actors'),
                              metadata: true,
                            ),
                            section(
                              'library_search_tags',
                              i18n.tr('library_category_tags'),
                              state.data?.tagTerms ?? const [],
                              i18n.tr('library_category_no_tags'),
                              metadata: true,
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSelectionHeader(AppLanguageProvider i18n) {
    final coreReady = ref.watch(coreRuntimeReadyProvider);
    final pinnedLibraryPaths = ref
        .watch(
          settingsStateProvider.select(
            (state) => state.value?.pinnedLibraryPaths ?? const <String>[],
          ),
        )
        .toSet();
    final selectionTree = _currentSearchTree;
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
    final isAllPinned =
        _selectedLibraryPaths.isNotEmpty &&
        _selectedLibraryPaths.every(
          (path) => pinnedLibraryPaths.contains(PathMatcher.normalize(path)),
        );
    return LibraryBatchSelectionHeader(
      keyPrefix: 'library_search',
      i18n: i18n,
      selectedCount: selectedSelections.length,
      allSelected: allSelected,
      onToggleSelectAll: selectableNodes.isEmpty
          ? null
          : _toggleSelectAllSearchResults,
      onEditInfo: selectedSelections.length == 1
          ? () {
              final target = selectedSelections.single.target;
              _exitSelectionMode();
              unawaited(showAudioDetailEditor(context, ref, target));
            }
          : null,
      isPinned: isAllPinned,
      onAddToPlaylist: !coreReady || selectedSelections.isEmpty
          ? null
          : () => unawaited(_addCurrentSelectionsToPlaylist()),
      onCompleteMetadata: selectedSelections.isEmpty
          ? null
          : () => unawaited(_completeCurrentSelectionsMetadata()),
      onTogglePin: selectedSelections.isEmpty
          ? null
          : () => unawaited(_toggleCurrentSelectionsPinned()),
      onRemove: selectedSelections.isEmpty
          ? null
          : () => unawaited(_removeCurrentSelections()),
      onExit: _exitSelectionMode,
    );
  }

  Widget _buildRemoteSelectionHeader(
    AppLanguageProvider i18n,
    RemoteMediaSource source,
    RemoteLibraryProjection projection,
  ) {
    final coreReady = ref.watch(coreRuntimeReadyProvider);
    final (works: visible, :indexById) = projection;
    final selectedIndices = [
      for (final id in _selectedRemoteWorkIds) ?indexById[id],
    ]..sort();
    final selectedWorks = [for (final index in selectedIndices) visible[index]];
    final allSelected =
        visible.isNotEmpty && selectedWorks.length >= visible.length;
    final isAllPinned =
        selectedWorks.isNotEmpty && selectedWorks.every((w) => w.isPinned);

    return LibraryBatchSelectionHeader(
      keyPrefix: 'library_search',
      i18n: i18n,
      selectedCount: selectedWorks.length,
      allSelected: allSelected,
      onToggleSelectAll: visible.isEmpty
          ? null
          : () => _toggleSelectAllRemoteSearchResults(visible),
      onEditInfo: selectedWorks.length == 1
          ? () {
              final work = selectedWorks.single;
              _exitSelectionMode();
              unawaited(openRemoteWorkDetailEditor(context, ref, work));
            }
          : null,
      isPinned: isAllPinned,
      onAddToPlaylist: !coreReady || selectedWorks.isEmpty
          ? null
          : () => unawaited(
              addRemoteBatchWorksToPlaylist(
                context: context,
                ref: ref,
                works: selectedWorks,
                exitSelectionMode: _exitSelectionMode,
              ),
            ),
      onCompleteMetadata: selectedWorks.isEmpty
          ? null
          : () {
              final ids = selectedWorks.map((w) => w.workId).toSet();
              _exitSelectionMode();
              unawaited(
                Navigator.of(context).push(
                  buildAppPageRoute<void>(
                    context: context,
                    child: DlsiteMetadataBatchPage(
                      remoteSourceId: source.id,
                      initialRemoteWorkIds: ids,
                      initialScope: DlsiteMetadataBatchScope.all,
                    ),
                  ),
                ),
              );
            },
      onTogglePin: selectedWorks.isEmpty
          ? null
          : () => unawaited(
              toggleRemoteBatchWorksPinned(
                context: context,
                ref: ref,
                sourceId: source.id,
                workIds: selectedWorks
                    .map((w) => w.workId)
                    .toList(growable: false),
                exitSelectionMode: _exitSelectionMode,
              ),
            ),
      onRemove: selectedWorks.isEmpty
          ? null
          : () => unawaited(
              stageRemoteBatchWorksRemoval(
                context: context,
                ref: ref,
                works: selectedWorks,
                exitSelectionMode: _exitSelectionMode,
              ),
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
      _LibrarySearchResultsPhysics(takeHeaderShift, parent: buildParent(ancestor));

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

@immutable
class _LibrarySuggestionSelection {
  const _LibrarySuggestionSelection({
    this.canonicalDraft = '',
    this.selectedLowerTerms = const <String>{},
  });

  final String canonicalDraft;
  final Set<String> selectedLowerTerms;

  @override
  bool operator ==(Object other) =>
      other is _LibrarySuggestionSelection &&
      other.canonicalDraft == canonicalDraft &&
      setEquals(other.selectedLowerTerms, selectedLowerTerms);

  @override
  int get hashCode =>
      Object.hash(canonicalDraft, Object.hashAllUnordered(selectedLowerTerms));
}
