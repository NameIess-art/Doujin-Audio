import 'package:flutter/services.dart';

import '../errors/native_result.dart';
import '../logging/app_log_service.dart';
import 'platform_channels.dart';
import 'platform_method_client.dart';

class AppVersionInfo {
  const AppVersionInfo({
    required this.versionName,
    required this.buildNumber,
    this.androidAssetVariant,
    this.platform = 'android',
  });

  static const AppVersionInfo unknown = AppVersionInfo(
    versionName: 'unknown',
    buildNumber: 0,
  );

  final String versionName;
  final int buildNumber;
  final String? androidAssetVariant;
  final String platform;
}

class UpdateInstallResult {
  const UpdateInstallResult({
    required this.ok,
    required this.needsPermission,
    this.message,
  });

  final bool ok;
  final bool needsPermission;
  final String? message;
}

class UpdatePlatformService {
  UpdatePlatformService({MethodChannel? channel})
    : _client = PlatformMethodClient(
        channel ?? const MethodChannel(UpdateChannel.name),
      );

  final PlatformMethodClient _client;

  Future<NativeResult<AppVersionInfo>> getAppVersion() {
    return _client.invoke<AppVersionInfo>(
      UpdateMethod.getAppVersion,
      decode: (value) {
        final map = Map<Object?, Object?>.from(value as Map);
        return AppVersionInfo(
          versionName: map['versionName'] as String,
          buildNumber: (map['buildNumber'] as num).toInt(),
          androidAssetVariant: map['androidAssetVariant'] as String?,
          platform: map['platform'] as String? ?? 'android',
        );
      },
    );
  }

  Future<AppVersionInfo> readCurrentAppVersion() async {
    final result = await getAppVersion();
    if (result case NativeFailure<AppVersionInfo>(
      :final code,
      :final message,
      :final details,
    )) {
      AppLogService.warning(
        'update_platform_method_failed method=getAppVersion code=$code',
        error: <String, Object?>{'message': message, 'details': details},
      );
    }
    return result.valueOrNull ?? AppVersionInfo.unknown;
  }

  Future<NativeResult<bool>> canInstallUnknownApps() {
    return _invokeBool(UpdateMethod.canInstallUnknownApps);
  }

  Future<NativeResult<bool>> openInstallPermissionSettings() {
    return _invokeBool(UpdateMethod.openInstallPermissionSettings);
  }

  Future<NativeResult<bool>> openReleasePage(String url) {
    return _invokeBool(
      UpdateMethod.openReleasePage,
      arguments: <String, Object?>{'url': url},
    );
  }

  Future<NativeResult<UpdateInstallResult>> installApk(String path) {
    return _install(UpdateMethod.installApk, path);
  }

  Future<NativeResult<UpdateInstallResult>> installWindowsUpdate(String path) {
    return _install(UpdateMethod.installWindowsUpdate, path);
  }

  Future<NativeResult<UpdateInstallResult>> _install(
    String method,
    String path,
  ) {
    return _client.invoke<UpdateInstallResult>(
      method,
      arguments: <String, Object?>{'path': path},
      decode: (value) {
        final map = Map<Object?, Object?>.from(value as Map);
        return UpdateInstallResult(
          ok: map['ok'] == true,
          needsPermission: map['needsPermission'] == true,
          message: map['message'] as String?,
        );
      },
    );
  }

  Future<NativeResult<bool>> _invokeBool(String method, {Object? arguments}) {
    return _client.invoke<bool>(
      method,
      arguments: arguments,
      decode: (value) => value as bool,
    );
  }
}
