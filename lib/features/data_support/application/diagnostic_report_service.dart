import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';

import '../../../core/cache/app_cache_service.dart';
import '../../../core/persistence/app_database.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/platform/update_platform_service.dart';
import '../../../core/platform/windows_desktop_service.dart';
import '../../player/application/windows_playback_bridge.dart';
import '../../settings/application/settings_repository.dart';
import '../../settings/application/permission_status_service.dart';
import '../../../core/platform/power_platform_service.dart';

class DiagnosticReportService {
  DiagnosticReportService({
    PermissionStatusService? permissionStatusService,
    Future<AppVersionInfo> Function()? appVersionProvider,
    Future<int> Function()? cacheBytesProvider,
    Future<List<File>> Function()? logFilesProvider,
    Future<BackgroundRunDiagnostics?> Function()?
    backgroundRunDiagnosticsProvider,
    Future<Map<String, Object?>> Function()? databaseDiagnosticsProvider,
    Future<Map<String, Object?>> Function()? windowsDiagnosticsProvider,
    String? platformName,
    String? platformVersion,
  }) : _permissionStatusService =
           permissionStatusService ?? PermissionStatusService(),
       _appVersionProvider =
           appVersionProvider ?? UpdatePlatformService().readCurrentAppVersion,
       _cacheBytesProvider =
           cacheBytesProvider ?? AppCacheService.estimateCacheBytes,
       _logFilesProvider = logFilesProvider ?? _defaultLogFiles,
       _backgroundRunDiagnosticsProvider =
           backgroundRunDiagnosticsProvider ??
           PowerPlatformService().getBackgroundRunDiagnostics,
       _databaseDiagnostics =
           databaseDiagnosticsProvider ??
           AppDatabase.instance.loadDiagnosticsSummary,
       _windowsDiagnostics =
           windowsDiagnosticsProvider ?? _readWindowsDiagnostics,
       _platformName = platformName ?? Platform.operatingSystem,
       _platformVersion = platformVersion ?? Platform.operatingSystemVersion;

  final PermissionStatusService _permissionStatusService;
  final Future<AppVersionInfo> Function() _appVersionProvider;
  final Future<int> Function() _cacheBytesProvider;
  final Future<List<File>> Function() _logFilesProvider;
  final Future<BackgroundRunDiagnostics?> Function()
  _backgroundRunDiagnosticsProvider;
  final Future<Map<String, Object?>> Function() _databaseDiagnostics;
  final Future<Map<String, Object?>> Function() _windowsDiagnostics;

  static Future<Map<String, Object?>> _readWindowsDiagnostics() async {
    final desktop = WindowsDesktopService.instance;
    final result = <String, Object?>{
      ...WindowsPlaybackBridge.videoDiagnostics,
      ...SettingsRepository.windowsDiagnosticSettings(),
    };
    try {
      result['hotkeys'] = await desktop.getHotkeyStatus();
    } catch (_) {
      result['hotkeys'] = {'errorCode': 'hotkeys_unavailable'};
    }
    try {
      result['launchAtStartup'] = await desktop.getLaunchAtStartup();
    } catch (_) {
      result['launchAtStartup'] = null;
    }
    return result;
  }

  static Future<Map<String, Object?>> _collect(
    Future<Map<String, Object?>> Function() provider,
  ) async {
    try {
      return await provider();
    } catch (_) {
      return {'errorCode': 'unavailable'};
    }
  }

  final String _platformName;
  final String _platformVersion;

  Future<File> exportReport(String outputPath) async {
    final version = await _appVersionProvider();
    final (permissions, exactAlarmsAllowed) = await (
      _permissionStatusService.load(),
      _permissionStatusService.isGranted(PermissionCapability.exactAlarms),
    ).wait;
    final cacheBytes = await _cacheBytesProvider();
    final backgroundRunDiagnostics = await _backgroundRunDiagnosticsProvider();
    final report = <String, Object?>{
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'appVersion': '${version.versionName}+${version.buildNumber}',
      'platform': _platformName,
      'platformVersion': _platformVersion,
      'databaseDiagnostics': await _collect(_databaseDiagnostics),
      if (_platformName == 'windows')
        'windows': await _collect(_windowsDiagnostics),
      'databaseSchemaVersion': AppDatabase.schemaVersion,
      'applicationCacheBytes': cacheBytes,
      'permissions': {
        ...permissions.toJson(),
        'exactAlarmsAllowed': exactAlarmsAllowed,
      },
      if (backgroundRunDiagnostics != null)
        'backgroundRun': backgroundRunDiagnostics.toJson(),
      'privacy':
          'Generated locally. Credentials, media files, and URL query parameters are excluded.',
    };
    await AppLogService.flush();
    final logPaths = [for (final file in await _logFilesProvider()) file.path];
    await _writeArchive(outputPath, report, logPaths);
    return File(outputPath);
  }

  static Future<void> _writeArchive(
    String outputPath,
    Map<String, Object?> report,
    List<String> logPaths,
  ) => IOOverrides.current == null
      ? Isolate.run(() => _writeArchiveImpl(outputPath, report, logPaths))
      : _writeArchiveImpl(outputPath, report, logPaths);

  static final _windowsPath = RegExp(
    r'''(?:[A-Za-z]:\\|\\\\[^\\\s'"]+\\)[^\r\n'"<>|]*''',
  );
  static final _windowsForwardPath = RegExp(
    r'''\b[A-Za-z]:/[^\s'"<>|]+''',
  );
  static final _unixUserPath = RegExp(
    r'''(?:/(?:storage|sdcard|Users|home|data/user|data/data|mnt/user)/)[^\s'"<>|]+''',
    caseSensitive: false,
  );
  static final _uriFileOrContent = RegExp(
    r'''(?:file|content)://[^\s'"<>|]+''',
    caseSensitive: false,
  );

  static String sanitizeForExport(String raw) {
    var sanitized = AppLogService.sanitize(raw);
    sanitized = sanitized.replaceAll(_uriFileOrContent, '[REDACTED_URI]');
    sanitized = sanitized.replaceAll(_windowsPath, '[REDACTED_PATH]');
    sanitized = sanitized.replaceAll(_windowsForwardPath, '[REDACTED_PATH]');
    sanitized = sanitized.replaceAll(_unixUserPath, '[REDACTED_PATH]');
    return sanitized;
  }

  static String _errorCodeForLogRead(Object error) {
    if (error is PathNotFoundException) return 'file_not_found';
    if (error is PathAccessException) return 'file_access_denied';
    if (error is FileSystemException) return 'file_system_error';
    return 'file_read_error';
  }

  static Future<void> _writeArchiveImpl(
    String outputPath,
    Map<String, Object?> report,
    List<String> logPaths,
  ) async {
    final archive = Archive();
    final logReadErrors = <Map<String, String>>[];
    for (final logPath in logPaths) {
      final logFile = File(logPath);
      final nonEmptySegments = logFile.uri.pathSegments.where(
        (segment) => segment.isNotEmpty,
      );
      final fileName = nonEmptySegments.isNotEmpty
          ? nonEmptySegments.last
          : 'unknown.log';
      try {
        if (!await logFile.exists()) continue;
        final rawBytes = await logFile.readAsBytes();
        final sanitized = sanitizeForExport(
          utf8.decode(rawBytes, allowMalformed: true),
        );
        final bytes = utf8.encode(sanitized);
        archive.addFile(
          ArchiveFile('logs/$fileName', bytes.length, bytes),
        );
      } on Object catch (error) {
        logReadErrors.add(<String, String>{
          'file': fileName,
          'errorCode': _errorCodeForLogRead(error),
        });
      }
    }

    final finalReport = <String, Object?>{
      ...report,
      if (logReadErrors.isNotEmpty) 'logReadErrors': logReadErrors,
    };
    final reportBytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(finalReport),
    );
    archive.addFile(
      ArchiveFile('diagnostic.json', reportBytes.length, reportBytes),
    );

    final output = File(outputPath);
    await output.parent.create(recursive: true);
    await output.writeAsBytes(ZipEncoder().encode(archive), flush: true);
  }

  static Future<List<File>> _defaultLogFiles() async {
    final directoryPath = AppLogService.logDirectoryPath;
    if (directoryPath == null) return const <File>[];
    final directory = Directory(directoryPath);
    if (!await directory.exists()) return const <File>[];
    return directory
        .list(followLinks: false)
        .where((entity) {
          if (entity is! File) return false;
          final lower = entity.path.toLowerCase();
          return lower.endsWith('.log') || lower.endsWith('.txt');
        })
        .cast<File>()
        .toList();
  }
}
