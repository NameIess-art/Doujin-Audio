import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/features/settings/application/permission_status_service.dart';
import 'package:doujin_audio/core/platform/power_platform_service.dart';

void main() {
  test(
    'non-Android snapshot reports platform capabilities as available',
    () async {
      final service = PermissionStatusService(isAndroidOverride: false);

      final snapshot = await service.load();

      expect(snapshot.toJson().values, everyElement(isTrue));
    },
  );

  test('Android snapshot combines existing platform status services', () async {
    final service = PermissionStatusService(
      isAndroidOverride: true,
      powerService: PowerPlatformService(isAndroidOverride: false),
      overlayCheck: () async => false,
      updateInstallCheck: () async => false,
    );

    final snapshot = await service.load();

    expect(snapshot.backgroundRunAllowed, isTrue);
    expect(snapshot.notificationsAllowed, isTrue);
    expect(snapshot.exactAlarmsAllowed, isTrue);
    expect(snapshot.manageFilesAllowed, isTrue);
    expect(snapshot.overlayAllowed, isFalse);
    expect(snapshot.updateInstallsAllowed, isFalse);
    expect(await service.isGranted(PermissionCapability.exactAlarms), isTrue);
  });

  test('Android notifications capability delegates to power platform service', () async {
    final power = _FakePowerService(notificationsAllowed: false);
    final service = PermissionStatusService(
      isAndroidOverride: true,
      powerService: power,
      overlayCheck: () async => true,
      updateInstallCheck: () async => true,
    );

    final snapshot = await service.load();

    expect(snapshot.notificationsAllowed, isFalse);
    expect(await service.openSettings(PermissionCapability.notifications), isTrue);
    expect(power.openNotificationsCount, 1);
  });

  test('failed Android capability check is reported as unavailable', () async {
    final service = PermissionStatusService(
      isAndroidOverride: true,
      powerService: _FakePowerService(),
      overlayCheck: () async => true,
      updateInstallCheck: () => Future<bool>.error(StateError('unavailable')),
    );

    final snapshot = await service.load();

    expect(snapshot.updateInstallsAllowed, isFalse);
    expect(snapshot.overlayAllowed, isTrue);
  });

  test(
    'capability checks and settings actions use the focused contract',
    () async {
      var overlayOpenCount = 0;
      final service = PermissionStatusService(
        isAndroidOverride: true,
        powerService: _FakePowerService(),
        overlayCheck: () async => false,
        overlayOpen: () async {
          overlayOpenCount++;
          return true;
        },
        updateInstallCheck: () async => true,
        updateInstallOpen: () async => true,
      );

      expect(await service.isGranted(PermissionCapability.overlay), isFalse);
      expect(await service.openSettings(PermissionCapability.overlay), isTrue);
      expect(overlayOpenCount, 1);
    },
  );

  test(
    'Android snapshot surfaces vivo sleep standby optimization from diagnostics',
    () async {
      final service = PermissionStatusService(
        isAndroidOverride: true,
        powerService: _FakePowerService(
          diagnostics: const BackgroundRunDiagnostics(
            manufacturer: 'vivo',
            batteryOptimizationExempt: true,
            vendorBackgroundSettingsAvailable: true,
            cleanerForceStopDetected: false,
            sleepStandbyOptimizationEnabled: true,
            screenOffFreezeEnabled: true,
          ),
        ),
        overlayCheck: () async => true,
        updateInstallCheck: () async => true,
      );

      final snapshot = await service.load();

      expect(snapshot.backgroundRunAllowed, isTrue);
      expect(snapshot.sleepStandbyOptimizationEnabled, isTrue);
    },
  );
}

class _FakePowerService extends PowerPlatformService {
  _FakePowerService({this.notificationsAllowed = true, this.diagnostics});

  final bool notificationsAllowed;
  final BackgroundRunDiagnostics? diagnostics;
  int openNotificationsCount = 0;

  @override
  Future<BackgroundRunDiagnostics?> getBackgroundRunDiagnostics() async =>
      diagnostics;

  @override
  Future<bool> isIgnoringBatteryOptimizations({
    bool errorDefault = false,
  }) async => true;

  @override
  Future<bool> canPostNotifications() async => notificationsAllowed;

  @override
  Future<bool> openNotificationSettings() async {
    openNotificationsCount++;
    return true;
  }

  @override
  Future<bool> canScheduleExactAlarms() async => true;

  @override
  Future<bool> canManageAllFilesAccess() async => true;
}
