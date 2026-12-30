part of 'asmr_tab.dart';

class AsmrWorkCover extends ConsumerStatefulWidget {
  const AsmrWorkCover({
    super.key,
    required this.workKey,
    required this.urls,
    required this.width,
    this.localCode,
    this.isSelected = false,
    this.artworkOnly = false,
    this.duration,
    this.listenStatus,
    this.hasTopRightRibbon = false,
    this.hasSubtitle = false,
  });

  final List<String> urls;
  final String workKey;
  final double width;
  final String? localCode;
  final bool isSelected;
  final bool artworkOnly;
  final Duration? duration;
  final WorkListenStatus? listenStatus;
  final bool hasTopRightRibbon;
  final bool hasSubtitle;

  @override
  ConsumerState<AsmrWorkCover> createState() => _AsmrWorkCoverState();
}

class _AsmrWorkCoverState extends ConsumerState<AsmrWorkCover> {
  Future<String?>? _coverPathFuture;
  List<String>? _lastUrls;
  Object? _lastCoverRevision;
  LibraryCoverUiController? _lastCoverUi;
  Object? _observedCache;
  List<String>? _observedUrls;
  Listenable? _scopeListenable;

  Listenable _scopeListenableFor(
    Object cache,
    ValueListenable<int> Function(String scope) scopeNotifier,
    List<String> urls,
  ) {
    if (!identical(_observedCache, cache) ||
        !listEquals(_observedUrls, urls) ||
        _scopeListenable == null) {
      _observedCache = cache;
      _observedUrls = urls;
      if (urls.isEmpty) {
        _scopeListenable = Listenable.merge(const <Listenable>[]);
      } else if (urls.length == 1) {
        _scopeListenable = scopeNotifier(urls.first);
      } else {
        _scopeListenable = Listenable.merge([
          for (final candidate in urls) scopeNotifier(candidate),
        ]);
      }
    }
    return _scopeListenable!;
  }

  Future<String?> _coverFutureFor(
    LibraryCoverUiController coverUi,
    List<String> urls,
    ({String url, String? path, Object revision}) cover,
  ) {
    if (!listEquals(_lastUrls, urls) ||
        _lastCoverRevision != cover ||
        !identical(_lastCoverUi, coverUi)) {
      _lastUrls = urls;
      _lastCoverRevision = cover;
      _lastCoverUi = coverUi;
      _coverPathFuture = cover.path != null
          ? SynchronousFuture(cover.path)
          : _loadCover(coverUi, urls);
    }
    return _coverPathFuture!;
  }

  Future<String?> _loadCover(
    LibraryCoverUiController coverUi,
    List<String> urls,
  ) async {
    for (final url in urls) {
      final path = await coverUi.deferredRemoteCover(url, context: context);
      if (!mounted || !listEquals(widget.urls, urls)) return null;
      if (path != null && path.isNotEmpty) return path;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final local =
        widget.localCode != null &&
        ref.watch(
          asmrLocalIndexProvider.select(
            (index) => index.containsKey(widget.localCode),
          ),
        );
    final width = widget.width;
    final height = width / kStandardCoverAspectRatio;
    final fallbackIconSize = math.min(width, height);
    final urls = widget.urls;
    final url = urls.firstOrNull ?? '';
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    final AppLanguageProvider i18n;
    if (renderScope != null) {
      i18n = renderScope.i18n;
    } else {
      ref.watch(appLanguageStateProvider);
      i18n = ref.read(appLanguageProviderInstanceProvider);
    }
    final coverResolution = renderScope != null
        ? renderScope.coverResolution
        : ref.watch(coverImageResolutionProvider);
    final devicePixelRatio = renderScope != null
        ? renderScope.devicePixelRatio
        : MediaQuery.devicePixelRatioOf(context);
    final coverCacheWidth = coverThumbnailCacheWidth(
      logicalWidth: width,
      devicePixelRatio: devicePixelRatio,
      resolution: coverResolution,
    );
    final cardScope = WorkCardThemeScope.readOf(context);
    final tokens =
        cardScope?.theme?.extension<AppDesignTokens>() ??
        AppDesignTokens.of(context);
    final borderColor = cardScope != null
        ? appOverlayBorderColor(cardScope.colorScheme, tokens)
        : null;
    final primaryColor = cardScope?.colorScheme.primary;
    final library = ref.read(libraryFacadeProvider);
    final cache = library.coverArtworkCacheService;
    final coverUi = ref.read(libraryCoverUiControllerProvider);
    return ListenableBuilder(
      listenable: _scopeListenableFor(cache, cache.scopeNotifier, urls),
      builder: (context, _) {
        ({String url, String? path, Object revision}) cover = (
          url: url,
          path: null,
          revision: cache.revisionForScope(url),
        );
        for (final candidate in urls) {
          final path = library.resolvedCoverPathForRemoteCover(candidate);
          if (path != null) {
            cover = (
              url: candidate,
              path: path,
              revision: cache.revisionForScope(candidate),
            );
            break;
          }
        }
        final coverFuture = url.isEmpty
            ? null
            : _coverFutureFor(coverUi, urls, cover);
        Widget fallbackArtwork() => CoverFallbackArtwork(
          iconSize: fallbackIconSize,
          primaryColor: primaryColor,
          devicePixelRatio: devicePixelRatio,
        );
        final artwork = url.isEmpty
            ? fallbackArtwork()
            : AsyncRemoteCoverImage(
                browseThumbnail: true,
                deferLoadDuringInteraction: true,
                onImageError: cache.reportArtworkReadFailure,
                url: url,
                future: coverFuture!,
                initialPath: cover.path,
                retryFutureBuilder: () => _loadCover(coverUi, urls),
                retryDelay: const Duration(seconds: 5),
                maxRetryAttempts: 2,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.low,
                cacheWidth: coverCacheWidth,
                useDefaultCacheWidth: false,
                loadingBuilder: (_) => CoverLoadingArtwork(
                  placeholder: fallbackArtwork(),
                ),
                fallbackBuilder: (_) => fallbackArtwork(),
              );
        if (widget.artworkOnly) return artwork;
        return SizedBox(
          width: width,
          height: height,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              SizedBox(
                width: width,
                height: height,
                child: CoverArtworkFrame(
                  clipBehavior: Clip.hardEdge,
                  showShadow: false,
                  showBorder: true,
                  borderColor: borderColor,
                  borderRadius: BorderRadius.circular(
                    LibraryLikeCardMetrics.coverRadiusOf(context),
                  ),
                  child: Stack(
                    children: [
                      SizedBox(width: width, height: height, child: artwork),
                      if (local || widget.listenStatus != null)
                        Positioned(
                          left: 4,
                          top: 4,
                          right: widget.hasTopRightRibbon
                              ? (width <= 130 ? 42 : 44)
                              : 4,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 4,
                            children: [
                              if (widget.listenStatus case final status?)
                                WorkListenStatusBadge(
                                  status: status,
                                  label: i18n.tr(
                                    workListenStatusTranslationKey(status),
                                  ),
                                ),
                              if (local)
                                CoverOverlayLabel(
                                  label: i18n.tr('asmr_local_available'),
                                ),
                            ],
                          ),
                        ),
                      if ((widget.duration != null &&
                              widget.duration! > Duration.zero) ||
                          widget.hasSubtitle)
                        Positioned(
                          left: 4,
                          right: widget.isSelected ? 22 : 4,
                          bottom: 4,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.duration != null &&
                                  widget.duration! > Duration.zero)
                                Flexible(
                                  child: DurationOverlay(
                                    duration: widget.duration!,
                                  ),
                                ),
                              if (widget.duration != null &&
                                  widget.duration! > Duration.zero &&
                                  widget.hasSubtitle)
                                const SizedBox(width: 4),
                              if (widget.hasSubtitle)
                                Flexible(
                                  child: CoverOverlayLabel(
                                    key: ValueKey<String>(
                                      'asmr_subtitle_badge_${widget.workKey}',
                                    ),
                                    label: i18n.tr('subtitles'),
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Positioned(
                right: -2,
                bottom: -2,
                child: SelectionCheckmark(
                  indicatorKey: ValueKey<String>(
                    'asmr_selection_indicator_${widget.workKey}',
                  ),
                  isSelected: widget.isSelected,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
