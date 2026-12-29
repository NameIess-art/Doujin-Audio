import 'support/test_helpers.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'dart:io';
import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/presentation/app_presentation_providers.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_manager.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_download.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_download_page.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/ui/undoable_removal_service.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_download_task_card.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_download_details_page.dart';
import 'package:doujin_audio/core/widgets/operation_feedback.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final interaction = UiInteractionCoordinator.instance;
  setUp(interaction.resetForTest);
  tearDown(interaction.resetForTest);

  for (final scenario in ['success', 'retry', 'covered']) {
    testWidgets(
      'empty downloads return after recovery: $scenario',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final language = AppLanguageProvider();
        await language.setLanguage(AppLanguage.en);
        final restored = Completer<String?>();
        var reads = 0;
        final manager = AsmrDownloadManager(
          persistenceReader: () =>
              ++reads == 1 ? restored.future : Future<String?>.value(),
          persistenceWriter: (_) async {},
        );
        addTearDown(language.dispose);
        addTearDown(manager.dispose);
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRuntimeReadyProvider.overrideWithValue(true),
              appLanguageProviderInstanceProvider.overrideWithValue(language),
              asmrDownloadManagerProvider.overrideWithValue(manager),
            ],
            child: MaterialApp(
              navigatorKey: navigator,
              home: const Scaffold(body: Text('Previous page')),
            ),
          ),
        );
        unawaited(
          navigator.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => const AsmrDownloadTaskPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AsmrDownloadTaskPage), findsOneWidget);
        if (scenario == 'covered') {
          unawaited(
            navigator.currentState!.push(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('Covering page')),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }
        if (scenario == 'retry') {
          restored.completeError(StateError('restore failed'));
          await tester.pumpAndSettle();
          expect(find.byType(AppEmptyState), findsOneWidget);
          expect(
            find.byKey(const ValueKey('asmr_download_task_recovery_error')),
            findsOneWidget,
          );
          await tester.tap(find.text('Retry'));
        } else {
          restored.complete();
        }
        await tester.pumpAndSettle();
        if (scenario == 'covered') {
          expect(find.text('Covering page'), findsOneWidget);
          expect(
            find.byType(AsmrDownloadTaskPage, skipOffstage: false),
            findsOneWidget,
          );
          navigator.currentState!.pop();
        }
        await tester.pumpAndSettle();
        expect(reads, scenario == 'retry' ? 2 : 1);
        expect(find.byType(AsmrDownloadTaskPage), findsNothing);
        expect(find.text('Previous page'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kBothPlatforms,
    );
  }

  for (final option in ['remove_entry', 'delete_downloaded']) {
    testWidgets(
      'removing last download offers undo before committing and returning: $option',
      (tester) async {
        final removals = UndoableRemovalService();
        addTearDown(removals.dispose);
        SharedPreferences.setMockInitialValues({});
        final language = AppLanguageProvider();
        await language.setLanguage(AppLanguage.en);
        final manager = AsmrDownloadManager(persistTasks: false)
          ..debugSetCurrentTaskForTesting(_failedTask());
        addTearDown(language.dispose);
        addTearDown(manager.dispose);
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRuntimeReadyProvider.overrideWithValue(true),
              appLanguageProviderInstanceProvider.overrideWithValue(language),
              asmrDownloadManagerProvider.overrideWithValue(manager),
              undoableRemovalServiceProvider.overrideWithValue(removals),
            ],
            child: MaterialApp(
              navigatorKey: navigator,
              home: const Scaffold(body: Text('Previous page')),
            ),
          ),
        );
        unawaited(
          navigator.currentState!.push(
            buildAppPageRoute<void>(
              context: navigator.currentContext!,
              child: const AsmrDownloadTaskPage(),
            ),
          ),
        );
        final container = ProviderScope.containerOf(navigator.currentContext!);
        final subscription = container.listen(
          asmrDownloadButtonViewStateProvider,
          (_, _) {},
        );
        addTearDown(subscription.close);
        await tester.pumpAndSettle();
        expect(subscription.read().value?.visible, isTrue);
        expect(find.byType(AsmrDownloadTaskCard), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('asmr_download_remove_task_code:RJ123456')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('asmr_download_${option}_option')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('Undo (5s)'), findsOneWidget);
        expect(find.byType(AsmrDownloadTaskCard), findsNothing);
        expect(find.byType(AppEmptyState), findsOneWidget);
        expect(
          find.byKey(const ValueKey('asmr_download_resume_all')),
          findsNothing,
        );
        expect(find.byType(AsmrDownloadTaskPage), findsOneWidget);
        expect(manager.getTask('code:RJ123456'), isNotNull);
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(milliseconds: 400));
        // Let filesystem cleanup progress alongside the simulated route frames.
        for (var frame = 0; frame < 10; frame++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(AsmrDownloadTaskPage), findsNothing);
        expect(find.text('Previous page'), findsOneWidget);
        expect(manager.getTask('code:RJ123456'), isNull);
        expect(manager.taskIds, isEmpty);
        expect(manager.buttonViewState.visible, isFalse);
        expect(subscription.read().value?.visible, isFalse);
        expect(find.textContaining('Undo'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kBothPlatforms,
    );
  }

  for (final option in ['remove_entry', 'delete_downloaded']) {
    testWidgets(
      'failed deferred removal restores the task and shows failure: $option',
      (tester) async {
        final removals = UndoableRemovalService();
        addTearDown(removals.dispose);
        SharedPreferences.setMockInitialValues({});
        final language = AppLanguageProvider();
        await language.setLanguage(AppLanguage.en);
        final manager = _FailingRemovalDownloadManager()
          ..debugSetCurrentTaskForTesting(_failedTask());
        addTearDown(language.dispose);
        addTearDown(manager.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRuntimeReadyProvider.overrideWithValue(true),
              appLanguageProviderInstanceProvider.overrideWithValue(language),
              asmrDownloadManagerProvider.overrideWithValue(manager),
              undoableRemovalServiceProvider.overrideWithValue(removals),
            ],
            child: const MaterialApp(home: AsmrDownloadTaskPage()),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('asmr_download_remove_task_code:RJ123456')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('asmr_download_${option}_option')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('Undo (5s)'), findsOneWidget);
        expect(find.byType(AsmrDownloadTaskCard), findsNothing);
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(AsmrDownloadTaskCard), findsOneWidget);
        expect(manager.getTask('code:RJ123456'), isNotNull);
        expect(manager.buttonViewState.visible, isTrue);
        expect(
          find.textContaining(language.tr('removal_failed')),
          findsOneWidget,
        );
        expect(find.textContaining('Undo'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets('task recovery directly shows actual data without skeleton', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final language = AppLanguageProvider();
    await language.setLanguage(AppLanguage.en);
    final restored = Completer<String?>();
    final manager = AsmrDownloadManager(
      persistenceReader: () => restored.future,
      persistenceWriter: (_) async {},
    );
    addTearDown(language.dispose);
    addTearDown(manager.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreRuntimeReadyProvider.overrideWithValue(true),
          appLanguageProviderInstanceProvider.overrideWithValue(language),
          asmrDownloadManagerProvider.overrideWithValue(manager),
        ],
        child: const MaterialApp(home: AsmrDownloadTaskPage()),
      ),
    );
    await tester.pump();
    expect(find.text('No downloads'), findsOneWidget);
    restored.complete();
    await tester.pumpAndSettle();
    expect(find.text('No downloads'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'download task restoration stays scoped and can retry on $platform',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final language = AppLanguageProvider();
        await language.setLanguage(AppLanguage.en);
        final read = Completer<String?>();
        var reads = 0;
        final manager = AsmrDownloadManager(
          persistenceReader: () {
            reads++;
            return reads == 1 ? read.future : Future<String?>.value();
          },
          persistenceWriter: (_) async {},
        );
        addTearDown(language.dispose);
        addTearDown(manager.dispose);
        var taskReads = 0;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRuntimeReadyProvider.overrideWithValue(true),
              appLanguageProviderInstanceProvider.overrideWithValue(language),
              asmrDownloadManagerProvider.overrideWithValue(manager),
              asmrDownloadTaskIdsProvider.overrideWith((ref) {
                taskReads++;
                return Stream.value(const <String>[]);
              }),
            ],
            child: const MaterialApp(home: AsmrDownloadTaskPage()),
          ),
        );
        await tester.pump();
        expect(find.text('No downloads'), findsOneWidget);
        expect(taskReads, 1);

        read.completeError(StateError('read_failed'));
        await tester.pumpAndSettle();
        expect(find.byType(AppEmptyState), findsOneWidget);
        expect(
          find.byKey(const ValueKey('asmr_download_task_recovery_error')),
          findsOneWidget,
        );
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(reads, 2);
        expect(taskReads, 1);
        expect(find.text('No downloads'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        final shutdown = manager.shutdown();
        await tester.pump();
        await shutdown;
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'download tasks retain cards and clear pressed feedback on return on $platform',
      (tester) async {
        SharedPreferences.setMockInitialValues(const <String, Object>{});
        final language = AppLanguageProvider();
        await language.setLanguage(AppLanguage.en);
        final manager = AsmrDownloadManager(persistTasks: false)
          ..debugSetCurrentTaskForTesting(_failedTask());
        addTearDown(language.dispose);
        addTearDown(manager.dispose);
        final navigator = GlobalKey<NavigatorState>();
        final surface = GlobalKey();
        var taskReads = 0;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              coreRuntimeReadyProvider.overrideWithValue(false),
              appLanguageProviderInstanceProvider.overrideWithValue(language),
              asmrDownloadManagerProvider.overrideWithValue(manager),
              asmrDownloadTaskIdsProvider.overrideWith((ref) {
                taskReads++;
                return Stream.value(['code:RJ123456']);
              }),
            ],
            child: RepaintBoundary(
              key: surface,
              child: MaterialApp(
                navigatorKey: navigator,
                theme: ThemeData(splashFactory: InkRipple.splashFactory),
                navigatorObservers: [UiInteractionNavigatorObserver()],
                home: const Scaffold(),
              ),
            ),
          ),
        );
        unawaited(
          navigator.currentState!.push(
            buildAppPageRoute<void>(
              context: navigator.currentContext!,
              child: const AsmrDownloadTaskPage(),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Downloads', skipOffstage: false), findsOneWidget);
        expect(taskReads, 1);
        await tester.pumpAndSettle();
        final taskCard = tester.widget<AsmrDownloadTaskCard>(
          find.byType(AsmrDownloadTaskCard),
        );
        expect(taskCard.onTogglePause, isNull);
        expect(taskCard.onRemove, isNull);
        expect(taskCard.onOpen, isNotNull);
        final card = tester.element(find.byType(AsmrDownloadTaskCard));
        // Sample inside the card's left margin below the details page's
        // fading header summary so pop transition header fade does not overlap.
        final point =
            tester.getTopLeft(find.byType(AsmrDownloadTaskCard)) +
            const Offset(8, 80);
        Future<Color> sample() async => (await tester.runAsync(() async {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(surface),
          );
          final image = await boundary.toImage();
          final bytes = (await image.toByteData())!;
          final index = (point.dy.floor() * image.width + point.dx.floor()) * 4;
          final color = Color.fromARGB(
            bytes.getUint8(index + 3),
            bytes.getUint8(index),
            bytes.getUint8(index + 1),
            bytes.getUint8(index + 2),
          );
          image.dispose();
          return color;
        }))!;
        final before = await sample();
        final gesture = await tester.startGesture(point);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        final pressed = await sample();
        expect(pressed, isNot(before));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.byType(AsmrDownloadDetailsPage), findsOneWidget);
        final detailsRoute = ModalRoute.of(
          tester.element(find.byType(AsmrDownloadDetailsPage)),
        )!;
        navigator.currentState!.pop();
        await tester.pump();
        expect(tester.element(find.byType(AsmrDownloadTaskCard)), same(card));
        await tester.pump(detailsRoute.reverseTransitionDuration ~/ 2);
        final duringPop = await sample();
        expect(duringPop, isNot(pressed));
        expect(duringPop.r, lessThan(before.r));
        await tester.pumpAndSettle();
        expect(await sample(), before);
        if (platform == TargetPlatform.windows) {
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: Offset.zero);
          await mouse.moveTo(point);
          await tester.pumpAndSettle();
          expect(await sample(), isNot(before));
          await mouse.removePointer();
          await tester.pumpAndSettle();
          expect(await sample(), before);
        }
        expect(taskReads, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        interaction.resetForTest();
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  for (final option in ['remove_entry', 'delete_downloaded']) {
    for (final outcome in ['undo', 'timeout']) {
      testWidgets(
        'download undo appears before a slow pause completes: $option, $outcome',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final pausing = Completer<void>();
          final removals = UndoableRemovalService();
          final language = AppLanguageProvider();
          await language.setLanguage(AppLanguage.en);
          final manager =
              _RecordingResumeDownloadManager(pauseCompletion: pausing.future)
                ..debugSetCurrentTaskForTesting(
                  _failedTask(status: AsmrDownloadTaskStatus.downloading),
                );
          addTearDown(removals.dispose);
          addTearDown(language.dispose);
          addTearDown(manager.dispose);
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                coreRuntimeReadyProvider.overrideWithValue(true),
                appLanguageProviderInstanceProvider.overrideWithValue(language),
                asmrDownloadManagerProvider.overrideWithValue(manager),
                undoableRemovalServiceProvider.overrideWithValue(removals),
              ],
              child: const MaterialApp(home: AsmrDownloadTaskPage()),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(
              const ValueKey('asmr_download_remove_task_code:RJ123456'),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(ValueKey('asmr_download_${option}_option')),
          );
          await tester.pump();
          expect(find.text('Undo (5s)'), findsOneWidget);
          expect(pausing.isCompleted, isFalse);
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.byType(AsmrDownloadTaskCard), findsNothing);
          if (outcome == 'undo') {
            await tester.tap(find.text('Undo (5s)'));
            await tester.pumpAndSettle();
            expect(find.byType(AsmrDownloadTaskCard), findsOneWidget);
          } else {
            await tester.pump(const Duration(seconds: 5));
            await tester.pump(const Duration(milliseconds: 400));
          }
          expect(manager.resumedWorkIds, isEmpty);
          expect(manager.removedEntries, isEmpty);
          expect(manager.deletedContents, isEmpty);
          pausing.complete();
          await tester.pumpAndSettle();
          expect(
            manager.resumedWorkIds,
            outcome == 'undo' ? ['code:RJ123456'] : isEmpty,
          );
          expect(
            manager.removedEntries,
            outcome == 'timeout' && option == 'remove_entry'
                ? ['code:RJ123456']
                : isEmpty,
          );
          expect(
            manager.deletedContents,
            outcome == 'timeout' && option == 'delete_downloaded'
                ? ['code:RJ123456']
                : isEmpty,
          );
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: kBothPlatforms,
      );
    }
    for (final status in AsmrDownloadTaskStatus.values) {
      if (status == AsmrDownloadTaskStatus.completed) continue;
      testWidgets(
        'task removal can be undone without deleting data: $option, $status',
        (tester) async {
          final removals = UndoableRemovalService();
          addTearDown(removals.dispose);
          SharedPreferences.setMockInitialValues({});
          final language = AppLanguageProvider();
          addTearDown(language.dispose);
          await language.setLanguage(AppLanguage.en);
          final manager = _RecordingResumeDownloadManager()
            ..debugSetCurrentTaskForTesting(_failedTask(status: status));
          addTearDown(manager.dispose);
          final original = manager.getTask('code:RJ123456')!;

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                coreRuntimeReadyProvider.overrideWithValue(true),
                appLanguageProviderInstanceProvider.overrideWithValue(language),
                asmrDownloadManagerProvider.overrideWithValue(manager),
                undoableRemovalServiceProvider.overrideWithValue(removals),
              ],
              child: const MaterialApp(home: AsmrDownloadTaskPage()),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(
              const ValueKey('asmr_download_remove_task_code:RJ123456'),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Remove entry'), findsOneWidget);
          expect(find.text('Also delete downloaded files'), findsOneWidget);
          await tester.tap(
            find.byKey(ValueKey('asmr_download_${option}_option')),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.byType(AsmrDownloadTaskCard), findsNothing);
          expect(find.text('Undo (5s)'), findsOneWidget);
          expect(manager.pauseCalls, 1);
          expect(manager.getTask('code:RJ123456'), isNotNull);

          await tester.tap(find.text('Undo (5s)'));
          await tester.pumpAndSettle();
          expect(removals.state.pendingCount, 0);
          expect(find.byType(AsmrDownloadTaskCard), findsOneWidget);
          final restored = manager.getTask('code:RJ123456')!;
          expect(restored.downloadedBytes, original.downloadedBytes);
          expect(restored.completedFilePaths, original.completedFilePaths);
          expect(
            manager.resumedWorkIds,
            original.isActive || status == AsmrDownloadTaskStatus.idle
                ? ['code:RJ123456']
                : isEmpty,
          );
          await tester.pump(const Duration(seconds: 6));
          expect(manager.getTask('code:RJ123456'), isNotNull);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: kBothPlatforms,
      );
    }
  }

  for (final language in [AppLanguage.zh, AppLanguage.en, AppLanguage.ja]) {
    for (final scenario in [
      (platform: TargetPlatform.android, width: 320.0, textScale: 1.0),
      (platform: TargetPlatform.android, width: 390.0, textScale: 1.6),
      (platform: TargetPlatform.windows, width: 960.0, textScale: 1.0),
    ]) {
      testWidgets('download status and size remain visible in $language at '
          '${scenario.width} with text scale ${scenario.textScale}', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({});
        final i18n = AppLanguageProvider();
        await i18n.setLanguage(language);
        addTearDown(i18n.dispose);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(scenario.width, 820);
        tester.platformDispatcher.textScaleFactorTestValue = scenario.textScale;
        addTearDown(() {
          tester.view.resetDevicePixelRatio();
          tester.view.resetPhysicalSize();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });
        final task = _failedTask(
          status: AsmrDownloadTaskStatus.downloading,
          fileRetryAttempts: const {'Track.mp3': 1},
        ).copyWith(
          totalBytes: 9999999999,
          downloadedBytes: 1024000000,
          bytesPerSecond: scenario.width == 320 ? 0 : 1000000,
          totalFiles: 12,
          completedFiles: 5,
          skippedFiles: 3,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  AsmrDownloadTaskCard(
                    task: task,
                    i18n: i18n,
                    onOpen: () {},
                    onTogglePause: () {},
                    onRemove: () {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final status = find.text(
          i18n.tr('asmr_download_status_retrying', {'attempt': 1, 'max': 7}),
        );
        final size = find.text('977 MB / 9.3 GB');
        expect(status, findsOneWidget);
        expect(size, findsOneWidget);
        expect(find.text('8 / 12'), findsOneWidget);
        expect(find.text('10.2%'), findsOneWidget);
        if (task.bytesPerSecond == 0) {
          expect(
            find.descendant(
              of: find.byType(AsmrDownloadTaskProgressSection),
              matching: find.text(''),
            ),
            findsNothing,
          );
        } else {
          final remaining = i18n.tr('asmr_download_remaining', {
            'time': '02:29:36',
          });
          expect(find.textContaining(remaining), findsOneWidget);
        }
        final statusRect = tester.getRect(status);
        final sizeRect = tester.getRect(size);
        final actions = find.descendant(
          of: find.byType(AsmrDownloadTaskCard),
          matching: find.byType(IconButton),
        );
        expect(actions, findsNWidgets(2));
        for (final action in [actions.first, actions.last]) {
          expect(
            tester.getSize(action),
            Size.square(scenario.platform == TargetPlatform.windows ? 36 : 48),
          );
        }
        final cardRect = tester.getRect(find.byType(AsmrDownloadTaskCard));
        final cardPadding = AppControlMetrics.cardContentPadding;
        for (final textRect in [statusRect, sizeRect]) {
          expect(
            textRect.left,
            greaterThanOrEqualTo(cardRect.left + cardPadding.left),
          );
          expect(
            textRect.right,
            lessThanOrEqualTo(cardRect.right - cardPadding.right),
          );
          expect(
            textRect.bottom,
            lessThanOrEqualTo(cardRect.bottom - cardPadding.bottom),
          );
        }
        expect(statusRect.overlaps(sizeRect), isFalse);
        if (scenario.platform == TargetPlatform.windows) {
          expect(statusRect.top, sizeRect.top);
          final dot = find.descendant(
            of: find.byType(AsmrDownloadTaskCard),
            matching: find.byIcon(Icons.circle),
          );
          expect(tester.getRect(dot).left, cardRect.left + cardPadding.left);
          expect(statusRect.left, tester.getRect(dot).right + AppSpacing.tight);
          expect(
            tester.widget<Icon>(dot).color,
            tester.widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            ).color,
          );
          expect(sizeRect.right, cardRect.right - cardPadding.right);
        }
        expect(tester.takeException(), isNull);
      }, variant: TargetPlatformVariant({scenario.platform}));
    }
  }

  testWidgets('task uses its retry maximum and clears terminal retry status', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    final languageProvider = AppLanguageProvider();
    addTearDown(languageProvider.dispose);
    await languageProvider.setLanguage(AppLanguage.en);
    final manager = AsmrDownloadManager(
      temporaryDirectoryProvider: () async => Directory.systemTemp,
      automaticFileRetryDelay: Duration.zero,
      persistTasks: false,
    );
    addTearDown(manager.dispose);
    manager.debugSetCurrentTaskForTesting(
      _failedTask(
        status: AsmrDownloadTaskStatus.downloading,
        fileRetryAttempts: const <String, int>{'Track.mp3': 1},
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          coreRuntimeReadyProvider.overrideWithValue(true),
          appLanguageProviderInstanceProvider.overrideWithValue(
            languageProvider,
          ),
          asmrDownloadManagerProvider.overrideWithValue(manager),
        ],
        child: const MaterialApp(home: AsmrDownloadTaskPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Retrying (1/7)'), findsOneWidget);

    manager.debugSetCurrentTaskForTesting(
      _failedTask(fileRetryAttempts: const <String, int>{'Track.mp3': 1}),
    );
    await tester.pump();

    expect(find.text('Retrying (1/7)'), findsNothing);
    expect(find.text('Failed'), findsOneWidget);
  });

  testWidgets(
    'failed tasks expose retry through the existing resume command',
    (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final language = AppLanguageProvider();
      final manager = _RecordingResumeDownloadManager()
        ..debugSetCurrentTaskForTesting(_failedTask());
      addTearDown(language.dispose);
      addTearDown(manager.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreRuntimeReadyProvider.overrideWithValue(true),
            appLanguageProviderInstanceProvider.overrideWithValue(language),
            asmrDownloadManagerProvider.overrideWithValue(manager),
          ],
          child: const MaterialApp(home: AsmrDownloadTaskPage()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(language.tr('retry')));
      expect(manager.resumedWorkIds, ['code:RJ123456']);
      expect(manager.pauseCalls, 0);

      manager.debugSetCurrentTaskForTesting(
        _failedTask(status: AsmrDownloadTaskStatus.completed),
      );
      await tester.pump();
      expect(find.byTooltip(language.tr('retry')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'clearing completed download tasks shows snackbar confirmation',
    (tester) async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final language = AppLanguageProvider();
      await language.setLanguage(AppLanguage.en);
      final manager = _RecordingResumeDownloadManager()
        ..debugSetCurrentTaskForTesting(
          _failedTask(status: AsmrDownloadTaskStatus.completed),
        );
      addTearDown(language.dispose);
      addTearDown(manager.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            coreRuntimeReadyProvider.overrideWithValue(true),
            appLanguageProviderInstanceProvider.overrideWithValue(language),
            asmrDownloadManagerProvider.overrideWithValue(manager),
            asmrDownloadTaskIdsProvider.overrideWith(
              (ref) => Stream<List<String>>.value(const ['code:RJ123456']),
            ),
          ],
          child: const MaterialApp(home: AsmrDownloadTaskPage()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('asmr_download_clear_completed')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        find.text(language.tr('asmr_download_completed_cleared')),
        findsOneWidget,
      );
      expect(manager.removedEntries, ['code:RJ123456']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );
}

class _FailingRemovalDownloadManager extends AsmrDownloadManager {
  _FailingRemovalDownloadManager() : super(persistTasks: false);

  @override
  Future<void> cancelTask(
    String workId, {
    bool deleteDownloaded = true,
    Object? expectedInstanceId,
  }) async {
    throw StateError('removal failed');
  }

  @override
  Future<void> deleteTask(String workId, {Object? expectedInstanceId}) async {
    throw StateError('removal failed');
  }
}

class _RecordingResumeDownloadManager extends AsmrDownloadManager {
  _RecordingResumeDownloadManager({this.pauseCompletion})
    : super(persistTasks: false);

  final Future<void>? pauseCompletion;
  final resumedWorkIds = <String>[];
  final removedEntries = <String>[];
  final deletedContents = <String>[];
  var pauseCalls = 0;

  @override
  Future<void> clearCompleted(Iterable<String> visibleIds) async {
    for (final id in visibleIds) {
      if (getTask(id)?.status == AsmrDownloadTaskStatus.completed) {
        removedEntries.add(id);
      }
    }
    await super.clearCompleted(visibleIds);
  }

  @override
  Future<void> cancelTask(
    String workId, {
    bool deleteDownloaded = true,
    Object? expectedInstanceId,
  }) async {
    expect(deleteDownloaded, isFalse);
    removedEntries.add(workId);
  }

  @override
  Future<void> deleteTask(String workId, {Object? expectedInstanceId}) async =>
      deletedContents.add(workId);

  @override
  Future<void> resumeTask(String workId, {Object? expectedInstanceId}) async =>
      resumedWorkIds.add(workId);

  @override
  Future<void> pauseTask(String workId, {Object? expectedInstanceId}) async {
    pauseCalls++;
    await pauseCompletion;
    final task = getTask(workId);
    if (task != null &&
        (task.isActive || task.status == AsmrDownloadTaskStatus.idle)) {
      debugSetCurrentTaskForTesting(
        task.copyWith(status: AsmrDownloadTaskStatus.paused),
      );
    }
  }
}

AsmrDownloadTaskSnapshot _failedTask({
  AsmrDownloadTaskStatus status = AsmrDownloadTaskStatus.failed,
  Map<String, int> fileRetryAttempts = const <String, int>{},
}) {
  return AsmrDownloadTaskSnapshot(
    work: AsmrWork(
      id: 1,
      title: 'Work',
      circleName: 'Circle',
      sourceId: 'RJ123456',
      sourceType: 'asmr',
      sourceUrl: '',
      coverUrl: '',
      thumbnailUrl: '',
      mainCoverUrl: '',
      releaseDate: null,
      createDate: null,
      duration: Duration.zero,
      dlCount: 0,
      reviewCount: 0,
      rating: 0,
      voiceActors: const <String>[],
      tags: const <String>[],
    ),
    destinationRoot: r'C:\Downloads',
    workFolderName: 'Work',
    conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
    automaticFileRetryCount: 7,
    status: status,
    totalFiles: 1,
    completedFiles: 0,
    skippedFiles: 0,
    failedFiles: 1,
    totalBytes: 1024,
    downloadedBytes: 0,
    startedAt: DateTime(2026),
    fileRetryAttempts: fileRetryAttempts,
  );
}
