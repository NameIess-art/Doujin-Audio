import 'dart:ui';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:doujin_audio/app/state/subtitle_settings_provider.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _CountingPreferences extends InMemorySharedPreferencesStore {
  _CountingPreferences() : super.empty();

  final writes = <(String, Object)>[];
  Future<void> Function()? beforeWrite;
  bool rejectWrites = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    writes.add((key, value));
    await beforeWrite?.call();
    if (rejectWrites) return false;
    return super.setValue(valueType, key, value);
  }
}

void main() {
  test('invalid subtitle numbers fall back independently on restore', () async {
    SharedPreferences.setMockInitialValues({
      'subtitle_font_size': '33',
      'subtitle_background_opacity': 'NaN',
      'subtitle_border_depth': '0.8',
    });
    await AppPreferences.init();
    final notifier = SubtitleSettingsNotifier();
    addTearDown(notifier.dispose);
    await notifier.reloadPersistedState();
    expect(notifier.state.fontSize, 32);
    expect(notifier.state.backgroundOpacity, 0.2);
    expect(notifier.state.borderDepth, 0.8);

    await AppPreferences.setString('subtitle_font_size', '32');
    await AppPreferences.setString('subtitle_background_opacity', '-1');
    await AppPreferences.setString('subtitle_border_depth', 'Infinity');
    await notifier.reloadPersistedState();
    expect(notifier.state.fontSize, 32);
    expect(notifier.state.backgroundOpacity, 0.0);
    expect(notifier.state.borderDepth, 0.5);
  });

  test('flush reports rejected lists and retries the latest snapshot', () async {
    SharedPreferences.setMockInitialValues({});
    final store = _CountingPreferences()..rejectWrites = true;
    SharedPreferencesStorePlatform.instance = store;
    await AppPreferences.init();
    final notifier = SubtitleSettingsNotifier();
    addTearDown(notifier.dispose);
    notifier.setGlobalEnabled('first', true);
    notifier.setGlobalEnabled('second', true);
    await expectLater(notifier.flushPendingWrites(), throwsStateError);
    store.rejectWrites = false;
    await notifier.flushPendingWrites();
    expect((await store.getAll())['flutter.subtitle_global_map'], [
      'first|true',
      'second|true',
    ]);
  });

  test(
    'failed appearance writes keep the latest preview available for retry',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = _CountingPreferences()..rejectWrites = true;
      SharedPreferencesStorePlatform.instance = store;
      await AppPreferences.init();
      final notifier = SubtitleSettingsNotifier();
      addTearDown(notifier.dispose);
      await Future<void>.delayed(Duration.zero);
      notifier.setFontSize(24);
      await notifier.flushAppearancePersistence();
      expect(notifier.state.fontSize, 24);
      expect(notifier.state.appearanceSaveFailed, isTrue);
      await expectLater(notifier.flushPendingWrites(), throwsStateError);
      notifier.beginAppearanceEdit();
      notifier.setFontSize(28);
      store.rejectWrites = false;
      await notifier.endAppearanceEdit();
      expect(notifier.state.appearanceSaveFailed, isFalse);
      expect(store.writes.last, ('flutter.subtitle_font_size', '28.0'));
      expect((await store.getAll())['flutter.subtitle_font_size'], '28.0');
    },
  );

  test(
    'slider preview stays live while persistence keeps only final values',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = _CountingPreferences();
      SharedPreferencesStorePlatform.instance = store;
      await AppPreferences.init();
      final notifier = SubtitleSettingsNotifier();
      addTearDown(notifier.dispose);
      await Future<void>.delayed(Duration.zero);
      var events = 0;
      final subscription = notifier.stream.listen((_) => events++);
      addTearDown(subscription.cancel);

      notifier.beginAppearanceEdit();
      for (var step = 0; step < 100; step++) {
        notifier.setBackgroundOpacity(step / 100);
        expect(notifier.state.backgroundOpacity, step / 100);
      }
      notifier.setFontColor(const Color(0xFF123456));
      notifier.setFontColor(null);
      await Future<void>.delayed(Duration.zero);
      expect(events, 102);
      expect(store.writes, isEmpty);

      await notifier.endAppearanceEdit();
      expect(store.writes, [('flutter.subtitle_background_opacity', '0.99')]);
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.containsKey('subtitle_font_color'), isFalse);
      notifier.setFontSize(24);
      await notifier.flushAppearancePersistence();
      expect(store.writes.last, ('flutter.subtitle_font_size', '24.0'));
    },
  );

  test(
    'appearance saves are ordered when a previous write is delayed',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = _CountingPreferences();
      SharedPreferencesStorePlatform.instance = store;
      await AppPreferences.init();
      final notifier = SubtitleSettingsNotifier();
      addTearDown(notifier.dispose);
      await Future<void>.delayed(Duration.zero);
      final pending = Completer<void>();
      store.beforeWrite = () => pending.future;
      notifier.setFontSize(20);
      await Future<void>.delayed(Duration.zero);
      notifier.beginAppearanceEdit();
      notifier.setFontSize(22);
      notifier.setFontSize(24);
      final saved = notifier.endAppearanceEdit();
      expect(store.writes, [('flutter.subtitle_font_size', '20.0')]);
      pending.complete();
      await saved;
      expect(store.writes, [
        ('flutter.subtitle_font_size', '20.0'),
        ('flutter.subtitle_font_size', '24.0'),
      ]);
      expect(
        (await SharedPreferences.getInstance()).getString('subtitle_font_size'),
        '24.0',
      );
    },
  );

  test(
    'disposal saves a pending edit and reload discards stale edits',
    () async {
      SharedPreferences.setMockInitialValues({});
      await AppPreferences.init();
      final notifier = SubtitleSettingsNotifier();
      await Future<void>.delayed(Duration.zero);
      notifier.beginAppearanceEdit();
      notifier.setFontSize(26);
      notifier.dispose();
      await notifier.flushAppearancePersistence();
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getString('subtitle_font_size'), '26.0');

      final reloaded = SubtitleSettingsNotifier();
      addTearDown(reloaded.dispose);
      await Future<void>.delayed(Duration.zero);
      reloaded.beginAppearanceEdit();
      reloaded.setFontSize(30);
      await reloaded.reloadPersistedState();
      await reloaded.endAppearanceEdit();
      expect(reloaded.state.fontSize, 26);
      expect(preferences.getString('subtitle_font_size'), '26.0');
    },
  );

  test('provider attachment starts only one persisted subtitle load', () async {
    final pending = Completer<SubtitleSettingsState>();
    var loads = 0;
    final container = ProviderContainer(
      overrides: [
        subtitleSettingsProvider.overrideWith(
          () => SubtitleSettingsNotifier(
            loadState: () {
              loads++;
              return pending.future;
            },
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    expect(container.read(subtitleSettingsProvider).fontSize, 16);
    expect(loads, 1);
    pending.complete(SubtitleSettingsState(fontSize: 22));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(subtitleSettingsProvider).fontSize, 22);
    expect(loads, 1);
  });

  test(
    'copyWith preserves, updates, and explicitly clears subtitle colors',
    () {
      const fontColor = Color(0xFF112233);
      const backgroundColor = Color(0xAA445566);
      final initial = SubtitleSettingsState(
        showSubtitlesMap: const {'session': false},
        globalSubtitlesMap: const {'session': true},
        fontFamily: 'Test Font',
        fontColor: fontColor,
        backgroundOpacity: 0.4,
        backgroundColor: backgroundColor,
        borderDepth: 0.75,
        fontSize: 20,
      );

      final updated = initial.copyWith(
        showSubtitlesMap: const {'other': true},
        backgroundOpacity: 0.7,
        fontSize: 24,
      );

      expect(updated.showSubtitlesMap, const {'other': true});
      expect(updated.globalSubtitlesMap, same(initial.globalSubtitlesMap));
      expect(updated.fontFamily, initial.fontFamily);
      expect(updated.fontColor, fontColor);
      expect(updated.backgroundOpacity, 0.7);
      expect(updated.backgroundColor, backgroundColor);
      expect(updated.borderDepth, initial.borderDepth);
      expect(updated.fontSize, 24);
      expect(updated.isShowEnabled('missing'), isTrue);
      expect(updated.isGlobalEnabled('missing'), isFalse);

      final cleared = updated.copyWith(
        clearFontColor: true,
        clearBackgroundColor: true,
      );
      expect(cleared.fontColor, isNull);
      expect(cleared.backgroundColor, isNull);
    },
  );

  test('notifier restores persisted session and appearance settings', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'subtitle_show_map': <String>['first|false', 'second|true', 'invalid'],
      'subtitle_global_map': <String>['first|true'],
      'subtitle_background_opacity': '0.65',
      'subtitle_font_family': 'Noto Sans',
      'subtitle_font_color': 'ff112233',
      'subtitle_background_color': 'aa445566',
      'subtitle_border_depth': '1.25',
      'subtitle_font_size': '22',
    });
    await AppPreferences.init();
    final notifier = SubtitleSettingsNotifier();
    addTearDown(notifier.dispose);

    final restored = await notifier.stream.firstWhere(
      (state) => state.fontFamily == 'Noto Sans',
    );

    expect(restored.isShowEnabled('first'), isFalse);
    expect(restored.isShowEnabled('second'), isTrue);
    expect(restored.isGlobalEnabled('first'), isTrue);
    expect(restored.fontColor, const Color(0xFF112233));
    expect(restored.backgroundColor, const Color(0xAA445566));
    expect(restored.backgroundOpacity, 0.65);
    expect(restored.borderDepth, 1);
    expect(restored.fontSize, 22);
  });

  test('session toggles update dependent state and persistence', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'subtitle_show_map': <String>['session|true'],
      'subtitle_global_map': <String>['session|true'],
    });
    await AppPreferences.init();
    final notifier = SubtitleSettingsNotifier();
    addTearDown(notifier.dispose);
    await notifier.stream.firstWhere(
      (state) => state.isGlobalEnabled('session'),
    );

    notifier.toggleShowSubtitles('session');
    expect(notifier.state.isShowEnabled('session'), isFalse);
    expect(notifier.state.isGlobalEnabled('session'), isFalse);

    notifier.toggleShowSubtitles('session');
    expect(notifier.state.isShowEnabled('session'), isTrue);

    notifier.toggleGlobalSubtitles('session');
    notifier.setGlobalEnabled('session', true);
    notifier.setGlobalEnabled('session', true);
    expect(notifier.state.isGlobalEnabled('session'), isTrue);

    notifier.resetForSession('session');
    expect(notifier.state.isShowEnabled('session'), isTrue);
    expect(notifier.state.isGlobalEnabled('session'), isFalse);

    notifier.toggleShowSubtitles('other');
    notifier.setGlobalEnabled('global', true);
    notifier.ensureSubtitlesEnabled('other');
    expect(notifier.state.isShowEnabled('other'), isTrue);
    notifier.ensureSubtitlesEnabled('other');
    expect(notifier.state.isShowEnabled('other'), isTrue);

    await Future<void>.delayed(const Duration(milliseconds: 10));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('subtitle_show_map'), contains('other|true'));
    expect(prefs.getStringList('subtitle_global_map'), ['global|true']);
  });

  test('appearance setters persist values and clear optional colors', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    final notifier = SubtitleSettingsNotifier();
    addTearDown(notifier.dispose);
    await Future<void>.delayed(Duration.zero);

    notifier.setFontFamily('Rounded');
    notifier.setFontColor(const Color(0xFF123456));
    notifier.setBackgroundOpacity(0.75);
    notifier.setFontSize(24);
    notifier.setBorderDepth(0.8);
    notifier.setBackgroundColor(const Color(0xCC654321));

    expect(notifier.state.fontFamily, 'Rounded');
    expect(notifier.state.fontColor, const Color(0xFF123456));
    expect(notifier.state.backgroundOpacity, 0.75);
    expect(notifier.state.fontSize, 24);
    expect(notifier.state.borderDepth, 0.8);
    expect(notifier.state.backgroundColor, const Color(0xCC654321));

    notifier.setFontColor(null);
    notifier.setBackgroundColor(null);
    expect(notifier.state.fontColor, isNull);
    expect(notifier.state.backgroundColor, isNull);

    await Future<void>.delayed(const Duration(milliseconds: 10));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('subtitle_font_family'), 'Rounded');
    expect(prefs.getString('subtitle_background_opacity'), '0.75');
    expect(prefs.getString('subtitle_font_size'), '24.0');
    expect(prefs.getString('subtitle_border_depth'), '0.8');
    expect(prefs.containsKey('subtitle_font_color'), isFalse);
    expect(prefs.containsKey('subtitle_background_color'), isFalse);
  });

  test('a mutation wins over an in-flight persisted load', () async {
    final pending = Completer<SubtitleSettingsState>();
    final notifier = SubtitleSettingsNotifier(loadState: () => pending.future);
    addTearDown(notifier.dispose);

    notifier.setFontSize(24);
    pending.complete(SubtitleSettingsState(fontSize: 12));
    await Future<void>.delayed(Duration.zero);

    expect(notifier.state.fontSize, 24);
  });

  test('the newest persisted reload wins over an older reload', () async {
    final pending = <Completer<SubtitleSettingsState>>[];
    Future<SubtitleSettingsState> loadState() {
      final completer = Completer<SubtitleSettingsState>();
      pending.add(completer);
      return completer.future;
    }

    final notifier = SubtitleSettingsNotifier(loadState: loadState);
    addTearDown(notifier.dispose);
    final reload = notifier.reloadPersistedState();
    expect(pending, hasLength(2));

    pending[1].complete(SubtitleSettingsState(fontSize: 20));
    await reload;
    pending[0].complete(SubtitleSettingsState(fontSize: 10));
    await Future<void>.delayed(Duration.zero);

    expect(notifier.state.fontSize, 20);
  });

  test('a disposed notifier ignores a late persisted load', () async {
    final pending = Completer<SubtitleSettingsState>();
    final notifier = SubtitleSettingsNotifier(loadState: () => pending.future);
    notifier.dispose();
    pending.complete(SubtitleSettingsState(fontSize: 30));

    await Future<void>.delayed(Duration.zero);
  });

  test(
    'reloadPersistedState awaits in-flight appearance and list writes and ignores stale results',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = _CountingPreferences();
      SharedPreferencesStorePlatform.instance = store;
      await AppPreferences.init();
      final notifier = SubtitleSettingsNotifier(
        loadState: () async => SubtitleSettingsState(fontSize: 18),
      );
      addTearDown(notifier.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.fontSize, 18);

      final writeGate = Completer<void>();
      var blockNext = true;
      store.beforeWrite = () async {
        if (!blockNext) return;
        blockNext = false;
        await writeGate.future;
      };
      store.rejectWrites = true;
      notifier.setFontSize(30);
      await Future<void>.delayed(Duration.zero);

      var reloadDone = false;
      final reload = notifier.reloadPersistedState().then((_) {
        reloadDone = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(reloadDone, isFalse);

      writeGate.complete();
      await reload;
      expect(reloadDone, isTrue);
      expect(notifier.state.appearanceSaveFailed, isFalse);
      expect(notifier.state.fontSize, 18);
    },
  );

  test(
    'setStringList writes are serialized and drained by flushPendingWrites',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = _CountingPreferences();
      SharedPreferencesStorePlatform.instance = store;
      await AppPreferences.init();
      final notifier = SubtitleSettingsNotifier();
      addTearDown(notifier.dispose);
      await Future<void>.delayed(Duration.zero);

      final firstGate = Completer<void>();
      var blocked = false;
      store.beforeWrite = () async {
        if (blocked) return;
        blocked = true;
        await firstGate.future;
      };

      notifier.setGlobalEnabled('first', true);
      notifier.setGlobalEnabled('second', true);
      notifier.setFontSize(22);
      await Future<void>.delayed(Duration.zero);

      // Second list write waits for the first to finish.
      expect(
        store.writes.where((entry) => entry.$1 == 'flutter.subtitle_global_map'),
        hasLength(1),
      );

      var flushed = false;
      final flush = notifier.flushPendingWrites().then((_) => flushed = true);
      await Future<void>.delayed(Duration.zero);
      expect(flushed, isFalse);

      firstGate.complete();
      await flush;
      expect(flushed, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('subtitle_global_map'), [
        'first|true',
        'second|true',
      ]);
      expect(prefs.getString('subtitle_font_size'), '22.0');
    },
  );
}
