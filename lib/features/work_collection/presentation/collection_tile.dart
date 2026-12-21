import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/presentation/element_action_menu.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/duration_overlay.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../asmr/presentation/asmr_tab.dart'
    show AsmrWorkCover, AsmrWorkCardContent;
import '../../library/presentation/library_card_artwork.dart';
import '../../../core/widgets/selection_checkmark.dart';
import '../../library/presentation/remote_source_sheets.dart'
    show RemoteWorkCardCover;
import '../../library/presentation/library_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import '../domain/collection_work.dart';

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
          if (sourceLabel != null)
            Positioned(
              left: 4,
              right: 4,
              top: 4,
              child: Align(
                alignment: AlignmentDirectional.topStart,
                child: Tooltip(
                  message: sourceLabel,
                  child: CoverOverlayLabel(label: sourceLabel),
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
    this.local = false,
    this.grid = false,
  });
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selectionMode, local, grid;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    const shape = LibraryLikeCardMetrics.cardShape;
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
        hoverWhileScrolling: local,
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
    this.trailingActions,
  });
  final CollectionWork work;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selected, selectionMode;
  final double? gridWidth;
  final Widget? trailingActions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = gridWidth == null
        ? WorkLibraryDisplayMode.list
        : WorkLibraryDisplayMode.grid;
    final Widget content;
    if (work.online case final online?) {
      content = AsmrWorkCardContent(
        work: online,
        selected: selected,
        displayMode: mode,
        gridContentWidth: gridWidth,
        trailingActions: trailingActions,
      );
    } else if (work.target case final target?) {
      final renderScope = LibraryCardRenderScope.maybeOf(context);
      final title = work.displayTitle(
        renderScope != null
            ? renderScope.workNameDisplay
            : ref.watch(workNameDisplayProvider),
      );
      final library = ref.read(libraryFacadeProvider);
      final prepared = library.resolvedPreparedWork(target);
      final detail = prepared?.detail ?? library.resolvedAudioDetail(target);
      final Widget localContent;
      if (target.isLibraryRootFolder) {
        localContent = RootFolderCardContent(
          folderName: title,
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
        final useFeatured =
            track != null &&
            (track.isVideo ||
                (prepared != null
                    ? prepared.thumbnailPath != null
                    : hasDisplayableCoverArtwork(
                        track,
                        library.resolvedCoverPathForTrack(track),
                      )));
        localContent = useFeatured
            ? SingleMediaFileCardContent(
                track: track,
                title: title,
                detail: detail,
                detailTarget: target,
                isSelected: selected,
                displayMode: mode,
                gridContentWidth: gridWidth,
                trailingActions: trailingActions,
              )
            : SingleAudioFileCardContent(
                title: title,
                path: target.targetPath,
                duration:
                    track?.duration ??
                    (prepared != null
                        ? Duration(milliseconds: prepared.durationMs)
                        : null),
                detail: detail,
                detailTarget: target,
                isSelected: selected,
                displayMode: mode,
                gridContentWidth: gridWidth,
                trailingActions: trailingActions,
              );
      }
      content = prepared != null
          ? PreparedLibraryCardScope(work: prepared, child: localContent)
          : localContent;
    } else {
      final renderScope = LibraryCardRenderScope.maybeOf(context);
      final lang = renderScope != null
          ? renderScope.i18n
          : ref.watch(appLanguageProviderInstanceProvider);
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
          : source ?? lang.tr('collection_remote');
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
        coverBuilder: (width) => SelectableCollectionCover(
          id: work.id,
          selected: selected,
          child: collectionCover(
            work,
            width,
            sourceLabel: work.isRemote ? label : null,
          ),
        ),
      );
    }
    return CollectionCardSurface(
      onTap: work.remoteOffline ? null : onTap,
      onLongPress: work.remoteOffline ? null : onLongPress,
      local: work.isLocal,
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
