import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/application/app_bootstrap_controller.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/presentation/app_bootstrap_host.dart';
import 'package:doujin_audio/app/presentation/music_player_app.dart';
import 'package:doujin_audio/app/presentation/onboarding_page.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/core/platform/app_lifecycle_platform_service.dart';
import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:doujin_audio/core/widgets/app_brand_icon.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/features/data_support/application/data_backup_service.dart';
import 'package:doujin_audio/features/settings/application/app_update_service.dart';
import 'package:doujin_audio/features/settings/presentation/settings_providers.dart';
import 'package:doujin_audio/features/settings/presentation/settings_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';

void main() {
  test('bootstrap attempts are single-flight', () async {
    final completer = Completer<void>();
    var attempts = 0;
    final controller = AppBootstrapController(
      initializer: () {
        attempts++;
        return completer.future;
      },
    );
    addTearDown(controller.dispose);

    final first = controller.initialize();
    final second = controller.retry();

    expect(second, same(first));
    expect(attempts, 1);
    expect(controller.state.phase, AppBootstrapPhase.initializing);
    completer.complete();
    await Future.wait(<Future<void>>[first, second]);
    expect(controller.state.phase, AppBootstrapPhase.ready);
  });

  testWidgets('failed startup shows recovery shell and retry enters app', (
    tester,
  ) async {
    var attempts = 0;
    var appBuilds = 0;
    var bootstrapSettledCalls = 0;
    final controller = AppBootstrapController(
      initializer: () async {
        attempts++;
        if (attempts == 1) throw StateError('preferences unavailable');
      },
    );

    await tester.pumpWidget(
      AppBootstrapHost(
        controller: controller,
        themeProvider: ThemeProvider(),
        locale: const Locale('zh'),
        onBootstrapSettled: () => bootstrapSettledCalls++,
        appBuilder: () {
          appBuilds++;
          return const MaterialApp(home: Text('ready app'));
        },
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('app_error_view')),
      findsOneWidget,
    );
    expect(find.text('Doujin Audio 启动失败'), findsOneWidget);
    expect(appBuilds, 0);
    expect(bootstrapSettledCalls, 1);

    await tester.tap(
      find.byKey(const ValueKey<String>('startup_retry_button')),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('ready app'), findsOneWidget);
    expect(attempts, 2);
    expect(appBuilds, 1);
    expect(bootstrapSettledCalls, 1);
  });

  testWidgets('invalid persisted theme can recover through bootstrap retry', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'themeMode': 42});
    await AppPreferences.init();
    final theme = ThemeProvider(loadPersistedState: false);
    addTearDown(theme.dispose);
    expect(theme.themeMode, ThemeMode.system);
    var attempts = 0;
    final controller = AppBootstrapController(
      initializer: () async {
        attempts++;
        await AppPreferences.init();
        await theme.reloadPersistedState();
      },
    );
    await tester.pumpWidget(
      AppBootstrapHost(
        controller: controller,
        themeProvider: theme,
        locale: const Locale('zh'),
        appBuilder: () => const MaterialApp(home: Text('ready app')),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('app_error_view')),
      findsOneWidget,
    );
    expect(find.text('ready app'), findsNothing);
    SharedPreferences.setMockInitialValues({'themeMode': 'dark'});
    await tester.tap(
      find.byKey(const ValueKey<String>('startup_retry_button')),
    );
    await tester.pump();
    await tester.pump();
    expect(theme.themeMode, ThemeMode.dark);
    expect(find.text('ready app'), findsOneWidget);
    expect(attempts, 2);
  });

  testWidgets('successful startup releases the native splash once', (
    tester,
  ) async {
    final initialization = Completer<void>();
    var bootstrapSettledCalls = 0;
    final controller = AppBootstrapController(
      initializer: () => initialization.future,
    );

    await tester.pumpWidget(
      AppBootstrapHost(
        controller: controller,
        themeProvider: ThemeProvider(),
        locale: const Locale('en'),
        onBootstrapSettled: () => bootstrapSettledCalls++,
        appBuilder: () => const MaterialApp(home: Text('ready app')),
      ),
    );
    expect(bootstrapSettledCalls, 0);

    initialization.complete();
    await tester.pump();
    await tester.pump();

    expect(find.text('ready app'), findsOneWidget);
    expect(bootstrapSettledCalls, 1);
    await tester.pump();
    expect(bootstrapSettledCalls, 1);
  });

  testWidgets('a preinitialized bootstrap gate does not restart its work', (
    tester,
  ) async {
    var attempts = 0;
    final controller = AppBootstrapController(
      initializer: () async {
        attempts++;
      },
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AppBootstrapGate(
          controller: controller,
          disposeController: false,
          readyBuilder: (_) => const Text('ready'),
          loadingBuilder: (_) => const Text('loading'),
          failureBuilder: (_, _) => const Text('failure'),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('ready'), findsOneWidget);
    expect(attempts, 1);
  });

  testWidgets(
    'framework renders before hydration and remains mounted during retry',
    (tester) async {
      final firstAttempt = Completer<void>();
      var attempts = 0;
      var attemptsDuringFirstBuild = -1;
      var frameworkBuilds = 0;
      final controller = AppBootstrapController(
        initializer: () {
          attempts++;
          return attempts == 1 ? firstAttempt.future : Future<void>.value();
        },
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: AppBootstrapGate(
            controller: controller,
            disposeController: false,
            initializeAfterFirstFrame: true,
            showReadyWhileInitializing: true,
            readyBuilder: (_) {
              frameworkBuilds++;
              if (attemptsDuringFirstBuild == -1) {
                attemptsDuringFirstBuild = attempts;
              }
              return const Text('framework');
            },
            loadingBuilder: (_) => const Text('loading'),
            failureBuilder: (_, _) => const Text('retry overlay'),
          ),
        ),
      );
      final framework = tester.element(find.text('framework'));
      expect(attemptsDuringFirstBuild, 0);
      expect(find.text('loading'), findsNothing);
      expect(attempts, 1);
      firstAttempt.completeError(StateError('core unavailable'));
      await tester.pump();
      await tester.pump();
      expect(find.text('retry overlay'), findsOneWidget);
      expect(tester.element(find.text('framework')), same(framework));
      await controller.retry();
      await tester.pump();
      expect(find.text('retry overlay'), findsNothing);
      expect(tester.element(find.text('framework')), same(framework));
      expect(frameworkBuilds, 1);
      expect(attempts, 2);
    },
  );

  testWidgets(
    'fresh-install snapshot releases onboarding before pending runtime',
    (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      await AppPreferences.init();
      final showOnboarding = AppPreferences.shouldShowOnboardingSync();
      await AppPreferences.completeOnboarding();
      expect(AppPreferences.shouldShowOnboardingSync(), isFalse);

      final runtimeInitialization = Completer<void>();
      var runtimeAttempts = 0;
      final runtimeController = AppBootstrapController(
        initializer: () {
          runtimeAttempts++;
          return runtimeInitialization.future;
        },
      );
      addTearDown(runtimeController.dispose);
      final language = AppLanguageProvider();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
          ],
          child: MaterialApp(
            home: OnboardingRuntimeGate(
              showOnboarding: showOnboarding,
              runtimeController: runtimeController,
              child: AppBootstrapGate(
                controller: runtimeController,
                disposeController: false,
                readyBuilder: (_) => const Text('runtime ready'),
                loadingBuilder: (_) => const Text('runtime loading'),
                failureBuilder: (_, _) => const Text('runtime failed'),
              ),
            ),
          ),
        ),
      );

      expect(find.text(language.tr('onboarding_title')), findsOneWidget);
      expect(find.text('runtime loading'), findsNothing);
      expect(runtimeAttempts, 0);
      await tester.pump();
      expect(runtimeAttempts, 1);
    },
  );

  testWidgets('leaving onboarding does not notify an ancestor during build', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    final runtimeInitialization = Completer<void>();
    final controller = AppBootstrapController(
      initializer: () => runtimeInitialization.future,
    );
    addTearDown(controller.dispose);
    final language = AppLanguageProvider();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(language),
        ],
        child: MaterialApp(
          builder: (context, child) => ListenableBuilder(
            listenable: controller,
            builder: (context, _) => child!,
          ),
          home: OnboardingRuntimeGate(
            showOnboarding: true,
            runtimeController: controller,
            child: AppBootstrapGate(
              controller: controller,
              disposeController: false,
              readyBuilder: (_) => const Text('ready'),
              loadingBuilder: (_) => const Text('loading'),
              failureBuilder: (_, _) => const Text('failed'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(FilledButton).first);
    await tester.pump();
    expect(tester.takeException(), isNull);
    runtimeInitialization.complete();
    await tester.pump();
    expect(find.text('ready'), findsOneWidget);
  });

  testWidgets('existing install waits for the runtime settlement', (
    tester,
  ) async {
    final runtimeInitialization = Completer<void>();
    final runtimeController = AppBootstrapController(
      initializer: () => runtimeInitialization.future,
    );
    addTearDown(runtimeController.dispose);
    var runtimeSettledCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: OnboardingRuntimeGate(
          showOnboarding: false,
          runtimeController: runtimeController,
          child: AppBootstrapGate(
            controller: runtimeController,
            disposeController: false,
            onBootstrapSettled: () => runtimeSettledCalls++,
            readyBuilder: (_) => const Text('runtime ready'),
            loadingBuilder: (_) => const Text('runtime loading'),
            failureBuilder: (_, _) => const Text('runtime failed'),
          ),
        ),
      ),
    );

    expect(find.text('runtime loading'), findsOneWidget);
    expect(runtimeSettledCalls, 0);

    runtimeInitialization.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('runtime ready'), findsOneWidget);
    expect(runtimeSettledCalls, 1);
  });

  testWidgets('runtime failure settles and exposes recovery UI', (
    tester,
  ) async {
    final runtimeController = AppBootstrapController(
      initializer: () async => throw StateError('runtime failed'),
    );
    addTearDown(runtimeController.dispose);
    var runtimeSettledCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: OnboardingRuntimeGate(
          showOnboarding: false,
          runtimeController: runtimeController,
          child: AppBootstrapGate(
            controller: runtimeController,
            disposeController: false,
            onBootstrapSettled: () => runtimeSettledCalls++,
            readyBuilder: (_) => const Text('runtime ready'),
            loadingBuilder: (_) => const Text('runtime loading'),
            failureBuilder: (_, _) => const Text('runtime failed'),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('runtime failed'), findsOneWidget);
    expect(runtimeSettledCalls, 1);
  });

  testWidgets('startup diagnostics export failures stay in the error shell', (
    tester,
  ) async {
    var exportAttempts = 0;
    final controller = AppBootstrapController(
      initializer: () async => throw StateError('audio session unavailable'),
    );

    await tester.pumpWidget(
      AppBootstrapHost(
        controller: controller,
        themeProvider: ThemeProvider(),
        locale: const Locale('en'),
        appBuilder: () => const SizedBox(),
        exportDiagnostics: () async {
          exportAttempts++;
          throw StateError('picker unavailable');
        },
      ),
    );
    await tester.pump();

    await tester.tap(
      find.byKey(const ValueKey<String>('error_export_diagnostics_button')),
    );
    await tester.pump();
    await tester.pump();

    expect(exportAttempts, 1);
    expect(
      find.byKey(const ValueKey<String>('app_error_view')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('error_export_diagnostics_status')),
      findsOneWidget,
    );
    expect(find.text('Diagnostics export failed'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Windows startup failure shell mounts title bar and reports export success',
    (tester) async {
      var exportAttempts = 0;
      final controller = AppBootstrapController(
        initializer: () async => throw StateError('startup failed'),
      );

      await tester.pumpWidget(
        AppBootstrapHost(
          controller: controller,
          themeProvider: ThemeProvider(),
          locale: const Locale('en'),
          appBuilder: () => const SizedBox(),
          exportDiagnostics: () async {
            exportAttempts++;
          },
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey<String>('app_error_view')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<WindowsWindowCommand>(WindowsWindowCommand.close)),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('error_export_diagnostics_button')),
      );
      await tester.pump();
      await tester.pump();

      expect(exportAttempts, 1);
      expect(find.text('Diagnostics exported'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: kWindowsPlatform,
  );

  testWidgets('startup shell follows dark platform brightness', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final pending = Completer<void>();
    final controller = AppBootstrapController(
      initializer: () => pending.future,
    );

    await tester.pumpWidget(
      AppBootstrapHost(
        controller: controller,
        themeProvider: ThemeProvider(),
        locale: const Locale('en'),
        appBuilder: () => const SizedBox(),
      ),
    );

    final shell = find.byKey(const ValueKey<String>('app_bootstrap_loading'));
    final context = tester.element(shell);
    final theme = Theme.of(context);
    expect(theme.brightness, Brightness.dark);
    expect(theme.scaffoldBackgroundColor, const Color(0xFF141112));
    expect(tester.widget<ColoredBox>(shell).color, const Color(0xFF141112));
    expect(find.byType(MaterialApp), findsNothing);
    expect(find.byType(AppBrandIcon), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Starting Doujin Audio…'), findsNothing);
  });

  testWidgets('blank startup shell follows the persisted background color', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'appThemeColor': 'mint',
      'themeMode': 'dark',
    });
    await AppPreferences.init();
    final pending = Completer<void>();
    final controller = AppBootstrapController(
      initializer: () => pending.future,
    );

    await tester.pumpWidget(
      AppBootstrapHost(
        controller: controller,
        themeProvider: ThemeProvider(),
        locale: const Locale('en'),
        appBuilder: () => const SizedBox(),
      ),
    );

    expect(find.byType(AppBrandIcon), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    final context = tester.element(
      find.byKey(const ValueKey<String>('app_bootstrap_loading')),
    );
    expect(Theme.of(context).scaffoldBackgroundColor, const Color(0xFF101513));
  });

  testWidgets('startup shell honors light appearance over dark system mode', (
    tester,
  ) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'appThemeColor': 'mint',
      'themeMode': 'light',
    });
    await AppPreferences.init();
    final pending = Completer<void>();
    final controller = AppBootstrapController(
      initializer: () => pending.future,
    );

    await tester.pumpWidget(
      AppBootstrapHost(
        controller: controller,
        themeProvider: ThemeProvider(),
        locale: const Locale('en'),
        appBuilder: () => const SizedBox(),
      ),
    );

    final context = tester.element(
      find.byKey(const ValueKey<String>('app_bootstrap_loading')),
    );
    final theme = Theme.of(context);
    expect(theme.brightness, Brightness.light);
    expect(theme.scaffoldBackgroundColor, const Color(0xFFF5FFF9));
  });

  group('system accent discovery under default settings', () {
    AppRuntimeTestFixture.initialize();

    testWidgets(
      'default settings still discover system accent color after first frame and show option in picker',
      (tester) async {
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        await AppPreferences.init();
        const systemBlue = Color(0xFF1E88E5);
        final accentCompleter = Completer<int?>();
        var accentLookups = 0;
        final lifecycleService = _FakeSystemAccentLifecycleService(
          onGetSystemAccentColor: () {
            accentLookups++;
            return accentCompleter.future;
          },
        );
        final themeProvider = ThemeProvider();
        expect(themeProvider.useSystemAccentColor, isFalse);
        expect(themeProvider.systemAccentColor, isNull);

        final harness = AppRuntimeWidgetTestFixture();
        addTearDown(harness.dispose);
        await tester.pumpWidget(
          harness.build(
            const SettingsTab(),
            themeProvider: themeProvider,
            overrides: [
              appLifecyclePlatformServiceProvider.overrideWithValue(
                lifecycleService,
              ),
            ],
          ),
        );
        await tester.pump();

        final i18n = harness.languageProvider;
        await tester.tap(find.text(i18n.tr('section_appearance')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('app_theme_color_tile')));
        await tester.pumpAndSettle();
        expect(accentLookups, 1);
        expect(
          find.byKey(const ValueKey('theme_color_system_option')),
          findsNothing,
        );

        accentCompleter.complete(systemBlue.toARGB32());
        await tester.pumpAndSettle();

        expect(themeProvider.systemAccentColor, systemBlue);
        expect(
          find.byKey(const ValueKey('theme_color_system_option')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('theme_color_system_option')),
        );
        await tester.pumpAndSettle();
        expect(themeProvider.useSystemAccentColor, isTrue);
      },
    );

    testWidgets(
      'MusicPlayerApp populates system accent color after presentation settles under default settings',
      (tester) async {
        // Keep SQLite work inside the widget test's fake clock.
        final database = await AppRuntimeTestFixture.installSharedDatabase();
        addTearDown(() => AppRuntimeTestFixture.disposeSharedDatabase(database));
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        await AppPreferences.init();
        const systemTeal = Color(0xFF00897B);
        var accentLookups = 0;
        final lifecycleService = _FakeSystemAccentLifecycleService(
          onGetSystemAccentColor: () async {
            accentLookups++;
            return systemTeal.toARGB32();
          },
        );
        final themeProvider = ThemeProvider();
        final harness = AppRuntimeWidgetTestFixture();
        addTearDown(harness.dispose);
        var settled = false;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ...createAppRuntimeOverrides(
                persistence: harness.runtimeGraph.persistence,
                runtime: harness.runtimeGraph.runtime,
                warmup: harness.runtimeGraph.warmup,
                playbackCommands: harness.runtimeGraph.playbackCommands,
                keepAlive: harness.runtimeGraph.keepAlive,
                library: harness.runtimeGraph.library,
                playback: harness.runtimeGraph.playback,
                subtitles: harness.runtimeGraph.subtitles,
                timer: harness.runtimeGraph.timer,
                notifications: harness.runtimeGraph.notifications,
                settings: harness.runtimeGraph.settings,
              workTexts: harness.runtimeGraph.workTexts,
            ),
            appUpdateServiceProvider.overrideWithValue(AppUpdateService()),
            themeProviderInstanceProvider.overrideWith((ref) => themeProvider),
            appLanguageProviderInstanceProvider.overrideWithValue(
              harness.languageProvider,
            ),
            appLifecyclePlatformServiceProvider.overrideWithValue(
              lifecycleService,
            ),
          ],
          child: MusicPlayerApp(
            shouldShowOnboarding: false,
            presentationInitializer: () async {},
            runtimeInitializer: () async {},
            onBootstrapSettled: () => settled = true,
          ),
        ),
      );

      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(settled, isTrue);
      expect(accentLookups, 1);
      expect(themeProvider.useSystemAccentColor, isFalse);
      expect(themeProvider.systemAccentColor, systemTeal);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    },
    );

    testWidgets(
      'MusicPlayerApp delays startup restore outcome feedback until presentation is ready',
      (tester) async {
        // Keep SQLite work inside the widget test's fake clock.
        final database = await AppRuntimeTestFixture.installSharedDatabase();
        addTearDown(() => AppRuntimeTestFixture.disposeSharedDatabase(database));
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        await AppPreferences.init();
        final presentationGate = Completer<void>();
        final themeProvider = ThemeProvider();
        final harness = AppRuntimeWidgetTestFixture();
        addTearDown(harness.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ...createAppRuntimeOverrides(
                persistence: harness.runtimeGraph.persistence,
                runtime: harness.runtimeGraph.runtime,
                warmup: harness.runtimeGraph.warmup,
                playbackCommands: harness.runtimeGraph.playbackCommands,
                keepAlive: harness.runtimeGraph.keepAlive,
                library: harness.runtimeGraph.library,
                playback: harness.runtimeGraph.playback,
                subtitles: harness.runtimeGraph.subtitles,
                timer: harness.runtimeGraph.timer,
                notifications: harness.runtimeGraph.notifications,
                settings: harness.runtimeGraph.settings,
                workTexts: harness.runtimeGraph.workTexts,
              ),
              appUpdateServiceProvider.overrideWithValue(AppUpdateService()),
              themeProviderInstanceProvider.overrideWith(
                (ref) => themeProvider,
              ),
              appLanguageProviderInstanceProvider.overrideWithValue(
                harness.languageProvider,
              ),
            ],
            child: MusicPlayerApp(
              shouldShowOnboarding: false,
              startupRestoreOutcome: const StartupRestoreOutcome.succeeded(),
              presentationInitializer: () => presentationGate.future,
              runtimeInitializer: () async {},
            ),
          ),
        );

        final toastText = harness.languageProvider.tr(
          'backup_restore_succeeded',
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(find.text(toastText), findsNothing);

        presentationGate.complete();
        await tester.pump();
        await tester.pump();
        await tester.pump();
        expect(find.text(toastText), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      },
    );
  });
}

class _FakeSystemAccentLifecycleService extends AppLifecyclePlatformService {
  _FakeSystemAccentLifecycleService({required this.onGetSystemAccentColor});

  final Future<int?> Function() onGetSystemAccentColor;

  @override
  Future<int?> getSystemAccentColor() => onGetSystemAccentColor();

  @override
  Future<bool> syncAppTheme({
    required String preset,
    required String themeMode,
    bool pureBlack = false,
    Map<String, int>? widgetColors,
    int? lightWindowBorderColor,
    int? darkWindowBorderColor,
  }) async => true;

  @override
  Future<bool> syncTrayMenu({
    required String open,
    required String toggle,
    required String play,
    required String pause,
    required String previous,
    required String next,
    required String exit,
  }) async => true;
}
