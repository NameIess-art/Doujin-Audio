import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/persistence/app_preferences.dart';
import '../../core/persistence/persisted_state_reloader.dart';
import 'app_color_scheme.dart';
import 'app_design_tokens.dart';
import 'app_styles.dart';
import 'app_theme_builder.dart';

export 'app_color_scheme.dart';
export 'app_theme_builder.dart';
export 'app_typography.dart';

typedef ThemePreferenceWriter = Future<bool> Function(String key, Object value);

final class _PersistedField<T> {
  _PersistedField(this.value) : persisted = value;
  T value;
  T persisted;
  int mutation = 0;
  void syncPersisted() => persisted = value;
}

class ThemeProvider with ChangeNotifier implements PersistedStateReloader {
  static const _themeModeKey = 'themeMode';
  static const _pureBlackThemeKey = 'pureBlackTheme';
  static const _barGlassEnabledKey = 'barGlassEnabled';
  static const _legacyBarStyleKey = 'barStyle';
  static const _headerBarStyleKey = 'headerBarStyle';
  static const _menuBarStyleKey = 'menuBarStyle';
  static const _buttonRadiusLevelKey = 'buttonRadiusLevel';
  static const _iconButtonRadiusLevelKey = 'iconButtonRadiusLevel';
  static const _badgeRadiusLevelKey = 'badgeRadiusLevel';
  static const _inputRadiusLevelKey = 'inputRadiusLevel';
  static const _cardRadiusLevelKey = 'cardRadiusLevel';
  static const _coverRadiusLevelKey = 'coverRadiusLevel';
  static const _overlayRadiusLevelKey = 'overlayRadiusLevel';
  static const _toastRadiusLevelKey = 'toastRadiusLevel';
  static const _appThemeColorKey = 'appThemeColor';
  static const _customThemeColorKey = 'customThemeColor';
  static const _useSystemAccentColorKey = 'useSystemAccentColor';

  final _themeModeField = _PersistedField<ThemeMode>(ThemeMode.system);
  final _pureBlackThemeField = _PersistedField<bool>(false);
  final _barGlassEnabledField = _PersistedField<bool>(false);
  final _headerBarStyleField = _PersistedField<AppBarStyle>(
    AppBarStyle.capsule,
  );
  final _menuBarStyleField = _PersistedField<AppBarStyle>(AppBarStyle.capsule);
  final _buttonRadiusLevelField = _PersistedField<int>(
    AppShapeSettings.defaultButtonRadiusLevel,
  );
  final _iconButtonRadiusLevelField = _PersistedField<int>(
    AppShapeSettings.defaultIconButtonRadiusLevel,
  );
  final _badgeRadiusLevelField = _PersistedField<int>(
    AppShapeSettings.defaultBadgeRadiusLevel,
  );
  final _inputRadiusLevelField = _PersistedField<int>(
    AppShapeSettings.defaultInputRadiusLevel,
  );
  final _cardRadiusLevelField = _PersistedField<int>(
    AppShapeSettings.defaultCardRadiusLevel,
  );
  final _coverRadiusLevelField = _PersistedField<int>(
    AppShapeSettings.defaultCoverRadiusLevel,
  );
  final _overlayRadiusLevelField = _PersistedField<int>(
    AppShapeSettings.defaultOverlayRadiusLevel,
  );
  final _toastRadiusLevelField = _PersistedField<int>(
    AppShapeSettings.defaultToastRadiusLevel,
  );
  final _appThemeColorField = _PersistedField<ThemeAccentPreset>(
    ThemeAccentPreset.rose,
  );
  final _customThemeColorField = _PersistedField<int?>(null);
  final _useSystemAccentColorField = _PersistedField<bool>(false);
  List<_PersistedField<Object?>> get _allPersistedFields => [
    _themeModeField,
    _pureBlackThemeField,
    _barGlassEnabledField,
    _headerBarStyleField,
    _menuBarStyleField,
    _buttonRadiusLevelField,
    _iconButtonRadiusLevelField,
    _badgeRadiusLevelField,
    _inputRadiusLevelField,
    _cardRadiusLevelField,
    _coverRadiusLevelField,
    _overlayRadiusLevelField,
    _toastRadiusLevelField,
    _appThemeColorField,
    _customThemeColorField,
    _useSystemAccentColorField,
  ];
  ThemeMode get _themeMode => _themeModeField.value;
  set _themeMode(ThemeMode v) => _themeModeField.value = v;
  bool get _pureBlackTheme => _pureBlackThemeField.value;
  set _pureBlackTheme(bool v) => _pureBlackThemeField.value = v;
  bool get _barGlassEnabled => _barGlassEnabledField.value;
  set _barGlassEnabled(bool v) => _barGlassEnabledField.value = v;
  AppBarStyle get _headerBarStyle => _headerBarStyleField.value;
  set _headerBarStyle(AppBarStyle v) => _headerBarStyleField.value = v;
  AppBarStyle get _menuBarStyle => _menuBarStyleField.value;
  set _menuBarStyle(AppBarStyle v) => _menuBarStyleField.value = v;
  int get _buttonRadiusLevel => _buttonRadiusLevelField.value;
  set _buttonRadiusLevel(int v) => _buttonRadiusLevelField.value = v;
  int get _iconButtonRadiusLevel => _iconButtonRadiusLevelField.value;
  set _iconButtonRadiusLevel(int v) => _iconButtonRadiusLevelField.value = v;
  int get _badgeRadiusLevel => _badgeRadiusLevelField.value;
  set _badgeRadiusLevel(int v) => _badgeRadiusLevelField.value = v;
  int get _inputRadiusLevel => _inputRadiusLevelField.value;
  set _inputRadiusLevel(int v) => _inputRadiusLevelField.value = v;
  int get _cardRadiusLevel => _cardRadiusLevelField.value;
  set _cardRadiusLevel(int v) => _cardRadiusLevelField.value = v;
  int get _coverRadiusLevel => _coverRadiusLevelField.value;
  set _coverRadiusLevel(int v) => _coverRadiusLevelField.value = v;
  int get _overlayRadiusLevel => _overlayRadiusLevelField.value;
  set _overlayRadiusLevel(int v) => _overlayRadiusLevelField.value = v;
  int get _toastRadiusLevel => _toastRadiusLevelField.value;
  set _toastRadiusLevel(int v) => _toastRadiusLevelField.value = v;
  ThemeAccentPreset get _appThemeColor => _appThemeColorField.value;
  set _appThemeColor(ThemeAccentPreset v) => _appThemeColorField.value = v;
  int? get _customThemeColorValue => _customThemeColorField.value;
  set _customThemeColorValue(int? v) => _customThemeColorField.value = v;
  bool get _useSystemAccentColor => _useSystemAccentColorField.value;
  set _useSystemAccentColor(bool v) => _useSystemAccentColorField.value = v;
  Color? _systemAccentColor;
  final ValueNotifier<Color?> _systemAccentColorNotifier =
      ValueNotifier<Color?>(null);
  int _reloadGeneration = 0;
  bool _disposed = false;
  final Map<(TargetPlatform, Brightness, bool, bool), ThemeData> _themeCache =
      <(TargetPlatform, Brightness, bool, bool), ThemeData>{};
  int? _lightWindowBorderColor;
  int? _darkWindowBorderColor;

  ThemeMode get themeMode => _themeMode;
  bool get pureBlackTheme => _pureBlackTheme;
  bool get barGlassEnabled => _barGlassEnabled;
  AppBarStyle get headerBarStyle => _headerBarStyle;
  AppBarStyle get menuBarStyle => _menuBarStyle;
  int get buttonRadiusLevel => _buttonRadiusLevel;
  int get iconButtonRadiusLevel => _iconButtonRadiusLevel;
  int get badgeRadiusLevel => _badgeRadiusLevel;
  int get inputRadiusLevel => _inputRadiusLevel;
  int get cardRadiusLevel => _cardRadiusLevel;
  int get coverRadiusLevel => _coverRadiusLevel;
  int get overlayRadiusLevel => _overlayRadiusLevel;
  int get toastRadiusLevel => _toastRadiusLevel;
  AppShapeSettings get shapeSettings => AppShapeSettings(
    headerBarStyle: _headerBarStyle,
    menuBarStyle: _menuBarStyle,
    buttonRadiusLevel: _buttonRadiusLevel,
    iconButtonRadiusLevel: _iconButtonRadiusLevel,
    badgeRadiusLevel: _badgeRadiusLevel,
    inputRadiusLevel: _inputRadiusLevel,
    cardRadiusLevel: _cardRadiusLevel,
    coverRadiusLevel: _coverRadiusLevel,
    overlayRadiusLevel: _overlayRadiusLevel,
    toastRadiusLevel: _toastRadiusLevel,
  );
  bool get hasCustomShapeSettings => !shapeSettings.isDefault;
  ThemeAccentPreset get appThemeColor => _appThemeColor;
  int? get customThemeColorValue => _customThemeColorValue;
  Color? get customThemeColor => _customThemeColorValue == null
      ? null
      : Color(_customThemeColorValue!);
  bool get useSystemAccentColor => _useSystemAccentColor;
  Color? get systemAccentColor => _systemAccentColor;
  ValueListenable<Color?> get systemAccentColorListenable =>
      _systemAccentColorNotifier;

  /// Active non-preset seed color when following system accent or custom color.
  Color? get activeCustomSeedColor {
    if (_useSystemAccentColor && _systemAccentColor != null) {
      return _systemAccentColor;
    }
    final custom = _customThemeColorValue;
    return custom == null ? null : Color(custom);
  }

  /// Closest preset family used by native cold-start splash / window surfaces.
  ThemeAccentPreset get effectiveStartupPreset {
    final seed = activeCustomSeedColor;
    return seed == null ? _appThemeColor : nearestStartupPresetForColor(seed);
  }

  ThemeData get lightTheme =>
      _themeForKey(Brightness.light, highContrast: false);
  ThemeData get darkTheme =>
      _themeForKey(Brightness.dark, highContrast: false);
  ThemeData get highContrastLightTheme =>
      _themeForKey(Brightness.light, highContrast: true);
  ThemeData get highContrastDarkTheme =>
      _themeForKey(Brightness.dark, highContrast: true);

  ThemeData darkThemeFor({
    bool highContrast = false,
    Locale? locale,
    TargetPlatform? platform,
  }) => _themeForKey(
    Brightness.dark,
    highContrast: highContrast,
    locale: locale,
    platform: platform,
  );

  ThemeData themeFor(
    Brightness platformBrightness, {
    required bool highContrast,
    Locale? locale,
    TargetPlatform? platform,
  }) {
    final brightness = switch (_themeMode) {
      ThemeMode.light => Brightness.light,
      ThemeMode.dark => Brightness.dark,
      ThemeMode.system => platformBrightness,
    };
    return _themeForKey(
      brightness,
      highContrast: highContrast,
      locale: locale,
      platform: platform,
    );
  }

  ThemeData _themeForKey(
    Brightness brightness, {
    required bool highContrast,
    Locale? locale,
    TargetPlatform? platform,
  }) {
    final resolvedPlatform = platform ?? defaultTargetPlatform;
    final preferJapaneseFallback =
        resolvedPlatform == TargetPlatform.windows &&
        locale?.languageCode == 'ja';
    final key = (
      resolvedPlatform,
      brightness,
      highContrast,
      preferJapaneseFallback,
    );
    return _themeCache.putIfAbsent(
      key,
      () => buildAppTheme(
        scheme: _colorSchemeFor(brightness, highContrast: highContrast),
        platform: resolvedPlatform,
        pureBlack: _pureBlackTheme,
        barGlassEnabled: _barGlassEnabled,
        shapeSettings: shapeSettings,
        highContrast: highContrast,
        locale: locale,
      ),
    );
  }

  Map<String, int> playbackWidgetColors({
    required bool highContrast,
    ColorScheme? lightCover,
    ColorScheme? darkCover,
  }) {
    final colors = <String, int>{};
    void addPalette(String prefix, Brightness brightness) {
      final cover = brightness == Brightness.light ? lightCover : darkCover;
      final scheme =
          cover ?? _colorSchemeFor(brightness, highContrast: highContrast);
      final black = _pureBlackTheme && brightness == Brightness.dark;
      final baseTokens = brightness == Brightness.dark
          ? (highContrast
                ? AppDesignTokens.highContrastDark
                : AppDesignTokens.dark)
          : (highContrast
                ? AppDesignTokens.highContrastLight
                : AppDesignTokens.light);
      final tokens = baseTokens.copyWith(pureBlack: black);
      final surface = black || cover != null
          ? scheme.surface
          : appFloatingSurfaceColor(scheme);
      colors['${prefix}Surface'] = surface.toARGB32().toSigned(32);
      colors['${prefix}Border'] = appOverlayBorderColor(
        scheme,
        tokens,
        elevated: true,
      ).toARGB32().toSigned(32);
      final soft = Color.alphaBlend(
        scheme.primary.withValues(
          alpha: brightness == Brightness.dark ? 0.14 : 0.10,
        ),
        scheme.surfaceContainerHigh,
      );
      colors['${prefix}Soft'] = soft.toARGB32().toSigned(32);
      colors['${prefix}Title'] = scheme.onSurface.toARGB32().toSigned(32);
      colors['${prefix}Subtitle'] = scheme.onSurfaceVariant
          .toARGB32()
          .toSigned(32);
      colors['${prefix}Primary'] = scheme.primary.toARGB32().toSigned(32);
      colors['${prefix}OnPrimary'] = scheme.onPrimary.toARGB32().toSigned(32);
    }

    addPalette('light', Brightness.light);
    addPalette('dark', Brightness.dark);
    return colors;
  }

  /// Computes the Windows window border RGB value for [brightness] without
  /// building the full [ThemeData] for an inactive brightness.
  int windowBorderColorFor(Brightness brightness) {
    final cached = brightness == Brightness.dark
        ? _darkWindowBorderColor
        : _lightWindowBorderColor;
    if (cached != null) return cached;
    final platform = defaultTargetPlatform;
    final cachedTheme =
        _themeCache[(platform, brightness, false, false)] ??
        _themeCache[(platform, brightness, false, true)];
    final colors = cachedTheme?.colorScheme ?? _colorSchemeFor(brightness);
    final border = Color.alphaBlend(
      colors.outlineVariant.withValues(
        alpha: colors.brightness == Brightness.dark ? 0.45 : 0.65,
      ),
      colors.surface,
    );
    final value = border.toARGB32() & 0xffffff;
    if (brightness == Brightness.dark) {
      _darkWindowBorderColor = value;
    } else {
      _lightWindowBorderColor = value;
    }
    return value;
  }

  ThemeProvider({
    ThemePreferenceWriter? preferenceWriter,
    bool loadPersistedState = true,
  }) : _preferenceWriter = preferenceWriter ?? _writePreference {
    _loadThemeSync(readPreferences: loadPersistedState);
  }

  final ThemePreferenceWriter _preferenceWriter;
  Future<void> _preferenceWriteTail = Future<void>.value();
  final _pendingPreferenceWrites = <Future<bool>>{};

  /// Captures current writes so later changes cannot extend a backup barrier.
  Future<void> flushPendingWrites() async {
    final results = await Future.wait(_pendingPreferenceWrites.toList());
    if (results.contains(false)) {
      throw StateError('theme_preferences_write_failed');
    }
  }

  static Future<bool> _writePreference(String key, Object value) {
    return switch (value) {
      String stringValue => AppPreferences.setString(key, stringValue),
      bool boolValue => AppPreferences.setBool(key, boolValue),
      int intValue => AppPreferences.setInt(key, intValue),
      _ => Future<bool>.value(false),
    };
  }

  Future<bool> _writeInOrder(Future<bool> Function() operation) {
    final write = _preferenceWriteTail.then((_) => operation());
    _pendingPreferenceWrites.add(write);
    _preferenceWriteTail = write.then<void>(
      (_) => _pendingPreferenceWrites.remove(write),
      onError: (Object _, StackTrace _) =>
          _pendingPreferenceWrites.remove(write),
    );
    return write;
  }

  static ThemeMode readThemeModeSync() {
    final storedMode = AppPreferences.getStringSync(_themeModeKey);
    return ThemeMode.values.firstWhere(
      (mode) => mode.name == storedMode,
      orElse: () => ThemeMode.system,
    );
  }

  static AppBarStyle? _parseBarStyle(String? stored) {
    if (stored == null) return null;
    for (final style in AppBarStyle.values) {
      if (style.name == stored) return style;
    }
    return null;
  }

  static AppShapeSettings readShapeSettingsSync() {
    final legacyStyle = _parseBarStyle(
      AppPreferences.getStringSync(_legacyBarStyleKey),
    );
    final base = legacyStyle == AppBarStyle.classic
        ? AppShapeSettings.classicSoft
        : AppShapeSettings.defaults;
    final header =
        _parseBarStyle(AppPreferences.getStringSync(_headerBarStyleKey)) ??
        base.headerBarStyle;
    final menu =
        _parseBarStyle(AppPreferences.getStringSync(_menuBarStyleKey)) ??
        base.menuBarStyle;
    final button = (AppPreferences.getIntSync(_buttonRadiusLevelKey) ??
            base.buttonRadiusLevel)
        .clamp(0, AppShapeSettings.maxButtonRadiusLevel);
    final iconButton = (AppPreferences.getIntSync(_iconButtonRadiusLevelKey) ??
            base.iconButtonRadiusLevel)
        .clamp(0, AppShapeSettings.maxIconButtonRadiusLevel);
    final badge = (AppPreferences.getIntSync(_badgeRadiusLevelKey) ??
            base.badgeRadiusLevel)
        .clamp(0, AppShapeSettings.maxBadgeRadiusLevel);
    final input = (AppPreferences.getIntSync(_inputRadiusLevelKey) ??
            base.inputRadiusLevel)
        .clamp(0, AppShapeSettings.maxInputRadiusLevel);
    final card = (AppPreferences.getIntSync(_cardRadiusLevelKey) ??
            base.cardRadiusLevel)
        .clamp(0, AppShapeSettings.maxCardRadiusLevel);
    final cover = (AppPreferences.getIntSync(_coverRadiusLevelKey) ??
            base.coverRadiusLevel)
        .clamp(0, AppShapeSettings.maxCoverRadiusLevel);
    final overlay = (AppPreferences.getIntSync(_overlayRadiusLevelKey) ??
            base.overlayRadiusLevel)
        .clamp(0, AppShapeSettings.maxOverlayRadiusLevel);
    final toast = (AppPreferences.getIntSync(_toastRadiusLevelKey) ??
            base.toastRadiusLevel)
        .clamp(0, AppShapeSettings.maxToastRadiusLevel);
    return AppShapeSettings(
      headerBarStyle: header,
      menuBarStyle: menu,
      buttonRadiusLevel: button,
      iconButtonRadiusLevel: iconButton,
      badgeRadiusLevel: badge,
      inputRadiusLevel: input,
      cardRadiusLevel: card,
      coverRadiusLevel: cover,
      overlayRadiusLevel: overlay,
      toastRadiusLevel: toast,
    );
  }

  static ThemeAccentPreset readAppThemeColorSync() {
    final storedColor = AppPreferences.getStringSync(_appThemeColorKey);
    final migrated = switch (storedColor) {
      'coral' => 'red',
      'lavender' => 'purple',
      'periwinkle' => 'indigo',
      'mint' => 'teal',
      'lightGreen' => 'green',
      'lime' => 'olive',
      'amber' => 'yellow',
      'peach' => 'brown',
      _ => storedColor,
    };
    return ThemeAccentPreset.values.firstWhere(
      (preset) => preset.name == migrated,
      orElse: () => ThemeAccentPreset.rose,
    );
  }

  static int? readCustomThemeColorSync() {
    final stored = AppPreferences.getIntSync(_customThemeColorKey);
    if (stored == null || stored == 0) return null;
    return stored | 0xFF000000;
  }

  void _loadThemeSync({bool readPreferences = true}) {
    if (readPreferences) {
      _themeMode = readThemeModeSync();
      _pureBlackTheme = AppPreferences.getBoolSync(_pureBlackThemeKey) ?? false;
      _barGlassEnabled =
          AppPreferences.getBoolSync(_barGlassEnabledKey) ?? false;
      final shapes = readShapeSettingsSync();
      _headerBarStyle = shapes.headerBarStyle;
      _menuBarStyle = shapes.menuBarStyle;
      _buttonRadiusLevel = shapes.buttonRadiusLevel;
      _iconButtonRadiusLevel = shapes.iconButtonRadiusLevel;
      _badgeRadiusLevel = shapes.badgeRadiusLevel;
      _inputRadiusLevel = shapes.inputRadiusLevel;
      _cardRadiusLevel = shapes.cardRadiusLevel;
      _coverRadiusLevel = shapes.coverRadiusLevel;
      _overlayRadiusLevel = shapes.overlayRadiusLevel;
      _toastRadiusLevel = shapes.toastRadiusLevel;
      _appThemeColor = readAppThemeColorSync();
      _customThemeColorValue = readCustomThemeColorSync();
      _useSystemAccentColor =
          AppPreferences.getBoolSync(_useSystemAccentColorKey) ?? false;
    }
    for (final field in _allPersistedFields) {
      field.syncPersisted();
    }
  }

  void _notifyIfActive() {
    if (!_disposed) notifyListeners();
  }

  void _bumpAllMutations() {
    for (final field in _allPersistedFields) {
      field.mutation++;
    }
  }

  void setSystemAccentColor(Color? color) {
    if (_disposed) return;
    final normalized = color == null
        ? null
        : Color(color.toARGB32() | 0xFF000000);
    if (_systemAccentColor == normalized) return;
    _systemAccentColor = normalized;
    _systemAccentColorNotifier.value = normalized;
    if (!_useSystemAccentColor) return;
    _rebuildThemes();
    _notifyIfActive();
  }

  @override
  void dispose() {
    _disposed = true;
    _systemAccentColorNotifier.dispose();
    super.dispose();
  }

  Future<bool> _commitFields(
    List<({_PersistedField<Object?> field, String key, Object pref, Object? next})>
    changes, {
    VoidCallback? onVisualChange,
  }) async {
    if (_disposed) return false;
    if (changes.isEmpty) return true;
    final reloadGeneration = _reloadGeneration;
    final mutations = [for (final c in changes) ++c.field.mutation];
    for (final c in changes) {
      c.field.value = c.next;
    }
    // Queue the entire operation, including compensation, before notifying
    // listeners that may synchronously enqueue another theme change.
    final write = _writeInOrder(() async {
      final platformWriter = _preferenceWriter == _writePreference;
      final previous = <Object?>[];
      var written = 0;
      for (final c in changes) {
        // Capture raw values so absent keys and legacy preset names survive.
        previous.add(
          platformWriter
              ? switch (c.pref) {
                  String() => AppPreferences.getStringSync(c.key),
                  bool() => AppPreferences.getBoolSync(c.key),
                  int() => AppPreferences.getIntSync(c.key),
                  _ => throw StateError('Unsupported theme preference'),
                }
              : switch (c.field.persisted) {
                  Enum value => value.name,
                  null => 0,
                  Object value => value,
                },
        );
        if (!await _preferenceWriter(c.key, c.pref)) break;
        written++;
      }
      final saved = written == changes.length;
      if (reloadGeneration != _reloadGeneration) return saved;
      if (saved) {
        for (final c in changes) {
          c.field.persisted = c.next;
        }
        return true;
      }

      // SharedPreferences updates its memory cache even on a rejected write.
      // Restore that key too when using the platform writer.
      final last = platformWriter ? written : written - 1;
      for (var i = last; i >= 0; i--) {
        if (reloadGeneration != _reloadGeneration) return false;
        final c = changes[i];
        if (mutations[i] != c.field.mutation) {
          if (i < written) c.field.persisted = c.next;
          continue;
        }
        final value = previous[i];
        final restored = value == null
            ? await AppPreferences.remove(c.key)
            : await _preferenceWriter(c.key, value);
        if (!restored && i < written) c.field.persisted = c.next;
      }
      var rolledBack = false;
      for (var i = 0; i < changes.length; i++) {
        final field = changes[i].field;
        if (mutations[i] == field.mutation && field.value != field.persisted) {
          field.value = field.persisted;
          rolledBack = true;
        }
      }
      if (rolledBack) {
        onVisualChange?.call();
        _notifyIfActive();
      }
      return false;
    });
    onVisualChange?.call();
    _notifyIfActive();
    return write;
  }

  Future<bool> setThemeMode(ThemeMode value) => _commitFields(
    _themeMode == value
        ? const []
        : [
            (
              field: _themeModeField,
              key: _themeModeKey,
              pref: value.name,
              next: value,
            ),
          ],
  );

  Future<bool> setPureBlackTheme(bool value) => _commitFields(
    _pureBlackTheme == value
        ? const []
        : [
            (
              field: _pureBlackThemeField,
              key: _pureBlackThemeKey,
              pref: value,
              next: value,
            ),
          ],
    onVisualChange: () {
      _themeCache.removeWhere((key, _) => key.$2 == Brightness.dark);
      _darkWindowBorderColor = null;
    },
  );

  Future<bool> setBarGlassEnabled(bool value) => _commitFields(
    _barGlassEnabled == value
        ? const []
        : [
            (
              field: _barGlassEnabledField,
              key: _barGlassEnabledKey,
              pref: value,
              next: value,
            ),
          ],
    onVisualChange: _rebuildThemes,
  );

  Future<bool> setHeaderBarStyle(AppBarStyle value) => _commitFields(
    _headerBarStyle == value
        ? const []
        : [
            (
              field: _headerBarStyleField,
              key: _headerBarStyleKey,
              pref: value.name,
              next: value,
            ),
          ],
    onVisualChange: _rebuildThemes,
  );

  Future<bool> setMenuBarStyle(AppBarStyle value) => _commitFields(
    _menuBarStyle == value
        ? const []
        : [
            (
              field: _menuBarStyleField,
              key: _menuBarStyleKey,
              pref: value.name,
              next: value,
            ),
          ],
    onVisualChange: _rebuildThemes,
  );

  Future<bool> setButtonRadiusLevel(int value) {
    final clamped = value.clamp(0, AppShapeSettings.maxButtonRadiusLevel);
    return _commitFields(
      _buttonRadiusLevel == clamped
          ? const []
          : [
              (
                field: _buttonRadiusLevelField,
                key: _buttonRadiusLevelKey,
                pref: clamped,
                next: clamped,
              ),
            ],
      onVisualChange: _rebuildThemes,
    );
  }

  Future<bool> setIconButtonRadiusLevel(int value) {
    final clamped = value.clamp(0, AppShapeSettings.maxIconButtonRadiusLevel);
    return _commitFields(
      _iconButtonRadiusLevel == clamped
          ? const []
          : [
              (
                field: _iconButtonRadiusLevelField,
                key: _iconButtonRadiusLevelKey,
                pref: clamped,
                next: clamped,
              ),
            ],
      onVisualChange: _rebuildThemes,
    );
  }

  Future<bool> setBadgeRadiusLevel(int value) {
    final clamped = value.clamp(0, AppShapeSettings.maxBadgeRadiusLevel);
    return _commitFields(
      _badgeRadiusLevel == clamped
          ? const []
          : [
              (
                field: _badgeRadiusLevelField,
                key: _badgeRadiusLevelKey,
                pref: clamped,
                next: clamped,
              ),
            ],
      onVisualChange: _rebuildThemes,
    );
  }

  Future<bool> setInputRadiusLevel(int value) {
    final clamped = value.clamp(0, AppShapeSettings.maxInputRadiusLevel);
    return _commitFields(
      _inputRadiusLevel == clamped
          ? const []
          : [
              (
                field: _inputRadiusLevelField,
                key: _inputRadiusLevelKey,
                pref: clamped,
                next: clamped,
              ),
            ],
      onVisualChange: _rebuildThemes,
    );
  }

  Future<bool> setCardRadiusLevel(int value) {
    final clamped = value.clamp(0, AppShapeSettings.maxCardRadiusLevel);
    return _commitFields(
      _cardRadiusLevel == clamped
          ? const []
          : [
              (
                field: _cardRadiusLevelField,
                key: _cardRadiusLevelKey,
                pref: clamped,
                next: clamped,
              ),
            ],
      onVisualChange: _rebuildThemes,
    );
  }

  Future<bool> setCoverRadiusLevel(int value) {
    final clamped = value.clamp(0, AppShapeSettings.maxCoverRadiusLevel);
    return _commitFields(
      _coverRadiusLevel == clamped
          ? const []
          : [
              (
                field: _coverRadiusLevelField,
                key: _coverRadiusLevelKey,
                pref: clamped,
                next: clamped,
              ),
            ],
      onVisualChange: _rebuildThemes,
    );
  }

  Future<bool> setOverlayRadiusLevel(int value) {
    final clamped = value.clamp(0, AppShapeSettings.maxOverlayRadiusLevel);
    return _commitFields(
      _overlayRadiusLevel == clamped
          ? const []
          : [
              (
                field: _overlayRadiusLevelField,
                key: _overlayRadiusLevelKey,
                pref: clamped,
                next: clamped,
              ),
            ],
      onVisualChange: _rebuildThemes,
    );
  }

  Future<bool> setToastRadiusLevel(int value) {
    final clamped = value.clamp(0, AppShapeSettings.maxToastRadiusLevel);
    return _commitFields(
      _toastRadiusLevel == clamped
          ? const []
          : [
              (
                field: _toastRadiusLevelField,
                key: _toastRadiusLevelKey,
                pref: clamped,
                next: clamped,
              ),
            ],
      onVisualChange: _rebuildThemes,
    );
  }

  Future<bool> setShapeSettings(AppShapeSettings value) {
    final changes =
        <({_PersistedField<Object?> field, String key, Object pref, Object? next})>[
          if (_headerBarStyle != value.headerBarStyle)
            (
              field: _headerBarStyleField,
              key: _headerBarStyleKey,
              pref: value.headerBarStyle.name,
              next: value.headerBarStyle,
            ),
          if (_menuBarStyle != value.menuBarStyle)
            (
              field: _menuBarStyleField,
              key: _menuBarStyleKey,
              pref: value.menuBarStyle.name,
              next: value.menuBarStyle,
            ),
          if (_buttonRadiusLevel != value.buttonRadiusLevel)
            (
              field: _buttonRadiusLevelField,
              key: _buttonRadiusLevelKey,
              pref: value.buttonRadiusLevel,
              next: value.buttonRadiusLevel,
            ),
          if (_iconButtonRadiusLevel != value.iconButtonRadiusLevel)
            (
              field: _iconButtonRadiusLevelField,
              key: _iconButtonRadiusLevelKey,
              pref: value.iconButtonRadiusLevel,
              next: value.iconButtonRadiusLevel,
            ),
          if (_badgeRadiusLevel != value.badgeRadiusLevel)
            (
              field: _badgeRadiusLevelField,
              key: _badgeRadiusLevelKey,
              pref: value.badgeRadiusLevel,
              next: value.badgeRadiusLevel,
            ),
          if (_inputRadiusLevel != value.inputRadiusLevel)
            (
              field: _inputRadiusLevelField,
              key: _inputRadiusLevelKey,
              pref: value.inputRadiusLevel,
              next: value.inputRadiusLevel,
            ),
          if (_cardRadiusLevel != value.cardRadiusLevel)
            (
              field: _cardRadiusLevelField,
              key: _cardRadiusLevelKey,
              pref: value.cardRadiusLevel,
              next: value.cardRadiusLevel,
            ),
          if (_coverRadiusLevel != value.coverRadiusLevel)
            (
              field: _coverRadiusLevelField,
              key: _coverRadiusLevelKey,
              pref: value.coverRadiusLevel,
              next: value.coverRadiusLevel,
            ),
          if (_overlayRadiusLevel != value.overlayRadiusLevel)
            (
              field: _overlayRadiusLevelField,
              key: _overlayRadiusLevelKey,
              pref: value.overlayRadiusLevel,
              next: value.overlayRadiusLevel,
            ),
          if (_toastRadiusLevel != value.toastRadiusLevel)
            (
              field: _toastRadiusLevelField,
              key: _toastRadiusLevelKey,
              pref: value.toastRadiusLevel,
              next: value.toastRadiusLevel,
            ),
        ];
    return _commitFields(changes, onVisualChange: _rebuildThemes);
  }

  Future<bool> resetShapeSettings() =>
      setShapeSettings(AppShapeSettings.defaults);

  Future<bool> setAppThemeColor(ThemeAccentPreset value) {
    final clearingCustom = _customThemeColorValue != null;
    final clearingSystem = _useSystemAccentColor;
    if (_appThemeColor == value && !clearingCustom && !clearingSystem) {
      return Future<bool>.value(!_disposed);
    }
    return _commitFields([
      (
        field: _appThemeColorField,
        key: _appThemeColorKey,
        pref: value.name,
        next: value,
      ),
      if (clearingCustom)
        (
          field: _customThemeColorField,
          key: _customThemeColorKey,
          pref: 0,
          next: null,
        ),
      if (clearingSystem)
        (
          field: _useSystemAccentColorField,
          key: _useSystemAccentColorKey,
          pref: false,
          next: false,
        ),
    ], onVisualChange: _rebuildThemes);
  }

  Future<bool> setCustomThemeColor(Color? value) {
    final normalized = value == null ? null : (value.toARGB32() | 0xFF000000);
    final clearingSystem = normalized != null && _useSystemAccentColor;
    if (_customThemeColorValue == normalized && !clearingSystem) {
      return Future<bool>.value(!_disposed);
    }
    return _commitFields([
      (
        field: _customThemeColorField,
        key: _customThemeColorKey,
        pref: normalized ?? 0,
        next: normalized,
      ),
      if (clearingSystem)
        (
          field: _useSystemAccentColorField,
          key: _useSystemAccentColorKey,
          pref: false,
          next: false,
        ),
    ], onVisualChange: _rebuildThemes);
  }

  Future<bool> setUseSystemAccentColor(bool value) => _commitFields(
    _useSystemAccentColor == value
        ? const []
        : [
            (
              field: _useSystemAccentColorField,
              key: _useSystemAccentColorKey,
              pref: value,
              next: value,
            ),
          ],
    onVisualChange: _rebuildThemes,
  );

  @override
  Future<void> reloadPersistedState() async {
    if (_disposed) return;
    final generation = ++_reloadGeneration;
    _bumpAllMutations();
    if (_pendingPreferenceWrites.isNotEmpty) {
      await _preferenceWriteTail;
      if (_disposed || generation != _reloadGeneration) return;
    }
    final previousMode = _themeMode;
    final previousPureBlack = _pureBlackTheme;
    final previousBarGlass = _barGlassEnabled;
    final previousShapes = shapeSettings;
    final previousColor = _appThemeColor;
    final previousCustom = _customThemeColorValue;
    final previousSystem = _useSystemAccentColor;
    _loadThemeSync();
    if (_themeMode == previousMode &&
        _pureBlackTheme == previousPureBlack &&
        _barGlassEnabled == previousBarGlass &&
        shapeSettings == previousShapes &&
        _appThemeColor == previousColor &&
        _customThemeColorValue == previousCustom &&
        _useSystemAccentColor == previousSystem) {
      return;
    }
    _rebuildThemes();
    _notifyIfActive();
  }

  void _rebuildThemes() {
    _themeCache.clear();
    _lightWindowBorderColor = null;
    _darkWindowBorderColor = null;
  }

  ColorScheme _colorSchemeFor(
    Brightness brightness, {
    bool highContrast = false,
  }) {
    final pureBlack = _pureBlackTheme && brightness == Brightness.dark;
    final customSeed = activeCustomSeedColor;
    if (customSeed != null) {
      return buildAppColorScheme(
        seedColor: customSeed,
        brightness: brightness,
        pureBlack: pureBlack,
        highContrast: highContrast,
      );
    }
    return _appThemeColor.colorScheme(
      brightness,
      pureBlack: pureBlack,
      highContrast: highContrast,
    );
  }
}
