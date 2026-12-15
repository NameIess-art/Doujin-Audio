import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:doujin_audio/core/persistence/sqlite_database.dart';
import 'package:doujin_audio/core/app_language.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/dlsite_metadata.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/widgets/app_dialog.dart';
import 'package:doujin_audio/core/widgets/app_entry_ink_well.dart';
import 'package:doujin_audio/features/asmr/application/asmr_api_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_library_controller.dart';
import 'package:doujin_audio/features/asmr/application/asmr_playback_coordinator.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_download_page.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_work_detail_sheet.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_page.dart';
import 'package:doujin_audio/features/library/application/dlsite_metadata_service.dart';
import 'package:doujin_audio/features/player/application/playback_session_launcher.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'support/app_runtime_test_fixture.dart';
import 'support/asmr_controller_test_fixture.dart';

void main() {
  AppRuntimeTestFixture.initialize();
  late Database database;
  setUpAll(() async {
    database = await AppRuntimeTestFixture.installSharedDatabase();
  });
  tearDownAll(() => AppRuntimeTestFixture.disposeSharedDatabase(database));

  Future<void> setActionViewport(WidgetTester tester) async {
    final binding = tester.binding;
    // These action tests inspect metadata and file rows in the same viewport.
    // Keep both mounted instead of depending on the sliver cache extent.
    await binding.setSurfaceSize(const Size(1000, 1400));
    addTearDown(() => binding.setSurfaceSize(null));
  }

  Future<void> settleIo(WidgetTester tester) async {
    // Keep yielding real IO while a route or directory placeholder animates;
    // FakeAsync's pumpAndSettle alone cannot complete a compute isolate.
    for (
      var i = 0;
      i < 40 && (i < 8 || tester.binding.hasScheduledFrame);
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  for (final closeDuringTransition in [false, true]) {
    testWidgets(
      closeDuringTransition
          ? 'closing online details during opening skips file-tree requests'
          : 'online details reuse card metadata and defer the tree until open',
      (tester) async {
        await setActionViewport(tester);
        SharedPreferences.setMockInitialValues({});
        final interaction = UiInteractionCoordinator.instance;
        interaction.resetForTest();
        addTearDown(interaction.resetForTest);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final api = _TrackApi();
        final services = createTestAsmrServices(
          persistenceRepository: fixture.persistenceRepository,
          apiService: api,
        );
        await tester.runAsync(services.preferencesStore.clearForTest);
        final controller = AsmrLibraryController(
          preferencesStore: services.preferencesStore,
          remoteCatalogService: services.remoteCatalogService,
          accountSyncService: services.accountSyncService,
        );
        addTearDown(controller.dispose);
        await tester.runAsync(() => controller.initializeForVisiblePage());
        final work = AsmrWork.fromJson({
          ..._work.toJson(),
          'sourceId': 'RJ008001',
          'circleName': 'Card circle',
          'voiceActors': const ['Card voice'],
          'tags': const ['Card tag'],
        });
        await tester.pumpWidget(
          fixture.build(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showAsmrWorkDetailSheet(context, work),
                child: const Text('Open detail'),
              ),
            ),
            navigatorObservers: [UiInteractionNavigatorObserver()],
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.tap(find.text('Open detail'));
        // Navigation starts at endOfFrame; the next frame mounts the route.
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(interaction.isInteracting, isTrue);
        for (final text in [
          work.title,
          'RJ008001',
          'Card circle',
          'Card voice',
          '#Card tag',
        ]) {
          expect(find.text(text), findsOneWidget);
        }
        expect(api.treeRequests, 0);
        expect(find.text('audio'), findsNothing);

        if (closeDuringTransition) {
          Navigator.of(tester.element(find.byType(WorkDetailPage))).pop();
        }
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(interaction.idleDelay);
        await settleIo(tester);
        expect(api.treeRequests, closeDuringTransition ? 0 : 1);
        expect(
          find.text('audio'),
          closeDuringTransition ? findsNothing : findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );
  }

  for (final closing in [false, true]) {
    testWidgets(
      closing
          ? 'initialization finishing during closing starts no file request'
          : 'initialization finishing during interaction defers file requests',
      (tester) async {
        await setActionViewport(tester);
        final interaction = UiInteractionCoordinator.instance;
        interaction.resetForTest();
        addTearDown(interaction.resetForTest);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final api = _TrackApi();
        final controller = _InitializingTrackController(
          createTestAsmrServices(
            persistenceRepository: fixture.persistenceRepository,
            apiService: api,
          ),
        );
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          fixture.build(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showAsmrWorkDetailSheet(context, _work),
                child: const Text('Open initializing detail'),
              ),
            ),
            navigatorObservers: [UiInteractionNavigatorObserver()],
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.tap(find.text('Open initializing detail'));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 301));
        await tester.pump(interaction.idleDelay);
        await tester.pump();
        expect(controller.initializationRequests, 1);
        expect(api.treeRequests, 0);

        final activity = Object();
        if (closing) {
          Navigator.of(tester.element(find.byType(WorkDetailPage))).pop();
        } else {
          interaction.beginInteraction(activity);
        }
        await tester.pump();
        controller.initialization.complete();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(WorkDetailPage), findsOneWidget);
        expect(api.treeRequests, 0);
        if (closing) {
          await tester.pumpAndSettle();
          await tester.pump(interaction.idleDelay);
          expect(find.byType(WorkDetailPage), findsNothing);
          expect(api.treeRequests, 0);
        } else {
          interaction.endInteraction(activity);
          await tester.pump(interaction.idleDelay);
          await settleIo(tester);
          expect(api.treeRequests, 1);
          expect(find.text('audio'), findsOneWidget);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(interaction.idleDelay);
        }
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'reopening online details displays the cached tree during navigation',
    (tester) async {
      await setActionViewport(tester);
      SharedPreferences.setMockInitialValues({});
      final interaction = UiInteractionCoordinator.instance;
      interaction.resetForTest();
      addTearDown(interaction.resetForTest);
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final api = _TrackApi();
      final services = createTestAsmrServices(
        persistenceRepository: fixture.persistenceRepository,
        apiService: api,
      );
      await tester.runAsync(services.preferencesStore.clearForTest);
      final controller = AsmrLibraryController(
        preferencesStore: services.preferencesStore,
        remoteCatalogService: services.remoteCatalogService,
        accountSyncService: services.accountSyncService,
      );
      addTearDown(controller.dispose);
      await tester.runAsync(() => controller.initializeForVisiblePage());
      await tester.runAsync(() => controller.ensureTrackTree(_work));
      expect(api.treeRequests, 1);
      await tester.pumpWidget(
        fixture.build(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showAsmrWorkDetailSheet(context, _work),
              child: const Text('Open cached detail'),
            ),
          ),
          navigatorObservers: [UiInteractionNavigatorObserver()],
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await tester.tap(find.text('Open cached detail'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(interaction.isInteracting, isTrue);
      expect(api.treeRequests, 1);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(interaction.idleDelay);
      await settleIo(tester);
      expect(api.treeRequests, 1);
      expect(find.text('audio'), findsOneWidget);
      Navigator.of(tester.element(find.byType(WorkDetailPage))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open cached detail'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(interaction.isInteracting, isTrue);
      expect(find.text('audio'), findsOneWidget);
      expect(
        api.treeRequests,
        1,
        reason:
            'Prepared directory rows are reused without redundant refreshes.',
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(interaction.idleDelay);
      await settleIo(tester);
      expect(api.treeRequests, 1);
      Navigator.of(tester.element(find.byType(WorkDetailPage))).pop();
      await tester.pumpAndSettle();
      controller.clearRuntimeCaches();
      await tester.tap(find.text('Open cached detail'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('audio'), findsNothing);
      expect(api.treeRequests, 1);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(interaction.idleDelay);
      await settleIo(tester);
      expect(api.treeRequests, 2);
      expect(find.text('audio'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'online audio/video menus add one work session without removal actions',
    (tester) async {
      await setActionViewport(tester);
      SharedPreferences.setMockInitialValues({});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final services = createTestAsmrServices(
        persistenceRepository: fixture.persistenceRepository,
        apiService: _TrackApi(),
      );
      await tester.runAsync(services.preferencesStore.clearForTest);
      final controller = AsmrLibraryController(
        preferencesStore: services.preferencesStore,
        remoteCatalogService: services.remoteCatalogService,
        accountSyncService: services.accountSyncService,
      );
      addTearDown(controller.dispose);
      await tester.runAsync(() => controller.initializeForVisiblePage());
      final coordinator = AsmrPlaybackCoordinator(
        source: controller,
        launcher: fixture.playback,
      );
      await tester.pumpWidget(
        fixture.build(
          buildAsmrWorkDetailPage(work: _work),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
            asmrPlaybackCoordinatorProvider.overrideWithValue(coordinator),
          ],
        ),
      );
      await settleIo(tester);
      expect(find.text('audio'), findsOneWidget);
      expect(find.text('video'), findsOneWidget);
      expect(find.byIcon(Icons.videocam_outlined), findsOneWidget);
      final audioMore = find.byKey(const ValueKey('work_entry_more_audio.mp3'));
      await tester.tap(audioMore);
      await tester.pumpAndSettle();
      expect(find.text(fixture.languageProvider.tr('play')), findsOneWidget);
      expect(find.text(fixture.languageProvider.tr('exclude')), findsNothing);
      expect(find.text(fixture.languageProvider.tr('remove')), findsNothing);
      await tester.tap(
        find.text(fixture.languageProvider.tr('collection_add_playlist')),
      );
      await settleIo(tester);
      expect(fixture.playback.sessions, hasLength(1));
      final session = fixture.playback.sessions.values.single;
      expect(session.customQueueTracks, hasLength(2));
      expect(
        session.customQueueTracks!.map((track) => track.displayName),
        <String>['audio', 'video'],
      );
      expect(session.effectivePlaying, isFalse);
      expect(session.isTemporary, isFalse);

      if (defaultTargetPlatform == TargetPlatform.windows) {
        await tester.tap(find.text('video'), buttons: kSecondaryMouseButton);
      } else {
        await tester.tap(
          find.byKey(const ValueKey('work_entry_more_video.mp4')),
        );
      }
      await tester.pumpAndSettle();
      expect(
        find.text(fixture.languageProvider.tr('collection_add_playlist')),
        findsOneWidget,
      );
      expect(find.text(fixture.languageProvider.tr('exclude')), findsNothing);
      expect(find.text(fixture.languageProvider.tr('remove')), findsNothing);
      await tester.tapAt(Offset.zero);
      await settleIo(tester);
      expect(find.text('video'), findsOneWidget);
      expect(fixture.playback.sessions, hasLength(1));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'reopening online details resets folders and reuses tree data',
    (tester) async {
      await setActionViewport(tester);
      SharedPreferences.setMockInitialValues({});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final api = _TrackApi();
      api.treeResponseBuilder = () async => [
        AsmrTrackFile.fromJson(const {
          'title': 'Disc',
          'type': 'folder',
          'hash': 'disc',
        }).withChildren(_nodes),
      ];
      final services = createTestAsmrServices(
        persistenceRepository: fixture.persistenceRepository,
        apiService: api,
      );
      await tester.runAsync(services.preferencesStore.clearForTest);
      final controller = AsmrLibraryController(
        preferencesStore: services.preferencesStore,
        remoteCatalogService: services.remoteCatalogService,
        accountSyncService: services.accountSyncService,
      );
      addTearDown(controller.dispose);
      await tester.runAsync(() async {
        await controller.initializeForVisiblePage();
        await controller.ensureTrackTree(_work);
      });
      expect(api.treeRequests, 1);
      Widget page() => fixture.build(
        buildAsmrWorkDetailPage(work: _work),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      );
      await tester.pumpWidget(page());
      expect(api.treeRequests, 1);
      await settleIo(tester);
      expect(find.text('Disc'), findsOneWidget);
      expect(find.text('audio'), findsNothing);
      await tester.tap(find.text('Disc'));
      await settleIo(tester);
      expect(find.text('audio'), findsOneWidget);
      expect(api.treeRequests, 1);
      await tester.pump(const Duration(seconds: 60));
      expect(api.treeRequests, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(page());
      expect(find.text('Disc'), findsOneWidget);
      expect(find.text('audio'), findsNothing);
      await settleIo(tester);
      expect(api.treeRequests, 1);
      expect(find.text('Disc'), findsOneWidget);
      expect(find.text('audio'), findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'language editions switch the work actions and reset on reopen',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final api = _EditionApi();
      final services = createTestAsmrServices(
        persistenceRepository: fixture.persistenceRepository,
        apiService: api,
      );
      await tester.runAsync(services.preferencesStore.clearForTest);
      final controller = AsmrLibraryController(
        preferencesStore: services.preferencesStore,
        remoteCatalogService: services.remoteCatalogService,
        accountSyncService: services.accountSyncService,
      );
      addTearDown(controller.dispose);
      await tester.runAsync(() async {
        await controller.initializeForVisiblePage();
        await controller.ensureTrackTree(_originalEdition);
      });
      final launcher = _EditionLauncher();
      final playback = AsmrPlaybackCoordinator(
        source: controller,
        launcher: launcher,
      );
      const urlChannel = MethodChannel('plugins.flutter.io/url_launcher');
      final launches = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(urlChannel, (call) async {
        launches.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(urlChannel, null));
      Widget page() => fixture.build(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 900),
            textScaler: TextScaler.linear(1.7),
          ),
          child: buildAsmrWorkDetailPage(work: _originalEdition),
        ),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
          asmrPlaybackCoordinatorProvider.overrideWithValue(playback),
        ],
      );
      await tester.pumpWidget(page());
      await settleIo(tester);
      final language = find.byKey(const ValueKey('work_detail_language'));
      expect(find.byKey(const ValueKey('work_detail_play')), findsNothing);
      final collect = find.byKey(const ValueKey('work_detail_collect'));
      final websites = find.byKey(const ValueKey('work_detail_open_website'));
      final download = find.byKey(const ValueKey('asmr_work_detail_download'));
      expect(api.infoRequests, isEmpty);
      expect(find.text('Original disc'), findsOneWidget);
      final actionBar = find.byKey(const ValueKey('work_detail_action_bar'));
      final bar = tester.getRect(actionBar);
      final isWindows =
          Theme.of(tester.element(actionBar)).platform ==
          TargetPlatform.windows;
      final segments = [download, collect, language, websites];
      var nextLeft = bar.left;
      for (var i = 0; i < segments.length; i++) {
        final segment = segments[i];
        final rect = tester.getRect(segment.hitTestable());
        final label = find.descendant(of: segment, matching: find.byType(Text));
        expect(rect.left, closeTo(nextLeft + (isWindows && i > 0 ? 1.0 : 0.0), 0.01));
        expect(rect.top, bar.top);
        expect(rect.bottom, bar.bottom);
        if (isWindows && (segment == language || segment == websites)) {
          // Windows hides secondary action labels before overflowing rather than
          // shrinking button typography independently.
          expect(label, findsNothing);
        } else {
          final paragraph = tester.renderObject<RenderParagraph>(label);
          final labelRect = tester.getRect(label);
          expect(paragraph.maxLines, 1);
          expect(paragraph.didExceedMaxLines, isFalse);
          expect(labelRect.left, greaterThan(rect.left));
          expect(labelRect.right, lessThan(rect.right));
          if (segment == websites) {
            expect(labelRect.width, lessThan(paragraph.size.width));
          }
        }
        nextLeft = rect.right;
      }
      expect(nextLeft, closeTo(bar.right, 0.01));
      Iterable<InteractiveInkFeature> Function() visibleInk(Finder action) {
        final ink = find.descendant(of: action, matching: find.byType(InkWell));
        final dynamic material = Material.of(tester.element(ink));
        return () => (material.debugInkFeatures as Iterable<InkFeature>? ?? [])
            .whereType<InteractiveInkFeature>()
            .where((feature) => feature.color.a > 0);
      }

      Future<void> pressAction(Finder action, {TestGesture? mouse}) async {
        final ink = visibleInk(action);
        final bounds = tester.getRect(action);
        final press = mouse ?? await tester.startGesture(bounds.center);
        if (mouse != null) await mouse.down(bounds.center);
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump(const Duration(milliseconds: 120));
        expect(ink(), isNotEmpty);
        expect(
          ink().map((feature) => feature.referenceBox.size),
          everyElement(bounds.size),
        );
        await press.up();
        expect(
          mouse == null
              ? ink()
              : ink().where((feature) => feature is! InkHighlight),
          isEmpty,
        );
      }

      await tester.tap(find.text('Original disc'));
      await settleIo(tester);
      await tester.tap(find.text('original'));
      await settleIo(tester);
      expect(launcher.played, [
        ['original'],
      ]);

      final languageIcon = find
          .descendant(of: language, matching: find.byType(Icon))
          .first;
      Focus.of(tester.element(languageIcon)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final retry = find.text(fixture.languageProvider.tr('retry'));
      expect(retry, findsOneWidget);
      expect(find.byType(AppModalBackground), findsOneWidget);
      expect(
        tester.getTopLeft(retry).dy,
        greaterThan(tester.getBottomLeft(language).dy),
      );
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.text('日本語'), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('English'), findsNothing);

      await tester.tap(language);
      await tester.pumpAndSettle();
      await tester.tap(find.text('English'));
      await settleIo(tester);
      expect(find.text('Original edition'), findsOneWidget);
      expect(find.text('English edition'), findsNothing);
      expect(launcher.played, hasLength(1));

      await tester.tap(language);
      await tester.pumpAndSettle();
      await tester.tap(find.text('English'));
      await settleIo(tester);
      expect(find.text('English edition'), findsOneWidget);
      expect(find.text('Original disc'), findsNothing);
      expect(find.text('english'), findsOneWidget);
      expect(launcher.played, hasLength(1));
      await tester.tap(find.text('english'));
      await settleIo(tester);
      expect(launcher.played, [
        ['original'],
        ['english'],
      ]);

      await pressAction(websites);
      await tester.pumpAndSettle();
      expect(visibleInk(websites)(), isEmpty);
      expect(find.text('DLsite'), findsOneWidget);
      await tester.tap(find.text('ASMR.ONE'));
      await tester.pumpAndSettle();
      expect(
        launches.single.arguments['url'],
        'https://www.asmr.one/work/RJ008002',
      );
      expect(launches.single.arguments['useWebView'], isFalse);
      final downloadInk = visibleInk(download);
      final downloadSurface = find
          .descendant(
            of: download,
            matching: find.byType(Material, skipOffstage: false),
            skipOffstage: false,
          )
          .first;
      Color? downloadColor() => tester.widget<Material>(downloadSurface).color;
      final restingDownloadColor = downloadColor();
      final mouse = defaultTargetPlatform == TargetPlatform.windows
          ? await tester.createGesture(kind: PointerDeviceKind.mouse)
          : null;
      if (mouse != null) {
        await mouse.addPointer(location: tester.getCenter(download));
        await tester.pumpAndSettle();
        expect(downloadColor(), isNot(restingDownloadColor));
      }
      await pressAction(download, mouse: mouse);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(downloadInk(), isEmpty);
      expect(downloadColor(), restingDownloadColor);
      await settleIo(tester);
      final downloadPage = find.byType(AsmrDownloadPage);
      expect(
        tester.widget<AsmrDownloadPage>(downloadPage).work?.id,
        _englishEdition.id,
      );
      await mouse?.moveTo(Offset.zero);
      Navigator.of(tester.element(downloadPage)).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(downloadInk(), isEmpty);
      expect(downloadColor(), restingDownloadColor);
      await settleIo(tester);
      expect(visibleInk(download)(), isEmpty);
      await mouse?.removePointer();

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(page());
      await settleIo(tester);
      expect(find.text('Original edition'), findsOneWidget);
      expect(find.text('Original disc'), findsOneWidget);
      expect(find.text('English edition'), findsNothing);

      api.nextEdition = Completer<AsmrWorkInfo>();
      await tester.tap(language);
      await tester.pumpAndSettle();
      await tester.tap(find.text('English'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      api.nextEdition!.complete((
        work: _englishEdition,
        editions: const <AsmrWorkEdition>[],
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'JP ASMR language menu verifies linked DLsite editions against the catalog',
    (tester) async {
      await setActionViewport(tester);
      SharedPreferences.setMockInitialValues({});
      final metadata = _JapaneseEditionMetadata();
      final fixture = AppRuntimeWidgetTestFixture(
        dlsiteMetadataService: metadata,
      );
      addTearDown(fixture.dispose);
      final controller = _LocalWebsiteController(
        createTestAsmrServices(),
        matches: {'RJ008002': _englishEdition},
      );
      addTearDown(controller.dispose);
      final work = AsmrWork.fromJson(const {
        'id': 123,
        'title': 'JP title',
        'sourceId': 'RJ008001',
        'sourceType': 'jp-asmr',
        'sourceUrl': 'https://japaneseasmr.com/123/',
      });
      await tester.pumpWidget(
        fixture.build(
          buildAsmrWorkDetailPage(work: work),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await settleIo(tester);
      expect(metadata.requests, isEmpty);
      final language = find.byKey(const ValueKey('work_detail_language'));
      await tester.tap(language);
      await tester.pumpAndSettle();
      expect(metadata.requests, ['RJ008001']);
      expect(controller.lookups, ['RJ008002', 'RJ008003']);
      expect(find.text('日本語'), findsOneWidget);
      expect(find.text('English'), findsOneWidget);
      expect(find.text('简体中文'), findsNothing);
      await tester.tap(find.text('English'));
      await settleIo(tester);
      expect(find.text('English edition'), findsOneWidget);
      final websites = find.byKey(const ValueKey('work_detail_open_website'));
      await tester.tap(websites);
      await tester.pumpAndSettle();
      expect(find.text('ASMR.ONE'), findsOneWidget);
      expect(find.text('JP ASMR'), findsNothing);
    },
  );

  testWidgets(
    'local website menu finds JP ASMR and disables DLsite without an RJ code',
    (tester) async {
      await setActionViewport(tester);
      SharedPreferences.setMockInitialValues({});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final controller = _LocalWebsiteController(createTestAsmrServices());
      addTearDown(controller.dispose);
      const urlChannel = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger = tester.binding.defaultBinaryMessenger;
      final urls = <String>[];
      messenger.setMockMethodCallHandler(urlChannel, (call) async {
        urls.add(call.arguments['url'] as String);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(urlChannel, null));
      Widget page(String folder) => fixture.build(
        WorkDetailPage.forLocal(
          target: AudioDetailTarget.libraryRootFolder(folder),
        ),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      );
      await tester.pumpWidget(page('/library/RJ008001'));
      await settleIo(tester);
      final websites = find.byKey(const ValueKey('work_detail_open_website'));
      expect(controller.lookups, isEmpty);
      await tester.tap(websites);
      await tester.pumpAndSettle();
      expect(controller.lookups, ['RJ008001']);
      expect(find.text('DLsite'), findsOneWidget);
      expect(find.text('ASMR.ONE'), findsNothing);
      await tester.tap(find.text('DLsite'));
      await tester.pumpAndSettle();
      await tester.tap(websites);
      await tester.pumpAndSettle();
      await tester.tap(find.text('JP ASMR'));
      await tester.pumpAndSettle();
      expect(urls, [
        'https://www.dlsite.com/maniax/work/=/product_id/RJ008001.html',
        'https://japaneseasmr.com/123/',
      ]);
      await tester.tap(websites);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 100));
      await tester.pumpAndSettle();
      expect(find.text('JP ASMR'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('work_detail_download')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final download = tester.widget<AsmrDownloadPage>(
        find.byType(AsmrDownloadPage),
      );
      expect(download.initialRjCode, 'RJ008001');
      expect(download.customWorkFolderName, 'RJ008001');
      final lookupsBeforeUnidentifiedWork = List.of(controller.lookups);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(page('/library/untitled'));
      await settleIo(tester);
      await tester.tap(websites);
      await tester.pumpAndSettle();
      final dlsite = find.ancestor(
        of: find.text('DLsite'),
        matching: find.byType(AppEntryInkWell),
      );
      expect(tester.widget<AppEntryInkWell>(dlsite).onTap, isNull);
      expect(
        find.text(
          fixture.languageProvider.tr('work_detail_website_unavailable'),
        ),
        findsOneWidget,
      );
      expect(controller.lookups, lookupsBeforeUnidentifiedWork);
      expect(urls, hasLength(2));
    },
  );

  testWidgets(
    'online details show loaded file rows without extra animations',
    (tester) async {
      await setActionViewport(tester);
      SharedPreferences.setMockInitialValues({});
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final api = _TrackApi();
      final treeCompleter = Completer<List<AsmrTrackFile>>();
      api.treeResponseBuilder = () => treeCompleter.future;

      final services = createTestAsmrServices(
        persistenceRepository: fixture.persistenceRepository,
        apiService: api,
      );
      await tester.runAsync(services.preferencesStore.clearForTest);
      final controller = AsmrLibraryController(
        preferencesStore: services.preferencesStore,
        remoteCatalogService: services.remoteCatalogService,
        accountSyncService: services.accountSyncService,
      );
      addTearDown(controller.dispose);
      await tester.runAsync(() => controller.initializeForVisiblePage());

      await tester.pumpWidget(
        fixture.build(
          buildAsmrWorkDetailPage(work: _work),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await tester.pump();
      await tester.pump();
      for (var i = 0; i < 20 && api.treeRequests == 0; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(api.treeRequests, 1);

      treeCompleter.complete(_nodes);
      await settleIo(tester);

      final entryKeys = [
        const ValueKey('audio:audio.mp3'),
        const ValueKey('audio:video.mp4'),
        const ValueKey('text:notes.txt'),
        const ValueKey('image:cover.png'),
      ];

      for (final key in entryKeys) {
        expect(find.byKey(key), findsOneWidget);
      }
      expect(
        tester.binding.transientCallbackCount,
        0,
        reason: 'A loaded file tree must not animate each row separately.',
      );
    },
    variant: kBothPlatforms,
  );
}

final _originalEdition = AsmrWork.fromJson(const {
  'id': 8001,
  'sourceId': 'RJ008001',
  'title': 'Original edition',
});
final _englishEdition = AsmrWork.fromJson(const {
  'id': 8002,
  'sourceId': 'RJ008002',
  'title': 'English edition',
});

class _EditionApi extends AsmrApiService {
  final infoRequests = <int>[];
  int alternateRequests = 0;
  Completer<AsmrWorkInfo>? nextEdition;

  @override
  Future<AsmrWorkInfo> fetchWorkInfo(
    int workId, {
    String? token,
    required AsmrContentLanguage language,
  }) async {
    infoRequests.add(workId);
    if (infoRequests.length == 1) throw StateError('Metadata error');
    if (workId == _englishEdition.id) {
      if (++alternateRequests == 1) throw StateError('Edition unavailable');
      if (nextEdition != null) return nextEdition!.future;
      return (work: _englishEdition, editions: const <AsmrWorkEdition>[]);
    }
    return (
      work: _originalEdition,
      editions: const [
        (code: 'RJ008001', label: '日本語', asmrOneId: 8001),
        (code: 'RJ008002', label: 'English', asmrOneId: 8002),
      ],
    );
  }

  @override
  Future<List<AsmrTrackFile>> fetchTrackTree(
    int workId, {
    String? token,
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    final original = workId == _originalEdition.id;
    final file = original ? 'original.mp3' : 'english.mp3';
    final track = AsmrTrackFile.fromJson({
      'title': file,
      'type': 'audio',
      'hash': file,
      'mediaStreamUrl': 'https://example.test/$file',
    });
    return original
        ? [
            AsmrTrackFile.fromJson(const {
              'title': 'Original disc',
              'type': 'folder',
              'hash': 'original-disc',
            }).withChildren([track]),
          ]
        : [track];
  }
}

class _EditionLauncher implements PlaybackSessionLauncher {
  final played = <List<String>>[];

  @override
  Future<bool> playDirect(
    FutureOr<List<MusicTrack>> tracks, {
    int startIndex = 0,
    SessionLoopMode loopMode = SessionLoopMode.folderSequential,
  }) async {
    played.add((await tracks).map((track) => track.displayName).toList());
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LocalWebsiteController extends LoadedEmptyAsmrLibraryController {
  _LocalWebsiteController(super.services, {this.matches});

  final Map<String, AsmrWork>? matches;
  final lookups = <String>[];

  @override
  Future<AsmrWork?> findWorkByRjCode(String rjCode) async {
    lookups.add(rjCode);
    if (matches != null) return matches![rjCode];
    return AsmrWork.fromJson({
      'id': 123,
      'sourceId': rjCode,
      'sourceType': 'jp-asmr',
      'sourceUrl': 'https://japaneseasmr.com/123/',
    });
  }
}

class _JapaneseEditionMetadata extends DlsiteMetadataService {
  final requests = <String>[];

  @override
  Future<DlsiteMetadata> fetchByRjCode(
    String rjCode, {
    AppLanguage language = AppLanguage.ja,
  }) async {
    requests.add(rjCode);
    return DlsiteMetadata.fromProductJson({
      'workno': rjCode,
      'language_editions': {
        '1': {'workno': 'RJ008001', 'lang': 'JPN', 'label': '日本語'},
        '3': {'workno': 'RJ008002', 'lang': 'ENG', 'label': 'English'},
        '5': {'workno': 'RJ008003', 'lang': 'CHI_HANS', 'label': '简体中文'},
      },
    });
  }
}

final _work = AsmrWork.fromJson(const {'id': 8001, 'title': 'Online actions'});
final _nodes = [
  for (final (name, type) in [
    ('audio.mp3', 'audio'),
    ('video.mp4', 'video'),
    ('notes.txt', 'text'),
    ('cover.png', 'image'),
  ])
    AsmrTrackFile.fromJson({
      'title': name,
      'type': type,
      'hash': name,
      'mediaStreamUrl': 'https://example.test/$name',
    }),
];

class _InitializingTrackController extends AsmrLibraryController {
  _InitializingTrackController(TestAsmrServices services)
    : super(
        preferencesStore: services.preferencesStore,
        remoteCatalogService: services.remoteCatalogService,
        accountSyncService: services.accountSyncService,
      );

  final initialization = Completer<void>();
  int initializationRequests = 0;

  @override
  Future<void> initializeForVisiblePage({
    AsmrContentLanguage? defaultLanguage,
  }) {
    initializationRequests++;
    return initialization.future;
  }
}

class _TrackApi extends AsmrApiService {
  int treeRequests = 0;
  Future<List<AsmrTrackFile>> Function()? treeResponseBuilder;

  @override
  Future<List<AsmrTrackFile>> fetchTrackTree(
    int workId, {
    String? token,
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    treeRequests++;
    return treeResponseBuilder != null ? await treeResponseBuilder!() : _nodes;
  }
}
