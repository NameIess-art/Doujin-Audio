part of 'asmr_tab.dart';

class AsmrSearchPage extends ConsumerStatefulWidget {
  const AsmrSearchPage({
    super.key,
    this.initialCategory = AsmrCategoryType.collected,
    this.initialQuery = '',
  });

  final AsmrCategoryType initialCategory;
  final String initialQuery;

  @override
  ConsumerState<AsmrSearchPage> createState() => _AsmrSearchPageState();
}

class _AsmrSearchPageState extends ConsumerState<AsmrSearchPage>
    with _AsmrWorkSelectionMixin<AsmrSearchPage> {
  @override
  bool get _rebuildOnSelectionChange => true;
  final _draft = AppSearchDraftController();
  final Map<AsmrCategoryType, ScrollController> _scrollControllers = {
    for (final category in kAsmrSelectableCategories)
      category: WindowsSmoothScrollController(keepScrollOffset: false),
  };
  final _suggestionsScrollController = WindowsSmoothScrollController();
  late final ValueNotifier<int> _activeCategoryIndex;
  String get _query => _draft.submittedQuery ?? '';
  late final ValueNotifier<(AsmrSearchSuggestions?, Object?, bool)>
      _suggestions;
  late final Listenable _remoteSuggestionChanges;
  bool _showSearchPlaceholder = false;
  int _requestSerial = 0;
  bool _refreshPending = false;
  bool _ascending = false;

  void _applySearchOptions() => _searchController?.setSearchOptions(
    subtitleOnly: _draft.filters.hasSubtitle == true,
    ascending: _ascending,
  );
  ModalRoute<dynamic>? _route;
  bool _wasCurrent = true;
  late final String _refreshCommitKey =
      'asmr_search_refresh_${identityHashCode(this)}';
  late final String _suggestionsLoadKey =
      'asmr_search_suggestions_load_${identityHashCode(this)}';
  late final String _suggestionsCommitKey =
      'asmr_search_suggestions_${identityHashCode(this)}';
  late final AppLanguageProvider _languageProvider;
  AsmrLibraryController? _searchController;

  AsmrCategoryType get _category =>
      kAsmrSelectableCategories[_activeCategoryIndex.value];

  @override
  void initState() {
    super.initState();
    final initialIndex = kAsmrSelectableCategories.indexOf(
      widget.initialCategory,
    );
    _activeCategoryIndex = ValueNotifier<int>(
      initialIndex >= 0 ? initialIndex : 0,
    );
    _searchController = ref.read(asmrLibraryControllerProvider);
    _suggestions = ValueNotifier((
      _searchController?.searchSuggestions,
      _searchController?.searchSuggestionsError,
      _searchController?.isLoadingSearchSuggestions ?? false,
    ));
    _remoteSuggestionChanges = Listenable.merge([
      _draft.suggestionSelection,
      _suggestions,
    ]);
    _searchController?.addListener(_handleSuggestionsChanged);
    _searchController?.beginSearchSession();
    _languageProvider = ref.read(appLanguageProviderInstanceProvider);
    _languageProvider.addListener(_handleLanguageChanged);
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      UiInteractionCoordinator.instance.scheduleCommit(
        key: _suggestionsLoadKey,
        canRun: () => mounted && _route?.isCurrent != false && _query.isEmpty,
        commit: () => unawaited(_searchController?.ensureSearchSuggestions()),
      );
      if (widget.initialQuery.isNotEmpty) {
        unawaited(_onSubmitted(legacySearchElements(widget.initialQuery)));
      }
    });
  }

  void _handleLanguageChanged() {
    if (!mounted) return;
    _scheduleRefresh();
  }

  void _handleSuggestionsChanged() {
    // Catalog, playback, and account notifications do not affect these chips.
    final next = (
      _searchController?.searchSuggestions,
      _searchController?.searchSuggestionsError,
      _searchController?.isLoadingSearchSuggestions ?? false,
    );
    if (next == _suggestions.value) return;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _suggestionsCommitKey,
      structural: true,
      canRun: () => mounted && _route?.isCurrent != false && _query.isEmpty,
      // Coalesce cache restoration and network responses into the latest value.
      commit: () => _suggestions.value = (
        _searchController?.searchSuggestions,
        _searchController?.searchSuggestionsError,
        _searchController?.isLoadingSearchSuggestions ?? false,
      ),
    );
  }

  void _resetScroll() {
    final controller = _scrollControllers[_category]!;
    if (controller.hasClients) controller.jumpTo(0);
  }

  void _onChanged(String value) {
    final hadSubmitted = _draft.submittedQuery != null;
    UiInteractionCoordinator.instance.cancelCommit(_refreshCommitKey);
    _refreshPending = false;
    if (hadSubmitted) {
      _searchController?.setSearchQuery('', _category);
      _resetScroll();
    }
    final needsPageBuild = _draft.updateDraft(value);
    void clearTransient() {
      _requestSerial++;
      _showSearchPlaceholder = false;
      _clearSelection();
    }

    if (needsPageBuild) {
      setState(clearTransient);
    } else {
      clearTransient();
    }
  }

  void _editSearch() {
    UiInteractionCoordinator.instance.cancelCommit(_refreshCommitKey);
    _refreshPending = false;
    if (_draft.submittedQuery != null) {
      _searchController?.setSearchQuery('', _category);
      _resetScroll();
    }
    setState(() {
      _draft.clearSubmitted();
      _requestSerial++;
      _showSearchPlaceholder = false;
      _clearSelection();
    });
    _draft.requestFocusPostFrame(() => mounted, selectAll: true);
  }

  void _setDraft(String query) {
    _draft.setTextValue(query);
    _onChanged(query);
  }

  void _toggleSuggestion(String value) {
    final next = _draft.toggleElementText(value);
    if (next != null) _setDraft(next);
  }

  void _removeElement(String query) {
    if (query.isEmpty && !_draft.hasActiveFilters) {
      _setDraft('');
    } else {
      unawaited(_onSubmitted(query, recordHistory: false));
    }
  }

  Future<void> _onSubmitted(String value, {bool recordHistory = true}) async {
    final parsed = value == _draft.draftQuery.value
        ? _draft.parsedDraftElements
        : parseSearchElements(value);
    if (!AppSearchDraftController.canSubmitElements(parsed, _draft.filters)) {
      return;
    }
    final query = parsed == null ? '' : formatSearchElements(parsed);
    _applySearchOptions();
    final current = _searchController?.categoryViewState(
      _category,
      searchQuery: query,
      searchSession: true,
    );
    if (_draft.submittedQuery == query &&
        (_refreshPending ||
            current?.isLoading == true ||
            current?.isRefreshing == true)) {
      return;
    }
    _draft
      ..parsedDraftElements = parsed
      ..canonicalDraftQuery = query
      ..draftQuery.value = query
      ..setTextValue(query)
      ..syncSuggestionSelection(allowDuringComposing: true)
      ..submittedQuery = query
      ..parsedSubmittedElements = query.isEmpty ? null : parsed;
    _searchController?.setSearchQuery(query, _category);
    _resetScroll();
    setState(_clearSelection);
    FocusManager.instance.primaryFocus?.unfocus();
    _scheduleRefresh(showSearchPlaceholder: true);
    if (!recordHistory || query.isEmpty) return;
    try {
      await ref
          .read(settingsRepositoryProvider)
          .recordSearchQuery(query, online: true);
    } catch (error, stack) {
      AppLogService.warning(
        'asmr_search_history_save_failed',
        error: error,
        stackTrace: stack,
      );
      if (!mounted) return;
      showAppSnackBar(
        context,
        ref
            .read(appLanguageProviderInstanceProvider)
            .tr('operation_failed_retry'),
        tone: AppFeedbackTone.destructive,
      );
    }
  }

  void _clearFilters() {
    if (!_draft.hasActiveFilters) return;
    final reload =
        _draft.filters.hasSubtitle == true && _draft.submittedQuery != null;
    setState(() {
      _draft.clearFilters();
      if (_draft.submittedQuery == null) {
        _showSearchPlaceholder = false;
      }
      _clearSelection();
    });
    if (reload) {
      _applySearchOptions();
      _searchController?.setSearchQuery(_query, _category);
      _scheduleRefresh(showSearchPlaceholder: true);
    }
  }

  void _closeOrClear() => _draft.closeOrClear(context, () => _onChanged(''));

  void _selectCategory(AsmrCategoryType category) {
    if (_category == category) {
      if (!_canSortAsmrCategory(category)) return;
      setState(() => _ascending = !_ascending);
      if (_draft.submittedQuery != null) {
        _applySearchOptions();
        _searchController?.setSearchQuery(_query, category);
        _resetScroll();
        _scheduleRefresh(showSearchPlaceholder: true);
      }
      return;
    }
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    final outgoingScroll = _scrollControllers[_category]!;
    if (outgoingScroll.hasClients) outgoingScroll.jumpTo(outgoingScroll.offset);
    if (_isSelectionMode) setState(_clearSelection);
    final targetIndex = kAsmrSelectableCategories.indexOf(category);
    if (targetIndex >= 0) _activeCategoryIndex.value = targetIndex;
    if (_draft.submittedQuery != null) {
      _searchController?.setSearchQuery(_query, category);
      _scheduleRefresh(showSearchPlaceholder: true);
    }
  }

  List<AsmrWork> _selectedWorks() {
    final works = _selectedAsmrWorks(
      ref,
      category: _category,
      searchQuery: _query,
      searchSession: true,
      selectedWorkIds: _selectedWorkIds,
    );
    return !_draft.hasActiveFilters
        ? works
        : works
              .where((work) => work.matchesFilters(_draft.filters))
              .toList(growable: false);
  }

  void _scheduleRefresh({bool showSearchPlaceholder = false}) {
    if (_draft.submittedQuery == null) return;
    _requestSerial++;
    _refreshPending = true;
    if (showSearchPlaceholder) {
      final cached = ref
          .read(asmrLibraryControllerProvider)
          ?.categoryViewState(
            _category,
            searchQuery: _query,
            searchSession: true,
          );
      final pending = !(cached?.hasAttemptedLoad ?? false);
      if (_showSearchPlaceholder != pending) {
        setState(() => _showSearchPlaceholder = pending);
      }
    }
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _refreshCommitKey,
      commit: () {
        if (!mounted || _route?.isCurrent == false) return;
        ref
            .read(asmrLibraryControllerProvider)
            ?.setPageLanguage(_languageProvider.language);
        unawaited(_refresh(showSearchPlaceholder: showSearchPlaceholder));
      },
    );
  }

  Future<void> _refresh({
    bool showSearchPlaceholder = false,
    bool force = false,
  }) async {
    UiInteractionCoordinator.instance.cancelCommit(_refreshCommitKey);
    _refreshPending = false;
    final query = _draft.submittedQuery;
    if (query == null) return;
    final category = _category;
    final controller = ref.read(asmrLibraryControllerProvider);
    final cached = controller?.categoryViewState(
      category,
      searchQuery: query,
      searchSession: true,
    );
    final requestInProgress =
        cached?.isLoading == true || cached?.isRefreshing == true;
    if (requestInProgress && !showSearchPlaceholder) return;
    final requestSerial = ++_requestSerial;
    final pending =
        showSearchPlaceholder && !(cached?.hasAttemptedLoad ?? false);
    if (_showSearchPlaceholder != pending) {
      setState(() => _showSearchPlaceholder = pending);
    }
    final retryFailedQuery =
        cached?.hasAttemptedLoad == true && cached?.lastError != null;
    if (!requestInProgress &&
        !force &&
        !retryFailedQuery &&
        (cached?.hasAttemptedLoad ?? false)) {
      return;
    }
    if (controller == null) {
      if (mounted &&
          requestSerial == _requestSerial &&
          _showSearchPlaceholder) {
        setState(() => _showSearchPlaceholder = false);
      }
      return;
    }
    final language = ref.read(appLanguageProviderInstanceProvider).language;
    await controller.initialize(
      defaultLanguage: AsmrContentLanguage.fromAppLanguageName(language.name),
    );
    if (!mounted || requestSerial != _requestSerial) return;
    if (!force && UiInteractionCoordinator.instance.isInteracting) {
      _scheduleRefresh(showSearchPlaceholder: showSearchPlaceholder);
      return;
    }
    await UiOperationService.instance.run<void>(
      scope: UiOperationScope.asmrCategory(
        AsmrOperationKind.refresh,
        category.name,
      ),
      labelKey: 'loading_dot',
      task: (_) => !requestInProgress && (force || retryFailedQuery)
          ? controller.refreshCategory(
              category,
              searchQuery: query,
              searchSession: true,
            )
          : controller.ensureCategoryLoaded(
              category,
              searchQuery: query,
              searchSession: true,
            ),
    );
    if (!mounted || requestSerial != _requestSerial) return;
    if (_showSearchPlaceholder) {
      setState(() => _showSearchPlaceholder = false);
    }
  }

  Widget _buildSuggestions(
    AppLanguageProvider i18n,
    Color accent,
    double topInset,
    double bottomInset,
  ) {
    return Consumer(
      builder: (context, ref, _) {
        final history =
            ref.watch(
              settingsStateProvider.select(
                (state) => state.value?.asmrSearchHistory,
              ),
            ) ??
            ref.read(settingsRepositoryProvider).slice.state.asmrSearchHistory;
        return CustomScrollView(
          key: const ValueKey('asmr_search_suggestions'),
          controller: _suggestionsScrollController,
          slivers: [
            SliverToBoxAdapter(child: SizedBox(height: topInset)),
            SliverToBoxAdapter(
              child: ValueListenableBuilder<String>(
                valueListenable: _draft.draftQuery,
                builder: (context, draftQuery, _) => AppSearchElementTabs(
                  draft: draftQuery,
                  matchAll: _draft.matchAll,
                  onSelected: (value) =>
                      setState(() => _draft.setMatchAll(value)),
                  translate: i18n.tr,
                  filters: _draft.filters,
                  showListenStatus: false,
                  onFiltersChanged: (value) =>
                      setState(() => _draft.filters = value),
                ),
              ),
            ),
            ValueListenableBuilder<AppSearchSuggestionSelection>(
              valueListenable: _draft.suggestionSelection,
              builder: (context, selection, _) {
                final canonicalDraft = selection.canonicalDraft;
                return AppSearchSuggestionSection(
                  key: const ValueKey('asmr_search_history'),
                  title: i18n.tr('search_history'),
                  items: history,
                  onClear: () => unawaited(
                    clearSearchHistoryWithFeedback(context, online: true),
                  ),
                  clearLabel: i18n.tr('clear'),
                  isSelected: (item) => item == canonicalDraft,
                  onToggle: (item) => unawaited(_onSubmitted(item)),
                  buildItemMenu: (item) =>
                      buildSearchHistoryMenu(context, item, online: true),
                  emptyText: i18n.tr('search_history_empty'),
                  expandLabel: i18n.tr('expand'),
                  collapseLabel: i18n.tr('collapse'),
                  accentColor: accent,
                );
              },
            ),
            ListenableBuilder(
              listenable: _remoteSuggestionChanges,
              builder: (context, _) {
                final (suggestions, error, isLoadingSuggestions) =
                    _suggestions.value;
                final voiceActors = suggestions?.voiceActors ?? const [];
                final tags = suggestions?.tags ?? const [];
                final hasAnySuggestions =
                    voiceActors.isNotEmpty || tags.isNotEmpty;
                final errorText = error == null
                    ? null
                    : localizedAsmrCatalogErrorText(i18n, error);
                final selectedDraftElements =
                    _draft.suggestionSelection.value.selectedLowerTerms;
                bool isSuggestionSelected(String value) =>
                    selectedDraftElements.isNotEmpty &&
                    selectedDraftElements.contains(value.toLowerCase());
                void retrySuggestions() => unawaited(
                  _searchController?.ensureSearchSuggestions(force: true),
                );
                final theme = Theme.of(context);
                final cs = theme.colorScheme;
                final tokens = AppDesignTokens.of(context);
                final mergedErrorSliver = errorText == null
                    ? null
                    : SliverToBoxAdapter(
                        child: Padding(
                          key: const ValueKey<String>(
                            'asmr_search_suggestions_error',
                          ),
                          padding: const EdgeInsets.fromLTRB(
                            AppSpacing.md,
                            AppSpacing.sm,
                            AppSpacing.md,
                            AppSpacing.xxs,
                          ),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: cs.errorContainer.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(
                                tokens.radiusCard,
                              ),
                              border: Border.all(
                                color: cs.error.withValues(alpha: 0.25),
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.sm,
                                vertical: AppSpacing.xs,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.cloud_off_rounded,
                                    size: 18,
                                    color: cs.error,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      errorText,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(color: cs.onSurface),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  TextButton.icon(
                                    key: const ValueKey<String>(
                                      'asmr_search_suggestions_retry',
                                    ),
                                    style: appCompactTextButtonStyle(),
                                    onPressed: isLoadingSuggestions
                                        ? null
                                        : retrySuggestions,
                                    icon: const Icon(
                                      Icons.refresh_rounded,
                                      size: 16,
                                    ),
                                    label: Text(i18n.tr('retry')),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                if (mergedErrorSliver != null &&
                    !hasAnySuggestions &&
                    !isLoadingSuggestions) {
                  return mergedErrorSliver;
                }
                return SliverMainAxisGroup(
                  slivers: [
                    ?mergedErrorSliver,
                    AppSearchSuggestionSection(
                      key: const ValueKey('asmr_search_voice_actors'),
                      title: i18n.tr('search_hot_voice_actors'),
                      items: voiceActors,
                      voiceAvatars: _draft.voiceAvatars,
                      maxExpandedItems: AsmrSearchSuggestions.displayLimit,
                      isLoading: isLoadingSuggestions,
                      isSelected: isSuggestionSelected,
                      onToggle: _toggleSuggestion,
                      emptyText: i18n.tr('no_search_results'),
                      expandLabel: i18n.tr('expand'),
                      collapseLabel: i18n.tr('collapse'),
                      accentColor: accent,
                    ),
                    AppSearchSuggestionSection(
                      key: const ValueKey('asmr_search_tags'),
                      title: i18n.tr('search_hot_tags'),
                      items: tags,
                      maxExpandedItems: AsmrSearchSuggestions.displayLimit,
                      isLoading: isLoadingSuggestions,
                      isSelected: isSuggestionSelected,
                      onToggle: _toggleSuggestion,
                      emptyText: i18n.tr('no_search_results'),
                      expandLabel: i18n.tr('expand'),
                      collapseLabel: i18n.tr('collapse'),
                      accentColor: accent,
                    ),
                  ],
                );
              },
            ),
            SliverToBoxAdapter(child: SizedBox(height: bottomInset)),
          ],
        );
      },
    );
  }

  bool _handleHardwareKey(KeyEvent event) =>
      _handleSelectionEscapeKey(event, active: true);

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    UiInteractionCoordinator.instance.cancelCommit(_refreshCommitKey);
    UiInteractionCoordinator.instance.cancelCommit(_suggestionsLoadKey);
    UiInteractionCoordinator.instance.cancelCommit(_suggestionsCommitKey);
    _activeCategoryIndex.dispose();
    _selectionListenable.dispose();
    _suggestionsScrollController.dispose();
    _searchController?.removeListener(_handleSuggestionsChanged);
    _suggestions.dispose();
    _draft.dispose();
    _searchController?.endSearchSession();
    _languageProvider.removeListener(_handleLanguageChanged);
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final accent = Theme.of(context).colorScheme.primary;
    final categories = kAsmrSelectableCategories
        .map(
          (category) => AppSearchCategory<AsmrCategoryType>(
            value: category,
            label: _asmrCategoryLabel(i18n, category, ascending: _ascending),
          ),
        )
        .toList(growable: false);
    final topInset = AppSearchPageScaffold.controlsTopInset(context);
    final bottomInset = AppSearchPageScaffold.contentBottomInset(context);
    final resultsBottomInset = AppSearchPageScaffold.resultsBottomInset(
      context,
    );
    final loaded = _isSelectionMode
        ? ref.watch(asmrCategoryStateProvider((
            category: _category,
            searchQuery: _query,
            searchSession: true,
          )).select((state) => state.value?.works))
        : null;
    final visible = loaded == null
        ? const <AsmrWork>[]
        : !_draft.hasActiveFilters
        ? loaded
        : loaded
              .where((work) => work.matchesFilters(_draft.filters))
              .toList(growable: false);
    final resultsBody = _draft.submittedQuery == null
        ? null
        : AppFadeThroughIndexedStack.lazy(
            key: const ValueKey<String>('asmr_search_category_stack'),
            indexListenable: _activeCategoryIndex,
            itemCount: kAsmrSelectableCategories.length,
            contentRevision: (
              _query,
              _draft.filters,
              i18n.language,
              _showSearchPlaceholder,
              topInset,
              resultsBottomInset,
            ),
            itemBuilder: (context, index) {
              final category = kAsmrSelectableCategories[index];
              return _AsmrCategoryList(
                key: ValueKey<String>('asmr_search_${category.name}'),
                isActive: () => category == _category,
                isPageActive: () => _draft.submittedQuery != null,
                category: category,
                isLoadPending: category == _category && _showSearchPlaceholder,
                scrollController: _scrollControllers[category]!,
                searchQuery: _query,
                filters: _draft.filters,
                searchSession: true,
                topInset: topInset,
                bottomInset: resultsBottomInset,
                onRefresh: () => _refresh(force: true),
                onClearFilters: !_draft.hasActiveFilters
                    ? null
                    : _clearFilters,
                onEditSearch: _editSearch,
                onOpenAccount: () => unawaited(
                  _showAsmrAccountPanel(context, ref, preferRelogin: true),
                ),
                selectionListenable: _selectionListenable,
                onToggleSelection: _toggleWorkSelection,
              );
            },
          );
    final page = ValueListenableBuilder<int>(
      valueListenable: _activeCategoryIndex,
      child: resultsBody,
      builder: (context, _, resultsBody) {
        return AppSearchPageScaffold<AsmrCategoryType>(
          controller: _draft.textController,
          focusNode: _draft.focusNode,
          requestInitialFocus: widget.initialQuery.isEmpty,
          hintText: i18n.tr('asmr_search_hint'),
          onScrollMetricsChanged: ref
              .read(libraryCoverUiControllerProvider)
              .viewportChanged,
          categories: categories,
          selectedCategory: _category,
          onCategorySelected: _selectCategory,
          onChanged: _onChanged,
          onSubmitted: (value) => unawaited(_onSubmitted(value)),
          onCloseOrClear: _closeOrClear,
          committedElements: _draft.parsedSubmittedElements,
          onRemoveElement: _removeElement,
          translate: i18n.tr,
          accentColor: accent,
          showConfirmButton: _draft.submittedQuery == null,
          confirmLabel: i18n.tr('confirm'),
          onConfirm: _draft.canSubmitDraft
              ? () => unawaited(_onSubmitted(_draft.textController.text))
              : null,
          controlsOverlay: _isSelectionMode
              ? ValueListenableBuilder<({bool active, Set<String> ids})>(
                  valueListenable: _selectionListenable,
                  builder: (context, selection, _) {
                    final selectedWorks = selection.active
                        ? _selectedWorks()
                        : const <AsmrWork>[];
                    return _AsmrBatchSelectionHeader(
                      keyPrefix: 'asmr_search',
                      i18n: i18n,
                      selectedWorks: selectedWorks,
                      allSelected:
                          visible.isNotEmpty &&
                          selectedWorks.length == visible.length,
                      onSelectAll: () => _selectLoadedWorks(visible),
                      onPlaylistFinished: _onPlaylistFinished,
                      onExit: _exitSelectionMode,
                    );
                  },
                )
              : null,
          body: Builder(
            builder: (_) =>
                _buildSuggestions(i18n, accent, topInset, bottomInset),
          ),
          resultsBody: resultsBody,
        );
      },
    );
    return Builder(
      builder: (context) {
        _route = ModalRoute.of(context);
        final isCurrent = _route?.isCurrent != false;
        if (isCurrent && _draft.submittedQuery == null) {
          UiInteractionCoordinator.instance.scheduleCommitFrame();
        }
        final resumed = isCurrent && !_wasCurrent;
        _wasCurrent = isCurrent;
        if (isCurrent &&
            (_refreshPending || (resumed && _draft.submittedQuery != null))) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted ||
                _route?.isCurrent == false ||
                _draft.submittedQuery == null) {
              return;
            }
            // A search opened from a work detail can replace the active query.
            if (resumed) {
              _applySearchOptions();
              _searchController?.setSearchQuery(_query, _category);
            }
            final view = _searchController?.categoryViewState(
              _category,
              searchQuery: _query,
              searchSession: true,
            );
            if (_refreshPending ||
                (resumed && view?.hasAttemptedLoad == false)) {
              _scheduleRefresh(showSearchPlaceholder: true);
            }
          });
        }
        return PopScope<void>(
          canPop: !_isSelectionMode,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _isSelectionMode) {
              _exitSelectionMode();
            }
          },
          child: page,
        );
      },
    );
  }
}
