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

class WorkDetailActionBar extends StatelessWidget {
  const WorkDetailActionBar({super.key, required this.actions});

  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final borderColor = cs.outlineVariant.withValues(
      alpha: tokens.standardBorderAlpha,
    );
    return Material(
      clipBehavior: Clip.antiAlias,
      color: isDark ? cs.surfaceContainerHigh : cs.surfaceContainerLow,
      elevation: 1,
      shadowColor: cs.shadow.withValues(alpha: isDark ? 0.36 : 0.16),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusControl),
        side: BorderSide(color: borderColor),
      ),
      child: SizedBox(
        width: double.infinity,
        child: Table(
          defaultColumnWidth: _ActionColumnWidth(actions.length),
          defaultVerticalAlignment:
              TableCellVerticalAlignment.intrinsicHeight,
          children: [
            TableRow(
              children: [
                for (var index = 0; index < actions.length; index++)
                  Stack(
                    fit: StackFit.passthrough,
                    children: [
                      actions[index],
                      if (index < actions.length - 1)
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
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool dropdown;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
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
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: const RoundedRectangleBorder(),
    );
    final overlay = style.overlayColor;
    return TextButton(
      onPressed: onPressed,
      style: style.copyWith(
        // Derive hover from the current pointer state so a covered route cannot
        // resume an old hover fade. The press fill clears on tap confirmation.
        animationDuration: Duration.zero,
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
              ? overlay?.resolve(const {WidgetState.focused})
              : Colors.transparent,
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 17, color: iconColor),
          const SizedBox(width: 4),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: emphasized
                    ? const TextStyle(fontWeight: FontWeight.w600)
                    : null,
              ),
            ),
          ),
          if (dropdown)
            Icon(Icons.arrow_drop_down, size: 14, color: iconColor),
        ],
      ),
    );
  }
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
  });

  final String label;
  final IconData icon;
  final Key triggerKey;
  final UnifiedMenuEntry<VoidCallback> Function(T) itemBuilder;
  final List<T> initialItems;
  final Future<List<T>> Function()? loadItems;
  final String emptyLabel;
  final bool enabled;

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
