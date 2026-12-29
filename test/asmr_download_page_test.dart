import 'dart:async';

import 'package:doujin_audio/app/application/app_runtime_lifecycle.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/ui/undoable_removal_service.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/file_tree_row.dart';
import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'package:doujin_audio/core/widgets/operation_feedback.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_manager.dart';
import 'package:doujin_audio/features/asmr/application/asmr_library_controller.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_download.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_download_page.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_download_selection_tree.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_download_summary_card.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:doujin_audio/features/settings/application/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/asmr_controller_test_fixture.dart';

void main() {
  final interaction = UiInteractionCoordinator.instance;
  setUp(interaction.resetForTest);
  tearDown(interaction.resetForTest);

  testWidgets('a one-off destination overrides the default without a custom folder', (tester) async {
    final manager = await _openReadyDownload(tester, destination: r'D:\作品 库');
    await tester.tap(_downloadStartButton());
    await tester.pump();
    manager.destinationCheck.complete(true);
    await tester.pumpAndSettle();
    expect(manager.startedAt, r'D:\作品 库');
    expect(manager.pickerCalls, 0);
  });

  testWidgets('pending removal disables starting the same work until undo', (
    tester,
  ) async {
    await _openReadyDownload(tester);
    final context = tester.element(find.byType(AsmrDownloadPage));
    final service = ProviderScope.containerOf(context, listen: false)
        .read(undoableRemovalServiceProvider);
    final work = tester.widget<AsmrDownloadPage>(find.byType(AsmrDownloadPage)).work!;
    await service.stage(
      UndoableRemovalAction(
        key: UndoableRemovalKey('asmr_download', work.workKey),
        commit: () {},
        undo: () {},
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<InkWell>(_downloadStartButton()).onTap, isNull);
    await service.undoPending();
    await tester.pumpAndSettle();
    expect(tester.widget<InkWell>(_downloadStartButton()).onTap, isNotNull);
  });

  testWidgets('active task action wraps on a narrow Japanese screen', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = const [Locale('ja')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    expect(fixture.languageProvider.locale.languageCode, 'ja');
    var opened = false;
    await tester.pumpWidget(
      fixture.build(
        Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: SizedBox(
              width: 288,
              child: SingleChildScrollView(
                child: AsmrDownloadSummaryCard(
                  work: AsmrWork.fromJson(const {'id': 1, 'title': 'Test'}),
                  selectedLeafCount: 0,
                  selectedTotalSizeBytes: 0,
                  hasActiveTask: true,
                  onViewTasks: () => opened = true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final notice = find.text(
      fixture.languageProvider.tr('asmr_download_active_notice'),
    );
    final action = find.byKey(
      const ValueKey('asmr_download_active_notice_view_tasks'),
    );
    expect(
      tester.getTopLeft(action).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(notice).dy),
    );
    await tester.tap(action);
    expect(opened, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('active download notice and action have readable text', (
    tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final work = AsmrWork.fromJson(const {'id': 1, 'title': 'Download work'});
    for (final brightness in Brightness.values) {
      final scheme = ThemeAccentPreset.rose.colorScheme(brightness);
      await tester.pumpWidget(
        fixture.build(
          Theme(
            data: ThemeData(colorScheme: scheme),
            child: Scaffold(
              body: AsmrDownloadSummaryCard(
                work: work,
                selectedLeafCount: 0,
                selectedTotalSizeBytes: 0,
                hasActiveTask: true,
                onViewTasks: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final banner = find.byKey(
        const ValueKey('asmr_download_active_notice_banner'),
      );
      final container = tester.widget<Container>(banner);
      final background = Color.alphaBlend(
        (container.decoration! as BoxDecoration).color!,
        HeaderFloatingSurface.backgroundColorFor(scheme),
      );
      final notice = tester.widget<Text>(
        find.text(fixture.languageProvider.tr('asmr_download_active_notice')),
      );
      final action = find.text(
        fixture.languageProvider.tr('asmr_download_view_tasks'),
      );
      for (final foreground in [
        notice.style!.color!,
        DefaultTextStyle.of(tester.element(action)).style.color!,
      ]) {
        expect(
          appColorContrastRatio(foreground, background),
          greaterThanOrEqualTo(4.5),
        );
      }
    }
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final textScale in [1.0, 1.6]) {
      testWidgets(
        'download retry banner fits content at text scale $textScale on $platform',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(
            platform == TargetPlatform.android ? 390 : 1000,
            820,
          );
          tester.platformDispatcher.textScaleFactorTestValue = textScale;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
          });
          final fixture = AppRuntimeWidgetTestFixture();
          final controller = _DelayedTreeController(createTestAsmrServices());
          final manager = AsmrDownloadManager(persistTasks: false);
          addTearDown(fixture.dispose);
          addTearDown(controller.dispose);
          addTearDown(manager.dispose);
          await tester.pumpWidget(
            fixture.build(
              AsmrDownloadPage(
                work: AsmrWork.fromJson(const {'id': 1, 'title': 'Retry work'}),
              ),
              overrides: [
                asmrLibraryControllerProvider.overrideWithValue(controller),
                asmrDownloadManagerProvider.overrideWithValue(manager),
              ],
            ),
          );
          controller.tree.completeError(StateError('unavailable'));
          await tester.pumpAndSettle();
          final errorState = find.byKey(
            const ValueKey('asmr_download_bootstrap_error'),
          );
          expect(errorState, findsOneWidget);
          expect(find.byType(AppEmptyState), findsOneWidget);
          expect(find.byType(AppFeedbackSurface), findsNothing);
          // Persistent inline error must not vanish after 6 seconds.
          await tester.pump(const Duration(seconds: 7));
          expect(errorState, findsOneWidget);
          final retry = find.descendant(
            of: errorState,
            matching: find.text(fixture.languageProvider.tr('retry')),
          );
          expect(retry.hitTestable(), findsOneWidget);
          controller.tree = Completer<List<AsmrTrackFile>>();
          await tester.tap(retry);
          await tester.pump();
          expect(controller.loads, 2);
          controller.tree.complete(const []);
          await tester.pumpAndSettle();
          expect(errorState, findsNothing);
          expect(find.byType(AsmrDownloadSelectionList), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    testWidgets(
      'Japanese download omits the site folder in rows and submitted paths on $platform',
      (tester) async {
        final manager = await _openReadyDownload(tester, japanese: true);
        expect(find.text('japaneseasmr.com'), findsNothing);
        expect(find.textContaining('M4A'), findsNothing);
        expect(find.textContaining('0 B'), findsNothing);
        final i18n = ProviderScope.containerOf(
          tester.element(find.byType(AsmrDownloadPage)),
        ).read(appLanguageProviderInstanceProvider);
        expect(find.text(i18n.tr('asmr_download_size_unknown')), findsWidgets);
        final list = tester.widget<AsmrDownloadSelectionList>(
          find.byType(AsmrDownloadSelectionList),
        );
        expect(
          list.selection.rootNodes.single.children.single.track.relativePath,
          'Track.mp3',
        );
        await tester.tap(_downloadStartButton());
        await tester.pump();
        final tree = find.byType(AsmrDownloadSelectionList);
        final boxes = find.descendant(of: tree, matching: find.byType(Checkbox));
        expect(boxes, findsWidgets);
        for (final box in tester.widgetList<Checkbox>(boxes)) {
          expect(box.onChanged, isNull);
        }
        manager.destinationCheck.complete(true);
        await tester.pumpAndSettle();
        expect(
          manager.selectedRoots!.single.children.single.relativePath,
          'Track.mp3',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        interaction.resetForTest();
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'download file group capsules select collapsed files on $platform',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        final narrow = platform == TargetPlatform.android;
        tester.view.physicalSize = Size(narrow ? 320 : 1000, 820);
        tester.platformDispatcher.localesTestValue = const [Locale('zh')];
        tester.platformDispatcher.textScaleFactorTestValue = narrow ? 1.6 : 1;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.platformDispatcher.clearLocalesTestValue();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });
        final manager = await _openReadyDownload(
          tester,
          additionalTracks: [
            AsmrTrackFile.fromJson(const {
              'title': 'Disc',
              'type': 'folder',
              'children': [
                {'title': 'Second.MP3', 'type': 'audio', 'size': 2048},
                {'title': 'Track.wav', 'type': 'audio', 'size': 4096},
                {'title': 'Cover.jpg', 'type': 'image', 'size': 2048},
                {'title': 'Notes.txt', 'type': 'text', 'size': 100},
              ],
            }),
          ],
        );
        final disc = find.widgetWithText(AsmrDownloadNodeTile, 'Disc');
        await tester.tap(
          find.descendant(of: disc, matching: find.byType(Checkbox)),
        );
        await tester.pumpAndSettle();
        Finder group(String name) =>
            find.byKey(ValueKey('asmr_download_file_group_$name'));
        FilterChip chip(String name) => tester.widget<FilterChip>(group(name));

        final groups = ['image', 'mp3', 'wav', 'txt'];
        expect(
          tester
              .widgetList<FilterChip>(find.byType(FilterChip))
              .map((chip) => (chip.label as Text).data),
          ['图片', 'MP3 1/2', 'WAV', 'TXT'],
        );
        expect(group('all'), findsNothing);
        final card = find.byKey(const ValueKey('asmr_download_summary'));
        final destination = find.byKey(
          const ValueKey('asmr_download_destination_path'),
        );
        final firstRow = find.byType(AsmrDownloadNodeTile).first;
        expect(
          tester.getTopLeft(firstRow).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(card).dy),
        );
        expect(firstRow.hitTestable(), findsOneWidget);
        for (final name in groups) {
          expect(
            tester.getBottomLeft(group(name)).dy,
            lessThanOrEqualTo(tester.getTopLeft(destination).dy),
          );
        }
        final firstPosition = tester.getTopLeft(group('image'));
        final lastPosition = tester.getTopLeft(group('txt'));
        expect(
          lastPosition.dy,
          narrow ? greaterThan(firstPosition.dy) : firstPosition.dy,
        );
        for (final name in groups) {
          expect(chip(name).materialTapTargetSize, MaterialTapTargetSize.shrinkWrap);
        }
        if (narrow) {
          final firstRowBottom = [
            for (final name in groups)
              if (tester.getTopLeft(group(name)).dy < lastPosition.dy)
                tester.getBottomLeft(group(name)).dy,
          ].reduce((a, b) => a > b ? a : b);
          expect(lastPosition.dy - firstRowBottom, closeTo(6, 0.5));
          tester.view.physicalSize = const Size(390, 820);
          tester.platformDispatcher.textScaleFactorTestValue = 1;
          await tester.pumpAndSettle();
          expect(
            tester.getTopLeft(group('txt')).dy,
            tester.getTopLeft(group('image')).dy,
          );
          expect(firstRow.hitTestable(), findsOneWidget);
        }
        expect(group('pdf'), findsNothing);
        expect(find.text('Second.MP3'), findsNothing);
        expect(chip('mp3').selected, isFalse);

        await tester.tap(group('mp3'));
        await tester.pumpAndSettle();
        expect(chip('mp3').selected, isTrue);
        expect((chip('mp3').label as Text).data, 'MP3 2/2');
        expect(find.text('Second.MP3'), findsNothing);
        await tester.tap(group('wav'));
        await tester.pumpAndSettle();
        expect(chip('wav').selected, isTrue);
        await tester.tap(group('mp3'));
        await tester.pumpAndSettle();
        expect(chip('mp3').selected, isFalse);
        expect((chip('mp3').label as Text).data, 'MP3');
        expect(chip('wav').selected, isTrue);

        await tester.tap(_downloadStartButton());
        await tester.pump();
        expect(chip('wav').onSelected, isNull);
        manager.destinationCheck.complete(true);
        await tester.pumpAndSettle();
        expect(manager.selectedRoots!.single.relativePath, 'Disc/Track.wav');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'ready download keeps rows across route motion and updates live inputs on $platform',
      (tester) async {
        await _openReadyDownload(tester);
        final navigator = Navigator.of(
          tester.element(find.byType(AsmrDownloadPage)),
        );
        var rowBuilds = 0;
        final previousCallback = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previousCallback?.call(element, builtOnce);
          if (element.widget is AsmrDownloadSelectionList ||
              element.widget is AsmrDownloadNodeTile) {
            rowBuilds++;
          }
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previousCallback);
        for (var visit = 0; visit < 2; visit++) {
          unawaited(
            navigator.push(
              buildAppPageRoute<void>(
                context: navigator.context,
                child: const Scaffold(),
              ),
            ),
          );
          await tester.pumpAndSettle();
          navigator.pop();
          await tester.pumpAndSettle();
          expect(rowBuilds, 0);
        }
        final file = find.byType(AsmrDownloadNodeTile).last;
        final tile = tester.widget<AsmrDownloadNodeTile>(file);
        expect(
          tile.selection.stateForPath(tile.node.track.relativePath),
          isTrue,
        );
        await tester.tap(find.text('Track.mp3'));
        await tester.pumpAndSettle();
        expect(rowBuilds, greaterThan(0));
        expect(
          tile.selection.stateForPath(tile.node.track.relativePath),
          isFalse,
        );

        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        await tester.pumpAndSettle();
        expect(Theme.of(tester.element(file)).brightness, Brightness.dark);
        final originalWidth = tester.getSize(file).width;
        await tester.binding.setSurfaceSize(const Size(600, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpAndSettle();
        expect(tester.getSize(file).width, isNot(originalWidth));

        rowBuilds = 0;
        navigator.pop();
        await tester.pumpAndSettle();
        expect(rowBuilds, 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        interaction.resetForTest();
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'download responds immediately and checks the destination once on $platform',
      (tester) async {
        final manager = await _openReadyDownload(tester);
        final button = _downloadStartButton();
        await tester.tap(button);
        await tester.tap(button);
        await tester.pump();
        expect(manager.destinationChecks, 1);
        expect(_downloadStartProgress(), findsOneWidget);
        expect(tester.widget<InkWell>(button).onTap, isNull);
        await tester.tap(button);
        await tester.pump();
        expect(manager.destinationChecks, 1);
        manager.destinationCheck.complete(true);
        await tester.pumpAndSettle();
        expect(manager.starts, 1);
        expect(find.byType(AsmrDownloadPage), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        interaction.resetForTest();
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'path save failure reports once, prevents duplicate picker and permits retry on $platform',
      (tester) async {
        final settings = _FailingDestinationSettings();
        final manager = await _openReadyDownload(tester, settings: settings);
        manager.destinationPicker = Completer<String?>();
        final i18n = ProviderScope.containerOf(
          tester.element(find.byType(AsmrDownloadPage)),
        ).read(appLanguageProviderInstanceProvider);
        final label = i18n.tr('asmr_download_change_path');
        final changePath = find.byTooltip(label);
        expect(find.text(label), findsNothing);
        expect(
          find.byKey(const ValueKey('asmr_download_skip_work')),
          findsNothing,
        );
        await tester.tap(changePath);
        await tester.tap(changePath);
        await tester.pump();
        expect(manager.pickerCalls, 1);
        expect(tester.widget<InkWell>(_downloadStartButton()).onTap, isNull);
        manager.destinationPicker!.complete('new destination');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(settings.saves, 1);
        expect(
          find.textContaining(i18n.tr('operation_failed_retry')),
          findsOneWidget,
        );
        expect(settings.asmrDownloadDestinationRoot, 'destination');
        expect(tester.takeException(), isNull);
        settings.fail = false;
        manager.destinationPicker = Completer<String?>();
        await tester.tap(changePath);
        await tester.pump();
        manager.destinationPicker!.complete('new destination');
        await tester.pumpAndSettle();
        expect(settings.asmrDownloadDestinationRoot, 'new destination');
        expect(tester.widget<InkWell>(_downloadStartButton()).onTap, isNotNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'batch page distinguishes skip, cancel and successful add on $platform',
      (tester) async {
        final narrow = platform == TargetPlatform.android;
        await tester.binding.setSurfaceSize(Size(narrow ? 320 : 960, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        AsmrDownloadPageResult? result;
        final firstManager = await _openReadyDownload(
          tester,
          batchTotal: 3,
          onResult: (value) => result = value,
        );
        final skipButton = find.byKey(
          const ValueKey('asmr_download_skip_work'),
        );
        final pathButton = find.byKey(
          const ValueKey('asmr_download_destination'),
        );
        final i18n = ProviderScope.containerOf(
          tester.element(find.byType(AsmrDownloadPage)),
        ).read(appLanguageProviderInstanceProvider);
        expect(find.text(i18n.tr('batch_download_skip')), findsNothing);
        expect(find.byTooltip(i18n.tr('batch_download_skip')), findsOneWidget);
        final counter = find.text('1/3');
        final capsule = find
            .ancestor(of: counter, matching: find.byType(HeaderFloatingSurface))
            .first;
        expect(
          tester.getRect(counter).right,
          closeTo(tester.getRect(capsule).right - 14, 0.01),
        );
        expect(
          tester.getRect(pathButton).left,
          greaterThan(tester.getRect(capsule).right),
        );
        expect(
          tester.getRect(skipButton).left,
          greaterThanOrEqualTo(tester.getRect(pathButton).right),
        );
        expect(
          tester.getCenter(skipButton).dy,
          closeTo(tester.getCenter(counter).dy, 0.1),
        );
        expect(
          tester.getCenter(skipButton).dy,
          closeTo(tester.getCenter(pathButton).dy, 0.1),
        );
        firstManager.destinationPicker = Completer<String?>();
        await tester.tap(pathButton);
        await tester.pump();
        expect(tester.widget<IconButton>(skipButton).onPressed, isNull);
        firstManager.destinationPicker!.complete(null);
        await tester.pumpAndSettle();
        await tester.tap(skipButton);
        await tester.pumpAndSettle();
        expect(result, AsmrDownloadPageResult.skipped);
        firstManager.holdDestinationCheck = false;
        await tester.tap(find.text('Open download'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(AppHeaderBackButton));
        await tester.pumpAndSettle();
        expect(result, AsmrDownloadPageResult.canceled);
        await tester.pumpWidget(const SizedBox.shrink());
        final manager = await _openReadyDownload(
          tester,
          batchTotal: 2,
          onResult: (value) => result = value,
        );
        await tester.tap(_downloadStartButton());
        await tester.pump();
        manager.destinationCheck.complete(true);
        await tester.pumpAndSettle();
        expect(result, AsmrDownloadPageResult.added);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(interaction.idleDelay);
        await tester.pump();
        interaction.resetForTest();
      },
      variant: TargetPlatformVariant({platform}),
    );

    for (final outcome in [
      'cancelled picker',
      'failed check',
      'failed start',
    ]) {
      testWidgets(
        'download button recovers after $outcome on $platform',
        (tester) async {
          final manager = await _openReadyDownload(tester);
          final button = _downloadStartButton();
          if (outcome == 'failed start') manager.failStart = true;
          if (outcome == 'cancelled picker') {
            manager.destinationPicker = Completer<String?>();
          }
          await tester.tap(button);
          await tester.pump();
          expect(_downloadStartProgress(), findsOneWidget);
          if (outcome == 'failed check') {
            manager.destinationCheck.completeError(StateError('unavailable'));
          } else {
            manager.destinationCheck.complete(outcome == 'failed start');
          }
          if (outcome == 'cancelled picker') {
            await tester.pump();
            expect(manager.pickerCalls, 1);
            expect(_downloadStartProgress(), findsOneWidget);
            await tester.tap(button);
            await tester.pump();
            expect(manager.pickerCalls, 1);
            manager.destinationPicker!.complete(null);
          }
          await tester.pumpAndSettle();
          expect(tester.widget<InkWell>(button).onTap, isNotNull);
          expect(_downloadStartProgress(), findsNothing);
          expect(manager.pickerCalls, outcome == 'cancelled picker' ? 1 : 0);
          expect(manager.starts, outcome == 'failed start' ? 1 : 0);
          expect(tester.takeException(), isNull);
          // Another attempt must acquire the guard after cancellation or failure.
          manager.destinationCheck = Completer<bool>();
          manager.failStart = false;
          if (outcome == 'cancelled picker') {
            manager.destinationPicker = Completer<String?>();
          }
          await tester.tap(button);
          await tester.pump();
          if (outcome == 'cancelled picker') {
            expect(manager.pickerCalls, 2);
            manager.destinationPicker!.complete(null);
            await tester.pumpAndSettle();
          } else {
            expect(manager.destinationChecks, 2);
            expect(_downloadStartProgress(), findsOneWidget);
            manager.destinationCheck.complete(true);
            await tester.pumpAndSettle();
            expect(manager.starts, outcome == 'failed start' ? 2 : 1);
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          interaction.resetForTest();
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    testWidgets(
      'download preparation stops safely after disposal on $platform',
      (tester) async {
        final manager = await _openReadyDownload(tester);
        await tester.tap(_downloadStartButton());
        await tester.pump();
        expect(manager.destinationChecks, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        manager.destinationCheck.complete(true);
        await tester.pumpAndSettle();
        expect(manager.starts, 0);
        expect(tester.takeException(), isNull);
        interaction.resetForTest();
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'download preparation completed while hidden survives return on $platform',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        final controller = _DelayedTreeController(createTestAsmrServices());
        final manager = AsmrDownloadManager(persistTasks: false);
        addTearDown(fixture.dispose);
        addTearDown(controller.dispose);
        addTearDown(manager.dispose);
        final work = AsmrWork.fromJson(const {
          'id': 1,
          'title': 'Pending work',
        });
        await tester.pumpWidget(
          fixture.build(
            Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    buildAppPageRoute<AsmrDownloadPageResult>(
                      context: context,
                      child: AsmrDownloadPage(work: work),
                    ),
                  ),
                  child: const Text('Open download'),
                ),
              ),
            ),
            navigatorObservers: [UiInteractionNavigatorObserver()],
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
              asmrDownloadManagerProvider.overrideWithValue(manager),
            ],
          ),
        );
        await tester.tap(find.text('Open download'));
        await tester.pump();
        expect(find.text('Pending work', skipOffstage: false), findsOneWidget);
        expect(find.byType(AsmrDownloadSelectionList), findsNothing);
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(AsmrDownloadSelectionList), findsNothing);
        expect(
          find.byType(FileTreeSkeleton, skipOffstage: false),
          findsOneWidget,
        );
        final navigator = Navigator.of(
          tester.element(find.byType(AsmrDownloadPage)),
        );
        unawaited(
          navigator.push(
            MaterialPageRoute<void>(builder: (_) => const Scaffold()),
          ),
        );
        await tester.pumpAndSettle();
        controller.tree.complete([
          AsmrTrackFile(
            hash: 'track',
            title: 'Track.mp3',
            type: 'audio',
            streamUrl: 'https://example.invalid/Track.mp3',
            downloadUrl: 'https://example.invalid/Track.mp3',
            lowQualityUrl: null,
            duration: Duration.zero,
            size: 1024,
            children: const [],
            workId: work.id,
            workTitle: work.title,
            sourceId: work.sourceId,
            relativePath: 'Track.mp3',
          ),
        ]);
        await tester.pump();
        await tester.pump();
        expect(
          find.byType(AsmrDownloadSelectionList, skipOffstage: false),
          findsNothing,
        );
        navigator.pop();
        await tester.pumpAndSettle();
        expect(find.text('Track.mp3'), findsOneWidget);
        final listState = tester.state(find.byType(AsmrDownloadSelectionList));
        await tester.tap(find.text('Track.mp3'));
        await tester.pumpAndSettle();
        unawaited(
          navigator.push(
            MaterialPageRoute<void>(builder: (_) => const Scaffold()),
          ),
        );
        await tester.pumpAndSettle();
        navigator.pop();
        await tester.pump();
        expect(
          tester.state(find.byType(AsmrDownloadSelectionList)),
          same(listState),
        );
        await tester.pumpAndSettle();
        expect(controller.loads, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        interaction.resetForTest();
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'last download row scrolls above the button on $platform',
      (tester) async {
        await _openReadyDownload(
          tester,
          additionalTracks: [
            for (var i = 1; i <= 30; i++)
              AsmrTrackFile.fromJson({
                'title': 'Part $i.mp3',
                'type': 'audio',
                'size': 1024,
              }),
          ],
        );
        final position = Scrollable.of(
          tester.element(find.byType(AsmrDownloadNodeTile).first),
        ).position;
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(
          tester.getBottomLeft(find.byType(AsmrDownloadNodeTile).last).dy,
          lessThanOrEqualTo(tester.getTopLeft(_downloadStartButton()).dy),
        );
        expect(find.text('Part 30.mp3'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        interaction.resetForTest();
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'download floats at bottom right and disables with no files on $platform',
      (tester) async {
        await _openReadyDownload(
          tester,
          additionalTracks: [
            AsmrTrackFile.fromJson(const {
              'title': 'Unknown.flac',
              'type': 'audio',
              'size': 0,
            }),
          ],
        );
        // Virtual work root is hidden so top-level entries start at depth 0.
        final firstTile = tester.widget<AsmrDownloadNodeTile>(
          find.byType(AsmrDownloadNodeTile).first,
        );
        expect(firstTile.depth, 0);
        expect(firstTile.node.track.title, 'Track.mp3');

        expect(
          find.byKey(const ValueKey('asmr_download_bottom_bar')),
          findsNothing,
        );
        expect(find.byType(Checkbox), findsNWidgets(2));
        expect(find.textContaining('≥ 1.0 KB'), findsOneWidget);
        final page = tester.getRect(find.byType(AsmrDownloadPage));
        final button = tester.getRect(
          find.byKey(const ValueKey('asmr_download_start_button')),
        );
        expect(page.right - button.right, closeTo(16, 1));
        expect(page.bottom - button.bottom, closeTo(16, 1));
        expect(tester.widget<InkWell>(_downloadStartButton()).onTap, isNotNull);

        await tester.tap(find.text('Unknown.flac'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Track.mp3'));
        await tester.pumpAndSettle();
        expect(tester.widget<InkWell>(_downloadStartButton()).onTap, isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        interaction.resetForTest();
      },
      variant: TargetPlatformVariant({platform}),
    );
  }
}

Finder _downloadStartButton() => find.descendant(
  of: find.byKey(const ValueKey('asmr_download_start_button')),
  matching: find.byType(InkWell),
);

Finder _downloadStartProgress() => find.descendant(
  of: find.byKey(const ValueKey('asmr_download_start_button')),
  matching: find.byType(CircularProgressIndicator),
);

Future<_StartDownloadManager> _openReadyDownload(
  WidgetTester tester, {
  bool japanese = false,
  String? destination,
  SettingsRepository? settings,
  int? batchTotal,
  List<AsmrTrackFile> additionalTracks = const [],
  void Function(AsmrDownloadPageResult?)? onResult,
}) async {
  final fixture = AppRuntimeWidgetTestFixture(
    providedSettingsRepository: settings,
    configureSettingsRepository: (settings) =>
        settings.asmrDownloadDestinationRoot = 'destination',
  );
  final controller = _DelayedTreeController(createTestAsmrServices());
  final manager = _StartDownloadManager();
  addTearDown(fixture.dispose);
  addTearDown(controller.dispose);
  addTearDown(manager.dispose);
  final work = AsmrWork.fromJson({
    'id': 1,
    'title': 'Download work',
    if (japanese)
      'resources': [
        {'source': 'japaneseAsmr', 'id': 1, 'code': '', 'pageUrl': ''},
      ],
  });
  final tracks = [
    AsmrTrackFile(
      hash: 'track',
      title: 'Track.mp3',
      type: 'audio',
      streamUrl: null,
      downloadUrl: 'https://example.invalid/Track.mp3',
      lowQualityUrl: null,
      duration: Duration.zero,
      size: japanese ? 0 : 1024,
      children: const [],
      workId: work.id,
      workTitle: work.title,
      sourceId: work.sourceId,
      relativePath: japanese ? 'japaneseasmr.com/Track.mp3' : 'Track.mp3',
    ),
    ...additionalTracks,
  ];
  controller.tree.complete(
    japanese
        ? [
            AsmrTrackFile.fromJson(const {
              'type': 'folder',
              'title': 'japaneseasmr.com',
            }).withChildren(tracks),
          ]
        : tracks,
  );
  await tester.pumpWidget(
    fixture.build(
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final result = await Navigator.of(context)
                  .push<AsmrDownloadPageResult>(
                    buildAppPageRoute<AsmrDownloadPageResult>(
                      context: context,
                      child: AsmrDownloadPage(
                        work: work,
                        customDestinationRoot: destination,
                        batchIndex: batchTotal == null ? null : 1,
                        batchTotal: batchTotal,
                      ),
                    ),
                  );
              onResult?.call(result);
            },
            child: const Text('Open download'),
          ),
        ),
      ),
      navigatorObservers: [UiInteractionNavigatorObserver()],
      overrides: [
        asmrLibraryControllerProvider.overrideWithValue(controller),
        asmrDownloadManagerProvider.overrideWithValue(manager),
        audioRuntimeCoordinatorProvider.overrideWithValue(_DownloadRuntime()),
      ],
    ),
  );
  await tester.tap(find.text('Open download'));
  await tester.pumpAndSettle();
  manager.holdDestinationCheck = true;
  return manager;
}

class _DownloadRuntime extends Fake implements AppRuntimeLifecycle {
  @override
  Future<void> start() async {}
}

class _StartDownloadManager extends AsmrDownloadManager {
  _StartDownloadManager() : super(persistTasks: false);

  bool holdDestinationCheck = false;
  bool failStart = false;
  Completer<bool> destinationCheck = Completer<bool>();
  Completer<String?>? destinationPicker;
  int destinationChecks = 0;
  int pickerCalls = 0;
  int starts = 0;
  String? startedAt;
  List<AsmrTrackFile>? selectedRoots;

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> destinationExists(String folderPath) async {
    if (!holdDestinationCheck) return true;
    destinationChecks++;
    return destinationCheck.future;
  }

  @override
  Future<String?> pickDestinationFolder({String? dialogTitle}) async {
    pickerCalls++;
    return destinationPicker?.future;
  }

  @override
  Future<void> startDownload({
    required AsmrWork work,
    required List<AsmrTrackFile> selectedRoots,
    required String destinationRoot,
    required AsmrDownloadConflictPolicy conflictPolicy,
    bool saveMetadata = true,
    bool saveCover = true,
    int automaticFileRetryCount = kDefaultAsmrDownloadRetryCount,
    Iterable<AsmrDownloadFolderNameField> folderNameFields =
        kDefaultAsmrDownloadFolderNameFields,
    String? customWorkFolderName,
  }) async {
    starts++;
    startedAt = destinationRoot;
    this.selectedRoots = selectedRoots;
    if (failStart) throw StateError('start failed');
  }
}

class _DelayedTreeController extends AsmrLibraryController {
  _DelayedTreeController(TestAsmrServices services)
    : super(
        preferencesStore: services.preferencesStore,
        remoteCatalogService: services.remoteCatalogService,
        accountSyncService: services.accountSyncService,
      );

  var tree = Completer<List<AsmrTrackFile>>();
  int loads = 0;

  @override
  Future<List<AsmrTrackFile>> ensureTrackTree(
    AsmrWork work, {
    bool forceRefresh = false,
  }) {
    loads++;
    return tree.future;
  }
}

class _FailingDestinationSettings extends SettingsRepository {
  bool fail = true;
  int saves = 0;

  @override
  Future<void> setAsmrDownloadDestinationRoot(String? destinationRoot) async {
    saves++;
    if (fail) throw StateError('settings_write_failed');
    asmrDownloadDestinationRoot = destinationRoot;
  }
}
