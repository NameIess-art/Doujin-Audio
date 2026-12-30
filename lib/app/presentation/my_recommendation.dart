part of 'my_page.dart';

class _Recommendation extends ConsumerStatefulWidget {
  const _Recommendation({required this.active});
  final bool active;

  @override
  ConsumerState<_Recommendation> createState() => _RecommendationState();
}

class _RecommendationState extends ConsumerState<_Recommendation>
    with AutomaticKeepAliveClientMixin {
  MyWork? _pick;
  PersonalWorkMode _mode = PersonalWorkMode.discover;
  final _previous = <(PersonalWorkMode, MyWork)>[];
  final _skipped = <String>{};
  bool _busy = false;
  int _seed = 0;
  AsmrRequestCancellationToken? _token;

  void _rememberPick() {
    final current = _pick;
    if (current == null) return;
    _previous.add((_mode, current));
    if (_previous.length > 20) _previous.removeAt(0);
  }

  void _skip() {
    final key = _pick!.key;
    _skipped.add(key);
    _previous.removeWhere((item) => item.$2.key == key);
    _pick = null;
    showAppSnackBar(
      context,
      ref.read(appLanguageProviderInstanceProvider).tr('my_skipped'),
    );
    unawaited(_choose());
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    if (widget.active) unawaited(_choose());
  }

  @override
  void didUpdateWidget(_Recommendation old) {
    super.didUpdateWidget(old);
    if (widget.active && _seed == 0) unawaited(_choose());
  }

  @override
  void dispose() {
    _token?.cancel();
    super.dispose();
  }

  Future<void> _choose() async {
    if (_busy) return;
    final token = _token = AsmrRequestCancellationToken();
    setState(() => _busy = true);
    final online = ref.read(asmrLibraryControllerProvider);
    final collections = ref.read(collectionControllerProvider);
    final activity = ref.read(listeningActivityServiceProvider);
    final seed = ++_seed;
    final previous = _pick?.key;
    try {
      var remote = const <AsmrWork>[];
      if (online != null && _mode == PersonalWorkMode.discover) {
        try {
          remote = await online.personalRecommendations('', seed, token);
        } catch (e, stack) {
          if (token.isCancelled) return;
          AppLogService.warning(
            'my_recommendations_offline',
            error: e,
            stackTrace: stack,
          );
        }
      }
      if (token.isCancelled) return;
      await collections?.settled;
      if (token.isCancelled) return;
      final favorites = _mode == PersonalWorkMode.saved && online != null
          ? online.worksFor(AsmrCategoryType.favorites)
          : const <AsmrWork>[];
      final candidates = <String, MyWork>{};
      for (final entry in [
        ...ref.read(_myWorksProvider).works,
        if (collections != null &&
            (_mode == PersonalWorkMode.saved ||
                _mode == PersonalWorkMode.replay))
          for (final group in collections.groups)
            for (final member in group.items)
              if (member.work.available && !member.work.isLocal)
                MyWork(member.work, review: member.work.online),
        for (final work in favorites)
          MyWork(CollectionWork.online(work), review: work),
        if (_mode == PersonalWorkMode.replay && online != null)
          for (final work in online.listeningHistory)
            MyWork(CollectionWork.online(work), review: work),
        for (final work in remote)
          MyWork(CollectionWork.online(work), review: work),
      ]) {
        if (_skipped.contains(entry.key) ||
            (_mode == PersonalWorkMode.local && !entry.work.isLocal)) {
          continue;
        }
        if (online?.allowsLocalInterests(
              entry.tags,
              entry.voices,
              entry.circle,
            ) ??
            true) {
          candidates.putIfAbsent(entry.key, () => entry);
        }
      }
      final totals = await activity?.loadWorkTotalMilliseconds(
        candidates.values.map((e) => e.listeningKey),
      );
      if (token.isCancelled) return;
      final seen = {
        if (totals != null)
          for (final e in totals.entries)
            if (e.value > 0) e.key,
        if (online != null)
          for (final w in online.listeningHistory)
            MyWork(CollectionWork.online(w)).listeningKey,
        for (final e
            in ref.read(listeningActivityProvider).value?.history ??
                const <ListeningHistoryEntry>[])
          e.workKey,
      };
      final collectedCodes = {
        for (final work in favorites)
          if (work.workCode.isNotEmpty) work.workCode.toUpperCase(),
        if (collections != null)
          for (final group in collections.groups)
            for (final member in group.items)
              if (member.work.code.isNotEmpty) member.work.code.toUpperCase(),
      };
      final next = pickPersonalWork(
        candidates.values,
        seen,
        (w) =>
            collectedCodes.contains(w.code.toUpperCase()) ||
            (w.online != null &&
                online?.isFavorite(w.online!.workKey) == true) ||
            (collections?.contains(w) ?? false),
        previous,
        math.Random(),
        [
          for (final source in _interestSources)
            ref.read(source).value ?? const <AsmrTagInterest>[],
        ],
        mode: _mode,
        skipped: _skipped,
      );
      if (next?.key != previous) _rememberPick();
      _pick = next;
    } catch (e, stack) {
      if (!token.isCancelled) {
        AppLogService.error('my_pick_failed', error: e, stackTrace: stack);
      }
    } finally {
      if (mounted && !token.isCancelled) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final i18n = ref.watch(appLanguageProviderInstanceProvider);
    final work = _pick?.work;
    final modes = {
      PersonalWorkMode.discover: (
        Icons.explore_outlined,
        i18n.tr('my_mode_discover'),
      ),
      PersonalWorkMode.local: (Icons.folder_outlined, i18n.tr('my_mode_local')),
      PersonalWorkMode.saved: (
        Icons.bookmark_outline,
        i18n.tr('my_mode_saved'),
      ),
      PersonalWorkMode.replay: (
        Icons.replay_rounded,
        i18n.tr('my_mode_replay'),
      ),
    };
    final content = Builder(
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          0,
          AppSpacing.md,
          AppSpacing.xs,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _MyModuleHeader(
              titleTopInset: AppSpacing.md,
              title: AppLoadingTitle(
                loading: _busy,
                child: Text(
                  i18n.tr('my_random'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              besideTitle: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: UnifiedPopupMenuButton<PersonalWorkMode>(
                      tooltip: modes[_mode]!.$2,
                      triggerBuilder: (context, open) {
                        final theme = Theme.of(context);
                        return AppPillButton.outlined(
                          key: const ValueKey('my-recommendation-mode-button'),
                          style: appCompactOutlinedButtonStyle(
                            context,
                            minHeight: AppControlMetrics.chipMinHeight,
                            padding: AppControlMetrics.chipPadding,
                            iconSize: AppControlMetrics.chipIconSize,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            side: BorderSide(
                              color: theme.colorScheme.outlineVariant
                                  .withValues(alpha: 0.7),
                            ),
                            foregroundColor: theme.colorScheme.onSurfaceVariant,
                            textStyle: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          onPressed: open,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  modes[_mode]!.$2,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: AppSpacing.xxs),
                              const Icon(
                                Icons.expand_more_rounded,
                                size: AppControlMetrics.chipIconSize,
                              ),
                            ],
                          ),
                        );
                      },
                      entries: [
                        for (final entry in modes.entries)
                          UnifiedMenuEntry.action(
                            value: entry.key,
                            icon: entry.value.$1,
                            label: entry.value.$2,
                          ),
                      ],
                      onSelected: (mode) {
                        if (mode == _mode) return;
                        _token?.cancel();
                        _busy = false;
                        _rememberPick();
                        _mode = mode;
                        _pick = null;
                        unawaited(_choose());
                      },
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xxs),
                  IconButton(
                    key: const ValueKey('my-recommendation-previous-button'),
                    style: appCompactIconButtonStyle(
                      size: AppControlMetrics.chipMinHeight,
                      iconSize: AppControlMetrics.buttonIconSize,
                    ),
                    tooltip: i18n.tr('my_previous_pick'),
                    onPressed: _busy || _previous.isEmpty
                        ? null
                        : () => setState(() {
                            final previous = _previous.removeLast();
                            _mode = previous.$1;
                            _pick = previous.$2;
                          }),
                    icon: const Icon(Icons.undo_rounded),
                  ),
                ],
              ),
              trailing: IconButton(
                style: appCompactIconButtonStyle(
                  size: 32,
                  iconSize: AppControlMetrics.buttonIconSize,
                ),
                tooltip: i18n.tr('my_refresh'),
                onPressed: _busy ? null : _choose,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ),
            Flexible(
              child: Center(
                child: work == null
                    ? (_busy
                          ? const _RecommendationBannerSkeleton(
                              key: ValueKey('my-banner-placeholder'),
                            )
                          : SizedBox(
                              key: const ValueKey('my-banner-placeholder'),
                              height: 144,
                              child: _MyEmptyState(i18n.tr('my_no_works')),
                            ))
                    : _BannerWork(
                        key: ValueKey(work.id),
                        work: work,
                        onSkip: _busy ? null : _skip,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
    return Card(
      clipBehavior: Clip.none,
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(
          AppDesignTokens.of(context).radiusCard,
        ),
        child: work == null
            ? content
            : _RecommendationBanner(work: work, child: content),
      ),
    );
  }
}

const _recommendationIconSize = 32.0;
const _recommendationActionIconSize = 24.0;

({double primary, double secondary, bool padded}) _recommendationButtonSizes(
  BuildContext context,
  double maxWidth,
) {
  final windows = Theme.of(context).platform == TargetPlatform.windows;
  if (maxWidth < (windows ? 240 : 312)) {
    return (
      primary: 40,
      secondary: ((maxWidth - 40) / 5).clamp(28.0, 36.0),
      padded: false,
    );
  }
  return (
    primary: windows ? 42 : 44,
    secondary: windows ? 36 : 40,
    padded: !windows,
  );
}

Widget _recommendationControls(
  BuildContext context,
  double maxWidth,
  List<Widget> buttons,
) {
  final sizes = _recommendationButtonSizes(context, maxWidth);
  final height = sizes.padded ? kMinInteractiveDimension : sizes.primary;
  final width = maxWidth >= height * 6 + AppSpacing.xxs
      ? height
      : math.min(sizes.secondary, math.max(0.0, maxWidth - height) / 5);
  return Row(
    children: [
      for (final (index, button) in buttons.indexed) ...[
        if (index == 3) const Spacer(),
        SizedBox(
          width: index == 1 ? height : width,
          height: height,
          child: Center(child: button),
        ),
      ],
    ],
  );
}

class _RecommendationBannerSkeleton extends StatelessWidget {
  const _RecommendationBannerSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final placeholderColor = isDark
        ? cs.surfaceContainerHigh
        : cs.surfaceContainerHighest;
    final tokens = AppDesignTokens.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    double lineHeight(
      TextStyle? style,
      double fallbackFontSize,
      double fallbackFactor,
    ) =>
        textScaler.scale(style?.fontSize ?? fallbackFontSize) *
        (style?.height ?? fallbackFactor);
    final titleLineHeight = lineHeight(theme.textTheme.titleMedium, 16, 1.5);
    final subtitleLineHeight = lineHeight(theme.textTheme.bodySmall, 12, 1.33);
    final timeLineHeight = lineHeight(theme.textTheme.labelSmall, 11, 1.45);

    Widget textLine({
      required double slotHeight,
      required double barHeight,
      required double widthFactor,
    }) => SizedBox(
      height: slotHeight,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: FractionallySizedBox(
          widthFactor: widthFactor,
          child: ShimmerContainer(
            height: barHeight,
            borderRadius: AppDesignTokens.of(context).radiusMicro,
          ),
        ),
      ),
    );

    Widget buildControls(double maxWidth) => IconTheme.merge(
      data: IconThemeData(
        color: placeholderColor,
        size: _recommendationIconSize,
      ),
      child: _recommendationControls(context, maxWidth, const [
        Icon(Icons.skip_previous_rounded),
        Icon(Icons.play_circle_fill_rounded),
        Icon(Icons.skip_next_rounded),
        Icon(Icons.not_interested_rounded, size: _recommendationActionIconSize),
        PlaylistIcon.add(size: _recommendationActionIconSize),
        Icon(Icons.star_border_rounded, size: _recommendationActionIconSize),
      ]),
    );

    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, box) {
          final compact = box.maxWidth < 440;
          final coverWidth = math.min(
            220.0,
            box.maxWidth * (compact ? .36 : .34),
          );
          final coverHeight = coverWidth / kStandardCoverAspectRatio;
          final controlsWidth = compact
              ? box.maxWidth
              : math.max(0.0, box.maxWidth - coverWidth - AppSpacing.sm);
          final controls = buildControls(controlsWidth);
          final skeletonContent = Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            0,
                            AppSpacing.xxs,
                            AppSpacing.tight,
                            AppSpacing.xxs,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              textLine(
                                slotHeight: titleLineHeight,
                                barHeight: 14,
                                widthFactor: 0.88,
                              ),
                              textLine(
                                slotHeight: titleLineHeight,
                                barHeight: 14,
                                widthFactor: 0.56,
                              ),
                            ],
                          ),
                        ),
                        textLine(
                          slotHeight: subtitleLineHeight,
                          barHeight: 11,
                          widthFactor: 0.52,
                        ),
                        SizedBox(
                          key: const ValueKey('my-banner-skeleton-progress'),
                          height: 12,
                          child: Stack(
                            clipBehavior: Clip.none,
                            alignment: AlignmentDirectional.centerStart,
                            children: [
                              ShimmerContainer(
                                key: const ValueKey(
                                  'my-banner-skeleton-progress-track',
                                ),
                                width: double.infinity,
                                height: 3,
                                borderRadius: AppDesignTokens.of(
                                  context,
                                ).radiusCapsule,
                              ),
                              const PositionedDirectional(
                                start: -6,
                                child: ShimmerContainer(
                                  key: ValueKey(
                                    'my-banner-skeleton-progress-thumb',
                                  ),
                                  width: 12,
                                  height: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: timeLineHeight),
                        if (!compact) controls,
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  SizedBox(
                    key: const ValueKey('my-banner-skeleton-cover'),
                    width: coverWidth,
                    height: coverHeight,
                    child: CoverArtworkFrame(
                      borderRadius: BorderRadius.circular(tokens.radiusSmall),
                      showShadow: false,
                      showBorder: true,
                      clipBehavior: Clip.hardEdge,
                      child: const ShimmerContainer(borderRadius: 0),
                    ),
                  ),
                ],
              ),
              if (compact) controls,
            ],
          );
          // Give ShimmerLoader 6px horizontal bleed inside the card padding so
          // the zero-progress thumb centered on the track start (matching
          // Slider(padding: EdgeInsets.zero)) is not clipped by ShaderMaskLayer.
          return SizedBox(
            width: box.maxWidth,
            child: OverflowBox(
              fit: OverflowBoxFit.deferToChild,
              minWidth: box.maxWidth + 2 * AppSpacing.tight,
              maxWidth: box.maxWidth + 2 * AppSpacing.tight,
              child: ShimmerLoader(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.tight,
                  ),
                  child: skeletonContent,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _RecommendationBanner extends ConsumerStatefulWidget {
  const _RecommendationBanner({required this.work, required this.child});

  final Widget child;

  final CollectionWork work;

  @override
  ConsumerState<_RecommendationBanner> createState() =>
      _RecommendationBannerState();
}

class _RecommendationBannerState extends ConsumerState<_RecommendationBanner> {
  Object? _request;
  late Future<String?> _cover;

  Future<String?> _resolveCover(List<String> urls) async {
    final ui = ref.read(libraryCoverUiControllerProvider);
    for (final url in urls) {
      if (url.isEmpty) continue;
      final path = await ui.deferredRemoteCover(url, context: context);
      if (!mounted) return null;
      if (path != null && path.isNotEmpty) return path;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final work = widget.work;
    final library = ref.watch(libraryFacadeProvider);
    final cache = library.coverArtworkCacheService;
    final urls = work.online?.browseCoverUrls ?? [?work.lan?.coverUrl];
    var scope = work.target?.targetPath ?? urls.firstOrNull ?? work.id;
    String? path = work.isLocal ? work.cover : null;
    for (final url in urls) {
      path = library.resolvedCoverPathForRemoteCover(url);
      if (path != null) {
        scope = url;
        break;
      }
    }
    final revision = ref.watch(
      coverGenerationProvider.select((_) => cache.revisionForScope(scope)),
    );
    final request = (scope, revision, path, work.online?.browseCoverUrls);
    if (_request != request) {
      _request = request;
      _cover = path != null || urls.isEmpty
          ? SynchronousFuture<String?>(path)
          : _resolveCover(urls);
    }
    return SessionDetailTheme(
      requestKey: request,
      coverPathFuture: _cover,
      initialCoverPath: path,
      coverRevision: (
        scope: scope,
        epoch: revision.epoch,
        revision: revision.revision,
      ),
      queueColorValue: null,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          SessionDetailBlurredCoverBackground(
            isDark: Theme.of(context).brightness == Brightness.dark,
            requestKey: request,
            coverPathFuture: _cover,
            initialCoverPath: path,
            isolateLayers: false,
            onImageError: cache.reportArtworkReadFailure,
          ),
          Material(type: MaterialType.transparency, child: widget.child),
        ],
      ),
    );
  }
}

class _BannerWork extends ConsumerStatefulWidget {
  const _BannerWork({super.key, required this.work, this.onSkip});
  final CollectionWork work;
  final VoidCallback? onSkip;
  @override
  ConsumerState<_BannerWork> createState() => _BannerWorkState();
}

class _BannerWorkState extends ConsumerState<_BannerWork> {
  List<MusicTrack> _tracks = const [];
  int _index = 0;
  bool _loading = false, _busy = false;
  @override
  void initState() {
    super.initState();
    _loading = true;
    unawaited(_prepare(widget.work));
  }

  Future<void> _prepare(CollectionWork work) async {
    try {
      final tracks = work.lan != null
          ? await ref
                .read(remoteLibraryControllerProvider)
                .loadPlayableTracks(work.lan!)
          : await collectionTracks(
              work,
              ref.read(libraryFacadeProvider),
              ref.read(asmrLibraryControllerProvider),
              ref.read(undoableRemovalServiceProvider).state,
            );
      if (!mounted) return;
      _tracks = tracks;
      for (final (i, track) in tracks.indexed) {
        if (track.lastPlayedPosition <= Duration.zero) continue;
        final current = tracks[_index];
        if (current.lastPlayedPosition <= Duration.zero ||
            (track.lastPlayedAt?.millisecondsSinceEpoch ?? 0) >
                (current.lastPlayedAt?.millisecondsSinceEpoch ?? 0)) {
          _index = i;
        }
      }
    } catch (e, stack) {
      AppLogService.warning(
        'my_pick_tracks_failed',
        error: e,
        stackTrace: stack,
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _run(Future<void> Function() command) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await command();
    } catch (e, stack) {
      AppLogService.warning(
        'my_pick_action_failed',
        error: e,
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
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appLanguageProviderInstanceProvider);
    final work = widget.work;
    final collected = isWorkCollected(ref, work);
    final playback = ref.read(playbackFacadeProvider);
    final id = ref.watch(
      playbackCatalogProvider.select(
        (v) => (v.value ?? playback.catalogState).sessions
            .where((s) => s.isTemporary)
            .firstOrNull
            ?.id,
      ),
    );
    final current = id == null
        ? null
        : ref.watch(
            playbackSessionProvider(id).select(
              (s) => s == null
                  ? null
                  : (
                      id: s.id,
                      currentTrackPath: s.currentTrackPath,
                      playbackRequested: s.playbackRequested,
                      isPlaybackLoading: s.isPlaybackLoading,
                      customQueueTracks: s.customQueueTracks,
                    ),
            ),
          );
    final match = _tracks.indexWhere(
      (t) => t.path == current?.currentTrackPath,
    );
    final session = match < 0 ? null : current;
    final index = match < 0 ? _index : match;
    final track = _tracks.isEmpty ? null : _tracks[index];
    final playing = session?.playbackRequested ?? false;
    void open() => openCollectionWork(context, ref, work);
    Future<void> launch(int target) async {
      final online = work.online;
      final controller = ref.read(asmrLibraryControllerProvider);
      if (!await playback.playDirect(_tracks, startIndex: target)) {
        if (context.mounted) {
          showAppSnackBar(context, i18n.tr('operation_failed_retry'));
        }
        return;
      }
      if (online != null) await controller?.recordHistory(online);
    }

    void move(int target) {
      if (session == null) {
        setState(() => _index = target);
        return;
      }
      final queue = session.customQueueTracks;
      final queueIndex =
          queue?.indexWhere((t) => t.path == _tracks[target].path) ?? -1;
      if (queueIndex >= 0) {
        unawaited(
          _run(() => playback.switchSessionQueueTrack(session.id, queueIndex)),
        );
      } else {
        unawaited(_run(() => launch(target)));
      }
    }

    Widget buildControls(double maxWidth) {
      final sizes = _recommendationButtonSizes(context, maxWidth);
      Widget button(
        String label,
        IconData icon,
        VoidCallback? action, {
        bool primary = false,
        double iconSize = _recommendationIconSize,
      }) => IconButton(
        style: appCompactIconButtonStyle(
          size: primary ? sizes.primary : sizes.secondary,
          iconSize: iconSize,
          tapTargetSize: sizes.padded
              ? MaterialTapTargetSize.padded
              : MaterialTapTargetSize.shrinkWrap,
        ),
        tooltip: i18n.tr(label),
        onPressed: action,
        icon: icon == Icons.playlist_add_rounded
            ? PlaylistIcon.add(size: iconSize)
            : Icon(
                icon,
                size: iconSize,
                color: (primary || icon == Icons.star_rounded) && action != null
                    ? Theme.of(context).colorScheme.primary
                    : null,
              ),
      );
      final prev = button(
        'previous_track',
        Icons.skip_previous_rounded,
        index > 0 && !_busy ? () => move(index - 1) : null,
      );
      final play = button(
        playing ? 'pause' : 'play',
        playing
            ? Icons.pause_circle_filled_rounded
            : Icons.play_circle_fill_rounded,
        track == null || _busy
            ? null
            : () => _run(
                () => session == null
                    ? launch(index)
                    : playback.toggleSessionPlayPause(session.id),
              ),
        primary: true,
      );
      final next = button(
        'next_track',
        Icons.skip_next_rounded,
        index + 1 < _tracks.length && !_busy ? () => move(index + 1) : null,
      );
      final skip = button(
        'my_skip_pick',
        Icons.not_interested_rounded,
        _busy ? null : widget.onSkip,
        iconSize: _recommendationActionIconSize,
      );
      final add = button(
        'collection_add_playlist',
        Icons.playlist_add_rounded,
        _busy
            ? null
            : () => _run(
                () => addCollectionWorksToPlaylist(context, ref, [work]),
              ),
        iconSize: _recommendationActionIconSize,
      );
      final collect = button(
        collected ? 'collection_collected' : 'collection_collect',
        collected ? Icons.star_rounded : Icons.star_border_rounded,
        canCollectWorks(ref, watch: true)
            ? () => chooseWorkGroups(context, ref, [work])
            : null,
        iconSize: _recommendationActionIconSize,
      );
      return _recommendationControls(context, maxWidth, [
        prev, play, next, skip, add, collect,
      ]);
    }

    return LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxWidth < 440;
        final cover = math.min(220.0, box.maxWidth * (compact ? .36 : .34));
        final controlsWidth = compact
            ? box.maxWidth
            : math.max(0.0, box.maxWidth - cover - AppSpacing.sm);
        final controls = buildControls(controlsWidth);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppEntryInkWell(
                        borderRadius: BorderRadius.circular(
                          AppDesignTokens.of(context).radiusSmall,
                        ),
                        onTap: open,
                        child: Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            0,
                            AppSpacing.xxs,
                            AppSpacing.tight,
                            AppSpacing.xxs,
                          ),
                          child: AppLoadingTitle(
                            loading:
                                _loading ||
                                _busy ||
                                session?.isPlaybackLoading == true,
                            child: Text(
                              work.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                      ),
                      if (track != null || _loading)
                        Text(
                          track?.displayName ?? '—',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        )
                      else
                        TextButton(
                          style: appCompactTextButtonStyle(
                            platform: Theme.of(context).platform,
                          ),
                          onPressed: () {
                            setState(() => _loading = true);
                            unawaited(_prepare(work));
                          },
                          child: Text(i18n.tr('my_retry')),
                        ),
                      _BannerWorkProgress(
                        key: ValueKey((session?.id, track?.path)),
                        sessionId: session?.id,
                        track: track,
                      ),
                      if (!compact) controls,
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                ClipRRect(
                  borderRadius: BorderRadius.circular(
                    AppDesignTokens.of(context).radiusSmall,
                  ),
                  child: Stack(
                    children: [
                      collectionCover(work, cover),
                      Positioned.fill(
                        child: Material(
                          type: MaterialType.transparency,
                          child: AppEntryInkWell(
                            borderRadius: BorderRadius.circular(
                              AppDesignTokens.of(context).radiusSmall,
                            ),
                            onTap: open,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (compact) controls,
          ],
        );
      },
    );
  }
}

class _BannerWorkProgress extends ConsumerStatefulWidget {
  const _BannerWorkProgress({
    super.key,
    required this.sessionId,
    required this.track,
  });

  final String? sessionId;
  final MusicTrack? track;

  @override
  ConsumerState<_BannerWorkProgress> createState() =>
      _BannerWorkProgressState();
}

class _BannerWorkProgressState extends ConsumerState<_BannerWorkProgress> {
  PlaybackPositionUiGate? _gate;
  final ValueNotifier<double?> _dragValue = ValueNotifier<double?>(null);
  bool _tickerModeEnabled = true;

  void _syncGate(PlaybackSessionSnapshot? session) {
    if (session == null) {
      _gate?.dispose();
      _gate = null;
      return;
    }
    if (_gate == null) {
      _gate = PlaybackPositionUiGate(
        session: session,
        includeBufferedPosition: false,
      )..tickerModeEnabled = _tickerModeEnabled;
    } else {
      _gate!.updateSession(session);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    if (_tickerModeEnabled != enabled) {
      _tickerModeEnabled = enabled;
      _gate?.tickerModeEnabled = enabled;
    }
  }

  @override
  void didUpdateWidget(covariant _BannerWorkProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionId != widget.sessionId ||
        oldWidget.track?.path != widget.track?.path) {
      _dragValue.value = null;
      if (widget.sessionId == null) _syncGate(null);
    }
  }

  @override
  void dispose() {
    _gate?.dispose();
    _dragValue.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sessionId = widget.sessionId;
    PlaybackSessionSnapshot? session;
    if (sessionId != null) {
      ref.watch(
        playbackSessionProvider(sessionId).select(
          (s) => s == null
              ? null
              : (
                  id: s.id,
                  path: s.currentTrackPath,
                  duration: s.duration,
                  playing: s.effectivePlaying,
                  processing: s.state.processing,
                  speed: s.effectiveSpeed,
                  stream: s.progressStream,
                ),
        ),
      );
      session = ref.read(playbackSessionProvider(sessionId));
    }
    _syncGate(session);
    final gate = _gate;
    final playback = ref.read(playbackFacadeProvider);
    final track = widget.track;

    Widget buildContent(Duration rawPosition, Duration? sessionDuration) {
      final length =
          (sessionDuration ?? track?.duration ?? Duration.zero).inMilliseconds;
      final clampedLength = math.max(0, length);
      final sliderMax = math.max(1, length).toDouble();
      return ValueListenableBuilder<double?>(
        valueListenable: _dragValue,
        builder: (context, dragValue, _) {
          final position = (dragValue?.round() ?? rawPosition.inMilliseconds)
              .clamp(0, clampedLength);
          String time(int ms) =>
              formatDurationCompact(Duration(milliseconds: ms));
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SliderTheme(
                data: sessionDetailProgressSliderTheme(
                  context,
                  Theme.of(context).colorScheme.primary,
                ),
                child: Slider(
                  padding: EdgeInsets.zero,
                  value: position.toDouble().clamp(0.0, sliderMax),
                  max: sliderMax,
                  onChangeStart: sessionId == null || length <= 0
                      ? null
                      : (value) => _dragValue.value = value,
                  onChanged: sessionId == null || length <= 0
                      ? null
                      : (value) => _dragValue.value = value,
                  onChangeEnd: sessionId == null || length <= 0
                      ? null
                      : (value) {
                          final target = Duration(milliseconds: value.round());
                          _dragValue.value = null;
                          gate?.syncPosition(target);
                          unawaited(playback.seekSession(sessionId, target));
                        },
                ),
              ),
              Text(
                '${time(position)} / ${time(clampedLength)}',
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ],
          );
        },
      );
    }

    return RepaintBoundary(
      child: gate == null
          ? buildContent(track?.lastPlayedPosition ?? Duration.zero, null)
          : ListenableBuilder(
              listenable: gate,
              builder: (context, _) =>
                  buildContent(gate.value.position, gate.value.duration),
            ),
    );
  }
}
