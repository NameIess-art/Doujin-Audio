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
  DateTimeRange? _custom;
  bool _loading = false;
  bool _failed = false;
  int _generation = 0;
  late final _activity = ref.read(listeningActivityServiceProvider);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_checkMore);
    final activity = _activity;
    if (activity != null) unawaited(_load(reset: true));
  }

  @override
  void dispose() {
    _scroll.dispose();
    final activity = _activity;
    if (activity != null && (_filter != 0 || _expanded)) {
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
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _filter = index;
    await _load(reset: true);
  }

  bool _expanded = false;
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
        await _activity?.filterHistory(_range);
      } else {
        _expanded = true;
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
    final request = ++_historyOpenRequest;
    final origin = readAppRoute(context);
    bool canOpen() =>
        request == _historyOpenRequest && origin?.isCurrent != false;

    final provider = _historySourceProvider(entry);
    final source = await ref.read(provider.future);
    if (!mounted || !canOpen()) return;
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
            if (mounted) {
              showAppSnackBar(context, i18n.tr('operation_failed_retry'));
            }
            rethrow;
          }
        },
      ),
      message: i18n.tr('my_history_deleted'),
      batchMessage: (count) => i18n.tr('items_removed_count', {'count': count}),
      undoLabel: i18n.tr('undo'),
      failureMessage: i18n.tr('removal_failed'),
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
                        16,
                        top,
                        16,
                        safeBottom + 16,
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
                                  title: i18n.tr('my_no_history'),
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
                                      8,
                                      index == 0 ? 8 : AppSpacing.lg,
                                      8,
                                      6,
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.calendar_today_rounded,
                                          size: 16,
                                          color: theme.colorScheme.primary,
                                        ),
                                        const SizedBox(width: 8),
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
                  child: TopPageHeader(
                    collapseController: _scroll,
                    topCapsuleChild: Row(
                      children: [
                        const HeaderFloatingButton(
                          child: AppHeaderBackButton(),
                        ),
                        TopPageHeader.buttonGap,
                        Expanded(
                          child: HeaderTopCapsule(
                            title: i18n.tr('my_history'),
                            leading: const Icon(Icons.history_rounded),
                            loading: _loading || activity.isLoading,
                          ),
                        ),
                      ],
                    ),
                    titleWidget: _MyTabs(
                      labels: labels,
                      selected: _filter,
                      onSelect: _select,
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
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Column(
        children: [
          Text(time, style: timeStyle, maxLines: 1, softWrap: false),
          const SizedBox(height: 2),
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

class _HistoryWorkRow extends ConsumerStatefulWidget {
  const _HistoryWorkRow({
    required this.entry,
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
    final title =
        linked?.displayTitle(ref.watch(workNameDisplayProvider)) ??
        ref.watch(_historyWorkTitleProvider(displayTrack)).value ??
        i18n.tr('my_untitled_work');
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
    if (ref.watch(listeningActivityServiceProvider) == null) return row;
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
      openOnAndroidLongPress: true,
      buildEntries: _historyActions,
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
    );
  }
}
