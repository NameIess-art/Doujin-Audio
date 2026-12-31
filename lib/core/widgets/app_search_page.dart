import 'dart:math' as math;
import 'dart:ui' show FlutterView;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import '../ui/ui_interaction_coordinator.dart';
import '../media/search_query_utils.dart';
import 'app_buttons.dart';
import 'app_edge_fade_mask.dart';
import 'app_entry_ink_well.dart';
import 'app_glass_surface.dart';
import 'app_search_suggestions.dart';
import 'app_transitions.dart';
import 'horizontal_edge_fade_scroll.dart';
import 'mobile_overlay_inset.dart';
import 'operation_feedback.dart';
import 'page_header_inset.dart';
import 'scroll_activity_gate.dart';
import 'top_page_header.dart';
import 'unified_popup_menu.dart';
import 'voice_actor_label.dart';

export 'app_search_suggestions.dart';

const appSearchRouteName = '/search';

PageRoute<void> buildAppSearchPageRoute({
  required BuildContext context,
  required Widget child,
}) => buildAppPageRoute<void>(
  context: context,
  settings: const RouteSettings(name: appSearchRouteName),
  duration: kAppMotionStandard,
  reverseDuration: kAppMotionFast,
  slide: false,
  child: child,
  separateHeader: true,
);

@immutable
class AppSearchCategory<T> {
  const AppSearchCategory({required this.value, required this.label});

  final T value;
  final String label;
}

class AppSearchPageScaffold<T> extends StatefulWidget {
  const AppSearchPageScaffold({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.hintText,
    this.requestInitialFocus = true,
    this.categories = const [],
    this.selectedCategory,
    this.onCategorySelected,
    required this.onChanged,
    required this.onSubmitted,
    required this.onCloseOrClear,
    required this.body,
    this.resultsBody,
    this.accentColor,
    this.controlsOverlay,
    this.showConfirmButton = false,
    this.onConfirm,
    this.confirmLabel = 'Search',
    this.committedElements,
    this.onRemoveElement,
    this.translate,
    this.onScrollMetricsChanged,
  }) : assert(
         committedElements == null ||
             (translate != null && onRemoveElement != null),
       );

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool requestInitialFocus;
  final String hintText;
  final List<AppSearchCategory<T>> categories;
  final T? selectedCategory;
  final ValueChanged<T>? onCategorySelected;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onCloseOrClear;
  final Widget body;
  final Widget? resultsBody;
  final Color? accentColor;
  final Widget? controlsOverlay;
  final bool showConfirmButton;
  final VoidCallback? onConfirm;
  final String confirmLabel;
  final SearchElements? committedElements;
  final ValueChanged<String>? onRemoveElement;
  final String Function(String)? translate;
  final VoidCallback? onScrollMetricsChanged;

  static double contentBottomInset(BuildContext context) => math.max(
    MediaQuery.paddingOf(context).bottom,
    MobileOverlayInset.of(context),
  );

  static double resultsBottomInset(BuildContext context) =>
      contentBottomInset(context) + AppSpacing.md;

  static double controlsTopInset(
    BuildContext context, {
    bool hasSecondRow = true,
  }) {
    final tokens = AppDesignTokens.of(context);
    final firstRowHeight = AppSearchCapsule.heightFor(context);
    if (tokens.isClassicHeaderBarStyle) {
      final primaryRowHeight = math.max(
        AppPageHeaderMetrics.classicPrimaryRowHeightFor(
          Theme.of(context).platform,
        ),
        firstRowHeight + 8,
      );
      final contentHeight = hasSecondRow
          ? primaryRowHeight + AppPageHeaderMetrics.classicBottomRowHeight
          : primaryRowHeight;
      return MediaQuery.paddingOf(context).top +
          contentHeight +
          AppPageHeaderMetrics.classicDividerThickness +
          AppPageHeaderMetrics.firstContentSpacing;
    }
    final contentHeight = hasSecondRow
        ? firstRowHeight +
              AppPageHeaderMetrics.rowSpacing +
              AppPageHeaderMetrics.contentHeight
        : firstRowHeight;
    return AppPageHeaderMetrics.contentTopInset(
      context,
      contentHeight: contentHeight,
    );
  }

  @override
  State<AppSearchPageScaffold<T>> createState() =>
      _AppSearchPageScaffoldState<T>();
}

class _AppSearchPageScaffoldState<T> extends State<AppSearchPageScaffold<T>>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final _interaction = UiInteractionCoordinator.instance;
  FlutterView? _view;
  bool _editingElements = false;
  double? _keyboardInset;
  bool _requestedInitialFocus = false;
  bool _focusScheduled = false;
  late final AnimationController _resultsController;
  late final Animation<double> _resultsOpacity;
  late final Animation<double> _suggestionsOpacity;
  double? _slideFraction;
  Animation<Offset>? _suggestionsSlide;
  Animation<Offset>? _resultsSlide;
  Widget? _retainedResultsBody;

  void _ensureSlideAnimations(double height) {
    final fraction = height > 0 ? 6.0 / height : 0.0;
    if (_slideFraction == fraction &&
        _suggestionsSlide != null &&
        _resultsSlide != null) {
      return;
    }
    _slideFraction = fraction;
    _suggestionsSlide = _resultsOpacity.drive(
      Tween<Offset>(begin: Offset.zero, end: Offset(0, -fraction)),
    );
    _resultsSlide = _resultsOpacity.drive(
      Tween<Offset>(begin: Offset(0, fraction), end: Offset.zero),
    );
  }

  bool get _skipResultsAnimation =>
      MediaQuery.disableAnimationsOf(context) ||
      !TickerMode.valuesOf(context).enabled;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _retainedResultsBody = widget.resultsBody;
    _resultsController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      reverseDuration: const Duration(milliseconds: 200),
      value: widget.resultsBody == null ? 0.0 : 1.0,
    )..addStatusListener(_handleResultsAnimationStatus);
    _resultsOpacity = _resultsController.drive(
      CurveTween(curve: kAppFadeCurve),
    );
    _suggestionsOpacity = ReverseAnimation(_resultsOpacity);
  }

  void _handleResultsAnimationStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.forward ||
        status == AnimationStatus.reverse) {
      // Result snapshots and cold covers must not interrupt the crossfade.
      _interaction.beginInteraction(
        _resultsController,
        deferVisualUpdates: true,
      );
      return;
    }
    _interaction.endInteraction(_resultsController);
    if (status == AnimationStatus.dismissed &&
        widget.resultsBody == null &&
        _retainedResultsBody != null) {
      setState(() => _retainedResultsBody = null);
    } else if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant AppSearchPageScaffold<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.committedElements == null ||
        widget.committedElements == null ||
        formatSearchElements(oldWidget.committedElements!) !=
            formatSearchElements(widget.committedElements!)) {
      _editingElements = false;
    }
    final hadResults = oldWidget.resultsBody != null;
    final hasResults = widget.resultsBody != null;
    if (hasResults) {
      _retainedResultsBody = widget.resultsBody;
    }
    if (hadResults != hasResults) {
      if (_skipResultsAnimation) {
        _resultsController.stop();
        _resultsController.value = hasResults ? 1.0 : 0.0;
        if (!hasResults) _retainedResultsBody = null;
      } else if (hasResults) {
        _resultsController.forward();
      } else {
        _resultsController.reverse();
      }
    }
  }

  @override
  void didChangeMetrics() {
    final inset = _view?.viewInsets.bottom;
    if (inset == null || inset == _keyboardInset) return;
    _keyboardInset = inset;
    if (!TickerMode.valuesOf(context).enabled ||
        readAppRoute(context)?.isCurrent == false) {
      return;
    }
    // IME motion outlasts route entrance protection. Reuse the idle timer so
    // result adoption and cover updates resume only after the metrics settle.
    _interaction.beginInteraction(this, deferVisualUpdates: true);
    _interaction.endInteraction(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _view = View.of(context);
    _keyboardInset ??= _view!.viewInsets.bottom;
    if (_skipResultsAnimation && _resultsController.isAnimating) {
      _resultsController.stop();
      _resultsController.value = widget.resultsBody == null ? 0.0 : 1.0;
      if (widget.resultsBody == null) _retainedResultsBody = null;
    }
    if (!TickerMode.valuesOf(context).enabled ||
        ModalRoute.isCurrentOf(context) == false) {
      _interaction.cancelInteraction(this);
      _interaction.cancelInteraction(_resultsController);
    }
    if (!widget.requestInitialFocus ||
        _requestedInitialFocus ||
        _focusScheduled ||
        !TickerMode.valuesOf(context).enabled ||
        ModalRoute.isCurrentOf(context) == false ||
        ModalRoute.of(context)?.animation?.status ==
            AnimationStatus.dismissed ||
        ModalRoute.of(context)?.animation?.isAnimating == true) {
      return;
    }
    _focusScheduled = true;
    // Entrance activity excludes focus until the route has finished fading.
    // Request once after that exclusion updates, without refocusing on rebuilds.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusScheduled = false;
      if (!mounted ||
          _requestedInitialFocus ||
          !TickerMode.valuesOf(context).enabled ||
          ModalRoute.isCurrentOf(context) == false ||
          ModalRoute.of(context)?.animation?.status ==
              AnimationStatus.dismissed ||
          ModalRoute.of(context)?.animation?.isAnimating == true ||
          !widget.focusNode.canRequestFocus) {
        return;
      }
      _requestedInitialFocus = true;
      widget.focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _interaction.cancelInteraction(this);
    _interaction.cancelInteraction(_resultsController);
    _resultsController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isClassic = tokens.isClassicHeaderBarStyle;
    final isDark = theme.brightness == Brightness.dark;
    final accent = widget.accentColor ?? cs.primary;
    final confirmEnabled = widget.onConfirm != null || _editingElements;
    final confirmForeground = confirmEnabled
        ? cs.onPrimary
        : cs.onSurface.withValues(alpha: 0.38);
    final mobile = theme.platform == TargetPlatform.android;
    final buttonVerticalInset = !isClassic && mobile ? 5.0 : 0.0;
    final capsuleHeight = AppSearchCapsule.heightFor(context);
    final buttonTouchHeight =
        AppPageHeaderMetrics.buttonSize + buttonVerticalInset * 2;
    final inset = !isClassic && mobile
        ? math.max(0.0, (buttonTouchHeight - capsuleHeight) / 2)
        : 0.0;
    final gap = isClassic
        ? AppPageHeaderMetrics.classicButtonSpacing
        : AppPageHeaderMetrics.buttonSpacing;
    final horizontalInset = !isClassic && mobile ? gap / 2 : 0.0;
    Widget action({
      required String key,
      required String tooltip,
      required IconData icon,
      required VoidCallback? onPressed,
      required Color foreground,
      Color? fill,
    }) {
      if (isClassic) {
        final size = AppPageHeaderMetrics.classicButtonSizeFor(theme.platform);
        final shape = RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.classicRadiusControl),
        );
        return SizedBox.square(
          dimension: size,
          child: Material(
            color: fill ?? Colors.transparent,
            shape: shape,
            clipBehavior: Clip.antiAlias,
            child: IconButton(
              key: ValueKey<String>(key),
              tooltip: tooltip,
              onPressed: onPressed,
              icon: Icon(icon, size: 20),
              color: foreground,
              disabledColor: foreground,
              style: appCompactIconButtonStyle(
                size: size,
                shape: shape,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                allowThemeHighlight: fill == null,
              ).copyWith(
                fixedSize: WidgetStatePropertyAll(Size.square(size)),
                minimumSize: WidgetStatePropertyAll(Size.square(size)),
                maximumSize: WidgetStatePropertyAll(Size.square(size)),
              ),
            ),
          ),
        );
      }
      const size = AppPageHeaderMetrics.buttonSize;
      final highlightInset =
          HeaderFloatingButton.highlightInset + horizontalInset;
      return SizedBox(
        width: size + horizontalInset * 2,
        height: size + buttonVerticalInset * 2,
        child: Stack(
          alignment: Alignment.center,
          children: [
            SizedBox.square(
              dimension: size,
              child: fill == null
                  ? const _SearchFloatingCapsule(
                      radius: size / 2,
                      child: SizedBox.expand(),
                    )
                  : Material(color: fill, shape: const CircleBorder()),
            ),
            Positioned.fill(
              child: Material(
                type: MaterialType.transparency,
                child: IconButton(
                  key: ValueKey<String>(key),
                  tooltip: tooltip,
                  onPressed: onPressed,
                  icon: Icon(icon, size: 20),
                  color: foreground,
                  disabledColor: foreground,
                  style:
                      appCompactIconButtonStyle(
                        size: size,
                        shape: AppInsetCircleBorder(inset: highlightInset),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        allowThemeHighlight: fill == null,
                      ).copyWith(
                        fixedSize: const WidgetStatePropertyAll(null),
                        minimumSize: const WidgetStatePropertyAll(Size.zero),
                        maximumSize: const WidgetStatePropertyAll(
                          Size.infinite,
                        ),
                      ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final confirmButton = AppDeferredFade(
      visible: widget.showConfirmButton || _editingElements,
      child: Padding(
        padding: EdgeInsets.only(left: gap - horizontalInset),
        child: action(
          key: 'app_search_confirm',
          tooltip: widget.confirmLabel,
          icon: Icons.search_rounded,
          foreground: confirmForeground,
          fill: confirmEnabled ? accent : cs.surfaceContainerHighest,
          onPressed: _editingElements
              ? () {
                  widget.onSubmitted(widget.controller.text);
                  setState(() => _editingElements = false);
                }
              : widget.onConfirm,
        ),
      ),
    );
    final hasResults = widget.resultsBody != null;
    final resultsBody = widget.resultsBody ?? _retainedResultsBody;
    final showSuggestions = !hasResults || _resultsController.value < 1.0;
    final controlsTopInset = AppSearchPageScaffold.controlsTopInset(
      context,
      hasSecondRow:
          widget.categories.isNotEmpty || widget.controlsOverlay != null,
    );
    final bodyLayerChild = PageHeaderInset(
      topInset: controlsTopInset,
      child: NotificationListener<UserScrollNotification>(
        onNotification: (notification) {
          if (notification.metrics.axis == Axis.vertical &&
              notification.direction != ScrollDirection.idle &&
              widget.focusNode.hasFocus) {
            widget.focusNode.unfocus();
          }
          return false;
        },
        child: AppPageContentTransition(
          backgroundColor: cs.surface,
          child: LayoutBuilder(
            builder: (context, constraints) {
              _ensureSlideAnimations(constraints.maxHeight);
              final isAnimating = _resultsController.isAnimating;
              return Stack(
                fit: StackFit.expand,
                children: [
                  if (showSuggestions)
                    KeyedSubtree(
                      key: const ValueKey<String>(
                        'app_search_suggestions_slot',
                      ),
                      child: TickerMode(
                        enabled: !hasResults || isAnimating,
                        child: IgnorePointer(
                          ignoring: hasResults,
                          child: ExcludeFocus(
                            excluding: hasResults,
                            child: ExcludeSemantics(
                              excluding: hasResults,
                              child: FadeTransition(
                                opacity: _suggestionsOpacity,
                                child: SlideTransition(
                                  position: _suggestionsSlide!,
                                  child: widget.body,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (resultsBody != null)
                    KeyedSubtree(
                      key: const ValueKey<String>('app_search_results_slot'),
                      child: TickerMode(
                        enabled: hasResults || isAnimating,
                        child: IgnorePointer(
                          ignoring: !hasResults,
                          child: ExcludeFocus(
                            excluding: !hasResults,
                            child: ExcludeSemantics(
                              excluding: !hasResults,
                              child: FadeTransition(
                                opacity: _resultsOpacity,
                                child: SlideTransition(
                                  position: _resultsSlide!,
                                  child: resultsBody,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
    Widget buildControlsRow() => Row(
      children: [
        Expanded(
          child: AppSearchCapsule(
            controller: widget.controller,
            focusNode: widget.focusNode,
            accentColor: accent,
            hintText: widget.hintText,
            onChanged: widget.onChanged,
            onSubmitted: (value) {
              widget.onSubmitted(value);
              if (canonicalElementQuery(value).isNotEmpty && _editingElements) {
                setState(() => _editingElements = false);
              }
            },
            content: widget.committedElements != null && !_editingElements
                ? _buildElements(context, widget.committedElements!)
                : null,
          ),
        ),
        if (MediaQuery.disableAnimationsOf(context))
          confirmButton
        else
          AnimatedSize(
            duration: kAppMotionFast,
            curve: kAppSpringCurve,
            alignment: Alignment.centerRight,
            child: confirmButton,
          ),
        SizedBox(width: mobile ? 0 : gap),
        if (mobile && !widget.showConfirmButton && !_editingElements)
          SizedBox(width: gap / 2),
        action(
          key: 'app_search_close',
          tooltip:
              widget.resultsBody == null &&
                  widget.controller.text.isEmpty &&
                  (widget.committedElements == null ||
                      (widget.committedElements!.all.isEmpty &&
                          widget.committedElements!.any.isEmpty))
              ? MaterialLocalizations.of(context).closeButtonTooltip
              : (widget.translate?.call('clear') ??
                    MaterialLocalizations.of(context).closeButtonTooltip),
          onPressed: widget.onCloseOrClear,
          icon: Icons.close_rounded,
          foreground: cs.onSurface,
        ),
      ],
    );
    final content = Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: false,
      body: ScrollActivityGate(
        onMetricsChanged: widget.onScrollMetricsChanged,
        child: Stack(
          key: const ValueKey<String>('app_search_stack'),
          fit: StackFit.expand,
          children: [
            Builder(
              key: const ValueKey<String>('app_search_body_layer'),
              builder: (context) {
                final mediaQuery = MediaQuery.of(context);
                return Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  bottom: mediaQuery.viewInsets.bottom,
                  // Keep keyboard dependencies local to the viewport so neither
                  // the controls nor result cards rebuild on every IME tick.
                  child: MediaQuery(
                    data: mediaQuery.copyWith(
                      viewInsets: mediaQuery.viewInsets.copyWith(bottom: 0),
                    ),
                    child: bodyLayerChild,
                  ),
                );
              },
            ),
            if (!isClassic)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: controlsTopInset + 12,
                child: const IgnorePointer(
                  child: AppPageHeaderTransition(
                    child: AppEdgeFadeMask(
                      key: ValueKey<String>('app_search_top_fade_mask'),
                      direction: AppEdgeFadeDirection.towardTop,
                    ),
                  ),
                ),
              ),
            Positioned(
              key: const ValueKey<String>('app_search_controls_overlay'),
              top: 0,
              left: 0,
              right: 0,
              child: AppHeaderTransition(
                showBackground: false,
                child: widget.controlsOverlay != null
                    ? KeyedSubtree(
                        key: const ValueKey('search_selection_controls'),
                        child: widget.controlsOverlay!,
                      )
                    : isClassic
                    ? () {
                        final surfaceColor = appClassicBarSurfaceColor(
                          cs,
                          tokens,
                        );
                        final borderColor = appClassicBarBorderColor(
                          cs,
                          tokens,
                        );
                        final headerColumn = Padding(
                          key: const ValueKey('search_normal_controls'),
                          padding: EdgeInsets.only(
                            top: MediaQuery.paddingOf(context).top,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Padding(
                                padding: EdgeInsets.fromLTRB(
                                  12 + MediaQuery.paddingOf(context).left,
                                  4,
                                  8 + MediaQuery.paddingOf(context).right,
                                  widget.categories.isNotEmpty ? 4 : 4,
                                ),
                                child: buildControlsRow(),
                              ),
                              if (widget.categories.isNotEmpty)
                                DecoratedBox(
                                  key: const ValueKey<String>(
                                    'app_search_category_shell',
                                  ),
                                  decoration: BoxDecoration(
                                    border: Border(
                                      top: BorderSide(
                                        color: cs.outlineVariant.withValues(
                                          alpha:
                                              tokens.subtleBorderAlpha * 0.65,
                                        ),
                                        width: 0.5,
                                      ),
                                    ),
                                  ),
                                  child: SegmentedCategoryPillStrip<T>(
                                    scrollViewKey: const ValueKey<String>(
                                      'app_search_categories',
                                    ),
                                    indicatorKey: const ValueKey<String>(
                                      'app_search_category_indicator',
                                    ),
                                    items: [
                                      for (final category in widget.categories)
                                        category.value,
                                    ],
                                    selected: widget.selectedCategory,
                                    onSelected: widget.onCategorySelected,
                                    labelBuilder: (value) {
                                      for (final category
                                          in widget.categories) {
                                        if (category.value == value) {
                                          return category.label;
                                        }
                                      }
                                      return '$value';
                                    },
                                    itemKeyBuilder: (value) =>
                                        ValueKey<String>(
                                          'app_search_category_$value',
                                        ),
                                    accentColor: accent,
                                  ),
                                ),
                            ],
                          ),
                        );
                        final bottomBorder = Border(
                          bottom: BorderSide(color: borderColor),
                        );
                        if (!tokens.barGlassEnabled) {
                          return DecoratedBox(
                            decoration: BoxDecoration(
                              color: surfaceColor,
                              border: bottomBorder,
                            ),
                            child: headerColumn,
                          );
                        }
                        return Builder(
                          builder: (context) {
                            final glassProgress =
                                AppPageHeaderTransition.glassProgressOf(
                                  context,
                                );
                            Widget buildGlass(double progress) =>
                                AppGlassSurface(
                                  backgroundColor: surfaceColor.withValues(
                                    alpha: isDark ? 0.80 : 0.84,
                                  ),
                                  blurProgress: progress,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      border: bottomBorder,
                                    ),
                                    child: headerColumn,
                                  ),
                                );
                            if (glassProgress == null) {
                              return buildGlass(1.0);
                            }
                            return ValueListenableBuilder<double>(
                              valueListenable: glassProgress,
                              builder: (context, progress, _) =>
                                  buildGlass(progress),
                            );
                          },
                        );
                      }()
                    : Padding(
                        key: const ValueKey('search_normal_controls'),
                        padding: EdgeInsets.fromLTRB(
                          AppPageHeaderMetrics.padding.left +
                              MediaQuery.paddingOf(context).left,
                          MediaQuery.paddingOf(context).top + 6 - inset,
                          AppPageHeaderMetrics.padding.right +
                              MediaQuery.paddingOf(context).right -
                              horizontalInset,
                          0,
                        ),
                        // The mask paints in a separate header layer. Keep these
                        // samples independent so they respect the controls' fade.
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            buildControlsRow(),
                            if (widget.categories.isNotEmpty) ...[
                              SizedBox(height: 6 - inset),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: ConstrainedBox(
                                  key: const ValueKey<String>(
                                    'app_search_category_shell',
                                  ),
                                  constraints: const BoxConstraints(
                                    minHeight: 38,
                                  ),
                                  child: _SearchFloatingCapsule(
                                    radius: AppRadius.pill,
                                    child: SegmentedCategoryPillStrip<T>(
                                      scrollViewKey: const ValueKey<String>(
                                        'app_search_categories',
                                      ),
                                      indicatorKey: const ValueKey<String>(
                                        'app_search_category_indicator',
                                      ),
                                      items: [
                                        for (final category
                                            in widget.categories)
                                          category.value,
                                      ],
                                      selected: widget.selectedCategory,
                                      onSelected: widget.onCategorySelected,
                                      labelBuilder: (value) {
                                        for (final category
                                            in widget.categories) {
                                          if (category.value == value) {
                                            return category.label;
                                          }
                                        }
                                        return '$value';
                                      },
                                      itemKeyBuilder: (value) =>
                                          ValueKey<String>(
                                            'app_search_category_$value',
                                          ),
                                      accentColor: accent,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
    return content;
  }

  Widget _buildElements(BuildContext context, SearchElements elements) {
    void edit() {
      setState(() => _editingElements = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _editingElements) widget.focusNode.requestFocus();
      });
    }

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tr = widget.translate!;
    final tokens = AppDesignTokens.of(context);
    return AppEntryInkWell(
      key: const ValueKey('app_search_element_summary'),
      onTap: edit,
      borderRadius: tokens.isClassicHeaderBarStyle
          ? BorderRadius.circular(tokens.classicRadiusField)
          : AppRadius.borderCapsule,
      child: HorizontalEdgeFadeScroll(
        builder: (controller) => ListView(
          controller: controller,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          children: [
            Icon(Icons.search_rounded, size: 20, color: cs.onSurfaceVariant),
            for (final (key, terms, matchAll) in [
              ('search_elements_all', elements.all, true),
              ('search_elements_any', elements.any, false),
            ])
              if (terms.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Center(
                    child: Text(
                      tr(key),
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                for (final term in terms)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Center(
                      child: appNoPointerInkTheme(
                        context: context,
                        androidPressHighlight: true,
                        child: InputChip(
                          mouseCursor: WidgetStateMouseCursor.clickable,
                          padding: AppControlMetrics.chipPadding,
                          labelPadding: EdgeInsets.zero,
                          deleteIcon: const MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: Icon(
                              Icons.clear_rounded,
                              size: AppControlMetrics.chipIconSize,
                            ),
                          ),
                          shape: tokens.isClassicHeaderBarStyle
                              ? RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    tokens.classicRadiusControl,
                                  ),
                                )
                              : const StadiumBorder(),
                          label: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 200),
                            child: Text(
                              term,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          onPressed: edit,
                          onDeleted: () => widget.onRemoveElement!(
                            formatSearchElements((
                              all: matchAll
                                  ? elements.all
                                        .where((item) => item != term)
                                        .toList()
                                  : elements.all,
                              any: matchAll
                                  ? elements.any
                                  : elements.any
                                        .where((item) => item != term)
                                        .toList(),
                            )),
                          ),
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                    ),
                  ),
              ],
          ],
        ),
      ),
    );
  }
}

class _SearchFloatingCapsule extends StatelessWidget {
  const _SearchFloatingCapsule({required this.radius, required this.child});

  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final borderRadius = BorderRadius.circular(radius);
    return HeaderFloatingSurface(
      radius: radius,
      height: null,
      padding: EdgeInsets.zero,
      followBarGlass: true,
      child: Material(
        type: MaterialType.transparency,
        borderRadius: borderRadius,
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
  }
}

Widget classicSearchFieldShell(
  BuildContext context, {
  Key? key,
  required FocusNode focusNode,
  required Widget child,
  double height = AppSearchCapsule.classicHeight,
  Color? accentColor,
}) {
  final theme = Theme.of(context);
  final cs = theme.colorScheme;
  final tokens = AppDesignTokens.of(context);
  final radius = BorderRadius.circular(tokens.classicRadiusField);
  final restBorder = appOverlayBorderColor(cs, tokens);
  return SizedBox(
    key: key,
    height: height,
    child: ListenableBuilder(
      listenable: focusNode,
      builder: (context, child) => DecoratedBox(
        decoration: BoxDecoration(
          color: theme.brightness == Brightness.dark
              ? cs.surfaceContainer
              : cs.surfaceContainerHigh.withValues(alpha: 0.72),
          borderRadius: radius,
          border: Border.all(
            color: focusNode.hasFocus ? accentColor ?? cs.primary : restBorder,
            width: focusNode.hasFocus ? 1.5 : 1.0,
          ),
        ),
        child: child,
      ),
      child: ClipRRect(borderRadius: radius, child: child),
    ),
  );
}

class AppSearchCapsule extends StatelessWidget {
  const AppSearchCapsule({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.hintText,
    required this.onChanged,
    this.onSubmitted,
    this.accentColor,
    this.content,
    this.suffixIcon,
  });
  final TextEditingController controller;
  final FocusNode focusNode;
  final String hintText;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;
  final Color? accentColor;
  final Widget? content, suffixIcon;

  static const double classicHeight = 34.0;
  static const double classicClearInset = 2.0;

  static ButtonStyle clearButtonStyle(BuildContext context, {double? size}) {
    final tokens = AppDesignTokens.of(context);
    return appCompactIconButtonStyle(
      size:
          size ??
          (tokens.isClassicHeaderBarStyle
              ? classicHeight
              : AppPageHeaderMetrics.buttonSize),
      iconSize: AppControlMetrics.buttonIconSize,
      shape: tokens.isClassicHeaderBarStyle
          ? AppInsetRoundedRectBorder(
              inset: classicClearInset,
              radius: tokens.classicRadiusControl,
            )
          : HeaderFloatingButton.highlightShape,
      foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
    );
  }

  static double heightFor(BuildContext context) {
    final tokens = AppDesignTokens.of(context);
    final scaled = MediaQuery.textScalerOf(context).scale(14) * 1.45 + 16;
    if (tokens.isClassicHeaderBarStyle) {
      return math.max(classicHeight, (scaled - 4).ceilToDouble());
    }
    return math.max(
      AppPageHeaderMetrics.contentHeight,
      scaled.ceilToDouble(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isClassic = tokens.isClassicHeaderBarStyle;
    final accent = accentColor ?? cs.primary;
    final height = heightFor(context);
    final input =
        content ??
        TextSelectionTheme(
          data: TextSelectionThemeData(
            cursorColor: accent,
            selectionColor: accent.withValues(alpha: 0.24),
            selectionHandleColor: accent,
          ),
          child: TextField(
            contextMenuBuilder: buildAppEditableTextMenu,
            key: const ValueKey<String>('app_search_field'),
            controller: controller,
            focusNode: focusNode,
            cursorColor: accent,
            textInputAction: TextInputAction.search,
            textAlignVertical: TextAlignVertical.center,
            onChanged: onChanged,
            onSubmitted: onSubmitted,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontSize: isClassic ? 13.5 : 14,
            ),
            decoration: InputDecoration(
              filled: false,
              fillColor: Colors.transparent,
              prefixIcon: Icon(
                Icons.search_rounded,
                color: cs.onSurfaceVariant,
                size: isClassic ? 18 : 20,
              ),
              prefixIconConstraints: BoxConstraints.tightFor(
                width: isClassic ? classicHeight : 38,
                height: isClassic ? classicHeight : 38,
              ),
              hintText: hintText,
              suffixIcon: suffixIcon,
              hintStyle: theme.textTheme.bodyMedium?.copyWith(
                color: cs.onSurfaceVariant,
                fontSize: isClassic ? 13.5 : 14,
              ),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              isDense: true,
              contentPadding: const EdgeInsets.only(right: AppSpacing.xs),
            ),
          ),
        );
    if (isClassic) {
      final inBottomBar = ClassicHeaderScope.inBottomBarOf(context);
      final box = classicSearchFieldShell(
        context,
        key: const ValueKey<String>('app_search_field_shell'),
        height: height,
        focusNode: focusNode,
        accentColor: accent,
        child: Material(type: MaterialType.transparency, child: input),
      );
      return inBottomBar
          ? Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
              child: box,
            )
          : box;
    }
    return SizedBox(
      key: const ValueKey<String>('app_search_field_shell'),
      height: height,
      child: ListenableBuilder(
        listenable: focusNode,
        builder: (context, child) => DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(
            shape: StadiumBorder(
              side: focusNode.hasFocus
                  ? appInputFocusBorderSide(cs, theme.platform, accent: accent)
                  : BorderSide.none,
            ),
          ),
          child: child,
        ),
        child: _SearchFloatingCapsule(radius: AppRadius.pill, child: input),
      ),
    );
  }
}

@immutable
class AppSearchSuggestionSelection {
  const AppSearchSuggestionSelection({
    this.canonicalDraft = '',
    this.selectedLowerTerms = const <String>{},
  });

  final String canonicalDraft;
  final Set<String> selectedLowerTerms;

  @override
  bool operator ==(Object other) =>
      other is AppSearchSuggestionSelection &&
      other.canonicalDraft == canonicalDraft &&
      setEquals(other.selectedLowerTerms, selectedLowerTerms);

  @override
  int get hashCode =>
      Object.hash(canonicalDraft, Object.hashAllUnordered(selectedLowerTerms));
}

/// Shared draft, IME composing, suggestion-selection, and submission state for
/// element-based search pages.
final class AppSearchDraftController {
  AppSearchDraftController() {
    textController.addListener(_handleControllerChanged);
  }

  final TextEditingController textController = TextEditingController();
  final FocusNode focusNode = FocusNode();
  final voiceAvatars = VoiceAvatarCatalog();
  final ValueNotifier<String> draftQuery = ValueNotifier<String>('');
  final ValueNotifier<AppSearchSuggestionSelection> suggestionSelection =
      ValueNotifier<AppSearchSuggestionSelection>(
        const AppSearchSuggestionSelection(),
      );

  SearchElements? parsedDraftElements = emptySearchElements;
  String canonicalDraftQuery = '';
  SearchElements? parsedSubmittedElements;
  String? submittedQuery;
  SearchFilters filters = emptySearchFilters;
  bool matchAll = true;

  static bool canSubmitElements(
    SearchElements? elements,
    SearchFilters filters,
  ) =>
      elements != null &&
      (elements.all.isNotEmpty ||
          elements.any.isNotEmpty ||
          filters != emptySearchFilters);

  bool get canSubmitDraft => canSubmitElements(parsedDraftElements, filters);

  bool get hasActiveFilters => filters != emptySearchFilters;

  void _handleControllerChanged() {
    if (textController.text != draftQuery.value) return;
    final composing = textController.value.composing;
    if (!composing.isValid || composing.isCollapsed) {
      syncSuggestionSelection();
    }
  }

  void syncSuggestionSelection({bool allowDuringComposing = false}) {
    if (!allowDuringComposing) {
      final composing = textController.value.composing;
      if (composing.isValid && !composing.isCollapsed) return;
    }
    final elements = parsedDraftElements;
    final selected = matchAll ? elements?.all : elements?.any;
    final selectedLower = selected == null || selected.isEmpty
        ? const <String>{}
        : <String>{for (final term in selected) term.toLowerCase()};
    final next = AppSearchSuggestionSelection(
      canonicalDraft: canonicalDraftQuery,
      selectedLowerTerms: selectedLower,
    );
    if (suggestionSelection.value != next) {
      suggestionSelection.value = next;
    }
  }

  /// Updates draft text and returns true if the page needs a rebuild (submitted
  /// state was cleared or confirm-button enablement changed).
  bool updateDraft(String value) {
    final wasEnabled = canSubmitDraft;
    final parsed = parseSearchElements(value);
    parsedDraftElements = parsed;
    canonicalDraftQuery = parsed == null ? '' : formatSearchElements(parsed);
    final enabled = canSubmitElements(parsed, filters);
    draftQuery.value = value;
    syncSuggestionSelection();
    final needsRebuild = submittedQuery != null || enabled != wasEnabled;
    submittedQuery = null;
    parsedSubmittedElements = null;
    return needsRebuild;
  }

  void setTextValue(String text) {
    textController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  String? toggleElementText(String element) {
    final elements = parsedDraftElements;
    if (elements == null) return null;
    return toggleSearchElement(elements, element, matchAll: matchAll);
  }

  /// Validates and commits [value], returning the canonical submitted query or
  /// null when neither elements nor filters allow submission.
  String? commitSubmit(String value) {
    final parsed = value == draftQuery.value
        ? parsedDraftElements
        : parseSearchElements(value);
    if (!canSubmitElements(parsed, filters)) return null;
    final query = parsed == null ? '' : formatSearchElements(parsed);
    parsedDraftElements = parsed;
    canonicalDraftQuery = query;
    draftQuery.value = query;
    setTextValue(query);
    syncSuggestionSelection(allowDuringComposing: true);
    submittedQuery = query;
    parsedSubmittedElements = query.isEmpty ? null : parsed;
    return query;
  }

  void setMatchAll(bool value) {
    matchAll = value;
    syncSuggestionSelection(allowDuringComposing: true);
  }

  void clearFilters() {
    filters = emptySearchFilters;
    if (submittedQuery == '') {
      submittedQuery = null;
      parsedSubmittedElements = null;
    }
  }

  void clearSubmitted() {
    submittedQuery = null;
    parsedSubmittedElements = null;
  }

  void closeOrClear(BuildContext context, VoidCallback onClear) {
    if (submittedQuery == null && textController.text.isEmpty) {
      Navigator.of(context).maybePop();
      return;
    }
    textController.clear();
    onClear();
  }

  void requestFocusPostFrame(
    bool Function() isMounted, {
    bool selectAll = false,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isMounted()) return;
      focusNode.requestFocus();
      if (selectAll) {
        textController.selection = TextSelection(
          baseOffset: 0,
          extentOffset: textController.text.length,
        );
      }
    });
  }

  void dispose() {
    textController.removeListener(_handleControllerChanged);
    textController.dispose();
    focusNode.dispose();
    draftQuery.dispose();
    suggestionSelection.dispose();
    voiceAvatars.dispose();
  }
}

class AppSearchEmptyResults extends StatelessWidget {
  const AppSearchEmptyResults({
    super.key,
    required this.keyPrefix,
    required this.topInset,
    required this.bottomInset,
    required this.title,
    required this.message,
    required this.hasActiveFilters,
    required this.clearFiltersLabel,
    required this.editSearchLabel,
    this.onClearFilters,
    this.onEditSearch,
  });

  final String keyPrefix;
  final double topInset;
  final double bottomInset;
  final String title;
  final String message;
  final bool hasActiveFilters;
  final String clearFiltersLabel;
  final String editSearchLabel;
  final VoidCallback? onClearFilters;
  final VoidCallback? onEditSearch;

  @override
  Widget build(BuildContext context) {
    final hasRecoveryActions =
        (hasActiveFilters && onClearFilters != null) || onEditSearch != null;
    return AppEmptyState(
      key: ValueKey<String>('${keyPrefix}_empty'),
      icon: Icons.search_off_rounded,
      title: title,
      message: message,
      padding: EdgeInsets.fromLTRB(
        AppSpacing.md,
        topInset + AppSpacing.xl,
        AppSpacing.md,
        bottomInset + AppSpacing.xl,
      ),
      footer: hasRecoveryActions
          ? Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              alignment: WrapAlignment.center,
              children: [
                if (hasActiveFilters && onClearFilters != null)
                  AppPrimaryButton(
                    expanded: false,
                    key: ValueKey<String>(
                      '${keyPrefix}_clear_filters_button',
                    ),
                    onPressed: onClearFilters,
                    label: clearFiltersLabel,
                  ),
                if (onEditSearch != null)
                  AppSecondaryButton(
                    expanded: false,
                    key: ValueKey<String>(
                      '${keyPrefix}_edit_search_button',
                    ),
                    onPressed: onEditSearch,
                    label: editSearchLabel,
                  ),
              ],
            )
          : null,
    );
  }
}

class AppSearchSuggestionsView extends StatelessWidget {
  const AppSearchSuggestionsView({
    super.key,
    required this.scrollViewKey,
    required this.scrollController,
    required this.topInset,
    required this.draft,
    required this.translate,
    required this.keyPrefix,
    required this.history,
    required this.voiceTerms,
    required this.tagTerms,
    required this.onSubmitHistory,
    required this.onToggleTerm,
    required this.onClearHistory,
    required this.buildHistoryMenu,
    required this.onMatchAllChanged,
    required this.onFiltersChanged,
    this.errorSliver,
    this.isLoading = false,
    this.failed = false,
    this.onRetry,
  });

  final ValueKey<String> scrollViewKey;
  final ScrollController scrollController;
  final double topInset;
  final AppSearchDraftController draft;
  final String Function(String key) translate;
  final String keyPrefix;
  final List<String> history;
  final List<String> voiceTerms;
  final List<String> tagTerms;
  final ValueChanged<String> onSubmitHistory;
  final ValueChanged<String> onToggleTerm;
  final VoidCallback onClearHistory;
  final List<UnifiedMenuEntry<VoidCallback>> Function(String item)
  buildHistoryMenu;
  final ValueChanged<bool> onMatchAllChanged;
  final ValueChanged<SearchFilters> onFiltersChanged;
  final Widget? errorSliver;
  final bool isLoading;
  final bool failed;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      key: scrollViewKey,
      controller: scrollController,
      slivers: [
        SliverToBoxAdapter(child: SizedBox(height: topInset)),
        SliverToBoxAdapter(
          child: ValueListenableBuilder<String>(
            valueListenable: draft.draftQuery,
            builder: (context, value, _) => AppSearchElementTabs(
              draft: value,
              matchAll: draft.matchAll,
              onSelected: onMatchAllChanged,
              translate: translate,
              filters: draft.filters,
              onFiltersChanged: onFiltersChanged,
            ),
          ),
        ),
        ?errorSliver,
        ValueListenableBuilder<AppSearchSuggestionSelection>(
          valueListenable: draft.suggestionSelection,
          builder: (context, selection, _) {
            final selectedLowerSet = selection.selectedLowerTerms;
            final canonicalDraft = selection.canonicalDraft;
            bool isSelected(String element) =>
                selectedLowerSet.isNotEmpty &&
                selectedLowerSet.contains(element.toLowerCase());

            AppSearchSuggestionSection section(
              String suffix,
              String title,
              List<String> items,
              String emptyText, {
              bool metadata = false,
              VoiceAvatarCatalog? voiceAvatars,
              bool isHistory = false,
              VoidCallback? onClear,
            }) => AppSearchSuggestionSection(
              key: ValueKey('${keyPrefix}_$suffix'),
              title: title,
              items: items,
              voiceAvatars: voiceAvatars,
              isSelected: isHistory
                  ? (item) => item == canonicalDraft
                  : isSelected,
              onToggle: isHistory ? onSubmitHistory : onToggleTerm,
              buildItemMenu: isHistory ? buildHistoryMenu : null,
              emptyText: emptyText,
              expandLabel: translate('expand'),
              collapseLabel: translate('collapse'),
              onClear: onClear,
              clearLabel: translate('clear'),
              isLoading: metadata && isLoading,
              errorText: metadata && failed
                  ? translate('operation_failed_retry')
                  : null,
              retryLabel: translate('retry'),
              onRetry: metadata && failed ? onRetry : null,
            );

            return SliverMainAxisGroup(
              slivers: [
                section(
                  'history',
                  translate('search_history'),
                  history,
                  translate('search_history_empty'),
                  isHistory: true,
                  onClear: onClearHistory,
                ),
                section(
                  'voices',
                  translate('library_category_voice_actors'),
                  voiceTerms,
                  translate('library_category_no_voice_actors'),
                  voiceAvatars: draft.voiceAvatars,
                  metadata: true,
                ),
                section(
                  'tags',
                  translate('library_category_tags'),
                  tagTerms,
                  translate('library_category_no_tags'),
                  metadata: true,
                ),
              ],
            );
          },
        ),
        SliverToBoxAdapter(
          child: SizedBox(
            height: AppSearchPageScaffold.contentBottomInset(context),
          ),
        ),
      ],
    );
  }
}
