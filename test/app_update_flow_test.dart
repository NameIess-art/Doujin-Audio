import 'dart:async';
import 'dart:io';

import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'package:doujin_audio/core/widgets/app_dialog.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/core/ui/permission_action_controller.dart';
import 'package:doujin_audio/core/ui/ui_operation_service.dart';
import 'package:doujin_audio/features/settings/application/app_update_service.dart';
import 'package:doujin_audio/features/settings/presentation/app_update_flow.dart';

class _FakeAppUpdateService extends AppUpdateService {
  _FakeAppUpdateService({required this.downloadedFile});

  final File downloadedFile;
  bool installPermissionGranted = false;
  bool openSettingsResult = true;
  Object? downloadError;
  bool reportInitialProgress = true;
  Completer<void>? pending;
  int openSettingsCalls = 0;
  int openReleasePageCalls = 0;
  int installCalls = 0;
  final List<File> releasedFiles = <File>[];

  @override
  Future<bool> openReleasePage(String releaseUrl) async {
    openReleasePageCalls++;
    return true;
  }

  @override
  Future<bool> canInstallUnknownApps() async => installPermissionGranted;

  @override
  Future<bool> openInstallPermissionSettings() async {
    openSettingsCalls++;
    return openSettingsResult;
  }

  @override
  void cancelDownload() {
    pending!.completeError(const AppUpdateDownloadCancelledException());
  }

  @override
  Future<File> downloadUpdate(
    AppUpdateInfo info, {
    required void Function(double? progress) onProgress,
  }) async {
    if (downloadError case final error?) throw error;
    if (pending != null) {
      if (reportInitialProgress) {
        onProgress(0.42);
      }
      await pending!.future;
    }
    onProgress(1);
    return downloadedFile;
  }

  @override
  Future<UpdateInstallResult> installUpdate(File file) async {
    installCalls++;
    if (!installPermissionGranted) {
      return const UpdateInstallResult(
        ok: false,
        needsPermission: true,
        message: 'Install permission required',
      );
    }
    return const UpdateInstallResult(ok: true, needsPermission: false);
  }

  @override
  void releaseDownloadedUpdate(File file) {
    releasedFiles.add(file);
  }
}

const _availableUpdate = AppUpdateInfo(
  currentVersion: AppVersionInfo(versionName: '0.13.0', buildNumber: 1300),
  latestVersionName: '0.14.0',
  tagName: 'v0.14.0',
  assetName: 'DoujinAudio-v0.14.0.apk',
  assetUrl: 'https://example.test/DoujinAudio-v0.14.0.apk',
  checksumAssetUrl: 'https://example.test/DoujinAudio-v0.14.0.apk.sha256',
  releaseUrl: 'https://example.test/releases/v0.14.0',
  isUpdateAvailable: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final cancel in [true, false]) {
    testWidgets(
      'automatic update shows progress and finishes with cancel=$cancel',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 700));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        tester.platformDispatcher.localeTestValue = const Locale('ja');
        addTearDown(tester.platformDispatcher.clearLocaleTestValue);
        final operations = UiOperationService();
        addTearDown(operations.dispose);
        final language = AppLanguageProvider();
        final service =
            _FakeAppUpdateService(downloadedFile: File('update.apk'))
              ..installPermissionGranted = true
              ..pending = Completer<void>();
        final permissions = PermissionActionController();
        addTearDown(permissions.dispose);
        addTearDown(language.dispose);
        addTearDown(service.dispose);
        final flow = AppUpdateFlow(
          languageProvider: language,
          updateService: service,
          permissionController: permissions,
          checkLatest: () async => _availableUpdate,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              uiOperationServiceProvider.overrideWithValue(operations),
            ],
            child: const MaterialApp(home: Scaffold()),
          ),
        );
        final result = flow.checkAndPresent(
          context: tester.element(find.byType(Scaffold)),
          operations: operations,
          automatic: true,
        );
        await tester.pumpAndSettle();
        expect(find.text('v0.13.0 → v0.14.0'), findsOneWidget);
        await tester.tap(find.text(language.tr('download_update')));
        await tester.pumpAndSettle();
        expect(find.text(_availableUpdate.assetName!), findsOneWidget);
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          0.42,
        );
        expect(
          find.text(language.tr('downloading_update', {'percent': '42'})),
          findsOneWidget,
        );
        if (cancel) {
          await tester.tapAt(const Offset(4, 4));
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.byType(AppDialog), findsOneWidget);
          await tester.tap(find.text(language.tr('update_cancel_download')));
          await tester.pumpAndSettle();
          expect(find.byType(AppDialog), findsNothing);
          await result;
          expect(
            operations.operationFor(UiOperationScope.settingsUpdate).phase,
            UiOperationPhase.idle,
          );
          expect(
            find.text(language.tr('update_download_cancelled')),
            findsOneWidget,
          );
          expect(
            find.text(language.tr('update_download_failed')),
            findsNothing,
          );
          expect(service.installCalls, 0);
          return;
        }
        service.pending!.complete();
        await tester.pumpAndSettle();
        await result;
        expect(find.byType(AppDialog), findsNothing);
        expect(service.installCalls, 1);
      },
    );
  }

  testWidgets('automatic and manual checks share the same operation flow', (
    tester,
  ) async {
    final operations = UiOperationService();
    final permissionController = PermissionActionController();
    addTearDown(operations.dispose);
    addTearDown(permissionController.dispose);
    var checks = 0;
    final flow = AppUpdateFlow(
      permissionController: permissionController,
      languageProvider: AppLanguageProvider(),
      updateService: AppUpdateService(),
      checkLatest: () async {
        checks++;
        return const AppUpdateInfo(
          currentVersion: AppVersionInfo(
            versionName: '0.13.0',
            buildNumber: 1300,
          ),
          latestVersionName: '0.13.0',
          tagName: 'v0.13.0',
          assetName: null,
          assetUrl: null,
          checksumAssetUrl: null,
          releaseUrl: 'https://example.test/releases',
          isUpdateAvailable: false,
          status: AppUpdateStatus.upToDate,
        );
      },
    );
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (value) {
            context = value;
            return const Scaffold();
          },
        ),
      ),
    );

    await flow.checkAndPresent(
      context: context,
      operations: operations,
      automatic: true,
    );

    await flow.checkAndPresent(context: context, operations: operations);
    expect(checks, 2);
    expect(
      operations.operationFor(UiOperationScope.settingsUpdate).phase,
      UiOperationPhase.succeeded,
    );
  });

  testWidgets(
    'releases downloaded update when install permission dialog is cancelled or resume stays denied',
    (tester) async {
      for (final mode in ['cancel_dialog', 'resume_denied', 'resume_granted']) {
        final operations = UiOperationService();
        final permissionController = PermissionActionController();
        final language = AppLanguageProvider();
        final file = File('update_$mode.apk');
        final service = _FakeAppUpdateService(downloadedFile: file);
        final flow = AppUpdateFlow(
          permissionController: permissionController,
          languageProvider: language,
          updateService: service,
          checkLatest: () async => _availableUpdate,
        );
        late BuildContext context;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (value) {
                context = value;
                return const Scaffold();
              },
            ),
          ),
        );

        final flowFuture = flow.checkAndPresent(
          context: context,
          operations: operations,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(language.tr('download_update')));
        await tester.pumpAndSettle();

        expect(service.installCalls, 1);
        expect(service.releasedFiles, isEmpty);

        if (mode == 'cancel_dialog') {
          await tester.tap(find.text(language.tr('cancel')));
          await tester.pumpAndSettle();
          await flowFuture;
          expect(service.releasedFiles, [file]);
          expect(service.installCalls, 1);
        } else {
          await tester.tap(find.text(language.tr('go_settings')));
          await tester.pumpAndSettle();
          await flowFuture;
          expect(service.openSettingsCalls, 1);
          // Lease must stay active while user is in system Settings.
          expect(service.releasedFiles, isEmpty);

          service.installPermissionGranted = mode == 'resume_granted';
          final resume = permissionController.handleAppResumed();
          await tester.pump(const Duration(milliseconds: 450));
          await resume;
          await tester.pumpAndSettle();

          if (mode == 'resume_granted') {
            expect(service.installCalls, 2);
            expect(service.releasedFiles, isEmpty);
          } else {
            expect(service.installCalls, 1);
            expect(service.releasedFiles, [file]);
          }
        }

        await operations.dispose();
        permissionController.dispose();
        service.dispose();
        language.dispose();
      }
    },
  );

  for (final checksum in [false, true]) {
    testWidgets(
      'update failure clears operation state and offers retry (checksum=$checksum)',
      (tester) async {
        final operations = UiOperationService();
        final permissionController = PermissionActionController();
        final language = AppLanguageProvider();
        final file = File('/tmp/internal/update.exe');
        final service = _FakeAppUpdateService(downloadedFile: file)
          ..downloadError = checksum
              ? const AppUpdateChecksumException()
              : StateError('download failed')
          ..installPermissionGranted = true;
        final flow = AppUpdateFlow(
          permissionController: permissionController,
          languageProvider: language,
          updateService: service,
          checkLatest: () async => _availableUpdate,
        );
        addTearDown(operations.dispose);
        addTearDown(permissionController.dispose);
        addTearDown(service.dispose);
        addTearDown(language.dispose);
        late BuildContext context;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (value) {
                context = value;
                return const Scaffold();
              },
            ),
          ),
        );

        final flowFuture = flow.checkAndPresent(
          context: context,
          operations: operations,
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text(language.tr('open_release_page')));
        await tester.pump();
        expect(service.openReleasePageCalls, 1);

        await tester.tap(find.text(language.tr('download_update')));
        await tester.pumpAndSettle();
        final title = checksum
            ? 'update_checksum_failed'
            : 'update_download_failed';
        expect(find.text(language.tr(title)), findsOneWidget);
        expect(find.text(language.tr('${title}_next_step')), findsOneWidget);
        if (checksum) {
          expect(
            find.text(language.tr('update_download_failed')),
            findsNothing,
          );
        }
        expect(service.installCalls, 0);

        final feedback = find.byType(AppFeedbackSurface);
        expect(feedback, findsOneWidget);
        expect(tester.getTopLeft(feedback).dy, lessThan(100));
        expect(find.byType(AppDialog), findsNothing);
        await flowFuture;

        expect(
          operations.operationFor(UiOperationScope.settingsUpdate).hasError,
          isFalse,
        );
        expect(
          operations.operationFor(UiOperationScope.settingsUpdate).phase,
          UiOperationPhase.idle,
        );
        expect(find.text(language.tr('open_release_page')), findsOneWidget);
        service
          ..downloadError = null
          ..installPermissionGranted = true;
        await tester.tap(find.text(language.tr('retry')));
        await tester.pumpAndSettle();
        expect(service.installCalls, 1);
        expect(find.text(language.tr(title)), findsNothing);
      },
    );
  }

  testWidgets(
    'nested update progress dialog dismisses cleanly without closing parent dialog',
    (tester) async {
      final operations = UiOperationService();
      final permissionController = PermissionActionController();
      final language = AppLanguageProvider();
      final file = File('nested_update.exe');
      final service = _FakeAppUpdateService(downloadedFile: file)
        ..installPermissionGranted = true;
      final flow = AppUpdateFlow(
        permissionController: permissionController,
        languageProvider: language,
        updateService: service,
        checkLatest: () async => _availableUpdate,
      );
      addTearDown(operations.dispose);
      addTearDown(permissionController.dispose);
      addTearDown(service.dispose);
      addTearDown(language.dispose);
      late BuildContext rootContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (value) {
              rootContext = value;
              return const Scaffold();
            },
          ),
        ),
      );

      unawaited(
        showAppDialog<void>(
          context: rootContext,
          builder: (_) => const AppDialog(
            title: 'Parent dialog',
            content: Text('Parent body'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Parent dialog'), findsOneWidget);

      final flowFuture = flow.checkAndPresent(
        context: rootContext,
        operations: operations,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(language.tr('download_update')));
      await tester.pumpAndSettle();
      await flowFuture;

      expect(service.installCalls, 1);
      expect(find.text('Parent dialog'), findsOneWidget);
      expect(find.text(language.tr('update_cancel_download')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'progress dialog shows indeterminate indicator when progress is null',
    (tester) async {
      final operations = UiOperationService();
      final permissionController = PermissionActionController();
      final language = AppLanguageProvider();
      final service = _FakeAppUpdateService(downloadedFile: File('update.apk'))
        ..installPermissionGranted = true
        ..reportInitialProgress = false
        ..pending = Completer<void>();
      addTearDown(operations.dispose);
      addTearDown(permissionController.dispose);
      addTearDown(service.dispose);
      addTearDown(language.dispose);
      final flow = AppUpdateFlow(
        permissionController: permissionController,
        languageProvider: language,
        updateService: service,
        checkLatest: () async => _availableUpdate,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [uiOperationServiceProvider.overrideWithValue(operations)],
          child: const MaterialApp(home: Scaffold()),
        ),
      );

      final flowFuture = flow.checkAndPresent(
        context: tester.element(find.byType(Scaffold)),
        operations: operations,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(language.tr('download_update')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final indicator = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(indicator.value, isNull);

      service.pending!.complete();
      await tester.pumpAndSettle();
      await flowFuture;
    },
  );
}
