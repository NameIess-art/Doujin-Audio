part of 'asmr_tab.dart';

class _AsmrWorkTreeCard extends ConsumerStatefulWidget {
  const _AsmrWorkTreeCard({
    required this.work,
    this.displayMode = WorkLibraryDisplayMode.list,
    this.gridContentWidth,
    required this.searchQuery,
    required this.isSelectionMode,
    required this.isSelected,
    required this.onLongPress,
    required this.onToggleSelect,
  });

  final AsmrWork work;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;
  final String searchQuery;
  final bool isSelectionMode;
  final bool isSelected;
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
    int? requestEpoch;
    try {
      if (play) {
        requestEpoch = playback.directPlayEpoch + 1;
        final result = await playback.playDirectWorkWithStatus(widget.work);
        if (result == AsmrDirectPlayResult.empty) {
          throw StateError('The work could not be played.');
        }
      } else {
        await _addAsmrWorksToPlaylist(
          context: context,
          ref: ref,
          works: [widget.work],
        );
      }
    } catch (error) {
      if (play &&
          requestEpoch != null &&
          playback.directPlayEpoch > requestEpoch) {
        return;
      }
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

  Future<void> _toggleFavorite(BuildContext context) async {
    await setAsmrWorksFavoriteWithFeedback(context, ref, [widget.work]);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final actionsEnabled =
        !widget.isSelectionMode &&
        !_runningAction &&
        ref.watch(asmrPlaybackCoordinatorProvider) != null;
    const cardShape = LibraryLikeCardMetrics.cardShape;
    final isGrid = widget.displayMode == WorkLibraryDisplayMode.grid;
    final metadataCard = LibraryLikeMetadataWorkCardContent(
      title: widget.work.title,
      metadata: _workMetadata(widget.work),
      voiceActorLabel: i18n.tr('card_info_voice_actors'),
      circleLabel: i18n.tr('asmr_circle_label'),
      tagsLabel: i18n.tr('asmr_tags_label'),
      releaseDateLabel: i18n.tr('card_info_release_date'),
      ratingLabel: i18n.tr('card_info_rating'),
      userRatingLabel: i18n.tr('work_user_rating'),
      reviewNoteLabel: i18n.tr('work_review_note'),
      listSeparator: '\u3001',
      elementBuilder: ElementActionMenu.workCard,
      displayMode: widget.displayMode,
      gridContentWidth: widget.gridContentWidth,
      coverBuilder: (coverWidth) => _AsmrWorkCover(
        workKey: widget.work.workKey,
        urls: widget.work.browseCoverUrls,
        width: coverWidth,
        duration: widget.work.duration,
        listenStatus: widget.work.listenStatus,
        isSelected: widget.isSelected,
      ),
      accentColor: cs.primary,
      trailingActions: LibraryLikeCardActions(
        compact: isGrid,
        addLabel: i18n.tr('add'),
        playLabel: i18n.tr('play'),
        onAdd: actionsEnabled
            ? () => unawaited(_runAction(play: false))
            : null,
        onPlay: actionsEnabled
            ? () => unawaited(_runAction(play: true))
            : null,
      ),
    );
    final cardBody = Padding(
      padding: const EdgeInsets.all(AppSpacing.xs),
      child: widget.searchQuery.isEmpty
          ? metadataCard
          : SearchHighlightScope(
              query: searchElementHighlight(widget.searchQuery),
              child: metadataCard,
            ),
    );

    final cardContent = Material(
      color: Colors.transparent,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      // The tap surface sits inside the card so its ink highlight and ripple
      // paint above the card's closed background.
      child: AppEntryInkWell(
        customBorder: cardShape,
        excludeMarkedRegions: true,
        canRequestFocus: widget.isSelectionMode,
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

    final favoriteLabel = i18n.tr(
      widget.work.isFavorite
          ? 'asmr_unfavorite_action'
          : 'asmr_favorite_action',
    );
    return SwipeRevealCard(
      onSelectMultiple: widget.onLongPress,
      selectMultipleLabel: i18n.tr('select_multiple'),
      shape: cardShape,
      enabled: !widget.isSelectionMode,
      closedColor: cs.surface,
      destructive: false,
      swipeEnabled: false,
      actionLabel: favoriteLabel,
      removeTooltip: favoriteLabel,
      primaryActionIcon: widget.work.isFavorite
          ? Icons.favorite_rounded
          : Icons.favorite_border_rounded,
      onRemove: () => unawaited(_toggleFavorite(context)),
      secondaryActionLabel: i18n.tr('download'),
      secondaryActionIcon: Icons.download_rounded,
      onSecondaryAction: () =>
          unawaited(_downloadAsmrWorks(context, [widget.work])),
      leadingActionLabel: i18n.tr('work_review_action'),
      leadingActionTooltip: i18n.tr('work_review_action'),
      leadingActionIcon: Icons.rate_review_rounded,
      onLeadingAction: () =>
          unawaited(openAsmrWorkReviewEditor(context, ref, widget.work)),
      child: cardContent,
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
