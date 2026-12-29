import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_tap_highlight.dart';
import '../../../core/widgets/interaction_effects.dart';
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
  return Uri.https(
    'www.dlsite.com',
    '/${AudioDetail.dlsiteSite(rjCode)}/work/=/product_id/$rjCode.html',
  );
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

/// Describes one action in [WorkDetailActionBar] so the bar can keep a uniform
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

  static const double _fontSize = 13.0;
  static const double _moreWidth = 42.0;

  double _measureActionWidth(
    BuildContext context,
    WorkDetailBarAction item, {
    required bool showLabel,
  }) {
    if (!showLabel) {
      return item.dropdown ? 44.0 : 36.0;
    }
    final defaultStyle = DefaultTextStyle.of(context).style;
    final labelStyle = defaultStyle.copyWith(
      fontSize: _fontSize,
      fontWeight: FontWeight.w600,
    );
    final textWidth = TextPainter.computeWidth(
      text: TextSpan(text: item.label, style: labelStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    );
    final horizontalPadding = item.dropdown
        ? AppSpacing.xs + AppSpacing.xxs
        : AppSpacing.xs * 2;
    return horizontalPadding +
        17.0 +
        AppSpacing.xxs +
        textWidth +
        (item.dropdown ? 14.0 : 0.0);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final borderColor = appOverlayBorderColor(cs, tokens);

    Widget wrapSurface(Widget child, {bool expandWidth = false}) => Material(
      clipBehavior: Clip.antiAlias,
      color: isDark ? cs.surfaceContainerHigh : cs.surfaceContainerLow,
      elevation: 1,
      shadowColor: cs.shadow.withValues(alpha: isDark ? 0.36 : 0.16),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusControl),
        side: BorderSide(color: borderColor),
      ),
      child: expandWidth ? SizedBox(width: double.infinity, child: child) : child,
    );

    if (items.isEmpty) {
      if (actions.isEmpty) return const SizedBox.shrink();
      return wrapSurface(
        _buildActionRow(
          context,
          borderColor: borderColor,
          shrinkWrap: false,
          entries: [
            for (final action in actions)
              (widget: action, flex: 1.0, fixedWidth: null),
          ],
        ),
        expandWidth: true,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : double.infinity;
        final canShrinkWrap = !constraints.hasTightWidth;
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
          return wrapSurface(
            _buildActionRow(
              context,
              borderColor: borderColor,
              shrinkWrap: canShrinkWrap,
              entries: [
                for (var i = 0; i < items.length; i++)
                  (
                    widget: items[i].builder(context, showLabel: true),
                    flex: fullWidths[i],
                    fixedWidth: null,
                  ),
              ],
            ),
            expandWidth: !canShrinkWrap,
          );
        }

        // Tier 2: Hide secondary labels first, keep primary labels visible.
        final tier2Widths = [
          for (var i = 0; i < items.length; i++)
            items[i].secondary ? iconWidths[i] : fullWidths[i],
        ];
        if (sumWidths(tier2Widths) <= maxWidth) {
          return wrapSurface(
            _buildActionRow(
              context,
              borderColor: borderColor,
              shrinkWrap: canShrinkWrap,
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
            ),
            expandWidth: !canShrinkWrap,
          );
        }

        // Keep each mobile action directly reachable when all icons fit.
        if (theme.platform != TargetPlatform.windows &&
            sumWidths(iconWidths) <= maxWidth) {
          return wrapSurface(
            _buildActionRow(
              context,
              borderColor: borderColor,
              shrinkWrap: canShrinkWrap,
              entries: [
                for (var i = 0; i < items.length; i++)
                  (
                    widget: items[i].builder(context, showLabel: false),
                    flex: iconWidths[i],
                    fixedWidth: canShrinkWrap ? iconWidths[i] : null,
                  ),
              ],
            ),
            expandWidth: !canShrinkWrap,
          );
        }

        // Overflow secondary items into a More menu from right to left.
        final visibleIndices = <int>[
          for (var i = 0; i < items.length; i++) i,
        ];
        final overflowIndices = <int>[];
        bool primaryLabelsVisible = true;

        double currentRequiredWidth() {
          var total = overflowIndices.isNotEmpty ? _moreWidth : 0.0;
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

        final fitsMaxWidth = currentRequiredWidth() <= maxWidth;
        final useShrinkWrap = canShrinkWrap && fitsMaxWidth;
        final entries = <({Widget widget, double flex, double? fixedWidth})>[
          for (final idx in visibleIndices)
            () {
              final showLabel = !items[idx].secondary && primaryLabelsVisible;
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
              flex: _moreWidth,
              fixedWidth: _moreWidth,
            ),
        ];
        return wrapSurface(
          _buildActionRow(
            context,
            borderColor: borderColor,
            shrinkWrap: useShrinkWrap,
            entries: entries,
          ),
          expandWidth: !useShrinkWrap,
        );
      },
    );
  }

  Widget _buildActionRow(
    BuildContext context, {
    required Color borderColor,
    required bool shrinkWrap,
    required List<({Widget widget, double flex, double? fixedWidth})> entries,
  }) {
    final hasFlex = entries.any((e) => e.fixedWidth == null);
    final rowHeight = math.max(
      42.0,
      MediaQuery.textScalerOf(context).scale(_fontSize) * 1.4 + 16.0,
    );
    return SizedBox(
      height: rowHeight,
      child: Row(
        mainAxisSize: shrinkWrap ? MainAxisSize.min : MainAxisSize.max,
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
            if (entries[index].fixedWidth != null && (shrinkWrap || hasFlex))
              SizedBox(
                width: entries[index].fixedWidth,
                child: entries[index].widget,
              )
            else if (shrinkWrap)
              entries[index].widget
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

class _WorkDetailOverflowMenuButton extends StatefulWidget {
  const _WorkDetailOverflowMenuButton({required this.items});

  final List<WorkDetailBarAction> items;

  @override
  State<_WorkDetailOverflowMenuButton> createState() =>
      _WorkDetailOverflowMenuButtonState();
}

class _WorkDetailOverflowMenuButtonState
    extends State<_WorkDetailOverflowMenuButton> {
  bool _loading = false;

  Future<void> _runSelected(
    BuildContext anchorContext,
    WorkDetailBarAction item,
  ) async {
    final callback = item.onOverflowSelected;
    if (callback == null || _loading) return;
    final result = callback(anchorContext);
    if (result is! Future<void>) return;
    setState(() => _loading = true);
    try {
      await result;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final moreTooltip = MaterialLocalizations.of(context).moreButtonTooltip;
    return Builder(
      builder: (anchorContext) => UnifiedPopupMenuButton<WorkDetailBarAction>(
        tooltip: moreTooltip,
        enabled: !_loading,
        openBelow: true,
        entries: [
          for (final item in widget.items)
            UnifiedMenuEntry<WorkDetailBarAction>.action(
              value: item,
              icon: item.icon,
              label: item.label,
              enabled: item.enabled && item.onOverflowSelected != null,
            ),
        ],
        onSelected: (item) {
          if (!anchorContext.mounted) return;
          unawaited(_runSelected(anchorContext, item));
        },
        triggerBuilder: (context, onPressed) => WorkDetailActionButton(
          key: const ValueKey('work_detail_more_actions'),
          label: moreTooltip,
          icon: Icons.more_horiz_rounded,
          showLabel: false,
          loading: _loading,
          onPressed: _loading ? null : onPressed,
        ),
      ),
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
    this.loading = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool dropdown;
  final bool emphasized;
  final bool showLabel;
  final bool loading;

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
    final visible = TickerMode.valuesOf(context).enabled;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final hoverTint = appHoverTint(colors);
    final pressTint = appPressedTint(colors);
    final style = appCompactTextButtonStyle(
      minHeight: AppControlMetrics.expandedButtonHeight,
      padding: dropdown
          ? const EdgeInsets.fromLTRB(
              AppSpacing.xs,
              AppSpacing.xs,
              AppSpacing.xxs,
              AppSpacing.xs,
            )
          : const EdgeInsets.symmetric(
              horizontal: AppSpacing.xs,
              vertical: AppSpacing.xs,
            ),
      foregroundColor: foreground,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      showPointerFeedback: false,
    );
    final labelText = Text(
      label,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: WorkDetailActionBar._fontSize,
        fontWeight: emphasized ? FontWeight.w600 : null,
      ),
    );
    final button = TextButton(
      onPressed: onPressed,
      style: style.copyWith(
        shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? disabledColor
              : foreground,
        ),
        animationDuration: !visible || reduceMotion || !isWindows
            ? Duration.zero
            : AppInteractionEffects.of(
                context,
              ).buttonDuration(AppButtonFeedbackKind.surface, pressed: false),
        side: isWindows
            ? WidgetStateProperty.resolveWith(
                (states) =>
                    visible &&
                        states.contains(WidgetState.focused) &&
                        !states.contains(WidgetState.disabled)
                    ? BorderSide(color: colors.primary, width: 2)
                    : BorderSide.none,
              )
            : null,
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (visible && states.contains(WidgetState.hovered)) {
            return Color.alphaBlend(hoverTint, background);
          }
          return background;
        }),
        splashFactory: AppTapHighlightFactory(
          showQuickTap: true,
          animateRipple: false,
          fixedColor: pressTint,
        ),
        overlayColor: WidgetStateProperty.resolveWith(
          (states) => visible &&
                  states.contains(WidgetState.focused) &&
                  !states.contains(WidgetState.pressed)
              ? (isWindows
                    ? Colors.transparent
                    : colors.primary.withValues(alpha: 0.1))
              : Colors.transparent,
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (loading)
            SizedBox.square(
              dimension: 15,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.primary,
              ),
            )
          else
            Icon(
              icon,
              size: 17,
              color: iconColor,
              semanticLabel: showLabel ? null : label,
            ),
          if (showLabel) ...[
            const SizedBox(width: 4),
            Flexible(child: labelText),
          ],
          if (dropdown)
            Icon(Icons.arrow_drop_down_rounded, size: 14, color: iconColor),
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
