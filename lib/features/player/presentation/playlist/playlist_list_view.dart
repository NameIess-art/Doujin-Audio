import 'dart:async';
import 'dart:math';

import '../../../../core/widgets/app_buttons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../../../app/presentation/app_presentation_providers.dart';
import '../../../../app/state/app_runtime_providers.dart';
import '../../../../app/state/subtitle_settings_provider.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../core/media/music_track.dart';
import '../../../../core/widgets/animated_reorder.dart';
import '../../../../core/widgets/app_feedback.dart';
import '../../../../core/widgets/app_entry_ink_well.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/marquee_text.dart';
import '../../../../core/widgets/playing_sound_wave_indicator.dart';
import '../../../../core/widgets/playlist_icon.dart';
import '../../../../core/widgets/selection_checkmark.dart';
import '../../../../core/widgets/shimmer_loading.dart';
import '../../../../core/widgets/swipe_reveal_card.dart';
import '../../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../../library/application/library_facade.dart';
import '../../../library/domain/library_node.dart';
import '../../../settings/presentation/settings_providers.dart';
import '../../application/playback_facade.dart';
import '../../application/playback_session_snapshot.dart';
import '../playback_providers.dart';
import '../playlist_sorting.dart';
import '../playlist_view_models.dart';
import 'playlist_feature_icons.dart';
import 'playlist_media_widgets.dart';
import 'playlist_shared_helpers.dart';

const double playlistListHorizontalPadding = AppSpacing.xs;

EdgeInsets playlistListContentPadding({
  required double top,
  required double bottom,
}) {
  if (defaultTargetPlatform == TargetPlatform.windows) {
    // Align cover left edge (10 + 6 = 16) with TopPageHeader and keep the
    // trailing action button clear of DragOnlyScrollbar's 14px hover strip.
    return EdgeInsets.fromLTRB(10, top, 16, bottom);
  }
  return EdgeInsets.fromLTRB(
    playlistListHorizontalPadding,
    top,
    playlistListHorizontalPadding,
    bottom,
  );
}

/// Scopes playlist multi-selection state to mode-only (`''`) or row-only
/// (`sessionId`) dependents so card contents do not rebuild on selection changes.
class PlaylistSelectionScope extends InheritedModel<String> {
  const PlaylistSelectionScope({
    super.key,
    required this.ids,
    required super.child,
  });

  final Set<String> ids;

  static Set<String>? maybeIdsOf(BuildContext context, {String? aspect}) =>
      InheritedModel.inheritFrom<PlaylistSelectionScope>(
        context,
        aspect: aspect,
      )?.ids;

  static bool? maybeIsSelectionModeOf(BuildContext context) =>
      maybeIdsOf(context, aspect: '')?.isNotEmpty;

  static bool? maybeIsSelectedOf(BuildContext context, String sessionId) =>
      maybeIdsOf(context, aspect: sessionId)?.contains(sessionId);

  static bool? maybeReadIsSelectionMode(BuildContext context) => context
      .getInheritedWidgetOfExactType<PlaylistSelectionScope>()
      ?.ids
      .isNotEmpty;

  @override
  bool updateShouldNotify(PlaylistSelectionScope oldWidget) =>
      !identical(ids, oldWidget.ids);

  @override
  bool updateShouldNotifyDependent(
    PlaylistSelectionScope oldWidget,
    Set<String> dependencies,
  ) {
    if (dependencies.contains('') && ids.isEmpty != oldWidget.ids.isEmpty) {
      return true;
    }
    for (final id in dependencies) {
      if (id.isNotEmpty && ids.contains(id) != oldWidget.ids.contains(id)) {
        return true;
      }
    }
    return false;
  }
}

/// Scopes pinned-session membership to individual rows by `sessionId`.
class PlaylistPinnedScope extends InheritedModel<String> {
  const PlaylistPinnedScope({
    super.key,
    required this.pinnedIds,
    required super.child,
  });

  final Set<String> pinnedIds;

  static bool? maybeIsPinnedOf(BuildContext context, String sessionId) =>
      InheritedModel.inheritFrom<PlaylistPinnedScope>(
        context,
        aspect: sessionId,
      )?.pinnedIds.contains(sessionId);

  @override
  bool updateShouldNotify(PlaylistPinnedScope oldWidget) =>
      !identical(pinnedIds, oldWidget.pinnedIds) &&
      !setEquals(pinnedIds, oldWidget.pinnedIds);

  @override
  bool updateShouldNotifyDependent(
    PlaylistPinnedScope oldWidget,
    Set<String> dependencies,
  ) => dependencies.any(
    (id) => pinnedIds.contains(id) != oldWidget.pinnedIds.contains(id),
  );
}

class PlaylistSelectionIndicator extends StatelessWidget {
  const PlaylistSelectionIndicator({
    super.key,
    required this.sessionId,
    required this.isSelected,
  });

  final String sessionId;
  final bool isSelected;

  @override
  Widget build(BuildContext context) => SelectionCheckmark(
    indicatorKey: ValueKey<String>('playlist_selection_indicator_$sessionId'),
    isSelected: isSelected,
  );
}

class PlaylistPinnedIndicator extends StatelessWidget {
  const PlaylistPinnedIndicator({
    super.key,
    required this.sessionId,
    this.isPinned = true,
  });

  final String sessionId;
  final bool isPinned;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: AppDeferredFade(
          visible: isPinned,
          fadeInDuration: kAppMotionFast,
          waitFor: AnimatedReorder.animationOf(context),
          child: Container(
            key: ValueKey<String>('playlist_session_pinned_$sessionId'),
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: cs.primary,
              border: Border.all(color: cs.surface, width: 2),
            ),
            child: Icon(
              Icons.push_pin_rounded,
              size: 13,
              color: cs.onPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

class PlaylistLoadingSkeleton extends StatelessWidget {
  const PlaylistLoadingSkeleton({
    super.key,
    required this.topPadding,
    required this.bottomPadding,
  });

  final double topPadding;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final contentHeight = max(
          0.0,
          constraints.maxHeight - topPadding - bottomPadding,
        );
        final cardCount = max(1, (contentHeight / playlistRowHeight).ceil());
        return ExcludeSemantics(
          child: ShimmerLoader(
            child: ListView.builder(
              primary: false,
              physics: const NeverScrollableScrollPhysics(),
              addAutomaticKeepAlives: false,
              addRepaintBoundaries: false,
              addSemanticIndexes: false,
              padding: playlistListContentPadding(
                top: topPadding,
                bottom: bottomPadding,
              ),
              itemCount: cardCount,
              itemBuilder: (context, index) => Container(
                key: ValueKey<String>('playlist_skeleton_card_$index'),
                height: playlistRowHeight,
                padding: playlistRowPadding,
                child: Row(
                  children: [
                    Container(
                      width: playlistCoverSize,
                      height: playlistCoverSize,
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerHigh,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: switch (index % 4) {
                              0 => 96.0,
                              1 => 114.0,
                              2 => 84.0,
                              _ => 104.0,
                            },
                            height: 11,
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHigh,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          const SizedBox(height: 4),
                          FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: switch (index % 4) {
                              0 => 0.82,
                              1 => 0.68,
                              2 => 0.90,
                              _ => 0.74,
                            },
                            child: Container(
                              height: 14,
                              decoration: BoxDecoration(
                                color: cs.surfaceContainerHigh,
                                borderRadius: BorderRadius.circular(5),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xxs),
                    SizedBox(
                      width: playlistActionContainerWidth,
                      height: playlistCoverSize,
                      child: Center(
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHigh,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class SessionsEmptyState extends StatelessWidget {
  const SessionsEmptyState({
    super.key,
    required this.bottomInset,
    this.onOpenLibrary,
    this.topInset = 16,
  });

  final double bottomInset;
  final VoidCallback? onOpenLibrary;
  final double topInset;

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableHeight = constraints.maxHeight - topInset - bottomInset;
        return SingleChildScrollView(
          primary: defaultTargetPlatform == TargetPlatform.windows,
          padding: EdgeInsets.fromLTRB(
            AppSpacing.xl,
            topInset,
            AppSpacing.xl,
            bottomInset,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: availableHeight > 0 ? availableHeight : 0,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Container(
                  key: const ValueKey('playlist_empty_state_card'),
                  width: double.infinity,
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.borderDialog,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        cs.surfaceContainerHigh.withValues(alpha: 0.6),
                        cs.surfaceContainerLow.withValues(alpha: 0.4),
                      ],
                    ),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.1),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.xl,
                      42,
                      AppSpacing.xl,
                      42,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        PlaylistIcon(size: 72, color: cs.primary),
                        const SizedBox(height: AppSpacing.xl),
                        Text(
                          i18n.tr('no_active_sessions'),
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w900,
                            letterSpacing: -0.5,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          i18n.tr('go_library_hint'),
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: cs.onSurfaceVariant,
                            height: 1.4,
                          ),
                        ),
                        if (onOpenLibrary != null) ...[
                          const SizedBox(height: AppSpacing.lg),
                          AppLabelledButton(
                            FilledButton.icon,
                            onPressed: onOpenLibrary,
                            icon: Icon(
                              Icons.library_music_rounded,
                              size: AppDesignTokens.opticalIconSize(
                                Icons.library_music_rounded,
                                18,
                              ),
                            ),
                            label: Text(i18n.tr('open_library')),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ).withWindowsSmoothScroll();
      },
    );
  }
}

class PlaylistAudioRow extends StatelessWidget {
  const PlaylistAudioRow({
    super.key,
    this.contentKey,
    required this.cover,
    required this.labels,
    required this.actions,
  });

  final Key? contentKey;
  final Widget cover;
  final Widget labels;
  final Widget actions;

  @override
  Widget build(BuildContext context) => Padding(
    key: contentKey,
    padding: playlistRowPadding,
    child: Row(
      children: [
        cover,
        const SizedBox(width: AppSpacing.xs),
        Expanded(child: labels),
        const SizedBox(width: AppSpacing.xxs),
        actions,
      ],
    ),
  );
}

class PlaylistAudioLabels extends StatelessWidget {
  const PlaylistAudioLabels({
    super.key,
    this.workTitleKey,
    required this.workTitle,
    this.workTitleColor,
    this.useMarqueeWorkTitle = true,
    this.workTitleKeyOnText = false,
    this.workTitleLeading,
    this.workTitleTrailing,
    this.titleKey,
    required this.title,
    required this.semanticsLabel,
    this.titleColor,
  });

  final Key? workTitleKey;
  final String workTitle;
  final Color? workTitleColor;
  final bool useMarqueeWorkTitle;
  final bool workTitleKeyOnText;
  final Widget? workTitleLeading;
  final Widget? workTitleTrailing;
  final Key? titleKey;
  final InlineSpan title;
  final String semanticsLabel;
  final Color? titleColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final workStyle = theme.textTheme.bodySmall?.copyWith(
      color: workTitleColor ?? theme.colorScheme.onSurfaceVariant,
      fontWeight: FontWeight.w600,
      fontSize: 12,
      height: 1.2,
    );
    final Widget workTitleText = useMarqueeWorkTitle
        ? (workTitleKeyOnText
              ? MarqueeText(
                  text: workTitle,
                  edgePadding: 0,
                  pauseDuration: const Duration(seconds: 1),
                  style: workStyle,
                  child: Text(
                    workTitle,
                    key: workTitleKey,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: workStyle,
                  ),
                )
              : IgnorePointer(
                  child: MarqueeText(
                    key: workTitleKey,
                    text: workTitle,
                    edgePadding: 0,
                    pauseDuration: const Duration(seconds: 1),
                    style: workStyle,
                  ),
                ))
        : Text(
            workTitle,
            key: workTitleKey,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: workStyle,
          );
    final Widget workTitleRow =
        workTitleLeading != null || workTitleTrailing != null
        ? Row(
            children: [
              if (workTitleLeading != null) ...[
                workTitleLeading!,
                const SizedBox(width: 4),
              ],
              Flexible(child: workTitleText),
              if (workTitleTrailing != null) ...[
                const SizedBox(width: 6),
                workTitleTrailing!,
              ],
            ],
          )
        : workTitleText;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        workTitleRow,
        const SizedBox(height: 2.5),
        Text.rich(
          title,
          key: titleKey,
          semanticsLabel: semanticsLabel,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w800,
            fontSize: 14,
            height: 1.2,
            color: titleColor,
          ),
        ),
      ],
    );
  }
}

class PlaylistSessionCardFrame extends StatelessWidget {
  const PlaylistSessionCardFrame({
    super.key,
    required this.sessionId,
    this.session,
    required this.cardState,
    required this.showSubtitles,
    required this.isHidden,
    required this.workTitle,
    required this.titleText,
    required this.coverChild,
    required this.onOpen,
    required this.onTogglePlayPause,
    this.activeColor,
    this.closedColor,
    this.showPinnedBadge = true,
    this.isSelectionMode = false,
    this.isSelected = false,
    this.isPinned = false,
    this.queueTrackCount,
    this.isEmptyQueue = false,
    this.onLongPress,
    this.onToggleSelect,
    this.onTogglePin,
    this.onRemove,
    this.onEdit,
  }) : assert(onRemove != null || onEdit != null);

  final String sessionId;
  final PlaybackSessionSnapshot? session;
  final PlaylistSessionCardState cardState;
  final bool showSubtitles;
  final bool isHidden;
  final String workTitle;
  final String titleText;
  final Widget coverChild;
  final ValueChanged<BuildContext> onOpen;
  final VoidCallback? onTogglePlayPause;
  final Color? activeColor;
  final Color? closedColor;
  final bool showPinnedBadge;
  final bool isSelectionMode;
  final bool isSelected;
  final bool isPinned;
  final int? queueTrackCount;
  final bool isEmptyQueue;
  final VoidCallback? onLongPress;
  final VoidCallback? onToggleSelect;
  final VoidCallback? onTogglePin;
  final FutureOr<void> Function()? onRemove;
  final FutureOr<void> Function()? onEdit;

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final resolvedActiveColor = activeColor ?? cs.primary;
    final isPlaying = cardState.isPlaying;
    final hasError = cardState.playbackError != null;
    final playPauseLabel = i18n.tr(
      hasError
          ? 'retry_playback'
          : isPlaying
          ? 'pause'
          : 'play',
    );
    final isQueue = onEdit != null;
    final labelsContent = PlaylistAudioLabels(
      workTitle: workTitle,
      workTitleKey: ValueKey<String>(
        isQueue
            ? 'playback_queue_name_$sessionId'
            : 'playlist_session_work_title_$sessionId',
      ),
      workTitleColor: isQueue ? resolvedActiveColor : null,
      workTitleKeyOnText: isQueue,
      workTitleLeading: isQueue
          ? Icon(
              Icons.playlist_play_rounded,
              key: ValueKey<String>('playback_queue_badge_icon_$sessionId'),
              size: 14,
              color: resolvedActiveColor,
            )
          : null,
      workTitleTrailing: isQueue && (queueTrackCount ?? 0) > 0
          ? Text(
              '· $queueTrackCount',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                height: 1.2,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            )
          : null,
      titleKey: isQueue
          ? ValueKey<String>('playback_queue_track_0_$sessionId')
          : null,
      title: TextSpan(
        children: [
          if (isPlaying)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(right: 6),
                child: PlayingSoundWaveIndicator(
                  key: ValueKey<String>(
                    isQueue
                        ? 'playback_queue_sound_wave_$sessionId'
                        : 'playlist_sound_wave_$sessionId',
                  ),
                  color: resolvedActiveColor,
                  isPlaying: isPlaying,
                ),
              ),
            ),
          TextSpan(text: titleText),
        ],
      ),
      semanticsLabel: titleText,
      titleColor: isPlaying ? resolvedActiveColor : null,
    );

    final badgeStack = SessionFeatureBadgeStack(
      featureIcons: sessionFeatureBadgeIcons(
        showSubtitles: showSubtitles,
        channelSwapEnabled: cardState.channelSwapEnabled,
        audioEffects: cardState.audioEffects,
        speed: cardState.speed,
      ),
      color: resolvedActiveColor,
      child: AppPlaybackTooltip(
        message: playPauseLabel,
        child: IconButton(
          tooltip: playPauseLabel,
          onPressed: onTogglePlayPause == null
              ? null
              : () {
                  AppInteractionFeedback.trigger(
                    AppInteractionFeedbackType.selection,
                  );
                  onTogglePlayPause!();
                },
          style: appIconButtonStyle(
            IconButton.styleFrom(
              foregroundColor: hasError
                  ? cs.error
                  : isPlaying
                  ? resolvedActiveColor
                  : cs.onSurface,
              minimumSize: const Size(44, 44),
              maximumSize: const Size(44, 44),
              padding: EdgeInsets.zero,
            ),
          ),
          icon: AppPlaybackIconTransition(
            child: hasError
                ? const Icon(
                    Icons.refresh_rounded,
                    key: ValueKey('retry'),
                    size: 28,
                  )
                : cardState.isLoading
                ? const SizedBox(
                    key: ValueKey('loading'),
                    width: 22,
                    height: 22,
                    child: RepaintBoundary(
                      child: CircularProgressIndicator(strokeWidth: 2.3),
                    ),
                  )
                : Icon(
                    isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    key: ValueKey(isPlaying),
                    size: 28,
                  ),
          ),
        ),
      ),
    );

    final cardBody = MarqueePauseScope(
      isPaused: false,
      hoverToRun: defaultTargetPlatform == TargetPlatform.windows,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: playlistRowHeight),
        child: Material(
          key: isQueue
              ? ValueKey<String>('playback_queue_row_surface_$sessionId')
              : null,
          type: MaterialType.card,
          shape: playlistRowShape,
          color: Colors.transparent,
          shadowColor: Colors.transparent,
          child: AppEntryInkWell(
            customBorder: playlistRowShape,
            excludeFromSemantics: true,
            onTap: () {
              final selectionActive =
                  PlaylistSelectionScope.maybeReadIsSelectionMode(context) ??
                  isSelectionMode;
              if (selectionActive) {
                onToggleSelect?.call();
              } else {
                onOpen(context);
              }
            },
            // Absorb long presses on non-selectable rows so release does not
            // fall through to onTap and open the detail page.
            onLongPress: onLongPress ?? (isQueue ? null : () {}),
            child: PlaylistAudioRow(
              contentKey: ValueKey<String>(
                isQueue
                    ? 'playback_queue_card_content_$sessionId'
                    : 'playlist_card_content_$sessionId',
              ),
              cover: Stack(
                clipBehavior: Clip.none,
                children: [
                  SessionCoverProgressRing(
                    session: session,
                    sessionId: sessionId,
                    activeColor: resolvedActiveColor,
                    size: playlistCoverSize,
                    child: coverChild,
                  ),
                  Positioned(
                    right: -2,
                    bottom: -2,
                    child: Builder(
                      builder: (badgeContext) => PlaylistSelectionIndicator(
                        sessionId: sessionId,
                        isSelected:
                            PlaylistSelectionScope.maybeIsSelectedOf(
                              badgeContext,
                              sessionId,
                            ) ??
                            isSelected,
                      ),
                    ),
                  ),
                  if (showPinnedBadge)
                    Positioned(
                      top: -2,
                      right: -2,
                      child: Builder(
                        builder: (badgeContext) => PlaylistPinnedIndicator(
                          isPinned:
                              PlaylistPinnedScope.maybeIsPinnedOf(
                                badgeContext,
                                sessionId,
                              ) ??
                              isPinned,
                          sessionId: sessionId,
                        ),
                      ),
                    ),
                ],
              ),
              labels: Builder(
                builder: (semanticsContext) {
                  final selectionMode =
                      PlaylistSelectionScope.maybeIsSelectionModeOf(
                        semanticsContext,
                      ) ??
                      isSelectionMode;
                  final selected = selectionMode
                      ? (PlaylistSelectionScope.maybeIsSelectedOf(
                              semanticsContext,
                              sessionId,
                            ) ??
                            isSelected)
                      : null;
                  return Semantics(
                    button: true,
                    selected: selected,
                    label: i18n.tr(
                      selectionMode
                          ? 'multi_select'
                          : isEmptyQueue
                          ? 'edit_playback_queue'
                          : 'open_playback_details',
                    ),
                    onTap: selectionMode
                        ? onToggleSelect
                        : () => onOpen(context),
                    onLongPress: onLongPress,
                    child: labelsContent,
                  );
                },
              ),
              actions: Builder(
                builder: (actionContext) {
                  final selectionMode =
                      PlaylistSelectionScope.maybeIsSelectionModeOf(
                        actionContext,
                      ) ??
                      isSelectionMode;
                  if (!selectionMode) return badgeStack;
                  return IgnorePointer(
                    child: ExcludeSemantics(
                      child: Opacity(opacity: 0.45, child: badgeStack),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );

    final useWindowsQueueContextActions =
        isQueue &&
        defaultTargetPlatform == TargetPlatform.windows &&
        onRemove != null;

    return UndoableRemovalTransition(
      hidden: isHidden,
      child: Builder(
        builder: (swipeContext) {
          final selectionMode =
              PlaylistSelectionScope.maybeIsSelectionModeOf(swipeContext) ??
              isSelectionMode;
          final pinned =
              showPinnedBadge &&
              (PlaylistPinnedScope.maybeIsPinnedOf(swipeContext, sessionId) ??
                  isPinned);
          final pinLabel = i18n.tr(pinned ? 'unpin_from_top' : 'pin_to_top');
          return SwipeRevealCard(
            key: ValueKey(sessionId),
            shape: playlistRowShape,
            swipeEnabled: isQueue && !selectionMode,
            leadingSwipeEnabled: false,
            color: isQueue ? resolvedActiveColor : null,
            closedColor: closedColor ?? cs.surface,
            enabled: !selectionMode,
            destructive: !isQueue || useWindowsQueueContextActions,
            primaryActionIcon: isQueue && !useWindowsQueueContextActions
                ? Icons.edit_rounded
                : Icons.delete_outline_rounded,
            actionLabel: i18n.tr(
              isQueue && !useWindowsQueueContextActions ? 'edit' : 'remove',
            ),
            removeTooltip: i18n.tr(
              isQueue
                  ? (useWindowsQueueContextActions
                        ? 'remove_queue'
                        : 'edit_playback_queue')
                  : 'remove_audio',
            ),
            onRemove: useWindowsQueueContextActions
                ? onRemove!
                : (onEdit ?? onRemove!),
            onSecondaryAction: useWindowsQueueContextActions
                ? () => unawaited(Future<void>.sync(onEdit!))
                : null,
            secondaryActionIcon: Icons.edit_rounded,
            secondaryActionLabel: i18n.tr('edit'),
            secondaryActionTooltip: i18n.tr('edit_playback_queue'),
            onLeadingAction: showPinnedBadge ? onTogglePin : null,
            onSelectMultiple: onLongPress,
            selectMultipleLabel: i18n.tr('select_multiple'),
            leadingActionLabel: pinLabel,
            leadingActionTooltip: pinLabel,
            leadingActionIcon: Icons.push_pin_rounded,
            leadingActionIconWidget: pinned ? const PushPinOffIcon() : null,
            child: cardBody,
          );
        },
      ),
    );
  }
}

class SessionListCard extends ConsumerWidget {
  const SessionListCard({
    super.key,
    required this.sessionId,
    this.session,
    required this.track,
    required this.coverCacheWidth,
    required this.library,
    required this.playback,
    required this.isTemporary,
    required this.onOpen,
    this.isSelectionMode = false,
    this.isSelected = false,
    this.isPinned = false,
    this.onLongPress,
    this.onToggleSelect,
    this.onTogglePin,
  });

  final String sessionId;
  final PlaybackSessionSnapshot? session;
  final MusicTrack? track;
  final int? coverCacheWidth;
  final LibraryFacade library;
  final PlaybackFacade playback;
  final bool isTemporary;
  final ValueChanged<BuildContext> onOpen;
  final bool isSelectionMode;
  final bool isSelected;
  final bool isPinned;
  final VoidCallback? onLongPress;
  final VoidCallback? onToggleSelect;
  final VoidCallback? onTogglePin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final showSubtitles = ref.watch(
      subtitleSettingsProvider.select(
        (settings) => settings.isGlobalEnabled(sessionId),
      ),
    );
    final isHidden = ref.watch(
      isUndoableRemovalHiddenProvider(playbackSessionRemovalKey(sessionId)),
    );
    final cardState = ref.watch(playlistSessionCardStateProvider(sessionId));
    if (cardState == null) return const SizedBox.shrink();
    final track = this.track;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final displayName =
        track?.displayName ??
        path.basenameWithoutExtension(cardState.trackPath);
    final display = ref.watch(workNameDisplayProvider);
    final workTitle =
        display == WorkNameDisplay.workTitle &&
            track != null &&
            !track.isSingle &&
            !track.isRemoteMedia
        ? ref.watch(
            libraryDetailForTargetProvider(
              library.audioDetailTargetForTrack(track),
            ).select((detail) => detail.value?.workTitle),
          )
        : null;
    final workName =
        playlistSessionWorkName(
          ref.read(audioPathCoordinatorProvider),
          cardState.trackPath,
          track,
          display: display,
          workTitle: workTitle,
        ) ??
        i18n.tr('imported_files');
    final resolvedSession =
        session ??
        ref.read(playbackSessionProvider(sessionId)) ??
        playback.sessionSnapshotById(sessionId);

    return PlaylistSessionCardFrame(
      sessionId: sessionId,
      session: resolvedSession,
      cardState: cardState,
      showSubtitles: showSubtitles,
      isHidden: isHidden,
      workTitle: workName,
      titleText: displayName,
      closedColor: isTemporary ? playlistTemporaryCardColor(context) : null,
      showPinnedBadge: !isTemporary,
      isSelectionMode: isSelectionMode,
      isSelected: isSelected,
      isPinned: isPinned,
      onOpen: onOpen,
      onLongPress: onLongPress,
      onToggleSelect: onToggleSelect,
      onTogglePin: onTogglePin,
      onTogglePlayPause: () => playback.toggleSessionPlayPause(sessionId),
      onRemove: () => stagePlaybackSessionRemovals(context, ref, [sessionId]),
      coverChild: SessionCoverThumbnail(
        sessionId: sessionId,
        track: track,
        coverCacheWidth: coverCacheWidth,
        dimension: coverProgressInnerDimension(playlistCoverSize),
      ),
    );
  }
}
