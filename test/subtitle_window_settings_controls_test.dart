import 'support/test_helpers.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/state/subtitle_settings_provider.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/core/widgets/subtitle_window_visual.dart';
import 'package:doujin_audio/features/settings/presentation/subtitle_window_preview_card.dart';
import 'package:doujin_audio/core/widgets/unified_dropdown.dart';
import 'package:doujin_audio/features/settings/presentation/subtitle_rgb_controls.dart';
import 'package:doujin_audio/features/settings/presentation/subtitle_window_settings_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'subtitle border follows contrast independently of background alpha',
    () {
      expect(subtitleWindowBorderColor(Colors.white), const Color(0x4018191D));
      expect(
        subtitleWindowBorderColor(const Color(0x33777777)),
        const Color(0x40000000),
      );
      expect(subtitleWindowBorderColor(Colors.black), const Color(0x40FFFFFF));
    },
  );

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('narrow preview preserves native wrapping width on $platform', (
      tester,
    ) async {
      final sample = List.filled(32, 'caption').join(' ');
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(420, 800),
              viewPadding: EdgeInsets.symmetric(horizontal: 10),
            ),
            child: Center(
              child: SizedBox(
                width: 240,
                child: SubtitleWindowPreviewCard(
                  settings: SubtitleSettingsState(),
                  height: 80,
                  title: 'Preview',
                  sampleText: sample,
                ),
              ),
            ),
          ),
        ),
      );
      final expected = platform == TargetPlatform.windows ? 556.0 : 324.0;
      expect(tester.getSize(find.text(sample)).width, expected);
      final fitted = find.ancestor(
        of: find.byType(SubtitleWindowVisual),
        matching: find.byType(FittedBox),
      );
      expect(tester.widget<FittedBox>(fitted).fit, BoxFit.scaleDown);
      expect(tester.getSize(fitted).width, lessThan(expected));
    });
  }

  testWidgets(
    'subtitle settings normalize corrupted style to supported slider ranges',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'subtitle_font_size': '1000000',
        'subtitle_border_depth': '1000000',
        'subtitle_background_opacity': '-1',
      });
      final language = AppLanguageProvider();
      addTearDown(language.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SubtitleWindowSettingsSheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(SubtitleWindowSettingsSheet)),
        listen: false,
      );
      expect(container.read(subtitleSettingsProvider).fontSize, 32);
      expect(container.read(subtitleSettingsProvider).borderDepth, 1);
      for (final slider in tester.widgetList<Slider>(find.byType(Slider))) {
        expect(slider.value, inInclusiveRange(slider.min, slider.max));
      }
    },
  );

  testWidgets(
    'SubtitleRgbControls commits keyboard-focused edits and normalizes out-of-range text',
    (tester) async {
      Color? currentColor;
      final changes = <Object>[];
      late StateSetter updateColor;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                updateColor = setState;
                return Column(
                  children: [
                    SubtitleRgbControls(
                      label: 'Font Color',
                      resetTooltip: 'Reset',
                      currentColor: currentColor,
                      defaultColor: const Color(0xFFFFFFFF),
                      cs: Theme.of(context).colorScheme,
                      labelStyle: Theme.of(context).textTheme.bodyMedium,
                      onChanged: (color) {
                        changes.add(color);
                        updateColor(() => currentColor = color);
                      },
                      onChangeStart: () => changes.add('start'),
                      onChangeEnd: () => changes.add('end'),
                      onReset: () => updateColor(() => currentColor = null),
                    ),
                    const TextField(key: ValueKey('other_field')),
                  ],
                );
              },
            ),
          ),
        ),
      );

      final rField = find
          .descendant(
            of: find.byType(SubtitleRgbControls),
            matching: find.byType(TextField),
          )
          .first;
      final rTextField = tester.widget<TextField>(rField);

      // Programmatic/keyboard focus without pointer tap.
      rTextField.focusNode!.requestFocus();
      await tester.pump();
      expect(rTextField.focusNode!.hasFocus, isTrue);

      // Submitting an out-of-range value that clamps to the current value (255)
      // must normalize the text back to '255'.
      tester.testTextInput.enterText('999');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(rTextField.controller!.text, '255');
      expect(changes, ['start', 'end']);
      changes.clear();

      // Editing via keyboard focus and blurring commits the new value.
      tester.testTextInput.enterText('12');
      await tester.pump();
      tester.testTextInput.enterText('120');
      await tester.pump();
      expect(changes, [
        'start',
        const Color(0xFF0CFFFF),
        const Color(0xFF78FFFF),
      ]);
      FocusScope.of(
        tester.element(find.byKey(const ValueKey('other_field'))),
      ).unfocus();
      await tester.pump();
      expect(rTextField.controller!.text, '120');
      expect(changes, [
        'start',
        const Color(0xFF0CFFFF),
        const Color(0xFF78FFFF),
        'end',
      ]);
    },
  );

  testWidgets(
    'SubtitleWindowSettingsSheet sanitizes invalid persisted font and updates on async reload',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'subtitle_font_family': 'InvalidFontNotInList',
      });
      final language = AppLanguageProvider();
      addTearDown(language.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SubtitleWindowSettingsSheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final fieldFinder = find.byType(UnifiedDropdownButtonFormField<String>);
      expect(
        tester
            .widget<UnifiedDropdownButtonFormField<String>>(fieldFinder)
            .initialValue,
        '',
      );
      expect(
        find.descendant(
          of: fieldFinder,
          matching: find.text(language.tr('system_default')),
        ),
        findsOneWidget,
      );

      // Simulate an async preference load/update changing the font family.
      final container = ProviderScope.containerOf(
        tester.element(fieldFinder),
        listen: false,
      );
      container.read(subtitleSettingsProvider.notifier).setFontFamily('serif');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        tester
            .widget<UnifiedDropdownButtonFormField<String>>(fieldFinder)
            .initialValue,
        'serif',
      );
      expect(
        find.descendant(
          of: fieldFinder,
          matching: find.text(language.tr('subtitle_font_serif')),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'SubtitleWindowSettingsSheet filters Windows CJK fonts on Android, shows units and resets all',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'subtitle_font_family': 'serif',
        'subtitle_font_size': '24',
        'subtitle_border_depth': '0.8',
      });
      await tester.runAsync(AppPreferences.init);
      final language = AppLanguageProvider();
      addTearDown(language.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SubtitleWindowSettingsSheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('24 px'), findsOneWidget);
      expect(find.text('80%'), findsWidgets);

      final dropdown = tester.widget<UnifiedDropdownButtonFormField<String>>(
        find.byType(UnifiedDropdownButtonFormField<String>),
      );
      final values = dropdown.items.map((item) => item.value).toList();
      expect(values, isNot(contains('SimSun')));
      expect(values, isNot(contains('KaiTi')));
      expect(values, isNot(contains('SimHei')));

      final resetButton = find.byKey(
        const ValueKey('subtitle_reset_all_button'),
      );
      expect(
        find.descendant(
          of: resetButton,
          matching: find.text(language.tr('subtitle_reset')),
        ),
        findsOneWidget,
      );
      await tester.tap(resetButton);
      await tester.pumpAndSettle();
      expect(find.text('16 px'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'SubtitleRgbControls shows hex label, presets, and scales input width with text scale',
    (tester) async {
      Color? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) => SubtitleRgbControls(
                  label: 'Font Color',
                  resetTooltip: 'Reset',
                  currentColor: selected,
                  defaultColor: const Color(0xFFFFFFFF),
                  cs: Theme.of(context).colorScheme,
                  labelStyle: Theme.of(context).textTheme.bodyMedium,
                  onChanged: (color) => setState(() => selected = color),
                  onChangeStart: () {},
                  onChangeEnd: () {},
                  onReset: () => setState(() => selected = null),
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('#FFFFFF'), findsOneWidget);
      final rField = find
          .descendant(
            of: find.byType(SubtitleRgbControls),
            matching: find.byType(TextField),
          )
          .first;
      expect(tester.getSize(rField).width, closeTo(81.0, 0.5));

      final preset = find.byTooltip('#FFE57F');
      expect(tester.getSize(preset), const Size.square(40));
      await tester.tapAt(tester.getTopLeft(preset) + const Offset(2, 2));
      await tester.pump();
      expect(selected, const Color(0xFFFFE57F));
      expect(find.text('#FFE57F'), findsOneWidget);
      expect(
        find.descendant(of: preset, matching: find.byIcon(Icons.check_rounded)),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'SubtitleWindowSettingsSheet adapts preview for short narrow and landscape layouts',
    (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final language = AppLanguageProvider();
      addTearDown(language.dispose);

      // Short & narrow: compact pinned preview strip without outer title row.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 420,
                height: 440,
                child: SubtitleWindowSettingsSheet(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(language.tr('subtitle_window_preview')), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('subtitle_window_preview_card')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      // Landscape: proportional left preview width (40% clamped to 240..340).
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 720,
                height: 420,
                child: SubtitleWindowSettingsSheet(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final cardSize = tester.getSize(
        find.byKey(const ValueKey<String>('subtitle_window_preview_card')),
      );
      expect(cardSize.width, closeTo(288.0, 1.0));
      expect(tester.takeException(), isNull);
    },
  );
}
