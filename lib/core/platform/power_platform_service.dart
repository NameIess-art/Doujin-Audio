import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../errors/native_result.dart';
import '../logging/app_log_service.dart';
import 'app_platform.dart';
import 'platform_channels.dart';
import 'platform_method_client.dart';
import 'power_platform_gateway.dart';

class BackgroundRunDiagnostics {
  const BackgroundRunDiagnostics({
    required this.manufacturer,
    required this.batteryOptimizationExempt,
    required this.vendorBackgroundSettingsAvailable,
    required this.cleanerForceStopDetected,
    this.notificationsEnabled,
    this.sleepStandbyOptimizationEnabled,
    this.screenOffFreezeEnabled,
    this.lastExitReason,
    this.lastExitSubReason,
    this.lastExitDescription,
    this.lastExitTimestampMs,
  });

  final String manufacturer;
  final bool batteryOptimizationExempt;
  final bool vendorBackgroundSettingsAvailable;
  final bool cleanerForceStopDetected;
  final bool? notificationsEnabled;
  final bool? sleepStandbyOptimizationEnabled;
  final bool? screenOffFreezeEnabled;
  final int? lastExitReason;
  final int? lastExitSubReason;
  final String? lastExitDescription;
  final int? lastExitTimestampMs;

  bool get isVivo => manufacturer.toLowerCase() == 'vivo';

  Map<String, Object?> toJson() => <String, Object?>{
    'manufacturer': manufacturer,
    'batteryOptimizationExempt': batteryOptimizationExempt,
    if (notificationsEnabled != null)
      'notificationsEnabled': notificationsEnabled,
    'vendorBackgroundSettingsAvailable': vendorBackgroundSettingsAvailable,
    if (sleepStandbyOptimizationEnabled != null)
      'sleepStandbyOptimizationEnabled': sleepStandbyOptimizationEnabled,
    if (screenOffFreezeEnabled != null)
      'screenOffFreezeEnabled': screenOffFreezeEnabled,
    'cleanerForceStopDetected': cleanerForceStopDetected,
    'lastExitReason': lastExitReason,
    'lastExitSubReason': lastExitSubReason,
    'lastExitDescription': lastExitDescription,
    'lastExitTimestampMs': lastExitTimestampMs,
  };

  factory BackgroundRunDiagnostics.fromMap(Map<dynamic, dynamic> map) {
    return BackgroundRunDiagnostics(
      manufacturer: map['manufacturer'] as String? ?? '',
      batteryOptimizationExempt:
          map['batteryOptimizationExempt'] as bool? ?? false,
      notificationsEnabled: map['notificationsEnabled'] as bool?,
      vendorBackgroundSettingsAvailable:
          map['vendorBackgroundSettingsAvailable'] as bool? ?? false,
      sleepStandbyOptimizationEnabled:
          map['sleepStandbyOptimizationEnabled'] as bool?,
      screenOffFreezeEnabled: map['screenOffFreezeEnabled'] as bool?,
      cleanerForceStopDetected:
          map['cleanerForceStopDetected'] as bool? ?? false,
      lastExitReason: (map['lastExitReason'] as num?)?.toInt(),
      lastExitSubReason: (map['lastExitSubReason'] as num?)?.toInt(),
      lastExitDescription: map['lastExitDescription'] as String?,
      lastExitTimestampMs: (map['lastExitTimestampMs'] as num?)?.toInt(),
    );
  }
}

class PowerPlatformService implements PowerPlatformGateway {
  PowerPlatformService({
    MethodChannel? channel,
    @visibleForTesting bool? isAndroidOverride,
  }) : _client = PlatformMethodClient(
         channel ?? const MethodChannel(PowerChannel.name),
       ),
       _isAndroidOverride = isAndroidOverride;

  final PlatformMethodClient _client;
  final bool? _isAndroidOverride;

  bool get _isAndroid => _isAndroidOverride ?? AppPlatform.isAndroid;
  bool get _isWindows =>
      _isAndroidOverride == null &&
      defaultTargetPlatform == TargetPlatform.windows;

  Future<void> syncPlaybackTimerAlarms({
    required int? timerMode,
    required int? timerDurationMs,
    required bool timerWaitingForPlayback,
    required int? timerEndsAtWallClockMs,
    required bool autoResumeEnabled,
    required int autoResumeHour,
    required int autoResumeMinute,
    required int? autoResumeAtMs,
    required List<String> pausedSessionIds,
    required int generation,
    bool stopAfterCurrentTrack = false,
  }) async {
    if (!_isAndroid && !_isWindows) return;
    const method = PowerMethod.syncPlaybackTimerAlarms;
    final sync = _client.invoke<void>(
      method,
      arguments: {
        'timerMode': timerMode,
        'timerDurationMs': timerDurationMs,
        'timerWaitingForPlayback': timerWaitingForPlayback,
        'timerEndsAtWallClockMs': timerEndsAtWallClockMs,
        'autoResumeEnabled': autoResumeEnabled,
        'autoResumeHour': autoResumeHour,
        'autoResumeMinute': autoResumeMinute,
        'autoResumeAtMs': autoResumeAtMs,
        'pausedSessionIds': pausedSessionIds,
        'generation': generation,
        'stopAfterCurrentTrack': stopAfterCurrentTrack,
      },
      decode: (_) {},
    );
    // COM registration runs on the Windows runner's worker and may outlive
    // the Dart runtime. Keep its reply from blocking playback or shutdown.
    final result = _isWindows
        ? await sync.timeout(
            const Duration(seconds: 2),
            onTimeout: () => const NativeFailure<void>(
              'Windows Task Scheduler did not respond in time.',
              code: NativeErrorCode.serviceUnavailable,
            ),
          )
        : await sync;
    _logFailure(method, result);
  }

  Future<bool> canManageAllFilesAccess() async {
    if (!_isAndroid) return true;
    return _invokeBool(
      PowerMethod.canManageAllFilesAccess,
      missingPluginDefault: true,
      errorDefault: true,
    );
  }

  Future<bool> openManageAllFilesAccessSettings() async {
    if (!_isAndroid) return false;
    return _invokeBool(
      PowerMethod.openManageAllFilesAccessSettings,
      missingPluginDefault: false,
      errorDefault: false,
    );
  }

  Future<bool> isIgnoringBatteryOptimizations({
    bool errorDefault = false,
  }) async {
    if (!_isAndroid) return true;
    return _invokeBool(
      PowerMethod.isIgnoringBatteryOptimizations,
      missingPluginDefault: errorDefault,
      errorDefault: errorDefault,
    );
  }

  Future<bool> openBatteryOptimizationSettings() async {
    if (!_isAndroid) return false;
    return _invokeBool(
      PowerMethod.openBatteryOptimizationSettings,
      missingPluginDefault: false,
      errorDefault: false,
    );
  }

  Future<bool> openBackgroundRunSettings() async {
    if (!_isAndroid) return false;
    return _invokeBool(
      PowerMethod.openBackgroundRunSettings,
      missingPluginDefault: false,
      errorDefault: false,
    );
  }

  Future<bool> canPostNotifications() async {
    if (!_isAndroid) return true;
    return _invokeBool(
      PowerMethod.canPostNotifications,
      missingPluginDefault: true,
      errorDefault: true,
    );
  }

  Future<bool> openNotificationSettings() async {
    if (!_isAndroid) return false;
    return _invokeBool(
      PowerMethod.openNotificationSettings,
      missingPluginDefault: false,
      errorDefault: false,
    );
  }

  Future<bool> canScheduleExactAlarms() async {
    if (!_isAndroid) return true;
    return _invokeBool(
      PowerMethod.canScheduleExactAlarms,
      missingPluginDefault: false,
      errorDefault: false,
    );
  }

  Future<bool> openExactAlarmSettings() async {
    if (!_isAndroid) return false;
    return _invokeBool(
      PowerMethod.openExactAlarmSettings,
      missingPluginDefault: false,
      errorDefault: false,
    );
  }

  Future<Map<dynamic, dynamic>?> getNativeTimerRuntimeState() async {
    if (!_isAndroid) return null;
    final result = await _client.invoke<Map<dynamic, dynamic>?>(
      PowerMethod.getNativeTimerRuntimeState,
      decode: (value) =>
          value == null ? null : Map<dynamic, dynamic>.from(value as Map),
    );
    _logFailure(PowerMethod.getNativeTimerRuntimeState, result);
    return result.valueOrNull;
  }

  Future<BackgroundRunDiagnostics?> getBackgroundRunDiagnostics() async {
    if (!_isAndroid) return null;
    final result = await _client.invoke<BackgroundRunDiagnostics?>(
      PowerMethod.getBackgroundRunDiagnostics,
      decode: (value) => value == null
          ? null
          : BackgroundRunDiagnostics.fromMap(
              Map<dynamic, dynamic>.from(value as Map),
            ),
    );
    _logFailure(PowerMethod.getBackgroundRunDiagnostics, result);
    return result.valueOrNull;
  }

  Future<TimerExecutionResult> executeTimerExpiredNow(int generation) {
    return _executeTimerAction(PowerMethod.executeTimerExpiredNow, generation);
  }

  Future<TimerExecutionResult> executeAutoResumeNow(int generation) {
    return _executeTimerAction(PowerMethod.executeAutoResumeNow, generation);
  }

  Future<TimerExecutionResult> _executeTimerAction(
    String method,
    int generation,
  ) async {
    if (!_isAndroid) return TimerExecutionResult.failed;
    final result = await _client.invoke<TimerExecutionResult>(
      method,
      arguments: <String, Object?>{'generation': generation},
      decode: (value) => TimerExecutionResult.values.firstWhere(
        (candidate) => candidate.name == value,
        orElse: () => TimerExecutionResult.failed,
      ),
    );
    _logFailure(method, result);
    return result.valueOrNull ?? TimerExecutionResult.failed;
  }

  @override
  Future<bool> setKeepScreenOn(bool enabled) async {
    if (!_isAndroid && !_isWindows) return true;
    final result = await _client.invoke<bool>(
      PowerMethod.setKeepScreenOn,
      arguments: <String, Object?>{'enabled': enabled},
      decode: (value) => value as bool? ?? false,
    );
    _logFailure(PowerMethod.setKeepScreenOn, result);
    return result.valueOrNull ?? false;
  }

  Future<bool> _invokeBool(
    String method, {
    required bool missingPluginDefault,
    required bool errorDefault,
  }) async {
    final result = await _client.invoke<bool>(
      method,
      decode: (value) => value as bool,
    );
    if (result case NativeSuccess<bool>(:final value)) {
      return value ?? errorDefault;
    }
    _logFailure(method, result);
    return result.errorCodeOrNull == NativeErrorCode.serviceUnavailable
        ? missingPluginDefault
        : errorDefault;
  }

  void _logFailure<T>(String method, NativeResult<T> result) {
    if (result case NativeFailure<T>(
      :final code,
      :final message,
      :final details,
    )) {
      AppLogService.warning(
        'power_platform_method_failed method=$method code=$code',
        error: <String, Object?>{'message': message, 'details': details},
      );
    }
  }
}

enum TimerExecutionResult { executed, stale, failed }
