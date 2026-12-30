import 'package:flutter/material.dart';

import 'app_design_tokens.dart';

Color landscapeNavigationBackground(ColorScheme colors) {
  if (colors.brightness == Brightness.dark) {
    // Pure black keeps a true-black chrome rather than inverting lighter than
    // the canvas; non-black dark themes step one level deeper than content.
    return colors.surfaceContainerLowest;
  }
  return colors.surfaceContainerLow;
}

/// Persistent controls and transient toasts use a tinted surface over content.
Color appFloatingChromeColor(ColorScheme colors) =>
    colors.brightness == Brightness.dark
        ? colors.surfaceBright
        : colors.surfaceContainerHigh;

/// Docked surface color for classic rectangular title and bottom bars.
Color appClassicBarSurfaceColor(ColorScheme colors, AppDesignTokens tokens) {
  if (colors.brightness == Brightness.dark) {
    return tokens.pureBlack ? Colors.black : colors.surface;
  }
  return colors.surface;
}

/// Hairline divider color for classic rectangular title and bottom bars.
Color appClassicBarBorderColor(ColorScheme colors, AppDesignTokens tokens) {
  if (tokens.highContrast) {
    return colors.outlineVariant.withValues(alpha: tokens.standardBorderAlpha);
  }
  return colors.outlineVariant.withValues(
    alpha: colors.brightness == Brightness.dark
        ? (tokens.pureBlack ? 0.34 : 0.24)
        : 0.36,
  );
}

/// Modal dialogs and menus use the brightest elevated surface.
Color appFloatingSurfaceColor(ColorScheme colors) {
  if (colors.brightness == Brightness.dark) {
    return colors.surfaceBright;
  }
  return colors.surfaceContainerLowest;
}

/// Unified border color for cards, shells, and floating overlays.
Color appOverlayBorderColor(
  ColorScheme colors,
  AppDesignTokens tokens, {
  bool elevated = false,
}) {
  if (colors.brightness == Brightness.dark) {
    final base = elevated
        ? Color.alphaBlend(
            Colors.white.withValues(alpha: 0.08),
            colors.outlineVariant,
          )
        : colors.outlineVariant;
    final alpha = tokens.highContrast
        ? tokens.standardBorderAlpha
        : elevated
        ? (tokens.pureBlack ? 0.36 : 0.30)
        : tokens.standardBorderAlpha;
    return base.withValues(alpha: alpha);
  }
  final alpha = tokens.highContrast
      ? tokens.standardBorderAlpha
      : elevated
      ? 0.34
      : tokens.standardBorderAlpha;
  return colors.outlineVariant.withValues(alpha: alpha);
}

/// Canonical blur sigma tiers shared across glass surfaces and modal backdrops.
abstract final class AppGlassBlur {
  static const double subtle = 4.0;
  static const double modal = 8.0;
  static const double menu = 10.0;
  static const double chrome = 16.0;
}

/// Canonical Windows keyboard focus ring border side for buttons and entries.
BorderSide appFocusBorderSide(
  ColorScheme colors,
  TargetPlatform platform, {
  Color? accent,
}) => platform == TargetPlatform.windows
    ? BorderSide(color: accent ?? colors.primary, width: 2.0)
    : BorderSide.none;

/// Focused outline for text/search inputs across both Android and Windows.
BorderSide appInputFocusBorderSide(
  ColorScheme colors,
  TargetPlatform platform, {
  Color? accent,
}) => BorderSide(
  color: accent ?? colors.primary,
  width: platform == TargetPlatform.windows ? 2.0 : 1.5,
);

/// Unified shadow recipes across elevated surfaces so overlays, menus,
/// tooltips, and cards share one elevation hierarchy.
abstract final class AppElevationShadows {
  static List<BoxShadow> tooltip(ColorScheme colors) => [
    BoxShadow(
      color: colors.shadow.withValues(alpha: 0.14),
      blurRadius: 12,
      offset: const Offset(0, 4),
    ),
  ];

  static List<BoxShadow> menu(ColorScheme colors) => [
    BoxShadow(
      color: colors.shadow.withValues(alpha: 0.22),
      blurRadius: 24,
      offset: const Offset(0, 12),
    ),
    BoxShadow(
      color: colors.shadow.withValues(alpha: 0.08),
      blurRadius: 6,
      offset: const Offset(0, 2),
    ),
  ];

  static List<BoxShadow> overlay(ColorScheme colors) => [
    BoxShadow(
      color: colors.shadow.withValues(alpha: 0.24),
      blurRadius: 38,
      offset: const Offset(0, 22),
    ),
    BoxShadow(
      color: colors.shadow.withValues(alpha: 0.08),
      blurRadius: 14,
      offset: const Offset(0, 6),
    ),
  ];
}

/// Shared two-layer shadow for centered dialogs, edit panels, and modal overlays.
List<BoxShadow> appOverlayBoxShadows(ColorScheme colors) =>
    AppElevationShadows.overlay(colors);

TooltipThemeData appTooltipTheme({
  required TooltipThemeData base,
  required ColorScheme colorScheme,
  required TextTheme textTheme,
  required AppDesignTokens tokens,
  required TargetPlatform platform,
}) {
  if (platform != TargetPlatform.windows) return base;
  return base.copyWith(
    decoration: BoxDecoration(
      color: appFloatingSurfaceColor(colorScheme),
      borderRadius: BorderRadius.circular(tokens.radiusSmall),
      border: Border.all(
        color: appOverlayBorderColor(colorScheme, tokens, elevated: true),
      ),
      boxShadow: AppElevationShadows.tooltip(colorScheme),
    ),
    textStyle: (base.textStyle ?? textTheme.labelMedium)?.copyWith(
      color: colorScheme.onSurface,
    ),
    padding: EdgeInsets.symmetric(
      horizontal: tokens.spaceSm,
      vertical: tokens.spaceXs,
    ),
  );
}

/// Shared Material 3 switch theme that keeps selected hover/focus/pressed
/// thumbs clearly distinct from the [ColorScheme.primary] track across
/// [DynamicSchemeVariant.fidelity] palettes, where [ColorScheme.primaryContainer]
/// tracks the seed color closely and can otherwise blend into the track.
SwitchThemeData appSwitchTheme(ColorScheme scheme) => SwitchThemeData(
  mouseCursor: WidgetStateMouseCursor.clickable,
  thumbColor: WidgetStateProperty.resolveWith((states) {
    if (states.contains(WidgetState.disabled) ||
        !states.contains(WidgetState.selected)) {
      return null;
    }
    if (states.contains(WidgetState.pressed) ||
        states.contains(WidgetState.hovered) ||
        states.contains(WidgetState.focused)) {
      return Color.alphaBlend(
        scheme.primary.withValues(alpha: 0.12),
        scheme.onPrimary,
      );
    }
    return scheme.onPrimary;
  }),
  // Switches belong to interactive option rows, which paint their own
  // hover shape. Avoid a second circular highlight around the thumb.
  overlayColor: WidgetStateProperty.resolveWith(
    (states) =>
        states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.pressed)
        ? Colors.transparent
        : null,
  ),
);

class AppSpacing {
  AppSpacing._();

  static const double micro = AppDesignTokens.defaultSpaceMicro;
  static const double xxs = AppDesignTokens.defaultSpaceXxs;
  static const double tight = AppDesignTokens.defaultSpaceTight;
  static const double xs = AppDesignTokens.defaultSpaceXs;
  static const double sm = AppDesignTokens.defaultSpaceSm;
  static const double md = AppDesignTokens.defaultSpaceMd;
  static const double lg = AppDesignTokens.defaultSpaceLg;
  static const double xl = AppDesignTokens.defaultSpaceXl;
  static const double xxl = AppDesignTokens.defaultSpaceXxl;

  static const EdgeInsets edgeInsetsAllMd = EdgeInsets.all(md);
}

/// Canonical control geometry shared across buttons, chips, options, and menus
/// so every interactive hit area keeps balanced inner/outer proportions and
/// optical centering across Android and Windows.
abstract final class AppControlMetrics {
  static const EdgeInsets pillPadding = EdgeInsets.symmetric(
    horizontal: 16,
    vertical: 10,
  );
  static const EdgeInsets expandedPillPadding = EdgeInsets.symmetric(
    horizontal: 20,
    vertical: 10,
  );
  static const EdgeInsets textButtonPadding = EdgeInsets.symmetric(
    horizontal: 14,
    vertical: 8,
  );
  static const EdgeInsets compactTextButtonPadding = EdgeInsets.symmetric(
    horizontal: 12,
    vertical: 8,
  );
  static const EdgeInsets chipPadding = EdgeInsets.symmetric(
    horizontal: 12,
    vertical: 6,
  );
  static const EdgeInsets pillChipPadding = EdgeInsets.symmetric(
    horizontal: 12,
    vertical: 6,
  );
  static const EdgeInsets segmentedButtonPadding = EdgeInsets.symmetric(
    horizontal: 14,
    vertical: 8,
  );
  static const EdgeInsets modalTilePadding = EdgeInsets.symmetric(
    horizontal: 12,
  );
  static const double modalTileMinVerticalPadding = 6;
  static double modalTileMinHeight(TargetPlatform platform) =>
      platform == TargetPlatform.windows ? 46 : 48;
  static MaterialTapTargetSize compactTapTargetSize(TargetPlatform platform) =>
      platform == TargetPlatform.windows
          ? MaterialTapTargetSize.shrinkWrap
          : MaterialTapTargetSize.padded;
  static const EdgeInsets cardInsetPadding = EdgeInsets.all(AppSpacing.tight);
  static const EdgeInsets cardContentPadding = EdgeInsets.all(AppSpacing.sm);
  static const double sectionGap = AppSpacing.sm;
  static const double dialogContentInset = AppSpacing.md;
  static const double dialogSectionGap = AppSpacing.sm;

  static const double expandedButtonHeight = 44;
  static const double buttonHeight = 40;
  static const double buttonMinWidth = 64;
  static const double compactButtonHeight = 36;
  static const double chipMinHeight = 32;
  static const double compactIconButtonSize = 36;
  static const double rowIconButtonSize = 40;
  static const double rowIconButtonTouchSize = 44;
  static const double standardIconSize = 20;
  static const double buttonIconSize = 18;
  static const double chipIconSize = 16;
  static const double menuOuterInset = 6;
}

class AppRadius {
  AppRadius._();

  static const double micro = AppDesignTokens.defaultRadiusMicro;
  static const double compact = AppDesignTokens.defaultRadiusCompact;
  static const double small = AppDesignTokens.defaultRadiusSmall;
  static const double medium = AppDesignTokens.defaultRadiusControl;
  static const double card = AppDesignTokens.defaultRadiusCard;
  static const double section = AppDesignTokens.defaultRadiusSection;
  static const double dialog = AppDesignTokens.defaultRadiusOverlay;
  static const double pill = AppDesignTokens.defaultRadiusCapsule;

  static const BorderRadius borderMicro = BorderRadius.all(
    Radius.circular(micro),
  );
  static const BorderRadius borderCompact = BorderRadius.all(
    Radius.circular(compact),
  );
  static const BorderRadius borderSmall = BorderRadius.all(
    Radius.circular(small),
  );
  static const BorderRadius borderMedium = BorderRadius.all(
    Radius.circular(medium),
  );
  static const BorderRadius borderCard = BorderRadius.all(
    Radius.circular(card),
  );
  static const BorderRadius borderSection = BorderRadius.all(
    Radius.circular(section),
  );
  static const BorderRadius borderDialog = BorderRadius.all(
    Radius.circular(dialog),
  );
  static const BorderRadius borderCapsule = BorderRadius.all(
    Radius.circular(pill),
  );
}

abstract final class AppPageHeaderMetrics {
  static const double buttonSize = 38;
  static const double buttonSpacing = 6;
  static const double titleIconSize = 22;
  static const double contentHeight = buttonSize;
  static const double rowSpacing = 6;
  static const double secondRowOffset = contentHeight + rowSpacing;
  static const double expandedContentHeight = secondRowOffset + contentHeight;
  static const double classicPrimaryRowHeightWindows = 42;
  static const double classicPrimaryRowHeightMobile = 44;
  static const double classicBottomRowHeight = 36;
  static const double classicDividerThickness = 1;
  static const double classicButtonSizeWindows = 34;
  static const double classicButtonSizeMobile = 36;
  static const double classicButtonSpacing = 2;
  static const EdgeInsets padding = EdgeInsets.fromLTRB(
    AppSpacing.sm,
    6,
    AppSpacing.sm,
    0,
  );
  static const EdgeInsets mainTabPadding = EdgeInsets.fromLTRB(
    AppSpacing.sm,
    6,
    AppSpacing.sm,
    0,
  );
  static const double firstContentSpacing = AppSpacing.xs;
  static const double toolbarHeight = 62;
  static const double expandedToolbarHeight = 88;

  static double classicPrimaryRowHeightFor(TargetPlatform platform) =>
      platform == TargetPlatform.windows
      ? classicPrimaryRowHeightWindows
      : classicPrimaryRowHeightMobile;

  static double classicButtonSizeFor(TargetPlatform platform) =>
      platform == TargetPlatform.windows
      ? classicButtonSizeWindows
      : classicButtonSizeMobile;

  static double headerHeight(
    BuildContext context, {
    double? contentHeight,
    double additionalHeight = 0,
  }) {
    final tokens = AppDesignTokens.of(context);
    if (tokens.isClassicHeaderBarStyle) {
      final primaryHeight = classicPrimaryRowHeightFor(
        Theme.of(context).platform,
      );
      final double resolvedContentHeight;
      if (contentHeight == null ||
          contentHeight == AppPageHeaderMetrics.contentHeight) {
        resolvedContentHeight = primaryHeight;
      } else if (contentHeight == expandedContentHeight) {
        resolvedContentHeight = primaryHeight + classicBottomRowHeight;
      } else {
        resolvedContentHeight = contentHeight;
      }
      return MediaQuery.paddingOf(context).top +
          resolvedContentHeight +
          additionalHeight +
          classicDividerThickness;
    }
    return MediaQuery.paddingOf(context).top +
        padding.vertical +
        (contentHeight ?? AppPageHeaderMetrics.contentHeight) +
        additionalHeight;
  }

  static double contentTopInset(
    BuildContext context, {
    double? contentHeight,
    double additionalHeight = 0,
  }) =>
      headerHeight(
        context,
        contentHeight: contentHeight,
        additionalHeight: additionalHeight,
      ) +
      firstContentSpacing;
}

abstract final class AppShellMetrics {
  static const double desktopBreakpoint = 980;
  static const double minShellDimension = 300;
  static const double mobileDockMaxWidth = 430;
  static const double mobileDockWidthFactor = 1.0;

  static bool supportsShellChrome(Size size) =>
      size.width >= minShellDimension && size.height >= minShellDimension;
}
