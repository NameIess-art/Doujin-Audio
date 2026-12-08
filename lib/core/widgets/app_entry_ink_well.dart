import 'package:flutter/material.dart';

import 'app_buttons.dart';
import 'app_tap_highlight.dart';

/// Reports descendant [AppEntryInkWell] hover state to an enclosing surface
/// (such as a context menu region) so layered highlights never double-stack.
class AppEntryHoverScope extends InheritedWidget {
  const AppEntryHoverScope({
    super.key,
    required this.onHoverChanged,
    required super.child,
  });

  final void Function(Object token, bool hovered) onHoverChanged;

  static void Function(Object token, bool hovered)? maybeOf(
    BuildContext context,
  ) => context
      .getInheritedWidgetOfExactType<AppEntryHoverScope>()
      ?.onHoverChanged;

  @override
  bool updateShouldNotify(AppEntryHoverScope oldWidget) =>
      onHoverChanged != oldWidget.onHoverChanged;
}

/// Entry touch/click ripple with ticker-mute cleanup so covered pages do not
/// retain unfinished release ink when popped back into view.
class AppEntryInkWell extends InkWell {
  const AppEntryInkWell({
    super.key,
    super.splashColor,
    super.hoverColor,
    super.mouseCursor = WidgetStateMouseCursor.clickable,
    super.autofocus,
    super.onTap,
    super.onLongPress,
    super.borderRadius,
    super.customBorder,
    super.canRequestFocus,
    super.excludeFromSemantics,
    super.child,
    this.excludeMarkedRegions = false,
  });

  final bool excludeMarkedRegions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final animate = !MediaQuery.disableAnimationsOf(context);
    final resolvedHoverColor = hoverColor ?? appHoverTint(theme.colorScheme);
    final hoverObserver = AppEntryHoverScope.maybeOf(context);
    final tracksHover =
        hoverObserver != null &&
        (onTap != null || onLongPress != null) &&
        resolvedHoverColor.a > 0;

    Widget buildInkWell(ValueChanged<bool>? onHover) => InkWell(
      mouseCursor: mouseCursor,
      splashFactory: excludeMarkedRegions
          ? AppTapHighlightFactory.forEntry(theme.platform, animate: animate)
          : AppTapHighlightFactory.forPlatform(
              theme.platform,
              animate: animate,
            ),
      highlightColor: Colors.transparent,
      hoverDuration: Duration.zero,
      splashColor: splashColor ?? appPressedTint(theme.colorScheme),
      hoverColor: resolvedHoverColor,
      autofocus: autofocus,
      enableFeedback: false,
      onTap: onTap,
      onLongPress: onLongPress,
      onHover: onHover,
      borderRadius: borderRadius,
      customBorder: customBorder,
      canRequestFocus: canRequestFocus,
      excludeFromSemantics: excludeFromSemantics,
      child: child,
    );

    if (!tracksHover) return buildInkWell(null);
    return _AppEntryHoverReporter(
      onHoverChanged: hoverObserver,
      builder: buildInkWell,
    );
  }

  static final Expando<ThemeData> _animatedEntryThemes = Expando<ThemeData>();
  static final Expando<ThemeData> _staticEntryThemes = Expando<ThemeData>();

  /// Applies entry feedback to Material controls that own their ink response.
  static ThemeData entryTheme(BuildContext context) {
    final theme = Theme.of(context);
    final animate = !MediaQuery.disableAnimationsOf(context);
    final cache = animate ? _animatedEntryThemes : _staticEntryThemes;
    final cached = cache[theme];
    if (cached != null) return cached;
    final resolved = theme.copyWith(
      splashFactory: AppTapHighlightFactory.forPlatform(
        theme.platform,
        animate: animate,
      ),
      splashColor: appPressedTint(theme.colorScheme),
      hoverColor: appHoverTint(theme.colorScheme),
      highlightColor: Colors.transparent,
    );
    cache[theme] = resolved;
    cache[resolved] = resolved;
    return resolved;
  }
}

class _AppEntryHoverReporter extends StatefulWidget {
  const _AppEntryHoverReporter({
    required this.onHoverChanged,
    required this.builder,
  });

  final void Function(Object token, bool hovered) onHoverChanged;
  final Widget Function(ValueChanged<bool> onHover) builder;

  @override
  State<_AppEntryHoverReporter> createState() => _AppEntryHoverReporterState();
}

class _AppEntryHoverReporterState extends State<_AppEntryHoverReporter> {
  final Object _token = Object();
  bool _hovered = false;

  void _handleHover(bool hovered) {
    if (_hovered == hovered) return;
    _hovered = hovered;
    widget.onHoverChanged(_token, hovered);
  }

  @override
  void didUpdateWidget(covariant _AppEntryHoverReporter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onHoverChanged != widget.onHoverChanged && _hovered) {
      oldWidget.onHoverChanged(_token, false);
      widget.onHoverChanged(_token, true);
    }
  }

  @override
  void dispose() {
    if (_hovered) {
      _hovered = false;
      widget.onHoverChanged(_token, false);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_handleHover);
}
