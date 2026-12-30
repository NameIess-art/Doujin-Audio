import 'library_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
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
  const LibraryPinnedIndicator({
    super.key,
    this.path,
    this.inline = false,
    this.isPinned = true,
  });

  final String? path;
  final bool inline;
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
              border: widget.inline
                  ? null
                  : Border.all(color: cs.surface, width: 2),
            ),
            child: Icon(Icons.push_pin_rounded, size: 13, color: cs.onPrimary),
          ),
        ),
      ),
    );
  }
}

/// Shares list-level display settings so scrolling cards avoid per-card
/// Riverpod subscriptions, repeated [i18n.tr] map lookups, and redundant
/// [MediaQuery] lookups.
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

  static LibraryCardRenderScope? readOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<LibraryCardRenderScope>();

  LibraryCardLabels get labels => _LibraryCardLabelsCache.resolve(i18n, language);

  @override
  bool updateShouldNotify(LibraryCardRenderScope oldWidget) =>
      language != oldWidget.language ||
      workNameDisplay != oldWidget.workNameDisplay ||
      coverResolution != oldWidget.coverResolution ||
      devicePixelRatio != oldWidget.devicePixelRatio ||
      !identical(i18n, oldWidget.i18n);
}

final class LibraryCardLabels {
  LibraryCardLabels(AppLanguageProvider i18n)
    : voiceActors = i18n.tr('card_info_voice_actors'),
      circles = i18n.tr('library_category_circles'),
      tags = i18n.tr('library_category_tags'),
      releaseDate = i18n.tr('card_info_release_date'),
      rating = i18n.tr('card_info_rating'),
      userRating = i18n.tr('work_user_rating'),
      reviewNote = i18n.tr('work_review_note'),
      duration = i18n.tr('card_info_duration'),
      add = i18n.tr('add'),
      play = i18n.tr('play'),
      remove = i18n.tr('remove'),
      removeAudioFolder = i18n.tr('remove_audio_folder'),
      statusLabels = <WorkListenStatus, String>{
        for (final status in WorkListenStatus.values)
          status: i18n.tr(workListenStatusTranslationKey(status)),
      };

  final String voiceActors;
  final String circles;
  final String tags;
  final String releaseDate;
  final String rating;
  final String userRating;
  final String reviewNote;
  final String duration;
  final String add;
  final String play;
  final String remove;
  final String removeAudioFolder;
  final Map<WorkListenStatus, String> statusLabels;

  String listenStatusLabel(WorkListenStatus status) => statusLabels[status]!;
}

abstract final class _LibraryCardLabelsCache {
  static final Expando<({AppLanguage language, LibraryCardLabels labels})>
  _cache = Expando<({AppLanguage language, LibraryCardLabels labels})>();

  static LibraryCardLabels resolve(
    AppLanguageProvider i18n,
    AppLanguage language,
  ) {
    final cached = _cache[i18n];
    if (cached != null && cached.language == language) {
      return cached.labels;
    }
    final next = LibraryCardLabels(i18n);
    _cache[i18n] = (language: language, labels: next);
    return next;
  }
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
    LibraryFacade? facade,
  }) => facade != null
      ? _PreparedLibraryCardScopeHost(
          target: target,
          facade: facade,
          child: child,
        )
      : _ConsumerPreparedLibraryCardScopeHost(target: target, child: child);

  static LibraryWorkRecord? forPath(BuildContext context, String path) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<PreparedLibraryCardScope>();
    return scope?.work.target.targetPath == path ? scope?.work : null;
  }

  @override
  bool updateShouldNotify(PreparedLibraryCardScope oldWidget) =>
      !identical(work, oldWidget.work);
}

class _ConsumerPreparedLibraryCardScopeHost extends ConsumerWidget {
  const _ConsumerPreparedLibraryCardScopeHost({
    required this.target,
    required this.child,
  });

  final AudioDetailTarget target;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final facade = ref.watch(libraryFacadeProvider);
    return _PreparedLibraryCardScopeHost(
      target: target,
      facade: facade,
      child: child,
    );
  }
}

class _PreparedLibraryCardScopeHost extends StatefulWidget {
  const _PreparedLibraryCardScopeHost({
    required this.target,
    required this.facade,
    required this.child,
  });

  final AudioDetailTarget target;
  final LibraryFacade facade;
  final Widget child;

  @override
  State<_PreparedLibraryCardScopeHost> createState() =>
      _PreparedLibraryCardScopeHostState();
}

class _PreparedLibraryCardScopeHostState
    extends State<_PreparedLibraryCardScopeHost> {
  LibraryFacade? _facade;
  AudioDetailTarget? _boundTarget;
  LibraryWorkRecord? _work;
  void Function()? _cancelSubscription;

  @override
  void initState() {
    super.initState();
    _bindFacade(widget.facade);
  }

  @override
  void didUpdateWidget(covariant _PreparedLibraryCardScopeHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.facade, _facade) || _boundTarget != widget.target) {
      _bindFacade(widget.facade);
    }
  }

  void _bindFacade(LibraryFacade facade) {
    if (identical(_facade, facade) && _boundTarget == widget.target) return;
    _cancelSubscription?.call();
    _cancelSubscription = null;
    _facade = facade;
    _boundTarget = widget.target;
    if (!facade.supportsPreparedWorkIndex) {
      _work = null;
      return;
    }
    _work = facade.resolvedPreparedWork(widget.target);
    _cancelSubscription = facade.listenPreparedWork(
      widget.target,
      _handleWorkChanged,
    );
  }

  void _handleWorkChanged(LibraryWorkRecord? next) {
    if (!mounted || identical(_work, next)) return;
    setState(() => _work = next);
  }

  @override
  void dispose() {
    _cancelSubscription?.call();
    _cancelSubscription = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final work = _work;
    return work == null
        ? widget.child
        : PreparedLibraryCardScope(work: work, child: widget.child);
  }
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
  final cardScope = WorkCardThemeScope.maybeOf(context);
  final borderColor = cardScope?.coverBorderColor;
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
              _durationBadge(duration),
            ],
          )
        : cover,
  );
}

Widget _durationBadge(Duration duration) =>
    Positioned(left: 4, bottom: 4, child: DurationOverlay(duration: duration));

Widget _buildThumbnail(
  BuildContext context,
  String path,
  double width,
  Duration? duration, {
  MusicTrack? track,
}) {
  final prepared = PreparedLibraryCardScope.forPath(context, path);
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
    requestKey: path,
    width: width,
    duration: duration,
    track: track,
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
  Widget build(BuildContext context) =>
      _buildThumbnail(context, folderPath, width, duration);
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
  Widget build(BuildContext context) =>
      _buildThumbnail(context, track.path, width, duration, track: track);
}

class _LibraryCoverThumbnailView extends ConsumerStatefulWidget {
  const _LibraryCoverThumbnailView({
    required this.requestKey,
    required this.width,
    required this.duration,
    required this.track,
  });

  final String requestKey;
  final double width;
  final Duration? duration;
  final MusicTrack? track;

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
      final track = widget.track;
      final path = widget.requestKey;
      final cached = track == null
          ? cache.cachedFutureForFolder(path)
          : cache.cachedFutureForTrack(track);
      _coverPathFuture =
          cached ??
          deferLibraryCardCoverLookup(
            isMounted: () => mounted,
            lookup: () => widget.track == null
                ? coverUi.deferredFolderCover(
                    widget.requestKey,
                    context: context,
                  )
                : coverUi.deferredTrackCover(widget.track!, context: context),
          );
    }
    return _coverPathFuture!;
  }

  @override
  Widget build(BuildContext context) {
    final facade = ref.read(libraryFacadeProvider);
    final track = widget.track;
    final path = widget.requestKey;
    final prepared =
        PreparedLibraryCardScope.forPath(context, path) ??
        facade.resolvedPreparedWork(
          track == null
              ? AudioDetailTarget.libraryRootFolder(path)
              : AudioDetailTarget.singleAudioFile(path),
        );
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    final CoverImageResolution resolution =
        renderScope?.coverResolution ?? ref.watch(coverImageResolutionProvider);
    final ratio =
        renderScope?.devicePixelRatio ?? MediaQuery.devicePixelRatioOf(context);
    final width = widget.width;
    if (prepared != null) {
      return _buildPreparedCoverThumbnail(
        context: context,
        prepared: prepared,
        width: width,
        duration: widget.duration,
        devicePixelRatio: ratio,
        resolution: resolution,
      );
    }
    final cache = facade.coverArtworkCacheService;
    final coverUi = ref.read(libraryCoverUiControllerProvider);
    final scope = track == null
        ? path
        : cache.coverSearchKeyForTrack(track) ?? path;
    final height = width / kStandardCoverAspectRatio;
    final fallbackIconSize = math.min(width, height);
    final coverCacheWidth = coverThumbnailCacheWidth(
      logicalWidth: width,
      devicePixelRatio: ratio,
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
                  LibraryLikeCardMetrics.coverRadiusOf(context),
                ),
                child: AsyncLocalCoverImage(
                  deferLoadDuringInteraction: true,
                  browseThumbnail: true,
                  loadDuringFastScroll: true,
                  onImageError: cache.reportArtworkReadFailure,
                  future: coverPathFuture,
                  requestKey: widget.requestKey,
                  initialPath: track == null
                      ? facade.resolvedCoverPathForFolder(path)
                      : facade.resolvedCoverPathForTrack(track),
                  cacheWidth: coverCacheWidth,
                  useDefaultCacheWidth: false,
                  fit: BoxFit.cover,
                  fallbackBuilder: (_) =>
                      CoverFallbackArtwork(iconSize: fallbackIconSize),
                ),
              ),
            ),
            if (widget.duration != null && widget.duration! > Duration.zero)
              _durationBadge(widget.duration!),
          ],
        );
        return track == null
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
    this.coverOverlay,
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
  final Widget? coverOverlay;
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
        final renderScope = LibraryCardRenderScope.readOf(context);
        final status = detail?.listenStatus;
        final String? statusLabel;
        if (status == null) {
          statusLabel = null;
        } else if (renderScope != null) {
          statusLabel = renderScope.labels.listenStatusLabel(status);
        } else {
          final i18n = ProviderScope.containerOf(
            context,
            listen: false,
          ).read(appLanguageProviderInstanceProvider);
          statusLabel = i18n.tr(workListenStatusTranslationKey(status));
        }
        return Stack(
          clipBehavior: Clip.none,
          children: [
            coverForWidth(coverWidth),
            ?coverOverlay,
            if (status != null)
              Positioned(
                left: 4,
                top: 4,
                child: WorkListenStatusBadge(
                  status: status,
                  label: statusLabel!,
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
              right: coverOverlay != null ? 44 : -2,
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
    LibraryCardLabels? labels,
    LibraryWorkRecord? prepared,
  }) => LibraryLikeMetadataWorkCardContent(
    title:
        workNameDisplay?.resolve(
          workTitle: detail?.workTitle,
          folderName: title,
        ) ??
        title,
    titleFileName: titleFileName,
    metadata: _audioDetailMetadataForWork(
      detail,
      title: title,
      path: path,
      prepared: prepared,
    ),
    voiceActorLabel: labels?.voiceActors ?? i18n.tr('card_info_voice_actors'),
    circleLabel: labels?.circles ?? i18n.tr('library_category_circles'),
    tagsLabel: labels?.tags ?? i18n.tr('library_category_tags'),
    releaseDateLabel:
        labels?.releaseDate ?? i18n.tr('card_info_release_date'),
    ratingLabel: labels?.rating ?? i18n.tr('card_info_rating'),
    userRatingLabel: labels?.userRating ?? i18n.tr('work_user_rating'),
    reviewNoteLabel: labels?.reviewNote ?? i18n.tr('work_review_note'),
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
        labels: renderScope.labels,
        detail: resolvedDetail,
        detailLoading: prepared != null ? false : detailLoading,
        workNameDisplay: useWorkTitle ? renderScope.workNameDisplay : null,
        prepared: prepared,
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
      labels: renderScope?.labels,
      detail: detail,
      detailLoading: detailLoading,
      workNameDisplay: workNameDisplay,
      prepared: prepared,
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
    LibraryCardLabels? labels,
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
    Widget buildBody(String resolvedTitle, String Function(String)? translate) {
      final resolvedMetadata = detailLoading
          ? LibraryLikeInfoMetadata(workCode: metadata.workCode)
          : metadata;
      final status = detail?.listenStatus;
      final Widget? pinLeading = isPinned
          ? Padding(
              padding: const EdgeInsets.only(right: AppSpacing.xs),
              child: SizedBox(
                width: 22,
                height: 22,
                child: LibraryPinnedIndicator(path: path, inline: true),
              ),
            )
          : null;
      final Widget? titleLeading = status == null
          ? pinLeading
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ?pinLeading,
                Padding(
                  padding: const EdgeInsets.only(right: AppSpacing.tight),
                  child: WorkListenStatusBadge(
                    status: status,
                    label:
                        labels?.listenStatusLabel(status) ??
                        i18n.tr(workListenStatusTranslationKey(status)),
                  ),
                ),
              ],
            );
      final voiceActorLabel =
          labels?.voiceActors ?? i18n.tr('card_info_voice_actors');
      final circleLabel =
          labels?.circles ?? i18n.tr('library_category_circles');
      final tagsLabel = labels?.tags ?? i18n.tr('library_category_tags');
      final releaseDateLabel =
          labels?.releaseDate ?? i18n.tr('card_info_release_date');
      final ratingLabel = labels?.rating ?? i18n.tr('card_info_rating');
      final userRatingLabel =
          labels?.userRating ?? i18n.tr('work_user_rating');
      final reviewNoteLabel =
          labels?.reviewNote ?? i18n.tr('work_review_note');
      final durationLabel = labels?.duration ?? i18n.tr('card_info_duration');
      return Row(
        children: [
          LibrarySelectionIndicator(path: path, isSelected: isSelected),
          if (isSelected) const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: displayMode == WorkLibraryDisplayMode.grid
                ? LibraryLikeSingleAudioGridCardContent(
                    title: resolvedTitle,
                    metadata: resolvedMetadata,
                    voiceActorLabel: voiceActorLabel,
                    circleLabel: circleLabel,
                    tagsLabel: tagsLabel,
                    releaseDateLabel: releaseDateLabel,
                    ratingLabel: ratingLabel,
                    userRatingLabel: userRatingLabel,
                    reviewNoteLabel: reviewNoteLabel,
                    durationLabel: durationLabel,
                    translateTag: translate,
                    elementBuilder: ElementActionMenu.workCard,
                    loading: detailLoading || detail == null,
                    titleLeading: titleLeading,
                    trailingActions: trailingActions,
                  )
                : LibraryLikeSingleAudioCardContent(
                    title: resolvedTitle,
                    lines: buildLibraryLikeInfoLines(
                      context: context,
                      metadata: resolvedMetadata,
                      voiceActorLabel: voiceActorLabel,
                      circleLabel: circleLabel,
                      tagsLabel: tagsLabel,
                      releaseDateLabel: releaseDateLabel,
                      ratingLabel: ratingLabel,
                      userRatingLabel: userRatingLabel,
                      reviewNoteLabel: reviewNoteLabel,
                      durationLabel: durationLabel,
                      translateTag: translate,
                    ),
                    trailingActions: trailingActions,
                    titleLeading: titleLeading,
                    elementBuilder: ElementActionMenu.workCard,
                  ),
          ),
        ],
      );
    }

    if (!WorkPageTranslationBuilder.isEnabledOf(context)) {
      return buildBody(title, null);
    }
    final parts = textTranslationText(title, fileName: true);
    return WorkPageTranslationBuilder(
      texts: [
        parts.source,
        if (!detailLoading && detail != null) ...metadata.tags,
      ],
      builder: (context, translate, _) =>
          buildBody('${translate(parts.source)}${parts.suffix}', translate),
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
        labels: renderScope.labels,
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
      labels: renderScope?.labels,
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
    this.coverOverlay,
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
  final Widget? coverOverlay;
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
        final renderScope = LibraryCardRenderScope.readOf(context);
        final status = detail?.listenStatus;
        final String? statusLabel;
        if (status == null) {
          statusLabel = null;
        } else if (renderScope != null) {
          statusLabel = renderScope.labels.listenStatusLabel(status);
        } else {
          final i18n = ProviderScope.containerOf(
            context,
            listen: false,
          ).read(appLanguageProviderInstanceProvider);
          statusLabel = i18n.tr(workListenStatusTranslationKey(status));
        }
        return Stack(
          clipBehavior: Clip.none,
          children: [
            coverForWidth(coverWidth),
            ?coverOverlay,
            if (status != null)
              Positioned(
                left: 4,
                top: 4,
                child: WorkListenStatusBadge(
                  status: status,
                  label: statusLabel!,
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
              right: coverOverlay != null ? 44 : -2,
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

final Expando<
  ({String title, String path, LibraryLikeInfoMetadata metadata})
>
_preparedWorkMetadataCache =
    Expando<
      ({String title, String path, LibraryLikeInfoMetadata metadata})
    >();

LibraryLikeInfoMetadata _audioDetailMetadataForWork(
  AudioDetail? detail, {
  required String title,
  required String path,
  LibraryWorkRecord? prepared,
}) {
  if (prepared != null &&
      (identical(detail, prepared.detail) || prepared.detail == null)) {
    final cached = _preparedWorkMetadataCache[prepared];
    if (cached != null && cached.title == title && cached.path == path) {
      return cached.metadata;
    }
    final built = _audioDetailMetadata(
      prepared.detail,
      title: title,
      path: path,
    );
    _preparedWorkMetadataCache[prepared] = (
      title: title,
      path: path,
      metadata: built,
    );
    return built;
  }
  return _audioDetailMetadata(detail, title: title, path: path);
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
