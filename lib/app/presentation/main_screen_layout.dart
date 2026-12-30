part of 'main_screen.dart';

final _mainDestinationsProvider = Provider<List<MainDestination>>((ref) {
  final repository = ref.watch(settingsRepositoryProvider);
  final (:showLocal, :showAsmr, :showMy) = ref.watch(
    settingsStateProvider.select((state) {
      final settings = state.value ?? repository.slice.state;
      return (
        showLocal: settings.showLocalLibrary,
        showAsmr: settings.showAsmrOne,
        showMy: settings.showMyPage,
      );
    }),
  );
  return resolveMainDestinations(
    showLocalLibrary: showLocal,
    showAsmrOne: showAsmr,
    showMyPage: showMy,
  );
});

extension _MainScreenLayout on _MainScreenState {
  Widget _buildLandscapePlaybackBar() => Consumer(
    builder: (context, ref, _) {
      final sessions = ref.watch(
        mainOverlayUiProvider.select((state) => state.overlaySessions),
      );
      if (sessions.isEmpty) return const SizedBox.shrink();
      return SafeArea(
        top: false,
        left: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            _reportDesktopPlaybackRect(
              dockCollapsed: false,
              dockAreaWidth: constraints.maxWidth,
              expandedDockWidth: constraints.maxWidth,
            );
            return RepaintBoundary(
              key: _desktopPlaybackGeometryKey,
              child: ActiveSessionCarousel(
                sessions: sessions,
                presentation: ActiveSessionCarouselPresentation.landscapeBar,
                viewportFraction: 1,
                retainDockPages: true,
              ),
            );
          },
        ),
      );
    },
  );

  Widget _buildContentNavigator(
    BuildContext context, {
    required bool isDesktop,
    required bool isLandscapeLayout,
    required bool isLargeScreen,
    required bool hasOverlaySessions,
    required bool tinyMode,
  }) {
    final body = _buildBody(
      context,
      isDesktop: isDesktop,
      isLandscapeLayout: isLandscapeLayout,
      isLargeScreen: isLargeScreen,
    );
    // Secondary routes cover and reveal this same dock with their page motion.
    // Keep the page under the same parent when playback restores portrait.
    // Replacing this Stack with the body would dispose every loaded tab.
    final pageContent = Stack(
      fit: StackFit.expand,
      children: [
        body,
        if (!isDesktop)
          Consumer(
            builder: (context, ref, _) => _buildMobileBottomDock(
              context,
              i18n: ref.read(appLanguageProviderInstanceProvider),
              overlaySessions: ref.watch(
                mainOverlayUiProvider.select((state) => state.overlaySessions),
              ),
              tinyMode: tinyMode,
            ),
          ),
      ],
    );
    // Only the home page ignores IME height. Routes above it still need live
    // insets so search fields and dialogs can move clear of the keyboard.
    final mainPage = Builder(
      builder: (context) => MediaQuery.removeViewInsets(
        key: const ValueKey<String>('main_screen_keyboard_inset_boundary'),
        context: context,
        removeBottom: true,
        child: pageContent,
      ),
    );
    final navigation = WorkDetailNavigationScope.maybeOf(context);
    if (navigation == null) return mainPage;
    return MainContentNavigator(
      navigation: navigation,
      isLandscape: isLandscapeLayout,
      isDesktop: isDesktop,
      geometry: widget.playbackDockGeometry,
      // The root page keeps the main dock inset; routed pages use their host's.
      child: _wrapMobileOverlayInset(
        isDesktop: isDesktop,
        hasOverlaySessions: hasOverlaySessions,
        menuDismiss: navigation.menuDismiss,
        child: mainPage,
      ),
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required bool isDesktop,
    required bool isLandscapeLayout,
    required bool isLargeScreen,
  }) {
    final tokens = AppDesignTokens.of(context);
    final radius = BorderRadius.circular(
      isDesktop
          ? (isLargeScreen ? tokens.radiusSection : tokens.radiusControl)
          : tokens.radiusOverlay,
    );
    final padding = isDesktop
        ? (isLargeScreen
              ? const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xl,
                  vertical: AppSpacing.lg,
                )
              : const EdgeInsets.all(AppSpacing.sm))
        : EdgeInsets.zero;
    final destinations = ref.watch(_mainDestinationsProvider);
    Widget pageShell(BuildContext context, int actualIndex) {
      final page = _buildMainPage(
        context,
        actualIndex,
        destinations,
        isLandscapeLayout: isLandscapeLayout,
      );

      return KeyedSubtree(
        key: ValueKey<String>(
          'main_page_fade_${destinations[actualIndex].type.name}',
        ),
        child: page,
      );
    }

    final pageCs = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: isDesktop && !isLandscapeLayout ? padding : EdgeInsets.zero,
        child: DecoratedBox(
          decoration: isDesktop
              ? BoxDecoration(
                  color: isLandscapeLayout
                      ? pageCs.surface
                      : pageCs.surfaceContainerLow,
                  borderRadius: isLandscapeLayout ? BorderRadius.zero : radius,
                  border: isLandscapeLayout
                      ? null
                      : Border.all(
                          color: appOverlayBorderColor(
                            pageCs,
                            AppDesignTokens.of(context),
                          ),
                        ),
                  boxShadow: isLandscapeLayout
                      ? null
                      : [
                          BoxShadow(
                            color: pageCs.shadow.withValues(alpha: 0.1),
                            blurRadius: 28,
                            offset: const Offset(0, 12),
                          ),
                        ],
                )
              : const BoxDecoration(),
          child: ClipRRect(
            borderRadius: isDesktop
                ? (isLandscapeLayout ? BorderRadius.zero : radius)
                : BorderRadius.zero,
            clipBehavior: isDesktop && !isLandscapeLayout
                ? Clip.hardEdge
                : Clip.none,
            child: ColoredBox(
              key: const ValueKey<String>('main_page_canvas'),
              color: pageCs.surface,
              child: AppFadeThroughIndexedStack.lazy(
                key: const ValueKey<String>('main_page_stack'),
                duration: AppInteractionEffects.of(context).tabSwitchDuration,
                separateHeader: true,
                prepareAdjacentPages: ref.watch(coreRuntimeReadyProvider),
                prepareUnvisitedPages: true,
                indexListenable: _activePageIndex,
                itemCount: destinations.length,
                itemIds: [
                  for (final destination in destinations) destination.type,
                ],
                contentRevision: isLandscapeLayout,
                itemBuilder: pageShell,
                wrapItem: (child, visible) =>
                    _MainTabOverlayInset(visible: visible, child: child),
                onIndexSelected: _switchPage,
                onDragPositionChanged: (position) {
                  if (mounted) _pageDragPosition.value = position;
                },
                onTransitionCompleted: _handlePageTransitionCompleted,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openTimerSettingsPage(
    BuildContext context,
    _TimerPresentation timerState,
  ) {
    return showTimerSettingsPanel(
      context,
      initialCompactDetail: timerState.duration != null,
    );
  }

  Widget _buildBottomBar(
    BuildContext context, {
    required bool isPlaybackExpanded,
    required Animation<double> appearance,
    required Animation<double> expansion,
    required Animation<double> rowProgress,
    required double availableWidth,
    required VoidCallback onCurrentTap,
  }) {
    final destinations = ref.watch(_mainDestinationsProvider);

    return ValueListenableBuilder<int>(
      valueListenable: _activePageIndex,
      builder: (context, selectedIndex, _) => _buildBottomBarContent(
        context,
        destinations,
        selectedIndex,
        isPlaybackExpanded: isPlaybackExpanded,
        appearance: appearance,
        expansion: expansion,
        rowProgress: rowProgress,
        availableWidth: availableWidth,
        onCurrentTap: onCurrentTap,
      ),
    );
  }

  Widget _buildBottomBarContent(
    BuildContext context,
    List<MainDestination> destinations,
    int selectedIndex, {
    required bool isPlaybackExpanded,
    required Animation<double> appearance,
    required Animation<double> expansion,
    required Animation<double> rowProgress,
    required double availableWidth,
    required VoidCallback onCurrentTap,
  }) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    return _MobileBottomBarContent(
      destinations: destinations,
      selectedIndex: selectedIndex,
      isPlaybackExpanded: isPlaybackExpanded,
      appearance: appearance,
      expansion: expansion,
      rowProgress: rowProgress,
      availableWidth: availableWidth,
      onCurrentTap: onCurrentTap,
      onSwitchPage: _switchPage,
      pageDragPosition: _pageDragPosition,
      i18n: i18n,
    );
  }

  Widget _buildMobileBottomDock(
    BuildContext context, {
    required AppLanguageProvider i18n,
    required List<PlaybackSessionSnapshot> overlaySessions,
    bool tinyMode = false,
  }) {
    final detailNavigation = WorkDetailNavigationScope.maybeOf(context);
    final isLandscape = WorkDetailNavigationScope.isLandscapeOf(context);
    final routedDockActive = widget.playbackDockGeometry?.routedDockActive;
    final visibilitySource = routedDockActive ?? detailNavigation;
    if (_mobileDockVisibilityListenable == null ||
        !identical(_mobileDockVisibilitySource, visibilitySource)) {
      _mobileDockVisibilitySource = visibilitySource;
      _mobileDockVisibilityListenable = Listenable.merge([
        visibilitySource,
        _mobilePlaybackRaised,
        _mobilePlaybackExpanded,
      ]);
    }
    return ListenableBuilder(
      listenable: _mobileDockVisibilityListenable!,
      builder: (context, _) {
        final isPlaybackHidden =
            !isLandscape &&
            (routedDockActive?.value ?? detailNavigation?.isOpen ?? false);
        if (AppDesignTokens.of(context).isClassicMenuBarStyle) {
          if (tinyMode) return const SizedBox.expand(key: ValueKey('capsule'));
          return MobileClassicBottomDock(
            key: const ValueKey('capsule'),
            overlaySessions: overlaySessions,
            destinations: ref.watch(_mainDestinationsProvider),
            activePageIndex: _activePageIndex,
            pageDragPosition: _pageDragPosition,
            i18n: i18n,
            mobilePlaybackGeometryKey: _mobilePlaybackGeometryKey,
            isPlaybackHidden: isPlaybackHidden,
            onSwitchPage: _switchPage,
            onReportPlaybackCoverRect: _reportMobilePlaybackCoverRect,
          );
        }
        return _buildMobileBottomCapsule(
          context,
          key: const ValueKey('capsule'),
          i18n: i18n,
          overlaySessions: overlaySessions,
          tinyMode: tinyMode,
          isPlaybackHidden: isPlaybackHidden,
        );
      },
    );
  }

  Widget _buildMobileBottomCapsule(
    BuildContext context, {
    Key? key,
    required AppLanguageProvider i18n,
    required List<PlaybackSessionSnapshot> overlaySessions,
    bool tinyMode = false,
    bool isPlaybackHidden = false,
  }) {
    if (tinyMode) return SizedBox.expand(key: key);
    final maskHeight =
        kActiveSessionCarouselDockHeight +
        max(MediaQuery.paddingOf(context).bottom, kMobileDockBottomMargin) +
        2.0;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final destinationCount = ref.watch(
      _mainDestinationsProvider.select((list) => list.length),
    );
    final isNarrowFiveTab = screenWidth < 360 && destinationCount >= 5;
    final dockHorizontalPadding = isNarrowFiveTab ? 4.0 : AppSpacing.sm;
    final dockWidthFactor = isNarrowFiveTab
        ? 1.0
        : AppShellMetrics.mobileDockWidthFactor;
    return MobileDockCapsuleContent(
      overlaySessions: overlaySessions,
      isPlaybackExpanded:
          overlaySessions.isNotEmpty && _isMobilePlaybackExpanded,
      isPlaybackRaised: _isMobilePlaybackRaised,
      isPlaybackHidden: isPlaybackHidden,
      i18n: i18n,
      mobilePlaybackGeometryKey: _mobilePlaybackGeometryKey,
      onShowPlayback: _showMobilePlayback,
      onShowDestinations: _showMobileDestinations,
      onTogglePlaybackRow: _toggleMobilePlaybackRow,
      onReportPlaybackCoverRect: _reportMobilePlaybackCoverRect,
      buildBottomBar: _buildBottomBar,
      wrapDock: (dock, rowProgress) => Stack(
        key: key,
        fit: StackFit.expand,
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: CustomSingleChildLayout(
              delegate: _DockMaskLayout(maskHeight, rowProgress),
              child: const IgnorePointer(
                child: AppEdgeFadeMask(
                  key: ValueKey<String>('mobile_bottom_capsule_fade_mask'),
                  direction: AppEdgeFadeDirection.towardBottom,
                ),
              ),
            ),
          ),
          SafeArea(
            top: false,
            minimum: const EdgeInsets.only(bottom: kMobileDockBottomMargin),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: dockHorizontalPadding,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: AppShellMetrics.mobileDockMaxWidth,
                  ),
                  child: SizedBox(
                    width: double.infinity,
                    child: FractionallySizedBox(
                      key: const ValueKey<String>(
                        'mobile_bottom_capsule_panel',
                      ),
                      widthFactor: dockWidthFactor,
                      child: dock,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopNavigation(
    BuildContext context,
    AppLanguageProvider i18n,
    List<PlaybackSessionSnapshot> overlaySessions, {
    required bool isMenuCollapsed,
    bool canToggleMenu = true,
    bool isOverlayDrawer = false,
  }) {
    final destinations = ref.watch(_mainDestinationsProvider);
    final canOpenFloatingPlayer =
        defaultTargetPlatform == TargetPlatform.windows &&
        ref.watch(
          floatingPlaybackSessionsProvider.select(
            (sessions) => sessions.isNotEmpty,
          ),
        );

    return DesktopMainNavigation(
      i18n: i18n,
      overlaySessions: overlaySessions,
      destinations: destinations,
      isOverlayDrawer: isOverlayDrawer,
      isMenuCollapsed: isMenuCollapsed,
      expandAnimation: _sidebarExpandCurve,
      activePageIndex: _activePageIndex,
      menuIconKeys: _menuIconKeys,
      menuIconLinks: _menuIconLinks,
      collapseOffset: _menuIconCollapseOffset,
      onSwitchPage: _switchPage,
      onToggleMenu: canToggleMenu ? _toggleMenuCollapsed : null,
      onOpenFloatingPlayer: canOpenFloatingPlayer
          ? () => unawaited(openWindowsFloatingPlayer(context, i18n))
          : null,
      playbackGeometryKey: _desktopPlaybackGeometryKey,
      onReportPlaybackRect: _reportDesktopPlaybackRect,
      pageDragPosition: _pageDragPosition,
    );
  }

  Widget _wrapMobileOverlayInset({
    required bool isDesktop,
    required bool hasOverlaySessions,
    required ValueNotifier<VoidCallback?>? menuDismiss,
    required Widget child,
  }) {
    // Keep the navigator's ancestors stable while playback restores portrait.
    return ValueListenableBuilder<bool?>(
      valueListenable: _mobilePlaybackRaised,
      child: child,
      builder: (context, _, child) => MobileOverlayInset(
        bottomInset: isDesktop
            ? 0.0
            : _mobileContentInset(
                context,
                hasOverlaySessions: hasOverlaySessions,
              ),
        menuOverlayKey: _mainMenuOverlayKey,
        menuDismiss: menuDismiss,
        child: child!,
      ),
    );
  }

  double _mobileContentInset(
    BuildContext context, {
    required bool hasOverlaySessions,
  }) {
    final systemBottom = MediaQuery.paddingOf(context).bottom;
    if (AppDesignTokens.of(context).isClassicMenuBarStyle) {
      return systemBottom +
          kClassicMobileNavBarHeight +
          (hasOverlaySessions ? kClassicMobilePlaybackBarHeight : 0.0);
    }
    final hasRaisedPlayback = _isMobilePlaybackRaised && hasOverlaySessions;
    return max(systemBottom, kMobileDockBottomMargin) +
        kActiveSessionCarouselDockHeight +
        (hasRaisedPlayback ? MobileDockCapsuleContentState.rowTravel : 0);
  }
}

class _MainTabOverlayInset extends StatefulWidget {
  const _MainTabOverlayInset({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  State<_MainTabOverlayInset> createState() => _MainTabOverlayInsetState();
}

class _MainTabOverlayInsetState extends State<_MainTabOverlayInset> {
  double _bottomInset = 0;

  @override
  Widget build(BuildContext context) {
    final overlay = context
        .dependOnInheritedWidgetOfExactType<MobileOverlayInset>();
    // A retained tab can reuse its layout until the stack prepares it again.
    if (widget.visible) _bottomInset = overlay?.bottomInset ?? 0;
    return MobileOverlayInset(
      bottomInset: _bottomInset,
      menuOverlayKey: overlay?.menuOverlayKey,
      menuDismiss: overlay?.menuDismiss,
      child: widget.child,
    );
  }
}

class _MobileBottomBarGeometry {
  _MobileBottomBarGeometry({
    required this.availableWidth,
    required this.destinationCount,
    required this.appearance,
    required this.expansion,
    required this.rowProgress,
  }) : inlineShare = appearance * (1 - rowProgress),
       expand = expansion * (1 - rowProgress),
       navigationLeft =
           MobileDockCapsuleContentState.inlinePlaybackWidth(
             availableWidth,
             expansion,
           ) *
           appearance *
           (1 - rowProgress),
       _destinationRects = List<Rect?>.filled(destinationCount, null),
       _indicatorRects = List<Rect?>.filled(destinationCount, null) {
    final width = availableWidth - navigationLeft;
    final innerWidth = (width - indicatorInset * 2).clamp(0.0, width);
    slotWidth = innerWidth / destinationCount;
    // Reserve outer capsule insets so every indicator slot shares the same
    // width while outer destinations keep full-edge hit targets.
    final menuInnerWidth =
        (availableWidth -
                kActiveSessionCarouselDockHeight * inlineShare -
                indicatorInset * 2)
            .clamp(0.0, availableWidth);
    menuSlotBaseWidth = menuInnerWidth / destinationCount;
    shapeProgress = kAppSpringCurve.transform(
      ((expand - 0.25) / 0.5).clamp(0.0, 1.0),
    );
    fadeProgress = kAppSpringCurve.transform(expand);
    firstProgress = kAppSpringCurve.transform((expand / 0.2).clamp(0.0, 1.0));
    otherProgress = kAppSpringCurve.transform(
      ((expand - 0.2) / 0.45).clamp(0.0, 1.0),
    );
    indicatorMinLeft = navigationLeft + indicatorInset;
    indicatorMaxRight = availableWidth - indicatorInset;
  }

  static const double indicatorInset = 6.0;

  final double availableWidth;
  final int destinationCount;
  final double appearance;
  final double expansion;
  final double rowProgress;
  final double inlineShare;
  final double expand;
  final double navigationLeft;
  late final double slotWidth;
  late final double menuSlotBaseWidth;
  late final double shapeProgress;
  late final double fadeProgress;
  late final double firstProgress;
  late final double otherProgress;
  late final double indicatorMinLeft;
  late final double indicatorMaxRight;
  final List<Rect?> _destinationRects;
  final List<Rect?> _indicatorRects;

  bool matches({
    required double availableWidth,
    required int destinationCount,
    required double appearance,
    required double expansion,
    required double rowProgress,
  }) =>
      this.availableWidth == availableWidth &&
      this.destinationCount == destinationCount &&
      this.appearance == appearance &&
      this.expansion == expansion &&
      this.rowProgress == rowProgress;

  Rect destinationRect(int index) {
    final cached = _destinationRects[index];
    if (cached != null) return cached;
    const height = kActiveSessionCarouselDockHeight;
    final isFirst = index == 0;
    final isLast = index == destinationCount - 1;
    final outerEdgeInset =
        (isFirst ? indicatorInset : 0.0) + (isLast ? indicatorInset : 0.0);
    // Morph from the full menu cell to the single control. The shrinking
    // viewport would otherwise make the cell narrower than its final size.
    final menuSlotWidth = menuSlotBaseWidth + outerEdgeInset;
    final buttonWidth = lerpDouble(menuSlotWidth, height, shapeProgress)!;
    final progress = isFirst ? firstProgress : otherProgress;
    final distanceFromRight = isLast
        ? 0.0
        : indicatorInset + (destinationCount - 1 - index) * slotWidth;
    final rect = Rect.fromLTWH(
      availableWidth - buttonWidth - distanceFromRight * (1 - progress),
      0,
      buttonWidth,
      height,
    );
    _destinationRects[index] = rect;
    return rect;
  }

  Rect indicatorRect(int index) {
    final cached = _indicatorRects[index];
    if (cached != null) return cached;
    final destination = destinationRect(index);
    final rect = Rect.fromLTRB(
      destination.left.clamp(indicatorMinLeft, indicatorMaxRight),
      destination.top + indicatorInset,
      destination.right.clamp(indicatorMinLeft, indicatorMaxRight),
      destination.bottom - indicatorInset,
    );
    _indicatorRects[index] = rect;
    return rect;
  }

  /// Indicator bounds relative to the destination cell, so tap ink matches
  /// the selected highlight instead of filling the full-height hit target.
  Rect inkRect(int index) =>
      indicatorRect(index).shift(-destinationRect(index).topLeft);
}

class _MobileBottomBarContent extends StatefulWidget {
  const _MobileBottomBarContent({
    required this.destinations,
    required this.selectedIndex,
    required this.isPlaybackExpanded,
    required this.appearance,
    required this.expansion,
    required this.rowProgress,
    required this.availableWidth,
    required this.onCurrentTap,
    required this.onSwitchPage,
    required this.pageDragPosition,
    required this.i18n,
  });

  final List<MainDestination> destinations;
  final int selectedIndex;
  final bool isPlaybackExpanded;
  final Animation<double> appearance;
  final Animation<double> expansion;
  final Animation<double> rowProgress;
  final double availableWidth;
  final VoidCallback onCurrentTap;
  final ValueChanged<int> onSwitchPage;
  final ValueListenable<double?> pageDragPosition;
  final AppLanguageProvider i18n;

  @override
  State<_MobileBottomBarContent> createState() =>
      _MobileBottomBarContentState();
}

class _MobileBottomBarContentState extends State<_MobileBottomBarContent> {
  late Listenable _motionListenable;
  late _BottomDestinationOpacityAnimation _inactiveOpacity;
  _MobileBottomBarGeometry? _cachedGeometry;

  @override
  void initState() {
    super.initState();
    _initMotionListenables();
  }

  void _initMotionListenables() {
    _motionListenable = Listenable.merge([
      widget.appearance,
      widget.expansion,
      widget.rowProgress,
    ]);
    _inactiveOpacity = _BottomDestinationOpacityAnimation(
      widget.expansion,
      widget.rowProgress,
    );
  }

  @override
  void didUpdateWidget(covariant _MobileBottomBarContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.appearance != widget.appearance ||
        oldWidget.expansion != widget.expansion ||
        oldWidget.rowProgress != widget.rowProgress) {
      _initMotionListenables();
      _cachedGeometry = null;
    } else if (oldWidget.availableWidth != widget.availableWidth ||
        oldWidget.destinations.length != widget.destinations.length) {
      _cachedGeometry = null;
    }
  }

  _MobileBottomBarGeometry _geometry() {
    final appearance = widget.appearance.value;
    final expansion = widget.expansion.value;
    final rowProgress = widget.rowProgress.value;
    final existing = _cachedGeometry;
    if (existing != null &&
        existing.matches(
          availableWidth: widget.availableWidth,
          destinationCount: widget.destinations.length,
          appearance: appearance,
          expansion: expansion,
          rowProgress: rowProgress,
        )) {
      return existing;
    }
    return _cachedGeometry = _MobileBottomBarGeometry(
      availableWidth: widget.availableWidth,
      destinationCount: widget.destinations.length,
      appearance: appearance,
      expansion: expansion,
      rowProgress: rowProgress,
    );
  }

  ({double fontSize, double captionHeight, double iconSize, double horizontalPadding})
  _resolveCaptionMetrics(
    BuildContext context,
    List<MainDestination> destinations,
  ) {
    const baseFontSize = 11.0;
    const minReadableFontSize = 8.5;
    const baseCaptionHeight = 13.0;
    const baseIconSize = 22.0;
    const captionLineHeight = 1.15;
    const bottomInset = AppSpacing.xxs;
    // Compute exact horizontal clearance from the stadium end-cap arc at the
    // caption baseline (`y = bottomInset` above the stadium bottom).
    const stadiumHeight =
        kActiveSessionCarouselDockHeight -
        _MobileBottomBarGeometry.indicatorInset * 2;
    const stadiumRadius = stadiumHeight / 2;
    const dy = stadiumRadius - bottomInset;
    final horizontalPadding = (stadiumRadius -
            sqrt(max(0.0, stadiumRadius * stadiumRadius - dy * dy)))
        .ceilToDouble();
    final scaledTargetFontSize = MediaQuery.textScalerOf(
      context,
    ).scale(baseFontSize).clamp(baseFontSize, 14.5).toDouble();
    final geometry = _geometry();
    // Measure against the narrowest stadium width a destination can occupy
    // (either normal menu slot or the collapsed 44px circular active pill).
    final slotInnerWidth = max(
      20.0,
      geometry.menuSlotBaseWidth - horizontalPadding * 2,
    );
    final baseStyle = Theme.of(context).textTheme.labelSmall?.copyWith(
      fontSize: scaledTargetFontSize,
      height: captionLineHeight,
      letterSpacing: 0,
      fontWeight: FontWeight.w600,
    );
    final textDirection = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final boldText = MediaQuery.boldTextOf(context);
    final effectiveStyle = boldText
        ? (baseStyle ?? const TextStyle()).merge(
            const TextStyle(fontWeight: FontWeight.bold),
          )
        : baseStyle;

    var maxCaptionWidth = 0.0;
    for (final item in destinations) {
      final painter = TextPainter(
        text: TextSpan(
          text: widget.i18n.tr(item.compactLabelKey),
          style: effectiveStyle,
        ),
        textDirection: textDirection,
        locale: locale,
        maxLines: 1,
      )..layout();
      if (painter.width > maxCaptionWidth) {
        maxCaptionWidth = painter.width;
      }
      painter.dispose();
    }

    final fitScale = maxCaptionWidth > slotInnerWidth && maxCaptionWidth > 0
        ? (slotInnerWidth / maxCaptionWidth).clamp(0.0, 1.0)
        : 1.0;
    final uniformFontSize = (scaledTargetFontSize * fitScale)
        .clamp(minReadableFontSize, scaledTargetFontSize)
        .toDouble();
    final captionHeight = max(
      baseCaptionHeight,
      (uniformFontSize * captionLineHeight).ceilToDouble(),
    );
    final iconSize = (baseIconSize - (captionHeight - baseCaptionHeight))
        .clamp(18.0, baseIconSize)
        .toDouble();
    return (
      fontSize: uniformFontSize,
      captionHeight: captionHeight,
      iconSize: iconSize,
      horizontalPadding: horizontalPadding,
    );
  }

  @override
  Widget build(BuildContext context) {
    final destinations = widget.destinations;
    final cs = Theme.of(context).colorScheme;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final activeIndex = widget.selectedIndex.clamp(0, destinations.length - 1);
    final captionMetrics = _resolveCaptionMetrics(context, destinations);
    final entries = destinations.asMap().entries.toList();
    // Keep the active destination on top throughout collapsing and expanding,
    // smoothly folding inactive destinations beneath it.
    final layeredEntries = [
      ...entries.where((entry) => entry.key != activeIndex),
      entries[activeIndex],
    ];

    Widget buildDestinationChild(MapEntry<int, MainDestination> entry) {
      final index = entry.key;
      final item = destinations[index];
      final selected = index == activeIndex;
      final label = widget.i18n.tr(item.labelKey);
      final inactive = cs.onSurfaceVariant.withValues(
        alpha: AppDesignTokens.of(context).highContrast ? 1 : 0.78,
      );
      final color = selected ? cs.primary : inactive;

      final icon = AnimatedSwitcher(
        duration: disableAnimations ? Duration.zero : kAppMotionFast,
        switchInCurve: kAppSpringCurve,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) => disableAnimations
            ? child
            : FadeTransition(
                opacity: animation,
                child: ScaleTransition(
                  scale: animation.drive(Tween<double>(begin: 0.85, end: 1)),
                  child: child,
                ),
              ),
        child: item.buildIcon(
          key: ValueKey<bool>(selected),
          selected: selected,
          size: captionMetrics.iconSize,
        ),
      );
      final caption = Text(
        widget.i18n.tr(item.compactLabelKey),
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        textScaler: TextScaler.noScaling,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: color,
          fontSize: captionMetrics.fontSize,
          height: 1.15,
          letterSpacing: 0,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
        ),
      );

      return IgnorePointer(
        ignoring: widget.isPlaybackExpanded && !selected,
        child: ExcludeSemantics(
          excluding: widget.isPlaybackExpanded && !selected,
          child: Semantics(
            key: ValueKey<String>('main_destination_${item.labelKey}'),
            button: true,
            selected: selected,
            label: label,
            hint: widget.isPlaybackExpanded && selected
                ? widget.i18n.tr('dock_show_navigation')
                : null,
            child: Material(
              type: MaterialType.transparency,
              child: IconTheme.merge(
                data: IconThemeData(color: color),
                child: _BottomDestinationInkResponse(
                  inkKey: ValueKey<String>(
                    'main_destination_ink_${item.labelKey}',
                  ),
                  onTap: widget.isPlaybackExpanded && selected
                      ? widget.onCurrentTap
                      : () => widget.onSwitchPage(index),
                  inkRect: () => _geometry().inkRect(index),
                  child: CustomSingleChildLayout(
                    delegate: _DestinationContentLayout(
                      index: index,
                      geometry: _geometry,
                      relayout: _motionListenable,
                    ),
                    child: RepaintBoundary(
                      child: ExcludeSemantics(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            SizedBox.square(
                              dimension: captionMetrics.iconSize,
                              child: icon,
                            ),
                            const SizedBox(height: 1),
                            // Leave room for the curved ends near the bottom of the highlight.
                            Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: captionMetrics.horizontalPadding,
                              ),
                              child: SizedBox(
                                height: captionMetrics.captionHeight,
                                child: Align(
                                  alignment: Alignment.bottomCenter,
                                  child: caption,
                                ),
                              ),
                            ),
                            const SizedBox(height: AppSpacing.xxs),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final scale = _inactiveOpacity.drive(Tween<double>(begin: 0.85, end: 1));
    final destinationChildren = <int, Widget>{
      for (final entry in layeredEntries)
        entry.key: entry.key == activeIndex
            ? buildDestinationChild(entry)
            : FadeTransition(
                opacity: _inactiveOpacity,
                child: ScaleTransition(
                  scale: scale,
                  child: buildDestinationChild(entry),
                ),
              ),
    };
    final indicatorBox = IgnorePointer(
      child: DecoratedBox(
        key: const ValueKey('mobile_navigation_indicator'),
        decoration: ShapeDecoration(
          color: SlidingSelectionIndicator.fill(
            cs.primary,
            brightness: cs.brightness,
          ),
          shape: SlidingSelectionIndicator.shape,
        ),
      ),
    );
    final layoutKey = Object.hashAll(destinations.map((item) => item.type));
    final indicator = SlidingSelectionIndicator(
      index: activeIndex,
      layoutKey: layoutKey,
      dragPosition: widget.pageDragPosition,
      child: RepaintBoundary(child: indicatorBox),
      builder: (context, position, child) => CustomSingleChildLayout(
        delegate: _NavigationIndicatorLayout(
          position,
          _geometry,
          _motionListenable,
        ),
        child: child,
      ),
    );
    return CustomMultiChildLayout(
      delegate: _DestinationLayout(
        _geometry,
        _motionListenable,
        destinations.length,
        widget.availableWidth,
      ),
      children: [
        LayoutId(id: -1, child: indicator),
        for (final entry in layeredEntries)
          LayoutId(
            key: ValueKey(entry.value.type),
            id: entry.key,
            child: entry.key == activeIndex
                ? destinationChildren[entry.key]!
                : _InactiveDestination(
                    opacity: _inactiveOpacity,
                    child: destinationChildren[entry.key]!,
                  ),
          ),
      ],
    );
  }
}

class _InactiveDestination extends StatefulWidget {
  const _InactiveDestination({required this.opacity, required this.child});
  final Animation<double> opacity;
  final Widget child;

  @override
  State<_InactiveDestination> createState() => _InactiveDestinationState();
}

class _InactiveDestinationState extends State<_InactiveDestination> {
  late bool _hidden;

  @override
  void initState() {
    super.initState();
    _hidden = widget.opacity.value == 0;
    widget.opacity.addListener(_sync);
  }

  @override
  void didUpdateWidget(_InactiveDestination oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.opacity != widget.opacity) {
      oldWidget.opacity.removeListener(_sync);
      widget.opacity.addListener(_sync);
    }
    _hidden = widget.opacity.value == 0;
  }

  void _sync() {
    final hidden = widget.opacity.value == 0;
    if (hidden != _hidden) setState(() => _hidden = hidden);
  }

  @override
  Widget build(BuildContext context) =>
      Offstage(offstage: _hidden, child: widget.child);

  @override
  void dispose() {
    widget.opacity.removeListener(_sync);
    super.dispose();
  }
}

class _DestinationLayout extends MultiChildLayoutDelegate {
  _DestinationLayout(this.geometry, this.motion, this.count, this.width)
    : super(relayout: motion);

  final _MobileBottomBarGeometry Function() geometry;
  final Listenable motion;
  final int count;
  final double width;

  @override
  void performLayout(Size size) {
    final current = geometry();
    layoutChild(-1, BoxConstraints.tight(size));
    positionChild(-1, Offset.zero);
    for (var index = 0; index < count; index++) {
      final rect = current.destinationRect(index);
      layoutChild(index, BoxConstraints.tight(rect.size));
      positionChild(index, rect.topLeft);
    }
  }

  @override
  bool shouldRelayout(_DestinationLayout oldDelegate) =>
      oldDelegate.motion != motion ||
      oldDelegate.count != count ||
      oldDelegate.width != width ||
      oldDelegate.geometry != geometry;
}

class _NavigationIndicatorLayout extends SingleChildLayoutDelegate {
  _NavigationIndicatorLayout(this.position, this.geometry, this.motion)
    : super(relayout: Listenable.merge([position, motion]));

  final Listenable motion;
  final Animation<double> position;
  final _MobileBottomBarGeometry Function() geometry;

  Rect get _rect => SlidingSelectionIndicator.rectAt(
    position.value,
    geometry().indicatorRect,
  )!;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tight(_rect.size);

  @override
  Offset getPositionForChild(Size size, Size childSize) => _rect.topLeft;

  @override
  bool shouldRelayout(_NavigationIndicatorLayout oldDelegate) =>
      oldDelegate.position != position ||
      oldDelegate.motion != motion ||
      oldDelegate.geometry != geometry;
}

class _DockMaskLayout extends SingleChildLayoutDelegate {
  _DockMaskLayout(this.baseHeight, this.row) : super(relayout: row);

  final double baseHeight;
  final Animation<double> row;

  @override
  Size getSize(BoxConstraints constraints) => Size(
    constraints.maxWidth,
    baseHeight + row.value * MobileDockCapsuleContentState.rowTravel,
  );

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tight(constraints.constrain(getSize(constraints)));

  @override
  bool shouldRelayout(_DockMaskLayout oldDelegate) =>
      baseHeight != oldDelegate.baseHeight || row != oldDelegate.row;
}

class _DestinationContentLayout extends SingleChildLayoutDelegate {
  _DestinationContentLayout({
    required this.index,
    required this.geometry,
    required Listenable relayout,
  }) : super(relayout: relayout);

  final int index;
  final _MobileBottomBarGeometry Function() geometry;

  Rect get _bounds => geometry().inkRect(index);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tight(_bounds.size);

  @override
  Offset getPositionForChild(Size size, Size childSize) => _bounds.topLeft;

  @override
  bool shouldRelayout(_DestinationContentLayout oldDelegate) =>
      oldDelegate.index != index || oldDelegate.geometry != geometry;
}

class _BottomDestinationOpacityAnimation extends Animation<double> {
  _BottomDestinationOpacityAnimation(this._expansion, this._rowProgress);

  final Animation<double> _expansion;
  final Animation<double> _rowProgress;

  @override
  void addListener(VoidCallback listener) {
    _expansion.addListener(listener);
    _rowProgress.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    _expansion.removeListener(listener);
    _rowProgress.removeListener(listener);
  }

  @override
  void addStatusListener(AnimationStatusListener listener) {
    _expansion.addStatusListener(listener);
    _rowProgress.addStatusListener(listener);
  }

  @override
  void removeStatusListener(AnimationStatusListener listener) {
    _expansion.removeStatusListener(listener);
    _rowProgress.removeStatusListener(listener);
  }

  @override
  AnimationStatus get status => _expansion.status;

  @override
  double get value =>
      1 -
      kAppSpringCurve.transform(_expansion.value * (1 - _rowProgress.value));
}
