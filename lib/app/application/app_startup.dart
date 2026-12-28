import 'dart:io';

import 'package:audio_session/audio_session.dart';

import '../../core/cache/app_cache_service.dart';
import '../../core/logging/app_log_service.dart';
import '../../core/persistence/app_database.dart';
import '../../features/data_support/application/data_backup_service.dart';
import '../../features/library/application/cover_artwork_store.dart';
import '../../features/player/application/native_playback_repository.dart';

Future<void> initializePlatformRuntime() async {
  // Pre-resolve the platform database directory so AppDatabase opens without
  // extra path_provider lookups during parallel startup reads.
  await AppDatabase.resolveDatabasesPath();
}

Future<StartupRestoreOutcome?> initializeAudioPlayerStartup({
  required Future<void> uiInitialization,
  Future<void>? platformReady,
}) async {
  StartupRestoreOutcome? pendingOutcome;
  await Future.wait<void>([
    AppLogService.measureAsync(
      'app_bootstrap_pre_run_app',
      () => uiInitialization,
    ),
    Future<void>.sync(() async {
      if (platformReady != null) await platformReady;
      pendingOutcome = await DataBackupService().applyAtStartup();
    }),
  ]);
  final restoreOutcome = pendingOutcome;
  if (restoreOutcome?.succeeded == true) {
    final nativePlayback = NativePlaybackRepository();
    try {
      final clearResult = await nativePlayback.clearAll();
      if (clearResult.isFailure) {
        AppLogService.warning(
          'backup_restore_playback_clear_failed',
          error: clearResult.errorCodeOrNull,
        );
      }
      await nativePlayback.resetUsage();
    } finally {
      await nativePlayback.dispose();
    }
    await AppCacheService.clearTemporaryCaches();
    await CoverArtworkStore().clear();
    AppLogService.info('backup_restore_applied');
  } else if (restoreOutcome != null) {
    AppLogService.warning(
      'backup_restore_failed code=${restoreOutcome.errorCode} status=${restoreOutcome.status.name}',
    );
  }
  return restoreOutcome;
}

Future<void> configurePlatformAudioSession() async {
  if (Platform.isWindows) return;
  final session = await AudioSession.instance;
  await session.configure(const AudioSessionConfiguration.music());
}
