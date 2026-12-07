import 'package:doujin_audio/app/state/subtitle_settings_provider.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/core/platform/subtitle_overlay_platform_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'subtitle setters reject invalid values before changing state or preferences',
    () async {
      SharedPreferences.setMockInitialValues({});
      await AppPreferences.init();
      final notifier = SubtitleSettingsNotifier();
      addTearDown(notifier.dispose);
      await notifier.reloadPersistedState();

      for (final value in [double.nan, double.infinity, 11.0, 33.0]) {
        expect(() => notifier.setFontSize(value), throwsArgumentError);
      }
      for (final value in [double.nan, double.negativeInfinity, -1.0, 1.1]) {
        expect(() => notifier.setBorderDepth(value), throwsArgumentError);
      }
      for (final value in [double.nan, double.infinity, -1.0, 1.1]) {
        expect(() => notifier.setBackgroundOpacity(value), throwsArgumentError);
      }
      await notifier.flushAppearancePersistence();

      expect(notifier.state.fontSize, 16);
      expect(notifier.state.borderDepth, 0.5);
      expect(notifier.state.backgroundOpacity, 0.2);
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.containsKey('subtitle_font_size'), isFalse);
      expect(preferences.containsKey('subtitle_border_depth'), isFalse);
      expect(preferences.containsKey('subtitle_background_opacity'), isFalse);
    },
  );

  test(
    'persisted subtitle values are finite and normalized before publication',
    () async {
      SharedPreferences.setMockInitialValues({
        'subtitle_font_size': 'NaN',
        'subtitle_border_depth': 'Infinity',
        'subtitle_background_opacity': '-1.0',
      });
      await AppPreferences.init();
      final notifier = SubtitleSettingsNotifier();
      addTearDown(notifier.dispose);
      await notifier.reloadPersistedState();

      expect(notifier.state.fontSize, 16);
      expect(notifier.state.borderDepth, 0.5);
      expect(notifier.state.backgroundOpacity, 0);
      final bounded = SubtitleSettingsState(
        fontSize: 1000,
        borderDepth: -1,
        backgroundOpacity: 2,
      );
      expect(bounded.fontSize, 32);
      expect(bounded.borderDepth, 0);
      expect(bounded.backgroundOpacity, 1);
    },
  );

  test(
    'subtitle gateway rejects invalid numeric patches before invoking native',
    () async {
      const channel = MethodChannel('invariant_audit/subtitle');
      Object? observed;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        observed = call.arguments;
        return {'ok': true, 'value': null};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final service = SubtitleOverlayPlatformService(channel: channel);
      for (final entry in <String, Object?>{
        'fontSize': double.nan,
        'borderDepth': double.infinity,
        'backgroundOpacity': -1.0,
      }.entries) {
        expect(
          () => service.updateStyle({entry.key: entry.value}),
          throwsArgumentError,
        );
        expect(observed, isNull);
      }
      await service.updateStyle({
        'fontSize': 100,
        'backgroundOpacity': 1,
        'borderDepth': 8,
      });
      final values = observed! as Map<Object?, Object?>;
      expect(values['fontSize'], 100);
      expect(values['backgroundOpacity'], 1);
      expect(values['borderDepth'], 8);
      expect(values.values, everyElement(isA<double>()));
    },
  );
}
