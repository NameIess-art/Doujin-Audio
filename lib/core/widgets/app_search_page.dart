import 'dart:math' as math;
import 'dart:ui' show FlutterView;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../ui/app_styles.dart';
import '../ui/ui_interaction_coordinator.dart';
import '../media/search_query_utils.dart';
import 'app_buttons.dart';
import 'app_edge_fade_mask.dart';
import 'app_entry_ink_well.dart';
import 'app_transitions.dart';
import 'horizontal_edge_fade_scroll.dart';
import 'mobile_overlay_inset.dart';
import 'page_header_inset.dart';
import 'scroll_activity_gate.dart';
import 'top_page_header.dart';
import 'unified_popup_menu.dart';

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
  });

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
  }) => AppPageHeaderMetrics.contentTopInset(
    context,
    contentHeight: hasSecondRow
        ? AppPageHeaderMetrics.expandedContentHeight
        : AppPageHeaderMetrics.contentHeight,
  );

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
    final accent = widget.accentColor ?? cs.primary;
    final confirmEnabled = widget.onConfirm != null || _editingElements;
    final confirmForeground = confirmEnabled
        ? cs.onPrimary
        : cs.onSurface.withValues(alpha: 0.38);
    final mobile = theme.platform == TargetPlatform.android;
    final inset = mobile ? 5.0 : 0.0;
    const gap = AppPageHeaderMetrics.buttonSpacing;
    final horizontalInset = mobile ? gap / 2 : 0.0;
    Widget action({
      required String key,
      required String tooltip,
      required IconData icon,
      required VoidCallback? onPressed,
      required Color foreground,
      Color? fill,
    }) {
      const size = AppPageHeaderMetrics.buttonSize;
      final highlightInset =
          HeaderFloatingButton.highlightInset + horizontalInset;
      return SizedBox(
        width: size + horizontalInset * 2,
        height: size + inset * 2,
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
                  style: appIconButtonStyle(
                    IconButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: _SearchButtonCircleBorder(highlightInset),
                    ),
                    null,
                    fill == null,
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
          const SizedBox(width: gap / 2),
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
                    : Padding(
                        key: const ValueKey('search_normal_controls'),
                        padding: EdgeInsets.fromLTRB(
                          16 + MediaQuery.paddingOf(context).left,
                          MediaQuery.paddingOf(context).top + 6 - inset,
                          16 + MediaQuery.paddingOf(context).right - horizontalInset,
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
    return AppEntryInkWell(
      key: const ValueKey('app_search_element_summary'),
      onTap: edit,
      borderRadius: BorderRadius.circular(19),
      child: HorizontalEdgeFadeScroll(
        builder: (controller) => ListView(
          controller: controller,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 10),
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
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            12,
                            4,
                            8,
                            4,
                          ),
                          labelPadding: EdgeInsets.zero,
                          deleteIcon: const MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: Icon(Icons.clear_rounded, size: 16),
                          ),
                          shape: const StadiumBorder(),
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
                          visualDensity: VisualDensity.compact,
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = accentColor ?? cs.primary;
    return SizedBox(
      key: const ValueKey<String>('app_search_field_shell'),
      height: AppPageHeaderMetrics.contentHeight,
      child: ListenableBuilder(
        listenable: focusNode,
        builder: (context, child) => DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(
            shape: StadiumBorder(
              side: focusNode.hasFocus
                  ? BorderSide(color: accent, width: 2)
                  : BorderSide.none,
            ),
          ),
          child: child,
        ),
        child: _SearchFloatingCapsule(
          radius: AppRadius.pill,
          child:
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
                  style: theme.textTheme.bodyMedium?.copyWith(fontSize: 14),
                  decoration: InputDecoration(
                    filled: false,
                    fillColor: Colors.transparent,
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      color: cs.onSurfaceVariant,
                      size: 20,
                    ),
                    prefixIconConstraints: const BoxConstraints.tightFor(
                      width: 38,
                      height: 38,
                    ),
                    hintText: hintText,
                    suffixIcon: suffixIcon,
                    hintStyle: theme.textTheme.bodyMedium?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontSize: 14,
                    ),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.only(right: 10),
                  ),
                ),
              ),
        ),
      ),
    );
  }
}

class _SearchButtonCircleBorder extends CircleBorder {
  const _SearchButtonCircleBorder(this.inset);

  final double inset;

  Rect _insetRect(Rect rect) {
    final radius = (rect.shortestSide / 2 - inset).clamp(0.0, double.infinity);
    return Rect.fromCircle(center: rect.center, radius: radius);
  }

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      super.getOuterPath(_insetRect(rect), textDirection: textDirection);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      super.getInnerPath(_insetRect(rect), textDirection: textDirection);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) =>
      super.paint(canvas, _insetRect(rect), textDirection: textDirection);
}
