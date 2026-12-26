import 'package:doujin_audio/app/presentation/work_detail_pane.dart';
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:doujin_audio/app/presentation/app_presentation_providers.dart';
import 'package:doujin_audio/app/presentation/app_orientation_controller.dart';
import 'package:doujin_audio/app/presentation/desktop_main_navigation.dart';
import 'package:doujin_audio/app/presentation/element_action_menu.dart';
import 'package:doujin_audio/app/presentation/global_shortcuts.dart';
import 'package:doujin_audio/app/presentation/main_screen.dart';
import 'package:doujin_audio/app/presentation/mobile_dock_capsule_content.dart';
import 'package:doujin_audio/app/presentation/work_detail_navigation.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/core/platform/notifications_platform_service.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/widgets/app_search_page.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_manager.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_download_page.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_work_detail_sheet.dart';
import 'package:doujin_audio/features/library/presentation/audio_detail_sheet.dart';
import 'package:doujin_audio/features/library/presentation/library_tab.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_page.dart';
import 'package:doujin_audio/features/player/application/playback_notification_service.dart';
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/features/player/presentation/active_session_carousel.dart';
import 'package:doujin_audio/features/player/presentation/playlist_tab.dart';
import 'package:doujin_audio/features/player/presentation/playlist_view_models.dart';
import 'package:doujin_audio/features/settings/presentation/settings_providers.dart';
import 'package:doujin_audio/features/settings/presentation/settings_tab.dart';
import 'support/app_runtime_test_fixture.dart';
import 'support/asmr_controller_test_fixture.dart';
import 'support/runtime_test_models.dart';

final _main = find.byKey(const ValueKey('main_content_region'));
final _pane = find.byKey(const ValueKey('work_detail_pane'));
final _input = find.byKey(const ValueKey('detail_input'));

NavigationRail _rail(WidgetTester tester) =>
    tester.widget<NavigationRail>(find.byType(NavigationRail));

Future<bool> _platformBack(WidgetTester tester, TargetPlatform platform) =>
    platform == TargetPlatform.windows
        ? tester.sendKeyEvent(LogicalKeyboardKey.escape)
        : tester.binding.handlePopRoute();

Future<void> _settle(WidgetTester tester, {bool withAsync = false}) async {
  if (withAsync) {
    await pumpAndSettleWithAsync(tester);
  } else {
    await tester.pumpAndSettle();
  }
  await tester.pump(UiInteractionCoordinator.instance.idleDelay);
  if (withAsync) {
    await pumpAndSettleWithAsync(tester);
  } else {
    await tester.pumpAndSettle();
  }
}

Future<void> _finishRouteAnimation(WidgetTester tester) async {
  // Entry tests exercise routing while real detail file discovery is pending.
  await tester.pump();
  for (var frame = 0; frame < 6; frame++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<WorkDetailNavigation> _pumpApp(
  WidgetTester tester, {
  Size size = const Size(1280, 800),
  bool withSession = false,
  ValueListenable<bool>? resizing,
  MusicTrack? playbackTrack,
  bool withNavigationLock = false,
  bool showAsmrOne = false,
  bool withDownloadTasks = false,
  int libraryWorkCount = 0,
  Widget? home,
  ThemeData? theme,
  AppOrientationController? orientationController,
  NotificationListenerCallback<NavigationNotification>?
  onNavigationNotification,
}) async {
  setTestViewport(tester, size);
  final fixture = AppRuntimeWidgetTestFixture(
    providedNotificationService: PlaybackNotificationService(
      notificationsPlatformService: NotificationsPlatformService(isWindowsOverride: false),
    ),
    configureSettingsRepository: (settings) {
      settings.showAsmrOne = showAsmrOne;
      if (libraryWorkCount > 0) {
        // Navigation fixtures provide synthetic folders without saved metadata.
        settings.workNameDisplay = WorkNameDisplay.folderName;
      }
    },
  );
  addTearDown(fixture.dispose);
  fixture.settings.syncSlice(isInitialized: true);
  fixture.libraryService.syncSlice(
    isInitialized: true,
    detailRevision: 0,
    treeSnapshotRevision:
        fixture.library.snapshotCacheService.cardSnapshotRevision,
  );
  final asmr = showAsmrOne
      ? LoadedEmptyAsmrLibraryController(createTestAsmrServices())
      : null;
  if (asmr != null) addTearDown(asmr.dispose);
  final downloads = withDownloadTasks
      ? (AsmrDownloadManager(persistTasks: false)
          ..debugSetCurrentTaskForTesting(
            AsmrDownloadTaskSnapshot(
              work: AsmrWork(
                id: 1,
                title: 'Navigation fixture',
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
                voiceActors: const [],
                tags: const [],
              ),
              destinationRoot: '/navigation-downloads',
              workFolderName: 'Navigation fixture',
              conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
              status: AsmrDownloadTaskStatus.failed,
              totalFiles: 1,
              completedFiles: 0,
              skippedFiles: 0,
              failedFiles: 1,
              totalBytes: 1024,
              downloadedBytes: 0,
              startedAt: DateTime(2026),
            ),
          ))
      : null;
  if (downloads != null) addTearDown(downloads.dispose);
  if (libraryWorkCount > 0) {
    fixture.library.addTracks(
      List.generate(
        libraryWorkCount,
        (index) => testMusicTrack(
          name: 'Track $index',
          path: '/library/work-$index/track.mp3',
          groupKey: '/library/work-$index',
          groupTitle: 'Work $index',
        ),
      ),
      persist: false,
    );
  }
  final sessions = <PlaybackSessionSnapshot>[];
  if (withSession) {
    if (playbackTrack != null) {
      fixture.library.addTracks([playbackTrack], persist: false);
    }
    final session = PlaybackSession(
      id: 'pane_session',
      currentTrackPath: playbackTrack?.path ?? '/audio/pane.mp3',
      loopMode: SessionLoopMode.single,
      nonSingleLoopMode: SessionLoopMode.single,
      volume: 1,
      createdAt: DateTime(2026),
      state: const PlayerState(false, ProcessingState.ready),
    );
    addTearDown(session.shutdown);
    fixture.playbackService.registerSession(session);
    sessions.add(PlaybackSessionSnapshot.fromRuntime(session));
  }
  fixture.playbackService.syncSlice(
    activeSessions: fixture.playbackService.activeSessions,
    playingSessionCount: 0,
    focusedSessionId: withSession ? 'pane_session' : null,
    coverGeneration: 0,
    isInitialized: true,
  );
  final root = GlobalKey<NavigatorState>();
  final navigation = WorkDetailNavigation(rootNavigatorKey: root);
  addTearDown(navigation.dispose);
  final rootObserver = UiInteractionNavigatorObserver();
  addTearDown(rootObserver.dispose);
  await tester.pumpWidget(
    fixture.build(
      WorkDetailNavigationScope(
        navigation: navigation,
        child: GlobalShortcuts(
          navigatorKey: root,
          child: MaterialApp(
            navigatorKey: root,
            theme: theme,
            onNavigationNotification: onNavigationNotification,
            navigatorObservers: [if (withNavigationLock) rootObserver],
            builder: (_, child) => withNavigationLock
                ? AppNavigationInputLock(
                    navigationAllowed:
                        UiInteractionCoordinator.instance.navigationAllowed,
                    child: child!,
                  )
                : child!,
            home: home ?? const MainScreen(),
          ),
        ),
      ),
      overrides: [
        if (resizing != null)
          windowsWindowControlsProvider.overrideWithValue(
            defaultWindowsWindowControls(resizing: resizing),
          ),
        if (asmr != null) asmrLibraryControllerProvider.overrideWithValue(asmr),
        if (orientationController != null)
          appOrientationControllerProvider.overrideWithValue(orientationController),
        if (downloads != null) ...[
          asmrDownloadManagerProvider.overrideWithValue(downloads),
          asmrDownloadButtonViewStateProvider.overrideWith(
            (ref) => Stream.value(const AsmrDownloadButtonViewState(visible: true, progress: null)),
          ),
        ],
        settingsStateProvider.overrideWithValue(AsyncData(fixture.settings.slice.state)),
        mainOverlayUiProvider.overrideWithValue(
          MainOverlayUiState(
            overlaySessions: sessions,
            playingSessionCount: 0,
            hasPlayingAudioSession: false,
            activeSessionCount: sessions.length,
            isInitialized: true,
            startupReady: true,
          ),
        ),
      ],
    ),
  );
  if (libraryWorkCount > 0) {
    await pumpUntilFound(
      tester,
      find.descendant(
        of: _main,
        matching: find.byWidgetPredicate(
          (widget) => widget is ListView && widget.controller != null,
        ),
      ),
    );
  }
  await _settle(tester, withAsync: true);
  return navigation;
}

Future<void> _open(
  WidgetTester tester,
  WorkDetailNavigation navigation,
  String identity, {
  bool returnToMain = false,
}) async {
  unawaited(
    navigation.open(
      identity,
      (_) => MaterialPageRoute<void>(
        settings: const RouteSettings(name: workDetailRouteName),
        builder: (_) => _Detail(identity: identity),
      ),
      returnToMain: returnToMain,
    ),
  );
  await _settle(tester);
}

class _Detail extends StatefulWidget {
  const _Detail({required this.identity});
  final String identity;

  @override
  State<_Detail> createState() => _DetailState();
}

class _DetailState extends State<_Detail> {
  final input = TextEditingController();
  String? result;

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Work ${widget.identity}')),
    body: Column(
      children: [
        TextField(key: const ValueKey('detail_input'), controller: input),
        TextButton(
          onPressed: () async {
            final value = await Navigator.of(context).push<String>(
              MaterialPageRoute<String>(
                builder: (context) => Scaffold(
                  appBar: AppBar(title: const Text('Edit work')),
                  body: Column(
                    children: [
                      const TextField(key: ValueKey('child_input')),
                      TextButton(
                        onPressed: () => Navigator.of(context).pop('saved'),
                        child: const Text('Save child'),
                      ),
                    ],
                  ),
                ),
              ),
            );
            if (mounted) setState(() => result = value);
          },
          child: const Text('Open child'),
        ),
        if (result != null) Text('Result $result'),
      ],
    ),
  );
}

void main() {
  testWidgets(
    'Android landscape playback exit retains the loaded main page and scroll position',
    (tester) async {
      tester.view.display.devicePixelRatio = 1;
      tester.view.display.size = const Size(390, 820);
      addTearDown(tester.view.display.reset);
      final calls = <List<DeviceOrientation>>[];
      final orientation = AppOrientationController(
        setPreferredOrientations: (orientations) async => calls.add(orientations),
        setSystemUiMode: (_) async {},
      );
      await orientation.setPlaybackDetailVisible(true);
      final navigation = await _pumpApp(
        tester,
        size: const Size(820, 390),
        withSession: true,
        libraryWorkCount: 80,
        orientationController: orientation,
      );
      final library = find.byType(LibraryTab, skipOffstage: false);
      final libraryState = tester.state(library);
      final scroll = find
          .descendant(
            of: library,
            matching: find.byWidgetPredicate(
              (widget) => widget is Scrollable &&
                  widget.axisDirection == AxisDirection.down,
            ),
            skipOffstage: false,
          ).first;
      final scrollState = tester.state<ScrollableState>(scroll);
      scrollState.position.jumpTo(200);
      await _settle(tester);
      final offset = scrollState.position.pixels;
      expect(offset, greaterThan(0));

      unawaited(
        navigation.rootNavigatorKey.currentState!.push(
          buildSessionDetailRoute(sessionId: 'pane_session'),
        ),
      );
      await _settle(tester);
      expect(tester.state(library), same(libraryState));
      calls.clear();
      await tester.tap(find.byKey(const ValueKey('session_detail_close_button')));
      await tester.pump();
      expect(calls, [AppOrientationPolicy.portrait.allowedOrientations]);
      tester.view.physicalSize = const Size(390, 820);
      await _finishRouteAnimation(tester);

      expect(find.byType(SessionDetailPage), findsNothing);
      expect(tester.state(library), same(libraryState));
      expect(tester.state<ScrollableState>(scroll), same(scrollState));
      expect(scrollState.position.pixels, closeTo(offset, 0.01));
      expect(tester.takeException(), isNull);
    },
    variant: kAndroidPlatform,
  );

  for (final action in ['Search online', 'Search locally']) {
    testWidgets(
      '$action from the work detail replaces subpages above the main page',
      (tester) async {
        final isWindows = defaultTargetPlatform == TargetPlatform.windows;
        final navigation = await _pumpApp(
          tester,
          size: isWindows ? const Size(1280, 800) : const Size(430, 900),
        );
        final contentNavigator = navigation.contentNavigatorKey.currentState!;
        unawaited(
          contentNavigator.push<void>(
            MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Previous page'))),
          ),
        );
        await _settle(tester);
        unawaited(
          navigation.open(
            'element-menu',
            (_) => MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: Center(
                  child: ElementActionMenu(
                    value: 'Selected element',
                    onCopy: () {},
                    child: const Text('Open element menu'),
                  ),
                ),
              ),
            ),
          ),
        );
        await _settle(tester);
        final element = find.text('Open element menu');
        if (isWindows) {
          await tester.tap(element, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
        } else {
          await tester.longPress(element);
        }
        await _settle(tester);
        await tester.tap(find.text(action));
        await _finishRouteAnimation(tester);

        await tester.tap(
          find.descendant(
            of: _main,
            matching: find.byKey(const ValueKey('app_search_element_summary')),
          ),
        );
        await _finishRouteAnimation(tester);
        final search = find.descendant(of: _main, matching: find.byType(EditableText));
        expect(tester.widget<EditableText>(search).controller.text, 'Selected element');
        expect(navigation.isOpen, isWindows);
        expect(element, isWindows ? findsOneWidget : findsNothing);
        contentNavigator.pop();
        await _finishRouteAnimation(tester);
        expect(contentNavigator.canPop(), isFalse);
        expect(find.text('Previous page'), findsNothing);
      },
      variant: kBothPlatforms,
    );
  }

  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UiInteractionCoordinator.instance.resetForTest();
  });

  for (final size in [const Size(390, 820), const Size(820, 390)]) {
    testWidgets(
      'Android keeps system back in Flutter for nested pages at $size',
      (tester) async {
        final handlesBack = <bool>[];
        var exits = 0;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'SystemNavigator.pop') {
            exits++;
          }
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        });
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final navigation = await _pumpApp(
          tester,
          size: size,
          withNavigationLock: true,
          onNavigationNotification: (notification) {
            handlesBack.add(notification.canHandlePop);
            return true;
          },
        );
        expect(handlesBack.last, isFalse);

        final content = navigation.contentNavigatorKey.currentState!;
        unawaited(
          content.push<void>(
            MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Content settings'))),
          ),
        );
        await _settle(tester);
        expect(navigation.isContentOpen, isTrue);
        expect(handlesBack.last, isTrue);

        await _open(tester, navigation, 'A');
        expect(handlesBack.last, isTrue);
        await tester.tap(find.text('Open child'));
        await _settle(tester);
        expect(handlesBack.last, isTrue);
        final root = navigation.rootNavigatorKey.currentState!;
        unawaited(
          root.push<void>(
            MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Root settings'))),
          ),
        );
        await _settle(tester);
        expect(handlesBack.last, isTrue);
        unawaited(
          showDialog<void>(
            context: root.overlay!.context,
            builder: (_) => const AlertDialog(title: Text('Back dialog')),
          ),
        );
        await _settle(tester);
        expect(handlesBack.last, isTrue);
        await tester.binding.handlePopRoute();
        await _settle(tester);
        expect(find.text('Back dialog'), findsNothing);
        expect(find.text('Root settings'), findsOneWidget);
        expect(handlesBack.last, isTrue);
        await tester.binding.handlePopRoute();
        await _settle(tester);
        expect(find.text('Root settings'), findsNothing);
        expect(find.text('Edit work'), findsOneWidget);
        expect(handlesBack.last, isTrue);
        for (var remaining = 2; remaining >= 0; remaining--) {
          await tester.binding.handlePopRoute();
          await _settle(tester);
          expect(exits, 0);
          expect(handlesBack.last, remaining > 0);
        }
        expect(navigation.isOpen, isFalse);
        expect(navigation.isContentOpen, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Windows live resize keeps the shell mounted and both panes in sync',
    (tester) async {
      final resizing = ValueNotifier(false);
      addTearDown(resizing.dispose);
      final navigation = await _pumpApp(tester, withSession: true, resizing: resizing);
      await _open(tester, navigation, 'A');
      final sidebar = find.byType(DesktopMainNavigation);
      final rail = tester.element(sidebar);
      final width = tester.getSize(sidebar).width;
      final detail = tester.state(find.byType(_Detail));
      final dock = find.descendant(of: _main, matching: find.byType(ActiveSessionCarousel));
      for (final ratio in [1.25, 1.5]) {
        tester.view.devicePixelRatio = ratio;
        tester.view.physicalSize = const Size(1280, 800) * ratio;
        await _settle(tester);
        resizing.value = true;
        for (final w in [1121, 1119, 1120, 979, 981, 960]) {
          tester.view.physicalSize = Size((w * ratio).roundToDouble(), 600 * ratio + w - 960);
          final size = tester.view.physicalSize / ratio;
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.element(sidebar), same(rail));
          expect(tester.getSize(sidebar).width, width);
          expect(tester.state(find.byType(_Detail)), same(detail));
          final main = tester.getRect(_main);
          expect(main.left, width);
          expect(tester.getRect(_pane).left - main.right, closeTo(1, 0.01));
          expect(tester.getRect(_pane).right, closeTo(size.width, 0.01));
          expect(tester.getRect(dock).bottom, closeTo(size.height, 0.01));
          expect(tester.getRect(dock).width, closeTo(main.width, 0.01));
        }
        resizing.value = false;
        await _settle(tester);
        expect(tester.getSize(sidebar).width, 80);
        expect(tester.state(find.byType(_Detail)), same(detail));
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final withSession in [false, true]) {
      testWidgets(
        'download pages cover and reveal the retained main menu (session=$withSession) on $platform',
        (tester) async {
          SharedPreferences.setMockInitialValues({
            'asmr_online_notice_seen_v1': true,
          });
          final portrait = platform == TargetPlatform.android;
          final navigation = await _pumpApp(
            tester,
            size: portrait ? const Size(390, 820) : const Size(1280, 800),
            withSession: withSession,
            showAsmrOne: true,
            withDownloadTasks: true,
          );
          final menu = portrait
              ? find.byKey(const ValueKey('mobile_bottom_capsule_panel'))
              : find.byType(DesktopMainNavigation);
          final retainedMenu = portrait
              ? find.byType(MobileDockCapsuleContent, skipOffstage: false)
              : find.byType(DesktopMainNavigation, skipOffstage: false);
          await tapMainDestination(tester, 'show_asmr_one');
          await _settle(tester);
          if (portrait && withSession) {
            tester.widget<MobileDockCapsuleContent>(retainedMenu).onShowPlayback();
            await _settle(tester);
          }
          final menuState = tester.state(retainedMenu);
          final menuRect = tester.getRect(menu);
          final content = navigation.contentNavigatorKey.currentState!;
          void expectRetainedMenu() {
            expect(tester.state(retainedMenu), same(menuState));
            if (portrait) {
              expect(
                tester.widget<MobileDockCapsuleContent>(retainedMenu).isPlaybackExpanded,
                withSession,
              );
            }
          }

          await tester.tap(find.byIcon(Icons.downloading_rounded));
          await _settle(tester);
          expect(find.byType(AsmrDownloadTaskPage), findsOneWidget);
          expect(menu.hitTestable(), portrait ? findsNothing : findsOneWidget);
          expect(navigation.isContentOpen, isTrue);
          expectRetainedMenu();
          expect(navigation.rootNavigatorKey.currentState!.canPop(), isFalse);
          content.pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 75));
          expect(menu, findsOneWidget);
          expect(tester.getRect(menu), menuRect);
          expectRetainedMenu();
          await _settle(tester);
          expect(menu.hitTestable(), findsOneWidget);
          expect(navigation.isContentOpen, isFalse);

          unawaited(
            content.push<AsmrDownloadPageResult>(
              buildAppPageRoute<AsmrDownloadPageResult>(
                context: content.context,
                child: AsmrDownloadPage(
                  work: AsmrWork.fromJson(const {
                    'id': 1,
                    'title': 'Download work',
                  }),
                ),
              ),
            ),
          );
          await _settle(tester);
          expect(find.byType(AsmrDownloadPage), findsOneWidget);
          expect(menu.hitTestable(), portrait ? findsNothing : findsOneWidget);
          expectRetainedMenu();
          content.pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 75));
          expect(menu, findsOneWidget);
          expect(tester.getRect(menu), menuRect);
          expectRetainedMenu();
          await _settle(tester);
          expect(menu.hitTestable(), findsOneWidget);
          expect(navigation.isContentOpen, isFalse);
          if (portrait && withSession) {
            tester.widget<MobileDockCapsuleContent>(retainedMenu).onShowDestinations();
            await _settle(tester);
          }
          await tapMainDestination(tester, 'nav_settings');
          await _settle(tester);
          expect(find.byType(SettingsTab), findsOneWidget);
          expect(menu.hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }
  }
  tearDown(UiInteractionCoordinator.instance.resetForTest);

  testWidgets(
    'portrait secondary routes reveal the retained dock during exit',
    (tester) async {
      final navigation = await _pumpApp(tester, size: const Size(390, 820), withSession: true);
      final dock = find.byKey(const ValueKey('mobile_bottom_capsule_panel'));
      expect(dock, findsOneWidget);
      final content = navigation.contentNavigatorKey.currentState!;
      unawaited(
        content.push<void>(
          MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Portrait secondary'))),
        ),
      );
      await _settle(tester);
      expect(dock, findsNothing);
      expect(navigation.isContentOpen, isTrue);
      content.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 75));
      expect(dock, findsOneWidget);
      expect(navigation.isContentOpen, isTrue);
      await _settle(tester);
      expect(dock, findsOneWidget);
      expect(navigation.isContentOpen, isFalse);
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'portrait search retains input when rotated into the landscape content navigator',
    (tester) async {
      final navigation = await _pumpApp(tester, size: const Size(390, 820));
      await tester.tap(find.byKey(const ValueKey('library_search_button')));
      await _settle(tester, withAsync: true);
      final field = find.byKey(const ValueKey('app_search_field'));
      await tester.enterText(field, 'retained query');
      await _settle(tester);
      expect(navigation.isContentOpen, isTrue);
      expect(navigation.canOpenInPane(tester.element(field)), isFalse);
      final searchState = tester.state(field);
      tester.view.physicalSize = const Size(1280, 800);
      await _settle(tester);
      expect(tester.state(field), same(searchState));
      expect(tester.widget<TextField>(field).controller!.text, 'retained query');
      expect(navigation.canOpenInPane(tester.element(field)), isTrue);
      expect(tester.getRect(_main).contains(tester.getCenter(field)), isTrue);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(navigation.isContentOpen, isFalse);
      expect(find.byKey(const ValueKey('library_refresh_button')), findsOneWidget);
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'portrait detail slides over the painted main page on entry and exit',
    (tester) async {
      final surface = GlobalKey();
      final navigation = await _pumpApp(
        tester,
        size: const Size(390, 820),
        home: RepaintBoundary(
          key: surface,
          child: const WorkDetailPane(
            isLandscape: false,
            sidebarWidth: 0,
            child: ColoredBox(color: Colors.red),
          ),
        ),
      );
      final body = find.byKey(const ValueKey('sliding_detail_body'));
      final route = buildAppPageRoute<void>(
        context: navigation.navigatorKey.currentContext!,
        settings: const RouteSettings(name: workDetailRouteName),
        child: const Scaffold(
          backgroundColor: Colors.transparent,
          body: AppPageContentTransition(
            child: ColoredBox(
              key: ValueKey('sliding_detail_body'),
              color: Colors.blue,
              child: SizedBox.expand(),
            ),
          ),
        ),
      );
      Future<void> expectMainBehindSlide() async {
        expect(tester.getRect(body).left, inExclusiveRange(8, 380));
        final opacity = kAppFadeCurve.transform(route.animation!.value);
        expect(opacity, inExclusiveRange(0, 1));
        final colors = await tester.runAsync(() async {
          final image = await tester.renderObject<RenderRepaintBoundary>(find.byKey(surface))
              .toImage();
          final bytes = (await image.toByteData())!;
          Color pixel(int x) {
            final offset = (400 * image.width + x) * 4;
            return Color.fromARGB(
              bytes.getUint8(offset + 3),
              bytes.getUint8(offset),
              bytes.getUint8(offset + 1),
              bytes.getUint8(offset + 2),
            );
          }

          final result = (pixel(8), pixel(380));
          image.dispose();
          return result;
        });
        // The opaque body slides over the main page; uncovered pixels show the
        // main page darkened by the sliding route scrim during entry and exit.
        expect(colors!.$1.r, inExclusiveRange(0.75, Colors.red.r));
        expect(colors.$1.r, greaterThan(colors.$1.g * 2));
        expect(colors.$1.r, greaterThan(colors.$1.b * 2));
        expect(colors.$2, Color(Colors.blue.toARGB32()));
      }

      unawaited(navigation.open('slide', (_) => route));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 75));
      await expectMainBehindSlide();
      await _settle(tester);
      navigation.navigatorKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await expectMainBehindSlide();
      await _settle(tester);
      expect(navigation.isOpen, isFalse);
    },
    variant: kAndroidPlatform,
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final split in [false, true]) {
      testWidgets(
        'landscape playback details cover the window from every entry (split=$split) on $platform',
        (tester) async {
          final navigation = await _pumpApp(tester, withSession: true);
          if (split) {
            await _open(tester, navigation, 'A');
            await tester.enterText(_input, 'retained detail input');
          }
          // The runtime fixture wraps this app in its own MaterialApp.
          final root = Navigator.of(
            navigation.rootNavigatorKey.currentContext!,
            rootNavigator: true,
          );
          final content = navigation.contentNavigatorKey.currentState!;
          final barCarousel = tester.widget<ActiveSessionCarousel>(
            find.descendant(
              of: find.byKey(const ValueKey('main_content_region')),
              matching: find.byType(ActiveSessionCarousel),
            ),
          );
          final region = tester.getRect(find.byKey(const ValueKey('main_content_region')));
          final bar = tester.getRect(find.byWidget(barCarousel));
          expect(bar.bottomLeft, region.bottomLeft);
          expect(bar.bottomRight, region.bottomRight);
          expect(bar.height, platform == TargetPlatform.windows ? 60 : 68);
          Future<void> expectFullscreenAndClose() async {
            await _settle(tester);
            final detail = find.byType(SessionDetailPage);
            expect(detail, findsOneWidget);
            expect(Navigator.of(tester.element(detail)), same(root));
            expect(tester.getRect(detail), Offset.zero & const Size(1280, 800));
            expect(find.byType(DesktopMainNavigation).hitTestable(), findsNothing);
            root.pop();
            if (platform == TargetPlatform.android) {
              // Keep the simulated display landscape for the next entry.
              // The route should still close if Android never rotates it.
              expect(detail, findsOneWidget);
              await tester.pump(const Duration(milliseconds: 550));
            }
            await _settle(tester);
            expect(detail, findsNothing);
            if (split) {
              expect(navigation.isOpen, isTrue);
              expect(tester.widget<TextField>(_input).controller!.text, 'retained detail input');
            }
          }

          await tester.tap(find.byKey(const ValueKey('active_session_cover_pane_session')));
          await expectFullscreenAndClose();

          final rail = _rail(tester);
          await tester.tap(find.byWidget(rail.destinations[1].label));
          await _settle(tester);
          final row = find.byType(SessionListCard);
          tester.widget<SessionListCard>(row).onOpen(tester.element(row));
          await expectFullscreenAndClose();
          expect(content.canPop(), isFalse);

          unawaited(
            content.push<void>(
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  key: const ValueKey('content_carousel_page'),
                  body: Center(
                    child: SizedBox(
                      width: 300,
                      height: kActiveSessionCarouselDockHeight,
                      child: ActiveSessionCarousel(
                        sessions: barCarousel.sessions,
                        i18n: barCarousel.i18n,
                        presentation:
                            ActiveSessionCarouselPresentation.embedded,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await _settle(tester);
          await tester.tap(
            find
                .descendant(
                  of: find.byKey(const ValueKey('content_carousel_page')),
                  matching: find.byKey(const ValueKey('active_session_ink_pane_session_expanded')),
                ).hitTestable(),
          );
          await expectFullscreenAndClose();
          expect(content.canPop(), isTrue);
          expect(find.byKey(const ValueKey('content_carousel_page')), findsOneWidget);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    for (final split in [false, true]) {
      testWidgets(
        'secondary pages stay in content and reset on tab switch (split=$split) on $platform',
        (tester) async {
          final navigation = await _pumpApp(tester, withNavigationLock: true);
          final mainStack = tester.widget<AppFadeThroughIndexedStack>(
            find.byKey(const ValueKey<String>('main_page_stack')),
          );
          expect(
            mainStack.duration,
            Duration(milliseconds: platform == TargetPlatform.android ? 280 : 160),
          );
          if (split) await _open(tester, navigation, 'A');
          final mainRect = tester.getRect(_main);
          final content = navigation.contentNavigatorKey.currentState!;
          var completed = false;
          unawaited(
            content
                .push<void>(
                  MaterialPageRoute<void>(
                    builder: (context) => Scaffold(
                      key: const ValueKey('secondary_content_page'),
                      appBar: AppBar(title: const Text('Secondary content')),
                      body: TextButton(
                        onPressed: () => Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) => const Scaffold(body: Text('Secondary child')),
                          ),
                        ),
                        child: const Text('Open content child'),
                      ),
                    ),
                  ),
                ).then((_) => completed = true),
          );
          await _settle(tester);
          expect(tester.getRect(find.byKey(const ValueKey('secondary_content_page'))), mainRect);
          expect(navigation.rootNavigatorKey.currentState!.canPop(), isFalse);
          expect(find.byType(DesktopMainNavigation).hitTestable(), findsOneWidget);
          expect(navigation.isContentOpen, isTrue);
          expect(navigation.canOpenInPane(tester.element(find.text('Secondary content'))), isTrue);
          await tester.tap(find.text('Open content child'));
          await _settle(tester);
          await _platformBack(tester, platform);
          await _settle(tester);
          // Back pops the focused left content stack before the unfocused detail pane.
          if (split) {
            expect(navigation.isOpen, isTrue);
            expect(find.text('Secondary child'), findsNothing);
            expect(find.text('Work A'), findsOneWidget);
            Focus.of(tester.element(find.text('Open child'))).requestFocus();
            await _settle(tester);
            await _platformBack(tester, platform);
            await _settle(tester);
            expect(navigation.isOpen, isFalse);
          }
          expect(find.text('Secondary child'), findsNothing);
          await tester.tap(find.text('Open content child'));
          await _settle(tester);
          if (split) await _open(tester, navigation, 'A');
          final rail = _rail(tester);
          await tester.tap(find.byWidget(rail.destinations[1].label));
          await _settle(tester);
          expect(completed, isTrue);
          expect(navigation.isContentOpen, isFalse);
          expect(find.text('Secondary content'), findsNothing);
          expect(find.text('Secondary child'), findsNothing);
          if (split) expect(find.text('Work A'), findsOneWidget);
          final nextRail = _rail(tester);
          await tester.tap(find.byWidget(nextRail.destinations[0].label));
          await _settle(tester);
          expect(navigation.isContentOpen, isFalse);
          expect(find.byKey(const ValueKey('library_search_button')), findsOneWidget);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    testWidgets(
      'both library headers retain refresh actions in narrow split panes on $platform',
      (tester) async {
        final navigation = await _pumpApp(tester, showAsmrOne: true);
        await _open(tester, navigation, 'A');
        expect(tester.getSize(_main).width, lessThan(tester.getSize(_main).height));
        final library = find.byKey(const ValueKey('library_refresh_button'));
        expect(library, findsOneWidget);
        expect(tester.getRect(_main).contains(tester.getCenter(library)), isTrue);
        final librarySearch = find.byKey(const ValueKey<String>('library_search_button'));
        expect(librarySearch, findsOneWidget);
        expect(tester.getCenter(library).dx, lessThan(tester.getCenter(librarySearch).dx));
        final rail = _rail(tester);
        await tester.tap(find.byWidget(rail.destinations[0].label));
        await _settle(tester);
        final asmr = find.byKey(const ValueKey('asmr_refresh_button'));
        expect(asmr, findsOneWidget);
        expect(tester.getRect(_main).contains(tester.getCenter(asmr)), isTrue);
        final asmrSearch = find.byKey(const ValueKey<String>('asmr_search_button'));
        expect(asmrSearch, findsOneWidget);
        expect(tester.getCenter(asmr).dx, lessThan(tester.getCenter(asmrSearch).dx));
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'library search stays beside the menu and opens details in the right pane on $platform',
      (tester) async {
        final navigation = await _pumpApp(tester, withNavigationLock: true);
        await tester.tap(find.byKey(const ValueKey('library_search_button')));
        await _settle(tester, withAsync: true);
        final search = find.byKey(const ValueKey('app_search_close'));
        expect(search, findsOneWidget);
        final searchContext = tester.element(search);
        expect(Navigator.of(searchContext), same(navigation.contentNavigatorKey.currentState));
        expect(navigation.canOpenInPane(searchContext), isTrue);
        expect(navigation.rootNavigatorKey.currentState!.canPop(), isFalse);
        await _open(tester, navigation, 'A');
        expect(search, findsOneWidget);
        expect(tester.getRect(_main).contains(tester.getCenter(search)), isTrue);
        expect(find.text('Work A'), findsOneWidget);
        navigation.navigatorKey.currentState!.pop();
        await _settle(tester);
        await tester.tap(search);
        await _settle(tester);
        expect(navigation.isContentOpen, isFalse);
      },
      variant: TargetPlatformVariant({platform}),
    );

    for (final asmr in [false, true]) {
      testWidgets(
        'search results open visible details and return with input unlocked (asmr=$asmr) on $platform',
        (tester) async {
          final navigation = await _pumpApp(tester, withNavigationLock: true);
          final root = navigation.rootNavigatorKey.currentState!;
          final controller = TextEditingController(text: 'Search work');
          final focus = FocusNode();
          addTearDown(controller.dispose);
          addTearDown(focus.dispose);
          final work = AsmrWork.fromJson(const {
            'id': 42,
            'title': 'Search work',
          });
          var finished = false;
          unawaited(
            root.push(
              buildAppPageRoute<void>(
                context: root.overlay!.context,
                duration: Duration.zero,
                child: Builder(
                  builder: (context) => AppSearchPageScaffold<int>(
                    controller: controller,
                    focusNode: focus,
                    hintText: 'Search',
                    categories: const [
                      AppSearchCategory(value: 0, label: 'All'),
                    ],
                    selectedCategory: 0,
                    onCategorySelected: (_) {},
                    onChanged: (_) {},
                    onSubmitted: (_) {},
                    onCloseOrClear: () => root.pop(),
                    body: Center(
                      child: TextButton(
                        onPressed: () => unawaited(
                          (asmr
                                  ? showAsmrWorkDetailSheet(context, work)
                                  : showAudioDetailSheet(
                                      context,
                                      AudioDetailTarget.libraryRootFolder('/library/search-work'),
                                    )).then((_) => finished = true),
                        ),
                        child: const Text('Open search result'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await _settle(tester);
          await tester.tap(find.text('Open search result'));
          await _finishRouteAnimation(tester);

          expect(UiInteractionCoordinator.instance.navigationAllowed.value, isTrue);
          final detail = find.byType(WorkDetailPage);
          expect(detail, findsOneWidget);
          expect(navigation.isOpen, isFalse);
          expect(finished, isFalse);
          expect(Navigator.of(tester.element(detail)), same(root));
          root.pop();
          await _settle(tester);
          expect(finished, isTrue);
          expect(find.byType(AppSearchPageScaffold<int>), findsOneWidget);
          expect(controller.text, 'Search work');
          expect(UiInteractionCoordinator.instance.navigationAllowed.value, isTrue);
          await tester.tap(find.byKey(const ValueKey('app_search_close')));
          await _settle(tester);
          expect(root.canPop(), isFalse);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    for (final remote in [false, true]) {
      testWidgets(
        'landscape playback opens work in the main right pane on $platform, remote=$remote',
        (tester) async {
          tester.view.display.devicePixelRatio = 1;
          tester.view.display.size = const Size(1280, 800);
          addTearDown(tester.view.display.reset);
          final track =
              testMusicTrack(
                name: 'Pane work track',
                path: remote
                    ? 'https://audio.test/pane.mp3'
                    : '/library/pane/track.mp3',
                groupKey: '/library/pane',
                groupTitle: 'Pane work',
              ).copyWith(
                remoteMetadataKind: remote
                    ? MusicTrack.remoteMetadataKindAsmrOne
                    : null,
                remoteMetadata: remote
                    ? {'id': 42, 'title': 'Online pane work'}
                    : null,
              );
          final navigation = await _pumpApp(tester, withSession: true, playbackTrack: track);
          await _open(tester, navigation, 'Previous work');
          final content = navigation.contentNavigatorKey.currentState!;
          unawaited(
            content.push(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('Previous content')),
              ),
            ),
          );
          await _settle(tester);
          final root = navigation.rootNavigatorKey.currentState!;
          unawaited(root.push(buildSessionDetailRoute(sessionId: 'pane_session')));
          await _settle(tester, withAsync: true);
          expect(find.byType(SessionDetailPage), findsOneWidget);

          await tester.tap(find.byKey(const ValueKey('session_work_detail_button')));
          await tester.pump();
          expect(find.byType(WorkDetailPage), findsNothing);
          await _finishRouteAnimation(tester);
          await _settle(tester, withAsync: true);

          final work = find.byType(WorkDetailPage);
          expect(work, findsOneWidget);
          expect(find.byType(SessionDetailPage, skipOffstage: false), findsNothing);
          expect(root.canPop(), isFalse);
          expect(navigation.rootNavigatorKey.currentState!.canPop(), isFalse);
          expect(content.canPop(), isFalse);
          expect(navigation.isOpen, isTrue);
          expect(
            ModalRoute.of(tester.element(work))!.navigator,
            same(navigation.navigatorKey.currentState),
          );
          expect(find.ancestor(of: work, matching: _pane), findsOneWidget);
          expect(tester.getRect(work).left, greaterThan(640));
          expect(tester.widget<WorkDetailPage>(work).remoteWork != null, remote);

          navigation.navigatorKey.currentState!.pop();
          await _settle(tester, withAsync: true);
          expect(navigation.isOpen, isFalse);
          expect(find.byType(SessionDetailPage, skipOffstage: false), findsNothing);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    testWidgets(
      'local and ASMR public entrypoints share the detail pane on $platform',
      (tester) async {
        final navigation = await _pumpApp(tester);
        final context = tester.element(find.byType(MainScreen));
        final target = AudioDetailTarget.libraryRootFolder('/library/entry');
        var localFinished = false;
        unawaited(showAudioDetailSheet(context, target).then((_) => localFinished = true));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 75));
        final header = find.byKey(const ValueKey('work_detail_page_header'));
        double headerOpacity() => tester
            .widget<FadeTransition>(
              find
                  .descendant(
                    of: header,
                    matching: find.byWidgetPredicate((widget) => widget is FadeTransition),
                  ).first,
            ).opacity.value;
        expect(headerOpacity(), inExclusiveRange(0, 1));
        await _finishRouteAnimation(tester);
        final local = tester.widget<WorkDetailPage>(find.byType(WorkDetailPage));
        expect(local.localTarget, target);
        expect(navigation.rootNavigatorKey.currentState!.canPop(), isFalse);
        final splitAvailable = platform == TargetPlatform.windows
            ? 1055.0
            : 1019.0;
        expect(tester.getSize(_pane).width, closeTo(splitAvailable * 3 / 8, 0.01));
        final localState = tester.state(find.byType(WorkDetailPage));
        unawaited(showAudioDetailSheet(context, target));
        await _finishRouteAnimation(tester);
        expect(tester.state(find.byType(WorkDetailPage)), same(localState));
        final work = AsmrWork.fromJson(const {
          'id': 42,
          'title': 'Online entry',
        });
        var asmrFinished = false;
        unawaited(showAsmrWorkDetailSheet(context, work).then((_) => asmrFinished = true));
        await _finishRouteAnimation(tester);
        expect(localFinished, isTrue);
        expect(
          tester.widget<WorkDetailPage>(find.byType(WorkDetailPage)).remoteWork?.title,
          work.title,
        );
        final asmrState = tester.state(find.byType(WorkDetailPage));
        expect(headerOpacity(), 1);
        unawaited(showAsmrWorkDetailSheet(context, work.copyWith(isFavorite: true)));
        await _finishRouteAnimation(tester);
        expect(tester.state(find.byType(WorkDetailPage)), same(asmrState));
        expect(asmrFinished, isFalse);
        navigation.navigatorKey.currentState!.pop();
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 75));
        expect(headerOpacity(), inExclusiveRange(0, 1));
        await _settle(tester);
        expect(asmrFinished, isTrue);
        expect(navigation.isOpen, isFalse);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'main stays interactive beside 5:3 detail panes on $platform',
      (tester) async {
        final surface = GlobalKey();
        final navigation = await _pumpApp(
          tester,
          home: RepaintBoundary(key: surface, child: const MainScreen()),
          theme: platform == TargetPlatform.windows ? ThemeData.dark() : null,
        );
        final contentWidth = platform == TargetPlatform.windows
            ? 1056.0
            : 1020.0;
        final splitAvailable = contentWidth - 1;
        expect(tester.getSize(_main).width, contentWidth);
        await _open(tester, navigation, 'A');
        expect(tester.getSize(_main).width, closeTo(splitAvailable * 5 / 8, 0.01));
        expect(tester.getSize(_pane).width, closeTo(splitAvailable * 3 / 8, 0.01));
        expect(tester.getRect(_main).right + 1, closeTo(tester.getRect(_pane).left, 0.01));
        final corners = <Offset>[];
        final edges = <Offset>[];
        for (final page in [_main, _pane]) {
          final rect = tester.getRect(page).shift(-tester.getTopLeft(find.byKey(surface)));
          corners.addAll([
            rect.topLeft + const Offset(2, 2),
            rect.topRight + const Offset(-2, 2),
            rect.bottomLeft + const Offset(2, -2),
            rect.bottomRight + const Offset(-2, -2),
          ]);
          edges.addAll([
            rect.topCenter + const Offset(0, 0.5),
            rect.bottomCenter - const Offset(0, 0.5),
          ]);
        }
        final mainRect = tester.getRect(_main);
        final paneRect = tester.getRect(_pane);
        final captureOrigin = tester.getTopLeft(find.byKey(surface));
        final sidebar = tester.getRect(find.byType(DesktopMainNavigation));
        corners.addAll([
          mainRect.topRight + const Offset(0.5, 2) - captureOrigin,
          mainRect.bottomRight + const Offset(0.5, -2) - captureOrigin,
        ]);
        final y = mainRect.bottom - 80;
        final outerEdges = [
          Offset(mainRect.left + 0.5, y),
          Offset(paneRect.right - 0.5, y),
        ];
        final dividerPixels = [
          for (var delta = -1; delta <= 2; delta++)
            Offset(mainRect.right.floor() + delta + 0.5, y),
        ];
        final cornerColors = await tester.runAsync(() async {
          final image = await tester.renderObject<RenderRepaintBoundary>(find.byKey(surface))
              .toImage();
          final bytes = (await image.toByteData())!;
          final colors = [
                ...corners,
                ...edges,
                ...outerEdges,
                ...dividerPixels,
                sidebar.topLeft + const Offset(2, 2) - captureOrigin,
              ].map((point) {
                final offset = (point.dy.floor() * image.width + point.dx.floor()) * 4;
                return Color.fromARGB(
                  bytes.getUint8(offset + 3),
                  bytes.getUint8(offset),
                  bytes.getUint8(offset + 1),
                  bytes.getUint8(offset + 2),
                );
              }).toList();
          image.dispose();
          return colors;
        });
        final cornerBackground = cornerColors!.removeLast();
        final scheme = Theme.of(tester.element(_main)).colorScheme;
        final paneCorners = cornerColors.take(corners.length - 2);
        final dividerEnds = cornerColors.skip(corners.length - 2).take(2);
        final isWindows = platform == TargetPlatform.windows;
        final outline = isWindows
            ? Color.alphaBlend(
                appOverlayBorderColor(scheme, AppDesignTokens.of(tester.element(_main))),
                scheme.surface,
              )
            : scheme.outlineVariant;
        expect(paneCorners.first, cornerBackground);
        expect(paneCorners.skip(1), everyElement(isWindows ? scheme.surface : cornerBackground));
        if (isWindows) {
          expect(
            dividerEnds.map(
              (color) => (color.r - scheme.surface.r) /
                  (outline.r - scheme.surface.r),
            ),
            everyElement(greaterThan(0.65)),
          );
        } else {
          expect(dividerEnds, everyElement(cornerBackground));
        }
        final horizontalEdges = cornerColors.skip(corners.length).take(edges.length).toList();
        for (var index = 0; index < horizontalEdges.length; index++) {
          // Windows joins the title bar without a top stroke. Android keeps
          // both strokes, blended across rows at a fractional vertical origin.
          if (isWindows && index.isEven) {
            expect(horizontalEdges[index], scheme.surface);
          } else if (isWindows) {
            expect(horizontalEdges[index], isSameColorAs(outline, threshold: 2 / 255));
          } else {
            expect(
              (cornerBackground.r - horizontalEdges[index].r) /
                  (cornerBackground.r - scheme.outlineVariant.r),
              greaterThan(0.65),
            );
          }
        }
        final outerEdgeColors = cornerColors.skip(corners.length + edges.length)
            .take(outerEdges.length).toList();
        // The Windows navigation side also joins without an outline.
        expect(outerEdgeColors.first, isWindows ? scheme.surface : scheme.outlineVariant);
        expect(outerEdgeColors.last, isSameColorAs(outline, threshold: 2 / 255));
        final dividerColors = cornerColors.skip(corners.length + edges.length + outerEdges.length)
            .toList();
        expect(dividerColors.first, scheme.surface);
        expect(dividerColors.last, scheme.surface);
        if (isWindows) {
          // The snapped stroke covers one physical pixel over the navigation background.
          final stroke = Color.alphaBlend(
            appOverlayBorderColor(scheme, AppDesignTokens.of(tester.element(_main))),
            landscapeNavigationBackground(scheme),
          );
          expect(dividerColors.sublist(1, 3), unorderedEquals([
            isSameColorAs(scheme.surface, threshold: 2 / 255),
            isSameColorAs(stroke, threshold: 2 / 255),
          ]));
        } else {
          final coverage = dividerColors.skip(1).take(2).fold<double>(
            0,
            (total, color) => total + (color.r - scheme.surface.r) /
                (scheme.outlineVariant.r - scheme.surface.r),
          );
          expect(coverage, closeTo(1, 0.1));
        }
        final sidebarWidth = tester.getSize(find.byType(DesktopMainNavigation)).width;
        final detailState = tester.state(find.byType(_Detail));
        void expectRouteMetrics({double? expectedSidebarWidth}) {
          expect(
            MediaQuery.sizeOf(navigation.contentNavigatorKey.currentState!.overlay!.context).width,
            closeTo(tester.getSize(_main).width, 0.01),
          );
          expect(
            MediaQuery.sizeOf(tester.element(find.byType(_Detail))).width,
            closeTo(tester.getSize(_pane).width, 0.01),
          );
          expect(
            tester.getSize(find.byType(DesktopMainNavigation)).width,
            expectedSidebarWidth ?? sidebarWidth,
          );
        }

        expectRouteMetrics();
        final mainState = tester.state(find.byType(MainScreen));
        final rail = _rail(tester);
        await tester.tap(find.byWidget(rail.destinations[1].label));
        await _settle(tester);
        expect(_rail(tester).selectedIndex, 1);
        expect(tester.state(find.byType(MainScreen)), same(mainState));
        expect(find.text('Work A'), findsOneWidget);
        for (final size in [const Size(960, 600), const Size(1440, 900)]) {
          tester.view.physicalSize = size;
          await _settle(tester);
          final effectiveSidebar = size.width < 1120 ? 80.0 : sidebarWidth;
          final contentWidth = size.width - effectiveSidebar;
          expect(
            tester.getSize(_main).width,
            closeTo(WorkDetailPane.mainPaneWidthFor(contentWidth), 0.01),
          );
          expect(
            tester.getSize(_pane).width,
            closeTo(WorkDetailPane.detailPaneWidthFor(contentWidth), 0.01),
          );
          expect(tester.state(find.byType(_Detail)), same(detailState));
          expectRouteMetrics(expectedSidebarWidth: effectiveSidebar);
        }
        tester.view.physicalSize = const Size(1280, 800);
        await _settle(tester);
        await tester.tap(find.byTooltip('Back'));
        await _settle(tester);
        expect(navigation.isOpen, isFalse);
        expect(tester.getSize(_main).width, contentWidth);
        if (platform == TargetPlatform.windows) {
          tester.view.physicalSize = const Size(960, 600);
          await _settle(tester);
          await _open(tester, navigation, 'A');
          expect(
            tester
                .widget<DesktopMainNavigation>(find.byType(DesktopMainNavigation)).isMenuCollapsed,
            isTrue,
          );
          expect(
            tester.getSize(_main).width,
            closeTo(WorkDetailPane.mainPaneWidthFor(960 - 80), 0.01),
          );
          expect(
            tester.getSize(_pane).width,
            closeTo(WorkDetailPane.detailPaneWidthFor(960 - 80), 0.01),
          );
          expect(tester.getSize(_pane).width, greaterThanOrEqualTo(340));
        }
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'work detail divider resizes both panes within their limits on $platform',
      (tester) async {
        await _pumpApp(tester);
        final mainContext = tester.element(find.byType(MainScreen));
        final divider = find.byKey(const ValueKey('work_detail_divider'));
        final detailPage = find.byType(WorkDetailPage);
        expect(divider, findsNothing);
        unawaited(
          showAudioDetailSheet(mainContext, AudioDetailTarget.libraryRootFolder('/library/resize')),
        );
        await _finishRouteAnimation(tester);
        final detailState = tester.state(detailPage);
        final libraryState = tester.state(find.byType(LibraryTab));
        final pointerKind = platform == TargetPlatform.windows
            ? PointerDeviceKind.mouse
            : PointerDeviceKind.touch;

        void expectWidths(double available, double detailWidth) {
          expect(tester.getSize(_main).width, closeTo(available - detailWidth, 0.01));
          expect(tester.getSize(_pane).width, closeTo(detailWidth, 0.01));
          expect(tester.getRect(_pane).left - tester.getRect(_main).right, closeTo(1, 0.01));
          expect(tester.getCenter(divider).dx, closeTo(tester.getRect(_pane).left - 0.5, 0.01));
          expect(MediaQuery.sizeOf(tester.element(detailPage)).width, closeTo(detailWidth, 0.01));
          expect(tester.state(detailPage), same(detailState));
          expect(tester.state(find.byType(LibraryTab)), same(libraryState));
        }

        final splitAvailable = platform == TargetPlatform.windows
            ? 1055.0
            : 1019.0;
        expectWidths(splitAvailable, splitAvailable * 3 / 8);
        final gesture = await tester.startGesture(tester.getCenter(divider), kind: pointerKind);
        await gesture.moveBy(const Offset(-24, 0));
        await gesture.moveBy(const Offset(-16, 0));
        await tester.pump();
        expectWidths(splitAvailable, splitAvailable * 3 / 8 + 40);
        await gesture.moveBy(const Offset(420, 0));
        await gesture.up();
        await tester.pump();
        expectWidths(splitAvailable, splitAvailable * 0.30);

        await tester.drag(divider, const Offset(-500, 0), kind: pointerKind);
        await tester.pump();
        expectWidths(splitAvailable, splitAvailable * 0.55);

        tester.view.physicalSize = const Size(820, 390);
        await _finishRouteAnimation(tester);
        expectWidths(739, 739 - 360);
        if (platform == TargetPlatform.android) {
          tester.view.physicalSize = const Size(390, 820);
          await _finishRouteAnimation(tester);
          expect(divider, findsNothing);
          expect(tester.getSize(_pane).width, 390);
        }
        tester.view.physicalSize = const Size(1280, 800);
        await _finishRouteAnimation(tester);
        expectWidths(splitAvailable, splitAvailable * 0.55);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'bottom library reflow remains clickable after detail closes on $platform',
      (tester) async {
        final navigation = await _pumpApp(
          tester,
          libraryWorkCount: 40,
          withSession: true,
          withNavigationLock: true,
        );
        final list = find.descendant(
          of: _main,
          matching: find.byWidgetPredicate(
            (widget) => widget is ScrollView && widget.controller != null,
          ),
        );
        expect(list, findsOneWidget);
        final controller = tester.widget<ScrollView>(list).controller!;
        controller.jumpTo(controller.position.maxScrollExtent);
        await _settle(tester);
        final wideExtent = controller.position.maxScrollExtent;
        for (var cycle = 0; cycle < 2; cycle++) {
          unawaited(
            showAudioDetailSheet(
              tester.element(list),
              AudioDetailTarget.libraryRootFolder('/library/work-39'),
            ),
          );
          await _finishRouteAnimation(tester);
          expect(controller.position.maxScrollExtent, greaterThan(wideExtent));
          if (cycle == 1) {
            controller.jumpTo(controller.position.maxScrollExtent);
            await _finishRouteAnimation(tester);
          }
          await tester.tap(find.byKey(const ValueKey('work_detail_back_button')));
          await _settle(tester);
          expect(tester.takeException(), isNull);
          expect(navigation.isOpen, isFalse);
          expect(UiInteractionCoordinator.instance.navigationAllowed.value, isTrue);
          expect(controller.offset, lessThanOrEqualTo(controller.position.maxScrollExtent));
          expect(controller.position.maxScrollExtent, closeTo(wideExtent, 0.01));
        }
        final rail = _rail(tester);
        await tester.tap(find.byWidget(rail.destinations[1].label));
        await _settle(tester);
        expect(_rail(tester).selectedIndex, 1);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'main scroll position survives detail navigation and tab switches on $platform',
      (tester) async {
        // Stay below the 880px settings master-detail split so opening the
        // work detail pane keeps the same settings scroll layout mounted.
        final navigation = await _pumpApp(tester, size: const Size(1000, 480));
        Future<void> selectTab(int index) async {
          final rail = _rail(tester);
          await tester.tap(find.byWidget(rail.destinations[index].label));
          await _settle(tester);
        }

        final settingsIndex = _rail(tester).destinations.length -
            1;
        await selectTab(settingsIndex);
        final settings = find.byType(SettingsTab);
        final scroll = find
            .descendant(
              of: settings,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Scrollable &&
                    widget.axisDirection == AxisDirection.down,
              ),
            )
            .last;
        final settingsState = tester.state(settings);
        final scrollState = tester.state<ScrollableState>(scroll);
        await tester.drag(scroll, const Offset(0, -160));
        await _settle(tester);
        final pixels = scrollState.position.pixels;
        expect(pixels, greaterThan(0));

        final builds = <Type, int>{};
        final previousRebuildCallback = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previousRebuildCallback?.call(element, builtOnce);
          final type = element.widget.runtimeType;
          if (type == MainScreen || type == SettingsTab || type == _Detail) {
            builds.update(type, (count) => count + 1, ifAbsent: () => 1);
          }
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previousRebuildCallback);

        final interaction = UiInteractionCoordinator.instance;
        const commitKey = 'navigation-test-structural-update';
        addTearDown(() => interaction.cancelCommit(commitKey));

        void expectPreserved() {
          expect(tester.state(settings), same(settingsState));
          expect(tester.state<ScrollableState>(scroll), same(scrollState));
          expect(scrollState.position.pixels, closeTo(pixels, 0.01));
        }

        await _open(tester, navigation, 'A');
        expectPreserved();
        await _open(tester, navigation, 'B');
        expectPreserved();
        navigation.navigatorKey.currentState!.pop();
        await _settle(tester);
        expectPreserved();
        await selectTab(0);
        await selectTab(settingsIndex);
        expectPreserved();

        var backgroundCommits = 0;
        final rail = _rail(tester);
        await tester.tap(find.byWidget(rail.destinations.first.label));
        interaction.scheduleCommit(
          key: commitKey,
          structural: true,
          commit: () => backgroundCommits++,
        );
        await tester.pump();
        expect(backgroundCommits, 0);
        final settingsBuilds = builds[SettingsTab] ?? 0;
        for (var frame = 0; frame < 3; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(backgroundCommits, 0);
        expect(builds[SettingsTab] ?? 0, settingsBuilds);
        await _settle(tester);
        expect(backgroundCommits, 1);
        expect(builds[_Detail], greaterThanOrEqualTo(2));
        debugPrint('NAVIGATION_BUILD_COUNTS $platform $builds');
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'same work retains edits and another work discards them on $platform',
      (tester) async {
        final navigation = await _pumpApp(tester);
        await _open(tester, navigation, 'A');
        await tester.enterText(_input, 'unsaved');
        final detailState = tester.state(find.byType(_Detail));
        await _open(tester, navigation, 'A');
        expect(tester.state(find.byType(_Detail)), same(detailState));
        expect(tester.widget<TextField>(_input).controller!.text, 'unsaved');
        await tester.tap(find.text('Open child'));
        await _settle(tester);
        await tester.enterText(find.byKey(const ValueKey('child_input')), 'discard');
        await _open(tester, navigation, 'B');
        expect(find.text('Work A'), findsNothing);
        expect(find.text('Edit work'), findsNothing);
        expect(tester.widget<TextField>(_input).controller!.text, isEmpty);
        expect(find.byType(AlertDialog), findsNothing);
        navigation.navigatorKey.currentState!.pop();
        await _settle(tester);
        expect(navigation.isOpen, isFalse);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'child result returns to detail and main routes are cleared on $platform',
      (tester) async {
        final navigation = await _pumpApp(tester);
        final root = navigation.rootNavigatorKey.currentState!;
        unawaited(
          root.push(
            MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Playback detail'))),
          ),
        );
        await _settle(tester);
        await _open(tester, navigation, 'A', returnToMain: true);
        expect(root.canPop(), isFalse);
        expect(find.text('Playback detail'), findsNothing);
        await tester.tap(find.text('Open child'));
        await _settle(tester);
        await tester.tap(find.text('Save child'));
        await _settle(tester);
        expect(find.text('Result saved'), findsOneWidget);
        expect(root.canPop(), isFalse);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'system back closes dialog, root route, child, then detail on $platform',
      (tester) async {
        final navigation = await _pumpApp(tester);
        await _open(tester, navigation, 'A');
        await tester.tap(find.text('Open child'));
        await _settle(tester);
        final root = navigation.rootNavigatorKey.currentState!;
        unawaited(
          root.push(
            MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Root page'))),
          ),
        );
        await _settle(tester);
        unawaited(
          showDialog<void>(
            context: root.overlay!.context,
            builder: (_) => const AlertDialog(title: Text('Dialog')),
          ),
        );
        await _settle(tester);
        Future<void> back() async {
          await _platformBack(tester, platform);
          await _settle(tester);
        }

        await back();
        expect(find.text('Dialog'), findsNothing);
        expect(find.text('Root page'), findsOneWidget);
        await back();
        expect(find.text('Root page'), findsNothing);
        expect(find.text('Edit work'), findsOneWidget);
        await back();
        expect(find.text('Edit work'), findsNothing);
        expect(find.text('Work A'), findsOneWidget);
        await back();
        expect(navigation.isOpen, isFalse);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets(
    'renaming the current work retains its page and unsaved child input',
    (tester) async {
      final navigation = await _pumpApp(tester);
      await _open(tester, navigation, 'old-path');
      final detailState = tester.state(find.byType(_Detail));
      await tester.tap(find.text('Open child'));
      await _settle(tester);
      await tester.enterText(find.byKey(const ValueKey('child_input')), 'editing');
      navigation.updateIdentity('old-path', 'renamed-path');
      await _open(tester, navigation, 'renamed-path');
      expect(find.text('Edit work'), findsOneWidget);
      expect(find.text('editing'), findsOneWidget);
      expect(tester.state(find.byType(_Detail, skipOffstage: false)), same(detailState));
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'narrow landscape temporarily collapses sidebar without saving preference',
    (tester) async {
      final navigation = await _pumpApp(tester, size: const Size(850, 480));
      expect(
        tester.widget<DesktopMainNavigation>(find.byType(DesktopMainNavigation)).isMenuCollapsed,
        isFalse,
      );
      await _open(tester, navigation, 'A');
      expect(
        tester.widget<DesktopMainNavigation>(find.byType(DesktopMainNavigation)).isMenuCollapsed,
        isTrue,
      );
      expect(tester.getSize(_main).width, closeTo(WorkDetailPane.mainPaneWidthFor(850 - 80), 0.01));
      expect(
        tester.getSize(_pane).width,
        closeTo(WorkDetailPane.detailPaneWidthFor(850 - 80), 0.01),
      );
      expect((await SharedPreferences.getInstance()).getBool('desktop_menu_collapsed'), isNull);
      tester.view.physicalSize = const Size(1280, 800);
      await _settle(tester);
      expect(
        tester.widget<DesktopMainNavigation>(find.byType(DesktopMainNavigation)).isMenuCollapsed,
        isFalse,
      );
      expect(tester.getSize(_pane).width, closeTo(1019 * 3 / 8, 0.01));
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'automatic sidebar collapse keeps usable panes while opening and closing',
    (tester) async {
      final navigation = await _pumpApp(tester, size: const Size(850, 480));
      Future<void> expectUsableFrames() async {
        for (final elapsed in [
          Duration.zero,
          const Duration(milliseconds: 100),
        ]) {
          await tester.pump(elapsed);
          expect(
            tester.getSize(_main).width + tester.getSize(_pane).width + 1,
            closeTo(850 - 80, 0.01),
          );
          expect(tester.getRect(_pane).left - tester.getRect(_main).right, closeTo(1, 0.01));
        }
      }

      unawaited(
        navigation.open(
          'A',
          (_) => MaterialPageRoute<void>(
            settings: const RouteSettings(name: workDetailRouteName),
            builder: (_) => const _Detail(identity: 'A'),
          ),
        ),
      );
      await expectUsableFrames();
      await _settle(tester);
      expect(tester.getSize(_main).width, closeTo(WorkDetailPane.mainPaneWidthFor(850 - 80), 0.01));
      navigation.navigatorKey.currentState!.pop();
      await expectUsableFrames();
      await _settle(tester);
      expect(navigation.isOpen, isFalse);
      expect(tester.getSize(_main).width, 590);
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'portrait to landscape keeps 5:3 panes during sidebar animation',
    (tester) async {
      final navigation = await _pumpApp(tester, size: const Size(390, 820));
      await _open(tester, navigation, 'A');
      tester.view.physicalSize = const Size(820, 390);
      final frames = <(double, double, double)>[];
      for (final elapsed in [
        Duration.zero,
        const Duration(milliseconds: 100),
      ]) {
        await tester.pump(elapsed);
        frames.add((
          tester.getSize(_main).width,
          tester.getSize(_pane).width,
          tester.getRect(_pane).left - tester.getRect(_main).right,
        ));
      }
      await _settle(tester);
      expect(
        frames.map((frame) => [frame.$1 + frame.$2 + frame.$3, frame.$3]),
        [
          [closeTo(820 - 80, 0.01), closeTo(1, 0.01)],
          [closeTo(820 - 80, 0.01), closeTo(1, 0.01)],
        ],
        reason: 'Frames (main width, detail width, divider gap): $frames',
      );
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'settled detail pauses the retained library only while it covers the pane',
    (tester) async {
      final navigation = await _pumpApp(tester, size: const Size(390, 820));
      final library = find.byType(LibraryTab, skipOffstage: false);
      final libraryState = tester.state(library);
      bool libraryEnabled() => TickerMode.getValuesNotifier(tester.element(library)).value.enabled;
      expect(libraryEnabled(), isTrue);

      unawaited(
        navigation.open(
          'cover',
          (_) => MaterialPageRoute<void>(builder: (_) => const _Detail(identity: 'cover')),
        ),
      );
      await tester.pump();
      expect(libraryEnabled(), isTrue);
      await _settle(tester);
      expect(libraryEnabled(), isFalse);
      expect(tester.state(library), same(libraryState));

      tester.view.physicalSize = const Size(820, 390);
      await _settle(tester);
      expect(libraryEnabled(), isTrue);
      expect(tester.state(library), same(libraryState));

      tester.view.physicalSize = const Size(390, 820);
      await _settle(tester);
      expect(libraryEnabled(), isFalse);

      navigation.navigatorKey.currentState!.pop();
      await tester.pump();
      expect(navigation.isOpen, isTrue);
      expect(libraryEnabled(), isTrue);
      await _settle(tester);
      expect(navigation.isOpen, isFalse);
      expect(tester.state(library), same(libraryState));
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'rotation without playback preserves the nested editing page',
    (tester) async {
      final navigation = await _pumpApp(tester, size: const Size(390, 820));
      await _open(tester, navigation, 'A');
      void expectPageCorners(BorderRadius radius) {
        for (final key in ['main_content_clip', 'work_detail_pane_clip']) {
          final clip = find.byKey(ValueKey(key));
          expect(tester.widget<ClipRRect>(clip).borderRadius, radius);
        }
        expect(
          find.byKey(const ValueKey('content_pane_outline')),
          radius == BorderRadius.zero ? findsNothing : findsOneWidget,
        );
      }

      expectPageCorners(BorderRadius.zero);
      await tester.tap(find.text('Open child'));
      await _settle(tester);
      await tester.enterText(find.byKey(const ValueKey('child_input')), 'edit');
      await _settle(tester);
      final state = tester.state(find.byType(EditableText));
      tester.view.physicalSize = const Size(820, 390);
      await _settle(tester);
      expect(tester.state(find.byType(EditableText)), same(state));
      expect(find.text('edit'), findsOneWidget);
      expectPageCorners(const BorderRadius.all(Radius.circular(16)));
      tester.view.physicalSize = const Size(390, 820);
      await _settle(tester);
      expectPageCorners(BorderRadius.zero);
      expect(tester.state(find.byType(EditableText)), same(state));
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'portrait rotation preserves child input and changes dock ownership',
    (tester) async {
      final navigation = await _pumpApp(tester, size: const Size(390, 820), withSession: true);
      await _open(tester, navigation, 'A');
      expect(tester.getSize(_pane).width, 390);
      expect(find.byKey(const ValueKey('routed_playback_dock')), findsOneWidget);
      await tester.tap(find.text('Open child'));
      await _settle(tester);
      final input = find.byKey(const ValueKey('child_input'));
      await tester.enterText(input, 'rotation edit');
      await _settle(tester);
      final state = tester.state(find.byType(EditableText));
      tester.view.physicalSize = const Size(820, 390);
      await _settle(tester);
      expect(tester.state(find.byType(EditableText)), same(state));
      expect(find.text('rotation edit'), findsOneWidget);
      expect(tester.getSize(_main).width, closeTo(WorkDetailPane.mainPaneWidthFor(820 - 80), 0.01));
      expect(
        tester.getSize(_pane).width,
        closeTo(WorkDetailPane.detailPaneWidthFor(820 - 80), 0.01),
      );
      expect(find.byKey(const ValueKey('routed_playback_dock')), findsNothing);
      expect(find.byType(ActiveSessionCarousel), findsOneWidget);
      tester.view.physicalSize = const Size(390, 820);
      await _settle(tester);
      expect(tester.state(find.byType(EditableText)), same(state));
      expect(find.text('rotation edit'), findsOneWidget);
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'Windows Esc pops the focused content pane before the detail pane in split mode',
    (tester) async {
      final navigation = await _pumpApp(tester);
      await _open(tester, navigation, 'A');
      final content = navigation.contentNavigatorKey.currentState!;
      unawaited(
        content.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: TextButton(
                key: const ValueKey('content_focus_button'),
                autofocus: true,
                onPressed: () {},
                child: const Text('Content action'),
              ),
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(navigation.isOpen, isTrue);
      expect(navigation.isContentOpen, isTrue);

      Focus.of(tester.element(find.text('Content action'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(navigation.isContentOpen, isFalse);
      expect(navigation.isOpen, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(navigation.isOpen, isFalse);
    },
    variant: kWindowsPlatform,
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      '${platform.name} sidebar toggle keeps split panes and outline synchronized',
      (tester) async {
        final navigation = await _pumpApp(tester);
        await _open(tester, navigation, 'A');
        final sidebar = find.byType(DesktopMainNavigation);
        final outlineFinder = find.byKey(const ValueKey('content_pane_outline'));

        Future<void> expectAlignedFrame() async {
          final sidebarRect = tester.getRect(sidebar);
          final mainRect = tester.getRect(_main);
          final paneRect = tester.getRect(_pane);
          expect(mainRect.left, closeTo(sidebarRect.right, 0.01));
          expect(paneRect.left - mainRect.right, closeTo(1, 0.01));
          expect(paneRect.right, closeTo(1280, 0.01));
          if (platform == TargetPlatform.android) {
            final outline = tester.widget<CustomPaint>(outlineFinder);
            final size = tester.getSize(outlineFinder);
            final alpha = (await tester.runAsync(() async {
              final recorder = ui.PictureRecorder();
              outline.painter!.paint(Canvas(recorder), size);
              final picture = recorder.endRecording();
              final image = await picture.toImage(size.width.round(), size.height.round());
              try {
                final bytes = (await image.toByteData())!;
                final y = (size.height / 2).floor();
                final x = sidebarRect.right.floor().clamp(0, image.width - 1);
                return bytes.getUint8((y * image.width + x) * 4 + 3);
              } finally {
                image.dispose();
                picture.dispose();
              }
            }))!;
            expect(alpha, greaterThan(0));
          }
        }

        await expectAlignedFrame();
        for (final icon in [Icons.menu_open_rounded, Icons.menu_rounded]) {
          final collapsing = icon == Icons.menu_open_rounded;
          await tester.tap(find.byIcon(icon));
          await tester.pump();
          var previousMainWidth = tester.getSize(_main).width;
          await expectAlignedFrame();
          for (var frame = 0; frame < 5; frame++) {
            await tester.pump(const Duration(milliseconds: 25));
            await expectAlignedFrame();
            final mainWidth = tester.getSize(_main).width;
            expect(
              mainWidth,
              collapsing
                  ? greaterThan(previousMainWidth)
                  : lessThan(previousMainWidth),
            );
            previousMainWidth = mainWidth;
          }
          await _settle(tester);
          await expectAlignedFrame();
        }
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets(
    'Windows Ctrl+1..5 and Ctrl+Tab ignore editable focus, active menus, and popup routes',
    (tester) async {
      final navigation = await _pumpApp(tester);
      expect(_rail(tester).selectedIndex, 0);

      // Ctrl+2 switches normally when nothing blocks it.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _settle(tester);
      expect(_rail(tester).selectedIndex, 1);

      // Active menuDismiss blocks Ctrl+1 and Ctrl+Tab.
      navigation.menuDismiss.value = () {};
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _settle(tester);
      expect(_rail(tester).selectedIndex, 1);
      navigation.menuDismiss.value = null;

      // Focused TextField blocks Ctrl+1 and Ctrl+Tab.
      await _open(tester, navigation, 'editable');
      await tester.tap(_input);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _settle(tester);
      expect(_rail(tester).selectedIndex, 1);

      // Open PopupRoute (dialog) blocks Ctrl+1 and Ctrl+Tab.
      unawaited(
        showDialog<void>(
          context: navigation.rootNavigatorKey.currentContext!,
          builder: (_) => const AlertDialog(title: Text('Blocking dialog')),
        ),
      );
      await _settle(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _settle(tester);
      expect(_rail(tester).selectedIndex, 1);

      navigation.rootNavigatorKey.currentState!.pop();
      await _settle(tester);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'landscape tab switch invokes maybePop on PopScope(canPop: false) content route before clearing',
    (tester) async {
      final navigation = await _pumpApp(tester);
      expect(_rail(tester).selectedIndex, 0);
      final contentNav = navigation.contentNavigatorKey.currentState!;
      var discardConfirmed = false;
      unawaited(
        contentNav.push<void>(
          MaterialPageRoute<void>(
            builder: (routeContext) => StatefulBuilder(
              builder: (context, setState) => PopScope(
                canPop: discardConfirmed,
                onPopInvokedWithResult: (didPop, _) {
                  if (didPop) return;
                  unawaited(
                    showDialog<bool>(
                      context: navigation.rootNavigatorKey.currentContext!,
                      builder: (dialogContext) => AlertDialog(
                        title: const Text('Unsaved draft'),
                        actions: [
                          TextButton(
                            onPressed: () =>
                                Navigator.of(dialogContext).pop(false),
                            child: const Text('Stay'),
                          ),
                          TextButton(
                            onPressed: () =>
                                Navigator.of(dialogContext).pop(true),
                            child: const Text('Discard'),
                          ),
                        ],
                      ),
                    ).then((discard) {
                      if (discard == true && context.mounted) {
                        setState(() => discardConfirmed = true);
                        Navigator.of(context).pop();
                      }
                    }),
                  );
                },
                child: const Scaffold(body: Text('Draft editor')),
              ),
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('Draft editor'), findsOneWidget);

      // Clicking another tab triggers confirmation; choosing Stay keeps tab and draft.
      final rail = _rail(tester);
      await tester.tap(find.byWidget(rail.destinations[1].label));
      await _settle(tester);
      expect(find.text('Unsaved draft'), findsOneWidget);
      await tester.tap(find.text('Stay'));
      await _settle(tester);
      expect(find.text('Draft editor'), findsOneWidget);
      expect(_rail(tester).selectedIndex, 0);

      // Trying again and choosing Discard pops the editor and switches tabs.
      await tester.tap(find.byWidget(_rail(tester).destinations[1].label));
      await _settle(tester);
      expect(find.text('Unsaved draft'), findsOneWidget);
      await tester.tap(find.text('Discard'));
      await _settle(tester);
      expect(find.text('Draft editor'), findsNothing);
      expect(_rail(tester).selectedIndex, 1);
    },
    variant: kWindowsPlatform,
  );
}
