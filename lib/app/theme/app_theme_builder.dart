import 'package:flutter/material.dart';

import '../../core/widgets/app_buttons.dart';
import '../../core/widgets/app_edit_panel.dart' show appEditPanelActionStyle;
import '../../core/widgets/app_tap_highlight.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/interaction_effects.dart';
import 'app_design_tokens.dart';
import 'app_styles.dart';
import 'app_typography.dart';

/// Builds the complete application [ThemeData] for an explicit [platform],
/// [scheme], [highContrast], [pureBlack], [barGlassEnabled], and [locale].
ThemeData buildAppTheme({
  required ColorScheme scheme,
  required TargetPlatform platform,
  required bool pureBlack,
  required bool barGlassEnabled,
  AppShapeSettings shapeSettings = AppShapeSettings.defaults,
  bool highContrast = false,
  Locale? locale,
}) {
  final isWindows = platform == TargetPlatform.windows;
  final fontFamilyFallback = appFontFamilyFallbackFor(
    platform: platform,
    locale: locale,
  );
  final tabularDigits = fontFamilyFallback == null
      ? appTabularDigitsStyle
      : appTabularDigitsStyle.copyWith(fontFamilyFallback: fontFamilyFallback);
  final tabularTextTheme = fontFamilyFallback == null
      ? appDefaultTabularTextTheme
      : buildAppTabularTextTheme(tabularDigits);
  final bodyText = isWindows ? appWindowsTextTheme : appMobileTextTheme;
  final emphasisWeight = appEmphasisWeight(platform);
  final strongWeight = appStrongWeight(platform);

  final effectivePureBlack = pureBlack && scheme.brightness == Brightness.dark;
  final baseTokens = switch ((scheme.brightness, highContrast)) {
    (Brightness.dark, true) => AppDesignTokens.highContrastDark,
    (Brightness.dark, false) => AppDesignTokens.dark,
    (Brightness.light, true) => AppDesignTokens.highContrastLight,
    (Brightness.light, false) => AppDesignTokens.light,
  };
  final tokens = baseTokens.copyWith(
    barGlassEnabled: barGlassEnabled,
    shapeSettings: shapeSettings,
    menuBarStyle: isWindows ? AppBarStyle.classic : null,
    pureBlack: effectivePureBlack,
  );
  final floatingSurface = appFloatingSurfaceColor(scheme);

  final buttonShape = tokens.buttonShape;
  final iconButtonShape = tokens.iconButtonShape;
  final textTheme = applyAppTextThemeColors(
    bodyText,
    scheme,
    highContrast: highContrast,
  ).merge(tabularTextTheme);
  final primaryTextTheme = bodyText
      .merge(tabularTextTheme)
      .apply(bodyColor: scheme.onPrimary, displayColor: scheme.onPrimary);
  final inputBorderColor = effectivePureBlack || highContrast
      ? scheme.outline
      : scheme.outlineVariant;
  final inputBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(tokens.radiusControl),
    borderSide: BorderSide(color: inputBorderColor),
  );
  final focusedInputBorder = inputBorder.copyWith(
    borderSide: BorderSide(color: scheme.primary, width: isWindows ? 2.0 : 1.5),
  );
  final overlayBorder = BorderSide(
    color: appOverlayBorderColor(scheme, tokens, elevated: true),
  );
  final pickerShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(tokens.radiusOverlay),
    side: overlayBorder,
  );
  final pickerActionStyle = appEditPanelActionStyle(platform: platform)
      .copyWith(shape: WidgetStatePropertyAll(buttonShape));
  final pickerTitleStyle = textTheme.titleMedium?.copyWith(
    fontWeight: strongWeight,
  );

  final effects = AppInteractionEffects.forPlatform(platform);
  final buttonAnimationDuration = isWindows
      ? effects.buttonDuration(AppButtonFeedbackKind.surface, pressed: false)
      : Duration.zero;
  ButtonStyle buttonInk(ButtonStyle style) => appButtonPressInk(
    style.copyWith(
      animationDuration: style.animationDuration ?? buttonAnimationDuration,
    ),
    appPressedTint(scheme),
  );

  final WidgetStateProperty<BorderSide?>? windowsFocusSide = isWindows
      ? WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.focused) &&
                  !states.contains(WidgetState.disabled)
              ? appFocusBorderSide(scheme, platform)
              : null,
        )
      : null;

  return ThemeData(
    useMaterial3: true,
    platform: platform,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    extensions: <ThemeExtension<dynamic>>[tokens],
    visualDensity: VisualDensity.standard,
    colorScheme: scheme,
    fontFamilyFallback: fontFamilyFallback,
    textTheme: textTheme,
    primaryTextTheme: primaryTextTheme,
    tooltipTheme: appTooltipTheme(
      base: TooltipThemeData(
        triggerMode: TooltipTriggerMode.manual,
        waitDuration: isWindows ? const Duration(milliseconds: 600) : null,
      ),
      colorScheme: scheme,
      textTheme: textTheme,
      tokens: tokens,
      platform: platform,
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: AppPageTransitionsBuilder(),
        TargetPlatform.fuchsia: AppPageTransitionsBuilder(),
        TargetPlatform.iOS: AppPageTransitionsBuilder(),
        TargetPlatform.linux: AppPageTransitionsBuilder(),
        TargetPlatform.macOS: AppPageTransitionsBuilder(),
        TargetPlatform.windows: AppPageTransitionsBuilder(
          platform: TargetPlatform.windows,
        ),
      },
    ),
    hoverColor: appHoverTint(scheme),
    checkboxTheme: const CheckboxThemeData(
      mouseCursor: WidgetStateMouseCursor.clickable,
    ),
    radioTheme: const RadioThemeData(
      mouseCursor: WidgetStateMouseCursor.clickable,
    ),
    switchTheme: appSwitchTheme(scheme),
    focusColor: scheme.primary.withValues(alpha: 0.12),
    highlightColor: Colors.transparent,
    splashColor: appPressedTint(scheme),
    scaffoldBackgroundColor: scheme.surface,
    canvasColor: scheme.surface,
    dividerColor: appOverlayBorderColor(scheme, tokens),
    dividerTheme: DividerThemeData(
      color: appOverlayBorderColor(scheme, tokens),
    ),
    splashFactory: AppTapHighlightFactory.forPlatform(platform),
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerLow,
      elevation: 0,
      margin: EdgeInsets.zero,
      shadowColor: scheme.shadow.withValues(alpha: 0.08),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusCard),
        side: effectivePureBlack || highContrast
            ? BorderSide(color: appOverlayBorderColor(scheme, tokens))
            : BorderSide.none,
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      useIndicator: true,
      indicatorShape: tokens.isClassicMenuBarStyle
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(tokens.radiusCard),
            )
          : const CircleBorder(),
      minWidth: 88,
      minExtendedWidth: isWindows ? 208 : 250,
      selectedIconTheme: IconThemeData(color: scheme.primary, size: 22),
      unselectedIconTheme: IconThemeData(
        color: scheme.onSurfaceVariant,
        size: 21,
      ),
      selectedLabelTextStyle: tabularDigits.copyWith(
        fontWeight: emphasisWeight,
        color: scheme.primary,
      ),
      unselectedLabelTextStyle: tabularDigits.copyWith(
        fontWeight: isWindows ? FontWeight.w400 : FontWeight.w600,
        color: scheme.onSurfaceVariant,
      ),
      indicatorColor: scheme.primaryContainer,
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: buttonInk(
        appButtonStyle(
          ButtonStyle(
            minimumSize: const WidgetStatePropertyAll(
              Size(
                AppControlMetrics.buttonMinWidth,
                AppControlMetrics.buttonHeight,
              ),
            ),
            padding: const WidgetStatePropertyAll(
              AppControlMetrics.pillPadding,
            ),
            shape: WidgetStatePropertyAll(buttonShape),
            side: windowsFocusSide,
          ),
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: appSurfaceButtonStyle(
        style: FilledButton.styleFrom(
          minimumSize: const Size(
            AppControlMetrics.buttonMinWidth,
            AppControlMetrics.buttonHeight,
          ),
          padding: AppControlMetrics.pillPadding,
          shape: buttonShape,
          textStyle: tabularDigits.copyWith(fontWeight: emphasisWeight),
        ),
        colorScheme: scheme,
        platform: platform,
        defaultBackgroundColor: scheme.primary,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: appSurfaceButtonStyle(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(
            AppControlMetrics.buttonMinWidth,
            AppControlMetrics.buttonHeight,
          ),
          padding: AppControlMetrics.pillPadding,
          shape: buttonShape,
          side: BorderSide(color: inputBorderColor),
          textStyle: tabularDigits.copyWith(fontWeight: emphasisWeight),
        ),
        colorScheme: scheme,
        platform: platform,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: buttonInk(
        appTextButtonStyle(
          style: TextButton.styleFrom(
            minimumSize: const Size(48, AppControlMetrics.compactButtonHeight),
            padding: AppControlMetrics.textButtonPadding,
            shape: buttonShape,
          ).copyWith(side: windowsFocusSide),
        ),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: buttonInk(
        appIconButtonStyle(
          IconButton.styleFrom(
            minimumSize: Size(tokens.minimumTapTarget, tokens.minimumTapTarget),
            visualDensity: VisualDensity.standard,
            shape: iconButtonShape,
          ).copyWith(side: windowsFocusSide),
        ),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: appSegmentedButtonStyle(
        colorScheme: scheme,
        platform: platform,
        tokens: tokens,
      ),
    ),
    chipTheme: appChipTheme(
      colorScheme: scheme,
      platform: platform,
      tokens: tokens,
      baseLabelStyle: textTheme.labelLarge,
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 4,
      thumbShape: RoundSliderThumbShape(enabledThumbRadius: isWindows ? 7 : 9),
      overlayShape: RoundSliderOverlayShape(overlayRadius: isWindows ? 12 : 18),
      activeTrackColor: scheme.primary,
      inactiveTrackColor: scheme.outlineVariant.withValues(alpha: 0.55),
      thumbColor: scheme.primary,
      overlayColor: scheme.primary.withValues(alpha: 0.12),
    ),
    listTileTheme: ListTileThemeData(
      // A passive ListTile can be the visual child of a clickable entry.
      mouseCursor: const WidgetStateProperty.fromMap({
        WidgetState.disabled: MouseCursor.defer,
        WidgetState.any: SystemMouseCursors.click,
      }),
      dense: false,
      minLeadingWidth: 24,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      minVerticalPadding: 8,
      titleAlignment: ListTileTitleAlignment.center,
      textColor: scheme.onSurface,
      titleTextStyle: textTheme.titleMedium,
      subtitleTextStyle: textTheme.bodySmall,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusCard),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      mouseCursor: WidgetStateMouseCursor.clickable,
      backgroundColor: scheme.primaryContainer,
      foregroundColor: scheme.onPrimaryContainer,
      hoverColor: appHoverTint(scheme),
      splashColor: appPressedTint(scheme),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusCard),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 68,
      backgroundColor: scheme.surfaceContainerLow,
      indicatorColor: scheme.primaryContainer,
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return tabularDigits.copyWith(
          fontSize: 11,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
          color: selected ? scheme.primary : scheme.onSurfaceVariant,
        );
      }),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      labelStyle: textTheme.bodyMedium,
      hintStyle: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
      helperStyle: textTheme.bodySmall,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      constraints: BoxConstraints(minHeight: tokens.minimumTapTarget - 4),
      fillColor: scheme.surfaceContainer,
      border: inputBorder,
      enabledBorder: inputBorder,
      focusedBorder: focusedInputBorder,
    ),
    datePickerTheme: DatePickerThemeData(
      backgroundColor: floatingSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shadowColor: scheme.shadow.withValues(alpha: 0.28),
      shape: pickerShape,
      headerHelpStyle: pickerTitleStyle,
      cancelButtonStyle: pickerActionStyle,
      confirmButtonStyle: pickerActionStyle,
      rangePickerBackgroundColor: floatingSurface,
      rangePickerSurfaceTintColor: Colors.transparent,
      rangePickerElevation: 12,
      rangePickerShadowColor: scheme.shadow.withValues(alpha: 0.28),
      rangePickerShape: pickerShape,
      rangePickerHeaderBackgroundColor: floatingSurface,
      rangePickerHeaderForegroundColor: scheme.onSurface,
      rangePickerHeaderHelpStyle: pickerTitleStyle,
    ),
    timePickerTheme: TimePickerThemeData(
      backgroundColor: floatingSurface,
      elevation: 12,
      shape: pickerShape,
      helpTextStyle: pickerTitleStyle,
      cancelButtonStyle: pickerActionStyle,
      confirmButtonStyle: pickerActionStyle,
      inputDecorationTheme: InputDecorationThemeData(
        contentPadding: EdgeInsets.zero,
        filled: true,
        fillColor: scheme.surfaceContainer,
        border: inputBorder,
        enabledBorder: inputBorder,
        focusedBorder: focusedInputBorder,
        hintStyle: tabularDigits.copyWith(color: scheme.onSurfaceVariant),
      ),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      toolbarHeight: AppPageHeaderMetrics.toolbarHeight,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: floatingSurface,
      contentTextStyle: tabularDigits.copyWith(
        color: scheme.onSurface,
        fontWeight: FontWeight.w500,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: floatingSurface,
      elevation: 0,
      shadowColor: scheme.shadow.withValues(alpha: 0.14),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusOverlay),
        side: overlayBorder,
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: floatingSurface,
      modalBackgroundColor: floatingSurface,
      modalBarrierColor: scheme.scrim.withValues(
        alpha: kSecondaryOverlayConfig.backgroundOpacity,
      ),
      surfaceTintColor: Colors.transparent,
      shadowColor: scheme.shadow.withValues(alpha: 0.24),
      elevation: 0,
      modalElevation: 8,
      dragHandleColor: scheme.onSurfaceVariant.withValues(alpha: 0.42),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(tokens.radiusOverlay),
        ),
        side: overlayBorder,
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      mouseCursor: WidgetStateMouseCursor.clickable,
      color: floatingSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusSection),
        side: overlayBorder,
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.dragged) ||
            states.contains(WidgetState.hovered)) {
          return 8;
        }
        return highContrast ? 5 : 4;
      }),
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.dragged)) {
          return scheme.primary;
        }
        if (states.contains(WidgetState.hovered)) {
          return scheme.primary.withValues(alpha: 0.7);
        }
        return scheme.onSurfaceVariant.withValues(
          alpha: highContrast
              ? 0.85
              : scheme.brightness == Brightness.dark
              ? 0.58
              : 0.45,
        );
      }),
      trackColor: WidgetStateProperty.all(Colors.transparent),
      crossAxisMargin: 4,
      mainAxisMargin: 4,
      radius: Radius.circular(tokens.radiusSmall),
    ),
  );
}
