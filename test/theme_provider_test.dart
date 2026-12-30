import 'support/test_helpers.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_audio_features.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart';
import 'package:doujin_audio/core/widgets/subtitle_window_visual.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('widget palette matches app presets, custom seeds and pure black', () async {
    final provider = ThemeProvider(
      loadPersistedState: false,
      preferenceWriter: (_, _) async => true,
    );
    addTearDown(provider.dispose);
    void checkPalette() {
      for (final contrast in [false, true]) {
        final colors = provider.playbackWidgetColors(highContrast: contrast);
        for (final brightness in Brightness.values) {
          final theme = provider.themeFor(brightness, highContrast: contrast);
          final scheme = theme.colorScheme;
          final tokens = theme.extension<AppDesignTokens>()!;
          final prefix = brightness.name;
          final black = provider.pureBlackTheme && brightness == Brightness.dark;
          final expectedSurface = black
              ? scheme.surface
              : appFloatingSurfaceColor(scheme);
          expect(
            colors['${prefix}Surface'],
            expectedSurface.toARGB32().toSigned(32),
          );
          expect(
            colors['${prefix}Border'],
            appOverlayBorderColor(
              scheme,
              tokens,
              elevated: true,
            ).toARGB32().toSigned(32),
          );
          final expectedSoft = Color.alphaBlend(
            scheme.primary.withValues(
              alpha: brightness == Brightness.dark ? 0.14 : 0.10,
            ),
            scheme.surfaceContainerHigh,
          );
          expect(
            colors['${prefix}Soft'],
            expectedSoft.toARGB32().toSigned(32),
          );
          expect(
            appColorContrastRatio(scheme.primary, expectedSoft),
            greaterThanOrEqualTo(3.0),
          );
          expect(colors['${prefix}Primary'], scheme.primary.toARGB32().toSigned(32));
          expect(colors['${prefix}OnPrimary'], scheme.onPrimary.toARGB32().toSigned(32));
          expect(colors['${prefix}Title'], scheme.onSurface.toARGB32().toSigned(32));
          expect(colors['${prefix}Subtitle'], scheme.onSurfaceVariant.toARGB32().toSigned(32));
        }
      }
    }
    checkPalette();
    await provider.setAppThemeColor(ThemeAccentPreset.teal);
    checkPalette();
    await provider.setCustomThemeColor(const Color(0xFF9234AB));
    await provider.setPureBlackTheme(true);
    checkPalette();
    await provider.setUseSystemAccentColor(true);
    provider.setSystemAccentColor(Colors.orange);
    checkPalette();
  });

  testWidgets(
    'changing a digit preserves the position of adjacent text',
    (tester) async {
      await tester.runAsync(() async {
        final font = FontLoader('Outfit')
          ..addFont(rootBundle.load('assets/fonts/Outfit-Variable.ttf'));
        await font.load();
      });
      final provider = ThemeProvider(loadPersistedState: false);
      addTearDown(provider.dispose);

      const valueKey = ValueKey('changing_value');
      const unitKey = ValueKey('fixed_unit');
      double? previousUnitPosition;
      for (var digit = 0; digit <= 9; digit++) {
        await tester.pumpWidget(
          MaterialApp(
            theme: provider.lightTheme,
            home: Scaffold(
              body: Row(
                children: [
                  Text(
                    '01:0$digit',
                    key: valueKey,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const Text(' min', key: unitKey),
                ],
              ),
            ),
          ),
        );

        expect(
          DefaultTextStyle.of(
            tester.element(find.byKey(valueKey)),
          ).style.fontFeatures,
          contains(const FontFeature.tabularFigures()),
        );
        final unitPosition = tester.getTopLeft(find.byKey(unitKey)).dx;
        previousUnitPosition ??= unitPosition;
        expect(unitPosition, closeTo(previousUnitPosition, 0.001));
      }
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'typography uses tabular digits and platform sizes across themes and locales',
    (tester) async {
      final platform = defaultTargetPlatform;
      final provider = ThemeProvider(loadPersistedState: false);
      addTearDown(provider.dispose);
      final isWindows = platform == TargetPlatform.windows;
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        for (final locale in AppLanguageProvider.supportedLocales) {
          final lightTheme = provider.themeFor(
            Brightness.light,
            highContrast: false,
            locale: locale,
          );
          final darkTheme = provider.themeFor(
            Brightness.dark,
            highContrast: false,
            locale: locale,
          );
          await tester.pumpWidget(
            MaterialApp(
              locale: locale,
              supportedLocales: AppLanguageProvider.supportedLocales,
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              theme: lightTheme,
              darkTheme: darkTheme,
              themeMode: mode,
              home: const Scaffold(body: Text('音声・播放 / Playback 01:23')),
            ),
          );
          await tester.pumpAndSettle();

          final sample = find.byType(Text);
          final context = tester.element(sample);
          final themeData = Theme.of(context);
          final theme = themeData.textTheme;
          final expectedFallback = appFontFamilyFallbackFor(
            platform: platform,
            locale: locale,
          );
          expect(Localizations.localeOf(context), locale);
          expect(theme.bodyMedium!.fontFamily, 'Outfit');
          expect(theme.titleLarge!.fontFamily, 'Outfit');
          expect(theme.bodyMedium!.fontFamilyFallback, expectedFallback);
          expect(theme.titleLarge!.fontFamilyFallback, expectedFallback);
          expect(
            themeData.primaryTextTheme.bodyMedium!.fontFamilyFallback,
            expectedFallback,
          );
          expect(
            themeData.snackBarTheme.contentTextStyle!.fontFamilyFallback,
            expectedFallback,
          );
          expect(
            themeData.navigationRailTheme.selectedLabelTextStyle!
                .fontFamilyFallback,
            expectedFallback,
          );
          expect(theme.labelSmall!.fontSize, isWindows ? 12 : 11);
          expect(
            theme.displayLarge!.fontFeatures,
            contains(const FontFeature.tabularFigures()),
          );
          expect(
            themeData.primaryTextTheme.bodyMedium!.fontFeatures,
            contains(const FontFeature.tabularFigures()),
          );
          expect(
            theme.titleMedium!.fontWeight,
            isWindows ? FontWeight.w600 : FontWeight.w700,
          );
          expect(
            DefaultTextStyle.of(context).style.fontFamily,
            theme.bodyMedium!.fontFamily,
          );
          expect(
            DefaultTextStyle.of(context).style.fontFamilyFallback,
            expectedFallback,
          );
        }
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
    }),
  );

  test('Windows font fallback prioritizes language-matched CJK families', () {
    final zhFallback = appFontFamilyFallbackFor(
      platform: TargetPlatform.windows,
      locale: AppLanguageProvider.zhLocale,
    );
    final jaFallback = appFontFamilyFallbackFor(
      platform: TargetPlatform.windows,
      locale: const Locale('ja'),
    );
    final enFallback = appFontFamilyFallbackFor(
      platform: TargetPlatform.windows,
      locale: const Locale('en'),
    );
    expect(zhFallback, isNotNull);
    expect(zhFallback!.first, 'Microsoft YaHei UI');
    expect(enFallback, zhFallback);
    expect(jaFallback, isNotNull);
    expect(jaFallback!.first, 'Yu Gothic UI');
    expect(
      appFontFamilyFallbackFor(
        platform: TargetPlatform.android,
        locale: AppLanguageProvider.zhLocale,
      ),
      isNull,
    );
  });

  testWidgets(
    'pure black toggle invalidates dark locale theme caches without rebuilding light themes',
    (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      await AppPreferences.init();
      final provider = ThemeProvider();
      addTearDown(provider.dispose);

      final lightZh = provider.themeFor(
        Brightness.light,
        highContrast: false,
        locale: AppLanguageProvider.zhLocale,
      );
      final lightJa = provider.themeFor(
        Brightness.light,
        highContrast: false,
        locale: const Locale('ja'),
      );
      final darkJa = provider.darkThemeFor(locale: const Locale('ja'));
      expect(
        provider.themeFor(
          Brightness.light,
          highContrast: false,
          locale: AppLanguageProvider.zhLocale,
        ),
        same(lightZh),
      );
      expect(lightJa.textTheme.bodyMedium!.fontFamilyFallback!.first, 'Yu Gothic UI');
      expect(darkJa.textTheme.bodyMedium!.fontFamilyFallback!.first, 'Yu Gothic UI');

      expect(await provider.setPureBlackTheme(true), isTrue);
      expect(
        provider.themeFor(
          Brightness.light,
          highContrast: false,
          locale: AppLanguageProvider.zhLocale,
        ),
        same(lightZh),
      );
      expect(
        provider.themeFor(
          Brightness.light,
          highContrast: false,
          locale: const Locale('ja'),
        ),
        same(lightJa),
      );
      final pureBlackDarkJa = provider.darkThemeFor(locale: const Locale('ja'));
      expect(pureBlackDarkJa, isNot(same(darkJa)));
      expect(pureBlackDarkJa.colorScheme.surface, Colors.black);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    for (final featureRow in [false, true]) {
      testWidgets(
        '$platform ${featureRow ? 'feature' : 'settings'} switch uses row hover',
        (tester) async {
          final provider = ThemeProvider(loadPersistedState: false);
          addTearDown(provider.dispose);
          var value = false;
          var changes = 0;
          await tester.pumpWidget(
            MaterialApp(
              theme: provider.darkTheme.copyWith(platform: platform),
              home: Scaffold(
                body: Center(
                  child: StatefulBuilder(
                    builder: (context, setState) {
                      void onChanged(bool next) => setState(() {
                        value = next;
                        changes++;
                      });
                      return featureRow
                          ? FeatureSwitchTile(
                              title: 'Noise reduction',
                              subtitle: 'Reduce background noise',
                              icon: Icons.graphic_eq,
                              value: value,
                              onChanged: onChanged,
                            )
                          : SwitchListTile(
                              title: const Text('Noise reduction'),
                              value: value,
                              onChanged: onChanged,
                            );
                    },
                  ),
                ),
              ),
            ),
          );
          final toggle = find.byType(Switch);
          final overlay = SwitchTheme.of(tester.element(toggle)).overlayColor!;
          expect(overlay.resolve({WidgetState.hovered}), Colors.transparent);
          expect(overlay.resolve({WidgetState.focused}), isNull);
          expect(overlay.resolve({WidgetState.pressed}), Colors.transparent);
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: Offset.zero);
          await mouse.moveTo(tester.getCenter(toggle));
          await tester.pumpAndSettle();
          final dynamic controller = Material.of(
            tester.element(find.byType(InkWell)),
          );
          final highlights = (controller.debugInkFeatures as List<InkFeature>)
              .whereType<InkHighlight>()
              .where((feature) => feature.color.a > 0);
          expect(highlights, isNotEmpty);
          expect(
            tester.widget<InkWell>(find.byType(InkWell)).highlightShape,
            BoxShape.rectangle,
          );
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(value, isTrue);
          expect(changes, 1);
          await tester.tap(find.text('Noise reduction'));
          await tester.pumpAndSettle();
          expect(value, isFalse);
          expect(changes, 2);
          await mouse.removePointer();
        },
      );
    }
  }

  test(
    'selected switch thumb keeps clear contrast on hover, press, and focus across presets',
    () async {
      final provider = ThemeProvider(loadPersistedState: false);
      addTearDown(provider.dispose);
      for (final preset in ThemeAccentPreset.values) {
        await provider.setAppThemeColor(preset);
        for (final brightness in Brightness.values) {
          for (final highContrast in [false, true]) {
            final theme = provider.themeFor(
              brightness,
              highContrast: highContrast,
            );
            final cs = theme.colorScheme;
            final thumb = theme.switchTheme.thumbColor!;
            expect(thumb.resolve({WidgetState.selected}), cs.onPrimary);
            expect(thumb.resolve(const <WidgetState>{}), isNull);
            expect(
              thumb.resolve({WidgetState.selected, WidgetState.disabled}),
              isNull,
            );
            for (final interaction in [
              WidgetState.hovered,
              WidgetState.pressed,
              WidgetState.focused,
            ]) {
              final resolved = thumb.resolve({
                WidgetState.selected,
                interaction,
              });
              expect(resolved, isNotNull);
              expect(resolved, isNot(cs.primary));
              expect(
                appColorContrastRatio(resolved!, cs.primary),
                greaterThanOrEqualTo(4.5),
                reason:
                    '${preset.name} ${brightness.name} hc=$highContrast ${interaction.name}',
              );
            }
          }
        }
      }
    },
  );

  test(
    'theme flush captures submitted writes without waiting for later ones',
    () async {
      final firstGate = Completer<bool>();
      final laterGate = Completer<bool>();
      final provider = ThemeProvider(
        loadPersistedState: false,
        preferenceWriter: (key, value) =>
            key == 'themeMode' ? firstGate.future : laterGate.future,
      );
      addTearDown(provider.dispose);
      final first = provider.setThemeMode(ThemeMode.dark);
      final flushing = provider.flushPendingWrites();
      final later = provider.setPureBlackTheme(true);
      firstGate.complete(true);
      await flushing;
      expect(await first, isTrue);
      laterGate.complete(true);
      expect(await later, isTrue);
    },
  );

  test(
    'theme flush preserves failed saves while later writes recover',
    () async {
      final gate = Completer<bool>();
      final provider = ThemeProvider(
        loadPersistedState: false,
        preferenceWriter: (key, value) =>
            key == 'themeMode' ? gate.future : Future.value(true),
      );
      addTearDown(provider.dispose);
      final failed = provider.setThemeMode(ThemeMode.dark);
      final succeeding = provider.setPureBlackTheme(true);
      final flushing = expectLater(
        provider.flushPendingWrites(),
        throwsStateError,
      );
      gate.complete(false);
      expect(await failed, isFalse);
      expect(await succeeding, isTrue);
      await flushing;
      expect(provider.themeMode, ThemeMode.system);
      expect(provider.pureBlackTheme, isTrue);
      await provider.flushPendingWrites();
    },
  );

  test('defaults to system theme', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();

    final provider = ThemeProvider();
    expect(provider.themeMode, ThemeMode.system);
    expect(provider.appThemeColor, ThemeAccentPreset.rose);
    expect(provider.pureBlackTheme, isFalse);
    expect(provider.barGlassEnabled, isFalse);
    expect(
      provider.lightTheme.extension<AppDesignTokens>()!.barGlassEnabled,
      isFalse,
    );
    expect(
      provider.darkTheme.extension<AppDesignTokens>()!.barGlassEnabled,
      isFalse,
    );
    expect(ThemeAccentPreset.values, hasLength(16));
  });

  test(
    'bootstrap defaults load persisted theme only on initialization',
    () async {
      SharedPreferences.setMockInitialValues({
        'themeMode': 'dark',
        'appThemeColor': 'teal',
        'pureBlackTheme': true,
        'barGlassEnabled': true,
      });
      await AppPreferences.init();
      final provider = ThemeProvider(loadPersistedState: false);
      addTearDown(provider.dispose);
      expect(provider.themeMode, ThemeMode.system);
      expect(provider.appThemeColor, ThemeAccentPreset.rose);
      expect(provider.pureBlackTheme, false);
      expect(provider.barGlassEnabled, false);
      await provider.reloadPersistedState();
      expect(provider.themeMode, ThemeMode.dark);
      expect(provider.appThemeColor, ThemeAccentPreset.teal);
      expect(provider.pureBlackTheme, true);
      expect(provider.barGlassEnabled, true);
    },
  );

  testWidgets(
    'Windows hover tooltips use app floating surfaces across themes',
    (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      await AppPreferences.init();
      final provider = ThemeProvider();
      addTearDown(provider.dispose);
      await provider.setCustomThemeColor(Colors.teal);
      final themes = [
        provider.lightTheme,
        provider.darkTheme,
        provider.highContrastLightTheme,
        provider.highContrastDarkTheme,
      ];
      await provider.setPureBlackTheme(true);
      themes.add(provider.darkTheme);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      for (final theme in themes) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Center(
                child: IconButton(
                  tooltip: '播放 / Play 01',
                  onPressed: () {},
                  icon: const Icon(Icons.play_arrow),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await mouse.moveTo(tester.getCenter(find.byIcon(Icons.play_arrow)));
        await tester.pump(const Duration(milliseconds: 599));
        expect(find.text('播放 / Play 01'), findsNothing);
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pumpAndSettle();

        final label = find.text('播放 / Play 01');
        expect(label, findsOneWidget);
        final style = tester.widget<Text>(label).style!;
        expect(style.fontFamily, theme.textTheme.labelMedium!.fontFamily);
        expect(style.fontSize, theme.textTheme.labelMedium!.fontSize);
        expect(style.color, theme.colorScheme.onSurface);
        final surface = tester.widget<DecoratedBox>(
          find.ancestor(of: label, matching: find.byType(DecoratedBox)).first,
        );
        final decoration = surface.decoration as BoxDecoration;
        final tokens = theme.extension<AppDesignTokens>()!;
        expect(decoration.color, appFloatingSurfaceColor(theme.colorScheme));
        expect(
          decoration.borderRadius,
          BorderRadius.circular(tokens.radiusSmall),
        );
        expect(
          decoration.border,
          Border.all(
            color: appOverlayBorderColor(
              theme.colorScheme,
              tokens,
              elevated: true,
            ),
          ),
        );
        await mouse.moveTo(Offset.zero);
        await tester.pumpAndSettle();
        expect(label, findsNothing);
      }
    },
    variant: kWindowsPlatform,
  );

  testWidgets('touch long press does not show icon tooltips', (tester) async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    final theme = ThemeProvider().lightTheme;

    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Row(
            children: [
              IconButton(
                tooltip: 'Search',
                onPressed: () {},
                icon: const Icon(Icons.search),
              ),
              Tooltip(
                message: 'More',
                child: IconButton(
                  onPressed: () {},
                  icon: const Icon(Icons.more_horiz),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.byTooltip('Search'), findsOneWidget);
    expect(find.byTooltip('More'), findsOneWidget);
    await tester.longPress(find.byIcon(Icons.search));
    await tester.pump();
    expect(find.text('Search'), findsNothing);
    await tester.longPress(find.byIcon(Icons.more_horiz));
    await tester.pump();
    expect(find.text('More'), findsNothing);
  });

  test('theme presets cover core hues, monochrome black/white, and readable palettes', () {
    expect(ThemeAccentPreset.values, const <ThemeAccentPreset>[
      ThemeAccentPreset.red,
      ThemeAccentPreset.rose,
      ThemeAccentPreset.pink,
      ThemeAccentPreset.purple,
      ThemeAccentPreset.indigo,
      ThemeAccentPreset.blue,
      ThemeAccentPreset.sky,
      ThemeAccentPreset.cyan,
      ThemeAccentPreset.teal,
      ThemeAccentPreset.green,
      ThemeAccentPreset.olive,
      ThemeAccentPreset.yellow,
      ThemeAccentPreset.orange,
      ThemeAccentPreset.brown,
      ThemeAccentPreset.gray,
      ThemeAccentPreset.monochrome,
    ]);
    for (final preset in ThemeAccentPreset.values) {
      final lightScheme = preset.colorScheme(Brightness.light);
      final darkScheme = preset.colorScheme(Brightness.dark);
      expect(
        _contrastRatio(lightScheme.onPrimary, lightScheme.primary),
        greaterThan(4.5),
        reason: '${preset.name} light onPrimary contrast',
      );
      expect(
        _contrastRatio(darkScheme.onPrimary, darkScheme.primary),
        greaterThan(4.5),
        reason: '${preset.name} dark onPrimary contrast',
      );
      expect(
        lightScheme.surface,
        preset.bootstrapSurfaceColor(Brightness.light),
      );
      expect(
        lightScheme.surfaceContainerLowest.computeLuminance(),
        greaterThanOrEqualTo(lightScheme.surfaceContainerLow.computeLuminance()),
      );
      expect(
        lightScheme.surfaceContainerLow.computeLuminance(),
        greaterThan(lightScheme.surfaceContainer.computeLuminance()),
      );
      expect(
        lightScheme.surfaceContainer.computeLuminance(),
        greaterThan(lightScheme.surfaceContainerHigh.computeLuminance()),
      );
      expect(
        darkScheme.surfaceContainerLow.computeLuminance(),
        lessThan(darkScheme.surfaceContainer.computeLuminance()),
      );
      expect(
        darkScheme.surfaceContainer.computeLuminance(),
        lessThan(darkScheme.surfaceContainerHigh.computeLuminance()),
      );
      expect(
        darkScheme.surfaceContainerHigh.computeLuminance(),
        lessThan(darkScheme.surfaceContainerHighest.computeLuminance()),
      );
      if (preset == ThemeAccentPreset.gray) {
        expect(lightScheme.primary, const Color(0xFF5A6068));
        expect(darkScheme.primary, preset.primaryColor);
        continue;
      }
      if (preset == ThemeAccentPreset.monochrome) {
        expect(lightScheme.primary, const Color(0xFF141417));
        expect(lightScheme.onPrimary, const Color(0xFFFFFFFF));
        expect(darkScheme.primary, const Color(0xFFF5F5F7));
        expect(darkScheme.onPrimary, const Color(0xFF111114));
        expect(
          preset.colorScheme(Brightness.light, highContrast: true).primary,
          const Color(0xFF000000),
        );
        expect(
          preset.colorScheme(Brightness.dark, highContrast: true).primary,
          const Color(0xFFFFFFFF),
        );
        continue;
      }
      final generatedLightScheme = ColorScheme.fromSeed(
        seedColor: preset.lightSeedColor,
        dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
      );
      expect(lightScheme.primary, generatedLightScheme.primary);
      expect(lightScheme.primary, isNot(preset.primaryColor));
      expect(darkScheme.primary, preset.primaryColor);
    }
  });

  test('legacy persisted preset names migrate cleanly to new presets', () async {
    for (final (legacyName, expected) in const [
      ('coral', ThemeAccentPreset.red),
      ('lavender', ThemeAccentPreset.purple),
      ('periwinkle', ThemeAccentPreset.indigo),
      ('mint', ThemeAccentPreset.teal),
      ('lightGreen', ThemeAccentPreset.green),
      ('lime', ThemeAccentPreset.olive),
      ('amber', ThemeAccentPreset.yellow),
      ('peach', ThemeAccentPreset.brown),
    ]) {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'appThemeColor': legacyName,
      });
      await AppPreferences.init();
      expect(ThemeProvider.readAppThemeColorSync(), expected);
    }
  });

  test('loads and saves the current theme mode preference', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'themeMode': 'dark',
    });
    await AppPreferences.init();
    final provider = ThemeProvider();

    expect(provider.themeMode, ThemeMode.dark);

    await provider.setThemeMode(ThemeMode.light);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('themeMode'), 'light');
  });

  test('loads and saves pure black theme preference', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'pureBlackTheme': true,
    });
    await AppPreferences.init();
    final provider = ThemeProvider();

    expect(provider.pureBlackTheme, isTrue);

    await provider.setPureBlackTheme(false);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool('pureBlackTheme'), isFalse);
  });

  test('bar glass preference persists and updates both theme modes', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    final provider = ThemeProvider();
    addTearDown(provider.dispose);

    expect(await provider.setBarGlassEnabled(true), isTrue);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool('barGlassEnabled'), isTrue);
    final restored = ThemeProvider();
    addTearDown(restored.dispose);
    expect(restored.barGlassEnabled, isTrue);
    for (final theme in [restored.lightTheme, restored.darkTheme]) {
      final tokens = theme.extension<AppDesignTokens>()!;
      expect(tokens.barGlassEnabled, isTrue);
      expect(tokens.copyWith(success: Colors.red).barGlassEnabled, isTrue);
      final disabled = tokens.copyWith(barGlassEnabled: false);
      expect(tokens.lerp(disabled, 0).barGlassEnabled, isTrue);
      expect(tokens.lerp(disabled, 0.49).barGlassEnabled, isTrue);
      expect(tokens.lerp(disabled, 0.5).barGlassEnabled, isFalse);
      expect(disabled.lerp(tokens, 0).barGlassEnabled, isFalse);
    }

    expect(await provider.setBarGlassEnabled(false), isTrue);
    expect(preferences.getBool('barGlassEnabled'), isFalse);
    await restored.reloadPersistedState();
    expect(restored.barGlassEnabled, isFalse);
    expect(
      restored.lightTheme.extension<AppDesignTokens>()!.barGlassEnabled,
      isFalse,
    );
    expect(
      restored.darkTheme.extension<AppDesignTokens>()!.barGlassEnabled,
      isFalse,
    );
  });

  test(
    'modular shape settings persist, migrate legacy barStyle, lerp, reset, and roll back on failure',
    () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{
        'barStyle': 'classic',
      });
      await AppPreferences.init();
      final migrated = ThemeProvider();
      addTearDown(migrated.dispose);
      expect(migrated.shapeSettings, AppShapeSettings.classicSoft);
      expect(migrated.headerBarStyle, AppBarStyle.classic);
      expect(migrated.menuBarStyle, AppBarStyle.classic);
      expect(migrated.cardRadiusLevel, 1);
      expect(migrated.coverRadiusLevel, 1);
      expect(migrated.inputRadiusLevel, 1);
      expect(migrated.overlayRadiusLevel, 1);
      expect(migrated.toastRadiusLevel, 1);
      expect(migrated.buttonRadiusLevel, 3);
      expect(migrated.iconButtonRadiusLevel, 3);
      expect(migrated.badgeRadiusLevel, 3);

      SharedPreferences.setMockInitialValues(const <String, Object>{});
      await AppPreferences.init();
      final provider = ThemeProvider();
      addTearDown(provider.dispose);

      expect(provider.shapeSettings, AppShapeSettings.defaults);
      expect(provider.hasCustomShapeSettings, isFalse);
      final defaultTokens = provider.lightTheme.extension<AppDesignTokens>()!;
      expect(defaultTokens.isClassicHeaderBarStyle, isFalse);
      expect(defaultTokens.isClassicMenuBarStyle, isFalse);

      expect(await provider.setHeaderBarStyle(AppBarStyle.classic), isTrue);
      expect(await provider.setMenuBarStyle(AppBarStyle.capsule), isTrue);
      expect(await provider.setButtonRadiusLevel(1), isTrue);
      expect(await provider.setIconButtonRadiusLevel(2), isTrue);
      expect(await provider.setBadgeRadiusLevel(0), isTrue);
      expect(await provider.setInputRadiusLevel(3), isTrue);
      expect(await provider.setCardRadiusLevel(0), isTrue);
      expect(await provider.setCoverRadiusLevel(3), isTrue);
      expect(await provider.setOverlayRadiusLevel(3), isTrue);
      expect(await provider.setToastRadiusLevel(1), isTrue);

      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getString('headerBarStyle'), 'classic');
      expect(preferences.getInt('buttonRadiusLevel'), 1);
      expect(preferences.getInt('iconButtonRadiusLevel'), 2);
      expect(preferences.getInt('badgeRadiusLevel'), 0);
      expect(preferences.getInt('inputRadiusLevel'), 3);
      expect(preferences.getInt('cardRadiusLevel'), 0);
      expect(preferences.getInt('coverRadiusLevel'), 3);
      expect(preferences.getInt('overlayRadiusLevel'), 3);
      expect(preferences.getInt('toastRadiusLevel'), 1);

      final restored = ThemeProvider();
      addTearDown(restored.dispose);
      expect(restored.headerBarStyle, AppBarStyle.classic);
      expect(restored.menuBarStyle, AppBarStyle.capsule);
      expect(restored.buttonRadiusLevel, 1);
      expect(restored.iconButtonRadiusLevel, 2);
      expect(restored.badgeRadiusLevel, 0);
      expect(restored.inputRadiusLevel, 3);
      expect(restored.cardRadiusLevel, 0);
      expect(restored.coverRadiusLevel, 3);
      expect(restored.overlayRadiusLevel, 3);
      expect(restored.toastRadiusLevel, 1);
      expect(restored.hasCustomShapeSettings, isTrue);

      for (final theme in [restored.lightTheme, restored.darkTheme]) {
        final tokens = theme.extension<AppDesignTokens>()!;
        expect(tokens.isClassicHeaderBarStyle, isTrue);
        expect(tokens.isClassicMenuBarStyle, isFalse);
        expect(tokens.radiusCard, 6.0);
        expect(tokens.coverRadius, 12.0);
        expect(tokens.radiusControl, 16.0);
        expect(tokens.radiusOverlay, 26.0);
        expect(tokens.toastRadius, 10.0);
        expect(tokens.badgeRadius, 4.0);
        expect(
          tokens.buttonShape,
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.0)),
        );
        expect(
          tokens.iconButtonShape,
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.0)),
        );
        final capsule = tokens.copyWith(shapeSettings: AppShapeSettings.defaults);
        expect(tokens.lerp(capsule, 0.49).headerBarStyle, AppBarStyle.classic);
        expect(tokens.lerp(capsule, 0.5).headerBarStyle, AppBarStyle.capsule);
      }

      expect(await provider.resetShapeSettings(), isTrue);
      await restored.reloadPersistedState();
      expect(restored.shapeSettings, AppShapeSettings.defaults);

      final failing = ThemeProvider(preferenceWriter: (_, _) async => false);
      addTearDown(failing.dispose);
      expect(await failing.setHeaderBarStyle(AppBarStyle.classic), isFalse);
      expect(failing.headerBarStyle, AppBarStyle.capsule);
      expect(await failing.setShapeSettings(AppShapeSettings.classicCrisp), isFalse);
      expect(failing.shapeSettings, AppShapeSettings.defaults);
    },
  );

  test(
    'an older failed bar glass write keeps the latest optimistic value',
    () async {
      final writes = <Completer<bool>>[];
      final provider = ThemeProvider(
        loadPersistedState: false,
        preferenceWriter: (_, _) {
          final write = Completer<bool>();
          writes.add(write);
          return write.future;
        },
      );
      addTearDown(provider.dispose);
      final first = provider.setBarGlassEnabled(true);
      final second = provider.setBarGlassEnabled(false);
      final latest = provider.setBarGlassEnabled(true);
      await Future<void>.delayed(Duration.zero);
      expect(writes, hasLength(1));
      writes.first.complete(false);
      expect(await first, isFalse);
      expect(provider.barGlassEnabled, isTrue);
      await Future<void>.delayed(Duration.zero);
      writes[1].complete(false);
      expect(await second, isFalse);
      expect(provider.barGlassEnabled, isTrue);
      await Future<void>.delayed(Duration.zero);
      writes.last.complete(true);
      expect(await latest, isTrue);
      expect(
        provider.lightTheme.extension<AppDesignTokens>()!.barGlassEnabled,
        isTrue,
      );
    },
  );

  test(
    'failed preference writes roll back all optimistic theme changes',
    () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      await AppPreferences.init();
      final provider = ThemeProvider(preferenceWriter: (_, _) async => false);

      expect(await provider.setThemeMode(ThemeMode.dark), isFalse);
      expect(provider.themeMode, ThemeMode.system);

      expect(await provider.setAppThemeColor(ThemeAccentPreset.teal), isFalse);
      expect(provider.appThemeColor, ThemeAccentPreset.rose);

      expect(await provider.setPureBlackTheme(true), isFalse);
      expect(provider.pureBlackTheme, isFalse);

      expect(await provider.setBarGlassEnabled(true), isFalse);
      expect(provider.barGlassEnabled, isFalse);
      expect(
        provider.lightTheme.extension<AppDesignTokens>()!.barGlassEnabled,
        isFalse,
      );
    },
  );

  test(
    'an older failed theme write does not replace a newer success',
    () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      await AppPreferences.init();
      final writes = <Completer<bool>>[];
      final provider = ThemeProvider(
        preferenceWriter: (_, _) {
          final write = Completer<bool>();
          writes.add(write);
          return write.future;
        },
      );
      final older = provider.setThemeMode(ThemeMode.dark);
      final newer = provider.setThemeMode(ThemeMode.light);

      expect(provider.themeMode, ThemeMode.light);
      await Future<void>.delayed(Duration.zero);
      expect(writes, hasLength(1));
      writes.first.complete(false);
      expect(await older, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(provider.themeMode, ThemeMode.light);
      expect(writes, hasLength(2));

      writes.last.complete(true);
      expect(await newer, isTrue);
      expect(provider.themeMode, ThemeMode.light);
    },
  );

  test('light and dark themes expose the shared design tokens', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    final provider = ThemeProvider();

    final lightTokens = provider.lightTheme.extension<AppDesignTokens>()!;
    final darkTokens = provider.darkTheme.extension<AppDesignTokens>()!;

    expect(lightTokens, isNotNull);
    expect(darkTokens, isNotNull);
    expect(
      <double>[
        lightTokens.radiusSmall,
        lightTokens.radiusControl,
        lightTokens.radiusCard,
        lightTokens.radiusSection,
        lightTokens.radiusOverlay,
      ],
      <double>[8, 10, 12, 16, 20],
    );
    expect(lightTokens.radiusCard, darkTokens.radiusCard);
    expect(lightTokens.spaceXxs, 4);
    expect(lightTokens.spaceXxl, 32);
    expect(lightTokens.minimumTapTarget, 48);
    expect(lightTokens.success, isNot(darkTokens.success));
    expect(lightTokens.warning, isNot(darkTokens.warning));
    expect(lightTokens.folderColor, isNot(darkTokens.folderColor));
    expect(lightTokens.textFileColor, isNot(darkTokens.textFileColor));
    expect(lightTokens.imageFileColor, isNot(darkTokens.imageFileColor));
  });

  test('shared legacy radii use the compact corner scale', () {
    expect(
      <double>[
        AppRadius.micro,
        AppRadius.compact,
        AppRadius.small,
        AppRadius.medium,
        AppRadius.card,
        AppRadius.section,
        AppRadius.dialog,
      ],
      <double>[4, 6, 8, 10, 12, 16, 20],
    );
    final classicTokens = AppDesignTokens.light.copyWith(
      shapeSettings: AppShapeSettings.classicSoft,
    );
    expect(
      <double>[
        classicTokens.radiusMicro,
        classicTokens.radiusCompact,
        classicTokens.radiusSmall,
        classicTokens.radiusControl,
        classicTokens.radiusCard,
        classicTokens.radiusSection,
        classicTokens.radiusOverlay,
        classicTokens.radiusCapsule,
      ],
      <double>[4, 6, 6, 8, 10, 12, 16, 999],
    );
    expect(
      <double>[
        classicTokens.classicRadiusMicro,
        classicTokens.classicRadiusControl,
        classicTokens.classicRadiusField,
        classicTokens.classicRadiusSurface,
      ],
      <double>[4, 6, 8, 10],
    );
    final overriddenClassic = AppDesignTokens.light.copyWith(
      shapeSettings: AppShapeSettings.classicSoft,
      radiusCard: 9,
    );
    expect(overriddenClassic.radiusCard, 9);
    expect(overriddenClassic.radiusControl, 8);
    final backToCapsule = classicTokens.copyWith(
      shapeSettings: AppShapeSettings.defaults,
    );
    expect(backToCapsule.radiusCard, 12);
    expect(backToCapsule.radiusOverlay, 20);
    final midpoint = classicTokens.lerp(AppDesignTokens.light, 0.5);
    expect(midpoint.radiusMicro, closeTo(4.0, 1e-6));
    expect(midpoint.radiusCompact, closeTo(6.0, 1e-6));
    expect(midpoint.radiusSmall, closeTo(7.0, 1e-6));
    expect(midpoint.radiusControl, closeTo(9.0, 1e-6));
    expect(midpoint.radiusCard, closeTo(11.0, 1e-6));
    expect(midpoint.radiusSection, closeTo(14.0, 1e-6));
    expect(midpoint.radiusOverlay, closeTo(18.0, 1e-6));
    final customCompact = AppDesignTokens.light.copyWith(radiusCompact: 5);
    expect(customCompact.radiusCompact, 5);
    expect(customCompact.classicRadiusControl, 5);
    expect(customCompact, isNot(AppDesignTokens.light));
    expect(
      customCompact,
      AppDesignTokens.light.copyWith(radiusCompact: 5),
    );
    expect(
      customCompact.hashCode,
      AppDesignTokens.light.copyWith(radiusCompact: 5).hashCode,
    );
    expect(
      AppDesignTokens.light.lerp(customCompact, 0.5).radiusCompact,
      closeTo(5.5, 1e-6),
    );
  });

  test('loads and saves the app theme color', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'appThemeColor': 'teal',
    });
    await AppPreferences.init();
    final provider = ThemeProvider();

    expect(provider.appThemeColor, ThemeAccentPreset.teal);

    await provider.setAppThemeColor(ThemeAccentPreset.purple);

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('appThemeColor'), 'purple');
  });

  test('selected app color updates both brightness theme schemes', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    final provider = ThemeProvider();
    final previousLightPrimary = provider.lightTheme.colorScheme.primary;
    final previousDarkPrimary = provider.darkTheme.colorScheme.primary;

    await provider.setAppThemeColor(ThemeAccentPreset.teal);

    final expectedLight = ThemeAccentPreset.teal.colorScheme(Brightness.light);
    final expectedDark = ThemeAccentPreset.teal.colorScheme(Brightness.dark);
    expect(provider.lightTheme.colorScheme.primary, expectedLight.primary);
    expect(provider.darkTheme.colorScheme.primary, expectedDark.primary);
    expect(provider.lightTheme.colorScheme.secondary, expectedLight.secondary);
    expect(provider.lightTheme.colorScheme.tertiary, expectedLight.tertiary);
    expect(
      provider.lightTheme.colorScheme.surfaceContainer,
      expectedLight.surfaceContainer,
    );
    expect(
      provider.lightTheme.colorScheme.primary,
      isNot(previousLightPrimary),
    );
    expect(provider.darkTheme.colorScheme.primary, isNot(previousDarkPrimary));
  });

  test(
    'selected app color updates page surfaces in both appearance modes',
    () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      await AppPreferences.init();
      final provider = ThemeProvider();

      await provider.setAppThemeColor(ThemeAccentPreset.teal);

      expect(
        provider.lightTheme.colorScheme.surface,
        ThemeAccentPreset.teal.bootstrapSurfaceColor(Brightness.light),
      );
      expect(
        provider.darkTheme.colorScheme.surface,
        ThemeAccentPreset.teal.bootstrapSurfaceColor(Brightness.dark),
      );
      expect(
        provider.lightTheme.scaffoldBackgroundColor,
        ThemeAccentPreset.teal.bootstrapSurfaceColor(Brightness.light),
      );
      expect(
        provider.darkTheme.scaffoldBackgroundColor,
        ThemeAccentPreset.teal.bootstrapSurfaceColor(Brightness.dark),
      );
    },
  );

  test(
    'pure black theme sets dark background and surfaces to pure black while keeping accents',
    () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      await AppPreferences.init();
      final provider = ThemeProvider();

      await provider.setAppThemeColor(ThemeAccentPreset.blue);
      await provider.setPureBlackTheme(true);

      // Dark theme background is pure black
      expect(
        provider.darkTheme.scaffoldBackgroundColor,
        const Color(0xFF000000),
      );
      expect(provider.darkTheme.colorScheme.surface, const Color(0xFF000000));
      expect(
        provider.darkTheme.colorScheme.surfaceDim,
        const Color(0xFF000000),
      );

      // Primary accent and text remain consistent
      expect(
        provider.darkTheme.colorScheme.primary,
        ThemeAccentPreset.blue.primaryColor,
      );
      expect(
        _contrastRatio(
          provider.darkTheme.colorScheme.onSurface,
          const Color(0xFF000000),
        ),
        greaterThan(4.5),
      );

      // Light theme remains unchanged (not pure black)
      expect(
        provider.lightTheme.scaffoldBackgroundColor,
        isNot(const Color(0xFF000000)),
      );
      expect(
        provider.lightTheme.colorScheme.surface,
        isNot(const Color(0xFF000000)),
      );
    },
  );

  test('cards keep borderless shapes and modal overlays use elevated borders', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    final theme = ThemeProvider().darkTheme;
    final tokens = theme.extension<AppDesignTokens>()!;
    final elevatedBorder = BorderSide(
      color: appOverlayBorderColor(theme.colorScheme, tokens, elevated: true),
    );

    final cardShape = theme.cardTheme.shape! as RoundedRectangleBorder;
    final dialogShape = theme.dialogTheme.shape! as RoundedRectangleBorder;
    final sheetShape = theme.bottomSheetTheme.shape! as RoundedRectangleBorder;
    final menuShape = theme.popupMenuTheme.shape! as RoundedRectangleBorder;

    expect(cardShape.side, BorderSide.none);
    expect(menuShape.side, elevatedBorder);
    expect(dialogShape.side, elevatedBorder);
    expect(sheetShape.side, elevatedBorder);
    expect(cardShape.borderRadius, BorderRadius.circular(tokens.radiusCard));
    expect(
      dialogShape.borderRadius,
      BorderRadius.circular(tokens.radiusOverlay),
    );
    expect(
      sheetShape.borderRadius,
      BorderRadius.vertical(top: Radius.circular(tokens.radiusOverlay)),
    );
    expect(menuShape.borderRadius, BorderRadius.circular(tokens.radiusSection));
    expect(theme.scrollbarTheme.radius, const Radius.circular(AppRadius.small));
  });

  testWidgets(
    'pill ink wraps icon and label while the tap target stays padded',
    (tester) async {
      final provider = ThemeProvider(loadPersistedState: false);
      addTearDown(provider.dispose);
      final theme = provider.lightTheme;
      for (final alignment in IconAlignment.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Center(
                child: TextButton.icon(
                  onPressed: () {},
                  iconAlignment: alignment,
                  icon: const Icon(Icons.create_new_folder_rounded),
                  label: const Text('Create'),
                ),
              ),
            ),
          ),
        );
        final button = find.bySubtype<TextButton>();
        final surface = tester.getRect(
          find.descendant(of: button, matching: find.byType(Material)),
        );
        final content = tester.getRect(find.text('Create')).expandToInclude(
          tester.getRect(find.byIcon(Icons.create_new_folder_rounded)),
        );
        expect(surface.height, greaterThanOrEqualTo(AppControlMetrics.compactButtonHeight));
        expect(surface.left, closeTo(content.left - 14, 0.5));
        expect(surface.right, closeTo(content.right + 14, 0.5));
        expect(surface.center.dy, closeTo(content.center.dy, 0.5));
        expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      }
    },
    variant: kBothPlatforms,
  );

  test('button tap targets and dense input height', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    final theme = ThemeProvider().lightTheme;
    final tokens = theme.extension<AppDesignTokens>()!;

    expect(
      theme.iconButtonTheme.style?.minimumSize?.resolve(<WidgetState>{}),
      Size.square(tokens.minimumTapTarget),
    );
    expect(
      theme.textButtonTheme.style!.minimumSize!.resolve({})!.height,
      AppControlMetrics.compactButtonHeight,
    );
    expect(
      theme.textButtonTheme.style!.padding!.resolve({}),
      AppControlMetrics.textButtonPadding,
    );
    for (final style in [
      theme.elevatedButtonTheme.style!,
      theme.filledButtonTheme.style!,
      theme.outlinedButtonTheme.style!,
    ]) {
      expect(
        style.minimumSize!.resolve({})!.height,
        AppControlMetrics.buttonHeight,
      );
      expect(style.padding!.resolve({}), AppControlMetrics.pillPadding);
    }
    expect(theme.inputDecorationTheme.constraints?.minHeight, 44);
    expect(
      theme.filledButtonTheme.style?.shape?.resolve(const <WidgetState>{}),
      isA<StadiumBorder>(),
    );
    expect(
      theme.outlinedButtonTheme.style?.shape?.resolve(const <WidgetState>{}),
      isA<StadiumBorder>(),
    );
    expect(
      theme.textButtonTheme.style?.shape?.resolve(const <WidgetState>{}),
      isA<StadiumBorder>(),
    );
  });

  test('light and dark text colors keep readable visual hierarchy', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    final provider = ThemeProvider();

    for (final theme in <ThemeData>[provider.lightTheme, provider.darkTheme]) {
      final scheme = theme.colorScheme;
      final textTheme = theme.textTheme;
      final titleColor = textTheme.titleMedium!.color!;
      final bodyColor = textTheme.bodyMedium!.color!;
      final supportingColor = textTheme.bodySmall!.color!;

      expect(titleColor, scheme.onSurface);
      expect(bodyColor, isNot(titleColor));
      expect(supportingColor, scheme.onSurfaceVariant);
      expect(supportingColor, isNot(bodyColor));
      expect(titleColor, isNot(Colors.black));
      expect(titleColor, isNot(Colors.white));
      expect(
        _contrastRatio(scheme.onPrimary, scheme.primary),
        greaterThan(4.5),
      );
      expect(_contrastRatio(titleColor, scheme.surface), greaterThan(4.5));
      expect(_contrastRatio(bodyColor, scheme.surface), greaterThan(4.5));
      expect(_contrastRatio(supportingColor, scheme.surface), greaterThan(4.5));
    }
  });

  test('blue preset surfaces avoid greenish tint in dark and light modes', () {
    const bluePresets = <ThemeAccentPreset>[
      ThemeAccentPreset.blue,
      ThemeAccentPreset.sky,
      ThemeAccentPreset.cyan,
    ];

    for (final preset in bluePresets) {
      final darkSurface = preset.bootstrapSurfaceColor(Brightness.dark);
      expect(darkSurface, const Color(0xFF101218));
      expect(darkSurface.b, greaterThan(darkSurface.g));
      expect(darkSurface.b, greaterThan(darkSurface.r));

      final lightSurface = preset.bootstrapSurfaceColor(Brightness.light);
      expect(lightSurface, const Color(0xFFF7F9FF));
      expect(lightSurface.b, greaterThan(lightSurface.g));
      expect(lightSurface.b, greaterThan(lightSurface.r));
    }
  });

  test('pure black surfaces preserve elevation hierarchy and token flag', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    final provider = ThemeProvider();
    addTearDown(provider.dispose);

    await provider.setPureBlackTheme(true);
    final scheme = provider.darkTheme.colorScheme;
    final tokens = provider.darkTheme.extension<AppDesignTokens>()!;
    expect(tokens.pureBlack, isTrue);
    expect(scheme.surface, const Color(0xFF000000));
    expect(scheme.surfaceContainerLowest, const Color(0xFF000000));
    expect(landscapeNavigationBackground(scheme), const Color(0xFF000000));
    expect(
      scheme.surfaceContainerLow.computeLuminance(),
      greaterThan(scheme.surface.computeLuminance()),
    );
    expect(
      scheme.surfaceContainer.computeLuminance(),
      greaterThan(scheme.surfaceContainerLow.computeLuminance()),
    );
    expect(
      scheme.surfaceContainerHigh.computeLuminance(),
      greaterThan(scheme.surfaceContainer.computeLuminance()),
    );
    expect(
      provider.darkTheme.dialogTheme.backgroundColor,
      scheme.surfaceContainerHigh,
    );
    expect(
      provider.darkTheme.bottomSheetTheme.backgroundColor,
      scheme.surfaceContainerHigh,
    );
    expect(
      provider.darkTheme.snackBarTheme.backgroundColor,
      scheme.surfaceContainerHigh,
    );
  });

  test('custom and system accent colors persist, apply, and clear on preset selection', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    final provider = ThemeProvider();
    addTearDown(provider.dispose);

    const customGreen = Color(0xFF2E9C8B);
    expect(await provider.setCustomThemeColor(customGreen), isTrue);
    expect(provider.customThemeColor, customGreen);
    expect(provider.effectiveStartupPreset, ThemeAccentPreset.teal);

    final restored = ThemeProvider();
    addTearDown(restored.dispose);
    expect(restored.customThemeColor, customGreen);

    restored.setSystemAccentColor(const Color(0xFF1E88E5));
    expect(await restored.setUseSystemAccentColor(true), isTrue);
    expect(restored.useSystemAccentColor, isTrue);
    expect(restored.activeCustomSeedColor, const Color(0xFF1E88E5));
    expect(restored.effectiveStartupPreset, ThemeAccentPreset.blue);

    expect(await restored.setAppThemeColor(ThemeAccentPreset.purple), isTrue);
    expect(restored.customThemeColor, isNull);
    expect(restored.useSystemAccentColor, isFalse);
    expect(restored.effectiveStartupPreset, ThemeAccentPreset.purple);
  });

  test('high contrast themes increase foreground contrast in both brightnesses', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    final provider = ThemeProvider();
    addTearDown(provider.dispose);

    for (final (standard, highContrast) in [
      (provider.lightTheme.colorScheme, provider.highContrastLightTheme.colorScheme),
      (provider.darkTheme.colorScheme, provider.highContrastDarkTheme.colorScheme),
    ]) {
      expect(
        _contrastRatio(highContrast.primary, highContrast.onPrimary),
        greaterThanOrEqualTo(
          _contrastRatio(standard.primary, standard.onPrimary),
        ),
      );
      expect(
        _contrastRatio(highContrast.onSurface, highContrast.surface),
        greaterThanOrEqualTo(
          _contrastRatio(standard.onSurface, standard.surface),
        ),
      );
    }
  });

  test(
    'setSystemAccentColor updates listenable without theme churn when disabled',
    () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      await AppPreferences.init();
      final provider = ThemeProvider();
      addTearDown(provider.dispose);

      final initialLight = provider.lightTheme;
      var providerNotifications = 0;
      Color? observedAccent;
      provider.addListener(() => providerNotifications++);
      provider.systemAccentColorListenable.addListener(
        () => observedAccent = provider.systemAccentColorListenable.value,
      );

      expect(provider.useSystemAccentColor, isFalse);
      provider.setSystemAccentColor(const Color(0xFF1E88E5));

      expect(provider.systemAccentColor, const Color(0xFF1E88E5));
      expect(observedAccent, const Color(0xFF1E88E5));
      expect(providerNotifications, 0);
      expect(provider.lightTheme, same(initialLight));

      expect(await provider.setUseSystemAccentColor(true), isTrue);
      expect(providerNotifications, 1);

      provider.setSystemAccentColor(const Color(0xFF43A047));
      expect(provider.systemAccentColor, const Color(0xFF43A047));
      expect(observedAccent, const Color(0xFF43A047));
      expect(providerNotifications, 2);
    },
  );

  test(
    'windowBorderColorFor matches light and dark color schemes across modes',
    () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      await AppPreferences.init();
      final provider = ThemeProvider();
      addTearDown(provider.dispose);

      int expectedBorder(ColorScheme colors) {
        final border = Color.alphaBlend(
          colors.outlineVariant.withValues(
            alpha: colors.brightness == Brightness.dark ? 0.45 : 0.65,
          ),
          colors.surface,
        );
        return border.toARGB32() & 0xffffff;
      }

      for (final pureBlack in [false, true]) {
        await provider.setPureBlackTheme(pureBlack);
        expect(
          provider.windowBorderColorFor(Brightness.light),
          expectedBorder(provider.lightTheme.colorScheme),
        );
        expect(
          provider.windowBorderColorFor(Brightness.dark),
          expectedBorder(provider.darkTheme.colorScheme),
        );
      }

      await provider.setCustomThemeColor(const Color(0xFF2E9C8B));
      expect(
        provider.windowBorderColorFor(Brightness.light),
        expectedBorder(provider.lightTheme.colorScheme),
      );
      expect(
        provider.windowBorderColorFor(Brightness.dark),
        expectedBorder(provider.darkTheme.colorScheme),
      );
    },
  );

  test(
    'refined light surfaces, semantic tokens, high-contrast tokens, and readable helpers meet contrast targets',
    () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      await AppPreferences.init();
      final provider = ThemeProvider();
      addTearDown(provider.dispose);

      for (final preset in ThemeAccentPreset.values) {
        final light = preset.colorScheme(Brightness.light);
        final floatingLight = appFloatingSurfaceColor(light);
        expect(
          floatingLight.computeLuminance(),
          greaterThan(light.surface.computeLuminance()),
          reason: '${preset.name} light floating surface should lift above canvas',
        );
        expect(
          _contrastRatio(AppDesignTokens.light.folderColor, light.surfaceContainerLow),
          greaterThanOrEqualTo(4.5),
          reason: '${preset.name} light folder icon contrast on card',
        );
        expect(
          _contrastRatio(AppDesignTokens.light.textFileColor, light.surfaceContainerLow),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrastRatio(AppDesignTokens.light.imageFileColor, light.surfaceContainerLow),
          greaterThanOrEqualTo(4.5),
        );
      }

      final hcLightTokens =
          provider.highContrastLightTheme.extension<AppDesignTokens>()!;
      final hcDarkTokens =
          provider.highContrastDarkTheme.extension<AppDesignTokens>()!;
      expect(hcLightTokens.highContrast, isTrue);
      expect(hcDarkTokens.highContrast, isTrue);
      expect(
        hcLightTokens.standardBorderAlpha,
        greaterThan(AppDesignTokens.light.standardBorderAlpha),
      );
      expect(
        hcDarkTokens.standardBorderAlpha,
        greaterThan(AppDesignTokens.dark.standardBorderAlpha),
      );

      final darkSurface = provider.darkTheme.colorScheme.surface;
      final lightSurface = provider.lightTheme.colorScheme.surface;
      expect(
        _contrastRatio(
          appReadableAccentColor(
            const Color(0xFF0A0A0A),
            darkSurface,
            targetContrast: 3.5,
          ),
          darkSurface,
        ),
        greaterThanOrEqualTo(3.5),
      );
      expect(
        _contrastRatio(
          appReadableAccentColor(
            const Color(0xFFFFF0A0),
            lightSurface,
            targetContrast: 3.5,
          ),
          lightSurface,
        ),
        greaterThanOrEqualTo(3.5),
      );

      final darkMonochrome = ThemeAccentPreset.monochrome.colorScheme(
        Brightness.dark,
      );
      final monoFeedback = appAccentFeedbackColor(
        darkMonochrome,
        darkMonochrome.primary,
      );
      expect(monoFeedback, isNot(darkMonochrome.primary));
      expect(
        monoFeedback.computeLuminance(),
        lessThan(darkMonochrome.primary.computeLuminance()),
      );
    },
  );

  test(
    'disposal guards setSystemAccentColor and post-await notifications',
    () async {
      final gate = Completer<bool>();
      final provider = ThemeProvider(
        loadPersistedState: false,
        preferenceWriter: (_, _) => gate.future,
      );
      var notifications = 0;
      provider.addListener(() => notifications++);

      final pending = provider.setThemeMode(ThemeMode.dark);
      expect(notifications, 1);
      provider.dispose();

      // Must not throw after disposal.
      provider.setSystemAccentColor(const Color(0xFF1E88E5));
      gate.complete(false);
      expect(await pending, isFalse);
      expect(notifications, 1);
    },
  );

  test(
    'partial theme writes restore the previous preset and accent settings',
    () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      await AppPreferences.init();
      final persisted = <String, Object>{'appThemeColor': 'rose'};
      var failKey = '';
      final provider = ThemeProvider(
        loadPersistedState: false,
        preferenceWriter: (key, value) async {
          if (key == failKey) return false;
          persisted[key] = value;
          return true;
        },
      );
      addTearDown(provider.dispose);

      const customColor = Color(0xFF2E9C8B);
      expect(await provider.setCustomThemeColor(customColor), isTrue);
      expect(await provider.setUseSystemAccentColor(true), isTrue);

      failKey = 'customThemeColor';
      expect(await provider.setAppThemeColor(ThemeAccentPreset.teal), isFalse);
      expect(provider.appThemeColor, ThemeAccentPreset.rose);
      expect(provider.useSystemAccentColor, isTrue);
      expect(provider.customThemeColor, customColor);
      expect(persisted['appThemeColor'], 'rose');
      expect(persisted['useSystemAccentColor'], isTrue);

      failKey = 'useSystemAccentColor';
      const nextCustom = Color(0xFF1E88E5);
      expect(await provider.setCustomThemeColor(nextCustom), isFalse);
      expect(provider.customThemeColor, customColor);
      expect(persisted['customThemeColor'], customColor.toARGB32());
      expect(provider.useSystemAccentColor, isTrue);
    },
  );

  test(
    'reloadPersistedState awaits pending writes and suppresses stale rollbacks',
    () async {
      SharedPreferences.setMockInitialValues({'themeMode': 'light'});
      await AppPreferences.init();
      final gate = Completer<bool>();
      final provider = ThemeProvider(
        preferenceWriter: (_, _) => gate.future,
      );
      addTearDown(provider.dispose);
      expect(provider.themeMode, ThemeMode.light);

      final write = provider.setThemeMode(ThemeMode.dark);
      SharedPreferences.setMockInitialValues({'themeMode': 'system'});
      await AppPreferences.init();

      var reloadDone = false;
      final reload = provider.reloadPersistedState().then((_) {
        reloadDone = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(reloadDone, isFalse);

      gate.complete(false);
      await Future.wait([write, reload]);
      expect(reloadDone, isTrue);
      expect(provider.themeMode, ThemeMode.system);
    },
  );

  test(
    'setPureBlackTheme notifies listeners in light mode on change and rollback',
    () async {
      var shouldPersist = true;
      final provider = ThemeProvider(
        loadPersistedState: false,
        preferenceWriter: (_, _) async => shouldPersist,
      );
      addTearDown(provider.dispose);

      expect(await provider.setThemeMode(ThemeMode.light), isTrue);
      var notifications = 0;
      provider.addListener(() => notifications++);

      expect(await provider.setPureBlackTheme(true), isTrue);
      expect(provider.pureBlackTheme, isTrue);
      expect(notifications, 1);

      shouldPersist = false;
      expect(await provider.setPureBlackTheme(false), isFalse);
      expect(provider.pureBlackTheme, isTrue);
      // One notification for optimistic update, one for rollback.
      expect(notifications, 3);
    },
  );

  test(
    'overlapping reloadPersistedState calls discard stale reload',
    () async {
      SharedPreferences.setMockInitialValues({'themeMode': 'light'});
      await AppPreferences.init();
      final gates = <Completer<bool>>[];
      final provider = ThemeProvider(
        preferenceWriter: (_, _) {
          final gate = Completer<bool>();
          gates.add(gate);
          return gate.future;
        },
      );
      addTearDown(provider.dispose);
      expect(provider.themeMode, ThemeMode.light);

      // Start write1 and reload1 awaiting write1.
      final write1 = provider.setThemeMode(ThemeMode.dark);
      await Future<void>.delayed(Duration.zero);
      expect(gates, hasLength(1));
      final reload1 = provider.reloadPersistedState();

      // Queue write2 and a newer reload2 before write1 completes.
      final write2 = provider.setThemeMode(ThemeMode.system);
      SharedPreferences.setMockInitialValues({'themeMode': 'light'});
      await AppPreferences.init();
      final reload2 = provider.reloadPersistedState();

      // Complete write1; reload1 resumes with stale generation and must NOT
      // overwrite the current state or notify.
      var notifications = 0;
      provider.addListener(() => notifications++);
      gates[0].complete(true);
      await write1;
      await reload1;
      expect(notifications, 0);
      expect(provider.themeMode, ThemeMode.system);

      // Now update storage for reload2 and complete write2.
      SharedPreferences.setMockInitialValues({'themeMode': 'dark'});
      await AppPreferences.init();
      await Future<void>.delayed(Duration.zero);
      expect(gates, hasLength(2));
      gates[1].complete(true);
      await Future.wait([write2, reload2]);
      expect(provider.themeMode, ThemeMode.dark);
      expect(notifications, 1);
    },
  );

  test('high contrast and pure black control borders meet 3:1 contrast', () async {
    final provider = ThemeProvider(
      loadPersistedState: false,
      preferenceWriter: (_, _) async => true,
    );
    addTearDown(provider.dispose);
    await provider.setAppThemeColor(ThemeAccentPreset.gray);

    void verifyControlBorders(ThemeData theme, {required String label}) {
      final scheme = theme.colorScheme;
      final inputBorder =
          theme.inputDecorationTheme.enabledBorder! as OutlineInputBorder;
      final inputSide = inputBorder.borderSide;
      expect(inputSide.color.a, 1.0, reason: '$label input border should be opaque');
      final inputSurface = theme.inputDecorationTheme.fillColor ?? scheme.surface;
      expect(
        _contrastRatio(inputSide.color, inputSurface),
        greaterThanOrEqualTo(3.0),
        reason: '$label input border contrast',
      );
      final buttonSide = theme.outlinedButtonTheme.style!.side!.resolve({});
      expect(buttonSide, isNotNull);
      expect(buttonSide!.color.a, 1.0, reason: '$label outlined border should be opaque');
      expect(
        _contrastRatio(buttonSide.color, scheme.surface),
        greaterThanOrEqualTo(3.0),
        reason: '$label outlined button border contrast',
      );
    }

    verifyControlBorders(
      provider.themeFor(Brightness.light, highContrast: true),
      label: 'high-contrast light',
    );
    verifyControlBorders(
      provider.themeFor(Brightness.dark, highContrast: true),
      label: 'high-contrast dark',
    );
    await provider.setPureBlackTheme(true);
    verifyControlBorders(
      provider.themeFor(Brightness.dark, highContrast: false),
      label: 'pure-black dark',
    );
  });

  test('appReadableAccentColor honors targetContrast above minContrast', () {
    const surface = Color(0xFFFFFFFF);
    // ~3.5:1 contrast against white: satisfies default minContrast 3.0 but not 4.5.
    const mediumAccent = Color(0xFF8C7A00);
    final initialRatio = appColorContrastRatio(mediumAccent, surface);
    expect(initialRatio, greaterThanOrEqualTo(3.0));
    expect(initialRatio, lessThan(4.5));

    final adjusted = appReadableAccentColor(
      mediumAccent,
      surface,
      targetContrast: 4.5,
    );
    expect(adjusted, isNot(mediumAccent));
    expect(appColorContrastRatio(adjusted, surface), greaterThanOrEqualTo(4.5));
  });

  test('AppDesignTokens radiusMicro participates in copyWith, lerp, and equality', () {
    const base = AppDesignTokens.light;
    expect(base.radiusMicro, AppDesignTokens.defaultRadiusMicro);
    final custom = base.copyWith(radiusMicro: 6.0);
    expect(custom.radiusMicro, 6.0);
    expect(custom, isNot(equals(base)));
    expect(custom.copyWith(radiusMicro: AppDesignTokens.defaultRadiusMicro), equals(base));
    expect(
      custom.copyWith(radiusMicro: AppDesignTokens.defaultRadiusMicro).hashCode,
      base.hashCode,
    );
    expect(base.lerp(custom, 0.5).radiusMicro, 5.0);
  });

  test('mobileText defines height on all styles and primaryTextTheme merges full scale', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final provider = ThemeProvider(loadPersistedState: false);
    addTearDown(provider.dispose);

    final androidTheme = provider.lightTheme;
    final text = androidTheme.textTheme;
    for (final style in [
      text.displayLarge,
      text.displayMedium,
      text.displaySmall,
      text.headlineLarge,
      text.headlineMedium,
      text.headlineSmall,
      text.titleLarge,
      text.titleMedium,
      text.titleSmall,
      text.bodyLarge,
      text.bodyMedium,
      text.bodySmall,
      text.labelLarge,
      text.labelMedium,
      text.labelSmall,
    ]) {
      expect(style?.height, isNotNull);
    }
    expect(androidTheme.primaryTextTheme.titleLarge?.fontSize, 18);
    expect(androidTheme.primaryTextTheme.bodyMedium?.fontSize, 14);

    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final windowsTheme = provider.lightTheme;
    expect(windowsTheme, isNot(same(androidTheme)));
    expect(windowsTheme.textTheme.labelSmall?.fontSize, 12);
  });

  test('resolveSubtitleFontFamily falls back to Yu Gothic UI for kana on Windows English', () {
    expect(
      resolveSubtitleFontFamily(
        'sans-serif',
        platform: TargetPlatform.windows,
        languageCode: 'en',
        text: 'こんにちは',
      ),
      'Yu Gothic UI',
    );
    expect(
      resolveSubtitleFontFamily(
        'sans-serif',
        platform: TargetPlatform.windows,
        languageCode: 'en',
        text: 'Hello world',
      ),
      'Segoe UI',
    );
  });
}

double _contrastRatio(Color foreground, Color background) {
  final foregroundLuminance = foreground.computeLuminance();
  final backgroundLuminance = background.computeLuminance();
  final lighter = foregroundLuminance > backgroundLuminance
      ? foregroundLuminance
      : backgroundLuminance;
  final darker = foregroundLuminance > backgroundLuminance
      ? backgroundLuminance
      : foregroundLuminance;
  return (lighter + 0.05) / (darker + 0.05);
}
