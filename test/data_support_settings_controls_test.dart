import 'package:doujin_audio/features/settings/presentation/settings_providers.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/application/app_runtime_lifecycle.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/presentation/app_settings_group_card.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/core/ui/ui_operation_service.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/widgets/app_settings_action_tile.dart';
import 'package:doujin_audio/features/data_support/application/data_backup_service.dart';
import 'package:doujin_audio/features/data_support/application/cross_platform_sync_service.dart';
import 'package:doujin_audio/features/data_support/domain/cross_platform_sync_models.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:doujin_audio/features/data_support/application/data_support_file_service.dart';
import 'package:doujin_audio/features/data_support/application/storage_usage_service.dart';
import 'package:doujin_audio/features/data_support/presentation/data_support_settings_controls.dart';
import 'package:doujin_audio/features/data_support/presentation/storage_usage_card.dart';
import 'package:doujin_audio/features/library/application/remote_library_controller.dart';
import 'package:doujin_audio/features/library/presentation/library_providers.dart';
import 'package:doujin_audio/features/settings/application/app_update_service.dart';
import 'package:file_picker/file_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const cardKeys = <ValueKey<String>>[
    ValueKey('data-support-export-backup'),
    ValueKey('data-support-restore-backup'),
    ValueKey('data-support-lan-sync'),
    ValueKey('data-support-webdav-sync'),
    ValueKey('data-support-export-sync-file'),
    ValueKey('data-support-import-sync-file'),
    ValueKey('data-support-export-diagnostics'),
    ValueKey('data-support-privacy-summary'),
  ];
  late UiOperationService operationService;
  const storageChannel = MethodChannel('test/data_support_storage');
  const storageEvents = EventChannel('test/data_support_storage/events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  StorageUsageService storageService({
    bool Function()? isAndroid,
    List<MusicTrack> Function()? libraryTracks,
    Future<int> Function()? cacheBytes,
  }) {
    return StorageUsageService(
      fileCacheGateway: FileCachePlatformGateway(
        channel: storageChannel,
        scanEvents: storageEvents,
        isAndroid: isAndroid ?? () => true,
      ),
      libraryTracks: libraryTracks ?? () => const <MusicTrack>[],
      cacheBytes: cacheBytes ?? () async => 128 * 1024 * 1024,
    );
  }

  setUp(() {
    UiInteractionCoordinator.instance.resetForTest();
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    operationService = UiOperationService();
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      return <String, Object?>{
        'ok': true,
        'value': <String, Object?>{
          'totalBytes': 1024 * 1024 * 1024,
          'availableBytes': 512 * 1024 * 1024,
          'storageRoots': <String>['/music'],
        },
      };
    });
  });

  tearDown(() async {
    UiInteractionCoordinator.instance.resetForTest();
    await operationService.dispose();
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockStreamHandler(storageEvents, null);
  });

  testWidgets('manual sync appears for LAN and reports missing peers', (
    tester,
  ) async {
    final language = AppLanguageProvider();
    final sync = CrossPlatformSyncService();
    final remote = RemoteLibraryController(syncService: sync);
    await remote.setLanSyncEnabled(true);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(language),
          uiOperationServiceProvider.overrideWithValue(operationService),
          appUpdateServiceProvider.overrideWithValue(AppUpdateService()),
          crossPlatformSyncServiceProvider.overrideWith((ref) => sync),
          remoteLibraryControllerProvider.overrideWith((ref) => remote),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: DataSupportSettingsControls()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final action = find.byKey(const ValueKey('data-support-sync-now'));
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(
      find.text(language.tr('cross_platform_sync_no_sources')),
      findsOneWidget,
    );
    final pending = Completer<CrossPlatformSyncSummary>();
    final run = sync.syncNow(lanSources: {'offline': () => pending.future});
    await tester.pump();
    expect(tester.widget<AppSettingsActionTile>(action).busy, isTrue);
    expect(tester.widget<AppSettingsActionTile>(action).onTap, isNull);
    pending.completeError(StateError('offline'));
    await run;
    await tester.pumpAndSettle();
    expect(tester.widget<AppSettingsActionTile>(action).busy, isFalse);
    expect(
      find.textContaining(language.tr('cross_platform_sync_failed_sources', {
        'sources': language.tr('cross_platform_sync_lan_name'),
      })),
      findsOneWidget,
    );
    await remote.setLanSyncEnabled(false);
    await tester.pumpAndSettle();
    expect(action, findsNothing);
  });

  testWidgets(
    'busy progress keeps every data-support card and Ink response in place',
    (tester) async {
      final languageProvider = AppLanguageProvider();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(
              languageProvider,
            ),
            appUpdateServiceProvider.overrideWithValue(AppUpdateService()),
            uiOperationServiceProvider.overrideWithValue(operationService),
            remoteLibraryControllerProvider.overrideWith(
              (ref) => RemoteLibraryController(
                syncService: ref.watch(crossPlatformSyncServiceProvider),
              ),
            ),
            dataSupportStorageUsageServiceProvider.overrideWithValue(
              storageService(),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: DataSupportSettingsControls()),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey('data-support-storage-card')),
        findsNothing,
      );

      expect(
        find.byKey(const ValueKey('data-support-export-backup')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('data-support-restore-backup')),
        findsOneWidget,
      );
      expect(find.byType(AppSettingsGroupCard), findsOneWidget);
      expect(find.byType(Card), findsNWidgets(cardKeys.length));
      expect(find.byType(Divider), findsNothing);
      final cards = find.byType(Card);
      for (final card in tester.widgetList<Card>(cards)) {
        expect(
          card.color,
          Theme.of(tester.element(cards.first)).colorScheme.surfaceContainerLow,
        );
        expect(
          card.shape,
          const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(AppRadius.card)),
          ),
        );
      }
      for (var index = 0; index < cardKeys.length - 1; index++) {
        final gap =
            tester.getTopLeft(cards.at(index + 1)).dy -
            tester.getBottomRight(cards.at(index)).dy;
        expect(gap, closeTo(AppSpacing.xxs, 0.001));
      }
      final firstCard = find.byKey(cardKeys.first);
      final firstCardContext = tester.element(firstCard);
      final firstCardIcon = tester.widget<Icon>(
        find.descendant(of: firstCard, matching: find.byType(Icon)).first,
      );
      expect(
        firstCardIcon.color,
        Theme.of(firstCardContext).colorScheme.primary,
      );
      for (final key in cardKeys) {
        final tile = find.descendant(
          of: find.byKey(key),
          matching: find.byType(ListTile),
        );
        if (key == const ValueKey('data-support-webdav-sync')) {
          expect(
            find.descendant(
              of: tile,
              matching: find.text(
                languageProvider.tr('cross_platform_sync_webdav_empty_hint'),
              ),
            ),
            findsOneWidget,
          );
        } else {
          expect(tester.widget<ListTile>(tile).subtitle, isNull);
        }
        expect(
          find.ancestor(of: tile, matching: find.byType(Card)),
          findsOneWidget,
        );
      }

      final cardElements = <Key, Element>{};
      final inkElements = <Key, Element>{};
      final cardOffsets = <Key, Offset>{};
      for (final key in cardKeys) {
        final card = find.byKey(key);
        cardElements[key] = tester.element(card);
        inkElements[key] = tester.element(
          find.descendant(of: card, matching: find.byType(InkWell)).last,
        );
        cardOffsets[key] = tester.getTopLeft(card);
      }

      const operations = <(UiOperationScope, ValueKey<String>, String)>[
        (
          UiOperationScope.dataSupportBackupExport,
          ValueKey('data-support-export-backup'),
          'export_backup',
        ),
        (
          UiOperationScope.dataSupportBackupRestore,
          ValueKey('data-support-restore-backup'),
          'restore_backup',
        ),
        (
          UiOperationScope.dataSupportDiagnosticsExport,
          ValueKey('data-support-export-diagnostics'),
          'export_diagnostics',
        ),
      ];
      for (final (scope, busyCardKey, labelKey) in operations) {
        final pending = Completer<void>();
        final operation = operationService.run<void>(
          scope: scope,
          labelKey: labelKey,
          task: (_) => pending.future,
          cancelPrevious: false,
        );
        expect(operationService.operationFor(scope).isBusy, isTrue);
        await tester.pump();
        await tester.pump();

        expect(find.byType(LinearProgressIndicator), findsNothing);
        for (final key in cardKeys) {
          final card = find.byKey(key);
          expect(tester.element(card), same(cardElements[key]));
          expect(
            tester.element(
              find.descendant(of: card, matching: find.byType(InkWell)).last,
            ),
            same(inkElements[key]),
          );
          expect(tester.getTopLeft(card), cardOffsets[key]);
          expect(
            find.descendant(
              of: card,
              matching: find.byType(CircularProgressIndicator),
            ),
            key == busyCardKey ? findsOneWidget : findsNothing,
          );
        }

        pending.complete();
        await operation;
        await tester.pump();
        await tester.pump();
      }
    },
  );

  testWidgets(
    'backup actions require explicit destructive-data warnings and support cross-platform merge dialog',
    (tester) async {
      final languageProvider = AppLanguageProvider();
      final fakeFileService = _InspectOnlyFileService();
      final visible = ValueNotifier(true);
      addTearDown(visible.dispose);
      var accountRefreshRequested = false;
      final scheme = ThemeAccentPreset.rose.colorScheme(
        Brightness.light,
        highContrast: true,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(
              languageProvider,
            ),
            appUpdateServiceProvider.overrideWithValue(AppUpdateService()),
            uiOperationServiceProvider.overrideWithValue(operationService),
            remoteLibraryControllerProvider.overrideWith(
              (ref) => RemoteLibraryController(
                syncService: ref.watch(crossPlatformSyncServiceProvider),
              ),
            ),
            audioRuntimeCoordinatorProvider.overrideWithValue(_NoopRuntime()),
            dataSupportFileServiceProvider.overrideWithValue(fakeFileService),
            asmrLibraryControllerProvider.overrideWith((ref) {
              accountRefreshRequested = true;
              return null;
            }),
            dataSupportStorageUsageServiceProvider.overrideWithValue(
              storageService(),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(colorScheme: scheme),
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: visible,
                builder: (_, show, _) => show
                    ? const DataSupportSettingsControls()
                    : const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final exportCard = find.byKey(
        const ValueKey('data-support-export-backup'),
      );
      await tester.ensureVisible(exportCard);
      await tester.tap(exportCard);
      await tester.pumpAndSettle();
      expect(
        find.text(languageProvider.tr('backup_sensitive_warning')),
        findsOneWidget,
      );
      await tester.tap(find.text(languageProvider.tr('cancel')));
      await tester.pumpAndSettle();

      // Same-platform backup defaults to Full Restore with destructive warning, and allows switching to Merge Sync.
      fakeFileService.nextInspection = BackupInspectionResult(
        manifest: BackupManifest(
          formatVersion: 1,
          appVersion: '1.0.0',
          databaseSchemaVersion: 23,
          platform: 'windows',
          createdAt: DateTime.utc(2026, 11, 26),
          containsSensitiveAccountData: true,
          files: const {},
        ),
        isSamePlatform: true,
        hasAccountData: true,
        accountName: 'alice',
      );
      final restoreCard = find.byKey(
        const ValueKey('data-support-restore-backup'),
      );
      await tester.ensureVisible(restoreCard);
      await tester.tap(restoreCard);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        find.text(languageProvider.tr('restore_backup_warning')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('backup-import-mode-merge')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        find.text(languageProvider.tr('backup_import_merge_description')),
        findsOneWidget,
      );
      final syncCheckbox = tester.widget<CheckboxListTile>(
        find.byKey(const ValueKey('backup-import-sync-portable-settings')),
      );
      expect(syncCheckbox.value, isFalse);
      await tester.tap(find.text(languageProvider.tr('cancel')));
      await tester.pumpAndSettle();

      // Cross-platform backup automatically locks into Merge Sync without destructive replacement option.
      fakeFileService.nextInspection = BackupInspectionResult(
        manifest: BackupManifest(
          formatVersion: 1,
          appVersion: '1.0.0',
          databaseSchemaVersion: 23,
          platform: 'android',
          createdAt: DateTime.utc(2026, 11, 26),
          containsSensitiveAccountData: true,
          files: const {},
        ),
        isSamePlatform: false,
        hasAccountData: true,
        accountName: 'bob',
      );
      await tester.tap(restoreCard);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final hint = find.text(
        languageProvider.tr('backup_import_cross_platform_hint'),
      );
      final container = tester.widget<Container>(
        find.ancestor(of: hint, matching: find.byType(Container)).first,
      );
      final background = Color.alphaBlend(
        (container.decoration! as BoxDecoration).color!,
        appFloatingSurfaceColor(scheme),
      );
      expect(
        appColorContrastRatio(
          tester.widget<Text>(hint).style!.color!,
          background,
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        find.byKey(const ValueKey('backup-import-mode-full')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('backup-import-sync-portable-settings')),
      );
      await tester.tap(find.byKey(const ValueKey('backup-import-confirm')));
      await tester.pump(const Duration(milliseconds: 350));
      expect(fakeFileService.merging, isTrue);
      visible.value = false;
      await tester.pump();
      expect(find.byType(DataSupportSettingsControls), findsNothing);
      fakeFileService.finishMerge.complete();
      await tester.pumpAndSettle();
      expect(accountRefreshRequested, isTrue);
      expect(
        operationService
            .operationFor(UiOperationScope.dataSupportBackupRestore)
            .hasError,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('storage queries and results wait for idle', (tester) async {
    final coordinator = UiInteractionCoordinator.instance;
    final animation = Object();
    final pending = Completer<Object?>();
    var reads = 0;
    messenger.setMockMethodCallHandler(storageChannel, (_) {
      reads++;
      return pending.future;
    });
    coordinator.beginInteraction(animation);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            AppLanguageProvider(),
          ),
          dataSupportStorageUsageServiceProvider.overrideWithValue(
            storageService(),
          ),
        ],
        child: const MaterialApp(home: StorageUsageCard()),
      ),
    );
    await tester.pump();
    expect(reads, 0);
    coordinator.cancelInteraction(animation);
    await tester.pump();
    expect(reads, 1);
    coordinator.beginInteraction(animation);
    pending.complete(<String, Object?>{
      'ok': true,
      'value': <String, Object?>{
        'totalBytes': 1024,
        'availableBytes': 512,
      },
    });
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('data-support-storage-card')),
      findsNothing,
    );
    coordinator.cancelInteraction(animation);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('data-support-storage-card')),
      findsOneWidget,
    );
  });

  testWidgets('disposed storage overview skips queued queries', (tester) async {
    final coordinator = UiInteractionCoordinator.instance;
    final animation = Object();
    var reads = 0;
    messenger.setMockMethodCallHandler(storageChannel, (_) async {
      reads++;
      return null;
    });
    coordinator.beginInteraction(animation);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            AppLanguageProvider(),
          ),
          dataSupportStorageUsageServiceProvider.overrideWithValue(
            storageService(),
          ),
        ],
        child: const MaterialApp(home: StorageUsageCard()),
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    coordinator.cancelInteraction(animation);
    await tester.pump();
    expect(reads, 0);
    expect(coordinator.pendingCommitCount, 0);
  });

  testWidgets('hidden storage overview queries once when uncovered', (
    tester,
  ) async {
    final coordinator = UiInteractionCoordinator.instance;
    final animation = Object();
    final navigator = GlobalKey<NavigatorState>();
    var reads = 0;
    messenger.setMockMethodCallHandler(storageChannel, (_) async {
      reads++;
      return <String, Object?>{
        'ok': true,
        'value': <String, Object?>{
          'totalBytes': 1024,
          'availableBytes': 512,
        },
      };
    });
    coordinator.beginInteraction(animation);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            AppLanguageProvider(),
          ),
          dataSupportStorageUsageServiceProvider.overrideWithValue(
            storageService(),
          ),
        ],
        child: MaterialApp(
          navigatorKey: navigator,
          home: const StorageUsageCard(),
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
    expect(reads, 0);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(reads, 1);
    expect(
      find.byKey(const ValueKey('data-support-storage-card')),
      findsOneWidget,
    );
  });

  testWidgets('storage overview publishes synchronous cached results', (
    tester,
  ) async {
    final language = AppLanguageProvider();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(language),
          dataSupportStorageUsageServiceProvider.overrideWithValue(
            _SynchronousStorageUsageService(),
          ),
        ],
        child: const MaterialApp(home: StorageUsageCard()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(language.tr('storage_usage_library_drive_cache')), findsOneWidget);
    expect(
      find.text(language.tr('storage_usage_cache_total', {'size': '3 MB'})),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('data-support-storage-card')),
      findsOneWidget,
    );
  });

  testWidgets('storage overview keeps a compact loading state', (tester) async {
    final pending = Completer<Object?>();
    messenger.setMockMethodCallHandler(storageChannel, (_) => pending.future);
    final languageProvider = AppLanguageProvider();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            languageProvider,
          ),
          appUpdateServiceProvider.overrideWithValue(AppUpdateService()),
          uiOperationServiceProvider.overrideWithValue(operationService),
          dataSupportStorageUsageServiceProvider.overrideWithValue(
            storageService(),
          ),
        ],
        child: const MaterialApp(home: StorageUsageCard()),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('data-support-storage-loading')),
      findsOneWidget,
    );
    pending.complete(<String, Object?>{
      'ok': false,
      'errorCode': 'storage_usage_failed',
      'error': 'failed',
    });
    await tester.pumpAndSettle();
  });

  testWidgets('storage placeholder fades out when usage data arrives', (
    tester,
  ) async {
    final pending = Completer<Object?>();
    messenger.setMockMethodCallHandler(storageChannel, (_) => pending.future);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            AppLanguageProvider(),
          ),
          dataSupportStorageUsageServiceProvider.overrideWithValue(
            storageService(),
          ),
        ],
        child: const MaterialApp(home: StorageUsageCard()),
      ),
    );
    await tester.pump();
    final loading = find.byKey(const ValueKey('data-support-storage-loading'));
    expect(loading, findsOneWidget);

    pending.complete(<String, Object?>{
      'ok': true,
      'value': <String, Object?>{
        'totalBytes': 1024,
        'availableBytes': 512,
      },
    });
    await tester.pump();
    await tester.pump();
    expect(loading, findsOneWidget);
    expect(
      find.byKey(const ValueKey('data-support-storage-card')),
      findsOneWidget,
    );

    await tester.pump(const Duration(milliseconds: 150));
    final fadingPlaceholder = find.ancestor(
      of: loading,
      matching: find.byType(FadeTransition),
    );
    final opacity = tester
        .widget<FadeTransition>(fadingPlaceholder.first)
        .opacity
        .value;
    expect(opacity, greaterThan(0));
    expect(opacity, lessThan(1));

    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(loading, findsNothing);
  });

  testWidgets('storage overview exposes an unavailable retry state', (
    tester,
  ) async {
    final languageProvider = AppLanguageProvider();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            languageProvider,
          ),
          appUpdateServiceProvider.overrideWithValue(AppUpdateService()),
          uiOperationServiceProvider.overrideWithValue(operationService),
          dataSupportStorageUsageServiceProvider.overrideWithValue(
            storageService(isAndroid: () => false),
          ),
        ],
        child: const MaterialApp(home: StorageUsageCard()),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('data-support-storage-unavailable')),
      findsOneWidget,
    );
    expect(
      find.byTooltip(languageProvider.tr('storage_usage_retry')),
      findsOneWidget,
    );
  });

  testWidgets('storage overview uses opaque colors and requested bar order', (
    tester,
  ) async {
    final languageProvider = AppLanguageProvider();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            languageProvider,
          ),
          dataSupportStorageUsageServiceProvider.overrideWithValue(
            storageService(
              libraryTracks: () => [
                MusicTrack(
                  path: '/music/track.mp3',
                  displayName: 'Track',
                  groupKey: 'group',
                  groupTitle: 'Group',
                  groupSubtitle: '',
                  isSingle: true,
                  fileSizeBytes: 128 * 1024 * 1024,
                ),
              ],
            ),
          ),
        ],
        child: const MaterialApp(home: StorageUsageCard()),
      ),
    );
    await tester.pumpAndSettle();

    final appCacheSegment = find.byKey(
      const ValueKey('data-support-storage-segment-app-cache'),
    );
    final storageCard = tester.widget<Card>(find.byType(Card));
    expect(
      storageCard.shape,
      const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(AppRadius.card)),
      ),
    );
    expect(
      storageCard.color,
      Theme.of(tester.element(find.byType(Card))).colorScheme.surfaceContainerLow,
    );
    expect(appCacheSegment, findsOneWidget);
    final segment = tester.widget<ColoredBox>(
      find.descendant(of: appCacheSegment, matching: find.byType(ColoredBox)),
    );
    expect(segment.color.a, 1);
    expect(
      tester
          .getSize(
            find.descendant(
              of: appCacheSegment,
              matching: find.byType(ColoredBox),
            ),
          )
          .height,
      12,
    );
    final otherSegment = find.byKey(
      const ValueKey('data-support-storage-segment-other'),
    );
    final audioLibrarySegment = find.byKey(
      const ValueKey('data-support-storage-segment-audio-library'),
    );
    final availableSegment = find.byKey(
      const ValueKey('data-support-storage-segment-available'),
    );
    expect(otherSegment, findsOneWidget);
    expect(audioLibrarySegment, findsOneWidget);
    expect(availableSegment, findsOneWidget);
    expect(
      tester.getCenter(audioLibrarySegment).dx,
      lessThan(tester.getCenter(appCacheSegment).dx),
    );
    expect(
      tester.getCenter(appCacheSegment).dx,
      lessThan(tester.getCenter(otherSegment).dx),
    );
    expect(
      tester.getCenter(otherSegment).dx,
      lessThan(tester.getCenter(availableSegment).dx),
    );
    expect(
      tester
          .getTopLeft(
            find.text(languageProvider.tr('storage_usage_audio_library')),
          )
          .dy,
      lessThan(
        tester
            .getTopLeft(find.text(languageProvider.tr('storage_usage_other')))
            .dy,
      ),
    );
    expect(
      find.byKey(const ValueKey('data-support-storage-refresh')),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.refresh_rounded), findsOneWidget);
    expect(
      find.descendant(of: appCacheSegment, matching: find.byType(Tooltip)),
      findsOneWidget,
    );
  });

  testWidgets('storage overview reloads when cache clearing completes', (
    tester,
  ) async {
    var cacheBytes = 1;
    var storageReads = 0;
    messenger.setMockMethodCallHandler(storageChannel, (_) async {
      storageReads += 1;
      return <String, Object?>{
        'ok': true,
        'value': <String, Object?>{
          'totalBytes': 1024 * 1024 * 1024,
          'availableBytes': 512 * 1024 * 1024,
        },
      };
    });
    final languageProvider = AppLanguageProvider();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            languageProvider,
          ),
          uiOperationServiceProvider.overrideWithValue(operationService),
          dataSupportStorageUsageServiceProvider.overrideWithValue(
            storageService(cacheBytes: () async => cacheBytes),
          ),
        ],
        child: const MaterialApp(home: StorageUsageCard()),
      ),
    );
    await tester.pumpAndSettle();

    const appCacheSegmentKey = ValueKey(
      'data-support-storage-segment-app-cache',
    );
    expect(find.byKey(appCacheSegmentKey), findsOneWidget);
    expect(storageReads, 1);
    final bar = find.byKey(const ValueKey('data-support-storage-bar'));
    final cacheRect = tester.getRect(find.byKey(appCacheSegmentKey));
    expect(cacheRect.width / tester.getSize(bar).width, closeTo(0.02, 0.002));
    final other = find.byKey(
      const ValueKey('data-support-storage-segment-other'),
    );
    expect(
      tester.getRect(other).left - cacheRect.right,
      closeTo(AppSpacing.micro, 0.01),
    );

    cacheBytes = 0;
    await operationService.run<void>(
      scope: UiOperationScope.settingsCache,
      labelKey: 'loading_dot',
      task: (_) async {},
    );
    await tester.pumpAndSettle();

    expect(storageReads, 2);
    expect(find.byKey(appCacheSegmentKey), findsNothing);
  });

  testWidgets(
    'StorageUsageCard keeps segment colors distinct across themes',
    (tester) async {
      final languageProvider = AppLanguageProvider();
      for (final preset in const [
        ThemeAccentPreset.yellow,
        ThemeAccentPreset.green,
        ThemeAccentPreset.teal,
        ThemeAccentPreset.monochrome,
      ]) {
        for (final brightness in Brightness.values) {
          final themeProvider = ThemeProvider(loadPersistedState: false);
          await themeProvider.setAppThemeColor(preset);
          final theme = brightness == Brightness.dark
              ? themeProvider.darkTheme
              : themeProvider.lightTheme;
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appLanguageProviderInstanceProvider.overrideWithValue(
                  languageProvider,
                ),
                dataSupportStorageUsageServiceProvider.overrideWithValue(
                  storageService(
                    cacheBytes: () async => 128 * 1024 * 1024,
                    libraryTracks: () => [
                      MusicTrack(
                        path: '/music/track.mp3',
                        displayName: 'Track',
                        groupKey: 'group',
                        groupTitle: 'Group',
                        groupSubtitle: '',
                        isSingle: true,
                        fileSizeBytes: 128 * 1024 * 1024,
                      ),
                    ],
                  ),
                ),
              ],
              child: MaterialApp(
                theme: theme,
                home: StorageUsageCard(key: ValueKey((preset, brightness))),
              ),
            ),
          );
          await tester.pumpAndSettle();
          Color segmentColor(String key) => tester
              .widget<ColoredBox>(
                find.descendant(
                  of: find.byKey(ValueKey('data-support-storage-segment-$key')),
                  matching: find.byType(ColoredBox),
                ),
              )
              .color;
          final colors = <Color>{
            segmentColor('audio-library'),
            segmentColor('app-cache'),
            segmentColor('other'),
            segmentColor('available'),
          };
          expect(
            colors,
            hasLength(4),
            reason: '${preset.name} ${brightness.name} segments must stay distinct',
          );
          themeProvider.dispose();
        }
      }
    },
  );

  testWidgets(
    'StorageUsageCard matches available bar/legend colors and uses a 2x2 legend grid on wide screens',
    (tester) async {
      final languageProvider = AppLanguageProvider();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(
              languageProvider,
            ),
            dataSupportStorageUsageServiceProvider.overrideWithValue(
              storageService(),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SizedBox(width: 600, child: StorageUsageCard()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final availableSegmentColor = tester
          .widget<ColoredBox>(
            find.descendant(
              of: find.byKey(
                const ValueKey('data-support-storage-segment-available'),
              ),
              matching: find.byType(ColoredBox),
            ),
          )
          .color;
      final availableLabel = find.text(
        languageProvider.tr('storage_usage_available'),
      );
      final availableRow = find.ancestor(
        of: availableLabel,
        matching: find.byType(Row),
      ).first;
      final availableDotColor =
          (tester
                      .widget<DecoratedBox>(
                        find.descendant(
                          of: availableRow,
                          matching: find.byType(DecoratedBox),
                        ),
                      )
                      .decoration
                  as BoxDecoration)
              .color;
      expect(availableSegmentColor, availableDotColor);

      // 2x2 legend grid on width >= 480: row 1 has audio_library & app_cache,
      // row 2 has other & available.
      final audioPos = tester.getTopLeft(
        find.text(languageProvider.tr('storage_usage_audio_library')),
      );
      final cachePos = tester.getTopLeft(
        find.text(languageProvider.tr('storage_usage_app_cache')),
      );
      final otherPos = tester.getTopLeft(
        find.text(languageProvider.tr('storage_usage_other')),
      );
      final availPos = tester.getTopLeft(availableLabel);
      expect(audioPos.dy, closeTo(cachePos.dy, 0.5));
      expect(cachePos.dx, greaterThan(audioPos.dx));
      expect(otherPos.dy, greaterThan(audioPos.dy));
      expect(otherPos.dy, closeTo(availPos.dy, 0.5));
      expect(availPos.dx, greaterThan(otherPos.dx));
    },
  );
}

class _SynchronousStorageUsageService extends StorageUsageService {
  _SynchronousStorageUsageService()
    : super(
        fileCacheGateway: FileCachePlatformGateway(isAndroid: () => false),
        libraryTracks: () => const <MusicTrack>[],
      );

  @override
  Future<StorageUsageSnapshot> load() => SynchronousFuture(
    const StorageUsageSnapshot(
      drives: ['D:'],
      totalBytes: 8 * 1024 * 1024,
      audioLibraryBytes: 0,
      applicationCacheBytes: 1024 * 1024,
      cacheOutsideLibraryBytes: 2 * 1024 * 1024,
      otherUsedBytes: 3 * 1024 * 1024,
      availableBytes: 4 * 1024 * 1024,
    ),
  );
}

class _InspectOnlyFileService extends DataSupportFileService {
  BackupInspectionResult? nextInspection;
  final finishMerge = Completer<void>();
  bool merging = false;

  @override
  Future<BackupMergeResult> mergeBackupPath(
    String sourcePath, {
    required CrossPlatformSyncService syncService,
    bool syncAccountAndPortableSettings = false,
    BackupInspectionResult? inspection,
    String? passphrase,
  }) async {
    merging = syncAccountAndPortableSettings;
    await finishMerge.future;
    return const BackupMergeResult(
      accountSynced: true,
      portableSettingsSynced: false,
      syncSummary: CrossPlatformSyncSummary(
        trackStatesMerged: 0,
        listeningDaysUpdated: 0,
        timeSegmentsMerged: 0,
        interestsChanged: false,
        peersMerged: 0,
      ),
    );
  }

  @override
  Future<PlatformFile?> pickBackupFile({required String dialogTitle}) async =>
      PlatformFile(name: 'test.dabackup', size: 64, path: '/test.dabackup');

  @override
  Future<BackupInspectionResult> inspectBackupPath(
    String sourcePath, {
    String? passphrase,
  }) async => nextInspection!;
}

class _NoopRuntime implements AppRuntimeLifecycle {
  @override
  Future<void> start() async {}

  @override
  Future<void> initializeSecondaryData() async {}

  @override
  Future<void> enterBackground({bool keepListening = true}) async {}

  @override
  Future<void> resumeForeground() async {}

  @override
  Future<void> dispose({bool fastShutdown = false}) async {}

  @override
  Future<void> handleMemoryPressure() async {}
}
