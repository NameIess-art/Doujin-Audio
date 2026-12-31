import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import 'app_buttons.dart';
import 'top_page_header.dart' show AppLoadingTitle;
import 'app_entry_ink_well.dart';
import 'app_search_filters.dart';
import 'unified_popup_menu.dart';
import 'voice_actor_label.dart';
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
    this.voiceAvatars,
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
  final VoiceAvatarCatalog? voiceAvatars;
  final VoidCallback? onClear;
  final String clearLabel;
  final List<UnifiedMenuEntry<VoidCallback>> Function(String)? buildItemMenu;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = accentColor ?? cs.primary;
    final mediaPadding = MediaQuery.paddingOf(context);
    return SliverPadding(
      // Fixed-extent chip rows already include _rowGap beneath the last row.
      padding: EdgeInsets.fromLTRB(
        16 + mediaPadding.left,
        0,
        16 + mediaPadding.right,
        items.isEmpty ? 24 : 24 - _AppElementChipSliverState._rowGap,
      ),
      sliver: AppElementChipSliver(
        items: items,
        isSelected: isSelected,
        onToggle: onToggle,
        buildItemMenu: buildItemMenu,
        accentColor: accent,
        maxItems: maxExpandedItems,
        leadingWidth: voiceAvatars == null
            ? 0
            : VoiceActorLabel.chipSize + VoiceActorLabel.gap,
        labelBuilder: voiceAvatars == null
            ? null
            : (name, text) => VoiceActorLabel(
                name: name,
                size: VoiceActorLabel.chipSize,
                catalog: voiceAvatars,
                child: text,
              ),
        collapsedRows: 3,
        headerBuilder: (context, canExpand, expanded, toggle) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.only(
                bottom:
                    theme.platform == TargetPlatform.android &&
                        (onClear != null || canExpand)
                    ? 0
                    : AppSpacing.xs,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 32),
                child: Row(
                  children: [
                    Expanded(
                      child: AppLoadingTitle(
                        loading: isLoading,
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _searchSectionTitleStyle(theme, color: accent),
                        ),
                      ),
                    ),
                    if (onClear != null) ...[
                      _headerButton(
                        context,
                        Icons.delete_outline_rounded,
                        clearLabel,
                        items.isEmpty ? null : onClear,
                        accent,
                      ),
                      if (canExpand) const SizedBox(width: 4),
                    ],
                    if (canExpand)
                      _headerButton(
                        context,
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
            if (errorText != null || (!isLoading && items.isEmpty))
              Padding(
                padding: EdgeInsets.only(bottom: items.isEmpty ? 0 : 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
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
                              style: appCompactTextButtonStyle(
                                platform: theme.platform,
                              ),
                              onPressed: onRetry,
                              child: Text(retryLabel),
                            ),
                        ],
                      )
                    else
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
    BuildContext context,
    IconData icon,
    String tooltip,
    VoidCallback? onPressed,
    Color accent,
  ) {
    final isWindows = Theme.of(context).platform == TargetPlatform.windows;
    return IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      style: appCompactIconButtonStyle(
        size: isWindows
            ? AppControlMetrics.chipMinHeight
            : AppControlMetrics.rowIconButtonTouchSize,
        foregroundColor: accent,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(icon),
    );
  }
}

TextStyle? _searchSectionTitleStyle(ThemeData theme, {Color? color}) => theme
    .textTheme
    .titleSmall
    ?.copyWith(
      fontSize: 16,
      fontWeight: theme.platform == TargetPlatform.windows
          ? FontWeight.w600
          : FontWeight.w700,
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
    this.leadingWidth = 0,
    this.labelBuilder,
    this.buildItemMenu,
  }) : assert(maxItems == null || maxItems > 0),
       assert(collapsedRows == null || collapsedRows > 0);

  final double leadingWidth;
  final Widget Function(String item, Text label)? labelBuilder;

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
  static const _measurementTimeBudgetUs = 2500;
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
  double _leadingWidth = 0;
  TextStyle? _layoutStyle;
  TextScaler? _layoutScaler;
  TextDirection? _layoutDirection;
  Locale? _layoutLocale;
  TextPainter? _textPainter;
  double _chipHeight = 28.0;
  bool _layoutComplete = false;
  bool _measurementScheduled = false;
  late final String _measurementCommitKey =
      'app_element_chip_sliver_${identityHashCode(this)}';
  final _rowsKey = GlobalKey();

  @override
  void dispose() {
    _cancelMeasurement();
    _textPainter?.dispose();
    _textPainter = null;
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
        _ensureRows(
          _itemCount,
          maxNewItems: _measurementBatchSize,
          maxMicroseconds: _measurementTimeBudgetUs,
        );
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
        _leadingWidth == widget.leadingWidth &&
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
    final textGeometryChanged =
        _textPainter == null ||
        _layoutStyle != style ||
        _layoutScaler != scaler ||
        _layoutDirection != direction ||
        _layoutLocale != locale;
    if (textGeometryChanged) {
      _widths.clear();
      _textPainter?.dispose();
      final painter = TextPainter(
        textDirection: direction,
        textScaler: scaler,
        locale: locale,
        maxLines: 1,
      );
      painter.text = TextSpan(text: 'Ag漢あ', style: style);
      painter.layout();
      _chipHeight = math.max(
        AppElementChip._minHeight,
        (painter.height + AppElementChip._verticalPadding).ceilToDouble(),
      );
      _textPainter = painter;
    } else if (!identical(_layoutLabels, widget.labels)) {
      _widths.clear();
    }
    _cancelMeasurement();
    _layoutLabels = widget.labels;
    _layoutWidth = width;
    _leadingWidth = widget.leadingWidth;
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

  void _ensureRows(int count, {int? maxNewItems, int? maxMicroseconds}) {
    if (_layoutComplete || _rows.length >= count) return;
    final width = _layoutWidth!;
    final style = _layoutStyle!;
    final painter = _textPainter!;
    // Match the rendered chip padding, with 2px reserved for its border.
    const horizontalPadding = AppElementChip._paddingWidth + 2;
    final measureUntil = maxNewItems == null
        ? _itemCount
        : _nextItemIndex + maxNewItems;
    final stopwatch = maxMicroseconds == null ? null : (Stopwatch()..start());
    var rowsBuilt = 0;
    while (_rows.length < count &&
        !_layoutComplete &&
        _nextItemIndex <= measureUntil) {
      if (stopwatch != null &&
          rowsBuilt > 0 &&
          stopwatch.elapsedMicroseconds >= maxMicroseconds!) {
        break;
      }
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
          itemWidth = math.min(width, measured + _leadingWidth);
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
      if (row.isNotEmpty) {
        _rows.add(row);
        rowsBuilt++;
      }
      _layoutComplete = _pendingItem == null && _nextItemIndex == _itemCount;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final accent = widget.accentColor ?? cs.primary;
    final labelStyle = DefaultTextStyle.of(context).style.merge(
      ChipTheme.of(context).labelStyle ?? theme.textTheme.labelLarge,
    );
    final chipStyle = _ElementChipStyle.resolve(
      theme: theme,
      colorScheme: cs,
      tokens: tokens,
      accentColor: accent,
      baseLabelStyle: labelStyle,
    );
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
        _layout(width, labelStyle, scaler, direction, locale);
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
        final chipHeight = _chipHeight;
        final rows = SliverFixedExtentList(
          key: _rowsKey,
          itemExtent: chipHeight + _rowGap,
          delegate: _ElementChipSliverDelegate(
            (context, index) {
              if (!expanded && index >= count) return null;
              _ensureRows(index + 1);
              if (index >= _rows.length) return null;
              final rowItems = _rows[index];
              return Padding(
                padding: const EdgeInsets.only(bottom: _rowGap),
                child: _ChipRowBackdrop(
                  child: Material(
                    type: MaterialType.transparency,
                    child: Row(
                      spacing: _gap,
                      children: [
                        for (final item in rowItems)
                          _chip(item, width, accent, chipStyle, chipHeight),
                      ],
                    ),
                  ),
                ),
              );
            },
            childCount: expanded ? (_layoutComplete ? _rows.length : null) : count,
            resolveChildCount: () =>
                expanded ? (_layoutComplete ? _rows.length : null) : count,
          ),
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

  Widget _chip(
    String item,
    double maxWidth,
    Color accent,
    _ElementChipStyle chipStyle,
    double chipHeight,
  ) {
    final enabled = widget.isEnabled?.call(item) ?? true;
    final muted = !enabled || (widget.isMuted?.call(item) ?? false);
    final hasItemMenu =
        enabled && !widget.readOnly && widget.buildItemMenu != null;
    final selected = widget.isSelected(item);
    final key = ValueKey(item);
    final chip = AppElementChip._(
      key: hasItemMenu ? null : key,
      label: widget.labels?[item] ?? item,
      labelBuilder: widget.labelBuilder == null
          ? null
          : (text) => widget.labelBuilder!(item, text),
      maxWidth: maxWidth,
      accentColor: accent,
      selected: selected,
      mutedHint: muted ? widget.mutedHint : null,
      muted: muted,
      onPressed: !enabled || widget.readOnly
          ? null
          : () => widget.onToggle(item),
      resolvedStyle: chipStyle,
      fixedHeight: chipHeight,
    );
    if (!hasItemMenu) return chip;
    return UnifiedContextMenuRegion(
      key: key,
      buildEntries: () => widget.buildItemMenu?.call(item) ?? const [],
      shape: RoundedRectangleBorder(borderRadius: chipStyle.borderRadius),
      openOnAndroidLongPress: true,
      skipTraversal: true,
      child: chip,
    );
  }
}

class _ElementChipSliverDelegate extends SliverChildBuilderDelegate {
  _ElementChipSliverDelegate(
    super.builder, {
    super.childCount,
    required int? Function() resolveChildCount,
  }) : _resolveChildCount = resolveChildCount,
       super(addAutomaticKeepAlives: false, addSemanticIndexes: false);

  final int? Function() _resolveChildCount;

  @override
  int? get estimatedChildCount => childCount ?? _resolveChildCount();
}

@immutable
class _ElementChipStyle {
  const _ElementChipStyle({
    required this.borderRadius,
    required this.unselectedFill,
    required this.selectedFill,
    required this.mutedFill,
    required this.unselectedBorderColor,
    required this.unselectedBorderWidth,
    required this.selectedBorderColor,
    required this.selectedBorderWidth,
    required this.unselectedTextStyle,
    required this.selectedTextStyle,
    required this.mutedTextStyle,
  });

  factory _ElementChipStyle.resolve({
    required ThemeData theme,
    required ColorScheme colorScheme,
    required AppDesignTokens tokens,
    required Color accentColor,
    required TextStyle baseLabelStyle,
  }) {
    final isDark = theme.brightness == Brightness.dark;
    final needsUnselectedBorder = tokens.highContrast || tokens.pureBlack;
    return _ElementChipStyle(
      borderRadius: BorderRadius.circular(tokens.radiusSmall),
      unselectedFill: appChipUnselectedFill(colorScheme),
      selectedFill: appChipSelectedFill(colorScheme, accentColor: accentColor),
      mutedFill: colorScheme.surfaceContainerHighest,
      unselectedBorderColor: needsUnselectedBorder
          ? appOverlayBorderColor(colorScheme, tokens)
          : Colors.transparent,
      unselectedBorderWidth: needsUnselectedBorder ? 0.8 : 0.0,
      selectedBorderColor: accentColor.withValues(
        alpha: tokens.highContrast ? 0.85 : (isDark ? 0.48 : 0.36),
      ),
      selectedBorderWidth: 0.8,
      unselectedTextStyle: baseLabelStyle.copyWith(
        color: colorScheme.onSurfaceVariant,
      ),
      selectedTextStyle: baseLabelStyle.copyWith(color: accentColor),
      mutedTextStyle: baseLabelStyle.copyWith(
        color: colorScheme.onSurfaceVariant.withValues(alpha: 0.68),
      ),
    );
  }

  final BorderRadius borderRadius;
  final Color unselectedFill;
  final Color selectedFill;
  final Color mutedFill;
  final Color unselectedBorderColor;
  final double unselectedBorderWidth;
  final Color selectedBorderColor;
  final double selectedBorderWidth;
  final TextStyle unselectedTextStyle;
  final TextStyle selectedTextStyle;
  final TextStyle mutedTextStyle;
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
    this.labelBuilder,
  }) : _resolvedStyle = null,
       _fixedHeight = null;

  const AppElementChip._({
    super.key,
    required this.label,
    required this.maxWidth,
    required this.accentColor,
    required this.selected,
    required this.onPressed,
    this.muted = false,
    this.mutedHint,
    required _ElementChipStyle resolvedStyle,
    required double fixedHeight,
    this.labelBuilder,
  }) : _resolvedStyle = resolvedStyle,
       _fixedHeight = fixedHeight;

  static const _paddingWidth = 24.0;
  static const _verticalPadding = 12.0;
  static const _minHeight = AppControlMetrics.chipMinHeight;
  final String label;
  final double maxWidth;
  final Color accentColor;
  final bool selected;
  final VoidCallback? onPressed;
  final bool muted;
  final String? mutedHint;
  final Widget Function(Text label)? labelBuilder;
  final _ElementChipStyle? _resolvedStyle;
  final double? _fixedHeight;

  @override
  Widget build(BuildContext context) {
    final style = _resolvedStyle ?? _resolveStyle(context);
    final highlighted = selected && !muted;
    final fillColor = muted
        ? style.mutedFill
        : highlighted
        ? style.selectedFill
        : style.unselectedFill;
    final borderColor = highlighted
        ? style.selectedBorderColor
        : style.unselectedBorderColor;
    final borderWidth = highlighted
        ? style.selectedBorderWidth
        : style.unselectedBorderWidth;
    final textStyle = highlighted
        ? style.selectedTextStyle
        : muted
        ? style.mutedTextStyle
        : style.unselectedTextStyle;
    final text = Text(
      label,
      style: textStyle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final chip = _ElementChipSurface(
      fillColor: fillColor,
      borderColor: borderColor,
      borderWidth: borderWidth,
      borderRadius: style.borderRadius,
      selected: selected,
      enabled: onPressed != null,
      child: AppEntryInkWell(
        lightweight: true,
        canRequestFocus: onPressed != null,
        onTap: onPressed,
        borderRadius: style.borderRadius,
        child: _ElementChipContent(
          maxWidth: maxWidth,
          fixedHeight: _fixedHeight,
          child: labelBuilder?.call(text) ?? text,
        ),
      ),
    );
    final hint = mutedHint;
    return hint == null ? chip : Tooltip(message: hint, child: chip);
  }

  static TextStyle _labelStyle(BuildContext context) =>
      DefaultTextStyle.of(context).style.merge(
        ChipTheme.of(context).labelStyle ??
            Theme.of(context).textTheme.labelLarge,
      );

  static int visibleCount(
    BuildContext context,
    Iterable<String> labels, {
    required double width,
    required double spacing,
    required int rows,
    double leadingWidth = 0,
  }) {
    final style = _labelStyle(context);
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    );
    var count = 0;
    var used = 0.0;
    try {
      for (final label in labels) {
        painter.text = TextSpan(text: label, style: style);
        painter.layout();
        final size = math.min(width, painter.width + _paddingWidth + leadingWidth);
        if (used > 0 && used + spacing + size > width) {
          if (--rows == 0) break;
          used = 0;
        }
        used += (used > 0 ? spacing : 0) + size;
        count++;
      }
      return count;
    } finally {
      painter.dispose();
    }
  }

  _ElementChipStyle _resolveStyle(BuildContext context) {
    final theme = Theme.of(context);
    return _ElementChipStyle.resolve(
      theme: theme,
      colorScheme: theme.colorScheme,
      tokens: AppDesignTokens.of(context),
      accentColor: accentColor,
      baseLabelStyle: _labelStyle(context),
    );
  }
}

/// Paints all chip fills and borders in a row behind the row's single
/// transparent [Material], so ink ripples and hover highlights render on top.
class _ChipRowBackdrop extends SingleChildRenderObjectWidget {
  const _ChipRowBackdrop({required super.child});

  @override
  _RenderChipRowBackdrop createRenderObject(BuildContext context) =>
      _RenderChipRowBackdrop();
}

class _RenderChipRowBackdrop extends RenderProxyBox {
  final Set<_RenderElementChipSurface> _chips = <_RenderElementChipSurface>{};

  void _registerChip(_RenderElementChipSurface chip) {
    if (_chips.add(chip)) {
      markNeedsPaint();
    }
  }

  void _unregisterChip(_RenderElementChipSurface chip) {
    if (_chips.remove(chip)) {
      markNeedsPaint();
    }
  }

  Offset? _offsetOfChip(_RenderElementChipSurface chip) {
    var dx = 0.0;
    var dy = 0.0;
    RenderObject? node = chip;
    while (node != null && !identical(node, this)) {
      final parentData = node.parentData;
      if (parentData is BoxParentData) {
        dx += parentData.offset.dx;
        dy += parentData.offset.dy;
      }
      node = node.parent;
    }
    return identical(node, this) ? Offset(dx, dy) : null;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final canvas = context.canvas;
    for (final chip in _chips) {
      if (!chip.attached || !chip.hasSize) continue;
      final chipOffset = _offsetOfChip(chip);
      if (chipOffset != null) {
        chip.paintDecoration(canvas, offset + chipOffset);
      }
    }
    super.paint(context, offset);
  }
}

class _ElementChipSurface extends SingleChildRenderObjectWidget {
  const _ElementChipSurface({
    required this.fillColor,
    required this.borderColor,
    required this.borderWidth,
    required this.borderRadius,
    required this.selected,
    required this.enabled,
    required super.child,
  });

  final Color fillColor;
  final Color borderColor;
  final double borderWidth;
  final BorderRadius borderRadius;
  final bool selected;
  final bool enabled;

  @override
  _RenderElementChipSurface createRenderObject(BuildContext context) =>
      _RenderElementChipSurface(
        fillColor: fillColor,
        borderColor: borderColor,
        borderWidth: borderWidth,
        borderRadius: borderRadius,
        selected: selected,
        enabled: enabled,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderElementChipSurface renderObject,
  ) {
    renderObject.update(
      fillColor: fillColor,
      borderColor: borderColor,
      borderWidth: borderWidth,
      borderRadius: borderRadius,
      selected: selected,
      enabled: enabled,
    );
  }
}

class _RenderElementChipSurface extends RenderProxyBox {
  _RenderElementChipSurface({
    required Color fillColor,
    required Color borderColor,
    required double borderWidth,
    required BorderRadius borderRadius,
    required bool selected,
    required bool enabled,
  }) : _fillColor = fillColor,
       _borderColor = borderColor,
       _borderWidth = borderWidth,
       _borderRadius = borderRadius,
       _selected = selected,
       _enabled = enabled;

  static final Paint _fillPaint = Paint()..style = PaintingStyle.fill;
  static final Paint _borderPaint = Paint()..style = PaintingStyle.stroke;

  Color _fillColor;
  Color _borderColor;
  double _borderWidth;
  BorderRadius _borderRadius;
  bool _selected;
  bool _enabled;
  _RenderChipRowBackdrop? _rowBackdrop;

  void update({
    required Color fillColor,
    required Color borderColor,
    required double borderWidth,
    required BorderRadius borderRadius,
    required bool selected,
    required bool enabled,
  }) {
    final paintChanged =
        _fillColor != fillColor ||
        _borderColor != borderColor ||
        _borderWidth != borderWidth ||
        _borderRadius != borderRadius;
    final semanticsChanged = _selected != selected || _enabled != enabled;
    _fillColor = fillColor;
    _borderColor = borderColor;
    _borderWidth = borderWidth;
    _borderRadius = borderRadius;
    _selected = selected;
    _enabled = enabled;
    if (paintChanged) {
      if (_rowBackdrop != null) {
        _rowBackdrop!.markNeedsPaint();
      } else {
        markNeedsPaint();
      }
    }
    if (semanticsChanged) {
      markNeedsSemanticsUpdate();
    }
  }

  _RenderChipRowBackdrop? _findRowBackdrop() {
    RenderObject? node = parent;
    while (node != null && node is! RenderSliver) {
      if (node is _RenderChipRowBackdrop) return node;
      node = node.parent;
    }
    return null;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _rowBackdrop = _findRowBackdrop();
    _rowBackdrop?._registerChip(this);
  }

  @override
  void detach() {
    _rowBackdrop?._unregisterChip(this);
    _rowBackdrop = null;
    super.detach();
  }

  void paintDecoration(Canvas canvas, Offset offset) {
    final rrect = _borderRadius.toRRect(offset & size);
    if (_fillColor.a > 0) {
      _fillPaint.color = _fillColor;
      canvas.drawRRect(rrect, _fillPaint);
    }
    if (_borderWidth > 0 && _borderColor.a > 0) {
      _borderPaint
        ..color = _borderColor
        ..strokeWidth = _borderWidth;
      canvas.drawRRect(rrect.deflate(_borderWidth / 2), _borderPaint);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_rowBackdrop == null) {
      paintDecoration(context.canvas, offset);
    }
    super.paint(context, offset);
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..isButton = true
      ..isSelected = _selected
      ..isEnabled = _enabled;
  }
}

class _ElementChipContent extends SingleChildRenderObjectWidget {
  const _ElementChipContent({
    required this.maxWidth,
    required this.fixedHeight,
    required super.child,
  });

  final double maxWidth;
  final double? fixedHeight;

  @override
  _RenderElementChipContent createRenderObject(BuildContext context) =>
      _RenderElementChipContent(maxWidth: maxWidth, fixedHeight: fixedHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderElementChipContent renderObject,
  ) {
    renderObject.update(maxWidth: maxWidth, fixedHeight: fixedHeight);
  }
}

class _RenderElementChipContent extends RenderShiftedBox {
  _RenderElementChipContent({
    required double maxWidth,
    required double? fixedHeight,
  }) : _maxWidth = maxWidth,
       _fixedHeight = fixedHeight,
       super(null);

  double _maxWidth;
  double? _fixedHeight;

  void update({required double maxWidth, required double? fixedHeight}) {
    if (_maxWidth == maxWidth && _fixedHeight == fixedHeight) return;
    _maxWidth = maxWidth;
    _fixedHeight = fixedHeight;
    markNeedsLayout();
  }

  BoxConstraints _childConstraints(BoxConstraints constraints) {
    final effectiveMaxWidth = math.min(constraints.maxWidth, _maxWidth);
    final maxChildWidth = math.max(
      0.0,
      effectiveMaxWidth - AppElementChip._paddingWidth,
    );
    final maxChildHeight = _fixedHeight != null
        ? math.max(0.0, _fixedHeight!)
        : math.max(0.0, constraints.maxHeight - AppElementChip._verticalPadding);
    return BoxConstraints(maxWidth: maxChildWidth, maxHeight: maxChildHeight);
  }

  Size _resolveSize(BoxConstraints constraints, Size childSize) {
    final effectiveMaxWidth = math.min(constraints.maxWidth, _maxWidth);
    final width = math.min(
      effectiveMaxWidth,
      childSize.width + AppElementChip._paddingWidth,
    );
    final height =
        _fixedHeight ??
        math.max(
          AppElementChip._minHeight,
          childSize.height + AppElementChip._verticalPadding,
        );
    return constraints.constrain(Size(width, height));
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      math.min(
        _maxWidth,
        (child?.getMinIntrinsicWidth(height) ?? 0) +
            AppElementChip._paddingWidth,
      );

  @override
  double computeMaxIntrinsicWidth(double height) =>
      math.min(
        _maxWidth,
        (child?.getMaxIntrinsicWidth(height) ?? 0) +
            AppElementChip._paddingWidth,
      );

  @override
  double computeMinIntrinsicHeight(double width) =>
      _fixedHeight ??
      math.max(
        AppElementChip._minHeight,
        (child?.getMinIntrinsicHeight(
                  math.max(0.0, width - AppElementChip._paddingWidth),
                ) ??
                0) +
            AppElementChip._verticalPadding,
      );

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _fixedHeight ??
      math.max(
        AppElementChip._minHeight,
        (child?.getMaxIntrinsicHeight(
                  math.max(0.0, width - AppElementChip._paddingWidth),
                ) ??
                0) +
            AppElementChip._verticalPadding,
      );

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final child = this.child;
    if (child == null) return constraints.smallest;
    return _resolveSize(
      constraints,
      child.getDryLayout(_childConstraints(constraints)),
    );
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(_childConstraints(constraints), parentUsesSize: true);
    size = _resolveSize(constraints, child.size);
    final parentData = child.parentData! as BoxParentData;
    final dx = math.min(
      AppElementChip._paddingWidth / 2,
      math.max(0.0, (size.width - child.size.width) / 2),
    );
    final dy = (size.height - child.size.height) / 2;
    parentData.offset = Offset(dx, dy);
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
    this.showListenStatus = true,
  });

  final String draft;
  final bool matchAll;
  final ValueChanged<bool> onSelected;
  final String Function(String) translate;
  final SearchFilters filters;
  final ValueChanged<SearchFilters> onFiltersChanged;
  final bool showListenStatus;

  @override
  State<AppSearchElementTabs> createState() => _AppSearchElementTabsState();
}

class _AppSearchElementTabsState extends State<AppSearchElementTabs> {
  bool _showFilters = false;

  @override
  Widget build(BuildContext context) {
    final elements = parseSearchElements(widget.draft);
    final translate = widget.translate;
    final mediaPadding = MediaQuery.paddingOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16 + mediaPadding.left,
        4,
        16 + mediaPadding.right,
        4,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: AppSpacing.tight,
            runSpacing: AppSpacing.tight,
            children: [
              for (final (all, key, count) in [
                (true, 'search_elements_all', elements?.all.length ?? 0),
                (false, 'search_elements_any', elements?.any.length ?? 0),
              ])
                appNoPointerInkTheme(
                  context: context,
                  androidPressHighlight: true,
                  child: ChoiceChip(
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    label: Text('${translate(key)} $count'),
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
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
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
                            size: AppControlMetrics.chipIconSize,
                            color: filtersSelected
                                ? cs.primary
                                : cs.onSurfaceVariant,
                          ),
                        ],
                      ),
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
          if (elements == null) ...[
            const SizedBox(height: 8),
            Text(
              translate('search_elements_invalid'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          if (_showFilters) ...[
            const SizedBox(height: 8),
            AppSearchFiltersPanel(
              filters: widget.filters,
              showListenStatus: widget.showListenStatus,
              onChanged: widget.onFiltersChanged,
              translate: translate,
              titleStyle: _searchSectionTitleStyle(Theme.of(context)),
            ),
          ],
        ],
      ),
    );
  }
}
