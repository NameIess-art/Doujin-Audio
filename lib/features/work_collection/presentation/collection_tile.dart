import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/presentation/element_action_menu.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/duration_overlay.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/work_listen_status_badge.dart';
import '../../asmr/domain/asmr_models.dart' show AsmrWork;
import '../../asmr/presentation/asmr_favorite_action.dart'
    show readAsmrWorkReviewDraft;
import '../../asmr/presentation/asmr_providers.dart';
import '../../asmr/presentation/asmr_tab.dart'
    show AsmrWorkCover, AsmrWorkCardContent;
import '../../library/presentation/library_card_artwork.dart';
import '../../../core/widgets/selection_checkmark.dart';
import '../../library/presentation/remote_source_sheets.dart'
    show RemoteWorkCardCover;
import '../../library/presentation/library_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import '../domain/collection_work.dart';
import 'collection_play_actions.dart';

// Combine grayscale desaturation and 0.45 opacity into one ColorFilter pass
// so unavailable cards pay a single saveLayer instead of two nested layers.
const ColorFilter unavailableCollectionWorkColorFilter = ColorFilter.matrix(
  <double>[
    0.2126,
    0.7152,
    0.0722,
    0,
    0,
    0.2126,
    0.7152,
    0.0722,
    0,
    0,
    0.2126,
    0.7152,
    0.0722,
    0,
    0,
    0,
    0,
    0,
    0.45,
    0,
  ],
);

Widget collectionCover(
  CollectionWork work,
  double width, {
  bool artworkOnly = false,
  String? sourceLabel,
  Duration? duration,
}) {
  if (work.online case final online?) {
    return AsmrWorkCover(
      workKey: online.workKey,
      urls: online.browseCoverUrls,
      width: width,
      artworkOnly: artworkOnly,
    );
  }
  final url = work.lan?.coverUrl;
  final artwork = url != null
      ? _LanCollectionCover(url: url, logicalWidth: width)
      : _LocalCollectionCover(path: work.cover, logicalWidth: width);
  if (artworkOnly) return artwork;
  final hasDuration = duration != null && duration > Duration.zero;
  return SizedBox(
    width: width,
    height: width / kStandardCoverAspectRatio,
    child: CoverArtworkFrame(
      showShadow: false,
      showBorder: true,
      clipBehavior: Clip.hardEdge,
      child: Stack(
        fit: StackFit.expand,
        children: [
          artwork,
          if (sourceLabel != null || hasDuration)
            Positioned(
              left: 4,
              right: 24,
              bottom: 4,
              child: Align(
                alignment: AlignmentDirectional.bottomStart,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (hasDuration) DurationOverlay(duration: duration),
                    if (hasDuration && sourceLabel != null)
                      const SizedBox(width: 4),
                    if (sourceLabel != null)
                      Flexible(
                        child: Tooltip(
                          message: sourceLabel,
                          child: CoverOverlayLabel(label: sourceLabel),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class _LanCollectionCover extends ConsumerWidget {
  const _LanCollectionCover({required this.url, required this.logicalWidth});

  final String url;
  final double logicalWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    final resolution = renderScope != null
        ? renderScope.coverResolution
        : ref.watch(coverImageResolutionProvider);
    final cacheWidth = logicalWidth > 0 && logicalWidth.isFinite
        ? coverThumbnailCacheWidth(
            logicalWidth: logicalWidth,
            devicePixelRatio: renderScope != null
                ? renderScope.devicePixelRatio
                : MediaQuery.devicePixelRatioOf(context),
            resolution: resolution,
          )
        : null;
    return RemoteWorkCardCover(url: url, cacheWidth: cacheWidth);
  }
}

class _LocalCollectionCover extends ConsumerWidget {
  const _LocalCollectionCover({required this.path, required this.logicalWidth});

  final String? path;
  final double logicalWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    final resolution = renderScope != null
        ? renderScope.coverResolution
        : ref.watch(coverImageResolutionProvider);
    final cacheWidth = logicalWidth > 0 && logicalWidth.isFinite
        ? coverThumbnailCacheWidth(
            logicalWidth: logicalWidth,
            devicePixelRatio: renderScope != null
                ? renderScope.devicePixelRatio
                : MediaQuery.devicePixelRatioOf(context),
            resolution: resolution,
          )
        : null;
    return LocalCoverImage(
      path: path,
      cacheWidth: cacheWidth,
      browseThumbnail: true,
      fit: BoxFit.cover,
      fallbackBuilder: (_) => const CoverFallbackArtwork(),
    );
  }
}

class CollectionCardSurface extends StatelessWidget {
  const CollectionCardSurface({
    super.key,
    required this.onTap,
    required this.child,
    this.onLongPress,
    this.selectionMode = false,
    this.grid = false,
  });
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selectionMode, grid;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final shape = LibraryLikeCardMetrics.cardShapeOf(context);
    return Material(
      shape: shape,
      color: Theme.of(context).colorScheme.surface,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      child: AppEntryInkWell(
        customBorder: shape,
        excludeMarkedRegions: true,
        canRequestFocus:
            selectionMode ||
            (onTap != null &&
                Theme.of(context).platform == TargetPlatform.windows),
        lightweight: true,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          height: grid ? null : LibraryLikeCardMetrics.rootTileHeight,
          padding: const EdgeInsets.all(LibraryLikeCardMetrics.coverDistance),
          child: child,
        ),
      ),
    );
  }
}

class CollectionWorkTile extends ConsumerWidget {
  const CollectionWorkTile({
    super.key,
    required this.work,
    required this.onTap,
    this.selected = false,
    this.selectionMode = false,
    this.onLongPress,
    this.gridWidth,
    this.showPlaybackActions = false,
  });
  final CollectionWork work;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selected, selectionMode;
  final double? gridWidth;
  final bool showPlaybackActions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = gridWidth == null
        ? WorkLibraryDisplayMode.list
        : WorkLibraryDisplayMode.grid;
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    final AppLanguageProvider lang =
        renderScope?.i18n ?? ref.watch(appLanguageProviderInstanceProvider);
    final (sourceKey, tone) = switch (work) {
      CollectionWork(isRemote: true) => (
        'collection_remote',
        WorkSourceRibbonTone.primaryContainer,
      ),
      CollectionWork(isLocal: true) => (
        'collection_local',
        WorkSourceRibbonTone.tertiary,
      ),
      _ => ('collection_online', WorkSourceRibbonTone.primary),
    };
    final coverOverlay = WorkSourceRibbon(
      label: lang.tr(sourceKey),
      tone: tone,
    );
    final trailingActions = showPlaybackActions && work.available
        ? LibraryLikeCardActions(
            compact: gridWidth != null,
            addLabel: lang.tr('add'),
            playLabel: lang.tr('play'),
            onAdd: selectionMode
                ? null
                : () => addCollectionWorksToPlaylist(context, ref, [work]),
            onPlay: selectionMode
                ? null
                : () => playCollection(
                    context,
                    ref,
                    [work],
                    name: work.displayTitle(ref.read(workNameDisplayProvider)),
                  ),
          )
        : null;

    Widget fallbackCover(
      double width,
      WorkListenStatus? status, {
      String? sourceLabel,
      Duration? duration,
    }) => SelectableCollectionCover(
      id: work.id,
      selected: selected,
      child: Stack(
        children: [
          collectionCover(
            work,
            width,
            sourceLabel: sourceLabel,
            duration: duration,
          ),
          coverOverlay,
          if (status != null)
            Positioned(
              left: 4,
              top: 4,
              child: WorkListenStatusBadge(
                status: status,
                label: lang.tr(workListenStatusTranslationKey(status)),
              ),
            ),
        ],
      ),
    );

    final Widget content;
    if (work.online case final online?) {
      content = _OnlineCollectionWorkContent(
        online: online,
        coverOverlay: coverOverlay,
        selected: selected,
        displayMode: mode,
        gridContentWidth: gridWidth,
        trailingActions: trailingActions,
      );
    } else if (work.target case final target?) {
      final title = work.displayTitle(
        renderScope != null
            ? renderScope.workNameDisplay
            : ref.watch(workNameDisplayProvider),
      );
      final library = ref.watch(libraryFacadeProvider);
      final prepared = library.resolvedPreparedWork(target);
      final detail = library.supportsPreparedWorkIndex
          ? null
          : library.resolvedAudioDetail(target);
      final Widget localContent;
      if (target.isLibraryRootFolder) {
        localContent = RootFolderCardContent(
          folderName: title,
          coverOverlay: coverOverlay,
          folderPath: target.targetPath,
          folderDuration: Duration(milliseconds: prepared?.durationMs ?? 0),
          detail: detail,
          detailTarget: target,
          isSelected: selected,
          displayMode: mode,
          gridContentWidth: gridWidth,
          trailingActions: trailingActions,
        );
      } else {
        final track = library.trackByPath(target.targetPath);
        localContent = track != null
            ? SingleMediaFileCardContent(
                track: track,
                coverOverlay: coverOverlay,
                title: title,
                detail: detail,
                detailTarget: target,
                isSelected: selected,
                displayMode: mode,
                gridContentWidth: gridWidth,
                trailingActions: trailingActions,
              )
            : AudioDetailWorkCardContent(
                title: title,
                titleFileName: true,
                path: target.targetPath,
                detail: detail,
                detailLoading: false,
                detailTarget: target,
                displayMode: mode,
                gridContentWidth: gridWidth,
                trailingActions: trailingActions,
                coverBuilder: (width, detail) =>
                    fallbackCover(width, detail?.listenStatus),
              );
      }
      content = library.supportsPreparedWorkIndex
          ? PreparedLibraryCardScope.forTarget(
              target: target,
              facade: library,
              child: localContent,
            )
          : prepared != null
          ? PreparedLibraryCardScope(work: prepared, child: localContent)
          : localContent;
    } else {
      final peer = work.lan;
      final title = work.displayTitle(
        renderScope != null
            ? renderScope.workNameDisplay
            : ref.watch(workNameDisplayProvider),
      );
      final source = peer == null
          ? null
          : ref.watch(
              remoteLibraryControllerProvider.select(
                (controller) => controller.sourceById(peer.sourceId)?.name,
              ),
            );
      final label = work.remoteOffline
          ? lang.tr('collection_remote_offline')
          : source;
      final duration = peer != null && peer.durationMs > 0
          ? Duration(milliseconds: peer.durationMs)
          : null;
      content = LibraryLikeMetadataWorkCardContent(
        title: title,
        elementBuilder: ElementActionMenu.workCard,
        metadata: LibraryLikeInfoMetadata(
          workCode: work.code,
          circleName:
              peer?.circleName ??
              (work.isRemote ? '' : lang.tr('collection_missing')),
          voiceActors: peer?.voiceActors ?? const [],
          tags: peer?.tags ?? const [],
          rating: peer?.rating,
          userRating: peer?.userRating,
          hasReviewNote: peer?.hasReviewNote ?? false,
        ),
        voiceActorLabel: lang.tr('card_info_voice_actors'),
        circleLabel: lang.tr(
          work.isLocal ? 'collection_local' : 'library_category_circles',
        ),
        tagsLabel: lang.tr('library_category_tags'),
        releaseDateLabel: lang.tr('card_info_release_date'),
        ratingLabel: lang.tr('card_info_rating'),
        userRatingLabel: lang.tr('work_user_rating'),
        reviewNoteLabel: lang.tr('work_review_note'),
        displayMode: mode,
        gridContentWidth: gridWidth,
        trailingActions: trailingActions,
        coverBuilder: (width) => fallbackCover(
          width,
          WorkListenStatus.tryFromWireValue(peer?.listenStatus),
          sourceLabel: label,
          duration: duration,
        ),
      );
    }
    return CollectionCardSurface(
      onTap: work.remoteOffline && !selectionMode ? null : onTap,
      onLongPress: onLongPress,
      selectionMode: selectionMode,
      grid: gridWidth != null,
      child: work.available
          ? content
          : ColorFiltered(
              colorFilter: unavailableCollectionWorkColorFilter,
              child: content,
            ),
    );
  }
}

class _OnlineCollectionWorkContent extends ConsumerWidget {
  const _OnlineCollectionWorkContent({
    required this.online,
    required this.coverOverlay,
    required this.selected,
    required this.displayMode,
    required this.gridContentWidth,
    required this.trailingActions,
  });

  final AsmrWork online;
  final Widget coverOverlay;
  final bool selected;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;
  final Widget? trailingActions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(asmrLibraryControllerProvider);
    final status = controller == null
        ? online.listenStatus
        : ref.watch(
            asmrLibraryGlobalStateProvider.select(
              (state) => state.hasValue
                  ? readAsmrWorkReviewDraft(controller, online).listenStatus
                  : online.listenStatus,
            ),
          );
    return AsmrWorkCardContent(
      work: status == online.listenStatus
          ? online
          : online.copyWith(
              listenStatus: status,
              clearListenStatus: status == null,
            ),
      coverOverlay: coverOverlay,
      selected: selected,
      displayMode: displayMode,
      gridContentWidth: gridContentWidth,
      trailingActions: trailingActions,
    );
  }
}

class SelectableCollectionCover extends StatelessWidget {
  const SelectableCollectionCover({
    super.key,
    required this.id,
    required this.selected,
    required this.child,
  });
  final String id;
  final bool selected;
  final Widget child;
  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      child,
      Positioned(
        right: -2,
        bottom: -2,
        child: SelectionCheckmark(
          indicatorKey: ValueKey('collection_selection_$id'),
          isSelected: selected,
        ),
      ),
    ],
  );
}
