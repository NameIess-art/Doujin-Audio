import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme/app_design_tokens.dart';
import 'app_buttons.dart';
import 'app_entry_ink_well.dart';
import 'app_search_filters.dart';
import 'unified_popup_menu.dart';
import '../media/search_query_utils.dart';
import '../ui/ui_interaction_coordinator.dart';

/// A sliver section that folds by rendered rows, independently of item count.
class AppSearchSuggestionSection extends StatelessWidget {
  const AppSearchSuggestionSection({
    super.key,
    required this.title,
    required this.items,
    required this.isSelected,
    required this.onToggle,
    required this.emptyText,
    required this.expandLabel,
    required this.collapseLabel,
    this.accentColor,
    this.isLoading = false,
    this.errorText,
    this.onRetry,
    this.retryLabel = 'Retry',
    this.maxExpandedItems,
    this.onClear,
    this.clearLabel = 'Clear',
    this.buildItemMenu,
  }) : assert(maxExpandedItems == null || maxExpandedItems > 0);

  final String title;

  /// Replace the list when its contents change so row measurements can be reused.
  final List<String> items;
  final bool Function(String) isSelected;
  final ValueChanged<String> onToggle;
  final String emptyText;
  final String expandLabel;
  final String collapseLabel;
  final Color? accentColor;
  final bool isLoading;
  final String? errorText;
  final VoidCallback? onRetry;
  final String retryLabel;
  final int? maxExpandedItems;
  final VoidCallback? onClear;
  final String clearLabel;
  final List<UnifiedMenuEntry<VoidCallback>> Function(String)? buildItemMenu;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = accentColor ?? cs.primary;
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      sliver: AppElementChipSliver(
        items: items,
        isSelected: isSelected,
        onToggle: onToggle,
        buildItemMenu: buildItemMenu,
        accentColor: accent,
        maxItems: maxExpandedItems,
        collapsedRows: 3,
        headerBuilder: (context, canExpand, expanded, toggle) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 32),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _searchSectionTitleStyle(theme, color: accent),
                      ),
                    ),
                    if (onClear != null) ...[
                      _headerButton(
                        Icons.delete_outline_rounded,
                        clearLabel,
                        items.isEmpty ? null : onClear,
                        accent,
                      ),
                      if (canExpand) const SizedBox(width: 4),
                    ],
                    if (canExpand)
                      _headerButton(
                        expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        expanded ? collapseLabel : expandLabel,
                        toggle,
                        accent,
                      ),
                  ],
                ),
              ),
            ),
            if (isLoading || errorText != null || items.isEmpty)
              Padding(
                padding: EdgeInsets.only(bottom: items.isEmpty ? 0 : 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (isLoading) LinearProgressIndicator(color: accent),
                    if (errorText != null)
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              errorText!,
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                          if (onRetry != null)
                            TextButton(
                              onPressed: onRetry,
                              child: Text(retryLabel),
                            ),
                        ],
                      )
                    else if (!isLoading && items.isEmpty)
                      Text(
                        emptyText,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _headerButton(
    IconData icon,
    String tooltip,
    VoidCallback? onPressed,
    Color accent,
  ) => SizedBox.square(
    // Keep the header compact while giving touch a usable target.
    dimension: 32,
    child: IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      style: appIconButtonStyle(
        IconButton.styleFrom(
          foregroundColor: accent,
          minimumSize: const Size.square(32),
          maximumSize: const Size.square(32),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
      icon: Icon(icon, size: 20),
    ),
  );
}

TextStyle? _searchSectionTitleStyle(ThemeData theme, {Color? color}) => theme
    .textTheme
    .titleSmall
    ?.copyWith(
      fontSize: 16,
      fontWeight: FontWeight.w700,
      color: color ?? theme.colorScheme.primary,
    );

/// Builds compact element rows only as they enter the viewport.
/// Item values are stable keys; labels may differ or be duplicated.
class AppElementChipSliver extends StatefulWidget {
  const AppElementChipSliver({
    super.key,
    required this.items,
    required this.isSelected,
    required this.onToggle,
    this.labels,
    this.isEnabled,
    this.isMuted,
    this.mutedHint,
    this.readOnly = false,
    this.accentColor,
    this.maxItems,
    this.collapsedRows,
    this.headerBuilder,
    this.resolveRowCount = false,
    this.buildItemMenu,
  }) : assert(maxItems == null || maxItems > 0),
       assert(collapsedRows == null || collapsedRows > 0);

  /// Replace lists/maps when contents change to invalidate row layout.
  final List<String> items;
  final Map<String, String>? labels;
  final bool Function(String) isSelected;
  final bool Function(String)? isEnabled;
  final ValueChanged<String> onToggle;
  final List<UnifiedMenuEntry<VoidCallback>> Function(String)? buildItemMenu;
  final bool Function(String)? isMuted;
  final String? mutedHint;
  final bool readOnly;
  final Color? accentColor;
  final int? maxItems;
  final int? collapsedRows;
  final Widget Function(BuildContext, bool, bool, VoidCallback)? headerBuilder;

  /// Completes row measurement in batches so a draggable scrollbar can use
  /// the full range after the visible rows have been laid out.
  final bool resolveRowCount;

  @override
  State<AppElementChipSliver> createState() => _AppElementChipSliverState();
}

class _AppElementChipSliverState extends State<AppElementChipSliver> {
  static const _gap = 8.0;
  static const _rowGap = 8.0;
  static const _measurementBatchSize = 128;
  bool _expanded = false;
  Map<String, String>? _layoutLabels;
  final _widths = <String, double>{};
  List<String>? _layoutItems;
  final List<List<String>> _rows = [];
  int _itemCount = 0;
  int _nextItemIndex = 0;
  (String, double)? _pendingItem;
  int? _layoutLimit;
  double? _layoutWidth;
  TextStyle? _layoutStyle;
  TextScaler? _layoutScaler;
  TextDirection? _layoutDirection;
  Locale? _layoutLocale;
  bool _layoutComplete = false;
  bool _measurementScheduled = false;
  late final String _measurementCommitKey =
      'app_element_chip_sliver_${identityHashCode(this)}';
  final _rowsKey = GlobalKey();

  @override
  void dispose() {
    _cancelMeasurement();
    super.dispose();
  }

  void _cancelMeasurement() {
    _measurementScheduled = false;
    UiInteractionCoordinator.instance.cancelCommit(_measurementCommitKey);
  }

  void _scheduleMeasurement() {
    if (_layoutComplete || _measurementScheduled) return;
    _measurementScheduled = true;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _measurementCommitKey,
      priority: 80,
      commit: () {
        _measurementScheduled = false;
        if (!mounted || _layoutComplete) return;
        // A new search or layout replaces the queue during the next layout.
        _ensureRows(_itemCount, maxNewItems: _measurementBatchSize);
        if (_layoutComplete) {
          setState(() {});
          // A new delegate count alone does not relayout unchanged visible rows.
          _rowsKey.currentContext?.findRenderObject()?.markNeedsLayout();
        } else {
          _scheduleMeasurement();
        }
      },
    );
  }

  void _layout(
    double width,
    TextStyle style,
    TextScaler scaler,
    TextDirection direction,
    Locale? locale,
  ) {
    // Source identity avoids copying or comparing entire local directories when
    // only the selection changes. The limit is applied before any item access.
    final limit = widget.maxItems;
    final itemCount = math.min(
      limit ?? widget.items.length,
      widget.items.length,
    );
    if (_layoutWidth == width &&
        _layoutStyle == style &&
        _layoutScaler == scaler &&
        _layoutDirection == direction &&
        _layoutLocale == locale &&
        identical(_layoutItems, widget.items) &&
        identical(_layoutLabels, widget.labels) &&
        _layoutLimit == limit &&
        _itemCount == itemCount) {
      return;
    }
    if (_layoutStyle != style ||
        _layoutScaler != scaler ||
        _layoutDirection != direction ||
        _layoutLocale != locale ||
        !identical(_layoutLabels, widget.labels)) {
      _widths.clear();
    }
    _cancelMeasurement();
    _layoutLabels = widget.labels;
    _layoutWidth = width;
    _layoutStyle = style;
    _layoutScaler = scaler;
    _layoutDirection = direction;
    _layoutLocale = locale;
    _layoutItems = widget.items;
    _layoutLimit = limit;
    _itemCount = itemCount;
    _nextItemIndex = 0;
    _pendingItem = null;
    _rows.clear();
    _layoutComplete = itemCount == 0;
    _ensureRows(widget.collapsedRows ?? 1);
  }

  void _ensureRows(int count, {int? maxNewItems}) {
    if (_layoutComplete || _rows.length >= count) return;
    final width = _layoutWidth!;
    final style = _layoutStyle!;
    final scaler = _layoutScaler!;
    // Match the rendered chip padding, with 2px reserved for its border.
    const horizontalPadding = AppElementChip._paddingWidth + 2;
    final painter = TextPainter(
      textDirection: _layoutDirection!,
      textScaler: scaler,
      locale: _layoutLocale,
      maxLines: 1,
    );
    final measureUntil = maxNewItems == null
        ? _itemCount
        : _nextItemIndex + maxNewItems;
    while (_rows.length < count &&
        !_layoutComplete &&
        _nextItemIndex <= measureUntil) {
      final row = <String>[];
      var used = 0.0;
      while (_pendingItem != null || _nextItemIndex < _itemCount) {
        final String item;
        final double itemWidth;
        if (_pendingItem case final pending?) {
          (item, itemWidth) = pending;
          _pendingItem = null;
        } else {
          item = _layoutItems![_nextItemIndex++];
          final measured = _widths.putIfAbsent(item, () {
            painter.text = TextSpan(
              text: _layoutLabels?[item] ?? item,
              style: style,
            );
            painter.layout();
            return painter.width.ceilToDouble() + horizontalPadding;
          });
          itemWidth = math.min(width, measured);
        }
        if (row.isNotEmpty && used + _gap + itemWidth > width) {
          // Keep the lookahead so expansion and scrolling measure each item
          // once, rather than measuring the entire directory on expansion.
          _pendingItem = (item, itemWidth);
          break;
        }
        if (row.isNotEmpty) used += _gap;
        row.add(item);
        used += itemWidth;
      }
      if (row.isNotEmpty) _rows.add(row);
      _layoutComplete = _pendingItem == null && _nextItemIndex == _itemCount;
    }
    painter.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = widget.accentColor ?? cs.primary;
    final style =
        ChipTheme.of(context).labelStyle ?? theme.textTheme.labelLarge!;
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    double? builtWidth;
    Widget? builtSliver;
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.crossAxisExtent;
        // Scroll constraints change every frame without rebuilding this State.
        // Reuse this build's sliver while crossAxisExtent stays constant so
        // visible rows are not rebuilt on every scroll tick, while any widget
        // or state rebuild creates a fresh closure with empty locals.
        if (builtSliver != null && builtWidth == width) return builtSliver!;
        builtWidth = width;
        _layout(width, style, scaler, direction, locale);
        final collapsedRows = widget.collapsedRows;
        final expanded = collapsedRows == null || _expanded;
        if (expanded && widget.resolveRowCount) {
          _scheduleMeasurement();
        } else {
          _cancelMeasurement();
        }
        final canExpand =
            collapsedRows != null &&
            (!_layoutComplete || _rows.length > collapsedRows);
        final count = expanded
            ? _rows.length
            : math.min(collapsedRows, _rows.length);
        final rows = SliverList.builder(
          key: _rowsKey,
          itemCount: expanded ? (_layoutComplete ? _rows.length : null) : count,
          itemBuilder: (context, index) {
            _ensureRows(index + 1);
            if (index >= _rows.length) return null;
            final hasNext = expanded
                ? !_layoutComplete || index + 1 < _rows.length
                : index + 1 < count;
            return Padding(
              padding: EdgeInsets.only(bottom: hasNext ? _rowGap : 0),
              child: Row(
                children: [
                  for (var i = 0; i < _rows[index].length; i++) ...[
                    if (i > 0) const SizedBox(width: _gap),
                    _chip(_rows[index][i], width, accent),
                  ],
                ],
              ),
            );
          },
        );
        final header = widget.headerBuilder;
        return builtSliver = header == null
            ? rows
            : SliverMainAxisGroup(
                slivers: [
                  SliverToBoxAdapter(
                    child: Builder(
                      builder: (context) => header(
                        context,
                        canExpand,
                        expanded,
                        () => setState(() => _expanded = !_expanded),
                      ),
                    ),
                  ),
                  rows,
                ],
              );
      },
    );
  }

  Widget _chip(String item, double maxWidth, Color accent) {
    final enabled = widget.isEnabled?.call(item) ?? true;
    final muted = !enabled || (widget.isMuted?.call(item) ?? false);
    final hasItemMenu = enabled && !widget.readOnly && widget.buildItemMenu != null;
    final selected = widget.isSelected(item);
    final key = ValueKey(item);
    final chip = AppElementChip(
      key: hasItemMenu ? null : key,
      label: widget.labels?[item] ?? item,
      maxWidth: maxWidth,
      accentColor: accent,
      selected: selected,
      mutedHint: muted ? widget.mutedHint : null,
      muted: muted,
      onPressed: !enabled || widget.readOnly
          ? null
          : () => widget.onToggle(item),
    );
    if (!hasItemMenu) return chip;
    return UnifiedContextMenuRegion(
      key: key,
      buildEntries: () => widget.buildItemMenu?.call(item) ?? const [],
      shape: const RoundedRectangleBorder(borderRadius: AppElementChip._radius),
      openOnAndroidLongPress: true,
      skipTraversal: true,
      child: chip,
    );
  }
}

/// The directories only need a label and a tap target. A full Material
/// InputChip allocates selection, avatar, delete and enable animations per item.
class AppElementChip extends StatelessWidget {
  const AppElementChip({
    super.key,
    required this.label,
    required this.maxWidth,
    required this.accentColor,
    required this.selected,
    required this.onPressed,
    this.muted = false,
    this.mutedHint,
  });

  static const _paddingWidth = 16.0;
  static const _radius = BorderRadius.all(Radius.circular(8));
  final String label;
  final double maxWidth;
  final Color accentColor;
  final bool selected;
  final VoidCallback? onPressed;
  final bool muted;
  final String? mutedHint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final highlighted = selected && !muted;
    final borderRadius = BorderRadius.circular(tokens.radiusSmall);
    final side = highlighted
        ? BorderSide(
            color: accentColor.withValues(
              alpha: tokens.highContrast ? 0.85 : (isDark ? 0.48 : 0.36),
            ),
            width: 0.8,
          )
        : tokens.highContrast
        ? BorderSide(
            color: cs.outlineVariant.withValues(
              alpha: tokens.standardBorderAlpha,
            ),
            width: 0.8,
          )
        : BorderSide.none;
    final shape = RoundedRectangleBorder(
      borderRadius: borderRadius,
      side: side,
    );
    final chip = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, minHeight: 28),
      child: Semantics(
        button: true,
        selected: selected,
        enabled: onPressed != null,
        child: Material(
          color: muted
              ? cs.surfaceContainerHighest
              : highlighted
              ? accentColor.withValues(alpha: .16)
              : appChipUnselectedFill(cs),
          shape: shape,
          child: AppEntryInkWell(
            onTap: onPressed,
            borderRadius: borderRadius,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: _paddingWidth / 2,
                vertical: 6,
              ),
              child: Align(
                widthFactor: 1,
                heightFactor: 1,
                child: Text(
                  label,
                  style:
                      (ChipTheme.of(context).labelStyle ??
                              theme.textTheme.labelLarge)
                          ?.copyWith(
                            color: highlighted
                                ? accentColor
                                : muted
                                ? cs.onSurfaceVariant.withValues(alpha: 0.68)
                                : cs.onSurfaceVariant,
                          ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final hint = mutedHint;
    return hint == null ? chip : Tooltip(message: hint, child: chip);
  }
}

class AppSearchElementTabs extends StatefulWidget {
  const AppSearchElementTabs({
    super.key,
    required this.draft,
    required this.matchAll,
    required this.onSelected,
    required this.translate,
    required this.filters,
    required this.onFiltersChanged,
  });

  final String draft;
  final bool matchAll;
  final ValueChanged<bool> onSelected;
  final String Function(String) translate;
  final SearchFilters filters;
  final ValueChanged<SearchFilters> onFiltersChanged;

  @override
  State<AppSearchElementTabs> createState() => _AppSearchElementTabsState();
}

class _AppSearchElementTabsState extends State<AppSearchElementTabs> {
  bool _showFilters = false;

  @override
  Widget build(BuildContext context) {
    final elements = parseSearchElements(widget.draft);
    final translate = widget.translate;
    const chipPadding = EdgeInsets.all(8);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            children: [
              for (final (all, key, count) in [
                (true, 'search_elements_all', elements?.all.length ?? 0),
                (false, 'search_elements_any', elements?.any.length ?? 0),
              ])
                appNoPointerInkTheme(
                  context: context,
                  androidPressHighlight: true,
                  child: ChoiceChip(
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    label: Text('${translate(key)} $count'),
                    padding: chipPadding,
                    labelPadding: EdgeInsets.zero,
                    showCheckmark: false,
                    selected: widget.matchAll == all,
                    onSelected: (_) => widget.onSelected(all),
                  ),
                ),
              appNoPointerInkTheme(
                context: context,
                androidPressHighlight: true,
                child: Builder(
                  builder: (context) {
                    final cs = Theme.of(context).colorScheme;
                    final filtersSelected =
                        _showFilters || widget.filters != emptySearchFilters;
                    return FilterChip(
                      key: const ValueKey('search_other_filters'),
                      label: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(translate('search_other_filters')),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            _showFilters
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            size: 14,
                            color: filtersSelected
                                ? cs.primary
                                : cs.onSurfaceVariant,
                          ),
                        ],
                      ),
                      padding: chipPadding,
                      labelPadding: EdgeInsets.zero,
                      selected: filtersSelected,
                      showCheckmark: false,
                      mouseCursor: WidgetStateMouseCursor.clickable,
                      onSelected: (_) =>
                          setState(() => _showFilters = !_showFilters),
                    );
                  },
                ),
              ),
            ],
          ),
          if (elements == null)
            Text(
              translate('search_elements_invalid'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (_showFilters)
            AppSearchFiltersPanel(
              filters: widget.filters,
              onChanged: widget.onFiltersChanged,
              translate: translate,
              titleStyle: _searchSectionTitleStyle(Theme.of(context)),
            ),
        ],
      ),
    );
  }
}
