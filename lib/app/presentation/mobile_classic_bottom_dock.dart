import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/widgets/app_buttons.dart';
import '../../core/widgets/app_glass_surface.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/sliding_selection_indicator.dart';
import '../../features/player/application/playback_session_snapshot.dart';
import '../../features/player/presentation/active_session_carousel.dart';
import '../../features/player/presentation/playlist/session_detail_route.dart';
import '../localization/app_language_provider.dart';
import '../theme/app_design_tokens.dart';
import '../theme/app_styles.dart';
import 'main_destination.dart';

const double kClassicMobilePlaybackBarHeight = 52.0;
const double kClassicMobileNavBarHeight = 52.0;

/// Full-width docked two-row rectangular bottom bar for Android portrait in
/// classic bar style: upper playback strip (auto-hidden when empty) over lower
/// page navigation row.
class MobileClassicBottomDock extends StatefulWidget {
  const MobileClassicBottomDock({
    super.key,
    required this.overlaySessions,
    required this.destinations,
    required this.activePageIndex,
    required this.pageDragPosition,
    required this.i18n,
    required this.mobilePlaybackGeometryKey,
    required this.isPlaybackHidden,
    required this.onSwitchPage,
    required this.onReportPlaybackCoverRect,
  });

  final List<PlaybackSessionSnapshot> overlaySessions;
  final List<MainDestination> destinations;
  final ValueListenable<int> activePageIndex;
  final ValueListenable<double?> pageDragPosition;
  final AppLanguageProvider i18n;
  final GlobalKey mobilePlaybackGeometryKey;
  final bool isPlaybackHidden;
  final ValueChanged<int> onSwitchPage;
  final VoidCallback onReportPlaybackCoverRect;

  @override
  State<MobileClassicBottomDock> createState() =>
      _MobileClassicBottomDockState();
}

class _MobileClassicBottomDockState extends State<MobileClassicBottomDock> {
  final GlobalKey _navRowKey = GlobalKey();
  List<GlobalKey> _slotKeys = const <GlobalKey>[];

  @override
  void initState() {
    super.initState();
    _syncSlotKeys();
  }

  @override
  void didUpdateWidget(covariant MobileClassicBottomDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncSlotKeys();
    if (oldWidget.overlaySessions.length != widget.overlaySessions.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onReportPlaybackCoverRect();
      });
    }
  }

  void _syncSlotKeys() {
    final count = widget.destinations.length;
    if (_slotKeys.length == count) return;
    _slotKeys = List<GlobalKey>.generate(
      count,
      (index) => index < _slotKeys.length ? _slotKeys[index] : GlobalKey(),
      growable: false,
    );
  }

  ({double fontSize, double iconSize}) _resolveNavMetrics(
    BuildContext context,
    double availableWidth,
  ) {
    const baseFontSize = 11.0;
    const minReadableFontSize = 9.0;
    const baseIconSize = 21.0;
    final count = math.max(1, widget.destinations.length);
    final slotWidth = math.max(24.0, (availableWidth - 12.0) / count - 10.0);
    final scaledTarget = MediaQuery.textScalerOf(
      context,
    ).scale(baseFontSize).clamp(baseFontSize, 13.5).toDouble();
    final baseStyle = Theme.of(context).textTheme.labelSmall?.copyWith(
      fontSize: scaledTarget,
      height: 1.15,
      letterSpacing: 0,
      fontWeight: FontWeight.w600,
    );
    final textDirection = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    var maxWidth = 0.0;
    for (final item in widget.destinations) {
      final painter = TextPainter(
        text: TextSpan(
          text: widget.i18n.tr(item.compactLabelKey),
          style: baseStyle,
        ),
        textDirection: textDirection,
        locale: locale,
        maxLines: 1,
      )..layout();
      if (painter.width > maxWidth) maxWidth = painter.width;
      painter.dispose();
    }
    final scale = maxWidth > slotWidth && maxWidth > 0
        ? (slotWidth / maxWidth).clamp(0.0, 1.0)
        : 1.0;
    final fontSize = (scaledTarget * scale)
        .clamp(minReadableFontSize, scaledTarget)
        .toDouble();
    final iconSize = (baseIconSize - math.max(0.0, fontSize - baseFontSize))
        .clamp(18.0, baseIconSize)
        .toDouble();
    return (fontSize: fontSize, iconSize: iconSize);
  }

  Widget _buildPlaybackRow(BuildContext context, ColorScheme cs, AppDesignTokens tokens) {
    final hasPlayback = widget.overlaySessions.isNotEmpty;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return AnimatedSize(
      duration: disableAnimations ? Duration.zero : kAppMotionFast,
      curve: kAppSpringCurve,
      alignment: Alignment.bottomCenter,
      child: !hasPlayback
          ? const SizedBox.shrink()
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Visibility(
                  visible: !widget.isPlaybackHidden,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: TickerMode(
                    enabled: !widget.isPlaybackHidden,
                    child: SizedBox(
                      key: const ValueKey<String>('mobile_classic_playback_row'),
                      height: kClassicMobilePlaybackBarHeight,
                      child: KeyedSubtree(
                        key: widget.mobilePlaybackGeometryKey,
                        child: RepaintBoundary(
                          child: ActiveSessionCarousel(
                            key: const ValueKey<String>('mobile_dock_carousel'),
                            sessions: widget.overlaySessions,
                            i18n: widget.i18n,
                            viewportFraction: 1,
                            retainDockPages: true,
                            presentation:
                                ActiveSessionCarouselPresentation.classicBar,
                            onOpenSession: (sessionId, coverOrigin) {
                              Navigator.of(context, rootNavigator: true).push(
                                buildSessionDetailRoute(
                                  sessionId: sessionId,
                                  coverOrigin: coverOrigin,
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Divider(
                  height: 0.5,
                  thickness: 0.5,
                  color: cs.outlineVariant.withValues(
                    alpha: tokens.subtleBorderAlpha * 0.7,
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildNavRow(
    BuildContext context,
    ThemeData theme,
    ColorScheme cs,
    AppDesignTokens tokens,
  ) {
    final destinations = widget.destinations;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final inactive = cs.onSurfaceVariant.withValues(
      alpha: tokens.highContrast ? 1.0 : 0.78,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        widget.onReportPlaybackCoverRect();
        final metrics = _resolveNavMetrics(context, constraints.maxWidth);
        return ValueListenableBuilder<int>(
          valueListenable: widget.activePageIndex,
          builder: (context, selectedIndex, _) {
            final activeIndex = selectedIndex.clamp(0, destinations.length - 1);
            final row = Row(
              key: _navRowKey,
              children: [
                for (var i = 0; i < destinations.length; i++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 3,
                        vertical: 4,
                      ),
                      child: _ClassicNavDestinationTile(
                        slotKey: _slotKeys[i],
                        destination: destinations[i],
                        label: widget.i18n.tr(destinations[i].labelKey),
                        compactLabel: widget.i18n.tr(
                          destinations[i].compactLabelKey,
                        ),
                        selected: i == activeIndex,
                        activeColor: cs.primary,
                        inactiveColor: inactive,
                        iconSize: metrics.iconSize,
                        fontSize: metrics.fontSize,
                        disableAnimations: disableAnimations,
                        onTap: () => widget.onSwitchPage(i),
                      ),
                    ),
                  ),
              ],
            );

            return SizedBox(
              key: const ValueKey<String>('mobile_classic_nav_row'),
              height: kClassicMobileNavBarHeight,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: RepaintBoundary(
                  child: SlidingSelectionIndicator(
                    index: activeIndex,
                    layoutKey: Object.hashAll(
                      destinations.map((item) => item.type),
                    ),
                    dragPosition: widget.pageDragPosition,
                    child: RepaintBoundary(child: row),
                    builder: (context, position, child) => CustomPaint(
                      key: const ValueKey<String>('mobile_navigation_indicator'),
                      painter: SlidingSelectionPainter(
                        containerKey: _navRowKey,
                        position: position,
                        accentColor: cs.primary,
                        brightness: theme.brightness,
                        slots: _slotKeys,
                        style: SlidingSelectionStyle.roundedRect,
                        cornerRadius: tokens.classicRadiusSurface,
                      ),
                      child: child,
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final surfaceColor = appClassicBarSurfaceColor(cs, tokens);
    final topBorder = Border(
      top: BorderSide(color: appClassicBarBorderColor(cs, tokens)),
    );

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPlaybackRow(context, cs, tokens),
        _buildNavRow(context, theme, cs, tokens),
        if (bottomPadding > 0) SizedBox(height: bottomPadding),
      ],
    );

    final dockedBar = !tokens.barGlassEnabled
        ? DecoratedBox(
            key: const ValueKey<String>('mobile_classic_bottom_dock'),
            decoration: BoxDecoration(color: surfaceColor, border: topBorder),
            child: content,
          )
        : AppGlassSurface(
            key: const ValueKey<String>('mobile_classic_bottom_dock'),
            backgroundColor: surfaceColor.withValues(alpha: isDark ? 0.82 : 0.86),
            child: DecoratedBox(
              decoration: BoxDecoration(border: topBorder),
              child: content,
            ),
          );

    return Align(
      alignment: Alignment.bottomCenter,
      child: dockedBar,
    );
  }
}

class _ClassicNavDestinationTile extends StatefulWidget {
  const _ClassicNavDestinationTile({
    required this.slotKey,
    required this.destination,
    required this.label,
    required this.compactLabel,
    required this.selected,
    required this.activeColor,
    required this.inactiveColor,
    required this.iconSize,
    required this.fontSize,
    required this.disableAnimations,
    required this.onTap,
  });

  final GlobalKey slotKey;
  final MainDestination destination;
  final String label;
  final String compactLabel;
  final bool selected;
  final Color activeColor;
  final Color inactiveColor;
  final double iconSize;
  final double fontSize;
  final bool disableAnimations;
  final VoidCallback onTap;

  @override
  State<_ClassicNavDestinationTile> createState() =>
      _ClassicNavDestinationTileState();
}

class _ClassicNavDestinationTileState
    extends State<_ClassicNavDestinationTile> {
  final _states = WidgetStatesController();

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = AppDesignTokens.of(context);
    final tileRadius = BorderRadius.circular(tokens.classicRadiusSurface);
    final color = widget.selected ? widget.activeColor : widget.inactiveColor;
    final icon = AnimatedSwitcher(
      duration: widget.disableAnimations ? Duration.zero : kAppMotionFast,
      switchInCurve: kAppSpringCurve,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) => widget.disableAnimations
          ? child
          : FadeTransition(
              opacity: animation,
              child: ScaleTransition(
                scale: animation.drive(Tween<double>(begin: 0.88, end: 1)),
                child: child,
              ),
            ),
      child: widget.destination.buildIcon(
        key: ValueKey<bool>(widget.selected),
        selected: widget.selected,
        size: widget.iconSize,
      ),
    );

    return Semantics(
      key: ValueKey<String>('main_destination_${widget.destination.labelKey}'),
      button: true,
      selected: widget.selected,
      label: widget.label,
      child: Material(
        key: widget.slotKey,
        type: MaterialType.transparency,
        borderRadius: tileRadius,
        clipBehavior: Clip.antiAlias,
        child: IconTheme.merge(
          data: IconThemeData(color: color),
          child: InkWell(
            key: ValueKey<String>(
              'main_destination_ink_${widget.destination.labelKey}',
            ),
            borderRadius: tileRadius,
            onTap: widget.onTap,
            onLongPress: () {},
            enableFeedback: false,
            hoverColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashFactory: NoSplash.splashFactory,
            statesController: _states,
            child: AppTouchFeedback(
              enabled: true,
              child: AppButtonIcon(
                states: _states,
                child: ExcludeSemantics(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox.square(dimension: widget.iconSize, child: icon),
                      const SizedBox(height: 2),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: Text(
                          widget.compactLabel,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          textScaler: TextScaler.noScaling,
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                color: color,
                                fontSize: widget.fontSize,
                                height: 1.15,
                                letterSpacing: 0,
                                fontWeight: widget.selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
