import 'dart:ui';

import 'package:flutter/material.dart';

enum AppBarStyle { capsule, classic }

@immutable
class AppShapeSettings {
  static const int maxButtonRadiusLevel = 3;
  static const int maxIconButtonRadiusLevel = 3;
  static const int maxBadgeRadiusLevel = 3;
  static const int maxInputRadiusLevel = 3;
  static const int maxCardRadiusLevel = 3;
  static const int maxCoverRadiusLevel = 3;
  static const int maxOverlayRadiusLevel = 3;
  static const int maxToastRadiusLevel = 3;

  static const int defaultButtonRadiusLevel = 3;
  static const int defaultIconButtonRadiusLevel = 3;
  static const int defaultBadgeRadiusLevel = 3;
  static const int defaultInputRadiusLevel = 2;
  static const int defaultCardRadiusLevel = 2;
  static const int defaultCoverRadiusLevel = 2;
  static const int defaultOverlayRadiusLevel = 2;
  static const int defaultToastRadiusLevel = 3;

  const AppShapeSettings({
    this.headerBarStyle = AppBarStyle.capsule,
    this.menuBarStyle = AppBarStyle.capsule,
    this.buttonRadiusLevel = defaultButtonRadiusLevel,
    this.iconButtonRadiusLevel = defaultIconButtonRadiusLevel,
    this.badgeRadiusLevel = defaultBadgeRadiusLevel,
    this.inputRadiusLevel = defaultInputRadiusLevel,
    this.cardRadiusLevel = defaultCardRadiusLevel,
    this.coverRadiusLevel = defaultCoverRadiusLevel,
    this.overlayRadiusLevel = defaultOverlayRadiusLevel,
    this.toastRadiusLevel = defaultToastRadiusLevel,
  }) : assert(
         buttonRadiusLevel >= 0 && buttonRadiusLevel <= maxButtonRadiusLevel,
       ),
       assert(
         iconButtonRadiusLevel >= 0 &&
             iconButtonRadiusLevel <= maxIconButtonRadiusLevel,
       ),
       assert(
         badgeRadiusLevel >= 0 && badgeRadiusLevel <= maxBadgeRadiusLevel,
       ),
       assert(
         inputRadiusLevel >= 0 && inputRadiusLevel <= maxInputRadiusLevel,
       ),
       assert(cardRadiusLevel >= 0 && cardRadiusLevel <= maxCardRadiusLevel),
       assert(
         coverRadiusLevel >= 0 && coverRadiusLevel <= maxCoverRadiusLevel,
       ),
       assert(
         overlayRadiusLevel >= 0 && overlayRadiusLevel <= maxOverlayRadiusLevel,
       ),
       assert(
         toastRadiusLevel >= 0 && toastRadiusLevel <= maxToastRadiusLevel,
       );

  static const defaults = AppShapeSettings();

  static const classicSoft = AppShapeSettings(
    headerBarStyle: AppBarStyle.classic,
    menuBarStyle: AppBarStyle.classic,
    inputRadiusLevel: 1,
    cardRadiusLevel: 1,
    coverRadiusLevel: 1,
    overlayRadiusLevel: 1,
    toastRadiusLevel: 1,
  );

  static const classicCrisp = AppShapeSettings(
    headerBarStyle: AppBarStyle.classic,
    menuBarStyle: AppBarStyle.classic,
    buttonRadiusLevel: 1,
    iconButtonRadiusLevel: 1,
    badgeRadiusLevel: 1,
    inputRadiusLevel: 0,
    cardRadiusLevel: 0,
    coverRadiusLevel: 0,
    overlayRadiusLevel: 0,
    toastRadiusLevel: 0,
  );

  final AppBarStyle headerBarStyle;
  final AppBarStyle menuBarStyle;
  final int buttonRadiusLevel;
  final int iconButtonRadiusLevel;
  final int badgeRadiusLevel;
  final int inputRadiusLevel;
  final int cardRadiusLevel;
  final int coverRadiusLevel;
  final int overlayRadiusLevel;
  final int toastRadiusLevel;

  bool get isDefault => this == defaults;

  AppShapeSettings copyWith({
    AppBarStyle? headerBarStyle,
    AppBarStyle? menuBarStyle,
    int? buttonRadiusLevel,
    int? iconButtonRadiusLevel,
    int? badgeRadiusLevel,
    int? inputRadiusLevel,
    int? cardRadiusLevel,
    int? coverRadiusLevel,
    int? overlayRadiusLevel,
    int? toastRadiusLevel,
  }) => AppShapeSettings(
    headerBarStyle: headerBarStyle ?? this.headerBarStyle,
    menuBarStyle: menuBarStyle ?? this.menuBarStyle,
    buttonRadiusLevel: buttonRadiusLevel ?? this.buttonRadiusLevel,
    iconButtonRadiusLevel: iconButtonRadiusLevel ?? this.iconButtonRadiusLevel,
    badgeRadiusLevel: badgeRadiusLevel ?? this.badgeRadiusLevel,
    inputRadiusLevel: inputRadiusLevel ?? this.inputRadiusLevel,
    cardRadiusLevel: cardRadiusLevel ?? this.cardRadiusLevel,
    coverRadiusLevel: coverRadiusLevel ?? this.coverRadiusLevel,
    overlayRadiusLevel: overlayRadiusLevel ?? this.overlayRadiusLevel,
    toastRadiusLevel: toastRadiusLevel ?? this.toastRadiusLevel,
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AppShapeSettings &&
        other.headerBarStyle == headerBarStyle &&
        other.menuBarStyle == menuBarStyle &&
        other.buttonRadiusLevel == buttonRadiusLevel &&
        other.iconButtonRadiusLevel == iconButtonRadiusLevel &&
        other.badgeRadiusLevel == badgeRadiusLevel &&
        other.inputRadiusLevel == inputRadiusLevel &&
        other.cardRadiusLevel == cardRadiusLevel &&
        other.coverRadiusLevel == coverRadiusLevel &&
        other.overlayRadiusLevel == overlayRadiusLevel &&
        other.toastRadiusLevel == toastRadiusLevel;
  }

  @override
  int get hashCode => Object.hash(
    headerBarStyle,
    menuBarStyle,
    buttonRadiusLevel,
    iconButtonRadiusLevel,
    badgeRadiusLevel,
    inputRadiusLevel,
    cardRadiusLevel,
    coverRadiusLevel,
    overlayRadiusLevel,
    toastRadiusLevel,
  );
}

@immutable
class AppDesignTokens extends ThemeExtension<AppDesignTokens> {
  static const double defaultSpaceMicro = 2.0;
  static const double defaultSpaceXxs = 4.0;
  static const double defaultSpaceTight = 6.0;
  static const double defaultSpaceXs = 8.0;
  static const double defaultSpaceSm = 12.0;
  static const double defaultSpaceMd = 16.0;
  static const double defaultSpaceLg = 20.0;
  static const double defaultSpaceXl = 24.0;
  static const double defaultSpaceXxl = 32.0;

  static const double defaultRadiusMicro = 4.0;
  static const double defaultRadiusCompact = 6.0;
  static const double defaultRadiusSmall = 8.0;
  static const double defaultRadiusControl = 10.0;
  static const double defaultRadiusCard = 12.0;
  static const double defaultRadiusSection = 16.0;
  static const double defaultRadiusOverlay = 20.0;
  static const double defaultRadiusCapsule = 999.0;

  static const List<double> _cardMicroLevels = <double>[3.0, 4.0, 4.0, 6.0];
  static const List<double> _cardCompactLevels = <double>[4.0, 6.0, 6.0, 8.0];
  static const List<double> _cardSmallLevels = <double>[4.0, 6.0, 8.0, 10.0];
  static const List<double> _inputControlLevels = <double>[
    6.0,
    8.0,
    10.0,
    16.0,
  ];
  static const List<double> _cardSurfaceLevels = <double>[6.0, 10.0, 12.0, 16.0];
  static const List<double> _cardSectionLevels = <double>[8.0, 12.0, 16.0, 20.0];
  static const List<double> _coverRadiusLevels = <double>[4.0, 6.0, 8.0, 12.0];

  static const List<double> _overlayDialogLevels = <double>[
    10.0,
    16.0,
    20.0,
    26.0,
  ];
  static const List<double> _overlayMenuLevels = <double>[
    8.0,
    12.0,
    16.0,
    20.0,
  ];
  static const List<double> _toastRadiusLevels = <double>[
    6.0,
    10.0,
    16.0,
    defaultRadiusCapsule,
  ];

  static const List<double> _buttonRadiusLevels = <double>[
    6.0,
    10.0,
    14.0,
    defaultRadiusCapsule,
  ];
  static const List<double> _badgeRadiusLevels = <double>[
    4.0,
    8.0,
    12.0,
    defaultRadiusCapsule,
  ];
  static const List<double> _chipRadiusLevels = <double>[
    4.0,
    6.0,
    8.0,
    defaultRadiusCapsule,
  ];
  static const List<double?> _iconButtonRadiusLevels = <double?>[
    6.0,
    9.0,
    12.0,
    null,
  ];

  static double radiusMicroForCardLevel(int level) =>
      _cardMicroLevels[level.clamp(0, AppShapeSettings.maxCardRadiusLevel)];
  static double radiusCompactForCardLevel(int level) =>
      _cardCompactLevels[level.clamp(0, AppShapeSettings.maxCardRadiusLevel)];
  static double radiusSmallForCardLevel(int level) =>
      _cardSmallLevels[level.clamp(0, AppShapeSettings.maxCardRadiusLevel)];
  static double radiusControlForInputLevel(int level) =>
      _inputControlLevels[level.clamp(0, AppShapeSettings.maxInputRadiusLevel)];
  static double radiusCardForCardLevel(int level) =>
      _cardSurfaceLevels[level.clamp(0, AppShapeSettings.maxCardRadiusLevel)];
  static double radiusSectionForCardLevel(int level) =>
      _cardSectionLevels[level.clamp(0, AppShapeSettings.maxCardRadiusLevel)];
  static double radiusCoverForLevel(int level) =>
      _coverRadiusLevels[level.clamp(0, AppShapeSettings.maxCoverRadiusLevel)];
  static double radiusOverlayForLevel(int level) =>
      _overlayDialogLevels[level.clamp(
        0,
        AppShapeSettings.maxOverlayRadiusLevel,
      )];
  static double radiusFloatingSurfaceForLevel(int level) =>
      _overlayMenuLevels[level.clamp(
        0,
        AppShapeSettings.maxOverlayRadiusLevel,
      )];
  static double radiusToastForLevel(int level) =>
      _toastRadiusLevels[level.clamp(0, AppShapeSettings.maxToastRadiusLevel)];
  static double radiusButtonForLevel(int level) =>
      _buttonRadiusLevels[level.clamp(
        0,
        AppShapeSettings.maxButtonRadiusLevel,
      )];
  static double radiusBadgeForLevel(int level) =>
      _badgeRadiusLevels[level.clamp(0, AppShapeSettings.maxBadgeRadiusLevel)];
  static double radiusChipForLevel(int level) =>
      _chipRadiusLevels[level.clamp(0, AppShapeSettings.maxBadgeRadiusLevel)];
  static double? radiusIconButtonForLevel(int level) =>
      _iconButtonRadiusLevels[level.clamp(
        0,
        AppShapeSettings.maxIconButtonRadiusLevel,
      )];
  static const Duration defaultMotionFast = Duration(milliseconds: 220);
  static const Duration defaultMotionStandard = Duration(milliseconds: 280);
  static const Duration defaultMotionSlow = Duration(milliseconds: 380);
  static const folderIcon = Icons.folder_rounded;
  static const openFolderIcon = Icons.folder_open_rounded;
  static const audioFileIcon = Icons.audio_file_rounded;
  static const textFileIcon = Icons.description_rounded;
  static const subtitleFileIcon = Icons.subtitles_rounded;
  static const imageFileIcon = Icons.image_rounded;
  static const fileEntryIconSize = 20.0;
  static const fileTypeIcons = [
    folderIcon,
    openFolderIcon,
    audioFileIcon,
    textFileIcon,
    subtitleFileIcon,
    imageFileIcon,
  ];

  // Normalize Material glyph bounds against the 24x24 em-box so the five
  // main destination icons (and their matching usages) read at uniform scale.
  static double opticalIconSize(IconData? icon, double baseSize) {
    final scale = switch (icon) {
      Icons.cloud_outlined || Icons.cloud_rounded => 0.92,
      Icons.library_music_outlined || Icons.library_music_rounded => 0.96,
      Icons.person_outline_rounded || Icons.person_rounded => 1.18,
      Icons.settings_outlined || Icons.settings_rounded => 0.98,
      _ => 1.0,
    };
    return baseSize * scale;
  }

  static const folderIconColor = Color(0xFFAE4E06);
  static const textFileIconColor = Color(0xFF0369A1);
  static const imageFileIconColor = Color(0xFFBE185D);

  const AppDesignTokens({
    required this.subtleBorderAlpha,
    required this.standardBorderAlpha,
    required this.success,
    required this.onSuccess,
    required this.successContainer,
    required this.onSuccessContainer,
    required this.warning,
    required this.onWarning,
    required this.warningContainer,
    required this.onWarningContainer,
    required this.folderColor,
    required this.textFileColor,
    required this.imageFileColor,
    this.barGlassEnabled = false,
    this.headerBarStyle = AppBarStyle.capsule,
    this.menuBarStyle = AppBarStyle.capsule,
    this.buttonRadiusLevel = AppShapeSettings.defaultButtonRadiusLevel,
    this.iconButtonRadiusLevel = AppShapeSettings.defaultIconButtonRadiusLevel,
    this.badgeRadiusLevel = AppShapeSettings.defaultBadgeRadiusLevel,
    this.inputRadiusLevel = AppShapeSettings.defaultInputRadiusLevel,
    this.cardRadiusLevel = AppShapeSettings.defaultCardRadiusLevel,
    this.coverRadiusLevel = AppShapeSettings.defaultCoverRadiusLevel,
    this.overlayRadiusLevel = AppShapeSettings.defaultOverlayRadiusLevel,
    this.toastRadiusLevel = AppShapeSettings.defaultToastRadiusLevel,
    this.pureBlack = false,
    this.highContrast = false,
    this.spaceMicro = defaultSpaceMicro,
    this.spaceXxs = defaultSpaceXxs,
    this.spaceTight = defaultSpaceTight,
    this.spaceXs = defaultSpaceXs,
    this.spaceSm = defaultSpaceSm,
    this.spaceMd = defaultSpaceMd,
    this.spaceLg = defaultSpaceLg,
    this.spaceXl = defaultSpaceXl,
    this.spaceXxl = defaultSpaceXxl,
    this.minimumTapTarget = 48,
    this.iconSmall = 18,
    this.iconStandard = 24,
    this.pageHorizontalPadding = defaultSpaceMd,
    this.compactContentMaxWidth = 720,
    this.readableContentMaxWidth = 1040,
    double? radiusMicro,
    double? radiusCompact,
    double? radiusSmall,
    double? radiusControl,
    double? radiusCard,
    double? radiusSection,
    double? radiusOverlay,
    double? radiusCapsule,
    this.iconContainerSize = 36,
    this.motionFast = defaultMotionFast,
    this.motionStandard = defaultMotionStandard,
    this.motionSlow = defaultMotionSlow,
  }) : radiusMicro =
           radiusMicro ??
           (cardRadiusLevel == 0
               ? 3.0
               : cardRadiusLevel == 3
               ? 6.0
               : defaultRadiusMicro),
       radiusCompact =
           radiusCompact ??
           (cardRadiusLevel == 0
               ? 4.0
               : cardRadiusLevel == 3
               ? 8.0
               : defaultRadiusCompact),
       radiusSmall =
           radiusSmall ??
           (cardRadiusLevel == 0
               ? 4.0
               : cardRadiusLevel == 1
               ? 6.0
               : cardRadiusLevel == 3
               ? 10.0
               : defaultRadiusSmall),
       radiusControl =
           radiusControl ??
           (inputRadiusLevel == 0
               ? 6.0
               : inputRadiusLevel == 1
               ? 8.0
               : inputRadiusLevel == 3
               ? 16.0
               : defaultRadiusControl),
       radiusCard =
           radiusCard ??
           (cardRadiusLevel == 0
               ? 6.0
               : cardRadiusLevel == 1
               ? 10.0
               : cardRadiusLevel == 3
               ? 16.0
               : defaultRadiusCard),
       radiusSection =
           radiusSection ??
           (cardRadiusLevel == 0
               ? 8.0
               : cardRadiusLevel == 1
               ? 12.0
               : cardRadiusLevel == 3
               ? 20.0
               : defaultRadiusSection),
       radiusOverlay =
           radiusOverlay ??
           (overlayRadiusLevel == 0
               ? 10.0
               : overlayRadiusLevel == 1
               ? 16.0
               : overlayRadiusLevel == 3
               ? 26.0
               : defaultRadiusOverlay),
       radiusCapsule = radiusCapsule ?? defaultRadiusCapsule;

  static const light = AppDesignTokens(
    subtleBorderAlpha: 0.28,
    standardBorderAlpha: 0.46,
    success: Color(0xFF1E6B38),
    onSuccess: Color(0xFFF7FBF8),
    successContainer: Color(0xFFD7F4DE),
    onSuccessContainer: Color(0xFF0E4A24),
    warning: Color(0xFF92400E),
    onWarning: Color(0xFFFFF9F2),
    warningContainer: Color(0xFFFFDDB7),
    onWarningContainer: Color(0xFF5A3000),
    folderColor: folderIconColor,
    textFileColor: textFileIconColor,
    imageFileColor: imageFileIconColor,
  );

  static const highContrastLight = AppDesignTokens(
    subtleBorderAlpha: 0.50,
    standardBorderAlpha: 0.72,
    success: Color(0xFF14532D),
    onSuccess: Color(0xFFFFFFFF),
    successContainer: Color(0xFFC6F0D1),
    onSuccessContainer: Color(0xFF083318),
    warning: Color(0xFF78350F),
    onWarning: Color(0xFFFFFFFF),
    warningContainer: Color(0xFFFED09A),
    onWarningContainer: Color(0xFF451A03),
    folderColor: Color(0xFF92400E),
    textFileColor: Color(0xFF075985),
    imageFileColor: Color(0xFF9D174D),
    highContrast: true,
  );

  static const dark = AppDesignTokens(
    subtleBorderAlpha: 0.18,
    standardBorderAlpha: 0.30,
    success: Color(0xFF8FDBA6),
    onSuccess: Color(0xFF0B3A1D),
    successContainer: Color(0xFF174D2A),
    onSuccessContainer: Color(0xFFB8F2C7),
    warning: Color(0xFFFFB95C),
    onWarning: Color(0xFF4A2800),
    warningContainer: Color(0xFF603B08),
    onWarningContainer: Color(0xFFFFDDB7),
    folderColor: Color(0xFFFBBF24),
    textFileColor: Color(0xFF67C6F0),
    imageFileColor: Color(0xFFF48FB1),
  );

  static const highContrastDark = AppDesignTokens(
    subtleBorderAlpha: 0.34,
    standardBorderAlpha: 0.56,
    success: Color(0xFFB2F0C4),
    onSuccess: Color(0xFF052410),
    successContainer: Color(0xFF1E5F35),
    onSuccessContainer: Color(0xFFDDFCE5),
    warning: Color(0xFFFFD08A),
    onWarning: Color(0xFF2D1600),
    warningContainer: Color(0xFF75490B),
    onWarningContainer: Color(0xFFFFEBD2),
    folderColor: Color(0xFFFDE047),
    textFileColor: Color(0xFF93DCFA),
    imageFileColor: Color(0xFFF9B4CE),
    highContrast: true,
  );

  static AppDesignTokens of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppDesignTokens>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  final double subtleBorderAlpha;
  final double standardBorderAlpha;
  final Color success;
  final Color onSuccess;
  final Color successContainer;
  final Color onSuccessContainer;
  final Color warning;
  final Color onWarning;
  final Color warningContainer;
  final Color onWarningContainer;
  final Color folderColor;
  final Color textFileColor;
  final Color imageFileColor;
  final bool barGlassEnabled;
  final AppBarStyle headerBarStyle;
  final AppBarStyle menuBarStyle;
  final int buttonRadiusLevel;
  final int iconButtonRadiusLevel;
  final int badgeRadiusLevel;
  final int inputRadiusLevel;
  final int cardRadiusLevel;
  final int coverRadiusLevel;
  final int overlayRadiusLevel;
  final int toastRadiusLevel;
  final bool pureBlack;

  AppShapeSettings get shapeSettings => AppShapeSettings(
    headerBarStyle: headerBarStyle,
    menuBarStyle: menuBarStyle,
    buttonRadiusLevel: buttonRadiusLevel,
    iconButtonRadiusLevel: iconButtonRadiusLevel,
    badgeRadiusLevel: badgeRadiusLevel,
    inputRadiusLevel: inputRadiusLevel,
    cardRadiusLevel: cardRadiusLevel,
    coverRadiusLevel: coverRadiusLevel,
    overlayRadiusLevel: overlayRadiusLevel,
    toastRadiusLevel: toastRadiusLevel,
  );

  bool get isClassicHeaderBarStyle => headerBarStyle == AppBarStyle.classic;
  bool get isClassicMenuBarStyle => menuBarStyle == AppBarStyle.classic;

  double get classicRadiusMicro => radiusMicro.clamp(3.0, 4.0);
  double get classicRadiusControl => radiusCompact.clamp(4.0, 6.0);
  double get classicRadiusField => radiusControl.clamp(6.0, 8.0);
  double get classicRadiusSurface => radiusCard.clamp(8.0, 10.0);

  double get buttonRadius => radiusButtonForLevel(buttonRadiusLevel);
  double get badgeRadius => radiusBadgeForLevel(badgeRadiusLevel);
  double get chipRadius => radiusChipForLevel(badgeRadiusLevel);
  double get coverRadius => radiusCoverForLevel(coverRadiusLevel);
  double? get iconButtonCornerRadius =>
      radiusIconButtonForLevel(iconButtonRadiusLevel);

  double get floatingSurfaceRadius =>
      radiusFloatingSurfaceForLevel(overlayRadiusLevel);
  double get toastRadius => radiusToastForLevel(toastRadiusLevel);

  OutlinedBorder get buttonShape =>
      buttonRadiusLevel >= AppShapeSettings.maxButtonRadiusLevel
      ? const StadiumBorder()
      : RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(buttonRadius),
        );

  OutlinedBorder get badgeShape =>
      badgeRadiusLevel >= AppShapeSettings.maxBadgeRadiusLevel
      ? const StadiumBorder()
      : RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(badgeRadius),
        );

  double? iconButtonRadiusFor(double size) {
    final base = iconButtonCornerRadius;
    if (base == null) return null;
    if (size >= 32 && size <= 48) return base;
    return (base * (size / 44.0)).clamp(2.0, size / 2).roundToDouble();
  }

  OutlinedBorder iconButtonShapeFor(double size) {
    final corner = iconButtonRadiusFor(size);
    return corner == null
        ? const CircleBorder()
        : RoundedRectangleBorder(borderRadius: BorderRadius.circular(corner));
  }

  OutlinedBorder get iconButtonShape {
    final corner = iconButtonCornerRadius;
    return corner == null
        ? const CircleBorder()
        : RoundedRectangleBorder(borderRadius: BorderRadius.circular(corner));
  }

  double secondaryControlBarRadius(double height) => switch (buttonRadiusLevel) {
    0 => 8.0,
    1 => 12.0,
    2 => 16.0,
    _ => height / 2,
  };
  final bool highContrast;
  final double spaceMicro;
  final double spaceXxs;
  final double spaceTight;
  final double spaceXs;
  final double spaceSm;
  final double spaceMd;
  final double spaceLg;
  final double spaceXl;
  final double spaceXxl;
  final double minimumTapTarget;
  final double iconSmall;
  final double iconStandard;
  final double pageHorizontalPadding;
  final double compactContentMaxWidth;
  final double readableContentMaxWidth;
  final double radiusMicro;
  final double radiusCompact;
  final double radiusSmall;
  final double radiusControl;
  final double radiusCard;
  final double radiusSection;
  final double radiusOverlay;
  final double radiusCapsule;
  final double iconContainerSize;
  final Duration motionFast;
  final Duration motionStandard;
  final Duration motionSlow;

  @override
  AppDesignTokens copyWith({
    double? subtleBorderAlpha,
    double? standardBorderAlpha,
    Color? success,
    Color? onSuccess,
    Color? successContainer,
    Color? onSuccessContainer,
    Color? warning,
    Color? onWarning,
    Color? warningContainer,
    Color? onWarningContainer,
    Color? folderColor,
    Color? textFileColor,
    Color? imageFileColor,
    bool? barGlassEnabled,
    AppBarStyle? headerBarStyle,
    AppBarStyle? menuBarStyle,
    int? buttonRadiusLevel,
    int? iconButtonRadiusLevel,
    int? badgeRadiusLevel,
    int? inputRadiusLevel,
    int? cardRadiusLevel,
    int? coverRadiusLevel,
    int? overlayRadiusLevel,
    int? toastRadiusLevel,
    AppShapeSettings? shapeSettings,
    bool? pureBlack,
    bool? highContrast,
    double? spaceMicro,
    double? spaceXxs,
    double? spaceTight,
    double? spaceXs,
    double? spaceSm,
    double? spaceMd,
    double? spaceLg,
    double? spaceXl,
    double? spaceXxl,
    double? minimumTapTarget,
    double? iconSmall,
    double? iconStandard,
    double? pageHorizontalPadding,
    double? compactContentMaxWidth,
    double? readableContentMaxWidth,
    double? radiusMicro,
    double? radiusCompact,
    double? radiusSmall,
    double? radiusControl,
    double? radiusCard,
    double? radiusSection,
    double? radiusOverlay,
    double? radiusCapsule,
    double? iconContainerSize,
    Duration? motionFast,
    Duration? motionStandard,
    Duration? motionSlow,
  }) {
    final nextHeaderBarStyle =
        headerBarStyle ?? shapeSettings?.headerBarStyle ?? this.headerBarStyle;
    final nextMenuBarStyle =
        menuBarStyle ?? shapeSettings?.menuBarStyle ?? this.menuBarStyle;
    final nextButtonRadiusLevel =
        buttonRadiusLevel ??
        shapeSettings?.buttonRadiusLevel ??
        this.buttonRadiusLevel;
    final nextIconButtonRadiusLevel =
        iconButtonRadiusLevel ??
        shapeSettings?.iconButtonRadiusLevel ??
        this.iconButtonRadiusLevel;
    final nextBadgeRadiusLevel =
        badgeRadiusLevel ??
        shapeSettings?.badgeRadiusLevel ??
        this.badgeRadiusLevel;
    final nextInputRadiusLevel =
        inputRadiusLevel ??
        shapeSettings?.inputRadiusLevel ??
        this.inputRadiusLevel;
    final nextCardRadiusLevel =
        cardRadiusLevel ??
        shapeSettings?.cardRadiusLevel ??
        this.cardRadiusLevel;
    final nextCoverRadiusLevel =
        coverRadiusLevel ??
        shapeSettings?.coverRadiusLevel ??
        this.coverRadiusLevel;
    final nextOverlayRadiusLevel =
        overlayRadiusLevel ??
        shapeSettings?.overlayRadiusLevel ??
        this.overlayRadiusLevel;
    final nextToastRadiusLevel =
        toastRadiusLevel ??
        shapeSettings?.toastRadiusLevel ??
        this.toastRadiusLevel;
    final cardLevelChanged = nextCardRadiusLevel != this.cardRadiusLevel;
    final inputLevelChanged = nextInputRadiusLevel != this.inputRadiusLevel;
    final overlayLevelChanged =
        nextOverlayRadiusLevel != this.overlayRadiusLevel;
    return AppDesignTokens(
      subtleBorderAlpha: subtleBorderAlpha ?? this.subtleBorderAlpha,
      standardBorderAlpha: standardBorderAlpha ?? this.standardBorderAlpha,
      success: success ?? this.success,
      onSuccess: onSuccess ?? this.onSuccess,
      successContainer: successContainer ?? this.successContainer,
      onSuccessContainer: onSuccessContainer ?? this.onSuccessContainer,
      warning: warning ?? this.warning,
      onWarning: onWarning ?? this.onWarning,
      warningContainer: warningContainer ?? this.warningContainer,
      onWarningContainer: onWarningContainer ?? this.onWarningContainer,
      folderColor: folderColor ?? this.folderColor,
      textFileColor: textFileColor ?? this.textFileColor,
      imageFileColor: imageFileColor ?? this.imageFileColor,
      barGlassEnabled: barGlassEnabled ?? this.barGlassEnabled,
      headerBarStyle: nextHeaderBarStyle,
      menuBarStyle: nextMenuBarStyle,
      buttonRadiusLevel: nextButtonRadiusLevel,
      iconButtonRadiusLevel: nextIconButtonRadiusLevel,
      badgeRadiusLevel: nextBadgeRadiusLevel,
      inputRadiusLevel: nextInputRadiusLevel,
      cardRadiusLevel: nextCardRadiusLevel,
      coverRadiusLevel: nextCoverRadiusLevel,
      overlayRadiusLevel: nextOverlayRadiusLevel,
      toastRadiusLevel: nextToastRadiusLevel,
      pureBlack: pureBlack ?? this.pureBlack,
      highContrast: highContrast ?? this.highContrast,
      spaceMicro: spaceMicro ?? this.spaceMicro,
      spaceXxs: spaceXxs ?? this.spaceXxs,
      spaceTight: spaceTight ?? this.spaceTight,
      spaceXs: spaceXs ?? this.spaceXs,
      spaceSm: spaceSm ?? this.spaceSm,
      spaceMd: spaceMd ?? this.spaceMd,
      spaceLg: spaceLg ?? this.spaceLg,
      spaceXl: spaceXl ?? this.spaceXl,
      spaceXxl: spaceXxl ?? this.spaceXxl,
      minimumTapTarget: minimumTapTarget ?? this.minimumTapTarget,
      iconSmall: iconSmall ?? this.iconSmall,
      iconStandard: iconStandard ?? this.iconStandard,
      pageHorizontalPadding:
          pageHorizontalPadding ?? this.pageHorizontalPadding,
      compactContentMaxWidth:
          compactContentMaxWidth ?? this.compactContentMaxWidth,
      readableContentMaxWidth:
          readableContentMaxWidth ?? this.readableContentMaxWidth,
      radiusMicro:
          radiusMicro ?? (cardLevelChanged ? null : this.radiusMicro),
      radiusCompact:
          radiusCompact ?? (cardLevelChanged ? null : this.radiusCompact),
      radiusSmall:
          radiusSmall ?? (cardLevelChanged ? null : this.radiusSmall),
      radiusControl:
          radiusControl ?? (inputLevelChanged ? null : this.radiusControl),
      radiusCard: radiusCard ?? (cardLevelChanged ? null : this.radiusCard),
      radiusSection:
          radiusSection ?? (cardLevelChanged ? null : this.radiusSection),
      radiusOverlay:
          radiusOverlay ?? (overlayLevelChanged ? null : this.radiusOverlay),
      radiusCapsule: radiusCapsule ?? this.radiusCapsule,
      iconContainerSize: iconContainerSize ?? this.iconContainerSize,
      motionFast: motionFast ?? this.motionFast,
      motionStandard: motionStandard ?? this.motionStandard,
      motionSlow: motionSlow ?? this.motionSlow,
    );
  }

  @override
  AppDesignTokens lerp(covariant AppDesignTokens? other, double t) {
    if (other == null) return this;
    return AppDesignTokens(
      barGlassEnabled: t < 0.5 ? barGlassEnabled : other.barGlassEnabled,
      headerBarStyle: t < 0.5 ? headerBarStyle : other.headerBarStyle,
      menuBarStyle: t < 0.5 ? menuBarStyle : other.menuBarStyle,
      buttonRadiusLevel: t < 0.5 ? buttonRadiusLevel : other.buttonRadiusLevel,
      iconButtonRadiusLevel:
          t < 0.5 ? iconButtonRadiusLevel : other.iconButtonRadiusLevel,
      badgeRadiusLevel: t < 0.5 ? badgeRadiusLevel : other.badgeRadiusLevel,
      inputRadiusLevel: t < 0.5 ? inputRadiusLevel : other.inputRadiusLevel,
      cardRadiusLevel: t < 0.5 ? cardRadiusLevel : other.cardRadiusLevel,
      coverRadiusLevel: t < 0.5 ? coverRadiusLevel : other.coverRadiusLevel,
      overlayRadiusLevel:
          t < 0.5 ? overlayRadiusLevel : other.overlayRadiusLevel,
      toastRadiusLevel: t < 0.5 ? toastRadiusLevel : other.toastRadiusLevel,
      pureBlack: t < 0.5 ? pureBlack : other.pureBlack,
      highContrast: t < 0.5 ? highContrast : other.highContrast,
      subtleBorderAlpha: lerpDouble(
        subtleBorderAlpha,
        other.subtleBorderAlpha,
        t,
      )!,
      standardBorderAlpha: lerpDouble(
        standardBorderAlpha,
        other.standardBorderAlpha,
        t,
      )!,
      success: Color.lerp(success, other.success, t)!,
      onSuccess: Color.lerp(onSuccess, other.onSuccess, t)!,
      successContainer: Color.lerp(
        successContainer,
        other.successContainer,
        t,
      )!,
      onSuccessContainer: Color.lerp(
        onSuccessContainer,
        other.onSuccessContainer,
        t,
      )!,
      warning: Color.lerp(warning, other.warning, t)!,
      onWarning: Color.lerp(onWarning, other.onWarning, t)!,
      warningContainer: Color.lerp(
        warningContainer,
        other.warningContainer,
        t,
      )!,
      onWarningContainer: Color.lerp(
        onWarningContainer,
        other.onWarningContainer,
        t,
      )!,
      folderColor: Color.lerp(folderColor, other.folderColor, t)!,
      textFileColor: Color.lerp(textFileColor, other.textFileColor, t)!,
      imageFileColor: Color.lerp(imageFileColor, other.imageFileColor, t)!,
      spaceMicro: lerpDouble(spaceMicro, other.spaceMicro, t)!,
      spaceXxs: lerpDouble(spaceXxs, other.spaceXxs, t)!,
      spaceTight: lerpDouble(spaceTight, other.spaceTight, t)!,
      spaceXs: lerpDouble(spaceXs, other.spaceXs, t)!,
      spaceSm: lerpDouble(spaceSm, other.spaceSm, t)!,
      spaceMd: lerpDouble(spaceMd, other.spaceMd, t)!,
      spaceLg: lerpDouble(spaceLg, other.spaceLg, t)!,
      spaceXl: lerpDouble(spaceXl, other.spaceXl, t)!,
      spaceXxl: lerpDouble(spaceXxl, other.spaceXxl, t)!,
      minimumTapTarget: lerpDouble(
        minimumTapTarget,
        other.minimumTapTarget,
        t,
      )!,
      iconSmall: lerpDouble(iconSmall, other.iconSmall, t)!,
      iconStandard: lerpDouble(iconStandard, other.iconStandard, t)!,
      pageHorizontalPadding: lerpDouble(
        pageHorizontalPadding,
        other.pageHorizontalPadding,
        t,
      )!,
      compactContentMaxWidth: lerpDouble(
        compactContentMaxWidth,
        other.compactContentMaxWidth,
        t,
      )!,
      readableContentMaxWidth: lerpDouble(
        readableContentMaxWidth,
        other.readableContentMaxWidth,
        t,
      )!,
      radiusMicro: lerpDouble(radiusMicro, other.radiusMicro, t)!,
      radiusCompact: lerpDouble(radiusCompact, other.radiusCompact, t)!,
      radiusSmall: lerpDouble(radiusSmall, other.radiusSmall, t)!,
      radiusControl: lerpDouble(radiusControl, other.radiusControl, t)!,
      radiusCard: lerpDouble(radiusCard, other.radiusCard, t)!,
      radiusSection: lerpDouble(radiusSection, other.radiusSection, t)!,
      radiusOverlay: lerpDouble(radiusOverlay, other.radiusOverlay, t)!,
      radiusCapsule: lerpDouble(radiusCapsule, other.radiusCapsule, t)!,
      iconContainerSize: lerpDouble(
        iconContainerSize,
        other.iconContainerSize,
        t,
      )!,
      motionFast: _lerpDuration(motionFast, other.motionFast, t),
      motionStandard: _lerpDuration(motionStandard, other.motionStandard, t),
      motionSlow: _lerpDuration(motionSlow, other.motionSlow, t),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AppDesignTokens &&
        other.subtleBorderAlpha == subtleBorderAlpha &&
        other.standardBorderAlpha == standardBorderAlpha &&
        other.success == success &&
        other.onSuccess == onSuccess &&
        other.successContainer == successContainer &&
        other.onSuccessContainer == onSuccessContainer &&
        other.warning == warning &&
        other.onWarning == onWarning &&
        other.warningContainer == warningContainer &&
        other.onWarningContainer == onWarningContainer &&
        other.folderColor == folderColor &&
        other.textFileColor == textFileColor &&
        other.imageFileColor == imageFileColor &&
        other.barGlassEnabled == barGlassEnabled &&
        other.headerBarStyle == headerBarStyle &&
        other.menuBarStyle == menuBarStyle &&
        other.buttonRadiusLevel == buttonRadiusLevel &&
        other.iconButtonRadiusLevel == iconButtonRadiusLevel &&
        other.badgeRadiusLevel == badgeRadiusLevel &&
        other.inputRadiusLevel == inputRadiusLevel &&
        other.cardRadiusLevel == cardRadiusLevel &&
        other.coverRadiusLevel == coverRadiusLevel &&
        other.overlayRadiusLevel == overlayRadiusLevel &&
        other.toastRadiusLevel == toastRadiusLevel &&
        other.pureBlack == pureBlack &&
        other.highContrast == highContrast &&
        other.spaceMicro == spaceMicro &&
        other.spaceXxs == spaceXxs &&
        other.spaceTight == spaceTight &&
        other.spaceXs == spaceXs &&
        other.spaceSm == spaceSm &&
        other.spaceMd == spaceMd &&
        other.spaceLg == spaceLg &&
        other.spaceXl == spaceXl &&
        other.spaceXxl == spaceXxl &&
        other.minimumTapTarget == minimumTapTarget &&
        other.iconSmall == iconSmall &&
        other.iconStandard == iconStandard &&
        other.pageHorizontalPadding == pageHorizontalPadding &&
        other.compactContentMaxWidth == compactContentMaxWidth &&
        other.readableContentMaxWidth == readableContentMaxWidth &&
        other.radiusMicro == radiusMicro &&
        other.radiusCompact == radiusCompact &&
        other.radiusSmall == radiusSmall &&
        other.radiusControl == radiusControl &&
        other.radiusCard == radiusCard &&
        other.radiusSection == radiusSection &&
        other.radiusOverlay == radiusOverlay &&
        other.radiusCapsule == radiusCapsule &&
        other.iconContainerSize == iconContainerSize &&
        other.motionFast == motionFast &&
        other.motionStandard == motionStandard &&
        other.motionSlow == motionSlow;
  }

  @override
  int get hashCode => Object.hashAll([
    subtleBorderAlpha,
    standardBorderAlpha,
    success,
    onSuccess,
    successContainer,
    onSuccessContainer,
    warning,
    onWarning,
    warningContainer,
    onWarningContainer,
    folderColor,
    textFileColor,
    imageFileColor,
    barGlassEnabled,
    headerBarStyle,
    menuBarStyle,
    buttonRadiusLevel,
    iconButtonRadiusLevel,
    badgeRadiusLevel,
    inputRadiusLevel,
    cardRadiusLevel,
    coverRadiusLevel,
    overlayRadiusLevel,
    toastRadiusLevel,
    pureBlack,
    highContrast,
    spaceMicro,
    spaceXxs,
    spaceTight,
    spaceXs,
    spaceSm,
    spaceMd,
    spaceLg,
    spaceXl,
    spaceXxl,
    minimumTapTarget,
    iconSmall,
    iconStandard,
    pageHorizontalPadding,
    compactContentMaxWidth,
    readableContentMaxWidth,
    radiusMicro,
    radiusCompact,
    radiusSmall,
    radiusControl,
    radiusCard,
    radiusSection,
    radiusOverlay,
    radiusCapsule,
    iconContainerSize,
    motionFast,
    motionStandard,
    motionSlow,
  ]);
}

Duration _lerpDuration(Duration a, Duration b, double t) {
  return Duration(
    microseconds: lerpDouble(a.inMicroseconds, b.inMicroseconds, t)!.round(),
  );
}
