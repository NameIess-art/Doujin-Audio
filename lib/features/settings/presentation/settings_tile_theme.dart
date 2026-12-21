import 'package:flutter/material.dart';

import '../../../app/theme/app_design_tokens.dart';

class SettingsTileTheme extends StatelessWidget {
  const SettingsTileTheme({super.key, required this.child})
    : _titleFontSize = titleFontSize,
      _subtitleFontSize = 13,
      _titleFontWeight = null,
      _subtitleFontWeight = null;

  const SettingsTileTheme.categories({super.key, required this.child})
    : _titleFontSize = 18,
      _subtitleFontSize = 14,
      _titleFontWeight = FontWeight.bold,
      _subtitleFontWeight = FontWeight.normal;

  static const double minTileHeight = 64;
  static const double titleFontSize = 16;
  static const double leadingWidth = 40;
  static const double iconSize = 30;

  final Widget child;
  final double _titleFontSize;
  final double _subtitleFontSize;
  final FontWeight? _titleFontWeight;
  final FontWeight? _subtitleFontWeight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = AppDesignTokens.of(context);
    final isWindows = theme.platform == TargetPlatform.windows;
    final highContrast =
        tokens.highContrast || MediaQuery.highContrastOf(context);
    final effectiveTitleWeight = _titleFontWeight == null
        ? null
        : (isWindows ? FontWeight.w600 : _titleFontWeight);
    final titleTextStyle = theme.textTheme.titleMedium?.copyWith(
      fontSize: _titleFontSize,
      fontWeight: effectiveTitleWeight,
    );
    final subtitleColor = highContrast
        ? theme.colorScheme.onSurfaceVariant
        : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.80);
    final subtitleTextStyle = theme.textTheme.bodyMedium?.copyWith(
      fontSize: _subtitleFontSize,
      fontWeight: _subtitleFontWeight,
      color: subtitleColor,
    );

    return Theme(
      data: theme.copyWith(
        textTheme: theme.textTheme.copyWith(titleMedium: titleTextStyle),
      ),
      child: ListTileTheme.merge(
        visualDensity: const VisualDensity(horizontal: -1),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        minTileHeight: minTileHeight,
        iconColor: theme.colorScheme.primary,
        // Keep minVerticalPadding low so Flutter's two-line ListTile compact
        // path does not bypass minTileHeight and shrink 64dp tiles to 56dp.
        minVerticalPadding: 2,
        titleTextStyle: titleTextStyle,
        subtitleTextStyle: subtitleTextStyle,
        titleAlignment: ListTileTitleAlignment.center,
        child: child,
      ),
    );
  }
}
