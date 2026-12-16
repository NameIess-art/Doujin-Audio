import 'library_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/presentation/element_action_menu.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../settings/application/settings_state.dart';
import '../application/cover_artwork_cache_service.dart';
import '../application/library_facade.dart';
import '../domain/library_work_index.dart';
import 'library_cover_ui_controller.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/duration_overlay.dart';
import '../../../core/widgets/work_listen_status_badge.dart';
import '../../../core/widgets/page_translation_scope.dart';
import '../../../core/translation/text_translation_service.dart';

import '../../../core/widgets/animated_reorder.dart';
import '../../../core/widgets/selection_checkmark.dart';
import '../../../core/media/path_matcher.dart';

class LibrarySelectionIndicator extends StatelessWidget {
  const LibrarySelectionIndicator({
    super.key,
    this.path,
    this.isSelected = true,
  });

  final String? path;
  final bool isSelected;

  @override
  Widget build(BuildContext context) {
    final path = this.path;
    return SelectionCheckmark(
      indicatorKey: path == null
          ? const ValueKey<String>('library_selection_indicator')
          : ValueKey<String>(
              'library_selection_indicator_${PathMatcher.normalize(path)}',
            ),
      isSelected: isSelected,
    );
  }
}

class LibraryPinnedIndicator extends StatefulWidget {
  const LibraryPinnedIndicator({super.key, this.path, this.isPinned = true});

  final String? path;
  final bool isPinned;

  @override
  State<LibraryPinnedIndicator> createState() => _LibraryPinnedIndicatorState();
}

class _LibraryPinnedIndicatorState extends State<LibraryPinnedIndicator> {
  bool _wasEverPinned = false;
  bool _animateInitialMount = false;

  @override
  void initState() {
    super.initState();
    _wasEverPinned = widget.isPinned;
  }

  @override
  void didUpdateWidget(covariant LibraryPinnedIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPinned && !_wasEverPinned) {
      _wasEverPinned = true;
      _animateInitialMount = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isPinned && !_wasEverPinned) {
      return const SizedBox.shrink();
    }
    final cs =
        WorkCardThemeScope.readOf(context)?.colorScheme ??
        Theme.of(context).colorScheme;
    final path = widget.path;
    final normalizedPath = path == null ? null : PathMatcher.normalize(path);
    return IgnorePointer(
      child: ExcludeSemantics(
        child: AppDeferredFade(
          visible: widget.isPinned,
          animateInitial: _animateInitialMount,
          fadeInDuration: kAppMotionFast,
          waitFor: AnimatedReorder.animationOf(context),
          child: Container(
            key: normalizedPath == null
                ? const ValueKey<String>('library_pinned')
                : ValueKey<String>('library_pinned_$normalizedPath'),
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: cs.primary,
              border: Border.all(color: cs.surface, width: 2),
            ),
            child: Icon(Icons.push_pin_rounded, size: 13, color: cs.onPrimary),
          ),
        ),
      ),
    );
  }
}

/// Shares list-level display settings so scrolling cards avoid per-card
/// Riverpod subscriptions and redundant [MediaQuery] lookups.
class LibraryCardRenderScope extends InheritedWidget {
  const LibraryCardRenderScope({
    super.key,
    required this.i18n,
    required this.language,
    required this.workNameDisplay,
    required this.coverResolution,
    required this.devicePixelRatio,
    required super.child,
  });

  final AppLanguageProvider i18n;
  final AppLanguage language;
  final WorkNameDisplay workNameDisplay;
  final CoverImageResolution coverResolution;
  final double devicePixelRatio;

  static LibraryCardRenderScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LibraryCardRenderScope>();

  @override
  bool updateShouldNotify(LibraryCardRenderScope oldWidget) =>
      language != oldWidget.language ||
      workNameDisplay != oldWidget.workNameDisplay ||
      coverResolution != oldWidget.coverResolution ||
      devicePixelRatio != oldWidget.devicePixelRatio ||
      !identical(i18n, oldWidget.i18n);
}

class PreparedLibraryCardScope extends InheritedWidget {
  const PreparedLibraryCardScope({
    super.key,
    required this.work,
    required super.child,
  });
  final LibraryWorkRecord work;

  static Widget forTarget({
    required AudioDetailTarget target,
    required Widget child,
  }) => Consumer(
    child: child,
    builder: (context, ref, child) {
      final facade = ref.watch(libraryFacadeProvider);
      if (!facade.supportsPreparedWorkIndex) return child!;
      final current = ref.watch(preparedLibraryWorkProvider(target));
      final work = current.hasValue
          ? current.value
          : facade.resolvedPreparedWork(target);
      return work == null
          ? child!
          : PreparedLibraryCardScope(work: work, child: child!);
    },
  );

  static LibraryWorkRecord? forPath(BuildContext context, String path) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<PreparedLibraryCardScope>();
    return scope?.work.target.targetPath == path ? scope?.work : null;
  }

  @override
  bool updateShouldNotify(PreparedLibraryCardScope oldWidget) =>
      !identical(work, oldWidget.work);
}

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

Widget _buildPreparedCoverThumbnail({
  required BuildContext context,
  required LibraryWorkRecord prepared,
  required double width,
  required Duration? duration,
  required double devicePixelRatio,
  required CoverImageResolution resolution,
}) {
  final height = width / kStandardCoverAspectRatio;
  final cardScope = WorkCardThemeScope.readOf(context);
  final tokens =
      cardScope?.theme?.extension<AppDesignTokens>() ??
      AppDesignTokens.of(context);
  final borderColor = cardScope != null
      ? appOverlayBorderColor(cardScope.colorScheme, tokens)
      : null;
  final primaryColor = cardScope?.colorScheme.primary;
  final cover = CoverArtworkFrame(
    clipBehavior: Clip.hardEdge,
    showShadow: false,
    showBorder: true,
    borderColor: borderColor,
    child: LocalCoverImage(
      browseThumbnail: true,
      loadDuringFastScroll: true,
      path: prepared.thumbnailPath,
      cacheWidth: coverThumbnailCacheWidth(
        logicalWidth: width,
        devicePixelRatio: devicePixelRatio,
        resolution: resolution,
      ),
      useDefaultCacheWidth: false,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.low,
      onImageError: (path) => ProviderScope.containerOf(context, listen: false)
          .read(libraryFacadeProvider)
          .coverArtworkCacheService
          .reportArtworkReadFailure(path),
      fallbackBuilder: (_) => CoverFallbackArtwork(
        iconSize: math.min(width, height),
        primaryColor: primaryColor,
        devicePixelRatio: devicePixelRatio,
      ),
    ),
  );
  return SizedBox(
    width: width,
    height: height,
    child: duration != null && duration > Duration.zero
        ? Stack(
            children: [
              Positioned.fill(child: cover),
              Positioned(
                left: 4,
                bottom: 4,
                child: DurationOverlay(duration: duration),
              ),
            ],
          )
        : cover,
  );
}

class LibraryCoverThumbnail extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final prepared = PreparedLibraryCardScope.forPath(context, folderPath);
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    if (prepared != null && renderScope != null) {
      return _buildPreparedCoverThumbnail(
        context: context,
        prepared: prepared,
        width: width,
        duration: duration,
        devicePixelRatio: renderScope.devicePixelRatio,
        resolution: renderScope.coverResolution,
      );
    }
    return _LibraryCoverThumbnailView(
      requestKey: folderPath,
      width: width,
      duration: duration,
      wrapRootSizedBox: true,
      scopeFor: (_) => folderPath,
      initialPathFor: (facade) => facade.resolvedCoverPathForFolder(folderPath),
      cachedFutureFor: (cache) => cache.cachedFutureForFolder(folderPath),
      deferredLookup: (coverUi, context) =>
          coverUi.deferredFolderCover(folderPath, context: context),
    );
  }
}

class LibraryTrackCoverThumbnail extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final prepared = PreparedLibraryCardScope.forPath(context, track.path);
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    if (prepared != null && renderScope != null) {
      return _buildPreparedCoverThumbnail(
        context: context,
        prepared: prepared,
        width: width,
        duration: duration,
        devicePixelRatio: renderScope.devicePixelRatio,
        resolution: renderScope.coverResolution,
      );
    }
    return _LibraryCoverThumbnailView(
      requestKey: track.path,
      width: width,
      duration: duration,
      wrapRootSizedBox: false,
      scopeFor: (cache) => cache.coverSearchKeyForTrack(track) ?? track.path,
      initialPathFor: (facade) => facade.resolvedCoverPathForTrack(track),
      cachedFutureFor: (cache) => cache.cachedFutureForTrack(track),
      deferredLookup: (coverUi, context) =>
          coverUi.deferredTrackCover(track, context: context),
    );
  }
}

class _LibraryCoverThumbnailView extends ConsumerStatefulWidget {
  const _LibraryCoverThumbnailView({
    required this.requestKey,
    required this.width,
    required this.duration,
    required this.wrapRootSizedBox,
    required this.scopeFor,
    required this.initialPathFor,
    required this.cachedFutureFor,
    required this.deferredLookup,
  });

  final String requestKey;
  final double width;
  final Duration? duration;
  final bool wrapRootSizedBox;
  final String Function(CoverArtworkCacheService cache) scopeFor;
  final String? Function(LibraryFacade facade) initialPathFor;
  final Future<String?>? Function(CoverArtworkCacheService cache)
  cachedFutureFor;
  final Future<String?> Function(
    LibraryCoverUiController coverUi,
    BuildContext context,
  )
  deferredLookup;

  @override
  ConsumerState<_LibraryCoverThumbnailView> createState() =>
      _LibraryCoverThumbnailViewState();
}

class _LibraryCoverThumbnailViewState
    extends ConsumerState<_LibraryCoverThumbnailView> {
  Future<String?>? _coverPathFuture;
  String? _lastRequestKey;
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
    if (_lastRequestKey != widget.requestKey ||
        _lastCoverRevision != coverRevision) {
      _lastRequestKey = widget.requestKey;
      _lastCoverRevision = coverRevision;
      _coverPathFuture =
          widget.cachedFutureFor(cache) ??
          deferLibraryCardCoverLookup(
            isMounted: () => mounted,
            lookup: () => widget.deferredLookup(coverUi, context),
          );
    }
    return _coverPathFuture!;
  }

  @override
  Widget build(BuildContext context) {
    final facade = ref.read(libraryFacadeProvider);
    final prepared =
        PreparedLibraryCardScope.forPath(context, widget.requestKey) ??
        facade.resolvedPreparedWork(
          widget.wrapRootSizedBox
              ? AudioDetailTarget.libraryRootFolder(widget.requestKey)
              : AudioDetailTarget.singleAudioFile(widget.requestKey),
        );
    if (prepared != null) {
      final renderScope = LibraryCardRenderScope.maybeOf(context);
      final CoverImageResolution resolution =
          renderScope?.coverResolution ??
          ref.watch(coverImageResolutionProvider);
      return _buildPreparedCoverThumbnail(
        context: context,
        prepared: prepared,
        width: widget.width,
        duration: widget.duration,
        devicePixelRatio:
            renderScope?.devicePixelRatio ??
            MediaQuery.devicePixelRatioOf(context),
        resolution: resolution,
      );
    }
    final libraryFacade = ref.read(libraryFacadeProvider);
    final cache = libraryFacade.coverArtworkCacheService;
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    final CoverImageResolution resolution =
        renderScope?.coverResolution ?? ref.watch(coverImageResolutionProvider);
    final coverUi = ref.read(libraryCoverUiControllerProvider);
    final scope = widget.scopeFor(cache);
    final width = widget.width;
    final height = width / kStandardCoverAspectRatio;
    final fallbackIconSize = math.min(width, height);
    final coverCacheWidth = coverThumbnailCacheWidth(
      logicalWidth: width,
      devicePixelRatio:
          renderScope?.devicePixelRatio ??
          MediaQuery.devicePixelRatioOf(context),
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
        final stack = Stack(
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
                  loadDuringFastScroll: true,
                  onImageError: cache.reportArtworkReadFailure,
                  future: coverPathFuture,
                  requestKey: widget.requestKey,
                  initialPath: widget.initialPathFor(libraryFacade),
                  cacheWidth: coverCacheWidth,
                  useDefaultCacheWidth: false,
                  fit: BoxFit.cover,
                  fallbackBuilder: (_) =>
                      CoverFallbackArtwork(iconSize: fallbackIconSize),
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
        return widget.wrapRootSizedBox
            ? SizedBox(width: width, height: height, child: stack)
            : stack;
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
    this.gridContentWidth,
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
  final double? gridContentWidth;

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
      gridContentWidth: gridContentWidth,
      coverBuilder: (coverWidth, detail) {
        final AppLanguageProvider i18n =
            LibraryCardRenderScope.maybeOf(context)?.i18n ??
            ProviderScope.containerOf(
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

class AudioDetailWorkCardContent extends StatelessWidget {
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
    this.gridContentWidth,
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
  final double? gridContentWidth;

  Widget _buildContent({
    required AppLanguageProvider i18n,
    required AudioDetail? detail,
    required bool detailLoading,
    required WorkNameDisplay? workNameDisplay,
  }) => LibraryLikeMetadataWorkCardContent(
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
    gridContentWidth: gridContentWidth,
    coverBuilder: (coverWidth) => coverBuilder(coverWidth, detail),
  );

  @override
  Widget build(BuildContext context) {
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    final prepared = PreparedLibraryCardScope.forPath(context, path);
    if (renderScope != null && (prepared != null || detailTarget == null)) {
      final resolvedDetail = prepared == null
          ? detail
          : prepared.detail ?? AudioDetail.empty(prepared.target);
      return _buildContent(
        i18n: renderScope.i18n,
        detail: resolvedDetail,
        detailLoading: prepared != null ? false : detailLoading,
        workNameDisplay: useWorkTitle ? renderScope.workNameDisplay : null,
      );
    }
    return _ConsumerAudioDetailWorkCardContent(
      parent: this,
      renderScope: renderScope,
      prepared: prepared,
    );
  }
}

class _ConsumerAudioDetailWorkCardContent extends ConsumerWidget {
  const _ConsumerAudioDetailWorkCardContent({
    required this.parent,
    required this.renderScope,
    required this.prepared,
  });

  final AudioDetailWorkCardContent parent;
  final LibraryCardRenderScope? renderScope;
  final LibraryWorkRecord? prepared;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (renderScope == null) ref.watch(appLanguageStateProvider);
    final detailState = parent.detailTarget == null || prepared != null
        ? null
        : ref.watch(libraryDetailForTargetProvider(parent.detailTarget!));
    final detail = prepared == null
        ? detailState?.value ?? parent.detail
        : prepared!.detail ?? AudioDetail.empty(prepared!.target);
    final detailLoading = prepared != null
        ? false
        : detailState?.isLoading ?? parent.detailLoading;
    final workNameDisplay = parent.useWorkTitle
        ? (renderScope?.workNameDisplay ?? ref.watch(workNameDisplayProvider))
        : null;
    final AppLanguageProvider i18n =
        renderScope?.i18n ??
        ProviderScope.containerOf(
          context,
          listen: false,
        ).read(appLanguageProviderInstanceProvider);
    return parent._buildContent(
      i18n: i18n,
      detail: detail,
      detailLoading: detailLoading,
      workNameDisplay: workNameDisplay,
    );
  }
}

class SingleAudioFileCardContent extends StatelessWidget {
  const SingleAudioFileCardContent({
    super.key,
    required this.title,
    required this.path,
    this.duration,
    this.isPinned = false,
    this.isSelected = false,
    this.detail,
    this.detailLoading = false,
    this.detailTarget,
    this.trailingActions,
    this.displayMode = WorkLibraryDisplayMode.list,
    this.gridContentWidth,
  });

  final String title;
  final String path;
  final Duration? duration;
  final bool isPinned;
  final bool isSelected;
  final AudioDetail? detail;
  final bool detailLoading;
  final AudioDetailTarget? detailTarget;
  final Widget? trailingActions;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;

  Widget _buildContent(
    BuildContext context, {
    required AppLanguageProvider i18n,
    required AudioDetail? detail,
    required bool detailLoading,
  }) {
    final resolvedDuration = (detail?.duration ?? Duration.zero) > Duration.zero
        ? detail!.duration
        : (duration != null && duration! > Duration.zero ? duration : null);
    final metadata = _audioDetailMetadata(
      detail,
      title: title,
      path: path,
      duration: resolvedDuration,
    );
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
                durationLabel: i18n.tr('card_info_duration'),
                translateTag: translate,
                elementBuilder: ElementActionMenu.workCard,
                loading: detailLoading || detail == null,
                titleLeading: titleLeading,
                trailingActions: trailingActions,
                contentWidth: gridContentWidth,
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
                  durationLabel: i18n.tr('card_info_duration'),
                  translateTag: translate,
                ),
                trailingActions: trailingActions,
                titleLeading: titleLeading,
                elementBuilder: ElementActionMenu.workCard,
              ),
            Positioned(
              left: displayMode == WorkLibraryDisplayMode.grid ? null : -2,
              right: displayMode == WorkLibraryDisplayMode.grid ? -2 : null,
              top: displayMode == WorkLibraryDisplayMode.grid ? -2 : null,
              bottom: displayMode == WorkLibraryDisplayMode.grid ? null : -2,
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

  @override
  Widget build(BuildContext context) {
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    final prepared = PreparedLibraryCardScope.forPath(context, path);
    if (renderScope != null && (prepared != null || detailTarget == null)) {
      final resolvedDetail = prepared == null
          ? detail
          : prepared.detail ?? AudioDetail.empty(prepared.target);
      return _buildContent(
        context,
        i18n: renderScope.i18n,
        detail: resolvedDetail,
        detailLoading: prepared != null ? false : detailLoading,
      );
    }
    return _ConsumerSingleAudioFileCardContent(
      parent: this,
      renderScope: renderScope,
      prepared: prepared,
    );
  }
}

class _ConsumerSingleAudioFileCardContent extends ConsumerWidget {
  const _ConsumerSingleAudioFileCardContent({
    required this.parent,
    required this.renderScope,
    required this.prepared,
  });

  final SingleAudioFileCardContent parent;
  final LibraryCardRenderScope? renderScope;
  final LibraryWorkRecord? prepared;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (renderScope == null) ref.watch(appLanguageStateProvider);
    final AppLanguageProvider i18n =
        renderScope?.i18n ??
        ProviderScope.containerOf(
          context,
          listen: false,
        ).read(appLanguageProviderInstanceProvider);
    final detailState = parent.detailTarget == null || prepared != null
        ? null
        : ref.watch(libraryDetailForTargetProvider(parent.detailTarget!));
    final detail = prepared == null
        ? detailState?.value ?? parent.detail
        : prepared!.detail ?? AudioDetail.empty(prepared!.target);
    final detailLoading = prepared != null
        ? false
        : detailState?.isLoading ?? parent.detailLoading;
    return parent._buildContent(
      context,
      i18n: i18n,
      detail: detail,
      detailLoading: detailLoading,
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
    this.gridContentWidth,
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
  final double? gridContentWidth;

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
      gridContentWidth: gridContentWidth,
      coverBuilder: (coverWidth, detail) {
        final AppLanguageProvider i18n =
            LibraryCardRenderScope.maybeOf(context)?.i18n ??
            ProviderScope.containerOf(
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
  Duration? duration,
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
    duration: duration,
  );
}
