import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_tap_highlight.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import 'library_providers.dart';

typedef WorkWebsite = ({String label, Uri? uri});

Uri? workDlsiteUri(String? rjCode, {String? sourceUrl}) {
  if (rjCode == null) return null;
  final source = sourceUrl == null ? null : Uri.tryParse(sourceUrl);
  if (source != null &&
      source.scheme == 'https' &&
      source.host == 'www.dlsite.com' &&
      source.path.endsWith('/$rjCode.html')) {
    return source;
  }
  return Uri.https('www.dlsite.com', '/maniax/work/=/product_id/$rjCode.html');
}

Future<void> openWorkWebsite(BuildContext context, Uri uri) async {
  final i18n = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(appLanguageProviderInstanceProvider);
  try {
    if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
  } on Exception {
    // Both a rejected launch and a platform error use the same feedback.
  }
  if (context.mounted) {
    showAppSnackBar(
      context,
      i18n.tr('operation_failed_retry'),
      tone: AppFeedbackTone.destructive,
    );
  }
}

/// Describes one action in [WorkDetailActionBar] so Windows can keep a uniform
/// font size, hide secondary labels first, and overflow into a More menu when
/// the detail pane narrows.
class WorkDetailBarAction {
  const WorkDetailBarAction({
    required this.label,
    required this.icon,
    required this.builder,
    this.secondary = false,
    this.dropdown = false,
    this.enabled = true,
    this.onOverflowSelected,
  });

  final String label;
  final IconData icon;
  final Widget Function(BuildContext context, {required bool showLabel})
  builder;
  final bool secondary;
  final bool dropdown;
  final bool enabled;
  final FutureOr<void> Function(BuildContext anchorContext)? onOverflowSelected;
}

class WorkDetailActionBar extends StatelessWidget {
  const WorkDetailActionBar({
    super.key,
    this.actions = const [],
    this.items = const [],
  });

  final List<Widget> actions;
  final List<WorkDetailBarAction> items;

  static const double _windowsFontSize = 13.0;
  static const double _windowsMoreWidth = 42.0;

  double _measureActionWidth(
    BuildContext context,
    WorkDetailBarAction item, {
    required bool showLabel,
  }) {
    if (!showLabel) {
      return item.dropdown ? 44.0 : 38.0;
    }
    final defaultStyle = DefaultTextStyle.of(context).style;
    final labelStyle = defaultStyle.copyWith(
      fontSize: _windowsFontSize,
      fontWeight: FontWeight.w600,
    );
    final textWidth = TextPainter.computeWidth(
      text: TextSpan(text: item.label, style: labelStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    );
    return 16.0 + 17.0 + 4.0 + textWidth + (item.dropdown ? 14.0 : 0.0);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isWindows = theme.platform == TargetPlatform.windows;
    final borderColor = cs.outlineVariant.withValues(
      alpha: tokens.standardBorderAlpha,
    );

    Widget wrapSurface(Widget child) => Material(
      clipBehavior: Clip.antiAlias,
      color: isDark ? cs.surfaceContainerHigh : cs.surfaceContainerLow,
      elevation: 1,
      shadowColor: cs.shadow.withValues(alpha: isDark ? 0.36 : 0.16),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusControl),
        side: BorderSide(color: borderColor),
      ),
      child: SizedBox(width: double.infinity, child: child),
    );

    Widget buildDividedRow(List<Widget> cells) => Table(
      defaultColumnWidth: _ActionColumnWidth(cells.length),
      defaultVerticalAlignment: TableCellVerticalAlignment.intrinsicHeight,
      children: [
        TableRow(
          children: [
            for (var index = 0; index < cells.length; index++)
              Stack(
                fit: StackFit.passthrough,
                children: [
                  cells[index],
                  if (index < cells.length - 1)
                    PositionedDirectional(
                      end: 0,
                      top: 0,
                      bottom: 0,
                      child: IgnorePointer(
                        child: VerticalDivider(
                          width: 1,
                          thickness: 1,
                          indent: 8,
                          endIndent: 8,
                          color: borderColor,
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ],
    );

    if (!isWindows || items.isEmpty) {
      final resolved = actions.isNotEmpty
          ? actions
          : [for (final item in items) item.builder(context, showLabel: true)];
      return wrapSurface(buildDividedRow(resolved));
    }

    return wrapSurface(
      LayoutBuilder(
        builder: (context, constraints) {
          final maxWidth = constraints.hasBoundedWidth
              ? constraints.maxWidth
              : double.infinity;
          final fullWidths = [
            for (final item in items)
              _measureActionWidth(context, item, showLabel: true),
          ];
          final iconWidths = [
            for (final item in items)
              _measureActionWidth(context, item, showLabel: false),
          ];

          double sumWidths(List<double> widths) =>
              widths.fold(0.0, (sum, value) => sum + value) +
              math.max(0, widths.length - 1);

          // Tier 1: All labels fit at uniform font size.
          if (sumWidths(fullWidths) <= maxWidth) {
            return _buildWindowsRow(
              context,
              borderColor: borderColor,
              entries: [
                for (var i = 0; i < items.length; i++)
                  (
                    widget: items[i].builder(context, showLabel: true),
                    flex: fullWidths[i],
                    fixedWidth: null,
                  ),
              ],
            );
          }

          // Tier 2: Hide secondary labels first, keep primary labels visible.
          final tier2Widths = [
            for (var i = 0; i < items.length; i++)
              items[i].secondary ? iconWidths[i] : fullWidths[i],
          ];
          if (sumWidths(tier2Widths) <= maxWidth) {
            return _buildWindowsRow(
              context,
              borderColor: borderColor,
              entries: [
                for (var i = 0; i < items.length; i++)
                  (
                    widget: items[i].builder(
                      context,
                      showLabel: !items[i].secondary,
                    ),
                    flex: items[i].secondary ? 0.0 : fullWidths[i],
                    fixedWidth: items[i].secondary ? iconWidths[i] : null,
                  ),
              ],
            );
          }

          // Tier 3: Overflow secondary items into a More menu from right to left.
          final visibleIndices = <int>[for (var i = 0; i < items.length; i++) i];
          final overflowIndices = <int>[];
          bool primaryLabelsVisible = true;

          double currentRequiredWidth() {
            var total = overflowIndices.isNotEmpty ? _windowsMoreWidth : 0.0;
            for (final idx in visibleIndices) {
              final showLabel = !items[idx].secondary && primaryLabelsVisible;
              total += showLabel ? fullWidths[idx] : iconWidths[idx];
            }
            final cellCount =
                visibleIndices.length + (overflowIndices.isNotEmpty ? 1 : 0);
            return total + math.max(0, cellCount - 1);
          }

          for (var i = items.length - 1; i >= 0; i--) {
            if (currentRequiredWidth() <= maxWidth) break;
            if (!items[i].secondary) continue;
            visibleIndices.remove(i);
            overflowIndices.insert(0, i);
          }
          if (currentRequiredWidth() > maxWidth) {
            primaryLabelsVisible = false;
          }
          for (var i = visibleIndices.length - 1; i >= 0; i--) {
            if (currentRequiredWidth() <= maxWidth) break;
            final removed = visibleIndices.removeAt(i);
            overflowIndices.insert(0, removed);
          }

          final entries =
              <({Widget widget, double flex, double? fixedWidth})>[
                for (final idx in visibleIndices)
                  () {
                    final showLabel =
                        !items[idx].secondary && primaryLabelsVisible;
                    return (
                      widget: items[idx].builder(context, showLabel: showLabel),
                      flex: showLabel ? fullWidths[idx] : iconWidths[idx],
                      fixedWidth: showLabel ? null : iconWidths[idx],
                    );
                  }(),
                if (overflowIndices.isNotEmpty)
                  (
                    widget: _WorkDetailOverflowMenuButton(
                      items: [for (final idx in overflowIndices) items[idx]],
                    ),
                    flex: _windowsMoreWidth,
                    fixedWidth: _windowsMoreWidth,
                  ),
              ];
          return _buildWindowsRow(
            context,
            borderColor: borderColor,
            entries: entries,
          );
        },
      ),
    );
  }

  Widget _buildWindowsRow(
    BuildContext context, {
    required Color borderColor,
    required List<({Widget widget, double flex, double? fixedWidth})> entries,
  }) {
    final hasFlex = entries.any((e) => e.fixedWidth == null);
    final rowHeight = math.max(
      42.0,
      MediaQuery.textScalerOf(context).scale(_windowsFontSize) * 1.4 + 16.0,
    );
    return SizedBox(
      height: rowHeight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var index = 0; index < entries.length; index++) ...[
            if (index > 0)
              VerticalDivider(
                width: 1,
                thickness: 1,
                indent: 8,
                endIndent: 8,
                color: borderColor,
              ),
            if (entries[index].fixedWidth != null && hasFlex)
              SizedBox(
                width: entries[index].fixedWidth,
                child: entries[index].widget,
              )
            else
              Expanded(
                flex: math.max(1, (entries[index].flex * 10).round()),
                child: entries[index].widget,
              ),
          ],
        ],
      ),
    );
  }
}

class _WorkDetailOverflowMenuButton extends StatelessWidget {
  const _WorkDetailOverflowMenuButton({required this.items});

  final List<WorkDetailBarAction> items;

  @override
  Widget build(BuildContext context) {
    final moreTooltip = MaterialLocalizations.of(context).moreButtonTooltip;
    return Builder(
      builder: (anchorContext) => UnifiedPopupMenuButton<WorkDetailBarAction>(
        tooltip: moreTooltip,
        openBelow: true,
        entries: [
          for (final item in items)
            UnifiedMenuEntry<WorkDetailBarAction>.action(
              value: item,
              icon: item.icon,
              label: item.label,
              enabled: item.enabled && item.onOverflowSelected != null,
            ),
        ],
        onSelected: (item) {
          if (!anchorContext.mounted) return;
          final callback = item.onOverflowSelected;
          if (callback != null) unawaited(Future.value(callback(anchorContext)));
        },
        triggerBuilder: (context, onPressed) => WorkDetailActionButton(
          key: const ValueKey('work_detail_more_actions'),
          label: moreTooltip,
          icon: Icons.more_horiz_rounded,
          showLabel: false,
          onPressed: onPressed,
        ),
      ),
    );
  }
}

class _ActionColumnWidth extends IntrinsicColumnWidth {
  const _ActionColumnWidth(this.columnCount);

  final int columnCount;

  @override
  double minIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) {
    // Keep short labels intact and let wider buttons absorb a tight layout.
    return math.min(
      containerWidth / columnCount,
      maxIntrinsicWidth(cells, containerWidth),
    );
  }
}

class WorkDetailActionButton extends StatelessWidget {
  const WorkDetailActionButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.dropdown = false,
    this.emphasized = false,
    this.showLabel = true,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool dropdown;
  final bool emphasized;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isWindows = theme.platform == TargetPlatform.windows;
    final disabledColor = colors.onSurface.withValues(alpha: 0.38);
    final iconColor = onPressed == null ? disabledColor : colors.primary;
    final foreground = emphasized ? colors.primary : colors.onSurface;
    final background = emphasized && onPressed != null
        ? colors.primary.withValues(alpha: isDark ? 0.18 : 0.12)
        : Colors.transparent;
    final showFeedback = ModalRoute.isCurrentOf(context) != false;
    final style = TextButton.styleFrom(
      backgroundColor: background,
      foregroundColor: foreground,
      disabledForegroundColor: disabledColor,
      overlayColor: colors.primary,
      minimumSize: const Size(0, 42),
      padding: EdgeInsets.symmetric(
        horizontal: showLabel ? 6 : 4,
        vertical: 6,
      ),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: const RoundedRectangleBorder(),
    );
    final overlay = style.overlayColor;
    final labelText = Text(
      label,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: isWindows ? WorkDetailActionBar._windowsFontSize : null,
        fontWeight: emphasized ? FontWeight.w600 : null,
      ),
    );
    final button = TextButton(
      onPressed: onPressed,
      style: style.copyWith(
        // Derive hover from the current pointer state so a covered route cannot
        // resume an old hover fade. The press fill clears on tap confirmation.
        animationDuration: Duration.zero,
        side: isWindows
            ? WidgetStateProperty.resolveWith(
                (states) =>
                    showFeedback &&
                        states.contains(WidgetState.focused) &&
                        !states.contains(WidgetState.disabled)
                    ? BorderSide(color: colors.primary, width: 2)
                    : BorderSide.none,
              )
            : null,
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (showFeedback && states.contains(WidgetState.hovered)) {
            final tint = overlay?.resolve(const {WidgetState.hovered});
            if (tint != null) return Color.alphaBlend(tint, background);
          }
          return background;
        }),
        splashFactory: showFeedback
            ? AppTapHighlightFactory(
                animateRipple: false,
                dismissOnConfirm: true,
                fixedColor: overlay?.resolve(const {WidgetState.pressed}),
              )
            : NoSplash.splashFactory,
        overlayColor: WidgetStateProperty.resolveWith(
          (states) => showFeedback &&
                  states.contains(WidgetState.focused) &&
                  !states.contains(WidgetState.pressed)
              ? (isWindows
                    ? Colors.transparent
                    : overlay?.resolve(const {WidgetState.focused}))
              : Colors.transparent,
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 17,
            color: iconColor,
            semanticLabel: showLabel ? null : label,
          ),
          if (showLabel) ...[
            const SizedBox(width: 4),
            Flexible(
              child: isWindows
                  ? labelText
                  : FittedBox(fit: BoxFit.scaleDown, child: labelText),
            ),
          ],
          if (dropdown)
            Icon(Icons.arrow_drop_down, size: 14, color: iconColor),
        ],
      ),
    );
    if (showLabel) return button;
    return Tooltip(message: label, excludeFromSemantics: true, child: button);
  }
}

Future<void> showWorkDetailActionMenuPopup<T>({
  required BuildContext anchorContext,
  required UnifiedMenuEntry<VoidCallback> Function(T) itemBuilder,
  List<T> initialItems = const [],
  Future<List<T>> Function()? loadItems,
  required String emptyLabel,
}) async {
  final i18n = ProviderScope.containerOf(
    anchorContext,
    listen: false,
  ).read(appLanguageProviderInstanceProvider);
  final overlayState = Overlay.of(anchorContext);
  List<T> loaded = const [];
  var hasError = false;
  if (loadItems != null) {
    try {
      loaded = await loadItems();
    } catch (_) {
      hasError = true;
    }
  }
  if (!anchorContext.mounted || !overlayState.mounted) return;
  final entries = <UnifiedMenuEntry<VoidCallback>>[
    ...initialItems.map(itemBuilder),
    if (loadItems != null) ...[
      if (hasError)
        UnifiedMenuEntry.action(
          value: null,
          enabled: false,
          label: i18n.tr('operation_failed_retry'),
        )
      else if (loaded.isEmpty)
        UnifiedMenuEntry.action(
          value: null,
          enabled: false,
          label: emptyLabel,
        )
      else
        ...loaded.map(itemBuilder),
    ],
  ];
  final box = anchorContext.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) return;
  final overlay = overlayState.context.findRenderObject() as RenderBox?;
  if (overlay == null || !overlay.hasSize) return;
  final rect = Rect.fromPoints(
    box.localToGlobal(Offset.zero, ancestor: overlay),
    box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
  );
  final selected = await showDockAwareMenu<VoidCallback>(
    context: anchorContext,
    position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
    entries: entries,
  );
  selected?.call();
}

class WorkDetailActionMenu<T> extends StatefulWidget {
  const WorkDetailActionMenu({
    super.key,
    required this.label,
    required this.icon,
    required this.triggerKey,
    required this.itemBuilder,
    this.initialItems = const [],
    this.loadItems,
    required this.emptyLabel,
    this.enabled = true,
    this.showLabel = true,
  });

  final String label;
  final IconData icon;
  final Key triggerKey;
  final UnifiedMenuEntry<VoidCallback> Function(T) itemBuilder;
  final List<T> initialItems;
  final Future<List<T>> Function()? loadItems;
  final String emptyLabel;
  final bool enabled;
  final bool showLabel;

  @override
  State<WorkDetailActionMenu<T>> createState() =>
      _WorkDetailActionMenuState<T>();
}

class _WorkDetailActionMenuState<T> extends State<WorkDetailActionMenu<T>> {
  AsyncSnapshot<List<T>> _items = const AsyncSnapshot.nothing();

  Future<void> _load() async {
    final load = widget.loadItems;
    if (load == null) return;
    setState(() => _items = const AsyncSnapshot.waiting());
    try {
      final items = await load();
      if (!mounted) return;
      setState(
        () => _items = AsyncSnapshot.withData(ConnectionState.done, items),
      );
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _items = AsyncSnapshot.withError(ConnectionState.done, error, stack);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    return UnifiedPopupMenuButton<VoidCallback>(
      tooltip: widget.label,
      enabled: widget.enabled,
      openBelow: true,
      keepOpenValue: _load,
      onSelected: (action) => action(),
      onOpened: () {
        if (_items.connectionState == ConnectionState.none) _load();
      },
      entries: [
        ...widget.initialItems.map(widget.itemBuilder),
        if (widget.loadItems != null) ...[
          if (_items.hasError)
            UnifiedMenuEntry.action(
              value: _load,
              icon: Icons.refresh_rounded,
              label: i18n.tr('retry'),
            )
          else if (_items.connectionState != ConnectionState.done)
            UnifiedMenuEntry.action(
              value: null,
              enabled: false,
              label: i18n.tr('work_detail_menu_loading'),
            )
          else if (_items.data!.isEmpty)
            UnifiedMenuEntry.action(
              value: null,
              enabled: false,
              label: widget.emptyLabel,
            )
          else
            ..._items.data!.map(widget.itemBuilder),
        ],
      ],
      triggerBuilder: (context, onPressed) => WorkDetailActionButton(
        key: widget.triggerKey,
        label: widget.label,
        icon: widget.icon,
        dropdown: true,
        showLabel: widget.showLabel,
        onPressed: onPressed,
      ),
    );
  }
}

Future<void> openLocalContainingFolder(
  BuildContext context,
  WidgetRef ref,
  String targetPath,
) async {
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  final opened = await ref
      .read(libraryFacadeProvider)
      .openContainingFolder(targetPath);
  if (!opened && context.mounted) {
    showAppSnackBar(
      context,
      i18n.tr('operation_failed_retry'),
      tone: AppFeedbackTone.destructive,
    );
  }
}
