part of 'active_session_carousel.dart';

class _ActiveSessionCard extends ConsumerWidget {
  const _ActiveSessionCard({
    required this.session,
    required this.position,
    required this.count,

    required this.onOpen,
    required this.landscapeBar,
    this.classicBar = false,
    this.compact = false,
    this.embedded = false,
    this.expandedDockWidth,
    this.retainDockPages = false,
    this.dockCollapsed = false,
    this.circularCover = false,
    this.isPlaybackRaised = false,
    required this.isRoutedDock,
  });

  final PlaybackSessionSnapshot session;
  final int position;
  final int count;

  final ValueChanged<BuildContext> onOpen;
  final bool landscapeBar;
  final bool classicBar;
  final bool compact;
  final bool embedded;
  final double? expandedDockWidth;
  final bool retainDockPages;
  final bool dockCollapsed;
  final bool circularCover;
  final bool isPlaybackRaised;
  final bool isRoutedDock;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final floatingSurface = appFloatingChromeColor(cs);

    final cardHeight = embedded ? kActiveSessionCarouselDockHeight : 56.0;
    const coverDistance = 4.0;
    final coverDimension = cardHeight - 2 * coverDistance;
    const coverRadius = LibraryLikeCardMetrics.coverRadius;
    final cardRadius = embedded ? cardHeight / 2 : coverRadius + coverDistance;
    final cardBorderRadius = BorderRadius.circular(cardRadius);
    final contentPadding = embedded
        ? const EdgeInsets.fromLTRB(4, 4, 6, 4)
        : const EdgeInsets.fromLTRB(3, 3, 6, 3);

    final view = ref.watch(
      playbackSessionProvider(session.id).select((value) {
        final currentSession = value ?? session;
        return (
          playing: currentSession.playbackRequested,
          loading: currentSession.isPlaybackLoading,
          trackPath: currentSession.currentTrackPath,
          error: currentSession.playbackError,
        );
      }),
    );
    final isPlaying = view.playing;
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final library = ref.read(libraryFacadeProvider);
    final currentTrack = ref
        .read(audioPathCoordinatorProvider)
        .sessionTrackForPath(session.id, view.trackPath);
    final coverCache = library.coverArtworkCacheService;
    final coverScope =
        coverCache.coverSearchKeyForTrack(
          currentTrack,
          trackPath: view.trackPath,
        ) ??
        view.trackPath;
    final folderScope = currentTrack == null
        ? null
        : coverCache.coverScopeFolderForTrack(currentTrack);
    ref.watch(
      coverGenerationProvider.select(
        (_) => (
          coverCache.revisionForScope(coverScope),
          folderScope == null ? null : coverCache.revisionForScope(folderScope),
        ),
      ),
    );
    final displayName =
        currentTrack?.displayName ??
        path.basenameWithoutExtension(view.trackPath);
    if (landscapeBar) {
      return _LandscapePlaybackCard(
        key: ValueKey<String>('active_session_card_${session.id}'),
        session: session,
        track: currentTrack,
        displayName: displayName,
        onOpen: onOpen,
        isRoutedDock: isRoutedDock,
      );
    }
    if (classicBar) {
      final activeColor = session.playbackQueue?.colorValue != null
          ? appReadableAccentColor(
              Color(session.playbackQueue!.colorValue!),
              appClassicBarSurfaceColor(cs, tokens),
            )
          : cs.primary;
      final hasAsmrOnePlaybackError =
          view.error != null && (currentTrack?.isRemoteAsmr ?? false);
      return Semantics(
        container: true,
        value: '${position + 1} / $count',
        child: Material(
          key: ValueKey<String>('active_session_card_${session.id}'),
          color: Colors.transparent,
          child: AppEntryInkWell(
            key: ValueKey<String>('active_session_ink_${session.id}_classic'),
            excludeFromSemantics: true,
            borderRadius: BorderRadius.zero,
            onTap: () => onOpen(context),
            child: SizedBox(
              height: kActiveSessionCarouselClassicBarHeight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        button: true,
                        label: i18n.tr('open_playback_details'),
                        onTap: () => onOpen(context),
                        child: Row(
                          children: [
                            _ActiveSessionCover(
                              isRoutedDock: isRoutedDock,
                              session: session,
                              track: currentTrack,
                              dimension: 40,
                              activeColor: activeColor,
                              squareCover: true,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  _ActiveSessionTitleSubtitle(
                                    key: ValueKey(
                                      '${session.id}:${view.trackPath}',
                                    ),
                                    session: session,
                                    displayName: displayName,
                                    playbackError: view.error,
                                    isLoading: view.loading,
                                    useAsmrOneErrorText:
                                        hasAsmrOnePlaybackError,
                                  ),
                                  if (count >= 2) const SizedBox(height: 4),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    _ActiveSessionPlayPauseButton(
                      showPauseIcon: isPlaying,
                      isLoading: view.loading && view.error == null,
                      hasError: view.error != null,
                      enabled: view.trackPath.isNotEmpty,
                      showTooltip: false,
                      activeColor: activeColor,
                      size: 36,
                      iconSize: 26,
                      shape: const RoundedRectangleBorder(
                        borderRadius: AppRadius.borderSmall,
                      ),
                      semanticLabel: i18n.tr(
                        view.error != null
                            ? 'retry_playback'
                            : view.loading
                            ? 'playback_loading'
                            : (isPlaying ? 'pause' : 'play'),
                      ),
                      onPressed: () {
                        AppInteractionFeedback.trigger(
                          AppInteractionFeedbackType.confirmation,
                        );
                        ref
                            .read(playbackFacadeProvider)
                            .toggleSessionPlayPause(session.id);
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    var showCover = true;
    if (!embedded && !circularCover) {
      showCover = shouldShowPlaylistCoverArtwork(
        currentTrack,
        library.resolvedPlaybackCoverPathForTrack(currentTrack),
      );
      if (!showCover && currentTrack != null) {
        // Audio-only cards still need to discover artwork before showing it.
        ref
            .read(libraryCoverUiControllerProvider)
            .deferredPlaybackCover(currentTrack, context: context)
            .ignore();
      }
    }
    final screenSize = MediaQuery.sizeOf(context);
    final isTinyWindow = screenSize.width < 300 || screenSize.height < 300;
    final activeColor = session.playbackQueue?.colorValue != null
        ? appReadableAccentColor(
            Color(session.playbackQueue!.colorValue!),
            floatingSurface,
          )
        : cs.primary;

    if (circularCover) {
      return Semantics(
        button: true,
        value: '${position + 1} / $count',
        child: Center(
          child: SizedBox.square(
            key: ValueKey<String>('active_session_card_${session.id}'),
            dimension: kActiveSessionCarouselDockHeight,
            child: Material(
              type: MaterialType.transparency,
              shape: const CircleBorder(),
              child: AppEntryInkWell(
                customBorder: const CircleBorder(),
                onTap: () => onOpen(context),
                child: _ActiveSessionCover(
                  isRoutedDock: isRoutedDock,
                  session: session,
                  track: currentTrack,

                  dimension: kActiveSessionCarouselDockHeight,
                  activeColor: activeColor,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final cardBody = Material(
      key: embedded
          ? null
          : ValueKey<String>('active_session_card_${session.id}'),
      color: Colors.transparent,
      child: AppEntryInkWell(
        key: embedded
            ? ValueKey<String>(
                'active_session_ink_${session.id}_${dockCollapsed ? 'collapsed' : 'expanded'}',
              )
            : null,
        excludeFromSemantics: true,
        customBorder: embedded ? const StadiumBorder() : null,
        borderRadius: embedded ? null : cardBorderRadius,
        onTap: () => onOpen(context),
        child: Ink(
          height: cardHeight,
          decoration: BoxDecoration(
            color: embedded ? Colors.transparent : floatingSurface,
            borderRadius: BorderRadius.circular(cardRadius),
            border: embedded
                ? null
                : Border.all(
                    color: appOverlayBorderColor(cs, tokens, elevated: true),
                  ),
            boxShadow: embedded || isTinyWindow
                ? null
                : [
                    BoxShadow(
                      color: cs.shadow.withValues(
                        alpha: isPlaying ? 0.16 : 0.10,
                      ),
                      blurRadius: isPlaying ? 16 : 12,
                      spreadRadius: -4,
                      offset: const Offset(0, 6),
                    ),
                    BoxShadow(
                      color: cs.primary.withValues(
                        alpha: isPlaying ? 0.05 : 0.02,
                      ),
                      blurRadius: 10,
                      spreadRadius: -6,
                      offset: const Offset(0, 4),
                    ),
                  ],
          ),
          child: dockCollapsed
              ? Padding(
                  padding: const EdgeInsets.only(left: coverDistance),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _ActiveSessionCover(
                      isRoutedDock: isRoutedDock,
                      session: session,
                      track: currentTrack,

                      dimension: coverDimension,
                      activeColor: activeColor,
                    ),
                  ),
                )
              : compact
              ? (showCover
                    ? Center(
                        child: _ActiveSessionCover(
                          isRoutedDock: isRoutedDock,
                          session: session,
                          track: currentTrack,

                          dimension: coverDimension,
                          activeColor: activeColor,
                        ),
                      )
                    : _buildCardContent(
                        context,
                        cs,
                        isPlaying,
                        view,
                        currentTrack,
                        displayName,
                        i18n: i18n,
                        showCover: false,
                        coverDimension: coverDimension,
                        contentPadding: const EdgeInsets.fromLTRB(
                          14,
                          coverDistance,
                          6,
                          coverDistance,
                        ),
                      ))
              : _buildCardContent(
                  context,
                  cs,
                  isPlaying,
                  view,
                  currentTrack,
                  displayName,
                  i18n: i18n,
                  showCover: showCover,
                  coverDimension: coverDimension,
                  contentPadding: showCover
                      ? contentPadding
                      : const EdgeInsets.fromLTRB(
                          14,
                          coverDistance,
                          6,
                          coverDistance,
                        ),
                ),
        ),
      ),
    );

    return Semantics(
      container: true,
      value: '${position + 1} / $count',
      child: AppPressScale(
        enabled: !embedded,
        pressedScale: 0.985,
        releaseCurve: kAppSpringCurve,
        child: embedded
            ? ClipRRect(
                key: ValueKey<String>('active_session_card_${session.id}'),
                borderRadius: cardBorderRadius,
                child: cardBody,
              )
            : cardBody,
      ),
    );
  }

  Widget _buildCardContent(
    BuildContext context,
    ColorScheme cs,
    bool isPlaying,
    ({String? error, bool loading, bool playing, String trackPath}) view,
    MusicTrack? currentTrack,
    String displayName, {
    required AppLanguageProvider i18n,
    required bool showCover,
    required double coverDimension,
    required EdgeInsets contentPadding,
  }) {
    final activeColor = session.playbackQueue?.colorValue != null
        ? appReadableAccentColor(
            Color(session.playbackQueue!.colorValue!),
            appFloatingChromeColor(cs),
          )
        : cs.primary;
    final hasAsmrOnePlaybackError =
        view.error != null && (currentTrack?.isRemoteAsmr ?? false);
    Widget titleSubtitle = _ActiveSessionTitleSubtitle(
      key: ValueKey('${session.id}:${view.trackPath}'),
      session: session,
      displayName: displayName,
      playbackError: view.error,
      isLoading: view.loading,
      useAsmrOneErrorText: hasAsmrOnePlaybackError,
    );
    final showButton =
        !embedded || Theme.of(context).platform != TargetPlatform.windows;
    if (expandedDockWidth case final width?) {
      final textWidth =
          (width -
                  contentPadding.horizontal -
                  (showCover ? coverDimension + 10 : 0) -
                  (showButton
                      ? 4 + _ActiveSessionPlayPauseButton.dimension
                      : 0))
              .clamp(0.0, double.infinity);
      // Keep the marquee viewport stable while the dock animates its width.
      titleSubtitle = ClipRect(
        child: OverflowBox(
          key: const ValueKey('active_session_title_overflow_box'),
          alignment: AlignmentDirectional.centerStart,
          fit: OverflowBoxFit.deferToChild,
          minWidth: textWidth,
          maxWidth: textWidth,
          child: titleSubtitle,
        ),
      );
    }

    final content = Padding(
      padding: contentPadding,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              label: i18n.tr('open_playback_details'),
              onTap: () => onOpen(context),
              child: Row(
                children: [
                  if (showCover) ...[
                    _ActiveSessionCover(
                      isRoutedDock: isRoutedDock,
                      session: session,
                      track: currentTrack,

                      dimension: coverDimension,
                      activeColor: activeColor,
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        titleSubtitle,
                        if (!compact && count >= 2) const SizedBox(height: 6),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (showButton) ...[
            const SizedBox(width: 4),
            Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Consumer(
                  builder: (context, ref, child) {
                    return _ActiveSessionPlayPauseButton(
                      showPauseIcon: isPlaying,
                      isLoading: view.loading && view.error == null,
                      hasError: view.error != null,
                      enabled: view.trackPath.isNotEmpty,
                      showTooltip: !embedded,
                      activeColor: activeColor,
                      semanticLabel: i18n.tr(
                        view.error != null
                            ? 'retry_playback'
                            : view.loading
                            ? 'playback_loading'
                            : (isPlaying ? 'pause' : 'play'),
                      ),
                      onPressed: () {
                        AppInteractionFeedback.trigger(
                          AppInteractionFeedbackType.confirmation,
                        );
                        ref
                            .read(playbackFacadeProvider)
                            .toggleSessionPlayPause(session.id);
                      },
                    );
                  },
                ),
              ],
            ),
          ],
        ],
      ),
    );
    if (!retainDockPages) return content;
    return LayoutBuilder(
      builder: (context, constraints) {
        // The capsule clips the controls as it narrows. Fix the mounted row to
        // its expanded target width so the dock animation only clips the outer
        // viewport instead of re-laying out the entire row on every frame.
        final targetWidth = expandedDockWidth;
        final width = targetWidth != null
            ? (constraints.maxWidth <= kActiveSessionCarouselDockHeight
                  ? targetWidth
                  : constraints.maxWidth)
            : (constraints.maxWidth < _expandedDockThreshold
                  ? _expandedDockThreshold
                  : constraints.maxWidth);
        return OverflowBox(
          alignment: Alignment.centerLeft,
          minWidth: width,
          maxWidth: width,
          child: MarqueePauseScope(
            isPaused: constraints.maxWidth <= kActiveSessionCarouselDockHeight,
            child: content,
          ),
        );
      },
    );
  }
}

class _LandscapePlaybackCard extends ConsumerStatefulWidget {
  const _LandscapePlaybackCard({
    super.key,
    required this.session,
    required this.track,
    required this.displayName,
    required this.onOpen,
    required this.isRoutedDock,
  });

  final PlaybackSessionSnapshot session;
  final MusicTrack? track;
  final String displayName;
  final ValueChanged<BuildContext> onOpen;
  final bool isRoutedDock;

  @override
  ConsumerState<_LandscapePlaybackCard> createState() =>
      _LandscapePlaybackCardState();
}

class _LandscapePlaybackCardState extends ConsumerState<_LandscapePlaybackCard>
    with SessionTrackSwitcher {
  @override
  String get switcherSessionId => widget.session.id;

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final playback = ref.read(playbackFacadeProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    return LayoutBuilder(
      builder: (context, constraints) {
        final cover = landscapePlaybackCoverRect(
          Offset.zero & constraints.biggest,
        );
        final tight = constraints.maxWidth < _landscapeCompactWidth;
        final windows = Theme.of(context).platform == TargetPlatform.windows;
        final gap = tight ? 4.0 : (windows ? _windowsBarInset : 10.0);
        final fullWidth = windows ? _windowsControlsWidth : 192.0;
        final controlsWidth = tight && windows ? 140.0 : fullWidth;
        final available = constraints.maxWidth - cover.right - gap * 3;
        final controlSpace = (available * 0.8).clamp(0.0, controlsWidth);
        final showTime = windows && available - controlSpace >= 300;
        // The slider already includes its thumb inset. Align the text to the painted track.
        final textInset = windows ? sessionDetailProgressTrackInset : 0.0;
        return _ActiveSessionCover(
          session: session,
          track: widget.track,
          isRoutedDock: widget.isRoutedDock,
          dimension: cover.width,
          landscapeBuilder: (artwork) => Padding(
            padding: EdgeInsets.only(left: cover.left, right: gap),
            child: Row(
              children: [
                Stack(
                  children: [
                    artwork,
                    Positioned.fill(
                      child: Material(
                        type: MaterialType.transparency,
                        borderRadius: windows
                            ? BorderRadius.circular(
                                LibraryLikeCardMetrics.coverRadius,
                              )
                            : BorderRadius.circular(cover.width / 2),
                        clipBehavior: Clip.antiAlias,
                        child: AppEntryInkWell(
                          key: ValueKey<String>(
                            'active_session_cover_ink_${session.id}',
                          ),
                          borderRadius: windows
                              ? BorderRadius.circular(
                                  LibraryLikeCardMetrics.coverRadius,
                                )
                              : BorderRadius.circular(cover.width / 2),
                          onTap: () => widget.onOpen(context),
                        ),
                      ),
                    ),
                  ],
                ),
                if (!windows) SizedBox(width: gap),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AppEntryInkWell(
                        borderRadius: BorderRadius.circular(
                          AppDesignTokens.of(context).radiusSmall,
                        ),
                        onTap: () => widget.onOpen(context),
                        child: MediaQuery.withClampedTextScaling(
                          maxScaleFactor: windows ? 1.1 : 1.2,
                          child: Transform.translate(
                            offset: Offset(0, windows ? 2 : 0),
                            child: Padding(
                              padding: EdgeInsets.only(left: textInset),
                              child: _ActiveSessionTitleSubtitle(
                                key: ValueKey(session.currentTrackPath),
                                session: session,
                                displayName: widget.displayName,
                                playbackError: session.playbackError,
                                isLoading: session.isPlaybackLoading,
                                useAsmrOneErrorText:
                                    widget.track?.isRemoteAsmr ?? false,
                                landscapeBar: true,
                              ),
                            ),
                          ),
                        ),
                      ),
                      SessionProgressBar(
                        session: session,
                        playback: playback,
                        tooltipOnly: !showTime,
                        trailingTimecodes: showTime,
                        compactSeekTarget: true,
                      ),
                    ],
                  ),
                ),
                SizedBox(width: gap),
                SizedBox(
                  width: controlSpace,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: tight && windows
                              ? 100
                              : windows
                              ? 128
                              : 140,
                          child: PrimaryPlaybackControls(
                            session: session,
                            playback: playback,
                            isLandscape: true,
                            dock: true,
                            flatPlayButton: windows,
                          ),
                        ),
                        if (windows && !tight) const SizedBox(width: 8),
                        IconButton(
                          style: appIconButtonStyle(),
                          constraints: windows
                              ? const BoxConstraints.tightFor(
                                  width: 40,
                                  height: 40,
                                )
                              : null,
                          tooltip: i18n.tr('switch_audio'),
                          icon: const Icon(Icons.queue_music_rounded),
                          onPressed: () => showTrackSwitcher(context),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ActiveSessionIndicator extends StatelessWidget {
  const _ActiveSessionIndicator({
    required this.sessions,
    required this.indexListenable,
    this.opacity = 1.0,
  });

  final List<PlaybackSessionSnapshot> sessions;
  final ValueListenable<int> indexListenable;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final duration =
        MediaQuery.disableAnimationsOf(context) ||
            !TickerMode.valuesOf(context).enabled
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return ValueListenableBuilder<int>(
      valueListenable: indexListenable,
      builder: (context, index, _) {
        final count = sessions.length;
        if (count < 2) return const SizedBox.shrink();
        final active = index % count;
        final queueColor = sessions[active].playbackQueue?.colorValue;
        final highlight = queueColor == null
            ? colors.primary
            : appReadableAccentColor(
                Color(queueColor),
                appFloatingChromeColor(colors),
              );
        return Semantics(
          key: const ValueKey('active_session_indicator'),
          label: '${active + 1} / $count',
          child: RepaintBoundary(
            child: _SessionDots(
              count: count,
              active: active,
              duration: duration,
              color: colors.onSurfaceVariant.withValues(alpha: 0.38 * opacity),
              highlight: highlight.withValues(alpha: highlight.a * opacity),
            ),
          ),
        );
      },
    );
  }
}

class _SessionDots extends ImplicitlyAnimatedWidget {
  const _SessionDots({
    required this.count,
    required this.active,
    required this.color,
    required this.highlight,
    required super.duration,
  }) : super(curve: kAppSpringCurve);

  final int count;
  final int active;
  final Color color;
  final Color highlight;

  @override
  ImplicitlyAnimatedWidgetState<_SessionDots> createState() =>
      _SessionDotsState();
}

class _SessionDotsState extends ImplicitlyAnimatedWidgetState<_SessionDots> {
  Tween<double>? _position;
  ColorTween? _highlight;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _position =
        visitor(
              _position,
              widget.active / (widget.count - 1),
              (dynamic value) => Tween<double>(begin: value as double),
            )
            as Tween<double>?;
    _highlight =
        visitor(
              _highlight,
              widget.highlight,
              (dynamic value) => ColorTween(begin: value as Color),
            )
            as ColorTween?;
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size(
      widget.count * _SessionDotsPainter.pitch,
      _SessionDotsPainter.height,
    ),
    painter: _SessionDotsPainter(
      count: widget.count,
      direction: Directionality.of(context),
      color: widget.color,
      position: _position!,
      highlight: _highlight!,
      progress: animation,
    ),
  );
}

class _SessionDotsPainter extends CustomPainter {
  _SessionDotsPainter({
    required this.count,
    required this.direction,
    required this.color,
    required this.position,
    required this.highlight,
    required this.progress,
  }) : super(repaint: progress);

  static const pitch = 10.0;
  static const height = 3.5;
  static const _corner = Radius.circular(2);
  final int count;
  final TextDirection direction;
  final Color color;
  final Tween<double> position;
  final ColorTween highlight;
  final Animation<double> progress;

  double _x(double fraction, Size size) {
    final t = direction == TextDirection.rtl ? 1 - fraction : fraction;
    return pitch / 2 + (size.width - pitch) * t;
  }

  Rect dotBounds(int index, Size size) => Rect.fromCenter(
    center: Offset(_x(index / (count - 1), size), size.height / 2),
    width: 4,
    height: height,
  );

  Rect highlightBounds(Size size) => Rect.fromCenter(
    center: Offset(_x(position.evaluate(progress), size), size.height / 2),
    width: pitch,
    height: height,
  );

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (var i = 0; i < count; i++) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(dotBounds(i, size), _corner),
        paint,
      );
    }
    paint.color = highlight.evaluate(progress)!;
    canvas.drawRRect(
      RRect.fromRectAndRadius(highlightBounds(size), _corner),
      paint,
    );
  }

  @override
  bool shouldRepaint(_SessionDotsPainter oldDelegate) =>
      oldDelegate.count != count ||
      oldDelegate.direction != direction ||
      oldDelegate.color != color ||
      oldDelegate.progress != progress ||
      oldDelegate.position != position ||
      oldDelegate.highlight != highlight;
}

class _ActiveSessionPlayPauseButton extends StatelessWidget {
  static const double dimension = 44;

  const _ActiveSessionPlayPauseButton({
    required this.showPauseIcon,
    required this.isLoading,
    required this.hasError,
    required this.enabled,
    required this.showTooltip,
    required this.activeColor,
    required this.semanticLabel,
    required this.onPressed,
    this.size = dimension,
    this.iconSize = 30,
    this.shape,
  });

  final bool showPauseIcon;
  final bool isLoading;
  final bool hasError;
  final bool enabled;
  final bool showTooltip;
  final Color activeColor;
  final String semanticLabel;
  final VoidCallback onPressed;
  final double size;
  final double iconSize;
  final OutlinedBorder? shape;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final button = IconButton(
      onPressed: enabled ? onPressed : null,
      style: appCompactIconButtonStyle(
        size: size,
        iconSize: iconSize,
        shape: shape ?? const CircleBorder(),
        foregroundColor: showPauseIcon ? activeColor : cs.onSurface,
      ),
      icon: AppPlaybackIconTransition(
        child: isLoading
            ? SizedBox(
                key: const ValueKey('loading'),
                width: 20,
                height: 20,
                child: RepaintBoundary(
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: activeColor,
                  ),
                ),
              )
            : hasError
            ? Icon(
                Icons.refresh_rounded,
                key: const ValueKey('retry'),
                size: iconSize - 2,
              )
            : Icon(
                showPauseIcon ? Icons.pause_rounded : Icons.play_arrow_rounded,
                key: ValueKey(showPauseIcon),
                size: iconSize,
              ),
      ),
    );
    return Semantics(
      button: true,
      enabled: enabled,
      label: semanticLabel,
      child: showTooltip && Theme.of(context).platform != TargetPlatform.windows
          ? Tooltip(message: semanticLabel, child: button)
          : button,
    );
  }
}

class _ActiveSessionTitleSubtitle extends ConsumerWidget {
  const _ActiveSessionTitleSubtitle({
    super.key,
    required this.session,
    required this.displayName,
    required this.playbackError,
    required this.isLoading,
    required this.useAsmrOneErrorText,
    this.landscapeBar = false,
  });

  final PlaybackSessionSnapshot session;
  final String displayName;
  final String? playbackError;
  final bool isLoading;
  final bool useAsmrOneErrorText;
  final bool landscapeBar;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isAndroid = theme.platform == TargetPlatform.android;
    final isWindows = theme.platform == TargetPlatform.windows;
    final cs = theme.colorScheme;
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final title = displayName.replaceAll('\n', ' ');
    final windowsBar = isWindows && landscapeBar;
    final titleStyle = theme.textTheme.titleSmall?.copyWith(
      fontWeight: windowsBar
          ? FontWeight.w500
          : isWindows
          ? FontWeight.w600
          : FontWeight.w800,
      fontSize: 14,
      height: windowsBar ? 1.1 : (isWindows ? 1.18 : 1.12),
    );
    final secondaryStyle = theme.textTheme.bodySmall?.copyWith(
      color: playbackError == null ? cs.onSurfaceVariant : cs.error,
      fontWeight: windowsBar
          ? FontWeight.w400
          : isWindows
          ? FontWeight.w500
          : FontWeight.w600,
      fontSize: landscapeBar ? 12.0 : (isWindows ? 12.0 : 11.0),
      height: windowsBar ? 1.1 : (isWindows ? 1.18 : 1.15),
    );
    return PlaybackSubtitleCueBuilder(
      session: session,
      distinguishCueGaps: windowsBar,
      builder: (context, subtitleText) {
        final secondaryText = playbackError == null
            ? (isLoading
                  ? i18n.tr('playback_loading')
                  : subtitleText?.replaceAll('\n', ' '))
            : useAsmrOneErrorText
            ? localizedPlaybackErrorText(
                i18n,
                playbackError,
                useAsmrOneText: true,
              )
            : localizedPlaybackErrorText(i18n, playbackError);
        final showSecondary = secondaryText != null && secondaryText.isNotEmpty;
        final showCue = showSecondary && playbackError == null && !isLoading;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isAndroid || landscapeBar)
              Text(
                title,
                style: titleStyle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              )
            else
              SizedBox(
                width: double.infinity,
                child: MarqueeText(
                  text: title,
                  style: titleStyle,
                  scrollSpeed: 26,
                ),
              ),
            if (!windowsBar || showSecondary || subtitleText != null) ...[
              SizedBox(height: windowsBar ? 2.5 : 1.5),
              ExcludeSemantics(
                excluding: !showSecondary,
                child: Opacity(
                  opacity: showSecondary ? 1 : 0,
                  child: showCue && !isAndroid && !landscapeBar
                      ? SizedBox(
                          width: double.infinity,
                          child: MarqueeText(
                            text: secondaryText,
                            style: secondaryStyle,
                            pauseDuration: const Duration(milliseconds: 450),
                            scrollSpeed: 26,
                            edgePadding: 0,
                          ),
                        )
                      : SizedBox(
                          width: double.infinity,
                          child: Text(
                            showSecondary ? secondaryText : ' ',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: secondaryStyle,
                          ),
                        ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _ActiveSessionCover extends ConsumerStatefulWidget {
  const _ActiveSessionCover({
    required this.session,
    required this.track,
    required this.isRoutedDock,
    this.dimension,
    this.activeColor,
    this.landscapeBuilder,
    this.squareCover = false,
  });

  final Widget Function(Widget artwork)? landscapeBuilder;
  final PlaybackSessionSnapshot session;
  final MusicTrack? track;
  final bool isRoutedDock;

  final double? dimension;
  final Color? activeColor;
  final bool squareCover;

  @override
  ConsumerState<_ActiveSessionCover> createState() =>
      _ActiveSessionCoverState();
}

class _ActiveSessionCoverState extends ConsumerState<_ActiveSessionCover> {
  bool _tickerEnabled = true;
  (String, Object, Object?, Brightness, double)? _lastPrewarmKey;
  Future<String?>? _observedCoverFuture;
  int _coverFutureGeneration = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
  }

  @override
  void dispose() {
    cancelDetailCoverPrewarm(this);
    super.dispose();
  }

  void _schedulePrewarmIfNeeded({
    required String? initialPath,
    required Future<String?> coverFuture,
    required CoverImageResolution resolution,
    required ({String scope, int epoch, int revision})? coverRevision,
    required Brightness brightness,
    required double contrast,
  }) {
    if (widget.track?.isVideo == true) {
      cancelDetailCoverPrewarm(this);
      _lastPrewarmKey = null;
      return;
    }
    void scheduleForPath(String? resolvedPath) {
      if (!mounted || resolvedPath == null || resolvedPath.isEmpty) return;
      final key = (
        resolvedPath,
        resolution,
        coverRevision,
        brightness,
        contrast,
      );
      if (_lastPrewarmKey == key) return;
      _lastPrewarmKey = key;
      scheduleDetailCoverPrewarm(
        ownerKey: this,
        coverPath: resolvedPath,
        resolution: resolution,
        coverRevision: coverRevision,
        brightness: brightness,
        contrast: contrast,
        isStillValid: () => mounted && _tickerEnabled,
      );
    }

    if (initialPath != null && initialPath.isNotEmpty) {
      scheduleForPath(initialPath);
      return;
    }
    if (identical(_observedCoverFuture, coverFuture)) return;
    _observedCoverFuture = coverFuture;
    final generation = ++_coverFutureGeneration;
    unawaited(
      coverFuture.then((resolvedPath) {
        if (!mounted || generation != _coverFutureGeneration) return;
        scheduleForPath(resolvedPath);
      }, onError: (_, _) {}),
    );
  }

  Object? _cachedCoverRequestKey;
  Future<String?>? _cachedCoverFuture;

  Future<String?> _resolveCoverFuture({
    required Future<String?> Function() loadCover,
    required String? initialPath,
    required Object requestKey,
  }) {
    if (_cachedCoverRequestKey != requestKey || _cachedCoverFuture == null) {
      _cachedCoverRequestKey = requestKey;
      _cachedCoverFuture = initialPath != null && initialPath.isNotEmpty
          ? SynchronousFuture<String?>(initialPath)
          : loadCover();
    }
    return _cachedCoverFuture!;
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.read(libraryFacadeProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final effectiveColor = widget.activeColor ?? cs.primary;
    final d = widget.dimension ?? 48.0;
    final landscapeBuilder = widget.landscapeBuilder;
    final radius = widget.squareCover
        ? 6.0
        : landscapeBuilder == null
        ? coverProgressInnerDimension(d) / 2
        : LibraryLikeCardMetrics.coverRadius;
    final resolution = ref.watch(coverImageResolutionProvider);
    final initialPath = library.resolvedPlaybackCoverPathForTrack(widget.track);
    final trackPath = widget.session.currentTrackPath;
    final coverCache = library.coverArtworkCacheService;
    final coverScope =
        coverCache.coverSearchKeyForTrack(widget.track, trackPath: trackPath) ??
        trackPath;
    final revision = coverCache.revisionForScope(coverScope);
    final coverRevision = (
      scope: coverScope,
      epoch: revision.epoch,
      revision: revision.revision,
    );
    final coverUi = ref.read(libraryCoverUiControllerProvider);
    final coverFuture = _resolveCoverFuture(
      loadCover: () =>
          coverUi.deferredPlaybackCover(widget.track, context: context),
      initialPath: initialPath,
      requestKey: (
        coverUi,
        widget.track?.path,
        widget.track?.manualCoverPath,
        widget.track?.coverCachePath,
        widget.track?.remoteCoverUrl,
        initialPath,
        coverScope,
        revision,
      ),
    );
    _schedulePrewarmIfNeeded(
      initialPath: initialPath,
      coverFuture: coverFuture,
      resolution: resolution,
      coverRevision: coverRevision,
      brightness: theme.brightness,
      contrast: MediaQuery.highContrastOf(context) ? 1.0 : 0.0,
    );
    final coverCacheWidth = coverThumbnailCacheWidth(
      logicalWidth: d,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      resolution: resolution,
    );

    final artwork = SessionCoverAnchor(
      sessionId: widget.session.id,
      radius: radius,
      location: widget.isRoutedDock
          ? SessionCoverLocation.routedDock
          : SessionCoverLocation.dock,
      child: CoverArtworkFrame(
        borderRadius: BorderRadius.circular(radius),
        child: AsyncLocalCoverImage(
          onImageError:
              library.coverArtworkCacheService.reportArtworkReadFailure,
          future: coverFuture,
          requestKey: (widget.session.id, widget.track?.path),
          initialPath: initialPath,
          retryFutureBuilder: () =>
              library.playbackCoverPathFutureForTrack(widget.track),
          cacheWidth: coverCacheWidth,
          useDefaultCacheWidth: false,
          deferLoadDuringInteraction: true,
          fit: BoxFit.cover,
        ),
      ),
    );
    final thumbnail = SizedBox.square(
      key: ValueKey<String>('active_session_cover_${widget.session.id}'),
      dimension: d,
      child: landscapeBuilder != null || widget.squareCover
          ? artwork
          : SessionCoverProgressRing(
              session: widget.session,
              sessionId: widget.session.id,
              activeColor: effectiveColor,
              size: d,
              child: artwork,
            ),
    );
    if (landscapeBuilder == null) return thumbnail;

    final requestKey = (widget.session.id, trackPath);
    return SessionDetailTheme(
      coverPathFuture: coverFuture,
      initialCoverPath: initialPath,
      requestKey: requestKey,
      coverRevision: coverRevision,
      queueColorValue: widget.session.playbackQueue?.colorValue,
      child: Stack(
        fit: StackFit.expand,
        children: [
          SessionDetailBlurredCoverBackground(
            isDark: theme.brightness == Brightness.dark,
            requestKey: requestKey,
            coverPathFuture: coverFuture,
            initialCoverPath: initialPath,
            onImageError: coverCache.reportArtworkReadFailure,
          ),
          if (theme.platform == TargetPlatform.windows)
            Builder(
              builder: (context) {
                final tokens = AppDesignTokens.of(context);
                final isDark = theme.brightness == Brightness.dark;
                final scrimAlpha = tokens.pureBlack && isDark
                    ? 0.90
                    : tokens.highContrast
                    ? (isDark ? 0.82 : 0.78)
                    : (isDark ? 0.58 : 0.38);
                return ColoredBox(
                  color: cs.surface.withValues(alpha: scrimAlpha),
                );
              },
            ),
          Material(
            type: MaterialType.transparency,
            child: landscapeBuilder(thumbnail),
          ),
        ],
      ),
    );
  }
}
