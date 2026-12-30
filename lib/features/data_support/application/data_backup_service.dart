import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../core/persistence/app_database.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/security/backup_crypto.dart';
import '../../asmr/application/asmr_auth_service.dart';
import '../../asmr/application/asmr_preferences.dart';
import '../../../core/persistence/app_preferences.dart';
import '../../../core/platform/update_platform_service.dart';
import '../domain/cross_platform_sync_models.dart';
import 'cross_platform_sync_service.dart';

const _portableTopLevelPreferenceKeys = <String>{
  'app_language',
  'themeMode',
  'pureBlackTheme',
  'barGlassEnabled',
  'barStyle',
  'headerBarStyle',
  'menuBarStyle',
  'buttonRadiusLevel',
  'iconButtonRadiusLevel',
  'badgeRadiusLevel',
  'inputRadiusLevel',
  'cardRadiusLevel',
  'coverRadiusLevel',
  'overlayRadiusLevel',
  'toastRadiusLevel',
  'appThemeColor',
  'customThemeColor',
  'useSystemAccentColor',
  'subtitle_background_opacity',
  'subtitle_font_family',
  'subtitle_font_color',
  'subtitle_background_color',
  'subtitle_border_depth',
  'subtitle_font_size',
};

const _portablePlaybackSettingKeys = <String>{
  'asmrApiDomain',
  'dlsiteMetadataLanguage',
  'startupPage',
  'autoCheckUpdates',
  'recordPlaybackProgress',
  'allowVideoPlayback',
  'asmrPlaybackCacheEnabled',
  'hapticFeedbackEnabled',
  'showLocalLibrary',
  'showAsmrOne',
  'showMyPage',
  'workNameDisplay',
  'workLibraryDisplayMode',
  'listeningChartStyle',
  'coverImageResolution',
  'preferEmbeddedCover',
  'audioWaveformEnabled',
  'asmrDownloadConflictPolicy',
  'asmrDownloadRetryCount',
  'asmrDownloadThreadCount',
  'asmrDownloadSpeedLimitMB',
  'asmrDownloadGroups',
  'asmrDownloadSaveMetadata',
  'asmrDownloadSaveCover',
  'asmrDownloadFolderNameFields',
  'librarySortCriterion',
  'librarySortAscending',
  'libraryGroupByLibrary',
  'playlistSortCriterion',
  'playlistSortAscending',
  'playlistGroupByLibrary',
  'searchHistoryFormat',
  'asmrSearchHistory',
  'audioDeviceDisconnectBehavior',
  'audioFocusStrategy',
  'transientAudioFocusLossBehavior',
  'interruptionResumeBehavior',
  'reduceAnimations',
  'sleepModeAutoTrigger',
  'selectedAsrModelId',
  'privatePlayback',
  'headphonesOnly',
  'timerFadeOutDurationSeconds',
  'softTransitionFadeEnabled',
  'resumeOnHeadphoneReconnect',
  'rememberWorkEffectsEnabled',
};

const _backupFormatVersion = 1;
const _defaultMaximumBackupArchiveBytes = 512 * 1024 * 1024;
const _defaultMaximumExpandedBackupBytes = 512 * 1024 * 1024;
const _defaultMaximumManifestBytes = 1024 * 1024;
const _defaultMaximumPreferencesBytes = 16 * 1024 * 1024;
const _defaultMaximumAccountBytes = 1024 * 1024;
const _manifestName = 'manifest.json';
const _databaseName = 'database.sqlite';
const _preferencesName = 'preferences.json';
const _accountName = 'asmr-account.json';
const _stagedRestorePrefix = 'DOUJIN-RESTORE-1\n';
const _allowedArchiveEntries = <String>{
  _manifestName,
  _databaseName,
  _preferencesName,
  _accountName,
};

class BackupFileRecord {
  const BackupFileRecord({required this.length, required this.sha256});

  final int length;
  final String sha256;

  Map<String, Object> toJson() => <String, Object>{
    'length': length,
    'sha256': sha256,
  };

  factory BackupFileRecord.fromJson(Map<String, Object?> json) {
    final length = (json['length'] as num?)?.toInt();
    final digest = json['sha256'];
    if (length == null || length < 0 || digest is! String || digest.isEmpty) {
      throw const FormatException('invalid_backup_manifest');
    }
    return BackupFileRecord(length: length, sha256: digest);
  }
}

class BackupManifest {
  const BackupManifest({
    required this.formatVersion,
    required this.appVersion,
    required this.databaseSchemaVersion,
    required this.platform,
    required this.createdAt,
    required this.containsSensitiveAccountData,
    required this.files,
  });

  final int formatVersion;
  final String appVersion;
  final int databaseSchemaVersion;
  final String platform;
  final DateTime createdAt;
  final bool containsSensitiveAccountData;
  final Map<String, BackupFileRecord> files;

  Map<String, Object?> toJson() => <String, Object?>{
    'formatVersion': formatVersion,
    'appVersion': appVersion,
    'databaseSchemaVersion': databaseSchemaVersion,
    'platform': platform,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'containsSensitiveAccountData': containsSensitiveAccountData,
    'files': files.map((key, value) => MapEntry(key, value.toJson())),
  };

  factory BackupManifest.fromJson(Map<String, Object?> json) {
    final rawFiles = json['files'];
    final createdAt = DateTime.tryParse(json['createdAt']?.toString() ?? '');
    if (rawFiles is! Map || createdAt == null) {
      throw const FormatException('invalid_backup_manifest');
    }
    final files = <String, BackupFileRecord>{};
    for (final entry in rawFiles.entries) {
      if (entry.key is! String || entry.value is! Map) {
        throw const FormatException('invalid_backup_manifest');
      }
      files[entry.key as String] = BackupFileRecord.fromJson(
        Map<String, Object?>.from(entry.value as Map),
      );
    }
    return BackupManifest(
      formatVersion: (json['formatVersion'] as num?)?.toInt() ?? -1,
      appVersion: json['appVersion']?.toString() ?? '',
      databaseSchemaVersion:
          (json['databaseSchemaVersion'] as num?)?.toInt() ?? -1,
      platform: json['platform']?.toString() ?? '',
      createdAt: createdAt,
      containsSensitiveAccountData:
          json['containsSensitiveAccountData'] == true,
      files: Map<String, BackupFileRecord>.unmodifiable(files),
    );
  }
}

class BackupValidationResult {
  const BackupValidationResult({required this.manifest});

  final BackupManifest manifest;
}

class BackupPreviewStats {
  const BackupPreviewStats({
    this.workCount = 0,
    this.reviewCount = 0,
    this.listeningDays = 0,
    this.totalListeningMs = 0,
    this.encrypted = false,
  });

  final int workCount;
  final int reviewCount;
  final int listeningDays;
  final int totalListeningMs;
  final bool encrypted;
}

class BackupInspectionResult {
  const BackupInspectionResult({
    required this.manifest,
    required this.isSamePlatform,
    required this.hasAccountData,
    this.accountName,
    this.previewStats = const BackupPreviewStats(),
  }) : _candidate = null;

  BackupInspectionResult._prepared(
    _DecodedBackup candidate,
    String platform, {
    required this.previewStats,
  }) : _candidate = candidate,
       manifest = candidate.manifest,
       isSamePlatform = candidate.manifest.platform == platform,
       hasAccountData =
           candidate.account.hasCredentials ||
           (candidate.account.token?.trim().isNotEmpty ?? false),
       accountName = candidate.account.name?.trim().isNotEmpty == true
           ? candidate.account.name!.trim()
           : null;

  final _DecodedBackup? _candidate;
  final BackupManifest manifest;
  final bool isSamePlatform;
  final bool hasAccountData;
  final String? accountName;
  final BackupPreviewStats previewStats;

  Future<void> dispose() async {
    final directory = _candidate?.databaseFile.parent;
    if (directory != null && await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

class BackupMergeResult {
  const BackupMergeResult({
    required this.syncSummary,
    required this.accountSynced,
    required this.portableSettingsSynced,
    this.settingsSyncFailed = false,
  });

  final CrossPlatformSyncSummary syncSummary;
  final bool accountSynced;
  final bool portableSettingsSynced;
  final bool settingsSyncFailed;
}

class PendingRestoreJournal {
  const PendingRestoreJournal({
    required this.phase,
    required this.createdAt,
    this.candidateId,
    this.hadOriginalDatabase,
  });

  final String phase;
  final DateTime createdAt;
  final String? candidateId;
  final bool? hadOriginalDatabase;

  Map<String, Object> toJson() => <String, Object>{
    'phase': phase,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'candidateId': ?candidateId,
    'hadOriginalDatabase': ?hadOriginalDatabase,
  };
}

class StartupRestoreOutcome {
  const StartupRestoreOutcome._({
    required this.succeeded,
    this.errorCode,
    required this.status,
  });

  const StartupRestoreOutcome.succeeded()
    : this._(succeeded: true, status: StartupRestoreStatus.succeeded);
  const StartupRestoreOutcome.failed(String errorCode)
    : this._(
        succeeded: false,
        errorCode: errorCode,
        status: errorCode == 'restore_validation_failed'
            ? StartupRestoreStatus.validationFailed
            : StartupRestoreStatus.rolledBack,
      );
  const StartupRestoreOutcome.rollbackFailed()
    : this._(
        succeeded: false,
        errorCode: 'backup_restore_rollback_failed',
        status: StartupRestoreStatus.rollbackFailed,
      );

  final bool succeeded;
  final String? errorCode;
  final StartupRestoreStatus status;
}

enum StartupRestoreStatus {
  succeeded,
  validationFailed,
  rolledBack,
  rollbackFailed,
}

class DataBackupService {
  static final Map<String, Future<void>> _workDirectoryCleanup = {};
  static final Map<String, Completer<void>> _restoreQueues = {};
  static const int defaultMaximumArchiveBytes =
      _defaultMaximumBackupArchiveBytes;

  DataBackupService({
    AppDatabase? database,
    SecureAsmrTokenStore? accountStore,
    Future<AppVersionInfo> Function()? appVersionProvider,
    Future<Directory> Function()? supportDirectoryProvider,
    Future<String> Function()? databasesPathProvider,
    Future<void> Function()? beforeExport,
    DateTime Function()? clock,
    String? platformName,
    int maximumArchiveBytes = _defaultMaximumBackupArchiveBytes,
    int maximumExpandedBytes = _defaultMaximumExpandedBackupBytes,
    int maximumManifestBytes = _defaultMaximumManifestBytes,
    int maximumPreferencesBytes = _defaultMaximumPreferencesBytes,
    int maximumAccountBytes = _defaultMaximumAccountBytes,
  }) : _database = database ?? AppDatabase.instance,
       _accountStore = accountStore ?? SecureAsmrTokenStore(),
       _appVersionProvider =
           appVersionProvider ?? UpdatePlatformService().readCurrentAppVersion,
       _supportDirectoryProvider =
           supportDirectoryProvider ?? getApplicationSupportDirectory,
       _databasesPathProvider = databasesPathProvider,
       _beforeExport = beforeExport,
       _clock = clock ?? DateTime.now,
       _platformName = platformName ?? Platform.operatingSystem,
       _maximumArchiveBytes = maximumArchiveBytes,
       _maximumExpandedBytes = maximumExpandedBytes,
       _maximumManifestBytes = maximumManifestBytes,
       _maximumPreferencesBytes = maximumPreferencesBytes,
       _maximumAccountBytes = maximumAccountBytes;

  final AppDatabase _database;
  final SecureAsmrTokenStore _accountStore;
  final Future<AppVersionInfo> Function() _appVersionProvider;
  final Future<Directory> Function() _supportDirectoryProvider;
  final Future<String> Function()? _databasesPathProvider;
  final Future<void> Function()? _beforeExport;
  final DateTime Function() _clock;
  final String _platformName;
  final int _maximumArchiveBytes;
  final int _maximumExpandedBytes;
  final int _maximumManifestBytes;
  final int _maximumPreferencesBytes;
  final int _maximumAccountBytes;

  int get maximumArchiveBytes => _maximumArchiveBytes;

  Future<File> exportBackup(String outputPath, {String? passphrase}) async {
    await _beforeExport?.call();
    await _database.ensureSyncDeviceIdWhenListeningPresent();
    final workDirectory = await _newWorkDirectory('export');
    final databaseFile = File(path.join(workDirectory.path, _databaseName));
    final output = File(outputPath);
    final temporaryOutput = File('$outputPath.part');
    final trimmedPassphrase = passphrase?.trim() ?? '';
    try {
      await _database.createPortableSnapshot(databaseFile.path);
      final preferences = await AppPreferences.snapshot(
        excludedKeys: const <String>{'timer_runtime_v1'},
      );
      final account = await _accountStore.exportBackupSnapshot();
      final version = await _appVersionProvider();

      await output.parent.create(recursive: true);
      if (await temporaryOutput.exists()) await temporaryOutput.delete();
      final workerRequest = <String, Object?>{
        'workDirectoryPath': workDirectory.path,
        'databasePath': databaseFile.path,
        'temporaryOutputPath': temporaryOutput.path,
        'preferences': preferences,
        'account': account.toJson(),
        'appVersion': '${version.versionName}+${version.buildNumber}',
        'databaseSchemaVersion': AppDatabase.schemaVersion,
        'platform': _platformName,
        'createdAt': _clock().toUtc().toIso8601String(),
        'maximumArchiveBytes': _maximumArchiveBytes,
        'maximumExpandedBytes': _maximumExpandedBytes,
        'maximumManifestBytes': _maximumManifestBytes,
        'maximumPreferencesBytes': _maximumPreferencesBytes,
        'maximumAccountBytes': _maximumAccountBytes,
        if (trimmedPassphrase.isNotEmpty) 'passphrase': trimmedPassphrase,
      };
      await Isolate.run(() => _exportBackupArchive(workerRequest));
      if (await temporaryOutput.length() > _maximumArchiveBytes) {
        throw const FormatException('backup_too_large');
      }
      if (await output.exists()) await output.delete();
      await temporaryOutput.rename(output.path);
      return output;
    } finally {
      if (await temporaryOutput.exists()) await temporaryOutput.delete();
      await _deleteDirectory(workDirectory);
    }
  }

  Future<BackupInspectionResult> prepareBackup(
    String sourcePath, {
    bool allowCrossPlatform = true,
    String? passphrase,
  }) async {
    final directory = await _newWorkDirectory('validation');
    final candidate = await _decodeAndValidate(
      File(sourcePath),
      directory,
      allowCrossPlatform: allowCrossPlatform,
      passphrase: passphrase,
    );
    try {
      final stats = await _database.inspectBackupPreviewStats(
        candidate.databaseFile.path,
      );
      return BackupInspectionResult._prepared(
        candidate,
        _platformName,
        previewStats: BackupPreviewStats(
          workCount: stats.workCount,
          reviewCount: stats.reviewCount,
          listeningDays: stats.listeningDays,
          totalListeningMs: stats.totalListeningMs,
          encrypted: candidate.encrypted,
        ),
      );
    } catch (_) {
      try {
        await _deleteDirectory(directory);
      } catch (cleanupError, cleanupStack) {
        AppLogService.warning(
          'backup_prepare_cleanup_failed',
          error: cleanupError,
          stackTrace: cleanupStack,
        );
      }
      rethrow;
    }
  }

  Future<BackupMergeResult> mergeBackup(
    String sourcePath, {
    required CrossPlatformSyncService syncService,
    bool syncAccountAndPortableSettings = false,
    BackupInspectionResult? inspection,
    String? passphrase,
  }) async {
    final prepared = inspection?._candidate != null
        ? inspection!
        : await prepareBackup(sourcePath, passphrase: passphrase);
    try {
      final decoded = prepared._candidate!;
      final fallbackDeviceId = 'legacy-backup:${decoded.manifest.platform}';
      final interestSettingKeys = <String>[
        for (final entry
            in AsmrPreferencesStore.interestCatalogKeys.entries) ...[
          entry.key,
          entry.value,
        ],
      ];
      final extracted = await _database.extractPortableBackupData(
        candidatePath: decoded.databaseFile.path,
        fallbackDeviceId: fallbackDeviceId,
        interestSettingKeys: interestSettingKeys,
        legacySourceFingerprint:
            decoded.manifest.files[AppDatabase.fileName]?.sha256,
      );
      final rawSync = extracted.syncSnapshot;
      final syncWorkSize =
          rawSync.tracks.length +
          rawSync.history.length +
          rawSync.timeSegments.length +
          rawSync.workStates.length;
      final bundle = syncWorkSize >= 256
          ? await Isolate.run(
              () => _buildBackupSyncBundle(
                rawSync: rawSync,
                platform: decoded.manifest.platform,
                createdAt: decoded.manifest.createdAt,
              ),
            )
          : _buildBackupSyncBundle(
              rawSync: rawSync,
              platform: decoded.manifest.platform,
              createdAt: decoded.manifest.createdAt,
            );
      final summary = await syncService.applySyncBundle(bundle);

      var portableSettingsSynced = false;
      var accountSynced = false;
      var settingsSyncFailed = false;
      if (syncAccountAndPortableSettings) {
        final touchedPreferences = <String, Object?>{};
        String? previousAsmrLanguage;
        late final List<String> previousAsmrCategories;
        AsmrAccountBackupSnapshot? previousAccount;
        var dbSettingsMutated = false;
        var accountAttempted = false;
        try {
          final existingPreferences = await AppPreferences.snapshot();
          final hasDbSettings =
              extracted.asmrContentLanguage != null ||
              (extracted.asmrVisibleCategories?.isNotEmpty ?? false);
          previousAsmrLanguage = hasDbSettings
              ? await _database.loadAppSetting('asmr_content_language_v1')
              : null;
          previousAsmrCategories = hasDbSettings
              ? await _database.loadAsmrVisibleCategoryNames()
              : const <String>[];
          final hasAccount =
              decoded.account.hasCredentials ||
              (decoded.account.token?.trim().isNotEmpty ?? false);
          previousAccount = hasAccount
              ? await _accountStore.exportBackupSnapshot()
              : null;
          portableSettingsSynced = await _mergePortablePreferences(
            decoded.preferences,
            existingPreferences: existingPreferences,
            touchedPreferences: touchedPreferences,
          );
          if (hasDbSettings) {
            await _database.applyPortableBackupDatabaseSettings(
              asmrContentLanguage: extracted.asmrContentLanguage,
              asmrVisibleCategories: extracted.asmrVisibleCategories,
            );
            dbSettingsMutated = true;
            portableSettingsSynced = true;
          }
          if (hasAccount) {
            accountAttempted = true;
            await _accountStore.replaceFromBackup(decoded.account);
            accountSynced = true;
          }
        } catch (error, stackTrace) {
          settingsSyncFailed = true;
          portableSettingsSynced = false;
          accountSynced = false;
          if (accountAttempted && previousAccount != null) {
            try {
              await _accountStore.restoreSnapshotForRollback(previousAccount);
            } catch (rollbackError, rollbackStack) {
              AppLogService.warning(
                'backup_merge_account_rollback_failed',
                error: rollbackError,
                stackTrace: rollbackStack,
              );
            }
          }
          if (dbSettingsMutated) {
            try {
              await _database.saveAppSetting(
                'asmr_content_language_v1',
                previousAsmrLanguage,
              );
              await _database.saveAsmrVisibleCategoryNames(
                previousAsmrCategories,
              );
            } catch (rollbackError, rollbackStack) {
              AppLogService.warning(
                'backup_merge_db_settings_rollback_failed',
                error: rollbackError,
                stackTrace: rollbackStack,
              );
            }
          }
          if (touchedPreferences.isNotEmpty) {
            try {
              await AppPreferences.restoreKeys(touchedPreferences);
            } catch (rollbackError, rollbackStack) {
              AppLogService.warning(
                'backup_merge_preferences_rollback_failed',
                error: rollbackError,
                stackTrace: rollbackStack,
              );
            }
          }
          AppLogService.warning(
            'backup_merge_optional_settings_failed',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }

      return BackupMergeResult(
        syncSummary: summary,
        accountSynced: accountSynced,
        portableSettingsSynced: portableSettingsSynced,
        settingsSyncFailed: settingsSyncFailed,
      );
    } finally {
      await prepared.dispose();
    }
  }

  Future<BackupValidationResult> inspectAndStageRestore(
    String sourcePath, {
    BackupInspectionResult? inspection,
    String? passphrase,
  }) async {
    final prepared = inspection?._candidate != null
        ? inspection!
        : await prepareBackup(
            sourcePath,
            allowCrossPlatform: false,
            passphrase: passphrase,
          );
    try {
      final decoded = prepared._candidate!;
      if (decoded.manifest.platform != _platformName) {
        throw const FormatException('incompatible_backup');
      }
      final source = decoded.databaseFile.parent;
      final existingManifestEntries = <String, Map<String, Object>>{
        for (final entry in decoded.manifest.files.entries)
          entry.key: entry.value.toJson(),
      };
      final entries = await _prepareRestoreEntries(
        source.path,
        existingManifestEntries,
      );
      return await _withRestoreDirectory((restoreDirectory) async {
        final previous = await _readJournal(restoreDirectory);
        if (previous?.phase == 'committing') {
          throw StateError('restore_commit_in_progress');
        }
        await restoreDirectory.create(recursive: true);

        final candidateId = 'candidate_${path.basename(source.path)}';
        final candidate = Directory(
          path.join(restoreDirectory.path, candidateId),
        );
        final pending = File(
          path.join(restoreDirectory.path, 'pending.dabackup'),
        );
        final temporary = File('${pending.path}.$candidateId.part');
        var moved = false;
        var published = false;
        try {
          await source.rename(candidate.path);
          moved = true;
          final preparedJournal = PendingRestoreJournal(
            phase: 'prepared',
            createdAt: _clock(),
            candidateId: candidateId,
          );
          final descriptor = jsonEncode({
            ...preparedJournal.toJson(),
            'databaseSchemaVersion': AppDatabase.schemaVersion,
            'files': entries,
          });
          await temporary.writeAsString(
            '$_stagedRestorePrefix$descriptor',
            flush: true,
          );
          final preparedFile = File(
            path.join(candidate.path, 'journal.json.part'),
          );
          await preparedFile.writeAsString(
            jsonEncode(preparedJournal.toJson()),
            flush: true,
          );
          // The pointer and prepared phase are one atomic publication. Older
          // readers also expect a separate journal, matched by candidate ID.
          await temporary.rename(pending.path);
          published = true;
          try {
            await preparedFile.rename(
              path.join(restoreDirectory.path, 'journal.json'),
            );
          } on FileSystemException catch (error, stackTrace) {
            AppLogService.warning(
              'backup_restore_prepared_journal_failed',
              error: error,
              stackTrace: stackTrace,
            );
          }
          await _cleanupSupersededRestoreCandidates(
            restoreDirectory,
            preserveCandidateId: candidateId,
          );
        } finally {
          if (await temporary.exists()) await temporary.delete();
          if (moved && !published) await _deleteDirectory(candidate);
        }
        return BackupValidationResult(manifest: decoded.manifest);
      });
    } finally {
      await prepared.dispose();
    }
  }

  Future<T> _withRestoreDirectory<T>(
    Future<T> Function(Directory directory) operation,
  ) async {
    final directory = await _restoreDirectory();
    final key = PathMatcher.equivalenceKey(path.absolute(directory.path));
    final previous = _restoreQueues[key];
    final release = Completer<void>();
    _restoreQueues[key] = release;
    try {
      await previous?.future;
      return await operation(directory);
    } finally {
      if (_restoreQueues[key] == release) _restoreQueues.remove(key);
      release.complete();
    }
  }

  Future<StartupRestoreOutcome?> applyAtStartup() =>
      _withRestoreDirectory(_applyAtStartup);

  Future<StartupRestoreOutcome?> _applyAtStartup(
    Directory restoreDirectory,
  ) async {
    final pending = File(path.join(restoreDirectory.path, 'pending.dabackup'));
    final rollbackDirectory = Directory(
      path.join(restoreDirectory.path, 'rollback'),
    );
    final rollbackDatabase = File(
      path.join(rollbackDirectory.path, AppDatabase.fileName),
    );
    PendingRestoreJournal? activeJournal;
    try {
      activeJournal = await _readJournal(restoreDirectory);
    } catch (error, stackTrace) {
      AppLogService.error(
        'backup_restore_journal_unreadable',
        error: error,
        stackTrace: stackTrace,
      );
      return const StartupRestoreOutcome.rollbackFailed();
    }
    final resumeCommit = activeJournal?.phase == 'committing';
    var commitStarted = resumeCommit;
    var validatingCandidate = false;
    try {
      if (resumeCommit &&
          (!await File(
                path.join(rollbackDirectory.path, _preferencesName),
              ).exists() ||
              !await File(
                path.join(rollbackDirectory.path, _accountName),
              ).exists() ||
              (activeJournal!.hadOriginalDatabase != false &&
                  !await rollbackDatabase.exists()))) {
        AppLogService.error('backup_restore_rollback_material_missing');
        return const StartupRestoreOutcome.rollbackFailed();
      }
      if (!await pending.exists()) {
        if (!resumeCommit) {
          await _cleanupSupersededRestoreCandidates(restoreDirectory);
          return null;
        }
        AppLogService.error('backup_restore_pending_missing');
        return const StartupRestoreOutcome.rollbackFailed();
      }
      validatingCandidate = true;
      final staged = await _readStagedCandidate(pending);
      final candidateId = staged?['candidateId'] as String?;
      if (activeJournal?.candidateId != candidateId) {
        if (resumeCommit) {
          AppLogService.error('backup_restore_commit_candidate_mismatch');
          return const StartupRestoreOutcome.rollbackFailed();
        }
        activeJournal = null;
      }
      if (candidateId != null) {
        await _cleanupSupersededRestoreCandidates(
          restoreDirectory,
          preserveCandidateId: candidateId,
        );
      }
      if (activeJournal?.phase == 'committed') {
        await _cleanupCommittedRestoreDirectory(restoreDirectory);
        return const StartupRestoreOutcome.succeeded();
      }
      final decodeDirectory = Directory(
        path.join(restoreDirectory.path, 'decoded'),
      );
      final decoded = staged == null
          ? await _decodeAndValidate(pending, decodeDirectory)
          : await _openStagedCandidate(
              restoreDirectory,
              decodeDirectory,
              candidateId!,
              staged,
            );
      validatingCandidate = false;
      final currentDatabase = await _database.resolveDatabaseFile(
        databasesPathProvider: _databasesPathProvider,
      );
      if (!resumeCommit) {
        activeJournal = PendingRestoreJournal(
          phase: 'committing',
          createdAt: _clock(),
          candidateId: candidateId,
          hadOriginalDatabase: await currentDatabase.exists(),
        );
        await _deleteDirectory(rollbackDirectory);
        await rollbackDirectory.create(recursive: true);
        final previousPreferences = await AppPreferences.snapshot();
        final previousAccount = await _accountStore.exportBackupSnapshot();
        await File(
          path.join(rollbackDirectory.path, _preferencesName),
        ).writeAsString(jsonEncode(previousPreferences), flush: true);
        await File(
          path.join(rollbackDirectory.path, _accountName),
        ).writeAsString(jsonEncode(previousAccount.toJson()), flush: true);

        try {
          await _database.openBeforeRestore();
        } catch (error, stackTrace) {
          // A damaged local database must not abort restoring a valid backup.
          AppLogService.warning(
            'backup_restore_local_db_unreadable',
            error: error,
            stackTrace: stackTrace,
          );
        } finally {
          try {
            await _database.close();
          } catch (error, stackTrace) {
            AppLogService.warning(
              'backup_restore_local_db_close_failed',
              error: error,
              stackTrace: stackTrace,
            );
          }
        }
        if (await currentDatabase.exists()) {
          await _database.backupDatabaseFiles(
            source: currentDatabase,
            destination: rollbackDatabase,
          );
        }
      }

      // On a retried commit the installed database may already be the backup.
      if (await rollbackDatabase.exists()) {
        await _database.preserveNewerListeningData(
          localPath: rollbackDatabase.path,
          candidatePath: decoded.databaseFile.path,
          interestCatalogKeys: AsmrPreferencesStore.interestCatalogKeys,
          keepLocalInterest: AsmrPreferencesStore.keepLocalInterestOnRestore,
        );
      } else {
        await _database.clearActiveSyncDeviceIdInCandidate(
          decoded.databaseFile.path,
        );
      }
      if (!resumeCommit) {
        await _writeJournal(restoreDirectory, activeJournal!);
        commitStarted = true;
      }
      await _database.replaceDatabaseFile(
        candidate: decoded.databaseFile,
        target: currentDatabase,
      );
      await AppPreferences.replaceSnapshot(decoded.preferences);
      await _accountStore.replaceFromBackup(decoded.account);

      await _writeJournal(
        restoreDirectory,
        PendingRestoreJournal(
          phase: 'committed',
          createdAt: _clock(),
          candidateId: candidateId,
        ),
      );
      await _cleanupCommittedRestoreDirectory(restoreDirectory);
      return const StartupRestoreOutcome.succeeded();
    } catch (error, stackTrace) {
      AppLogService.error(
        commitStarted
            ? 'backup_restore_apply_failed'
            : 'backup_restore_preparation_failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (!commitStarted) {
        await _deleteDirectory(restoreDirectory);
        return StartupRestoreOutcome.failed(
          validatingCandidate && error is FormatException
              ? 'restore_validation_failed'
              : 'restore_failed_rolled_back',
        );
      }
      try {
        await _rollback(
          rollbackDirectory,
          hadOriginalDatabase: activeJournal?.hadOriginalDatabase,
        );
        await _deleteDirectory(restoreDirectory);
        return const StartupRestoreOutcome.failed('restore_failed_rolled_back');
      } catch (rollbackError, rollbackStackTrace) {
        AppLogService.error(
          'backup_restore_rollback_failed',
          error: rollbackError,
          stackTrace: rollbackStackTrace,
        );
        return const StartupRestoreOutcome.rollbackFailed();
      }
    }
  }

  Future<Map<String, Object?>?> _readStagedCandidate(File pending) async {
    final file = await pending.open();
    try {
      final prefix = await file.read(_stagedRestorePrefix.length);
      if (String.fromCharCodes(prefix) != _stagedRestorePrefix) return null;
      final bytes = await file.read(_maximumManifestBytes + 1);
      if (bytes.length > _maximumManifestBytes) {
        throw const FormatException('invalid_staged_backup');
      }
      return Map<String, Object?>.from(jsonDecode(utf8.decode(bytes)) as Map);
    } finally {
      await file.close();
    }
  }

  Future<_DecodedBackup> _openStagedCandidate(
    Directory restoreDirectory,
    Directory decodeDirectory,
    String candidateId,
    Map<String, Object?> descriptor,
  ) async {
    if (!RegExp(
      r'^candidate_validation_[a-zA-Z0-9_-]+$',
    ).hasMatch(candidateId)) {
      throw const FormatException('invalid_staged_backup');
    }
    final candidate = Directory(path.join(restoreDirectory.path, candidateId));
    if (await FileSystemEntity.type(candidate.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FormatException('invalid_staged_backup');
    }

    await _deleteDirectory(decodeDirectory);
    await decodeDirectory.create();
    final directoryPath = candidate.path;
    final databasePath = path.join(decodeDirectory.path, _databaseName);
    final limits = <String, Object?>{
      'maximumExpandedBytes': _maximumExpandedBytes,
      'maximumManifestBytes': _maximumManifestBytes,
      'maximumPreferencesBytes': _maximumPreferencesBytes,
      'maximumAccountBytes': _maximumAccountBytes,
    };
    // Keep the sealed database available for interrupted commits. Only the
    // verified working copy is modified and moved into the live DB location.
    final result = await Isolate.run(
      () => _readStagedBackupFiles(
        directoryPath,
        databasePath,
        descriptor,
        limits,
      ),
    );
    final manifest = BackupManifest.fromJson(result.manifest);
    final schema = descriptor['databaseSchemaVersion'];
    if (manifest.platform != _platformName ||
        schema is! int ||
        schema < 1 ||
        schema > AppDatabase.schemaVersion) {
      throw const FormatException('incompatible_backup');
    }
    if (schema < AppDatabase.schemaVersion) {
      await _database.validateAndMigrateRestoreCandidate(databasePath);
    }
    return _DecodedBackup(
      manifest: manifest,
      databaseFile: File(databasePath),
      preferences: result.preferences,
      account: AsmrAccountBackupSnapshot.fromJson(result.account),
    );
  }

  Future<_DecodedBackup> _decodeAndValidate(
    File source,
    Directory decodeDirectory, {
    bool allowCrossPlatform = false,
    String? passphrase,
  }) async {
    try {
      final trimmedPassphrase = passphrase?.trim() ?? '';
      final workerRequest = <String, Object?>{
        'sourcePath': source.path,
        'decodeDirectoryPath': decodeDirectory.path,
        'platform': _platformName,
        'allowCrossPlatform': allowCrossPlatform,
        'databaseSchemaVersion': AppDatabase.schemaVersion,
        'maximumArchiveBytes': _maximumArchiveBytes,
        'maximumExpandedBytes': _maximumExpandedBytes,
        'maximumManifestBytes': _maximumManifestBytes,
        'maximumPreferencesBytes': _maximumPreferencesBytes,
        'maximumAccountBytes': _maximumAccountBytes,
        if (trimmedPassphrase.isNotEmpty) 'passphrase': trimmedPassphrase,
      };
      final workerResult = await Isolate.run(
        () => _decodeBackupArchive(workerRequest),
      );
      final manifest = BackupManifest.fromJson(
        Map<String, Object?>.from(workerResult['manifest']! as Map),
      );
      final databaseFile = File(workerResult['databasePath']! as String);
      await _database.validateAndMigrateRestoreCandidate(databaseFile.path);
      return _DecodedBackup(
        manifest: manifest,
        databaseFile: databaseFile,
        preferences: Map<String, Object?>.from(
          workerResult['preferences']! as Map,
        ),
        account: AsmrAccountBackupSnapshot.fromJson(
          Map<String, Object?>.from(workerResult['account']! as Map),
        ),
        encrypted: workerResult['encrypted'] == true,
      );
    } catch (_) {
      await _deleteDirectory(decodeDirectory);
      rethrow;
    }
  }

  Future<void> _rollback(
    Directory rollbackDirectory, {
    required bool? hadOriginalDatabase,
  }) async {
    final preferencesFile = File(
      path.join(rollbackDirectory.path, _preferencesName),
    );
    final accountFile = File(path.join(rollbackDirectory.path, _accountName));
    if (!await preferencesFile.exists() || !await accountFile.exists()) {
      throw StateError('restore_rollback_missing');
    }
    final currentDatabase = await _database.resolveDatabaseFile(
      databasesPathProvider: _databasesPathProvider,
    );
    final rollbackDatabase = File(
      path.join(rollbackDirectory.path, AppDatabase.fileName),
    );
    await _database.close();
    if (hadOriginalDatabase == false) {
      await _database.deleteDatabaseFiles(currentDatabase);
    } else if (await rollbackDatabase.exists()) {
      await _database.backupDatabaseFiles(
        source: rollbackDatabase,
        destination: currentDatabase,
      );
    } else {
      throw StateError('restore_rollback_database_missing');
    }
    await AppPreferences.replaceSnapshot(
      Map<String, Object?>.from(
        jsonDecode(await preferencesFile.readAsString()) as Map,
      ),
    );
    await _accountStore.restoreSnapshotForRollback(
      AsmrAccountBackupSnapshot.fromJson(
        Map<String, Object?>.from(
          jsonDecode(await accountFile.readAsString()) as Map,
        ),
      ),
    );
  }

  Future<void> _cleanupCommittedRestoreDirectory(
    Directory restoreDirectory,
  ) async {
    try {
      await _deleteDirectory(restoreDirectory);
    } catch (error, stackTrace) {
      AppLogService.warning(
        'backup_restore_committed_cleanup_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _cleanupSupersededRestoreCandidates(
    Directory restoreDirectory, {
    String? preserveCandidateId,
  }) async {
    try {
      if (await FileSystemEntity.type(
            restoreDirectory.path,
            followLinks: false,
          ) !=
          FileSystemEntityType.directory) {
        return;
      }
      await for (final entity in restoreDirectory.list(followLinks: false)) {
        final name = path.basename(entity.path);
        if (entity is Directory && name.startsWith('candidate_')) {
          if (preserveCandidateId != null && name == preserveCandidateId) {
            continue;
          }
          await _deleteDirectory(entity);
        } else if (entity is File &&
            name.startsWith('pending.dabackup.') &&
            name.endsWith('.part')) {
          await entity.delete();
        }
      }
    } on FileSystemException catch (error, stackTrace) {
      AppLogService.warning(
        'backup_restore_candidate_reconciliation_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<Directory> _restoreDirectory() async {
    final support = await _supportDirectoryProvider();
    return Directory(path.join(support.path, 'backup_restore'));
  }

  /// Removes abandoned temporary work directories off the startup critical path.
  Future<void> cleanupAbandonedWorkDirectories() async {
    final support = await _supportDirectoryProvider();
    if (!await support.exists()) return;
    final root = Directory(
      path.join(await support.resolveSymbolicLinks(), 'backup_work'),
    );
    await _workDirectoryCleanup.putIfAbsent(
      PathMatcher.equivalenceKey(root.path),
      () => _cleanupAbandonedWorkDirectories(root),
    );
  }

  Future<Directory> _newWorkDirectory(String prefix) async {
    final root = await _workDirectoryRoot();
    final type = await FileSystemEntity.type(root.path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      throw FileSystemException('invalid_backup_work_directory', root.path);
    }
    await root.create(recursive: true);
    return root.createTemp('${prefix}_');
  }

  Future<Directory> _workDirectoryRoot() async {
    final support = await _supportDirectoryProvider();
    await support.create(recursive: true);
    final root = Directory(
      path.join(await support.resolveSymbolicLinks(), 'backup_work'),
    );
    // Every instance waits for the same first sweep before creating work.
    // Later calls must preserve this process's concurrent exports/validation.
    await _workDirectoryCleanup.putIfAbsent(
      PathMatcher.equivalenceKey(root.path),
      () => _cleanupAbandonedWorkDirectories(root),
    );
    return root;
  }

  Future<void> _cleanupAbandonedWorkDirectories(Directory root) async {
    try {
      if (await FileSystemEntity.type(root.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return;
      }
      await for (final entity in root.list(followLinks: false)) {
        final name = path.basename(entity.path);
        if (entity is! Directory ||
            (!name.startsWith('export_') && !name.startsWith('validation_'))) {
          continue;
        }
        await _deleteDirectory(entity);
      }
    } on FileSystemException catch (error, stackTrace) {
      AppLogService.warning(
        'abandoned_backup_cleanup_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _writeJournal(
    Directory directory,
    PendingRestoreJournal journal,
  ) async {
    final file = File(path.join(directory.path, 'journal.json'));
    final temporary = File('${file.path}.part');
    await temporary.writeAsString(jsonEncode(journal.toJson()), flush: true);
    await temporary.rename(file.path);
  }

  Future<PendingRestoreJournal?> _readJournal(Directory directory) async {
    final file = File(path.join(directory.path, 'journal.json'));
    // Older versions could stop after deleting the journal but before moving
    // its already flushed replacement into place.
    final source = await file.exists() ? file : File('${file.path}.part');
    if (!await source.exists()) return null;
    final json = jsonDecode(await source.readAsString());
    if (json is! Map) throw const FormatException('invalid_restore_journal');
    final phase = json['phase'];
    final createdAt = DateTime.tryParse(json['createdAt']?.toString() ?? '');
    if (phase is! String || createdAt == null) {
      throw const FormatException('invalid_restore_journal');
    }
    return PendingRestoreJournal(
      phase: phase,
      createdAt: createdAt,
      candidateId: json['candidateId'] as String?,
      hadOriginalDatabase: json['hadOriginalDatabase'] is bool
          ? json['hadOriginalDatabase'] as bool
          : null,
    );
  }

  Future<void> _deleteDirectory(Directory directory) async {
    if (await directory.exists()) await directory.delete(recursive: true);
  }

  Future<bool> _mergePortablePreferences(
    Map<String, Object?> backupPreferences, {
    required Map<String, Object> existingPreferences,
    required Map<String, Object?> touchedPreferences,
  }) async {
    void recordTouched(String key) {
      touchedPreferences.putIfAbsent(
        key,
        () => existingPreferences.containsKey(key)
            ? existingPreferences[key]
            : null,
      );
    }

    var changed = false;
    for (final key in _portableTopLevelPreferenceKeys) {
      if (!backupPreferences.containsKey(key)) continue;
      final value = backupPreferences[key];
      final existing = existingPreferences[key];
      final Future<bool>? write = switch (value) {
        String s =>
          existing == s
              ? null
              : () {
                  recordTouched(key);
                  return AppPreferences.setString(key, s);
                }(),
        bool b =>
          existing == b
              ? null
              : () {
                  recordTouched(key);
                  return AppPreferences.setBool(key, b);
                }(),
        int i =>
          existing == i
              ? null
              : () {
                  recordTouched(key);
                  return AppPreferences.setInt(key, i);
                }(),
        List<Object?> list when list.every((e) => e is String) => () {
          final nextList = list.cast<String>();
          if (existing is List<String> &&
              _stringListsEqual(existing, nextList)) {
            return null;
          }
          recordTouched(key);
          return AppPreferences.setStringList(key, nextList);
        }(),
        _ => null,
      };
      if (write == null) continue;
      if (!await write) {
        throw StateError('preferences_write_failed:$key');
      }
      changed = true;
    }
    if (backupPreferences.containsKey('appThemeColor') &&
        !backupPreferences.containsKey('customThemeColor')) {
      if (existingPreferences.containsKey('customThemeColor')) {
        recordTouched('customThemeColor');
        if (!await AppPreferences.remove('customThemeColor', ifPresent: true)) {
          throw StateError('preferences_write_failed:customThemeColor');
        }
        changed = true;
      }
    }

    final rawIncomingPlayback = backupPreferences['playback_settings_v1'];
    if (rawIncomingPlayback is String && rawIncomingPlayback.isNotEmpty) {
      Map<String, Object?>? incomingPlayback;
      try {
        final parsed = jsonDecode(rawIncomingPlayback);
        if (parsed is Map) {
          incomingPlayback = Map<String, Object?>.from(parsed);
        }
      } on Object {
        incomingPlayback = null;
      }
      if (incomingPlayback != null) {
        final localPlayback =
            await AppPreferences.readJson<Map<String, Object?>>(
              'playback_settings_v1',
              (raw) => raw is Map
                  ? Map<String, Object?>.from(raw)
                  : <String, Object?>{},
            ) ??
            <String, Object?>{};
        final mergedPlayback = Map<String, Object?>.of(localPlayback);
        for (final key in _portablePlaybackSettingKeys) {
          if (incomingPlayback.containsKey(key)) {
            mergedPlayback[key] = incomingPlayback[key];
          }
        }
        final incomingTranslation = incomingPlayback['translationSettings'];
        if (incomingTranslation is Map) {
          final nextTranslation = Map<String, Object?>.from(
            incomingTranslation,
          );
          final localTranslation = localPlayback['translationSettings'];
          final keepLocalApiKeyFlag =
              localTranslation is Map &&
              localTranslation['apiKeyConfigured'] == true;
          nextTranslation['apiKeyConfigured'] = keepLocalApiKeyFlag;
          mergedPlayback['translationSettings'] = nextTranslation;
        }
        final incomingPresets = incomingPlayback['customEqPresets'];
        if (incomingPresets is List) {
          final mergedById = <String, Map<String, Object?>>{};
          final localPresets = localPlayback['customEqPresets'];
          if (localPresets is List) {
            for (final item
                in localPresets.whereType<Map<Object?, Object?>>()) {
              final map = Map<String, Object?>.from(item);
              final id = map['id']?.toString() ?? '';
              if (id.isNotEmpty) mergedById[id] = map;
            }
          }
          for (final item
              in incomingPresets.whereType<Map<Object?, Object?>>()) {
            final map = Map<String, Object?>.from(item);
            final id = map['id']?.toString() ?? '';
            if (id.isNotEmpty) mergedById[id] = map;
          }
          mergedPlayback['customEqPresets'] = mergedById.values.toList(
            growable: false,
          );
        }
        if (jsonEncode(mergedPlayback) != jsonEncode(localPlayback)) {
          recordTouched('playback_settings_v1');
          if (!await AppPreferences.writeJson(
            'playback_settings_v1',
            mergedPlayback,
          )) {
            throw StateError('preferences_write_failed:playback_settings_v1');
          }
          changed = true;
        }
      }
    }
    return changed;
  }

  static bool _stringListsEqual(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

Future<void> _exportBackupArchive(Map<String, Object?> request) async {
  final workDirectoryPath = request['workDirectoryPath']! as String;
  final databaseFile = File(request['databasePath']! as String);
  final temporaryOutput = File(request['temporaryOutputPath']! as String);
  final maximumArchiveBytes = request['maximumArchiveBytes']! as int;
  final maximumExpandedBytes = request['maximumExpandedBytes']! as int;
  final maximumManifestBytes = request['maximumManifestBytes']! as int;
  final maximumPreferencesBytes = request['maximumPreferencesBytes']! as int;
  final maximumAccountBytes = request['maximumAccountBytes']! as int;
  final preferencesFile = File(path.join(workDirectoryPath, _preferencesName));
  final accountFile = File(path.join(workDirectoryPath, _accountName));
  _writeLimitedJsonFile(
    preferencesFile,
    request['preferences'],
    maximumPreferencesBytes,
  );
  _writeLimitedJsonFile(accountFile, request['account'], maximumAccountBytes);

  final payloads = <String, File>{
    _databaseName: databaseFile,
    _preferencesName: preferencesFile,
    _accountName: accountFile,
  };
  final records = <String, BackupFileRecord>{};
  var expandedBytes = 0;
  for (final entry in payloads.entries) {
    final record = await _recordBackupFile(entry.value);
    records[entry.key] = record;
    expandedBytes = _checkedBackupExpandedTotal(
      expandedBytes,
      record.length,
      maximumExpandedBytes,
    );
  }
  final manifest = BackupManifest(
    formatVersion: _backupFormatVersion,
    appVersion: request['appVersion']! as String,
    databaseSchemaVersion: request['databaseSchemaVersion']! as int,
    platform: request['platform']! as String,
    createdAt: DateTime.parse(request['createdAt']! as String),
    containsSensitiveAccountData: true,
    files: records,
  );
  final manifestBytes = utf8.encode(
    const JsonEncoder.withIndent('  ').convert(manifest.toJson()),
  );
  if (manifestBytes.length > maximumManifestBytes) {
    throw const FormatException('backup_too_large');
  }
  _checkedBackupExpandedTotal(
    expandedBytes,
    manifestBytes.length,
    maximumExpandedBytes,
  );

  final passphrase = request['passphrase'] as String?;
  final plainArchive = passphrase != null && passphrase.isNotEmpty
      ? File(path.join(workDirectoryPath, 'archive.plain.zip'))
      : temporaryOutput;
  final outputStream = OutputFileStream(plainArchive.path);
  final inputStreams = <InputFileStream>[];
  try {
    final encoder = ZipEncoder()..startEncode(outputStream);
    encoder.add(ArchiveFile.bytes(_manifestName, manifestBytes));
    _addBackupFileToArchive(
      encoder,
      databaseFile,
      _databaseName,
      inputStreams: inputStreams,
      compression: CompressionType.none,
    );
    _addBackupFileToArchive(
      encoder,
      preferencesFile,
      _preferencesName,
      inputStreams: inputStreams,
    );
    _addBackupFileToArchive(
      encoder,
      accountFile,
      _accountName,
      inputStreams: inputStreams,
    );
    encoder.endEncode();
  } finally {
    for (final stream in inputStreams) {
      stream.closeSync();
    }
    await outputStream.close();
  }
  if (passphrase != null && passphrase.isNotEmpty) {
    await BackupCrypto.encryptFile(
      inputFile: plainArchive,
      outputFile: temporaryOutput,
      passphrase: passphrase,
    );
    if (await plainArchive.exists()) await plainArchive.delete();
  }
  if (await temporaryOutput.length() > maximumArchiveBytes) {
    throw const FormatException('backup_too_large');
  }
}

Future<
  ({
    Map<String, Object?> manifest,
    Map<String, Object?> preferences,
    Map<String, Object?> account,
  })
>
_readStagedBackupFiles(
  String candidatePath,
  String databasePath,
  Map<String, Object?> descriptor,
  Map<String, Object?> limits,
) async {
  final records = descriptor['files'] as Map;
  final smallEntries = <String, Map<String, Object?>>{};
  var totalLength = 0;
  for (final name in _allowedArchiveEntries) {
    final file = File(path.join(candidatePath, name));
    final expected = BackupFileRecord.fromJson(
      Map<String, Object?>.from(records[name] as Map),
    );
    // The archive limits were enforced before the staged database was migrated.
    // A migration can grow the on-disk database without expanding the archive.
    final budgetLength = name == _databaseName
        ? BackupManifest.fromJson(
            smallEntries[_manifestName]!,
          ).files[_databaseName]!.length
        : expected.length;
    if (budgetLength > _maximumBackupEntryBytes(name, limits) ||
        await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != expected.length) {
      throw const FormatException('invalid_staged_backup');
    }
    totalLength = _checkedBackupExpandedTotal(
      totalLength,
      budgetLength,
      limits['maximumExpandedBytes']! as int,
    );
    if (name == _databaseName) {
      final sink = File(databasePath).openWrite();
      late Digest digest;
      final input = sha256.startChunkedConversion(
        ChunkedConversionSink<Digest>.withCallback((parts) {
          digest = parts.single;
        }),
      );
      var written = 0;
      try {
        await sink.addStream(
          file.openRead().map((chunk) {
            written += chunk.length;
            if (written > expected.length) {
              throw const FormatException('invalid_staged_backup');
            }
            input.add(chunk);
            return chunk;
          }),
        );
        input.close();
      } finally {
        await sink.close();
      }
      if (written != expected.length || digest.toString() != expected.sha256) {
        throw const FormatException('backup_checksum_mismatch');
      }
    } else {
      final handle = await file.open();
      final List<int> bytes;
      try {
        bytes = await handle.read(expected.length + 1);
      } finally {
        await handle.close();
      }
      if (bytes.length != expected.length ||
          sha256.convert(bytes).toString() != expected.sha256) {
        throw const FormatException('backup_checksum_mismatch');
      }
      smallEntries[name] = Map<String, Object?>.from(
        jsonDecode(utf8.decode(bytes)) as Map,
      );
    }
  }
  return (
    manifest: smallEntries[_manifestName]!,
    preferences: smallEntries[_preferencesName]!..remove('timer_runtime_v1'),
    account: smallEntries[_accountName]!,
  );
}

Future<Map<String, Object?>> _decodeBackupArchive(
  Map<String, Object?> request,
) async {
  final source = File(request['sourcePath']! as String);
  final decodeDirectory = Directory(request['decodeDirectoryPath']! as String);
  final maximumArchiveBytes = request['maximumArchiveBytes']! as int;
  final maximumExpandedBytes = request['maximumExpandedBytes']! as int;
  if (!source.existsSync()) throw const FormatException('backup_missing');
  final archiveLength = source.lengthSync();
  if (archiveLength > maximumArchiveBytes) {
    throw const FormatException('backup_too_large');
  }
  if (decodeDirectory.existsSync()) {
    decodeDirectory.deleteSync(recursive: true);
  }
  decodeDirectory.createSync(recursive: true);

  final encrypted = BackupCrypto.isEncryptedFileSync(source);
  File archiveSource = source;
  File? decryptedArchive;
  var effectiveArchiveLength = archiveLength;
  if (encrypted) {
    final passphrase = request['passphrase'] as String?;
    if (passphrase == null || passphrase.isEmpty) {
      throw const FormatException('backup_passphrase_required');
    }
    decryptedArchive = File(
      path.join(decodeDirectory.path, '_decrypted_backup.zip'),
    );
    BackupCrypto.decryptFileSync(
      inputFile: source,
      outputFile: decryptedArchive,
      passphrase: passphrase,
    );
    archiveSource = decryptedArchive;
    effectiveArchiveLength = decryptedArchive.lengthSync();
    if (effectiveArchiveLength > maximumArchiveBytes) {
      throw const FormatException('backup_too_large');
    }
  }
  _preflightBackupArchive(archiveSource, effectiveArchiveLength, request);
  final input = InputFileStream(archiveSource.path);
  Archive? archive;
  try {
    archive = ZipDecoder().decodeStream(input);
    var actualExpandedBytes = 0;
    final extractedFiles = <String, File>{};
    for (final entry in archive.files) {
      if (!entry.isFile ||
          entry.isSymbolicLink ||
          !_allowedArchiveEntries.contains(entry.name) ||
          extractedFiles.containsKey(entry.name)) {
        throw const FormatException('invalid_backup_entries');
      }
      if (entry.size < 0 ||
          entry.size > _maximumBackupEntryBytes(entry.name, request)) {
        throw const FormatException('backup_too_large');
      }
      final file = File(path.join(decodeDirectory.path, entry.name));
      if (!path.isWithin(decodeDirectory.path, file.path)) {
        throw const FormatException('invalid_backup_entries');
      }
      final output = _LimitedOutputFileStream(file.path, entry.size, (count) {
        actualExpandedBytes = _checkedBackupExpandedTotal(
          actualExpandedBytes,
          count,
          maximumExpandedBytes,
        );
      });
      try {
        entry.writeContent(output);
      } finally {
        output.closeSync();
      }
      if (output.length != entry.size) {
        throw const FormatException('invalid_backup_entry_length');
      }
      extractedFiles[entry.name] = file;
    }
    if (extractedFiles.length != _allowedArchiveEntries.length ||
        !extractedFiles.keys.toSet().containsAll(_allowedArchiveEntries)) {
      throw const FormatException('invalid_backup_entries');
    }

    final manifestRaw = jsonDecode(
      extractedFiles[_manifestName]!.readAsStringSync(),
    );
    if (manifestRaw is! Map) {
      throw const FormatException('invalid_backup_manifest');
    }
    final manifestJson = Map<String, Object?>.from(manifestRaw);
    final manifest = BackupManifest.fromJson(manifestJson);
    final allowCrossPlatform = request['allowCrossPlatform'] == true;
    if (manifest.formatVersion != _backupFormatVersion ||
        manifest.platform.trim().isEmpty ||
        (!allowCrossPlatform && manifest.platform != request['platform']) ||
        manifest.databaseSchemaVersion >
            (request['databaseSchemaVersion']! as int) ||
        !manifest.containsSensitiveAccountData ||
        manifest.files.keys.toSet().length != 3 ||
        !manifest.files.keys.toSet().containsAll(<String>{
          _databaseName,
          _preferencesName,
          _accountName,
        })) {
      throw const FormatException('incompatible_backup');
    }
    for (final name in const <String>[
      _databaseName,
      _preferencesName,
      _accountName,
    ]) {
      final record = manifest.files[name];
      final actual = await _recordBackupFile(extractedFiles[name]!);
      if (record == null ||
          record.length != actual.length ||
          record.sha256 != actual.sha256) {
        throw const FormatException('backup_checksum_mismatch');
      }
    }
    final preferencesRaw = jsonDecode(
      extractedFiles[_preferencesName]!.readAsStringSync(),
    );
    if (preferencesRaw is! Map) {
      throw const FormatException('invalid_preferences_backup');
    }
    final preferences = Map<String, Object?>.from(preferencesRaw)
      ..remove('timer_runtime_v1');
    final accountRaw = jsonDecode(
      extractedFiles[_accountName]!.readAsStringSync(),
    );
    if (accountRaw is! Map) {
      throw const FormatException('invalid_account_backup');
    }
    return <String, Object?>{
      'manifest': manifestJson,
      'databasePath': extractedFiles[_databaseName]!.path,
      'preferences': preferences,
      'account': Map<String, Object?>.from(accountRaw),
      'encrypted': encrypted,
    };
  } catch (_) {
    if (decodeDirectory.existsSync()) {
      decodeDirectory.deleteSync(recursive: true);
    }
    rethrow;
  } finally {
    archive?.clearSync();
    input.closeSync();
    if (decryptedArchive != null && decryptedArchive.existsSync()) {
      decryptedArchive.deleteSync();
    }
  }
}

void _preflightBackupArchive(
  File source,
  int archiveLength,
  Map<String, Object?> request,
) {
  final input = InputFileStream(source.path);
  final directory = ZipDirectory();
  try {
    directory.read(input);
    final names = <String>{};
    var declaredExpandedBytes = 0;
    final maximumExpandedBytes = request['maximumExpandedBytes']! as int;
    for (final header in directory.fileHeaders) {
      final name = header.filename;
      final localFile = header.file;
      final expectedLocalCompression = switch (header.compressionMethod) {
        ZipFile.zipCompressionStore => CompressionType.none,
        ZipFile.zipCompressionDeflate => CompressionType.deflate,
        _ => null,
      };
      final unixMode = header.externalFileAttributes >> 16;
      final isSymbolicLink =
          header.versionMadeBy >> 8 == 3 && unixMode & 0xf000 == 0xa000;
      if (name.endsWith('/') ||
          name.endsWith('\\') ||
          isSymbolicLink ||
          expectedLocalCompression == null ||
          localFile == null ||
          localFile.filename != name ||
          localFile.compressionMethod != expectedLocalCompression ||
          localFile.flags & 1 != 0 ||
          header.generalPurposeBitFlag & 1 != 0 ||
          !_allowedArchiveEntries.contains(name) ||
          !names.add(name)) {
        throw const FormatException('invalid_backup_entries');
      }
      if (header.uncompressedSize < 0 ||
          header.uncompressedSize > _maximumBackupEntryBytes(name, request) ||
          header.compressedSize < 0 ||
          header.compressedSize > archiveLength) {
        throw const FormatException('backup_too_large');
      }
      declaredExpandedBytes = _checkedBackupExpandedTotal(
        declaredExpandedBytes,
        header.uncompressedSize,
        maximumExpandedBytes,
      );
    }
    if (directory.totalCentralDirectoryEntries !=
            directory.fileHeaders.length ||
        !names.containsAll(_allowedArchiveEntries) ||
        names.length != _allowedArchiveEntries.length) {
      throw const FormatException('invalid_backup_entries');
    }
  } finally {
    for (final header in directory.fileHeaders) {
      header.file?.closeSync();
    }
    input.closeSync();
  }
}

int _maximumBackupEntryBytes(String name, Map<String, Object?> request) =>
    switch (name) {
      _manifestName => request['maximumManifestBytes']! as int,
      _preferencesName => request['maximumPreferencesBytes']! as int,
      _accountName => request['maximumAccountBytes']! as int,
      _databaseName => request['maximumExpandedBytes']! as int,
      _ => 0,
    };

int _checkedBackupExpandedTotal(
  int current,
  int additional,
  int maximumExpandedBytes,
) {
  if (additional < 0 || current > maximumExpandedBytes - additional) {
    throw const FormatException('backup_too_large');
  }
  return current + additional;
}

void _writeLimitedJsonFile(File file, Object? value, int limit) {
  final bytes = utf8.encode(jsonEncode(value));
  if (bytes.length > limit) {
    throw const FormatException('backup_too_large');
  }
  file.writeAsBytesSync(bytes, flush: true);
}

Future<BackupFileRecord> _recordBackupFile(File file) async {
  final length = await file.length();
  final digest = await sha256.bind(file.openRead()).first;
  return BackupFileRecord(length: length, sha256: digest.toString());
}

void _addBackupFileToArchive(
  ZipEncoder encoder,
  File file,
  String name, {
  required List<InputFileStream> inputStreams,
  CompressionType? compression,
}) {
  final input = InputFileStream(file.path);
  inputStreams.add(input);
  final entry = ArchiveFile.stream(name, input)..compression = compression;
  encoder.add(entry);
}

class _DecodedBackup {
  const _DecodedBackup({
    required this.manifest,
    required this.databaseFile,
    required this.preferences,
    required this.account,
    this.encrypted = false,
  });

  final BackupManifest manifest;
  final File databaseFile;
  final Map<String, Object?> preferences;
  final AsmrAccountBackupSnapshot account;
  final bool encrypted;
}

class _LimitedOutputFileStream extends OutputFileStream {
  _LimitedOutputFileStream(String filePath, this.maximumLength, this.onWrite)
    : super.withFileHandle(FileHandle(filePath, mode: FileAccess.write));

  final int maximumLength;
  final void Function(int count) onWrite;

  void _reserve(int count) {
    if (count < 0 || length > maximumLength - count) {
      throw const FormatException('invalid_backup_entry_length');
    }
    onWrite(count);
  }

  @override
  void writeByte(int value) {
    _reserve(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final count = length ?? bytes.length;
    _reserve(count);
    super.writeBytes(bytes, length: count);
  }
}

CrossPlatformSyncBundle _buildBackupSyncBundle({
  required PersistedCrossPlatformSyncSnapshot rawSync,
  required String platform,
  required DateTime createdAt,
}) => CrossPlatformSyncBundle(
  formatVersion: CrossPlatformSyncBundle.currentFormatVersion,
  deviceId: rawSync.deviceId,
  deviceName: platform,
  platform: platform,
  exportedAt: createdAt,
  tracks: [
    for (final row in rawSync.tracks)
      SyncTrackStateEntry(
        workKey: row.workKey,
        relativePath: row.relativePath,
        positionMs: row.positionMs,
        lastPlayedAtMs: row.lastPlayedAtMs,
        isFavorite: row.isFavorite,
        progressUpdatedAtMs: row.progressUpdatedAtMs,
        favoriteUpdatedAtMs: row.favoriteUpdatedAtMs,
        updatedAtMs: row.updatedAtMs,
      ),
  ],
  deviceDayLedger: rawSync.deviceDayLedger,
  deviceWorkDayLedger: rawSync.deviceWorkDayLedger,
  history: [
    for (final row in rawSync.history)
      SyncHistoryWorkEntry(
        workKey: row.workKey,
        title: row.title,
        subtitle: row.subtitle,
        remoteCoverUrl: row.remoteCoverUrl,
        lastPlayedAtMs: row.lastPlayedAtMs,
        updatedAtMs: row.updatedAtMs,
      ),
  ],
  deletedHistory: rawSync.deletedHistory,
  timeSegments: [
    for (final row in rawSync.timeSegments)
      SyncTimeSegmentEntry(
        id: row.id,
        workKey: row.workKey,
        relativePath: row.relativePath,
        name: row.name,
        startMs: row.startMs,
        endMs: row.endMs,
        colorValue: row.colorValue,
        createdAtMs: row.createdAtMs,
        updatedAtMs: row.updatedAtMs,
      ),
  ],
  deletedTimeSegments: rawSync.deletedTimeSegments,
  collections: rawSync.collections,
  interests: CrossPlatformSyncService.buildPortableInterestsJson(
    deviceId: rawSync.deviceId,
    interestSettings: rawSync.interestSettings,
  ),
  workStates: [
    for (final row in rawSync.workStates)
      SyncWorkStateEntry(
        workKey: row.workKey,
        rjCode: row.rjCode,
        workTitle: row.workTitle,
        circleName: row.circleName,
        voiceActors: row.voiceActors,
        tags: row.tags,
        releaseDateMs: row.releaseDateMs,
        salesCount: row.salesCount,
        rating: row.rating,
        detailUpdatedAtMs: row.detailUpdatedAtMs,
        listenStatus: row.listenStatus,
        userRating: row.userRating,
        reviewText: row.reviewText,
        reviewUpdatedAtMs: row.reviewUpdatedAtMs,
      ),
  ],
);

// Keep the isolate closure separate from the queue callback and its live database.
Future<Map<String, Object>> _prepareRestoreEntries(
  String sourcePath,
  Map<String, Map<String, Object>> manifest,
) => IOOverrides.current == null
    ? Isolate.run(() => _flushAndRecordRestoreEntries(sourcePath, manifest))
    : _flushAndRecordRestoreEntries(sourcePath, manifest);

Future<Map<String, Object>> _flushAndRecordRestoreEntries(
  String sourceDirPath,
  Map<String, Map<String, Object>> existingManifestEntries,
) async {
  final entries = <String, Object>{};
  for (final name in _allowedArchiveEntries) {
    final file = File(path.join(sourceDirPath, name));
    // Flush the decoded files before publishing the pointer to them.
    final handle = await file.open(mode: FileMode.append);
    try {
      await handle.flush();
    } finally {
      await handle.close();
    }
    entries[name] = name == _databaseName || name == _manifestName
        ? (await _recordBackupFile(file)).toJson()
        : existingManifestEntries[name]!;
  }
  return entries;
}
