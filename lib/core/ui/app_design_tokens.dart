import 'dart:ui';

import 'package:flutter/material.dart';

enum AppBarStyle { capsule, classic }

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
    this.barStyle = AppBarStyle.capsule,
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
    this.radiusMicro = defaultRadiusMicro,
    this.radiusCompact = defaultRadiusCompact,
    this.radiusSmall = defaultRadiusSmall,
    this.radiusControl = defaultRadiusControl,
    this.radiusCard = defaultRadiusCard,
    this.radiusSection = defaultRadiusSection,
    this.radiusOverlay = defaultRadiusOverlay,
    this.radiusCapsule = defaultRadiusCapsule,
    this.iconContainerSize = 36,
    this.motionFast = defaultMotionFast,
    this.motionStandard = defaultMotionStandard,
    this.motionSlow = defaultMotionSlow,
  });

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
  final AppBarStyle barStyle;
  final bool pureBlack;

  bool get isClassicBarStyle => barStyle == AppBarStyle.classic;

  double get classicRadiusMicro => radiusMicro;
  double get classicRadiusControl => radiusCompact;
  double get classicRadiusField => radiusSmall;
  double get classicRadiusSurface => radiusControl;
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
    AppBarStyle? barStyle,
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
      barStyle: barStyle ?? this.barStyle,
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
      radiusMicro: radiusMicro ?? this.radiusMicro,
      radiusCompact: radiusCompact ?? this.radiusCompact,
      radiusSmall: radiusSmall ?? this.radiusSmall,
      radiusControl: radiusControl ?? this.radiusControl,
      radiusCard: radiusCard ?? this.radiusCard,
      radiusSection: radiusSection ?? this.radiusSection,
      radiusOverlay: radiusOverlay ?? this.radiusOverlay,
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
      barStyle: t < 0.5 ? barStyle : other.barStyle,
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
        other.barStyle == barStyle &&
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
    barStyle,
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
