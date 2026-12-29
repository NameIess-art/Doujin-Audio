import 'dart:math' as math;
import 'dart:ui' as dart_ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import 'app_buttons.dart';
import 'app_tap_highlight.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import 'app_edge_fade_mask.dart';
import 'app_glass_surface.dart';
import 'app_transitions.dart';
import 'interaction_effects.dart';
import 'horizontal_edge_fade_scroll.dart';
import 'marquee_text.dart';
import 'scroll_activity_gate.dart';
import 'sliding_selection_indicator.dart';
import 'unified_popup_menu.dart';
import 'windows_horizontal_wheel_scroll.dart';

const _titleInset = 14.0;
const _titleCapsulePadding = EdgeInsets.symmetric(horizontal: _titleInset);

class TopPageHeader extends StatefulWidget {
  static const buttonGap = SizedBox(width: AppPageHeaderMetrics.buttonSpacing);

  const TopPageHeader({
    super.key,
    this.icon,
    this.iconWidget,
    this.iconColor,
    this.title = '',
    this.titleWidget,
    this.leading,
    this.trailing,
    this.titleSuffix,
    this.subtitle,
    this.padding = AppPageHeaderMetrics.padding,
    this.useSafeAreaTop = true,
    this.additionalChild,
    this.marqueeTitle = false,
    this.forceMarqueeTitle = false,
    this.collapseController,
    this.collapseDistance = 56,
    this.collapsedPadding = const EdgeInsets.fromLTRB(
      AppSpacing.md,
      AppSpacing.xxs,
      AppSpacing.sm,
      0,
    ),
    this.showFadeMask = true,
    this.topCapsuleTitle,
    this.topCapsuleData,
    this.topCapsuleDataCount,
    this.topCapsuleLeading,
    this.topCapsuleTrailing,
    this.topCapsuleChild,
    this.topRowTrailing,
  });

  final IconData? icon;
  final Widget? iconWidget;
  final Color? iconColor;
  final String title;
  final Widget? titleWidget;
  final Widget? leading;
  final Widget? trailing;
  final Widget? titleSuffix;
  final String? subtitle;
  final EdgeInsetsGeometry padding;
  final bool useSafeAreaTop;
  final Widget? additionalChild;
  final bool marqueeTitle;
  final bool forceMarqueeTitle;
  final ScrollController? collapseController;
  final double collapseDistance;
  final EdgeInsetsGeometry collapsedPadding;
  final bool showFadeMask;
  final String? topCapsuleTitle;
  final String? topCapsuleData;
  final int? topCapsuleDataCount;
  final Widget? topCapsuleLeading;
  final Widget? topCapsuleTrailing;
  final Widget? topCapsuleChild;
  final Widget? topRowTrailing;

  @override
  State<TopPageHeader> createState() => _TopPageHeaderState();
}

class _TopPageHeaderState extends State<TopPageHeader> {
  final ValueNotifier<double> _collapseProgress = ValueNotifier<double>(0);
  final ValueNotifier<bool> _collapseHidden = ValueNotifier<bool>(false);
  late final Animation<double> _trailingOpacity =
      Animation<double>.fromValueListenable(
        _collapseProgress,
        transformer: (t) =>
            (1 - Curves.easeOutCubic.transform(t)).clamp(0.0, 1.0),
      );
  late final Animation<double> _topCapsuleOpacity =
      Animation<double>.fromValueListenable(
        _collapseProgress,
        transformer: (t) => (1.0 - Curves.easeIn.transform(t)).clamp(0.0, 1.0),
      );
  final BackdropKey _rowBackdropKey = BackdropKey();
  final BackdropKey _topRowBackdropKey = BackdropKey();
  bool _collapseSyncScheduled = false;

  void _setCollapseProgress(double progress) {
    _collapseProgress.value = progress;
    final hidden = progress > 0.8;
    if (_collapseHidden.value != hidden) {
      _collapseHidden.value = hidden;
    }
  }

  @override
  void initState() {
    super.initState();
    _setCollapseProgress(_computeCollapseProgress());
    widget.collapseController?.addListener(_updateCollapseProgress);
    if (widget.collapseController != null &&
        !widget.collapseController!.hasClients) {
      _scheduleCollapseProgressSync();
    }
  }

  @override
  void didUpdateWidget(covariant TopPageHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    final controllerChanged =
        oldWidget.collapseController != widget.collapseController;
    final distanceChanged =
        oldWidget.collapseDistance != widget.collapseDistance;
    if (controllerChanged) {
      oldWidget.collapseController?.removeListener(_updateCollapseProgress);
      widget.collapseController?.addListener(_updateCollapseProgress);
    }
    if (controllerChanged || distanceChanged) {
      _scheduleCollapseProgressSync();
    }
  }

  @override
  void dispose() {
    widget.collapseController?.removeListener(_updateCollapseProgress);
    _collapseProgress.dispose();
    _collapseHidden.dispose();
    super.dispose();
  }

  double _computeCollapseProgress() {
    final controller = widget.collapseController;
    if (controller == null || !controller.hasClients) return 0.0;
    final offset = controller.positions.length == 1
        ? controller.positions.single.pixels
        : 0.0;
    return widget.collapseDistance <= 0
        ? 1.0
        : (offset / widget.collapseDistance).clamp(0.0, 1.0);
  }

  void _updateCollapseProgress() {
    final progress = _computeCollapseProgress();
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_collapseProgress.value != progress) {
        _scheduleCollapseProgressSync();
      }
      return;
    }
    // Fully collapsed/expanded headers need no work for further scroll ticks.
    _setCollapseProgress(progress);
  }

  void _scheduleCollapseProgressSync() {
    if (_collapseSyncScheduled) return;
    _collapseSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _collapseSyncScheduled = false;
      if (!mounted) return;
      _setCollapseProgress(_computeCollapseProgress());
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isWindows = theme.platform == TargetPlatform.windows;
    final isAndroid = theme.platform == TargetPlatform.android;
    final topPadding = widget.useSafeAreaTop
        ? MediaQuery.paddingOf(context).top
        : 0.0;
    final resolvedTitle = widget.title;

    final hasTopCapsule =
        widget.topCapsuleTitle != null || widget.topCapsuleChild != null;
    final hasSecondaryContent =
        widget.title.isNotEmpty ||
        widget.titleWidget != null ||
        widget.leading != null ||
        widget.trailing != null;

    Widget wrapButton(Widget button) {
      if (button is IconButton ||
          button is BackButton ||
          button is AppHeaderBackButton) {
        return HeaderFloatingButton(child: button);
      }
      return button;
    }

    Widget? buildHeaderIcon() {
      final color = widget.iconColor ?? cs.primary;
      if (widget.iconWidget != null) {
        return IconTheme.merge(
          data: IconThemeData(
            size: AppPageHeaderMetrics.titleIconSize,
            color: color,
          ),
          child: widget.iconWidget!,
        );
      }
      if (widget.icon != null) {
        return Icon(
          widget.icon,
          size: AppDesignTokens.opticalIconSize(
            widget.icon,
            AppPageHeaderMetrics.titleIconSize,
          ),
          color: color,
        );
      }
      return null;
    }

    final headerIcon = buildHeaderIcon();

    Widget buildTitleContent() {
      if (widget.titleWidget != null) {
        return Align(
          alignment: Alignment.centerLeft,
          child: widget.titleWidget!,
        );
      }

      final titleStyle = appPageHeaderTitleStyle(context);
      Widget titleRow([Widget? suffix]) => Row(
        children: [
          if (headerIcon != null) _HeaderTitleIcon(child: headerIcon),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  widget.marqueeTitle
                      ? MarqueeText(
                          text: resolvedTitle,
                          style: titleStyle,
                          scrollSpeed: 24,
                          edgePadding: 2,
                          forceMarquee: widget.forceMarqueeTitle,
                        )
                      : Text(
                          resolvedTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: titleStyle,
                        ),
                  if (widget.subtitle != null && widget.subtitle!.isNotEmpty)
                    Text(
                      widget.subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant.withValues(
                          alpha: isWindows || tokens.highContrast ? 1 : 0.85,
                        ),
                        fontSize: 12,
                        height: 1.15,
                        fontWeight: isWindows ? null : FontWeight.w600,
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (suffix != null) ...[
            const SizedBox(width: AppSpacing.tight),
            suffix,
          ],
        ],
      );
      return HeaderFloatingSurface(
        height: null,
        padding: _titleCapsulePadding,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppPageHeaderMetrics.contentHeight,
          ),
          child: widget.titleSuffix == null
              ? titleRow()
              : LayoutBuilder(
                  builder: (context, constraints) => titleRow(
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: constraints.maxWidth / 2,
                      ),
                      child: widget.titleSuffix,
                    ),
                  ),
                ),
        ),
      );
    }

    final titleContent = buildTitleContent();
    final leading = widget.leading == null ? null : wrapButton(widget.leading!);
    final trailing = widget.trailing == null
        ? null
        : wrapButton(widget.trailing!);

    final trailingContent =
        trailing != null && !hasTopCapsule && widget.collapseController != null
        ? _buildCollapsibleLayer(
            hidden: _collapseHidden,
            opacity: _trailingOpacity,
            useGlass: tokens.barGlassEnabled,
            child: trailing,
          )
        : trailing;

    final hasEmptyTitleWidget =
        widget.titleWidget is SizedBox &&
        (widget.titleWidget as SizedBox).width == 0 &&
        (widget.titleWidget as SizedBox).height == 0;

    Widget groupRowBackdrop(Widget row, BackdropKey key) {
      // Only siblings in one row share input. The rows can overlap while
      // collapsing and must keep separate backdrops.
      // Android's grouped backdrop can bypass route opacity for an unmasked
      // header. Independent samples keep its glass and controls fading together.
      if (!widget.showFadeMask && isAndroid) {
        return row;
      }
      return BackdropGroup(backdropKey: key, child: row);
    }

    final secondaryCapsuleRow = groupRowBackdrop(
      Row(
        children: [
          if (widget.leading != null && hasEmptyTitleWidget)
            Expanded(
              child: Align(alignment: Alignment.centerLeft, child: leading!),
            )
          else ...[
            if (widget.leading != null) ...[leading!, TopPageHeader.buttonGap],
            Expanded(child: titleContent),
          ],
          if (trailingContent != null) ...[
            TopPageHeader.buttonGap,
            trailingContent,
          ],
        ],
      ),
      _rowBackdropKey,
    );

    final baseTopCapsuleWidget =
        widget.topCapsuleChild ??
        (widget.topCapsuleTitle != null
            ? HeaderTopCapsule(
                title: widget.topCapsuleTitle!,
                data: widget.topCapsuleData,
                dataCount: widget.topCapsuleDataCount,
                leading: widget.topCapsuleLeading ?? headerIcon,
                trailing: widget.topCapsuleTrailing,
              )
            : null);
    final topCapsuleWidget =
        baseTopCapsuleWidget != null && widget.topRowTrailing != null
        ? groupRowBackdrop(
            Row(
              children: [
                Expanded(child: baseTopCapsuleWidget),
                TopPageHeader.buttonGap,
                wrapButton(widget.topRowTrailing!),
              ],
            ),
            _topRowBackdropKey,
          )
        : baseTopCapsuleWidget;

    final topCapsuleLayer = topCapsuleWidget == null
        ? null
        : RepaintBoundary(child: topCapsuleWidget);
    final secondaryCapsuleLayer = RepaintBoundary(child: secondaryCapsuleRow);

    Widget buildHeaderContent(double collapseT) {
      if (hasTopCapsule &&
          !hasSecondaryContent &&
          widget.collapseController == null) {
        return Padding(
          padding: widget.padding,
          child: topCapsuleLayer ?? const SizedBox.shrink(),
        );
      }

      final dpr = MediaQuery.devicePixelRatioOf(context);
      double snapToPixel(double value) => (value * dpr).roundToDouble() / dpr;

      if (!hasTopCapsule) {
        final titleCollapseT = Curves.easeOutCubic.transform(collapseT);
        final resolvedPadding = EdgeInsetsGeometry.lerp(
          widget.padding,
          widget.collapsedPadding,
          titleCollapseT,
        )!.resolve(Directionality.of(context));
        final snappedPadding = EdgeInsets.fromLTRB(
          snapToPixel(resolvedPadding.left),
          snapToPixel(resolvedPadding.top),
          snapToPixel(resolvedPadding.right),
          snapToPixel(resolvedPadding.bottom),
        );
        return Padding(padding: snappedPadding, child: secondaryCapsuleLayer);
      }

      final useGlassHeader = tokens.barGlassEnabled;

      const topCapsuleHeight = AppPageHeaderMetrics.contentHeight;
      final hasSubtitle =
          widget.subtitle != null && widget.subtitle!.isNotEmpty;
      final textScaler = MediaQuery.textScalerOf(context);
      final secondRowHeight = hasSubtitle
          ? math.max(
              AppPageHeaderMetrics.contentHeight,
              (textScaler.scale(16) * 1.15 +
                      textScaler.scale(12) * 1.15 +
                      AppSpacing.xxs)
                  .ceilToDouble(),
            )
          : AppPageHeaderMetrics.contentHeight;
      final expandedHeight = hasSecondaryContent
          ? AppPageHeaderMetrics.secondRowOffset + secondRowHeight
          : topCapsuleHeight;
      final collapsedHeight = hasSecondaryContent ? secondRowHeight : 0.0;

      final currentHeight = snapToPixel(
        dart_ui.lerpDouble(expandedHeight, collapsedHeight, collapseT)!,
      );
      final secondRowTop = snapToPixel(
        dart_ui.lerpDouble(
          AppPageHeaderMetrics.secondRowOffset,
          0.0,
          collapseT,
        )!,
      );
      final topCapsuleTop = snapToPixel(
        dart_ui.lerpDouble(0.0, -12.0, collapseT)!,
      );

      Widget? topRowChild;
      if (topCapsuleLayer != null) {
        topRowChild = widget.collapseController == null
            ? topCapsuleLayer
            : Transform.translate(
                offset: Offset(0, topCapsuleTop),
                child: _buildCollapsibleLayer(
                  hidden: _collapseHidden,
                  opacity: _topCapsuleOpacity,
                  useGlass: useGlassHeader,
                  child: topCapsuleLayer,
                ),
              );
      }

      return Padding(
        padding: widget.padding,
        child: SizedBox(
          height: currentHeight,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (topRowChild != null)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: topCapsuleHeight,
                  child: topRowChild,
                ),
              if (hasSecondaryContent)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: secondRowHeight,
                  child: Transform.translate(
                    offset: Offset(0, secondRowTop),
                    child: secondaryCapsuleLayer,
                  ),
                ),
            ],
          ),
        ),
      );
    }

    if (_collapseProgress.value != _computeCollapseProgress()) {
      _scheduleCollapseProgressSync();
    }

    final headerContent = Padding(
      padding: EdgeInsets.only(top: topPadding),
      child: widget.collapseController == null
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [buildHeaderContent(0.0), ?widget.additionalChild],
            )
          : AnimatedBuilder(
              animation: _collapseProgress,
              child: widget.additionalChild,
              builder: (context, additionalChild) {
                final collapseT = _computeCollapseProgress();
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [buildHeaderContent(collapseT), ?additionalChild],
                );
              },
            ),
    );
    final surface = _AppHeaderSurface(
      showFadeMask: widget.showFadeMask,
      inHeaderTransition:
          context.findAncestorWidgetOfExactType<AppHeaderTransition>() != null,
      child: headerContent,
    );
    // The switcher resizes the shared backdrop, fades only the controls, and
    // owns their route paint boundaries.
    final result = surface.inHeaderTransition
        ? surface
        : AppPageHeaderTransition(child: surface);
    if (!isAndroid) return result;
    return _ExpandedHeaderHitScope(
      horizontalOverflow: AppPageHeaderMetrics.buttonSpacing / 2,
      verticalOverflow: 5.0,
      child: result,
    );
  }
}

class _AppHeaderSurface extends StatelessWidget {
  const _AppHeaderSurface({
    required this.child,
    this.showFadeMask = true,
    this.inHeaderTransition = false,
  });

  final Widget child;
  final bool showFadeMask;
  final bool inHeaderTransition;

  bool get ownsFadeMask => showFadeMask && !inHeaderTransition;

  @override
  Widget build(BuildContext context) {
    final content = _HeaderGlassContextScope(
      ownsFadeMask: ownsFadeMask,
      child: child,
    );
    if (!ownsFadeMask) return content;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        const Positioned.fill(
          child: RepaintBoundary(
            child: AppEdgeFadeMask(direction: AppEdgeFadeDirection.towardTop),
          ),
        ),
        content,
      ],
    );
  }
}

class _HeaderGlassContextScope extends InheritedWidget {
  const _HeaderGlassContextScope({
    required this.ownsFadeMask,
    required super.child,
  });

  final bool ownsFadeMask;

  static _HeaderGlassContextScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_HeaderGlassContextScope>();

  @override
  bool updateShouldNotify(_HeaderGlassContextScope oldWidget) =>
      ownsFadeMask != oldWidget.ownsFadeMask;
}

TextStyle? appPageHeaderTitleStyle(BuildContext context) {
  final theme = Theme.of(context);
  final isWindows = theme.platform == TargetPlatform.windows;
  return theme.textTheme.titleSmall?.copyWith(
    color: theme.colorScheme.onSurface,
    fontSize: 16,
    height: 1.15,
    fontWeight: isWindows ? null : FontWeight.w800,
    letterSpacing: isWindows ? null : 0.1,
  );
}

class _HeaderTitleIcon extends StatelessWidget {
  const _HeaderTitleIcon({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: AppSpacing.xs),
      child: SizedBox.square(
        dimension: AppPageHeaderMetrics.titleIconSize,
        child: OverflowBox(
          minWidth: 0,
          minHeight: 0,
          maxWidth: AppPageHeaderMetrics.contentHeight,
          maxHeight: AppPageHeaderMetrics.contentHeight,
          child: child,
        ),
      ),
    );
  }
}

class HeaderFloatingSurface extends StatelessWidget {
  const HeaderFloatingSurface({
    super.key,
    required this.child,
    this.radius = AppPageHeaderMetrics.buttonSize / 2,
    this.height = AppPageHeaderMetrics.contentHeight,
    this.width,
    this.padding,
    this.backgroundOpacity = 1,
    this.followBarGlass = false,
    this.clipper,
    this.clipContent = false,
    this.hovered,
    this.pressed,
    this.focused = false,
  });

  final Widget child;
  final double radius;
  final double? height;
  final double? width;
  final EdgeInsetsGeometry? padding;
  final double backgroundOpacity;
  final bool followBarGlass;
  final CustomClipper<RRect>? clipper;
  final bool clipContent;
  final bool? hovered;
  final bool? pressed;
  final bool focused;

  static Color backgroundColorFor(ColorScheme colors) =>
      appFloatingChromeColor(colors);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final reduceMotion =
        MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled;
    final isHovered = hovered ?? false;
    final isPressed = pressed ?? false;
    final background = backgroundColorFor(cs);
    final borderRadius = BorderRadius.circular(radius);
    // Content capsules opt in explicitly; full-width glass bars own their filter.
    final glassEnabled = backgroundOpacity > 0 && tokens.barGlassEnabled;
    final inHeader =
        glassEnabled && AppPageHeaderTransition.isInHeaderOf(context);
    final useGlass = glassEnabled && (inHeader || followBarGlass);
    final headerSurface = useGlass
        ? _HeaderGlassContextScope.maybeOf(context)
        : null;
    final glassProgress = inHeader
        ? AppPageHeaderTransition.glassProgressOf(context)
        : null;
    final restBackground = background.withValues(
      alpha: background.a * backgroundOpacity,
    );
    final backgroundColor = appSurfaceHighlight(
      cs,
      restBackground,
      pressed: isPressed,
      hovered: isHovered,
    );
    final showFocusRing =
        focused && Theme.of(context).platform == TargetPlatform.windows;
    final border = showFocusRing
        ? Border.all(color: cs.primary, width: 2)
        : Border.all(color: appOverlayBorderColor(cs, tokens, elevated: true));
    final innerChild = padding != null
        ? Padding(padding: padding!, child: child)
        : child;
    final decoration = BoxDecoration(
      color: useGlass ? null : backgroundColor,
      borderRadius: borderRadius,
      border: border,
    );
    // AnimatedContainer adds border.dimensions as internal padding, which would
    // shift inner glyphs when toggling the 2px Windows focus ring. Paint its
    // border via foreground DecoratedBox instead; plain DecoratedBox never adds
    // border padding.
    final surface = !useGlass && (hovered != null || pressed != null)
        ? DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: borderRadius,
              border: border,
            ),
            child: AnimatedContainer(
              duration: reduceMotion
                  ? Duration.zero
                  : AppInteractionEffects.of(context).buttonDuration(
                      AppButtonFeedbackKind.surface,
                      pressed: isPressed,
                    ),
              curve: Curves.easeOutQuad,
              decoration: BoxDecoration(
                color: backgroundColor,
                borderRadius: borderRadius,
              ),
              child: innerChild,
            ),
          )
        : DecoratedBox(decoration: decoration, child: innerChild);

    Widget buildGlass(Widget child, {bool fastScrolling = false}) {
      Widget buildSurface(double progress, Widget content) => AppGlassSurface(
        backgroundColor: backgroundColor,
        borderRadius: borderRadius,
        clipper: clipper,
        // Only fade the backdrop sample. The tint and controls already follow
        // the page's opacity and must not fade a second time.
        blurProgress: progress,
        blurSigma: fastScrolling ? 8 : AppGlassSurface.defaultBlurSigma,
        // Only use BlendMode.src when _AppHeaderSurface paints the fade mask in
        // the same transition layer; inside AppHeaderTransition the mask lives
        // outside FadeTransition, so BlendMode.src with pushed fade alpha would
        // overwrite the light canvas with alpha < 1 and darken the capsule.
        blendMode: followBarGlass || headerSurface?.ownsFadeMask != true
            ? BlendMode.srcOver
            : BlendMode.src,
        child: content,
      );
      if (glassProgress == null) return buildSurface(1, child);
      return ValueListenableBuilder<double>(
        valueListenable: glassProgress,
        child: child,
        builder: (_, progress, child) => buildSurface(progress, child!),
      );
    }

    final fastScroll = useGlass && (headerSurface != null || followBarGlass)
        ? ScrollActivityGate.fastScrollingListenableOf(context)
        : null;
    final content = useGlass
        ? (fastScroll == null
              ? buildGlass(surface)
              : ValueListenableBuilder<bool>(
                  valueListenable: fastScroll,
                  child: surface,
                  builder: (context, fast, child) =>
                      buildGlass(child!, fastScrolling: fast),
                ))
        : clipper != null || clipContent
        ? ClipRRect(
            borderRadius: borderRadius,
            clipper: clipper,
            child: surface,
          )
        : surface;

    if (width != null || height != null) {
      return SizedBox(width: width, height: height, child: content);
    }
    return content;
  }
}

// An explicit clipper lets ClipRRect use the same round shape for hit testing.
class _HeaderSurfaceHitClipper extends CustomClipper<RRect> {
  const _HeaderSurfaceHitClipper({this.circle = false});

  final bool circle;

  @override
  RRect getClip(Size size) {
    final radius = size.shortestSide / 2;
    final bounds = circle
        ? Rect.fromCircle(center: size.center(Offset.zero), radius: radius)
        : Offset.zero & size;
    return RRect.fromRectAndRadius(bounds, Radius.circular(radius));
  }

  @override
  bool shouldReclip(_HeaderSurfaceHitClipper oldClipper) =>
      circle != oldClipper.circle;
}

/// Shared floating bottom-right primary capsule button.
class HeaderFloatingActionPill extends StatefulWidget {
  const HeaderFloatingActionPill({
    super.key,
    this.pillKey,
    required this.icon,
    this.iconKey,
    required this.label,
    required this.onTap,
    this.loading = false,
    this.horizontalPadding = 18,
    this.backgroundColor,
    this.foregroundColor,
  });

  final Key? pillKey;
  final IconData icon;
  final Key? iconKey;
  final String label;
  final VoidCallback? onTap;
  final bool loading;
  final double horizontalPadding;
  final Color? backgroundColor;
  final Color? foregroundColor;

  @override
  State<HeaderFloatingActionPill> createState() =>
      _HeaderFloatingActionPillState();
}

class _HeaderFloatingActionPillState extends State<HeaderFloatingActionPill> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final enabled = !widget.loading && widget.onTap != null;
    final interactive = enabled || widget.loading;
    final rawBg =
        widget.backgroundColor ??
        (interactive
            ? cs.primary
            : Color.alphaBlend(
                cs.onSurface.withValues(alpha: 0.12),
                cs.surfaceContainerHigh,
              ));
    final baseBg = rawBg.a < 1.0 ? Color.alphaBlend(rawBg, cs.surface) : rawBg;
    final effectiveFg =
        widget.foregroundColor ??
        (interactive ? cs.onPrimary : cs.onSurface.withValues(alpha: 0.38));
    final tokens = AppDesignTokens.of(context);
    final borderRadius = BorderRadius.circular(tokens.radiusCapsule);

    return AppSurfaceButtonShell(
      enabled: enabled,
      builder: (context, feedback) {
        final surfaceColor = appSurfaceHighlight(
          cs,
          baseBg,
          pressed: feedback.pressed,
          hovered: feedback.hovered,
        );
        final contentColor = feedback.pressed || feedback.hovered
            ? appLabelledButtonHighlight(
                cs,
                foreground: effectiveFg,
                background: surfaceColor,
              )
            : effectiveFg;
        return HeaderFloatingSurface(
          key: widget.pillKey,
          height: null,
          radius: tokens.radiusCapsule,
          padding: EdgeInsets.zero,
          focused: _focused && enabled,
          child: Material(
            color: surfaceColor,
            animationDuration: feedback.duration,
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              mouseCursor: WidgetStateMouseCursor.clickable,
              borderRadius: borderRadius,
              hoverColor: Colors.transparent,
              highlightColor: Colors.transparent,
              focusColor: Colors.transparent,
              splashFactory: NoSplash.splashFactory,
              onFocusChange: (focused) {
                if (_focused == focused) return;
                setState(() => _focused = focused);
              },
              onTap: widget.loading ? null : widget.onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 46),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: widget.horizontalPadding,
                    vertical: AppSpacing.xs,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!widget.loading) ...[
                        Icon(
                          widget.icon,
                          key: widget.iconKey,
                          size: 18,
                          color: contentColor,
                        ),
                        const SizedBox(width: AppSpacing.tight),
                      ],
                      Flexible(
                        child: Text(
                          widget.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: contentColor,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (widget.loading) ...[
                        const SizedBox(width: AppSpacing.tight),
                        SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: effectiveFg,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

Widget _buildCollapsibleLayer({
  required ValueListenable<bool> hidden,
  required Animation<double> opacity,
  required bool useGlass,
  required Widget child,
}) {
  final content = ValueListenableBuilder<bool>(
    valueListenable: hidden,
    child: child,
    builder: (_, isHidden, child) => IgnorePointer(
      ignoring: isHidden,
      child: ExcludeFocus(
        excluding: isHidden,
        child: ExcludeSemantics(excluding: isHidden, child: child!),
      ),
    ),
  );
  return useGlass
      ? _ModulateOpacity(opacity: opacity, child: content)
      : FadeTransition(opacity: opacity, child: content);
}

IconButtonThemeData _headerIconButtonTheme(
  BuildContext context, {
  required Size size,
  bool fixedSize = false,
  Color? foregroundColor,
  OutlinedBorder? shape,
}) {
  final theme = Theme.of(context);
  final animationDuration =
      !TickerMode.valuesOf(context).enabled ||
          MediaQuery.disableAnimationsOf(context) ||
          theme.platform == TargetPlatform.android
      ? Duration.zero
      : AppInteractionEffects.of(
          context,
        ).buttonDuration(AppButtonFeedbackKind.icon, pressed: false);
  return IconButtonThemeData(
    style: appButtonPressInk(
      appCompactIconButtonStyle(
        size: size.height,
        foregroundColor: foregroundColor,
        shape: shape ?? HeaderFloatingButton.highlightShape,
      ).copyWith(
        fixedSize: WidgetStatePropertyAll<Size?>(fixedSize ? size : null),
        minimumSize: WidgetStatePropertyAll(size),
        maximumSize: WidgetStatePropertyAll(size),
        animationDuration: animationDuration,
      ),
      appPressedTint(theme.colorScheme),
    ),
  );
}

class HeaderFloatingButton extends StatelessWidget {
  const HeaderFloatingButton({
    super.key,
    required this.child,
    this.size = AppPageHeaderMetrics.buttonSize,
    this.backgroundOpacity = 1,
    this.followBarGlass = false,
  });

  static const double highlightInset = 3;
  static const OutlinedBorder highlightShape = AppInsetCircleBorder(
    inset: highlightInset,
  );

  final Widget child;
  final double size;
  final double backgroundOpacity;
  final bool followBarGlass;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final surface = HeaderFloatingSurface(
      width: size,
      height: size,
      radius: size / 2,
      backgroundOpacity: backgroundOpacity,
      followBarGlass: followBarGlass,
      clipper: const _HeaderSurfaceHitClipper(circle: true),
      child: IconButtonTheme(
        data: _headerIconButtonTheme(
          context,
          size: Size.square(size),
          foregroundColor: cs.onSurface,
        ),
        child: Center(
          child: IconTheme.merge(
            data: const IconThemeData(size: 20),
            child: child,
          ),
        ),
      ),
    );
    if (theme.platform != TargetPlatform.android) return surface;
    final horizontalOverflow = math.max(
      0.0,
      math.min((44.0 - size) / 2, AppPageHeaderMetrics.buttonSpacing / 2),
    );
    final verticalOverflow = math.max(0.0, (46.0 - size) / 2);
    return _ExpandedHeaderHitBox(
      horizontalOverflow: horizontalOverflow,
      verticalOverflow: verticalOverflow,
      circle: true,
      child: surface,
    );
  }
}

class AppHeaderBackButton extends BackButton {
  const AppHeaderBackButton({
    super.key,
    super.color,
    super.style,
    super.onPressed,
    this.enabled = true,
  });

  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: const Icon(Icons.arrow_back_rounded),
      color: color,
      style: style,
      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
      onPressed: enabled
          ? () {
              if (onPressed != null) {
                onPressed!();
              } else {
                Navigator.maybePop(context);
              }
            }
          : null,
    );
  }
}

class _HeaderActionSlotScope extends InheritedWidget {
  const _HeaderActionSlotScope({
    required this.slotWidth,
    required this.showLabel,
    required this.labelStyle,
    required super.child,
  });

  final double slotWidth;
  final bool showLabel;
  final TextStyle labelStyle;

  static _HeaderActionSlotScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_HeaderActionSlotScope>();

  @override
  bool updateShouldNotify(_HeaderActionSlotScope oldWidget) =>
      slotWidth != oldWidget.slotWidth ||
      showLabel != oldWidget.showLabel ||
      labelStyle != oldWidget.labelStyle;
}

class HeaderActionPill extends StatelessWidget {
  const HeaderActionPill({
    super.key,
    required this.children,
    this.padding = EdgeInsets.zero,
    this.shrinkSpacingToFit = false,
    this.expandToFill = false,
    this.dividerBefore = const {},
    this.forceStandardButtons = false,
  });

  static const double _buttonWidth = AppPageHeaderMetrics.buttonSize;
  static const double minCompactButtonWidth = 34;
  static const double _buttonHeight = AppPageHeaderMetrics.buttonSize;
  static const double highlightInset = HeaderFloatingButton.highlightInset;
  static const double _labeledIconSize = 18;
  static const double _labeledIconGap = AppSpacing.tight;
  static const double _labeledInnerHorizontalPadding = 10;
  static const double _labeledHorizontalChrome =
      highlightInset * 2 +
      _labeledInnerHorizontalPadding * 2 +
      _labeledIconSize +
      _labeledIconGap;
  static const OutlinedBorder capsuleHighlightShape = _InsetStadiumBorder(
    inset: highlightInset,
  );
  static const BoxConstraints buttonConstraints = BoxConstraints.tightFor(
    width: _buttonWidth,
    height: _buttonHeight,
  );

  final List<Widget> children;
  final EdgeInsetsGeometry padding;
  final bool shrinkSpacingToFit;
  final bool expandToFill;
  final Set<int> dividerBefore;
  final bool forceStandardButtons;

  static bool _isStandardButton(Widget child) =>
      child is IconButton ||
      child is UnifiedPopupMenuButton<Object?> ||
      (child is AppPlaybackTooltip &&
          (child.child is IconButton ||
              child.child is UnifiedPopupMenuButton<Object?>));

  static TextStyle _labelStyleFor(BuildContext context) {
    final theme = Theme.of(context);
    final isWindows = theme.platform == TargetPlatform.windows;
    return (theme.textTheme.labelMedium ?? const TextStyle(fontSize: 12))
        .copyWith(
          fontSize: isWindows ? 12.5 : 13,
          fontWeight: isWindows ? FontWeight.w500 : FontWeight.w600,
          height: 1.0,
        );
  }

  static double? _requiredLabelWidth({
    required BuildContext context,
    required String label,
    required TextStyle labelStyle,
  }) {
    if (label.isEmpty) return null;
    final textWidth = TextPainter.computeWidth(
      text: TextSpan(
        text: label,
        style: DefaultTextStyle.of(context).style.merge(labelStyle),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    );
    return math.max(
      _buttonWidth,
      textWidth.ceilToDouble() + _labeledHorizontalChrome,
    );
  }

  /// Allocates adaptive slot widths that prioritize promoting every button
  /// whose label can fit (shortest extra width first to maximize visible
  /// labels), capping each button to its icon-or-label natural width so wide
  /// headers never add excess blank space.
  static ({List<double> widths, List<bool> showLabels}) _layoutAdaptiveSlots({
    required double availableWidth,
    required List<double?> requiredLabelWidths,
  }) {
    final count = requiredLabelWidths.length;
    if (count == 0) {
      return (widths: const <double>[], showLabels: const <bool>[]);
    }
    if (availableWidth < count * _buttonWidth) {
      final compactWidth = (availableWidth / count).clamp(
        minCompactButtonWidth,
        _buttonWidth,
      );
      return (
        widths: List<double>.filled(count, compactWidth),
        showLabels: List<bool>.filled(count, false),
      );
    }

    final widths = List<double>.filled(count, _buttonWidth);
    final showLabels = List<bool>.filled(count, false);
    var remaining = availableWidth - count * _buttonWidth;

    final candidates =
        <int>[
          for (var i = 0; i < count; i++)
            if (requiredLabelWidths[i] != null) i,
        ]..sort((a, b) {
          final cmp = requiredLabelWidths[a]!.compareTo(
            requiredLabelWidths[b]!,
          );
          return cmp != 0 ? cmp : a.compareTo(b);
        });

    for (final index in candidates) {
      final needed = requiredLabelWidths[index]! - _buttonWidth;
      if (needed <= remaining + 0.01) {
        widths[index] = requiredLabelWidths[index]!;
        showLabels[index] = true;
        remaining = math.max(0.0, remaining - needed);
      }
    }

    return (widths: widths, showLabels: showLabels);
  }

  static Widget _buildAdaptiveIconButton({
    Key? key,
    required Widget icon,
    Widget? selectedIcon,
    bool? isSelected,
    required String label,
    required VoidCallback? onPressed,
    required double slotWidth,
    required bool showLabel,
    required TextStyle labelStyle,
    double iconSize = 20,
    Color? color,
    Color? disabledColor,
    FocusNode? focusNode,
    ButtonStyle? style,
  }) {
    final effectiveIcon = isSelected == true && selectedIcon != null
        ? selectedIcon
        : icon;
    final content = showLabel
        ? Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: _labeledInnerHorizontalPadding,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconTheme.merge(
                  data: const IconThemeData(size: _labeledIconSize),
                  child: effectiveIcon,
                ),
                const SizedBox(width: _labeledIconGap),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.fade,
                    style: labelStyle,
                  ),
                ),
              ],
            ),
          )
        : effectiveIcon;
    return IconButton(
      key: key,
      onPressed: onPressed,
      tooltip: label.isEmpty ? null : label,
      isSelected: isSelected,
      selectedIcon: showLabel ? null : selectedIcon,
      iconSize: showLabel ? _labeledIconSize : iconSize,
      color: color,
      disabledColor: disabledColor,
      focusNode: focusNode,
      style: style,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints.tightFor(
        width: slotWidth,
        height: _buttonHeight,
      ),
      icon: content,
    );
  }

  /// Builds an adaptive trigger for a [UnifiedPopupMenuButton] placed inside an
  /// expanding [HeaderActionPill]. Shows icon + label in a capsule when the
  /// slot fits [label], otherwise falls back to an icon-only circular button.
  static Widget buildAdaptiveTrigger(
    BuildContext context, {
    required Widget icon,
    required String label,
    required VoidCallback? onPressed,
    double iconSize = 20,
    Color? color,
  }) {
    final slot = _HeaderActionSlotScope.maybeOf(context);
    final slotWidth = slot?.slotWidth ?? _buttonWidth;
    final showLabel = slot?.showLabel ?? false;
    final labelStyle = slot?.labelStyle ?? _labelStyleFor(context);
    return Semantics(
      button: true,
      label: label,
      child: _buildAdaptiveIconButton(
        icon: icon,
        label: label,
        onPressed: onPressed,
        slotWidth: slotWidth,
        showLabel: showLabel,
        labelStyle: labelStyle,
        iconSize: iconSize,
        color: color,
      ),
    );
  }

  static String _labelOf(Widget child) => switch (child) {
    IconButton(:final tooltip) => tooltip ?? '',
    UnifiedPopupMenuButton<Object?>(:final tooltip) => tooltip,
    AppPlaybackTooltip(:final child) => _labelOf(child),
    _ => '',
  };

  @override
  Widget build(BuildContext context) {
    final allStandardButtons =
        forceStandardButtons || children.every(_isStandardButton);
    final labelStyle = expandToFill ? _labelStyleFor(context) : null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final horizontalPadding = padding
            .resolve(Directionality.of(context))
            .horizontal;
        final canShrinkSpacing =
            shrinkSpacingToFit &&
            allStandardButtons &&
            children.isNotEmpty &&
            constraints.hasBoundedWidth;
        final canExpand =
            expandToFill &&
            allStandardButtons &&
            children.isNotEmpty &&
            constraints.hasBoundedWidth;
        final availableForButtons = constraints.hasBoundedWidth
            ? (constraints.maxWidth - horizontalPadding).clamp(
                0.0,
                double.infinity,
              )
            : double.infinity;
        final naturalButtonsWidth = children.length * _buttonWidth;
        final double uniformButtonWidth;
        if (canExpand) {
          uniformButtonWidth =
              availableForButtons >= children.length * minCompactButtonWidth
              ? availableForButtons / children.length
              : minCompactButtonWidth;
        } else if (canShrinkSpacing &&
            availableForButtons < naturalButtonsWidth) {
          uniformButtonWidth = (availableForButtons / children.length).clamp(
            minCompactButtonWidth,
            _buttonWidth,
          );
        } else {
          uniformButtonWidth = _buttonWidth;
        }
        final scroll =
            constraints.hasBoundedWidth &&
            (availableForButtons <
                    children.length * uniformButtonWidth - 0.01 ||
                !allStandardButtons);
        final fillExpanded = canExpand && !scroll;
        final adaptiveLayout = fillExpanded
            ? _layoutAdaptiveSlots(
                availableWidth: availableForButtons,
                requiredLabelWidths: <double?>[
                  for (final child in children)
                    _requiredLabelWidth(
                      context: context,
                      label: _labelOf(child),
                      labelStyle: labelStyle!,
                    ),
                ],
              )
            : null;
        final slotWidths = adaptiveLayout?.widths;
        final showLabelList = adaptiveLayout?.showLabels;
        final anyLabeled = showLabelList?.any((v) => v) ?? false;
        final effectiveDividers = dividerBefore.isNotEmpty
            ? dividerBefore
            : (fillExpanded && anyLabeled
                  ? <int>{for (var i = 1; i < children.length; i++) i}
                  : const <int>{});

        final slotOffsets = <double>[0];
        if (slotWidths != null) {
          for (final width in slotWidths) {
            slotOffsets.add(slotOffsets.last + width);
          }
        }

        Widget adaptSlotButton(
          Widget target, {
          required double slotWidth,
          required bool showLabel,
        }) {
          if (target is IconButton) {
            return _buildAdaptiveIconButton(
              key: target.key,
              icon: target.icon,
              selectedIcon: target.selectedIcon,
              isSelected: target.isSelected,
              label: target.tooltip ?? '',
              onPressed: target.onPressed,
              slotWidth: slotWidth,
              showLabel: showLabel,
              labelStyle: labelStyle!,
              iconSize: target.iconSize ?? 20,
              color: target.color,
              disabledColor: target.disabledColor,
              focusNode: target.focusNode,
              style: target.style,
            );
          }
          if (target is AppPlaybackTooltip && target.child is IconButton) {
            final button = target.child as IconButton;
            return AppPlaybackTooltip(
              key: target.key,
              message: target.message,
              shortcut: target.shortcut,
              child: _buildAdaptiveIconButton(
                key: button.key,
                icon: button.icon,
                selectedIcon: button.selectedIcon,
                isSelected: button.isSelected,
                label: button.tooltip ?? target.message ?? '',
                onPressed: button.onPressed,
                slotWidth: slotWidth,
                showLabel: showLabel,
                labelStyle: labelStyle!,
                iconSize: button.iconSize ?? 20,
                color: button.color,
                disabledColor: button.disabledColor,
                focusNode: button.focusNode,
                style: button.style,
              ),
            );
          }
          return target;
        }

        Widget buildSlot(int index, Widget child) {
          if (!(forceStandardButtons || _isStandardButton(child))) {
            return child;
          }
          final slotWidth = slotWidths?[index] ?? uniformButtonWidth;
          final showLabel = showLabelList?[index] ?? false;
          final slotChild = fillExpanded
              ? adaptSlotButton(
                  child,
                  slotWidth: slotWidth,
                  showLabel: showLabel,
                )
              : child;
          final themedChild = fillExpanded
              ? IconButtonTheme(
                  data: _headerIconButtonTheme(
                    context,
                    size: Size(slotWidth, _buttonHeight),
                    fixedSize: true,
                    shape: capsuleHighlightShape,
                  ),
                  child: _HeaderActionSlotScope(
                    slotWidth: slotWidth,
                    showLabel: showLabel,
                    labelStyle: labelStyle!,
                    child: slotChild,
                  ),
                )
              : slotChild;
          return SizedBox(
            width: slotWidth,
            height: _buttonHeight,
            child: ClipPath(
              clipper: const ShapeBorderClipper(shape: StadiumBorder()),
              child: themedChild,
            ),
          );
        }

        final row = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < children.length; i++) buildSlot(i, children[i]),
          ],
        );
        final buttons = fillExpanded
            ? IconTheme.merge(data: const IconThemeData(size: 20), child: row)
            : IconButtonTheme(
                data: _headerIconButtonTheme(
                  context,
                  size: Size(uniformButtonWidth, _buttonHeight),
                  fixedSize: true,
                ),
                child: IconTheme.merge(
                  data: const IconThemeData(size: 20),
                  child: row,
                ),
              );
        final actions = effectiveDividers.isEmpty
            ? buttons
            : Stack(
                children: [
                  buttons,
                  for (final index in effectiveDividers)
                    PositionedDirectional(
                      start:
                          (slotWidths != null && index < slotOffsets.length
                              ? slotOffsets[index]
                              : index * uniformButtonWidth) -
                          0.5,
                      top: 0,
                      bottom: 0,
                      child: const IgnorePointer(
                        child: Center(
                          child: SizedBox(
                            height: 16,
                            child: VerticalDivider(width: 1, thickness: 1),
                          ),
                        ),
                      ),
                    ),
                ],
              );
        final surface = HeaderFloatingSurface(
          padding: padding,
          clipper: const _HeaderSurfaceHitClipper(),
          child: scroll
              ? WindowsHorizontalWheelScroll(
                  builder: (controller) => ScrollConfiguration(
                    behavior: ScrollConfiguration.of(
                      context,
                    ).copyWith(scrollbars: false),
                    child: SingleChildScrollView(
                      controller: controller,
                      primary: false,
                      scrollDirection: Axis.horizontal,
                      child: actions,
                    ),
                  ),
                )
              : actions,
        );
        final isAndroid = Theme.of(context).platform == TargetPlatform.android;
        return Align(
          alignment: Alignment.centerLeft,
          child: isAndroid
              ? _ExpandedHeaderHitBox(
                  horizontalOverflow: AppPageHeaderMetrics.buttonSpacing / 2,
                  verticalOverflow: 5.0,
                  circle: false,
                  child: surface,
                )
              : surface,
        );
      },
    );
  }
}

class _InsetStadiumBorder extends OutlinedBorder {
  const _InsetStadiumBorder({required this.inset, super.side});

  final double inset;

  RRect _stadiumRRect(Rect rect) {
    final deflated = rect.deflate(inset);
    if (deflated.isEmpty) {
      return RRect.fromRectAndRadius(Rect.zero, Radius.zero);
    }
    return RRect.fromRectAndRadius(
      deflated,
      Radius.circular(deflated.shortestSide / 2),
    );
  }

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(side.strokeInset);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(_stadiumRRect(rect).deflate(side.strokeInset));

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(_stadiumRRect(rect));

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none) return;
    final rrect = _stadiumRRect(rect);
    if (rrect.isEmpty) return;
    canvas.drawRRect(rrect.inflate(side.strokeOffset / 2), side.toPaint());
  }

  @override
  _InsetStadiumBorder copyWith({BorderSide? side}) =>
      _InsetStadiumBorder(inset: inset, side: side ?? this.side);

  @override
  ShapeBorder scale(double t) =>
      _InsetStadiumBorder(inset: inset * t, side: side.scale(t));

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    if (a is _InsetStadiumBorder) {
      return _InsetStadiumBorder(
        inset: dart_ui.lerpDouble(a.inset, inset, t)!,
        side: BorderSide.lerp(a.side, side, t),
      );
    }
    return super.lerpFrom(a, t);
  }

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) {
    if (b is _InsetStadiumBorder) {
      return _InsetStadiumBorder(
        inset: dart_ui.lerpDouble(inset, b.inset, t)!,
        side: BorderSide.lerp(side, b.side, t),
      );
    }
    return super.lerpTo(b, t);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _InsetStadiumBorder &&
          inset == other.inset &&
          side == other.side;

  @override
  int get hashCode => Object.hash(inset, side);
}

/// A circular border sized to fit within the vertical [inset].
class AppInsetCircleBorder extends CircleBorder {
  const AppInsetCircleBorder({required this.inset, super.side});

  final double inset;

  Rect _circleRect(Rect rect) {
    final maxHeight = math.max(0.0, rect.height - inset * 2);
    final diameter = math.min(rect.width, maxHeight);
    return Rect.fromCircle(center: rect.center, radius: diameter / 2);
  }

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(side.strokeInset);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addOval(_circleRect(rect).deflate(side.strokeInset));

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addOval(_circleRect(rect));

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none) return;
    final circleRect = _circleRect(rect);
    final radius = (circleRect.width / 2) + side.strokeOffset / 2;
    if (radius <= 0) return;
    canvas.drawCircle(circleRect.center, radius, side.toPaint());
  }

  @override
  AppInsetCircleBorder copyWith({BorderSide? side, double? eccentricity}) =>
      AppInsetCircleBorder(inset: inset, side: side ?? this.side);

  @override
  ShapeBorder scale(double t) =>
      AppInsetCircleBorder(inset: inset * t, side: side.scale(t));

  static AppInsetCircleBorder? _lerpWithCircle(
    ShapeBorder? other,
    double fromInset,
    double toInset,
    BorderSide fromSide,
    BorderSide toSide,
    double t,
  ) => other is CircleBorder
      ? AppInsetCircleBorder(
          inset: dart_ui.lerpDouble(fromInset, toInset, t)!,
          side: BorderSide.lerp(fromSide, toSide, t),
        )
      : null;

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) =>
      _lerpWithCircle(
        a,
        a is AppInsetCircleBorder ? a.inset : 0,
        inset,
        a is CircleBorder ? a.side : side,
        side,
        t,
      ) ??
      super.lerpFrom(a, t);

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) =>
      _lerpWithCircle(
        b,
        inset,
        b is AppInsetCircleBorder ? b.inset : 0,
        side,
        b is CircleBorder ? b.side : side,
        t,
      ) ??
      super.lerpTo(b, t);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppInsetCircleBorder &&
          other.inset == inset &&
          other.side == side;

  @override
  int get hashCode => Object.hash(inset, side);
}

class HeaderSegmentedCategoryBar<T> extends StatelessWidget {
  const HeaderSegmentedCategoryBar({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    required this.labelBuilder,
    this.accentColor,
    this.itemKeyBuilder,
    this.alignment = Alignment.centerLeft,
  });

  final List<T> items;
  final T selected;
  final ValueChanged<T> onSelected;
  final String Function(T item) labelBuilder;
  final Color? accentColor;
  final Key Function(T item)? itemKeyBuilder;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: alignment,
      child: HeaderFloatingSurface(
        height: null,
        radius: AppDesignTokens.of(context).radiusCapsule,
        clipContent: true,
        child: SegmentedCategoryPillStrip<T>(
          items: items,
          selected: selected,
          onSelected: onSelected,
          labelBuilder: labelBuilder,
          accentColor: accentColor,
          itemKeyBuilder: itemKeyBuilder,
          indicatorKey: const ValueKey<String>('header_category_indicator'),
        ),
      ),
    );
  }
}

class SegmentedCategoryPillStrip<T> extends StatefulWidget {
  const SegmentedCategoryPillStrip({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    required this.labelBuilder,
    this.accentColor,
    this.scrollViewKey,
    this.indicatorKey,
    this.itemKeyBuilder,
  });

  final List<T> items;
  final T? selected;
  final ValueChanged<T>? onSelected;
  final String Function(T item) labelBuilder;
  final Color? accentColor;
  final Key? scrollViewKey;
  final Key? indicatorKey;
  final Key Function(T item)? itemKeyBuilder;

  @override
  State<SegmentedCategoryPillStrip<T>> createState() =>
      _SegmentedCategoryPillStripState<T>();
}

class _SegmentedCategoryPillStripState<T>
    extends State<SegmentedCategoryPillStrip<T>> {
  final GlobalKey _rowKey = GlobalKey();
  List<GlobalKey> _slotKeys = const <GlobalKey>[];

  @override
  void initState() {
    super.initState();
    _syncSlotKeys();
  }

  @override
  void didUpdateWidget(covariant SegmentedCategoryPillStrip<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncSlotKeys();
  }

  void _syncSlotKeys() {
    final targetCount = widget.items.length;
    if (_slotKeys.length == targetCount) return;
    _slotKeys = List<GlobalKey>.generate(
      targetCount,
      (index) => index < _slotKeys.length ? _slotKeys[index] : GlobalKey(),
      growable: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final textTheme = theme.textTheme;
    final isWindows = theme.platform == TargetPlatform.windows;
    final activeColor = widget.accentColor ?? cs.primary;
    final reduceMotion =
        MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled;
    final motionDuration = reduceMotion
        ? Duration.zero
        : (isWindows
              ? AppInteractionEffects.of(context).tabSwitchDuration
              : kAppMotionFast);
    final selectedItem = widget.selected;
    final activeIndex = selectedItem == null
        ? -1
        : widget.items.indexOf(selectedItem);
    final labelSignature = Object.hashAll(
      widget.items.map(widget.labelBuilder),
    );
    final onSelected = widget.onSelected;

    final row = Row(
      key: _rowKey,
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.micro,
      children: [
        for (var i = 0; i < widget.items.length; i++)
          _HeaderCategorySegmentItem(
            slotKey: _slotKeys[i],
            itemKey: widget.itemKeyBuilder?.call(widget.items[i]),
            label: widget.labelBuilder(widget.items[i]),
            selected: i == activeIndex,
            activeColor: activeColor,
            inactiveColor: cs.onSurfaceVariant,
            isWindows: isWindows,
            motionDuration: motionDuration,
            baseStyle: textTheme.labelMedium,
            onTap: onSelected == null
                ? null
                : () => onSelected(widget.items[i]),
          ),
      ],
    );

    return HorizontalEdgeFadeScroll(
      builder: (scrollController) => SingleChildScrollView(
        key: widget.scrollViewKey,
        controller: scrollController,
        scrollDirection: Axis.horizontal,
        physics: const ClampingScrollPhysics(),
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: RepaintBoundary(
            child: SlidingSelectionIndicator(
              index: activeIndex,
              layoutKey: Object.hashAll(widget.items),
              child: RepaintBoundary(child: row),
              builder: (context, position, child) => CustomPaint(
                key: widget.indicatorKey,
                painter: SlidingSelectionPainter(
                  containerKey: _rowKey,
                  position: position,
                  visible: activeIndex >= 0 && widget.items.isNotEmpty,
                  accentColor: activeColor,
                  brightness: theme.brightness,
                  slots: _slotKeys,
                  layoutSignature: labelSignature,
                ),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HeaderCategorySegmentItem extends StatefulWidget {
  const _HeaderCategorySegmentItem({
    required this.slotKey,
    this.itemKey,
    required this.label,
    required this.selected,
    required this.activeColor,
    required this.inactiveColor,
    required this.isWindows,
    required this.motionDuration,
    required this.baseStyle,
    required this.onTap,
  });

  final GlobalKey slotKey;
  final Key? itemKey;
  final String label;
  final bool selected;
  final Color activeColor;
  final Color inactiveColor;
  final bool isWindows;
  final Duration motionDuration;
  final TextStyle? baseStyle;
  final VoidCallback? onTap;

  @override
  State<_HeaderCategorySegmentItem> createState() =>
      _HeaderCategorySegmentItemState();
}

class _HeaderCategorySegmentItemState
    extends State<_HeaderCategorySegmentItem> {
  final WidgetStatesController _states = WidgetStatesController();
  bool _focused = false;

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fontWeight = widget.selected
        ? (widget.isWindows ? FontWeight.w600 : FontWeight.w700)
        : (widget.isWindows ? null : FontWeight.w600);
    final labelStyle = widget.baseStyle?.copyWith(
      fontWeight: fontWeight,
      fontSize: widget.isWindows ? null : 13,
    );
    final showFocusRing = widget.isWindows && widget.onTap != null && _focused;
    final radius = BorderRadius.circular(
      AppDesignTokens.of(context).radiusCapsule,
    );

    return Semantics(
      button: true,
      selected: widget.selected,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: showFocusRing
            ? BoxDecoration(
                borderRadius: radius,
                border: Border.all(color: widget.activeColor, width: 2),
              )
            : const BoxDecoration(),
        child: Material(
          key: widget.slotKey,
          type: MaterialType.transparency,
          borderRadius: radius,
          child: InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: widget.itemKey,
            borderRadius: radius,
            hoverColor: widget.selected || widget.isWindows
                ? appHoverTint(Theme.of(context).colorScheme)
                : Colors.transparent,
            focusColor: widget.isWindows ? Colors.transparent : null,
            highlightColor: Colors.transparent,
            splashColor: appPressedTint(Theme.of(context).colorScheme),
            splashFactory: widget.selected
                ? AppTapHighlightFactory.button
                : NoSplash.splashFactory,
            statesController: _states,
            onFocusChange: (focused) {
              if (_focused == focused) return;
              setState(() => _focused = focused);
            },
            onTap: widget.onTap,
            child: AppTouchFeedback(
              enabled: widget.onTap != null,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 32),
                child: Center(
                  heightFactor: 1,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                    ),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween<double>(end: widget.selected ? 1.0 : 0.0),
                      duration: widget.motionDuration,
                      curve: Curves.easeOutCubic,
                      builder: (context, selection, _) => AppButtonText(
                        hoverOnAndroid: true,
                        states: _states,
                        label: widget.label,
                        accentColor: widget.activeColor,
                        // Animate color only; interpolating fontWeight steps
                        // glyph widths mid-transition and shifts sibling tabs.
                        style: labelStyle?.copyWith(
                          color: Color.lerp(
                            widget.inactiveColor,
                            widget.activeColor,
                            selection,
                          ),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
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
}

class AppLoadingTitle extends StatelessWidget {
  const AppLoadingTitle({
    super.key,
    required this.loading,
    required this.child,
  });

  final bool loading;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!loading) return child;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: child),
        const SizedBox(width: AppSpacing.tight),
        const SizedBox.square(
          dimension: 18,
          child: CircularProgressIndicator(strokeWidth: 2.2),
        ),
      ],
    );
  }
}

class HeaderTopCapsule extends StatelessWidget {
  const HeaderTopCapsule({
    super.key,
    required this.title,
    this.data,
    this.loading = false,
    this.compactData,
    this.dataCount,
    this.leading,
    this.trailing,
    this.height = AppPageHeaderMetrics.contentHeight,
  });

  final String title;
  final bool loading;
  final String? data;

  /// Shown when the title and full [data] exceed the available width.
  final String? compactData;

  /// Animates the number at the `{count}` placeholder in [data].
  final int? dataCount;
  final Widget? leading;
  final Widget? trailing;
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final textTheme = theme.textTheme;
    final isWindows = theme.platform == TargetPlatform.windows;
    final titleStyle = appPageHeaderTitleStyle(context);
    final dataStyle = textTheme.bodySmall?.copyWith(
      fontWeight: isWindows ? null : FontWeight.w600,
      color: cs.onSurfaceVariant.withValues(
        alpha: isWindows || tokens.highContrast ? 1 : 0.85,
      ),
      fontSize: 13,
      letterSpacing: 0,
    );
    final titleText = Text(
      title,
      maxLines: 1,
      softWrap: false,
      style: titleStyle,
    );
    final dataText = data != null && data!.isNotEmpty
        ? _buildDataText(data!, dataStyle)
        : null;

    return HeaderFloatingSurface(
      height: height,
      radius: height / 2,
      padding: trailing == null
          ? _titleCapsulePadding
          : const EdgeInsetsDirectional.only(start: _titleInset),
      child: Row(
        children: [
          if (leading != null) _HeaderTitleIcon(child: leading!),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                Widget? visibleData = dataText;
                if (dataText != null && compactData != null) {
                  final defaultStyle = DefaultTextStyle.of(context).style;
                  final textDirection = Directionality.of(context);
                  final textScaler = MediaQuery.textScalerOf(context);
                  final locale = Localizations.maybeLocaleOf(context);
                  double measure(String text, TextStyle? style) =>
                      TextPainter.computeWidth(
                        text: TextSpan(
                          text: text,
                          style: defaultStyle.merge(style),
                        ),
                        textDirection: textDirection,
                        textScaler: textScaler,
                        locale: locale,
                        maxLines: 1,
                      );

                  final fullData = dataCount == null
                      ? data!
                      : data!.replaceFirst('{count}', '$dataCount');
                  if (measure(title, titleStyle) +
                          AppSpacing.xs +
                          measure(fullData, dataStyle) >
                      constraints.maxWidth) {
                    visibleData = Text(
                      compactData!,
                      maxLines: 1,
                      softWrap: false,
                      style: dataStyle,
                      semanticsLabel: fullData,
                    );
                  }
                }
                return FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: ConstrainedBox(
                    // Keep the count at the far edge when both strings fit.
                    constraints: BoxConstraints(minWidth: constraints.maxWidth),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        AppLoadingTitle(loading: loading, child: titleText),
                        if (visibleData != null) ...[
                          const SizedBox(width: AppSpacing.xs),
                          visibleData,
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: AppSpacing.xxs),
            trailing!,
          ],
        ],
      ),
    );
  }

  Widget _buildDataText(String value, TextStyle? style) {
    const placeholder = '{count}';
    final count = dataCount;
    final index = count == null ? -1 : value.indexOf(placeholder);
    if (count == null || index < 0) {
      return Text(value, maxLines: 1, softWrap: false, style: style);
    }

    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: value.substring(0, index)),
          WidgetSpan(
            alignment: dart_ui.PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            // WidgetSpan already scales the inline box with the surrounding text.
            child: MediaQuery.withNoTextScaling(
              child: AppRollingNumber(number: count, style: style),
            ),
          ),
          TextSpan(text: value.substring(index + placeholder.length)),
        ],
      ),
      style: style,
      maxLines: 1,
      softWrap: false,
      semanticsLabel: value.replaceFirst(placeholder, '$count'),
    );
  }
}

class _ModulateOpacity extends SingleChildRenderObjectWidget {
  const _ModulateOpacity({required this.opacity, super.child});

  final Animation<double> opacity;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderModulateOpacity(opacity: opacity);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderModulateOpacity renderObject,
  ) {
    renderObject.opacity = opacity;
  }
}

class _RenderModulateOpacity extends RenderProxyBox {
  _RenderModulateOpacity({required Animation<double> opacity})
    : _opacity = opacity,
      _alpha = (opacity.value.clamp(0.0, 1.0) * 255).round();

  Animation<double> _opacity;
  int _alpha;

  Animation<double> get opacity => _opacity;
  set opacity(Animation<double> value) {
    if (_opacity == value) return;
    if (attached) {
      _opacity.removeListener(_handleOpacityChanged);
      value.addListener(_handleOpacityChanged);
    }
    _opacity = value;
    _handleOpacityChanged();
  }

  void _handleOpacityChanged() {
    final nextAlpha = (_opacity.value.clamp(0.0, 1.0) * 255).round();
    if (_alpha == nextAlpha) return;
    final wasOpaqueOrHidden = _alpha == 0 || _alpha == 255;
    final isOpaqueOrHidden = nextAlpha == 0 || nextAlpha == 255;
    _alpha = nextAlpha;
    if (wasOpaqueOrHidden != isOpaqueOrHidden) {
      markNeedsCompositingBitsUpdate();
    }
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _opacity.addListener(_handleOpacityChanged);
    _handleOpacityChanged();
  }

  @override
  void detach() {
    _opacity.removeListener(_handleOpacityChanged);
    super.detach();
  }

  @override
  bool get alwaysNeedsCompositing =>
      child != null && _alpha > 0 && _alpha < 255;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || _alpha == 0) {
      layer = null;
      return;
    }
    if (_alpha == 255) {
      layer = null;
      context.paintChild(child!, offset);
      return;
    }
    layer = context.pushColorFilter(
      offset,
      ColorFilter.mode(
        Colors.white.withValues(alpha: _alpha / 255),
        BlendMode.modulate,
      ),
      super.paint,
      oldLayer: layer as ColorFilterLayer?,
    );
  }
}

/// Coordinates Android outer hit-testing for header buttons without changing
/// the header's visual or layout geometry.
class _ExpandedHeaderHitScope extends SingleChildRenderObjectWidget {
  const _ExpandedHeaderHitScope({
    required this.horizontalOverflow,
    required this.verticalOverflow,
    required super.child,
  });

  final double horizontalOverflow;
  final double verticalOverflow;

  @override
  _RenderExpandedHeaderHitScope createRenderObject(BuildContext context) =>
      _RenderExpandedHeaderHitScope(
        horizontalOverflow: horizontalOverflow,
        verticalOverflow: verticalOverflow,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderExpandedHeaderHitScope renderObject,
  ) {
    renderObject
      ..horizontalOverflow = horizontalOverflow
      ..verticalOverflow = verticalOverflow;
  }
}

class _RenderExpandedHeaderHitScope extends RenderProxyBox {
  _RenderExpandedHeaderHitScope({
    required this.horizontalOverflow,
    required this.verticalOverflow,
  });

  double horizontalOverflow;
  double verticalOverflow;
  final Set<_RenderExpandedHeaderHitBox> targets =
      <_RenderExpandedHeaderHitBox>{};

  bool _isTargetInteractive(_RenderExpandedHeaderHitBox target) {
    if (!target.attached || !target.hasSize || target.size.isEmpty) {
      return false;
    }
    for (
      RenderObject? ancestor = target.parent;
      ancestor != null && ancestor != this;
      ancestor = ancestor.parent
    ) {
      if (ancestor is RenderOffstage && ancestor.offstage) return false;
      if (ancestor is RenderIgnorePointer && ancestor.ignoring) return false;
    }
    return true;
  }

  bool _isBareOpaqueBackdrop(Object target) {
    return target is RenderPointerListener &&
        target.onPointerDown == null &&
        target.onPointerMove == null &&
        target.onPointerUp == null &&
        target.onPointerCancel == null &&
        target.onPointerSignal == null &&
        target.onPointerPanZoomStart == null &&
        target.onPointerPanZoomUpdate == null &&
        target.onPointerPanZoomEnd == null;
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (size.contains(position)) {
      final probe = BoxHitTestResult();
      if (super.hitTest(probe, position: position) &&
          probe.path.isNotEmpty &&
          !_isBareOpaqueBackdrop(probe.path.first.target)) {
        return super.hitTest(result, position: position);
      }
    }
    if (position.dx >= -horizontalOverflow &&
        position.dx <= size.width + horizontalOverflow &&
        position.dy >= -verticalOverflow &&
        position.dy <= size.height + verticalOverflow) {
      for (final target in targets) {
        if (!_isTargetInteractive(target)) continue;
        final hit = result.addWithPaintTransform(
          transform: target.getTransformTo(this),
          position: position,
          hitTest: (result, transformed) =>
              !target.size.contains(transformed) &&
              target.hitTestExpanded(result, position: transformed),
        );
        if (hit) return true;
      }
    }
    return size.contains(position) && super.hitTest(result, position: position);
  }
}

class _ExpandedHeaderHitBox extends SingleChildRenderObjectWidget {
  const _ExpandedHeaderHitBox({
    required this.horizontalOverflow,
    required this.verticalOverflow,
    required this.circle,
    required super.child,
  });

  final double horizontalOverflow;
  final double verticalOverflow;
  final bool circle;

  @override
  _RenderExpandedHeaderHitBox createRenderObject(BuildContext context) =>
      _RenderExpandedHeaderHitBox(
        horizontalOverflow: horizontalOverflow,
        verticalOverflow: verticalOverflow,
        circle: circle,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderExpandedHeaderHitBox renderObject,
  ) {
    renderObject
      ..horizontalOverflow = horizontalOverflow
      ..verticalOverflow = verticalOverflow
      ..circle = circle;
  }
}

class _RenderExpandedHeaderHitBox extends RenderProxyBox {
  _RenderExpandedHeaderHitBox({
    required this.horizontalOverflow,
    required this.verticalOverflow,
    required this.circle,
  });

  double horizontalOverflow;
  double verticalOverflow;
  bool circle;
  _RenderExpandedHeaderHitScope? _scope;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _scope = _findScope();
    _scope?.targets.add(this);
  }

  @override
  void detach() {
    _scope?.targets.remove(this);
    _scope = null;
    super.detach();
  }

  _RenderExpandedHeaderHitScope? _findScope() {
    for (
      RenderObject? ancestor = parent;
      ancestor != null;
      ancestor = ancestor.parent
    ) {
      if (ancestor is _RenderExpandedHeaderHitScope) return ancestor;
    }
    return null;
  }

  bool hitTestExpanded(BoxHitTestResult result, {required Offset position}) {
    final target = child;
    if (target == null || size.isEmpty) return false;
    if (size.contains(position)) {
      return target.hitTest(result, position: position);
    }
    if (position.dx < -horizontalOverflow ||
        position.dx > size.width + horizontalOverflow ||
        position.dy < -verticalOverflow ||
        position.dy > size.height + verticalOverflow) {
      return false;
    }
    final Offset clamped;
    if (circle) {
      final center = size.center(Offset.zero);
      final delta = position - center;
      final maxRadius = size.shortestSide / 2 + verticalOverflow;
      if (delta.distanceSquared > maxRadius * maxRadius) {
        return false;
      }
      final innerRadius = math.max(0.0, size.shortestSide / 2 - 2.0);
      final distance = delta.distance;
      clamped = distance <= innerRadius || distance == 0
          ? position
          : center + delta * (innerRadius / distance);
    } else {
      final inset = math.min(2.0, size.shortestSide / 2);
      clamped = Offset(
        position.dx.clamp(inset, math.max(inset, size.width - inset)),
        size.height / 2,
      );
    }
    return result.addWithRawTransform(
      transform: Matrix4.translationValues(
        clamped.dx - position.dx,
        clamped.dy - position.dy,
        0,
      ),
      position: position,
      hitTest: (result, transformed) =>
          target.hitTest(result, position: transformed),
    );
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      hitTestExpanded(result, position: position);
}
