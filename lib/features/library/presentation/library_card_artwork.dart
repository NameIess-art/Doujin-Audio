import 'library_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/app_styles.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/presentation/element_action_menu.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../application/cover_artwork_cache_service.dart';
import 'library_cover_ui_controller.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/duration_overlay.dart';
import '../../../core/widgets/work_listen_status_badge.dart';
import '../../../core/widgets/page_translation_scope.dart';
import '../../../core/translation/text_translation_service.dart';

import 'library_tab_tree_widgets.dart';

Future<String?> deferLibraryCardCoverLookup({
  required bool Function() isMounted,
  required Future<String?> Function() lookup,
}) {
  final completer = Completer<String?>();
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!isMounted()) {
      completer.complete(null);
      return;
    }
    unawaited(
      lookup().then(completer.complete, onError: completer.completeError),
    );
  });
  return completer.future;
}

class LibraryCoverThumbnail extends ConsumerStatefulWidget {
  const LibraryCoverThumbnail({
    super.key,
    required this.folderPath,
    this.width = 82,
    this.duration,
  });

  final String folderPath;
  final double width;
  final Duration? duration;

  @override
  ConsumerState<LibraryCoverThumbnail> createState() =>
      _LibraryCoverThumbnailState();
}

class _LibraryCoverThumbnailState extends ConsumerState<LibraryCoverThumbnail> {
  Future<String?>? _coverPathFuture;
  String? _lastFolderPath;
  Object? _lastCoverRevision;
  CoverArtworkCacheService? _observedCache;
  String? _observedScope;
  ValueListenable<int>? _scopeListenable;

  ValueListenable<int> _listenableFor(
    CoverArtworkCacheService cache,
    String scope,
  ) {
    if (!identical(_observedCache, cache) ||
        _observedScope != scope ||
        _scopeListenable == null) {
      _observedCache = cache;
      _observedScope = scope;
      _scopeListenable = cache.scopeNotifier(scope);
    }
    return _scopeListenable!;
  }

  Future<String?> _coverFutureFor(
    CoverArtworkCacheService cache,
    LibraryCoverUiController coverUi,
    Object coverRevision,
  ) {
    if (_lastFolderPath != widget.folderPath ||
        _lastCoverRevision != coverRevision) {
      _lastFolderPath = widget.folderPath;
      _lastCoverRevision = coverRevision;
      _coverPathFuture =
          cache.cachedFutureForFolder(widget.folderPath) ??
          deferLibraryCardCoverLookup(
            isMounted: () => mounted,
            lookup: () => coverUi.deferredFolderCover(
              widget.folderPath,
              context: context,
            ),
          );
    }
    return _coverPathFuture!;
  }

  @override
  Widget build(BuildContext context) {
    final libraryFacade = ref.read(libraryFacadeProvider);
    final cache = libraryFacade.coverArtworkCacheService;
    final resolution = ref.watch(coverImageResolutionProvider);
    final coverUi = ref.read(libraryCoverUiControllerProvider);
    final width = widget.width;
    final height = width / kStandardCoverAspectRatio;
    final coverCacheWidth = coverThumbnailCacheWidth(
      logicalWidth: width,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      resolution: resolution,
    );
    return ValueListenableBuilder<int>(
      valueListenable: _listenableFor(cache, widget.folderPath),
      builder: (context, revisionToken, _) {
        final coverRevision = (
          cache,
          cache.revisionForScope(widget.folderPath),
          revisionToken,
        );
        final coverPathFuture = _coverFutureFor(cache, coverUi, coverRevision);
        return SizedBox(
          width: width,
          height: height,
          child: Stack(
            children: [
              SizedBox(
                width: width,
                height: height,
                child: CoverArtworkFrame(
                  clipBehavior: Clip.hardEdge,
                  showShadow: false,
                  showBorder: true,
                  borderRadius: BorderRadius.circular(
                    LibraryLikeCardMetrics.coverRadius,
                  ),
                  child: AsyncLocalCoverImage(
                    deferLoadDuringInteraction: true,
                    browseThumbnail: true,
                    onImageError: cache.reportArtworkReadFailure,
                    future: coverPathFuture,
                    requestKey: widget.folderPath,
                    initialPath: libraryFacade.resolvedCoverPathForFolder(
                      widget.folderPath,
                    ),
                    // Discovery caches a missing cover too. Imports, selection and
                    // repair publish scope revisions; no per-card polling is needed.
                    cacheWidth: coverCacheWidth,
                    useDefaultCacheWidth: false,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
              if (widget.duration != null && widget.duration! > Duration.zero)
                Positioned(
                  left: 4,
                  bottom: 4,
                  child: DurationOverlay(duration: widget.duration!),
                ),
            ],
          ),
        );
      },
    );
  }
}

class LibraryTrackCoverThumbnail extends ConsumerStatefulWidget {
  const LibraryTrackCoverThumbnail({
    super.key,
    required this.track,
    this.width = 82,
    this.duration,
  });

  final MusicTrack track;
  final double width;
  final Duration? duration;

  @override
  ConsumerState<LibraryTrackCoverThumbnail> createState() =>
      _LibraryTrackCoverThumbnailState();
}

class _LibraryTrackCoverThumbnailState
    extends ConsumerState<LibraryTrackCoverThumbnail> {
  Future<String?>? _coverPathFuture;
  String? _lastTrackPath;
  Object? _lastCoverRevision;
  CoverArtworkCacheService? _observedCache;
  String? _observedScope;
  ValueListenable<int>? _scopeListenable;

  ValueListenable<int> _listenableFor(
    CoverArtworkCacheService cache,
    String scope,
  ) {
    if (!identical(_observedCache, cache) ||
        _observedScope != scope ||
        _scopeListenable == null) {
      _observedCache = cache;
      _observedScope = scope;
      _scopeListenable = cache.scopeNotifier(scope);
    }
    return _scopeListenable!;
  }

  Future<String?> _coverFutureFor(
    CoverArtworkCacheService cache,
    LibraryCoverUiController coverUi,
    Object coverRevision,
  ) {
    if (_lastTrackPath != widget.track.path ||
        _lastCoverRevision != coverRevision) {
      _lastTrackPath = widget.track.path;
      _lastCoverRevision = coverRevision;
      _coverPathFuture =
          cache.cachedFutureForTrack(widget.track) ??
          deferLibraryCardCoverLookup(
            isMounted: () => mounted,
            lookup: () =>
                coverUi.deferredTrackCover(widget.track, context: context),
          );
    }
    return _coverPathFuture!;
  }

  @override
  Widget build(BuildContext context) {
    final libraryFacade = ref.read(libraryFacadeProvider);
    final cache = libraryFacade.coverArtworkCacheService;
    final resolution = ref.watch(coverImageResolutionProvider);
    final coverUi = ref.read(libraryCoverUiControllerProvider);
    final track = widget.track;
    final scope = cache.coverSearchKeyForTrack(track) ?? track.path;
    final width = widget.width;
    final height = width / kStandardCoverAspectRatio;
    final coverCacheWidth = coverThumbnailCacheWidth(
      logicalWidth: width,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      resolution: resolution,
    );
    return ValueListenableBuilder<int>(
      valueListenable: _listenableFor(cache, scope),
      builder: (context, revisionToken, _) {
        final coverRevision = (
          cache,
          cache.revisionForScope(scope),
          revisionToken,
        );
        final coverPathFuture = _coverFutureFor(cache, coverUi, coverRevision);
        return Stack(
          children: [
            SizedBox(
              width: width,
              height: height,
              child: CoverArtworkFrame(
                clipBehavior: Clip.hardEdge,
                showShadow: false,
                showBorder: true,
                borderRadius: BorderRadius.circular(
                  LibraryLikeCardMetrics.coverRadius,
                ),
                child: AsyncLocalCoverImage(
                  deferLoadDuringInteraction: true,
                  browseThumbnail: true,
                  onImageError: cache.reportArtworkReadFailure,
                  future: coverPathFuture,
                  requestKey: track.path,
                  initialPath: libraryFacade.resolvedCoverPathForTrack(track),
                  cacheWidth: coverCacheWidth,
                  useDefaultCacheWidth: false,
                  fit: BoxFit.cover,
                ),
              ),
            ),
            if (widget.duration != null && widget.duration! > Duration.zero)
              Positioned(
                left: 4,
                bottom: 4,
                child: DurationOverlay(duration: widget.duration!),
              ),
          ],
        );
      },
    );
  }
}

class RootFolderCardContent extends StatelessWidget {
  const RootFolderCardContent({
    super.key,
    required this.folderPath,
    required this.folderName,
    required this.folderDuration,
    this.detail,
    this.detailLoading = false,
    this.detailTarget,
    this.isSelected = false,
    this.isPinned = false,
    this.index,
    this.trailingActions,
    this.displayMode = WorkLibraryDisplayMode.list,
  });

  final String folderPath;
  final String folderName;
  final Duration folderDuration;
  final AudioDetail? detail;
  final bool detailLoading;
  final AudioDetailTarget? detailTarget;
  final bool isSelected;
  final bool isPinned;
  final int? index;
  final Widget? trailingActions;
  final WorkLibraryDisplayMode displayMode;

  @override
  Widget build(BuildContext context) {
    double? cachedCoverWidth;
    Widget? cachedCover;
    Widget coverForWidth(double coverWidth) {
      if (cachedCover != null && cachedCoverWidth == coverWidth) {
        return cachedCover!;
      }
      cachedCoverWidth = coverWidth;
      return cachedCover = LibraryCoverThumbnail(
        folderPath: folderPath,
        width: coverWidth,
      );
    }

    return AudioDetailWorkCardContent(
      title: folderName,
      path: folderPath,
      useWorkTitle: true,
      detailTarget: detailTarget,
      detail: detail,
      detailLoading: detailLoading,
      index: index,
      trailingActions: trailingActions,
      displayMode: displayMode,
      coverBuilder: (coverWidth, detail) {
        final i18n = ProviderScope.containerOf(
          context,
          listen: false,
        ).read(appLanguageProviderInstanceProvider);
        final status = detail?.listenStatus;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            coverForWidth(coverWidth),
            if (status != null)
              Positioned(
                left: 4,
                top: 4,
                child: WorkListenStatusBadge(
                  status: status,
                  label: i18n.tr(workListenStatusTranslationKey(status)),
                ),
              ),
            if ((detail?.duration ?? folderDuration) > Duration.zero)
              Positioned(
                left: 4,
                bottom: 4,
                child: DurationOverlay(
                  duration: detail?.duration ?? folderDuration,
                ),
              ),
            Positioned(
              right: -2,
              bottom: -2,
              child: LibrarySelectionIndicator(
                path: folderPath,
                isSelected: isSelected,
              ),
            ),
            Positioned(
              right: -2,
              top: -2,
              child: LibraryPinnedIndicator(
                isPinned: isPinned,
                path: folderPath,
              ),
            ),
          ],
        );
      },
    );
  }
}

class AudioDetailWorkCardContent extends ConsumerWidget {
  const AudioDetailWorkCardContent({
    super.key,
    required this.title,
    required this.path,
    this.titleFileName = false,
    this.useWorkTitle = false,
    this.detailTarget,
    required this.detail,
    required this.detailLoading,
    required this.coverBuilder,
    this.index,
    this.trailingActions,
    this.displayMode = WorkLibraryDisplayMode.list,
  });

  final String title;
  final String path;
  final bool titleFileName;
  final bool useWorkTitle;
  final AudioDetailTarget? detailTarget;
  final AudioDetail? detail;
  final bool detailLoading;
  final Widget Function(double coverWidth, AudioDetail? detail) coverBuilder;
  final int? index;
  final Widget? trailingActions;
  final WorkLibraryDisplayMode displayMode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final detailState = detailTarget == null
        ? null
        : ref.watch(libraryDetailForTargetProvider(detailTarget!));
    final detail = detailState?.value ?? this.detail;
    final detailLoading = detailState?.isLoading ?? this.detailLoading;
    final workNameDisplay = useWorkTitle
        ? ref.watch(workNameDisplayProvider)
        : null;

    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    return LibraryLikeMetadataWorkCardContent(
      title:
          workNameDisplay?.resolve(
            workTitle: detail?.workTitle,
            folderName: title,
          ) ??
          title,
      titleFileName: titleFileName,
      metadata: _audioDetailMetadata(detail, title: title, path: path),
      voiceActorLabel: i18n.tr('card_info_voice_actors'),
      circleLabel: i18n.tr('library_category_circles'),
      tagsLabel: i18n.tr('library_category_tags'),
      releaseDateLabel: i18n.tr('card_info_release_date'),
      ratingLabel: i18n.tr('card_info_rating'),
      userRatingLabel: i18n.tr('work_user_rating'),
      reviewNoteLabel: i18n.tr('work_review_note'),
      elementBuilder: ElementActionMenu.workCard,
      loading: detailLoading || detail == null,
      trailingActions: trailingActions,
      displayMode: displayMode,
      coverBuilder: (coverWidth) => coverBuilder(coverWidth, detail),
    );
  }
}

class SingleAudioFileCardContent extends ConsumerWidget {
  const SingleAudioFileCardContent({
    super.key,
    required this.title,
    required this.path,
    this.isPinned = false,
    this.isSelected = false,
    this.detail,
    this.detailLoading = false,
    this.detailTarget,
    this.trailingActions,
    this.displayMode = WorkLibraryDisplayMode.list,
  });

  final String title;
  final String path;
  final bool isPinned;
  final bool isSelected;
  final AudioDetail? detail;
  final bool detailLoading;
  final AudioDetailTarget? detailTarget;
  final Widget? trailingActions;
  final WorkLibraryDisplayMode displayMode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final detailState = detailTarget == null
        ? null
        : ref.watch(libraryDetailForTargetProvider(detailTarget!));
    final detail = detailState?.value ?? this.detail;
    final detailLoading = detailState?.isLoading ?? this.detailLoading;
    final metadata = _audioDetailMetadata(detail, title: title, path: path);
    final parts = textTranslationText(title, fileName: true);
    return WorkPageTranslationBuilder(
      texts: [
        parts.source,
        if (!detailLoading && detail != null) ...metadata.tags,
      ],
      builder: (context, translate, _) {
        final resolvedMetadata = detailLoading
            ? LibraryLikeInfoMetadata(workCode: metadata.workCode)
            : metadata;
        final status = detail?.listenStatus;
        final pinLeading = AnimatedPadding(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : kAppMotionFast,
          curve: kAppSpringCurve,
          padding: EdgeInsets.only(right: isPinned ? AppSpacing.xs : 0),
          child: AnimatedSize(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : kAppMotionFast,
            curve: kAppSpringCurve,
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: isPinned ? 22 : 0,
              height: LibraryLikeCardMetrics.contentHeight / 5,
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                minWidth: 22,
                maxWidth: 22,
                minHeight: 22,
                maxHeight: 22,
                child: LibraryPinnedIndicator(path: path, isPinned: isPinned),
              ),
            ),
          ),
        );
        final titleLeading = status == null
            ? pinLeading
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  pinLeading,
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: WorkListenStatusBadge(
                      status: status,
                      label: i18n.tr(workListenStatusTranslationKey(status)),
                    ),
                  ),
                ],
              );
        final translatedTitle = '${translate(parts.source)}${parts.suffix}';
        // The text content bounds the selection overlay inside lazy lists.
        return Stack(
          clipBehavior: Clip.none,
          children: [
            if (displayMode == WorkLibraryDisplayMode.grid)
              LibraryLikeSingleAudioGridCardContent(
                title: translatedTitle,
                metadata: resolvedMetadata,
                voiceActorLabel: i18n.tr('card_info_voice_actors'),
                circleLabel: i18n.tr('library_category_circles'),
                tagsLabel: i18n.tr('library_category_tags'),
                releaseDateLabel: i18n.tr('card_info_release_date'),
                ratingLabel: i18n.tr('card_info_rating'),
                userRatingLabel: i18n.tr('work_user_rating'),
                reviewNoteLabel: i18n.tr('work_review_note'),
                translateTag: translate,
                elementBuilder: ElementActionMenu.workCard,
                loading: detailLoading || detail == null,
                titleLeading: titleLeading,
              )
            else
              LibraryLikeSingleAudioCardContent(
                title: translatedTitle,
                lines: buildLibraryLikeInfoLines(
                  metadata: resolvedMetadata,
                  voiceActorLabel: i18n.tr('card_info_voice_actors'),
                  circleLabel: i18n.tr('library_category_circles'),
                  tagsLabel: i18n.tr('library_category_tags'),
                  releaseDateLabel: i18n.tr('card_info_release_date'),
                  ratingLabel: i18n.tr('card_info_rating'),
                  userRatingLabel: i18n.tr('work_user_rating'),
                  reviewNoteLabel: i18n.tr('work_review_note'),
                  translateTag: translate,
                ),
                trailingActions: trailingActions,
                titleLeading: titleLeading,
                elementBuilder: ElementActionMenu.workCard,
              ),
            Positioned(
              left: -2,
              bottom: -2,
              child: LibrarySelectionIndicator(
                path: path,
                isSelected: isSelected,
              ),
            ),
          ],
        );
      },
    );
  }
}

class SingleMediaFileCardContent extends StatelessWidget {
  const SingleMediaFileCardContent({
    super.key,
    required this.track,
    required this.title,
    this.detail,
    this.detailLoading = false,
    this.detailTarget,
    this.isSelected = false,
    this.isPinned = false,
    this.index,
    this.trailingActions,
    this.displayMode = WorkLibraryDisplayMode.list,
  });

  final MusicTrack track;
  final String title;
  final AudioDetail? detail;
  final bool detailLoading;
  final AudioDetailTarget? detailTarget;
  final bool isSelected;
  final bool isPinned;
  final int? index;
  final Widget? trailingActions;
  final WorkLibraryDisplayMode displayMode;

  @override
  Widget build(BuildContext context) {
    double? cachedCoverWidth;
    Widget? cachedCover;
    Widget coverForWidth(double coverWidth) {
      if (cachedCover != null && cachedCoverWidth == coverWidth) {
        return cachedCover!;
      }
      cachedCoverWidth = coverWidth;
      return cachedCover = LibraryTrackCoverThumbnail(
        track: track,
        width: coverWidth,
      );
    }

    return AudioDetailWorkCardContent(
      title: title,
      path: track.path,
      titleFileName: true,
      detailTarget: detailTarget,
      detail: detail,
      detailLoading: detailLoading,
      index: index,
      trailingActions: trailingActions,
      displayMode: displayMode,
      coverBuilder: (coverWidth, detail) {
        final i18n = ProviderScope.containerOf(
          context,
          listen: false,
        ).read(appLanguageProviderInstanceProvider);
        final status = detail?.listenStatus;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            coverForWidth(coverWidth),
            if (status != null)
              Positioned(
                left: 4,
                top: 4,
                child: WorkListenStatusBadge(
                  status: status,
                  label: i18n.tr(workListenStatusTranslationKey(status)),
                ),
              ),
            if ((detail?.duration ?? track.duration) > Duration.zero)
              Positioned(
                left: 4,
                bottom: 4,
                child: DurationOverlay(
                  duration: detail?.duration ?? track.duration,
                ),
              ),
            Positioned(
              right: -2,
              bottom: -2,
              child: LibrarySelectionIndicator(
                path: track.path,
                isSelected: isSelected,
              ),
            ),
            Positioned(
              right: -2,
              top: -2,
              child: LibraryPinnedIndicator(
                isPinned: isPinned,
                path: track.path,
              ),
            ),
          ],
        );
      },
    );
  }
}

LibraryLikeInfoMetadata _audioDetailMetadata(
  AudioDetail? detail, {
  required String title,
  required String path,
}) {
  final savedCode = detail?.rjCode.trim() ?? '';
  return LibraryLikeInfoMetadata(
    voiceActors: detail?.voiceActors ?? const [],
    circleName: detail?.circleName ?? '',
    workCode: savedCode.isNotEmpty
        ? savedCode
        : AudioDetail.findRjCodeInText(title) ??
              AudioDetail.findRjCodeInText(path) ??
              '',
    tags: detail?.tags ?? const [],
    releaseDate: detail?.releaseDate,
    rating: detail?.rating,
    userRating: detail?.userRating,
    hasReviewNote: detail?.reviewText.trim().isNotEmpty ?? false,
  );
}
