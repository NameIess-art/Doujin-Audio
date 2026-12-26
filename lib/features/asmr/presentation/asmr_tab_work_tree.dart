part of 'asmr_tab.dart';

class _AsmrWorkTreeCard extends ConsumerStatefulWidget {
  const _AsmrWorkTreeCard({
    required this.work,
    this.displayMode = WorkLibraryDisplayMode.list,
    this.gridContentWidth,
    required this.searchQuery,
    required this.isSelectionMode,
    required this.isSelected,
    this.actionsAvailable,
    required this.onLongPress,
    required this.onToggleSelect,
  });

  final AsmrWork work;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;
  final String searchQuery;
  final bool isSelectionMode;
  final bool isSelected;
  final bool? actionsAvailable;
  final VoidCallback onLongPress;
  final VoidCallback onToggleSelect;

  @override
  ConsumerState<_AsmrWorkTreeCard> createState() => _AsmrWorkTreeCardState();
}

class _AsmrWorkTreeCardState extends ConsumerState<_AsmrWorkTreeCard> {
  static const double _rootTileHeight = LibraryLikeCardMetrics.rootTileHeight;
  bool _runningAction = false;

  Future<void> _runAction({required bool play}) async {
    if (_runningAction || widget.isSelectionMode) return;
    final playback = ref.read(asmrPlaybackCoordinatorProvider);
    if (playback == null) return;
    setState(() => _runningAction = true);
    try {
      if (play) {
        await _playSelectedAsmrWork(context, ref, widget.work);
      } else {
        await _addAsmrWorksToPlaylist(
          context: context,
          ref: ref,
          works: [widget.work],
        );
      }
    } catch (error) {
      if (!mounted) return;
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      if (shouldShowAsmrUnavailableFeedback(error)) {
        showAsmrUnavailableFeedback(
          context: context,
          i18n: i18n,
          error: error,
          onRetry: () {
            if (mounted && !_runningAction) unawaited(_runAction(play: play));
          },
        );
        return;
      }
      showAppSnackBar(
        context,
        localizedAsmrCatalogErrorText(i18n, error),
        tone: AppFeedbackTone.destructive,
      );
    } finally {
      if (mounted) setState(() => _runningAction = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    final AppLanguageProvider i18n;
    if (renderScope != null) {
      i18n = renderScope.i18n;
    } else {
      ref.watch(appLanguageStateProvider);
      i18n = ref.read(appLanguageProviderInstanceProvider);
    }
    final cs = Theme.of(context).colorScheme;
    final playbackAvailable = widget.actionsAvailable != null
        ? widget.actionsAvailable!
        : ref.watch(asmrPlaybackCoordinatorProvider.select((c) => c != null));
    final actionsEnabled =
        !widget.isSelectionMode && !_runningAction && playbackAvailable;
    const cardShape = LibraryLikeCardMetrics.cardShape;
    final isGrid = widget.displayMode == WorkLibraryDisplayMode.grid;
    final actions = LibraryLikeCardActions(
      compact: isGrid,
      addLabel: i18n.tr('add'),
      playLabel: i18n.tr('play'),
      onAdd: actionsEnabled ? () => unawaited(_runAction(play: false)) : null,
      onPlay: actionsEnabled ? () => unawaited(_runAction(play: true)) : null,
    );
    final source = widget.work.preferredResource.source;
    final metadataCard = AsmrWorkCardContent(
      coverOverlay: switch (source) {
        AsmrCatalogSource.asmrOne => const WorkSourceRibbon(label: 'ASMR.ONE'),
        AsmrCatalogSource.japaneseAsmr => const WorkSourceRibbon(
          label: 'JP ASMR',
          tone: WorkSourceRibbonTone.tertiary,
        ),
      },
      work: widget.work,
      selected: widget.isSelected,
      displayMode: widget.displayMode,
      gridContentWidth: widget.gridContentWidth,
      trailingActions: actions,
    );
    final cardBody = Padding(
      padding: const EdgeInsets.all(AppSpacing.xs),
      child: metadataCard,
    );

    final cardContent = Material(
      color: Colors.transparent,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      child: AppEntryInkWell(
        customBorder: cardShape,
        excludeMarkedRegions: true,
        lightweight: true,
        canRequestFocus:
            widget.isSelectionMode ||
            Theme.of(context).platform == TargetPlatform.windows,
        onLongPress: widget.onLongPress,
        onTap: widget.isSelectionMode
            ? widget.onToggleSelect
            : () => unawaited(showAsmrWorkDetailSheet(context, widget.work)),
        child: isGrid
            ? cardBody
            : ConstrainedBox(
                constraints: const BoxConstraints(minHeight: _rootTileHeight),
                child: cardBody,
              ),
      ),
    );

    return UnifiedContextMenuRegion(
      buildEntries: () => asmrWorkContextMenuEntries(
        context,
        ref,
        widget.work,
        select: widget.onLongPress,
        cardActions: actions,
        playbackBusy: _runningAction,
      ),
      shape: cardShape,
      enabled: !widget.isSelectionMode,
      skipTraversal: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: cardShape.borderRadius,
        ),
        child: cardContent,
      ),
    );
  }
}

LibraryLikeInfoMetadata _workMetadata(AsmrWork work) {
  return LibraryLikeInfoMetadata(
    voiceActors: work.voiceActors,
    circleName: work.circleName,
    workCode: work.workCode,
    tags: work.tags,
    releaseDate: work.releaseDate,
    rating: work.rating,
    userRating: work.userRating,
    hasReviewNote: work.reviewText.trim().isNotEmpty,
  );
}

class AsmrWorkCardContent extends ConsumerWidget {
  const AsmrWorkCardContent({
    super.key,
    required this.work,
    required this.selected,
    required this.displayMode,
    this.gridContentWidth,
    this.trailingActions,
    this.coverOverlay,
  });
  final AsmrWork work;
  final bool selected;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;
  final Widget? trailingActions;
  final Widget? coverOverlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    final AppLanguageProvider i18n;
    if (renderScope != null) {
      i18n = renderScope.i18n;
    } else {
      ref.watch(appLanguageStateProvider);
      i18n = ref.read(appLanguageProviderInstanceProvider);
    }
    final listSeparator = i18n.language == AppLanguage.en ? ', ' : '\uFF0C';
    return LibraryLikeMetadataWorkCardContent(
      title: work.title,
      metadata: _workMetadata(work),
      voiceActorLabel: i18n.tr('card_info_voice_actors'),
      circleLabel: i18n.tr('asmr_circle_label'),
      tagsLabel: i18n.tr('asmr_tags_label'),
      releaseDateLabel: i18n.tr('card_info_release_date'),
      ratingLabel: i18n.tr('card_info_rating'),
      userRatingLabel: i18n.tr('work_user_rating'),
      reviewNoteLabel: i18n.tr('work_review_note'),
      listSeparator: listSeparator,
      elementBuilder: ElementActionMenu.workCard,
      displayMode: displayMode,
      gridContentWidth: gridContentWidth,
      coverBuilder: (coverWidth) {
        final cover = AsmrWorkCover(
          workKey: work.workKey,
          urls: work.browseCoverUrls,
          width: coverWidth,
          duration: work.duration,
          listenStatus: work.listenStatus,
          hasTopRightRibbon: coverOverlay != null,
          hasSubtitle: work.hasSubtitle,
          isSelected: selected,
        );
        if (coverOverlay == null) return cover;
        return Stack(clipBehavior: Clip.none, children: [cover, ?coverOverlay]);
      },
      accentColor: cs.primary,
      trailingActions: trailingActions,
    );
  }
}
