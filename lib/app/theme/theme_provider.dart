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
  static const _barStyleKey = 'barStyle';
  static const _appThemeColorKey = 'appThemeColor';
  static const _customThemeColorKey = 'customThemeColor';
  static const _useSystemAccentColorKey = 'useSystemAccentColor';

  final _themeModeField = _PersistedField<ThemeMode>(ThemeMode.system);
  final _pureBlackThemeField = _PersistedField<bool>(false);
  final _barGlassEnabledField = _PersistedField<bool>(false);
  final _barStyleField = _PersistedField<AppBarStyle>(AppBarStyle.capsule);
  final _appThemeColorField = _PersistedField<ThemeAccentPreset>(
    ThemeAccentPreset.rose,
  );
  final _customThemeColorField = _PersistedField<int?>(null);
  final _useSystemAccentColorField = _PersistedField<bool>(false);
  List<_PersistedField<Object?>> get _allPersistedFields => [
    _themeModeField,
    _pureBlackThemeField,
    _barGlassEnabledField,
    _barStyleField,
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
  AppBarStyle get _barStyle => _barStyleField.value;
  set _barStyle(AppBarStyle v) => _barStyleField.value = v;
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
  AppBarStyle get barStyle => _barStyle;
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
        barStyle: _barStyle,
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

  static AppBarStyle readBarStyleSync() {
    final storedStyle = AppPreferences.getStringSync(_barStyleKey);
    return AppBarStyle.values.firstWhere(
      (style) => style.name == storedStyle,
      orElse: () => AppBarStyle.capsule,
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
      _barStyle = readBarStyleSync();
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

  Future<bool> setBarStyle(AppBarStyle value) => _commitFields(
    _barStyle == value
        ? const []
        : [
            (
              field: _barStyleField,
              key: _barStyleKey,
              pref: value.name,
              next: value,
            ),
          ],
    onVisualChange: _rebuildThemes,
  );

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
    final previousBarStyle = _barStyle;
    final previousColor = _appThemeColor;
    final previousCustom = _customThemeColorValue;
    final previousSystem = _useSystemAccentColor;
    _loadThemeSync();
    if (_themeMode == previousMode &&
        _pureBlackTheme == previousPureBlack &&
        _barGlassEnabled == previousBarGlass &&
        _barStyle == previousBarStyle &&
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
