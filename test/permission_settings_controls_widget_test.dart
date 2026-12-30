import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/presentation/app_settings_group_card.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/core/widgets/app_settings_action_tile.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/shimmer_loading.dart';
import 'package:doujin_audio/core/platform/power_platform_service.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/ui/ui_operation_service.dart';
import 'package:doujin_audio/features/settings/presentation/permission_settings_controls.dart';
import 'package:doujin_audio/features/settings/application/permission_status_service.dart';

void main() {
  setUp(UiInteractionCoordinator.instance.resetForTest);
  tearDown(UiInteractionCoordinator.instance.resetForTest);

  testWidgets('permission queries and results wait for idle', (tester) async {
    final coordinator = UiInteractionCoordinator.instance;
    final animation = Object();
    final pending = Completer<PermissionStatusSnapshot>();
    final service = _TestPermissionStatusService(pending.future);
    coordinator.beginInteraction(animation);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            AppLanguageProvider(),
          ),
        ],
        child: MaterialApp(
          home: PermissionSettingsControls(statusService: service),
        ),
      ),
    );
    await tester.pump();
    expect(service.reads, 0);
    coordinator.cancelInteraction(animation);
    await tester.pump();
    expect(service.reads, 1);

    coordinator.beginInteraction(animation);
    pending.complete(_TestPermissionStatusService.granted);
    await tester.pump();
    await tester.pump();
    final enabledLabel = AppLanguageProvider().tr('permission_enabled');
    expect(find.text(enabledLabel), findsNothing);
    coordinator.cancelInteraction(animation);
    await tester.pumpAndSettle();
    expect(find.byType(PermissionStatusBadge), findsNWidgets(6));
    expect(find.text(enabledLabel), findsNWidgets(6));
    expect(find.byType(TextButton), findsNothing);
  });

  testWidgets('disposed permission controls skip queued queries', (
    tester,
  ) async {
    final coordinator = UiInteractionCoordinator.instance;
    final animation = Object();
    final service = _TestPermissionStatusService();
    coordinator.beginInteraction(animation);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            AppLanguageProvider(),
          ),
        ],
        child: MaterialApp(
          home: PermissionSettingsControls(statusService: service),
        ),
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    coordinator.cancelInteraction(animation);
    await tester.pump();
    expect(service.reads, 0);
    expect(coordinator.pendingCommitCount, 0);
  });

  testWidgets('hidden permission controls query once when uncovered', (
    tester,
  ) async {
    final coordinator = UiInteractionCoordinator.instance;
    final animation = Object();
    final navigator = GlobalKey<NavigatorState>();
    final service = _TestPermissionStatusService();
    coordinator.beginInteraction(animation);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            AppLanguageProvider(),
          ),
        ],
        child: MaterialApp(
          navigatorKey: navigator,
          home: PermissionSettingsControls(statusService: service),
        ),
      ),
    );
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('covering page')),
        ),
      ),
    );
    await tester.pump();
    coordinator.cancelInteraction(animation);
    await tester.pumpAndSettle();
    expect(service.reads, 0);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(service.reads, 1);
    expect(find.byType(PermissionStatusBadge), findsNWidgets(6));
    expect(find.byType(TextButton), findsNothing);
  });

  testWidgets('permission settings use independent rows with status buttons', (
    tester,
  ) async {
    final language = AppLanguageProvider();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(language),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: PermissionSettingsControls(
              statusService: PermissionStatusService(
                isAndroidOverride: true,
                powerService: PowerPlatformService(isAndroidOverride: false),
                overlayCheck: () async => false,
                updateInstallCheck: () async => false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final titles = [
      'allow_background_run',
      'notification_permission_title',
      'exact_alarm_permission_title',
      'manage_files_permission_title',
      'overlay_permission_title',
      'install_permission_title',
    ];
    expect(find.byType(AppSettingsActionTile), findsNWidgets(titles.length));
    expect(find.byType(AppSettingsGroupCard), findsOneWidget);
    expect(find.byType(Card), findsNWidgets(titles.length));
    expect(find.byType(Divider), findsNothing);
    for (final titleKey in titles) {
      final tile = find.widgetWithText(ListTile, language.tr(titleKey));
      expect(tile, findsOneWidget);
      expect(tester.widget<ListTile>(tile).subtitle, isNull);
      expect(
        find.ancestor(of: tile, matching: find.byType(Card)),
        findsOneWidget,
      );
    }
    expect(find.byType(PermissionStatusBadge), findsNWidgets(titles.length));
    expect(find.byType(TextButton), findsNothing);
    expect(find.text(language.tr('permission_enabled')), findsNWidgets(4));
    expect(find.byIcon(Icons.notifications_rounded), findsOneWidget);
    expect(find.text(language.tr('permission_not_enabled')), findsNWidgets(2));
    final cards = find.byType(Card);
    for (var index = 0; index < titles.length - 1; index++) {
      final gap =
          tester.getTopLeft(cards.at(index + 1)).dy -
          tester.getBottomRight(cards.at(index)).dy;
      expect(gap, closeTo(AppSpacing.xxs, 0.001));
    }
    for (final card in tester.widgetList<Card>(cards)) {
      expect(
        card.shape,
        const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppRadius.card)),
        ),
      );
    }
    expect(find.text(language.tr('permission_group_playback')), findsNothing);
    expect(
      find.text(language.tr('permission_group_reliability')),
      findsNothing,
    );
    expect(find.text(language.tr('permission_group_advanced')), findsNothing);
    expect(find.text(language.tr('permission_state_authorized')), findsNothing);
    expect(
      find.text(language.tr('permission_state_unauthorized')),
      findsNothing,
    );
    expect(find.text(language.tr('permission_state_restricted')), findsNothing);
    expect(
      find.text(language.tr('permission_state_recommended')),
      findsNothing,
    );
  });

  testWidgets(
    'background permission reflects the battery exemption after resuming',
    (tester) async {
      final language = AppLanguageProvider();
      final powerService = _PowerWithoutExactAlarms();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
            uiOperationServiceProvider.overrideWithValue(UiOperationService()),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: PermissionSettingsControls(
                statusService: PermissionStatusService(
                  isAndroidOverride: true,
                  powerService: powerService,
                  overlayCheck: () async => false,
                  updateInstallCheck: () async => false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final backgroundRunTile = find.widgetWithText(
        ListTile,
        language.tr('allow_background_run'),
      );
      Finder statusLabel(String key) => find.descendant(
        of: backgroundRunTile,
        matching: find.text(language.tr(key)),
      );

      expect(statusLabel('permission_enabled'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('permission_sleep_standby_inline_warning')),
        findsOneWidget,
      );
      expect(
        find.text(language.tr('permission_sleep_standby_inline_warning')),
        findsOneWidget,
      );
      final warningBadge = find.descendant(
        of: backgroundRunTile,
        matching: find.byKey(const ValueKey('permission_status_badge_content')),
      );
      final warningDecoration =
          tester.widget<DecoratedBox>(warningBadge).decoration
              as ShapeDecoration;
      expect(
        warningDecoration.color,
        AppDesignTokens.of(tester.element(warningBadge)).warningContainer,
      );

      Future<void> resumeApp() async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
      }

      powerService.backgroundRunAllowed = false;
      await resumeApp();
      expect(statusLabel('permission_not_enabled'), findsOneWidget);

      powerService.backgroundRunAllowed = true;
      powerService.notificationsAllowed = false;
      await resumeApp();
      expect(statusLabel('permission_enabled'), findsOneWidget);

      final notifications = find.widgetWithText(
        ListTile,
        language.tr('notification_permission_title'),
      );
      Finder notificationStatus(String key) => find.descendant(
        of: notifications,
        matching: find.text(language.tr(key)),
      );
      expect(notificationStatus('permission_not_enabled'), findsOneWidget);
      await tester.tap(notifications);
      await tester.pumpAndSettle();
      expect(
        find.text(language.tr('permission_notification_description')),
        findsOneWidget,
      );
      await tester.tap(find.text(language.tr('go_settings')));
      await tester.pumpAndSettle();
      expect(powerService.notificationSettingsOpens, 1);
      expect(powerService.backgroundSettingsOpens, 0);
      powerService.notificationsAllowed = true;
      await resumeApp();
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();
      expect(notificationStatus('permission_enabled'), findsOneWidget);

      await tester.tap(backgroundRunTile);
      await tester.pumpAndSettle();
      expect(
        find.textContaining(language.tr('permission_sleep_standby_warning')),
        findsOneWidget,
      );
      await tester.tap(find.text(language.tr('go_settings')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();

      expect(powerService.backgroundSettingsOpens, 1);
      expect(powerService.exactAlarmChecks, greaterThan(0));
      await tester.tap(find.text(language.tr('exact_alarm_permission_title')));
      await tester.pumpAndSettle();
      expect(
        find.text(language.tr('permission_exact_alarms_description')),
        findsOneWidget,
      );
      await tester.tap(find.text(language.tr('go_settings')));
      await tester.pumpAndSettle();
      expect(powerService.exactAlarmSettingsOpens, 1);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'permission capsules fade from their placeholders over 300 ms',
    (tester) async {
      final language = AppLanguageProvider();
      final pending = Completer<PermissionStatusSnapshot>();
      final service = _TestPermissionStatusService(pending.future);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: PermissionSettingsControls(statusService: service),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsNothing);

      final shimmerFinders = find.byType(ShimmerLoader);
      expect(shimmerFinders, findsNWidgets(6));

      final firstPlaceholderRect = tester.getRect(shimmerFinders.first);
      expect(firstPlaceholderRect.height, 32.0);

      pending.complete(
        const PermissionStatusSnapshot(
          exactAlarmsAllowed: true,
          backgroundRunAllowed: false,
          manageFilesAllowed: false,
          overlayAllowed: false,
          updateInstallsAllowed: false,
        ),
      );
      await tester.pump();
      await tester.pump();
      final badges = find.byKey(
        const ValueKey('permission_status_badge_content'),
      );
      expect(badges, findsNWidgets(6));
      final fades = find.ancestor(
        of: badges,
        matching: find.descendant(
          of: find.byType(PlaceholderContentTransition),
          matching: find.bySubtype<FadeTransition>(),
        ),
      );
      Iterable<double> opacities() => tester
          .widgetList<FadeTransition>(fades)
          .map((fade) => fade.opacity.value);
      expect(opacities(), hasLength(6));
      expect(opacities(), everyElement(0));
      expect(shimmerFinders, findsNWidgets(6));

      final halfFade = kPlaceholderContentTransitionDuration ~/ 2;
      await tester.pump(halfFade);
      expect(opacities(), everyElement(inExclusiveRange(0, 1)));
      expect(shimmerFinders, findsNWidgets(6));
      expect(
        tester.getRect(badges.first).right,
        closeTo(firstPlaceholderRect.right, 0.5),
      );

      await tester.pump(
        kPlaceholderContentTransitionDuration -
            halfFade -
            const Duration(milliseconds: 1),
      );
      expect(shimmerFinders, findsNWidgets(6));
      await tester.pump(const Duration(milliseconds: 1));
      expect(opacities(), everyElement(1));
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(shimmerFinders, findsNothing);

      final firstButtonRect = tester.getRect(badges.first);
      expect(firstButtonRect.right, closeTo(firstPlaceholderRect.right, 0.5));
      expect(firstButtonRect.width, closeTo(firstPlaceholderRect.width, 0.5));
      expect(
        firstButtonRect.center.dy,
        closeTo(firstPlaceholderRect.center.dy, 0.5),
      );
    },
  );

  testWidgets(
    'disposing while permission confirmation dialog is open skips settings launch',
    (tester) async {
      final language = AppLanguageProvider();
      final service = _TestPermissionStatusService();
      final showControls = ValueNotifier<bool>(true);
      addTearDown(showControls.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: showControls,
                builder: (context, visible, _) => visible
                    ? PermissionSettingsControls(statusService: service)
                    : const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.widgetWithText(ListTile, language.tr('allow_background_run')),
      );
      await tester.pumpAndSettle();
      expect(find.text(language.tr('go_settings')), findsOneWidget);

      showControls.value = false;
      await tester.pump();
      await tester.tap(find.text(language.tr('go_settings')));
      await tester.pumpAndSettle();

      expect(service.openCalls, 0);
      expect(tester.takeException(), isNull);
    },
  );
}

class _TestPermissionStatusService extends PermissionStatusService {
  _TestPermissionStatusService([this.pending]);

  final Future<PermissionStatusSnapshot>? pending;
  int reads = 0;
  int openCalls = 0;
  static const granted = PermissionStatusSnapshot(
    exactAlarmsAllowed: true,
    backgroundRunAllowed: true,
    manageFilesAllowed: true,
    overlayAllowed: true,
    updateInstallsAllowed: true,
  );

  @override
  Future<PermissionStatusSnapshot> load() {
    reads++;
    return pending ?? Future.value(granted);
  }

  @override
  Future<bool> openSettings(PermissionCapability capability) async {
    openCalls++;
    return true;
  }
}

class _PowerWithoutExactAlarms extends PowerPlatformService {
  bool backgroundRunAllowed = true;
  bool notificationsAllowed = true;
  int backgroundSettingsOpens = 0;
  int notificationSettingsOpens = 0;
  int exactAlarmChecks = 0;
  int exactAlarmSettingsOpens = 0;

  @override
  Future<bool> isIgnoringBatteryOptimizations({
    bool errorDefault = false,
  }) async => backgroundRunAllowed;

  @override
  Future<bool> canPostNotifications() async => notificationsAllowed;

  @override
  Future<BackgroundRunDiagnostics?> getBackgroundRunDiagnostics() async =>
      BackgroundRunDiagnostics(
        manufacturer: 'vivo',
        batteryOptimizationExempt: backgroundRunAllowed,
        vendorBackgroundSettingsAvailable: true,
        cleanerForceStopDetected: false,
        sleepStandbyOptimizationEnabled: true,
      );

  @override
  Future<bool> openNotificationSettings() async {
    notificationSettingsOpens++;
    return true;
  }

  @override
  Future<bool> openBackgroundRunSettings() async {
    backgroundSettingsOpens++;
    return true;
  }

  @override
  Future<bool> canScheduleExactAlarms() async {
    exactAlarmChecks++;
    return false;
  }

  @override
  Future<bool> openExactAlarmSettings() async {
    exactAlarmSettingsOpens++;
    return true;
  }

  @override
  Future<bool> canManageAllFilesAccess() async => true;
}
