import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../app/theme/app_design_tokens.dart';
import '../../app/theme/app_styles.dart';
import 'app_buttons.dart';
import 'app_glass_surface.dart';
import 'app_transitions.dart';
import 'interaction_effects.dart';
import 'windows_smooth_scroll_controller.dart';

class AppModalBackground extends StatefulWidget {
  const AppModalBackground({
    super.key,
    required this.animation,
    this.scrimKey,
    this.showScrim = true,
    this.curve = kAppSpringCurve,
    this.reverseCurve = Curves.easeInCubic,
    this.blurReverseCurve = Curves.easeInQuad,
  });

  final Animation<double> animation;
  final Key? scrimKey;
  final bool showScrim;
  final Curve curve;
  final Curve reverseCurve;
  final Curve blurReverseCurve;

  @override
  State<AppModalBackground> createState() => _AppModalBackgroundState();
}

class _AppModalBackgroundState extends State<AppModalBackground> {
  static const double _blurSigma = 8.0;
  static const int _blurSteps = 8;
  static final ui.ImageFilter _staticBlurFilter = ui.ImageFilter.blur(
    sigmaX: _blurSigma,
    sigmaY: _blurSigma,
    tileMode: ui.TileMode.clamp,
  );
  // Reuse a single static Gaussian kernel and fade its alpha via composed
  // ColorFilter steps so BackdropFilter stays un-isolated from the page behind
  // it while never recalculating varying blur radii.
  static final _blurFilters = List<ui.ImageFilter>.generate(_blurSteps, (
    index,
  ) {
    if (index == _blurSteps - 1) return _staticBlurFilter;
    final alpha = (index + 1) / _blurSteps;
    return ui.ImageFilter.compose(
      outer: ui.ColorFilter.matrix(<double>[
        1, 0, 0, 0, 0,
        0, 1, 0, 0, 0,
        0, 0, 1, 0, 0,
        0, 0, 0, alpha, 0,
      ]),
      inner: _staticBlurFilter,
    );
  }, growable: false);

  CurvedAnimation? _scrimCurved;
  CurvedAnimation? _blurCurved;
  late Animation<double> _scrimAnimation;
  late Animation<double> _blurAnimation;
  bool _blurListenerAttached = false;
  final ValueNotifier<int> _blurStep = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    _initAnimations();
  }

  int _computeBlurStep() =>
      (_blurSteps * _blurAnimation.value.clamp(0.0, 1.0)).round();

  void _syncBlurStep() {
    final next = _computeBlurStep();
    if (_blurStep.value != next) {
      _blurStep.value = next;
    }
  }

  void _detachBlurListener() {
    if (!_blurListenerAttached) return;
    _blurAnimation.removeListener(_syncBlurStep);
    _blurListenerAttached = false;
  }

  void _initAnimations() {
    _detachBlurListener();
    _disposeCurvedAnimations();
    _scrimCurved = widget.curve == widget.reverseCurve
        ? null
        : CurvedAnimation(
            parent: widget.animation,
            curve: widget.curve,
            reverseCurve: widget.reverseCurve,
          );
    _scrimAnimation =
        _scrimCurved ??
        widget.animation.drive(CurveTween(curve: widget.curve));

    if (widget.blurReverseCurve == widget.reverseCurve) {
      _blurCurved = null;
      _blurAnimation = _scrimAnimation;
    } else if (widget.curve == widget.blurReverseCurve) {
      _blurCurved = null;
      _blurAnimation = widget.animation.drive(CurveTween(curve: widget.curve));
    } else {
      _blurCurved = CurvedAnimation(
        parent: widget.animation,
        curve: widget.curve,
        reverseCurve: widget.blurReverseCurve,
      );
      _blurAnimation = _blurCurved!;
    }
    _blurAnimation.addListener(_syncBlurStep);
    _blurListenerAttached = true;
    _blurStep.value = _computeBlurStep();
  }

  void _disposeCurvedAnimations() {
    _scrimCurved?.dispose();
    _scrimCurved = null;
    _blurCurved?.dispose();
    _blurCurved = null;
  }

  @override
  void didUpdateWidget(covariant AppModalBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _initAnimations();
      return;
    }
    final curvesChanged =
        oldWidget.curve != widget.curve ||
        oldWidget.reverseCurve != widget.reverseCurve ||
        oldWidget.blurReverseCurve != widget.blurReverseCurve;
    if (!curvesChanged) return;

    // Retain CurvedAnimation's direction if a menu closes before fully opening.
    final canUpdateScrim =
        _scrimCurved != null && widget.curve != widget.reverseCurve;
    final canUpdateBlur =
        widget.blurReverseCurve == widget.reverseCurve
            ? canUpdateScrim
            : (_blurCurved != null && widget.curve != widget.blurReverseCurve);
    if (canUpdateScrim &&
        (widget.blurReverseCurve == widget.reverseCurve || canUpdateBlur)) {
      _scrimCurved!.curve = widget.curve;
      _scrimCurved!.reverseCurve = widget.reverseCurve;
      if (_blurCurved != null) {
        _blurCurved!.curve = widget.curve;
        _blurCurved!.reverseCurve = widget.blurReverseCurve;
      }
      _syncBlurStep();
      return;
    }
    _initAnimations();
  }

  @override
  void dispose() {
    _detachBlurListener();
    _disposeCurvedAnimations();
    _blurStep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scrim = kSecondaryOverlayConfig.scrimColor(context, 1.0);
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          Positioned.fill(
            child: ValueListenableBuilder<int>(
              valueListenable: _blurStep,
              builder: (context, blurStep, _) {
                if (blurStep <= 0) return const SizedBox.shrink();
                return RepaintBoundary(
                  child: ClipRect(
                    child: BackdropFilter(
                      filter: _blurFilters[blurStep - 1],
                      child: const SizedBox.expand(),
                    ),
                  ),
                );
              },
            ),
          ),
          if (widget.showScrim)
            // A solid scrim can blend directly without an opacity layer over
            // the same viewport that already needs a backdrop filter.
            AnimatedBuilder(
              animation: _scrimAnimation,
              builder: (_, _) => ColoredBox(
                key: widget.scrimKey,
                color: scrim.withValues(
                  alpha: scrim.a * _scrimAnimation.value.clamp(0.0, 1.0),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _AppDialogRoute<T> extends RawDialogRoute<T> {
  _AppDialogRoute({
    required super.pageBuilder,
    required super.barrierLabel,
    required super.barrierDismissible,
    required super.barrierColor,
    required super.transitionDuration,
    required super.transitionBuilder,
    required this.reverseTransitionDuration,
  });

  @override
  final Duration reverseTransitionDuration;
}

class _AppModalLayout extends StatelessWidget {
  const _AppModalLayout({
    required this.outerPadding,
    this.alignment = Alignment.center,
    required this.child,
  });

  final EdgeInsets outerPadding;
  final Alignment alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<EdgeInsets>(
      tween: EdgeInsetsTween(end: MediaQuery.viewInsetsOf(context)),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 140),
      curve: Curves.decelerate,
      child: MediaQuery.removeViewInsets(
        context: context,
        removeLeft: true,
        removeTop: true,
        removeRight: true,
        removeBottom: true,
        child: child,
      ),
      builder: (context, insets, child) => CustomSingleChildLayout(
        delegate: _AppModalLayoutDelegate(
          safePadding: MediaQuery.viewPaddingOf(context),
          outerPadding: outerPadding,
          insets: insets,
          alignment: alignment,
        ),
        child: child,
      ),
    );
  }
}

class _AppModalLayoutDelegate extends SingleChildLayoutDelegate {
  const _AppModalLayoutDelegate({
    required this.safePadding,
    required this.outerPadding,
    required this.insets,
    required this.alignment,
  });

  final EdgeInsets safePadding;
  final EdgeInsets outerPadding;
  final EdgeInsets insets;
  final Alignment alignment;

  Rect _availableRect(Size size) {
    final left = math.max(safePadding.left, insets.left) + outerPadding.left;
    final top = math.max(safePadding.top, insets.top) + outerPadding.top;
    final right =
        size.width -
        math.max(safePadding.right, insets.right) -
        outerPadding.right;
    final bottom =
        size.height -
        math.max(safePadding.bottom, insets.bottom) -
        (insets.bottom > safePadding.bottom
            ? math.min(outerPadding.bottom, 8.0)
            : outerPadding.bottom);
    return Rect.fromLTRB(
      left,
      top,
      math.max(left, right),
      math.max(top, bottom),
    );
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(_availableRect(constraints.biggest).size);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final available = _availableRect(size);
    final anchor = (safePadding + outerPadding).deflateRect(Offset.zero & size);
    // Keep the original anchor until the keyboard would cover the panel.
    final position =
        anchor.topLeft +
        alignment.alongOffset(
          Offset(
            anchor.width - childSize.width,
            anchor.height - childSize.height,
          ),
        );
    return Offset(
      position.dx.clamp(available.left, available.right - childSize.width),
      position.dy.clamp(available.top, available.bottom - childSize.height),
    );
  }

  @override
  bool shouldRelayout(_AppModalLayoutDelegate oldDelegate) =>
      safePadding != oldDelegate.safePadding ||
      outerPadding != oldDelegate.outerPadding ||
      insets != oldDelegate.insets ||
      alignment != oldDelegate.alignment;
}

Future<T?> showAppOverlayPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  String? barrierLabel,
  bool barrierDismissible = true,
  double mobileMaxWidth = 404,
  double desktopMaxWidth = 472,
  double? maxHeight,
  Alignment mobileAlignment = Alignment.center,
  EdgeInsets? mobileOuterPadding,
  bool captureLocalThemes = false,
  bool avoidViewInsets = true,
}) {
  final navigatorContext = Navigator.of(context, rootNavigator: true).context;
  final capturedThemes = InheritedTheme.capture(
    from: captureLocalThemes ? context : navigatorContext,
    to: navigatorContext,
  );
  final effects = AppInteractionEffects.of(context);
  final reducedMotion = MediaQuery.disableAnimationsOf(context);
  final route = _AppDialogRoute<T>(
    barrierLabel:
        barrierLabel ??
        MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierDismissible: barrierDismissible,
    barrierColor: Colors.transparent,
    transitionDuration: reducedMotion
        ? Duration.zero
        : effects.overlayEnterDuration,
    reverseTransitionDuration: reducedMotion
        ? Duration.zero
        : effects.overlayExitDuration,
    pageBuilder: (_, animation, secondaryAnimation) {
      return capturedThemes.wrap(
        Builder(
          builder: (dialogContext) {
            final mediaSize = MediaQuery.sizeOf(dialogContext);
            final isDesktop =
                Theme.of(dialogContext).platform == TargetPlatform.windows ||
                mediaSize.width >= 760 ||
                MediaQuery.orientationOf(dialogContext) ==
                    Orientation.landscape;
            final outerPadding = isDesktop
                ? const EdgeInsets.all(28)
                : mobileOuterPadding ??
                      const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.xl,
                      );
            return _AppOverlayPanelShell(
              animation: animation,
              outerPadding: outerPadding,
              maxWidth: isDesktop ? desktopMaxWidth : mobileMaxWidth,
              maxHeight: maxHeight,
              isDesktop: isDesktop,
              mobileAlignment: mobileAlignment,
              barrierDismissible: barrierDismissible,
              avoidViewInsets: avoidViewInsets,
              child: Builder(builder: builder),
            );
          },
        ),
      );
    },
    transitionBuilder: (context, animation, secondaryAnimation, child) => child,
  );
  return Navigator.of(context, rootNavigator: true).push<T>(route);
}

class _AppOverlayPanelShell extends StatelessWidget {
  const _AppOverlayPanelShell({
    required this.animation,
    required this.outerPadding,
    required this.maxWidth,
    required this.maxHeight,
    required this.isDesktop,
    required this.mobileAlignment,
    required this.barrierDismissible,
    required this.avoidViewInsets,
    required this.child,
  });

  final Animation<double> animation;
  final EdgeInsets outerPadding;
  final double maxWidth;
  final double? maxHeight;
  final bool isDesktop;
  final Alignment mobileAlignment;
  final bool barrierDismissible;
  final bool avoidViewInsets;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final constraints = maxHeight == null
        ? BoxConstraints(maxWidth: maxWidth)
        : BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight!);
    final panelContent = ConstrainedBox(
      constraints: constraints,
      child: buildAppScaleFadeTransition(
        context: context,
        animation: animation,
        beginScale: 0.88,
        alignment: isDesktop ? Alignment.center : mobileAlignment,
        curve: AppInteractionEffects.of(context).overlayCurve,
        reverseCurve: AppInteractionEffects.of(context).overlayReverseCurve,
        // Ink must paint inside the transition so tile backgrounds
        // and splashes fade and scale with the panel content.
        child: AppSolidSurfaceScope(
          child: Material(
            type: MaterialType.transparency,
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(
                context,
              ).copyWith(scrollbars: false),
              child: child,
            ),
          ),
        ),
      ),
    );
    final alignment = isDesktop ? Alignment.center : mobileAlignment;
    final panelBody = avoidViewInsets
        ? _AppModalLayout(
            outerPadding: outerPadding,
            alignment: alignment,
            child: panelContent,
          )
        : SafeArea(
            child: Padding(
              padding: outerPadding,
              child: Align(alignment: alignment, child: panelContent),
            ),
          );
    return Material(
      color: Colors.transparent,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: barrierDismissible
                  ? () => Navigator.of(context).maybePop()
                  : null,
              child: AppModalBackground(
                animation: animation,
                scrimKey: const ValueKey('app_overlay_panel_scrim'),
                curve: AppInteractionEffects.of(context).overlayCurve,
                reverseCurve: AppInteractionEffects.of(
                  context,
                ).overlayReverseCurve,
              ),
            ),
          ),
          panelBody,
        ],
      ),
    );
  }
}

Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = true,
  double maxWidth = 420,
  EdgeInsets outerPadding = const EdgeInsets.all(AppSpacing.xl),
  bool captureLocalThemes = true,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final navigatorContext = navigator.context;
  final capturedThemes = InheritedTheme.capture(
    from: captureLocalThemes ? context : navigatorContext,
    to: navigatorContext,
  );
  final effects = AppInteractionEffects.of(context);
  final reducedMotion = MediaQuery.disableAnimationsOf(context);
  final route = _AppDialogRoute<T>(
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierDismissible: barrierDismissible,
    barrierColor: Colors.transparent,
    transitionDuration: reducedMotion
        ? Duration.zero
        : effects.overlayEnterDuration,
    reverseTransitionDuration: reducedMotion
        ? Duration.zero
        : effects.overlayExitDuration,
    pageBuilder: (_, animation, secondaryAnimation) {
      return capturedThemes.wrap(
        Builder(
          builder: (dialogContext) => Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: barrierDismissible
                      ? () => Navigator.of(dialogContext).maybePop()
                      : null,
                  child: AppModalBackground(
                    animation: animation,
                    scrimKey: const ValueKey('app_dialog_scrim'),
                    curve: effects.overlayCurve,
                    reverseCurve: effects.overlayReverseCurve,
                  ),
                ),
              ),
              _AppModalLayout(
                outerPadding: outerPadding,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxWidth),
                  child: buildAppScaleFadeTransition(
                    context: dialogContext,
                    animation: animation,
                    beginScale: 0.88,
                    curve: effects.overlayCurve,
                    reverseCurve: effects.overlayReverseCurve,
                    child: AppSolidSurfaceScope(
                      child: Material(
                        color: Colors.transparent,
                        child: ScrollConfiguration(
                          behavior: ScrollConfiguration.of(
                            dialogContext,
                          ).copyWith(scrollbars: false),
                          child: Builder(
                            builder: (context) {
                              final content = builder(context);
                              // Material dialogs fill the available height with
                              // an Align; measure their surface before avoiding IME.
                              return content is Dialog ||
                                      content is AlertDialog ||
                                      content is SimpleDialog
                                  ? IntrinsicHeight(child: content)
                                  : content;
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
    transitionBuilder: (context, animation, secondaryAnimation, child) => child,
  );
  return navigator.push<T>(route);
}

class AppDialog extends StatelessWidget {
  const AppDialog({
    super.key,
    required this.title,
    required this.content,
    this.icon,
    this.accentColor,
    this.actions,
    this.scrollable = false,
  });

  final String title;
  final Widget content;
  final IconData? icon;
  final Color? accentColor;
  final Widget? actions;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final borderRadius = BorderRadius.circular(tokens.radiusOverlay);
    final resolvedAccentColor = accentColor ?? cs.primary;

    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      namesRoute: true,
      label: title,
      child: Container(
        key: const ValueKey('app_dialog_surface'),
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          boxShadow: appOverlayBoxShadows(cs),
        ),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: borderRadius,
            border: Border.all(
              color: appOverlayBorderColor(cs, tokens, elevated: true),
            ),
          ),
          child: AppGlassSurface(
            enabled: false,
            backgroundColor: appFloatingSurfaceColor(cs),
            borderRadius: borderRadius,
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (icon != null)
                    AppEditPanelHeader(
                      icon: icon,
                      title: title,
                      accentColor: resolvedAccentColor,
                    )
                  else
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  const SizedBox(height: AppSpacing.md),
                  Flexible(
                    // Paint row ink above the dialog surface.
                    child: Material(
                      type: MaterialType.transparency,
                      child: scrollable
                          ? SingleChildScrollView(
                              child: content,
                            ).withWindowsSmoothScroll()
                          : content,
                    ),
                  ),
                  if (actions != null) ...[
                    const SizedBox(height: AppSpacing.lg),
                    actions!,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AppEditPanelHeader extends StatelessWidget {
  const AppEditPanelHeader({
    super.key,
    this.iconKey,
    this.icon,
    this.iconWidget,
    required this.title,
    this.subtitle,
    this.accentColor,
    this.titleColor,
    this.maxLines = 2,
  }) : assert(icon != null || iconWidget != null);

  final Key? iconKey;
  final IconData? icon;
  final Widget? iconWidget;
  final String title;
  final String? subtitle;
  final Color? accentColor;
  final Color? titleColor;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = accentColor ?? cs.primary;
    final subtitleText = subtitle;
    return Row(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(
              AppDesignTokens.of(context).radiusSmall,
            ),
          ),
          child: iconWidget == null
              ? Icon(
                  icon,
                  key: iconKey,
                  color: accent,
                  size: AppDesignTokens.opticalIconSize(icon, 22),
                )
              : Center(
                  key: iconKey,
                  child: IconTheme.merge(
                    data: IconThemeData(color: accent, size: 22),
                    child: iconWidget!,
                  ),
                ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: maxLines,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: titleColor,
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (subtitleText != null && subtitleText.isNotEmpty)
                Text(
                  subtitleText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class AppDialogActions extends StatelessWidget {
  const AppDialogActions({
    super.key,
    required this.children,
    this.leading,
    this.forceVertical = false,
  });

  final List<Widget> children;
  final Widget? leading;
  final bool forceVertical;

  @override
  Widget build(BuildContext context) {
    assert(children.isNotEmpty);

    final actions = forceVertical
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var index = 0; index < children.length; index++) ...[
                SizedBox(width: double.infinity, child: children[index]),
                if (index != children.length - 1)
                  const SizedBox(height: AppSpacing.sm),
              ],
            ],
          )
        : SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: children,
            ),
          );
    final leading = this.leading;
    return AppModalActionStyleScope(
      child: leading == null
          ? actions
          : Row(
              spacing: AppSpacing.xs,
              children: [leading, Expanded(child: actions)],
            ),
    );
  }
}
