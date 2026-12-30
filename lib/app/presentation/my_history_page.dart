part of 'my_page.dart';

typedef _HistorySource = ({MusicTrack? local, CollectionWork? linked});

final _historySourceProvider = FutureProvider.autoDispose
    .family<_HistorySource, ListeningHistoryEntry>((ref, entry) async {
      final track = entry.track;
      final paths = ref.watch(audioPathCoordinatorProvider);
      ref.watch(
        libraryStateProvider.select(
          (state) =>
              state.value?.structureRevision ?? paths.library.structureRevision,
        ),
      );
      final rj = entry.rjCode;
      final shouldCheckRemote = track.isRemoteSource || rj != null;
      if (shouldCheckRemote) {
        ref.watch(
          remoteLibraryControllerProvider.select((controller) {
            final match = controller.resolveHistoryWork(track, rj);
            if (match == null) return null;
            final available =
                !controller.isSourceOffline(match.sourceId) &&
                controller.workByUniqueKey(match.uniqueKey) != null;
            return (match, available);
          }),
        );
      }
      final local = await paths.localTrackForListeningWork(track, rjCode: rj);
      if (local != null || !ref.mounted) return (local: local, linked: null);

      CollectionWork? cachedRemote;
      if (shouldCheckRemote) {
        try {
          final remote = ref.read(remoteLibraryControllerProvider);
          await remote.initialize();
          if (!ref.mounted) return (local: null, linked: null);
          final match = remote.resolveHistoryWork(track, rj);
          if (match != null) {
            final available =
                !remote.isSourceOffline(match.sourceId) &&
                remote.workByUniqueKey(match.uniqueKey) != null;
            cachedRemote = CollectionWork.remote(match);
            if (available || rj == null) {
              return (local: null, linked: cachedRemote);
            }
          }
        } catch (error, stack) {
          AppLogService.warning(
            'history_remote_lookup_failed',
            error: error,
            stackTrace: stack,
          );
        }
      }
      if (!ref.mounted) return (local: null, linked: null);
      if (rj != null) {
        final online = ref.read(asmrLibraryControllerProvider);
        if (online != null) {
          try {
            await online.initializeForVisiblePage();
            if (!ref.mounted) return (local: null, linked: null);
            final work = await online.findWorkByRjCode(rj);
            if (work != null && work.rjCode == rj) {
              return (local: null, linked: CollectionWork.online(work));
            }
          } catch (error, stack) {
            AppLogService.warning(
              'history_online_lookup_failed',
              error: error,
              stackTrace: stack,
            );
          }
        }
      }
      if (track.isRemoteAsmr && track.remoteMetadata != null) {
        final saved = AsmrWork.fromJson(track.remoteMetadata!);
        if (rj == null || saved.rjCode == rj) {
          return (local: null, linked: CollectionWork.online(saved));
        }
      }
      return (local: null, linked: cachedRemote);
    });

Future<void> _openListeningWork(
  BuildContext context,
  WidgetRef ref,
  ListeningHistoryEntry entry,
  bool Function() canOpen,
) async {
  final provider = _historySourceProvider(entry);
  // Keep this lookup alive while resolving outside a mounted history row.
  final subscription = ref.listenManual(provider, (_, _) {});
  late final _HistorySource source;
  try {
    source = await ref.read(provider.future);
  } catch (error, stack) {
    AppLogService.error(
      'history_source_failed',
      error: error,
      stackTrace: stack,
    );
    if (context.mounted && canOpen()) {
      showAppSnackBar(
        context,
        ref.read(appLanguageProviderInstanceProvider).tr('my_load_failed'),
      );
    }
    return;
  } finally {
    subscription.close();
  }
  if (!context.mounted || !canOpen()) return;
  if (source.local case final local?) {
    await showAudioDetailSheet(
      context,
      ref.read(libraryFacadeProvider).audioDetailTargetForTrack(local),
    );
  } else if (source.linked case final linked?) {
    await openCollectionWork(context, ref, linked);
  } else {
    ref.invalidate(provider);
    showAppSnackBar(
      context,
      ref.read(appLanguageProviderInstanceProvider).tr('my_work_unavailable'),
    );
  }
}

final _historyTotals = FutureProvider.autoDispose
    .family<Map<String, int>, List<ListeningHistoryEntry>>((
      ref,
      history,
    ) async {
      final activity = ref.watch(listeningActivityServiceProvider);
      if (activity == null || history.isEmpty) return const {};
      return activity.loadWorkTotalMilliseconds(
        history.map((entry) => entry.workKey),
      );
    });

class MyHistoryPage extends ConsumerStatefulWidget {
  const MyHistoryPage({super.key});
  @override
  ConsumerState<MyHistoryPage> createState() => _MyHistoryPageState();
}

class _MyHistoryPageState extends ConsumerState<MyHistoryPage> {
  static int _activeInstanceGeneration = 0;

  final _scroll = WindowsSmoothScrollController();
  late final int _instanceGeneration = ++_activeInstanceGeneration;
  int _historyOpenRequest = 0;
  int _filter = 0;
  final _search = TextEditingController();
  Timer? _debounce;
  final _searchFocus = FocusNode();
  bool _searchExpanded = false;
  bool get _selecting => _selected.isNotEmpty;
  bool _deleting = false;
  final _selected = <String>{};

  void _onSearchFocusChanged() {
    if (!_searchFocus.hasFocus && _searchExpanded && mounted) {
      setState(() => _searchExpanded = false);
    }
  }

  void _toggleSelection(String key) {
    if (_deleting || _debounce?.isActive == true) return;
    _historyOpenRequest++;
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    setState(() {
      if (!_selected.add(key)) _selected.remove(key);
    });
  }

  void _exitSelection() {
    if (!_deleting) setState(_selected.clear);
  }

  bool _handleKey(KeyEvent event) => handleSelectionEscapeKey(
    event,
    mounted: mounted,
    isSelectionMode: _selecting,
    context: context,
    onExit: _exitSelection,
  );

  void _searchChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 180), () {
      unawaited(_load(reset: true));
    });
  }

  Future<void> _delete({required bool all}) async {
    final activity = _activity;
    if (activity == null || _deleting || (!all && _selected.isEmpty)) return;
    final keys = all ? null : Set.of(_selected);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final confirmed = await showConfirmActionDialog(
      context: context,
      title: i18n.tr(all ? 'my_clear_history' : 'my_delete_selected'),
      message: keys == null
          ? i18n.tr('my_clear_history_prompt')
          : i18n.tr('my_delete_selected_prompt', {'count': keys.length}),
      cancelLabel: i18n.tr('cancel'),
      confirmLabel: i18n.tr('my_history_delete'),
    );
    if (!mounted || !confirmed) return;
    setState(() => _deleting = true);
    try {
      await activity.removeHistoryEntries(keys);
      if (!mounted) return;
      _selected.clear();
      showAppSnackBar(context, i18n.tr('my_history_deleted'));
    } catch (error, stack) {
      AppLogService.error(
        'history_bulk_delete_failed',
        error: error,
        stackTrace: stack,
      );
      if (mounted) {
        showAppSnackBar(
          context,
          i18n.tr('removal_failed'),
          tone: AppFeedbackTone.destructive,
        );
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  DateTimeRange? _custom;
  bool _loading = false;
  bool _failed = false;
  int _generation = 0;
  late final _activity = ref.read(listeningDashboardServiceProvider);

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKey);
    _searchFocus.addListener(_onSearchFocusChanged);
    _scroll.addListener(() {
      if (!_resetting && _searchFocus.hasFocus) _searchFocus.unfocus();
      _checkMore();
    });
    final activity = _activity;
    if (activity != null) unawaited(_load(reset: true));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    HardwareKeyboard.instance.removeHandler(_handleKey);
    _searchFocus.dispose();
    _search.dispose();
    _scroll.dispose();
    final activity = _activity;
    if (activity != null && _generation > 1) {
      final disposedGeneration = _instanceGeneration;
      scheduleMicrotask(() {
        if (disposedGeneration != _activeInstanceGeneration) return;
        unawaited(
          activity.filterHistory(null).catchError((Object e, StackTrace stack) {
            AppLogService.error(
              'history_reset_failed',
              error: e,
              stackTrace: stack,
            );
          }),
        );
      });
    }
    super.dispose();
  }

  HistoryRange? get _range {
    final today = DateUtils.dateOnly(DateTime.now());
    DateTime day(int delta) => DateUtils.addDaysToDate(today, delta);
    return switch (_filter) {
      1 => (start: today, endExclusive: day(1)),
      2 => (start: day(-1), endExclusive: today),
      3 => (start: day(-6), endExclusive: day(1)),
      4 => (start: day(-29), endExclusive: day(1)),
      5 => (
        start: _custom!.start,
        endExclusive: DateUtils.addDaysToDate(_custom!.end, 1),
      ),
      _ => null,
    };
  }

  Future<void> _select(int index) async {
    if (index == 5) {
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      final today = DateUtils.dateOnly(DateTime.now());
      final dates = await showAppDateRangePickerDialog(
        context: context,
        firstDate: DateTime(1970),
        lastDate: today,
        initialRange: _custom,
        cancelLabel: i18n.tr('cancel'),
        confirmLabel: i18n.tr('confirm'),
      );
      if (!mounted || dates == null) return;
      _custom = dates;
    }
    _debounce?.cancel();
    _filter = index;
    await _load(reset: true);
  }

  bool _resetting = false;
  Future<void> _load({required bool reset}) async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _failed = false;
      _resetting = reset;
    });
    try {
      if (reset) {
        if (_scroll.hasClients) _scroll.jumpTo(0);
        _selected.clear();
        await _activity?.filterHistory(_range, keyword: _search.text);
      } else {
        await _activity?.loadMoreHistory();
      }
    } catch (e, stack) {
      AppLogService.error('history_load_failed', error: e, stackTrace: stack);
      if (mounted && generation == _generation) _failed = true;
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          if (!_failed) _resetting = false;
        });
      }
    }
  }

  void _checkMore() {
    if (!mounted ||
        _activity == null ||
        _loading ||
        _failed ||
        !_scroll.hasClients) {
      return;
    }
    final position = _scroll.position;
    if (position.hasContentDimensions &&
        position.extentAfter <= position.viewportDimension &&
        ref.read(listeningActivityProvider).value?.hasMoreHistory == true) {
      unawaited(_load(reset: false));
    }
  }

  Future<void> _openHistory(ListeningHistoryEntry entry) async {
    if (_selecting) {
      _toggleSelection(entry.workKey);
      return;
    }
    final request = ++_historyOpenRequest;
    final origin = readAppRoute(context);
    bool canOpen() =>
        !_selecting &&
        request == _historyOpenRequest &&
        origin?.isCurrent != false;

    await _openListeningWork(context, ref, entry, canOpen);
  }

  Future<void> _removeHistory(String workKey) async {
    final activity = ref.read(listeningActivityServiceProvider);
    if (activity == null) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    late final ListeningHistoryEntry removed;
    await showUndoableRemovalFeedback(
      context,
      service: ref.read(undoableRemovalServiceProvider),
      action: UndoableRemovalAction(
        key: UndoableRemovalKey('listening-history', workKey),
        prepare: () async {
          try {
            final entry = await activity.removeHistoryEntry(workKey);
            if (entry == null) return false;
            removed = entry;
            return true;
          } catch (error, stack) {
            AppLogService.error(
              'my_history_delete_failed',
              error: error,
              stackTrace: stack,
            );
            return false;
          }
        },
        // The deletion is durable already. Keep the original entry for Undo.
        commit: () {},
        undo: () async {
          try {
            await activity.restoreHistoryEntry(removed);
          } catch (error, stack) {
            AppLogService.error(
              'my_history_restore_failed',
              error: error,
              stackTrace: stack,
            );
            rethrow;
          }
        },
      ),
      message: i18n.tr('my_history_deleted'),
      batchMessage: (count) => i18n.tr('items_removed_count', {'count': count}),
      undoLabel: i18n.tr('undo'),
      failureMessage: i18n.tr('removal_failed'),
      undoFailureMessage: i18n.tr('operation_failed_retry'),
    );
  }

  Object? _timelineWidthCacheKey;
  double _cachedTimelineWidth = 0;
  bool _checkMoreQueued = false;

  void _scheduleCheckMore() {
    if (_checkMoreQueued) return;
    _checkMoreQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkMoreQueued = false;
      if (mounted) _checkMore();
    });
  }

  Widget _selectionHeader(
    AppLanguageProvider i18n,
    List<ListeningHistoryEntry> history,
  ) {
    return LibrarySelectionHeader(
      keyPrefix: 'history',
      icon: Icons.history_rounded,
      i18n: i18n,
      selectedCount: _selected.length,
      allSelected: history.every((entry) => _selected.contains(entry.workKey)),
      selectAllLabel: 'select_loaded_works',
      onSelectAll: _deleting
          ? null
          : () => setState(() {
              _selected.addAll(history.map((entry) => entry.workKey));
            }),
      onExit: _exitSelection,
      leading: ItemActionBar(
        prefix: 'history_',
        selectedCount: _selected.length,
        actions: resolveItemActions(
          i18n,
          {ItemAction.remove: _deleting ? null : () => _delete(all: false)},
          count: _selected.length,
          selecting: true,
          removeLabel: i18n.tr('my_delete_selected'),
        ),
      ),
    );
  }

  Widget _historyHeader(
    AppLanguageProvider i18n,
    List<String> labels,
    bool loading,
  ) {
    final enabled = !_deleting && _activity != null;
    final isClassic = AppDesignTokens.of(context).isClassicBarStyle;
    final clearAllButton = HeaderFloatingButton(
      child: IconButton(
        tooltip: i18n.tr('my_clear_history'),
        onPressed: enabled ? () => _delete(all: true) : null,
        icon: const Icon(Icons.delete_sweep_outlined),
      ),
    );
    final searchToggleButton = IconButton(
      tooltip: i18n.tr('my_history_search'),
      onPressed: enabled
          ? () {
              setState(() => _searchExpanded = !_searchExpanded);
              if (_searchExpanded) {
                _searchFocus.requestFocus();
              } else {
                _searchFocus.unfocus();
              }
            }
          : null,
      icon: Badge(
        isLabelVisible: _search.text.trim().isNotEmpty,
        child: Icon(
          _searchExpanded ? Icons.close_rounded : Icons.search_rounded,
        ),
      ),
    );
    return TopPageHeader(
      topCapsuleChild: Row(
        children: [
          const HeaderFloatingButton(child: AppHeaderBackButton()),
          TopPageHeader.buttonGap,
          Expanded(
            child: HeaderTopCapsule(
              title: i18n.tr('my_history'),
              leading: const Icon(Icons.history_rounded),
              loading: loading,
            ),
          ),
          if (!isClassic) ...[TopPageHeader.buttonGap, clearAllButton],
        ],
      ),
      titleWidget: _searchExpanded
          ? TextFieldTapRegion(
              onTapOutside: (_) => _searchFocus.unfocus(),
              child: AppSearchCapsule(
                controller: _search,
                focusNode: _searchFocus,
                hintText: i18n.tr('my_history_search'),
                onChanged: (_) => _searchChanged(),
                suffixIcon: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _search,
                  builder: (_, value, _) => value.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          style: appCompactIconButtonStyle(
                            size: isClassic
                                ? 34
                                : AppPageHeaderMetrics.buttonSize,
                            iconSize: AppControlMetrics.buttonIconSize,
                            shape: isClassic
                                ? const RoundedRectangleBorder(
                                    borderRadius: AppRadius.borderSmall,
                                  )
                                : HeaderFloatingButton.highlightShape,
                            foregroundColor: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                          tooltip: i18n.tr('clear'),
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () {
                            _search.clear();
                            _searchChanged();
                            _searchFocus.requestFocus();
                          },
                        ),
                ),
              ),
            )
          : _MyTabs(labels: labels, selected: _filter, onSelect: _select),
      trailing: isClassic
          ? Row(
              mainAxisSize: MainAxisSize.min,
              spacing: AppPageHeaderMetrics.classicButtonSpacing,
              children: [
                // Keep the close button in the same EditableText tap region so
                // tapping it does not trigger onTapOutside on pointer down and
                // immediately reopen the search bar on pointer up.
                TextFieldTapRegion(
                  child: HeaderFloatingButton(child: searchToggleButton),
                ),
                clearAllButton,
              ],
            )
          : (_searchExpanded ? null : searchToggleButton),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appLanguageProviderInstanceProvider);
    final localizations = MaterialLocalizations.of(context);
    final theme = Theme.of(context);

    ref.watch(appLanguageStateProvider);
    final activity = ref.watch(
      listeningActivityProvider.select(
        (state) => (
          history: state.value?.history,
          hasError: state.hasError,
          isLoading: state.isLoading,
        ),
      ),
    );
    final history = _resetting
        ? const <ListeningHistoryEntry>[]
        : activity.history ?? const <ListeningHistoryEntry>[];
    final totals = ref.watch(_historyTotals(history)).value;
    final top = AppPageHeaderMetrics.contentTopInset(
      context,
      contentHeight: AppPageHeaderMetrics.expandedContentHeight,
    );
    _scheduleCheckMore();
    DateTime? playedAt(int index) => history[index].lastPlayedAt?.toLocal();
    final timeStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    var timelineWidth = 0.0;
    if (history.any((entry) => entry.lastPlayedAt != null)) {
      final sampleZero = localizations.formatTimeOfDay(
        const TimeOfDay(hour: 0, minute: 0),
        alwaysUse24HourFormat: true,
      );
      final sampleWide = localizations.formatTimeOfDay(
        const TimeOfDay(hour: 23, minute: 58),
        alwaysUse24HourFormat: true,
      );
      final textDirection = Directionality.of(context);
      final textScaler = MediaQuery.textScalerOf(context);
      final locale = Localizations.localeOf(context);
      final cacheKey = (
        sampleZero,
        sampleWide,
        timeStyle,
        textDirection,
        textScaler,
        locale,
      );
      if (_timelineWidthCacheKey != cacheKey) {
        double measure(String text) {
          final painter = TextPainter(
            text: TextSpan(text: text, style: timeStyle),
            textDirection: textDirection,
            textScaler: textScaler,
            locale: locale,
          )..layout();
          final width = painter.width;
          painter.dispose();
          return width;
        }

        _cachedTimelineWidth =
            math.max(measure(sampleZero), measure(sampleWide)).ceilToDouble() +
            16;
        _timelineWidthCacheKey = cacheKey;
      }
      timelineWidth = _cachedTimelineWidth;
    }

    final labels = [
      for (final key in [
        'work_status_all',
        'my_today',
        'my_yesterday',
        'my_week',
        'my_month',
        'my_custom',
      ])
        i18n.tr(key),
    ];
    if (_custom case final range?) {
      labels[5] =
          '${localizations.formatShortDate(range.start)} – ${localizations.formatShortDate(range.end)}';
    }
    final safeBottom = math.max(
      MediaQuery.paddingOf(context).bottom,
      MobileOverlayInset.of(context),
    );
    return Scaffold(
      body: SafeArea(
        top: false,
        bottom: false,
        child: ScrollActivityGate(
          deferVisualUpdates: true,
          child: PageHeaderInset(
            topInset: top,
            child: Stack(
              children: [
                Positioned.fill(
                  child: AppDeferredFade(
                    key: ValueKey((_filter, _custom)),
                    visible: true,
                    animateInitial: true,
                    child: ListView.builder(
                      controller: _scroll,
                      addAutomaticKeepAlives: false,
                      padding: EdgeInsets.fromLTRB(
                        AppSpacing.md,
                        top,
                        AppSpacing.md,
                        safeBottom + AppSpacing.md,
                      ),
                      itemCount: history.length + 1,
                      itemBuilder: (context, index) {
                        if (index == history.length) {
                          if (_failed || activity.hasError) {
                            return AppEmptyState(
                              icon: Icons.error_outline_rounded,
                              title: i18n.tr('my_load_failed'),
                              actionIcon: Icons.refresh_rounded,
                              actionLabel: i18n.tr('my_retry'),
                              onAction: () =>
                                  _load(reset: _resetting || activity.hasError),
                            );
                          }
                          if (_loading || activity.isLoading) {
                            if (history.isNotEmpty) {
                              return const SizedBox.shrink();
                            }
                            return Center(
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: AppDesignTokens.of(
                                    context,
                                  ).readableContentMaxWidth,
                                ),
                                child: ShimmerLoader(
                                  child: Column(
                                    spacing: 8,
                                    children: [
                                      for (var i = 0; i < 6; i++)
                                        ShimmerContainer(
                                          height: _HistoryWorkRow.layoutHeight(
                                            context,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }
                          return history.isEmpty
                              ? AppEmptyState(
                                  icon: Icons.history_rounded,
                                  title: i18n.tr(
                                    _search.text.trim().isEmpty
                                        ? 'my_no_history'
                                        : 'no_results_found',
                                  ),
                                )
                              : const SizedBox.shrink();
                        }
                        final entry = history[index];
                        return Center(
                          key: ValueKey('history-${entry.workKey}'),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: AppDesignTokens.of(
                                context,
                              ).readableContentMaxWidth,
                            ),
                            child: Column(
                              children: [
                                if (playedAt(index) case final date?
                                    when index == 0 ||
                                        !DateUtils.isSameDay(
                                          playedAt(index - 1),
                                          date,
                                        ))
                                  Padding(
                                    padding: EdgeInsets.fromLTRB(
                                      AppSpacing.xs,
                                      index == 0
                                          ? AppSpacing.xs
                                          : AppSpacing.lg,
                                      AppSpacing.xs,
                                      AppSpacing.tight,
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.calendar_today_rounded,
                                          size: 16,
                                          color: theme.colorScheme.primary,
                                        ),
                                        const SizedBox(width: AppSpacing.xs),
                                        Expanded(
                                          child: Text(
                                            localizations.formatShortDate(date),
                                            semanticsLabel: localizations
                                                .formatFullDate(date),
                                            style: theme.textTheme.titleSmall,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                RepaintBoundary(
                                  key: ValueKey(entry.workKey),
                                  child: Stack(
                                    children: [
                                      if (playedAt(index) case final date?)
                                        PositionedDirectional(
                                          start: 0,
                                          top: 0,
                                          bottom: 0,
                                          width: timelineWidth,
                                          child: _HistoryTimelineMarker(
                                            key: ValueKey(
                                              'my-history-time-${entry.workKey}',
                                            ),
                                            time: localizations.formatTimeOfDay(
                                              TimeOfDay.fromDateTime(date),
                                              alwaysUse24HourFormat: true,
                                            ),
                                            timeStyle: timeStyle,
                                            connectToNext:
                                                index + 1 < history.length &&
                                                DateUtils.isSameDay(
                                                  date,
                                                  playedAt(index + 1),
                                                ),
                                          ),
                                        ),
                                      Padding(
                                        padding: EdgeInsetsDirectional.only(
                                          start: timelineWidth,
                                        ),
                                        child: _HistoryWorkRow(
                                          entry: entry,
                                          milliseconds: totals?[entry.workKey],
                                          selected: _selecting
                                              ? _selected.contains(
                                                  entry.workKey,
                                                )
                                              : null,
                                          onSelect: _toggleSelection,
                                          onOpen: _openHistory,
                                          onRemove: _removeHistory,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: PopScope(
                    canPop: !_selecting,
                    onPopInvokedWithResult: (didPop, _) {
                      if (!didPop && _selecting) _exitSelection();
                    },
                    child: _selecting
                        ? _selectionHeader(i18n, history)
                        : _historyHeader(
                            i18n,
                            labels,
                            _loading || activity.isLoading,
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

class _HistoryTimelineMarker extends StatelessWidget {
  const _HistoryTimelineMarker({
    super.key,
    required this.time,
    required this.timeStyle,
    required this.connectToNext,
  });

  final String time;
  final TextStyle? timeStyle;
  final bool connectToNext;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
      child: Column(
        children: [
          Text(time, style: timeStyle, maxLines: 1, softWrap: false),
          const SizedBox(height: AppSpacing.micro),
          SizedBox.square(
            dimension: 8,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.primary,
                shape: BoxShape.circle,
              ),
            ),
          ),
          if (connectToNext)
            Expanded(
              child: SizedBox(
                width: 2,
                child: ColoredBox(color: colors.outlineVariant),
              ),
            ),
        ],
      ),
    );
  }
}

final _historyWorkTitleProvider = FutureProvider.autoDispose
    .family<String?, MusicTrack>((ref, track) async {
      final display = ref.watch(workNameDisplayProvider);
      final paths = ref.read(audioPathCoordinatorProvider);
      if (track.isRemoteMedia) {
        return paths.workTitleForTrack(track, display: display);
      }
      final target = paths.library.audioDetailTargetForTrack(track);
      final detail = display == WorkNameDisplay.workTitle
          ? await ref.watch(libraryDetailForTargetProvider(target).future)
          : null;
      return paths.workTitleForTrack(
        track,
        display: display,
        target: target,
        workTitle: detail?.workTitle,
      );
    });

String _watchHistoryEntryTitle(
  WidgetRef ref,
  ListeningHistoryEntry entry,
  AppLanguageProvider i18n, {
  _HistorySource? source,
}) {
  final resolvedSource =
      source ?? ref.watch(_historySourceProvider(entry)).value;
  final display = ref.watch(workNameDisplayProvider);
  final linkedTitle = resolvedSource?.linked?.displayTitle(display).trim();
  if (linkedTitle != null && linkedTitle.isNotEmpty) return linkedTitle;
  final track = resolvedSource?.local ?? entry.track;
  final resolved =
      (track.path.isEmpty
          ? null
          : ref.watch(_historyWorkTitleProvider(track)).value) ??
      ref
          .read(audioPathCoordinatorProvider)
          .workTitleForTrack(track, display: display);
  final title = resolved.trim();
  return title.isEmpty ? i18n.tr('my_untitled_work') : title;
}

class _HistoryWorkRow extends ConsumerStatefulWidget {
  const _HistoryWorkRow({
    required this.entry,
    required this.milliseconds,
    required this.selected,
    required this.onSelect,
    required this.onOpen,
    required this.onRemove,
  });

  static const double _minHeight = 52;
  static const double _coverWidth = 48;
  static const double coverHeight = 36;

  static double layoutHeight(BuildContext context) => FileTreeRow.layoutHeight(
    context,
    minHeight: _minHeight,
    titleMaxLines: 2,
  );
  static double coverInset(double rowHeight) => (rowHeight - coverHeight) / 2;

  final ListeningHistoryEntry entry;
  final int? milliseconds;
  final bool? selected;
  final ValueChanged<String> onSelect;
  final Future<void> Function(ListeningHistoryEntry entry) onOpen;
  final Future<void> Function(String workKey) onRemove;

  @override
  ConsumerState<_HistoryWorkRow> createState() => _HistoryWorkRowState();
}

class _HistoryWorkRowState extends ConsumerState<_HistoryWorkRow> {
  Future<String?>? _coverFuture;
  Object? _coverFutureKey;

  Future<String?> _resolveCoverFuture(
    BuildContext context,
    String? initialPath,
    MusicTrack track,
  ) {
    final key = (
      widget.entry.workKey,
      track.path,
      track.manualCoverPath,
      track.coverCachePath,
      track.remoteCoverUrl,
      initialPath,
    );
    final cached = _coverFuture;
    if (cached != null && _coverFutureKey == key) {
      return cached;
    }
    _coverFutureKey = key;
    return _coverFuture = ref
        .read(libraryCoverUiControllerProvider)
        .deferredPlaybackCover(track, context: context);
  }

  List<ItemCommand> _sourceActions(_HistorySource source) {
    if (source.local case final local?) {
      final target = ref
          .read(libraryFacadeProvider)
          .audioDetailTargetForTrack(local);
      return libraryItemActions(
        context,
        ref,
        [
          LibraryBatchSelection(
            path: target.targetPath,
            firstTrack: local,
            target: target,
            removalTarget: target.isLibraryRootFolder
                ? LibraryRemovalTarget.folder
                : LibraryRemovalTarget.track,
          ),
        ],
        pinned: (item) => ref
            .read(settingsRepositoryProvider)
            .pinnedLibraryPaths
            .contains(PathMatcher.normalize(item.path)),
      );
    }
    if (source.linked?.lan case final work?) {
      return remoteItemActions(context, ref, [work]);
    }
    if (source.linked?.online case final work?) {
      return asmrWorkActions(context, ref, work);
    }
    return const [];
  }

  Future<List<ItemCommand>> _historyActions() async {
    final entry = widget.entry;
    final displayTrack = entry.track;
    bool sameSource = false;
    final language = ref.read(appLanguageProviderInstanceProvider);
    List<ItemCommand> source;
    try {
      final resolved = await ref.read(_historySourceProvider(entry).future);
      if (!mounted) return const [];
      source = _sourceActions(resolved);
      final linked = resolved.linked;
      final metadata = displayTrack.remoteMetadata;
      sameSource =
          linked != null &&
          (displayTrack.isRemoteAsmr
              ? (linked.online != null && linked.online?.id == metadata?['id'])
              : (linked.lan != null &&
                    linked.lan?.uniqueKey == metadata?['workKey']));
    } catch (error, stack) {
      AppLogService.warning(
        'history_menu_source_failed',
        error: error,
        stackTrace: stack,
      );
      source = const [];
    }
    if (!mounted ||
        widget.entry.workKey != entry.workKey ||
        ModalRoute.of(context)?.isCurrent == false) {
      return const [];
    }
    // History removal must never invoke the source library's deletion command.
    return resolveItemActions(language, {
      for (final command in source)
        if (!command.destructive &&
            command.action != ItemAction.pin &&
            command.action != ItemAction.unpin)
          command.action: command.value,
      if (sameSource &&
          displayTrack.isSingle &&
          displayTrack.isRemoteMedia &&
          source.any((command) => command.action == ItemAction.queue))
        ItemAction.queue: () =>
            addAudioToQueue(context, ref, () async => displayTrack),
      ItemAction.select: () => widget.onSelect(entry.workKey),
      ItemAction.remove: () => widget.onRemove(entry.workKey),
    }, removeLabel: language.tr('my_history_delete'));
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final source = ref.watch(_historySourceProvider(entry)).value;
    final linked = source?.linked;
    final displayTrack = source?.local ?? entry.track;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final title = _watchHistoryEntryTitle(ref, entry, i18n, source: source);
    final initialCoverPath = linked == null
        ? ref
              .read(libraryFacadeProvider)
              .resolvedPlaybackCoverPathForTrack(displayTrack)
        : null;
    final theme = Theme.of(context);
    final row = FileTreeRow(
      key: ValueKey('my-history-card-${entry.workKey}'),
      // Avoid starting hover animations for every row passing the mouse.
      lightweightInk: theme.platform == TargetPlatform.windows,
      title: title,
      minHeight: _HistoryWorkRow._minHeight,
      titleMaxLines: 2,
      horizontalPadding: _HistoryWorkRow.coverInset(
        _HistoryWorkRow.layoutHeight(context),
      ),
      onTap: () => widget.onOpen(entry),
      trailing: widget.selected == null && widget.milliseconds == null
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              spacing: AppSpacing.xs,
              children: [
                if (widget.milliseconds case final ms?)
                  Text(
                    compactListeningTime(
                      i18n,
                      ms / Duration.millisecondsPerMinute,
                    ),
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                if (widget.selected case final selected?)
                  Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    color: theme.colorScheme.primary,
                    size: 20,
                  ),
              ],
            ),
      leading: SizedBox(
        width: _HistoryWorkRow._coverWidth,
        height: _HistoryWorkRow.coverHeight,
        child: linked != null
            ? collectionCover(linked, _HistoryWorkRow._coverWidth)
            : CoverArtworkFrame(
                clipBehavior: Clip.hardEdge,
                showShadow: false,
                child: AsyncLocalCoverImage(
                  requestKey: (entry.workKey, displayTrack.path),
                  future: _resolveCoverFuture(
                    context,
                    initialCoverPath,
                    displayTrack,
                  ),
                  initialPath: initialCoverPath,
                  fit: BoxFit.cover,
                  browseThumbnail: true,
                  deferLoadDuringInteraction: true,
                  onImageError: (path) => ref
                      .read(libraryFacadeProvider)
                      .coverArtworkCacheService
                      .reportArtworkReadFailure(path),
                  fallbackBuilder: (_) => const CoverFallbackArtwork(
                    iconSize: _HistoryWorkRow.coverHeight,
                  ),
                  cacheWidth: coverThumbnailCacheWidth(
                    logicalWidth: _HistoryWorkRow._coverWidth,
                    devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
                    resolution: ref.watch(coverImageResolutionProvider),
                  ),
                ),
              ),
      ),
    );
    if (widget.selected != null ||
        ref.watch(listeningActivityServiceProvider) == null) {
      return row;
    }
    const shape = RoundedRectangleBorder(
      borderRadius: FileTreeRow.borderRadius,
    );
    final label = i18n.tr('my_history_delete');
    void remove() => unawaited(widget.onRemove(entry.workKey));

    // Rows blend into the page; only hover/press feedback marks the entry.
    final surface = theme.scaffoldBackgroundColor;
    return UnifiedContextMenuRegion(
      shape: shape,
      skipTraversal: true,
      buildEntries: _historyActions,
      child: GestureDetector(
        onLongPress: () => widget.onSelect(entry.workKey),
        child: theme.platform == TargetPlatform.android
            ? SwipeRevealCard(
                shape: shape,
                closedColor: surface,
                onRemove: remove,
                actionLabel: label,
                removeTooltip: label,
                child: row,
              )
            : Material(shape: shape, color: surface, child: row),
      ),
    );
  }
}
