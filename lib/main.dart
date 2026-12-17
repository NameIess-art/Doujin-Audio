import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app/application/app_bootstrap_controller.dart';
import 'app/application/app_startup.dart';
import 'app/application/windows_runtime_binding.dart';
import 'app/presentation/app_bootstrap_host.dart';
import 'app/presentation/app_error_view.dart';
import 'app/presentation/app_orientation_controller.dart';
import 'app/presentation/music_player_app.dart';
import 'app/theme/theme_provider.dart';
import 'core/logging/app_log_service.dart';
import 'core/network/app_network.dart';
import 'core/persistence/app_preferences.dart';
import 'core/platform/app_lifecycle_platform_service.dart';
import 'features/data_support/application/data_backup_service.dart';
import 'features/library/application/cover_image_cache_policy.dart';
import 'features/settings/application/settings_state.dart'
    show CoverImageResolution;

export 'app/presentation/music_player_app.dart' show MusicPlayerApp;

Future<void> main() async {
  await runZonedGuarded<Future<void>>(
    () async {
      final binding = WidgetsFlutterBinding.ensureInitialized();
      binding.deferFirstFrame();
      var firstFrameAllowed = false;

      void allowFirstFrame() {
        if (firstFrameAllowed) return;
        firstFrameAllowed = true;
        binding.allowFirstFrame();
      }

      AppLogService.installFlutterErrorHandler();
      AppLogService.installPlatformErrorHandler();
      unawaited(AppLogService.initialize());
      ErrorWidget.builder = (details) {
        AppLogService.error(
          'release_error_widget',
          error: details.exception,
          stackTrace: details.stack,
        );
        return AppErrorView.fromFlutterError(details);
      };

      bool? shouldShowOnboarding;
      StartupRestoreOutcome? startupRestoreOutcome;
      final themeProvider = ThemeProvider(loadPersistedState: false);
      final windowsRuntime = Platform.isWindows
          ? WindowsRuntimeBinding()
          : null;

      late final AppBootstrapController appBootstrapController;
      Future<void> loadStartupState() async {
        final lifecycleService = AppLifecyclePlatformService();
        final systemAccentFuture = lifecycleService.getSystemAccentColor();
        // Platform chrome is independent of disk setup. Restore still waits
        // for preferences, the database path and the desktop lifecycle.
        startupRestoreOutcome = await initializeAudioPlayerStartup(
          uiInitialization: _initializePlatformUi(),
          platformReady: Future.wait<void>([
            if (windowsRuntime != null) windowsRuntime.attach(),
            initializePlatformRuntime(),
            AppPreferences.init(),
          ]),
        ) ?? startupRestoreOutcome;
        await themeProvider.reloadPersistedState();
        if (themeProvider.useSystemAccentColor) {
          final systemAccent = await systemAccentFuture;
          if (systemAccent != null) {
            themeProvider.setSystemAccentColor(Color(systemAccent));
          }
        } else {
          unawaited(
            systemAccentFuture.then((systemAccent) {
              if (systemAccent != null) {
                themeProvider.setSystemAccentColor(Color(systemAccent));
              }
            }),
          );
        }
        if (windowsRuntime == null) {
          unawaited(
            lifecycleService.syncAppTheme(
              preset: themeProvider.effectiveStartupPreset.name,
              themeMode: themeProvider.themeMode.name,
              pureBlack: themeProvider.pureBlackTheme,
              widgetColors: Platform.isAndroid
                  ? themeProvider.playbackWidgetColors(
                      highContrast: binding.platformDispatcher.accessibilityFeatures.highContrast,
                    )
                  : null,
            ),
          );
        }
        shouldShowOnboarding = AppPreferences.shouldShowOnboardingSync();
      }

      Future<void> initialize() async {
        try {
          // Install HTTP overrides synchronously without blocking the first
          // frame on proxy isolate spawn and loopback socket binding.
          await AppNetwork.instance.install(startInBackground: true);
          await loadStartupState();
        } catch (_) {
          // Ensure buffered startup logs reach disk before failure recovery
          // offers diagnostic export.
          await AppLogService.ensureInitialized();
          rethrow;
        }
      }

      appBootstrapController = AppBootstrapController(
        initializer: () =>
            windowsRuntime?.initializeStartup(initialize) ?? initialize(),
      );

      runApp(
        AppBootstrapHost(
          controller: appBootstrapController,
          themeProvider: themeProvider,
          appBuilder: () => createAudioPlayerApp(
            shouldShowOnboarding: shouldShowOnboarding!,
            themeProvider: themeProvider,
            startupRestoreOutcome: startupRestoreOutcome,
            onBootstrapSettled: () {
              allowFirstFrame();
              unawaited(
                DataBackupService().cleanupAbandonedWorkDirectories().catchError((
                  Object error,
                  StackTrace stackTrace,
                ) {
                  AppLogService.warning(
                    'abandoned_backup_cleanup_failed',
                    error: error,
                    stackTrace: stackTrace,
                  );
                }),
              );
            },
            windowsRuntime: windowsRuntime,
          ),
          onBootstrapSettled: () {
            if (appBootstrapController.state.phase ==
                AppBootstrapPhase.failure) {
              allowFirstFrame();
            }
          },
        ),
      );
    },
    (error, stackTrace) {
      AppLogService.logZoneError(error, stackTrace);
    },
  );
}

Future<void> _initializePlatformUi() async {
  applyCoverImageCachePolicy(CoverImageResolution.balanced);

  // Initialize platform UI policy alongside the startup services.
  final initFutures = Future.wait([
    if (!Platform.isWindows)
      SystemChrome.setPreferredOrientations(
        AppOrientationPolicy.portrait.allowedOrientations,
      ),
    if (!Platform.isWindows)
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge),
  ]);

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarContrastEnforced: false,
    ),
  );

  await initFutures;
}
