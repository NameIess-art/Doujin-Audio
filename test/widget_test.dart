import 'package:doujin_audio/app/presentation/work_detail_pane.dart';
import 'package:doujin_audio/app/application/browse_page_state_store.dart';
import 'package:doujin_audio/app/presentation/my_page.dart';
import 'package:doujin_audio/features/settings/presentation/settings_tab.dart';
import 'package:doujin_audio/app/state/subtitle_settings_provider.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_playback_coordinator.dart';
import 'package:doujin_audio/features/work_collection/presentation/collection_providers.dart';
import 'support/test_collection_store.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:doujin_audio/features/settings/presentation/settings_providers.dart';
import 'support/asmr_controller_test_fixture.dart';
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:ui' show PointerDeviceKind;
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/core/widgets/playlist_icon.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_cover_transition.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/presentation/app_presentation_providers.dart';
import 'package:doujin_audio/app/presentation/element_action_menu.dart';
import 'package:doujin_audio/main.dart';
import 'support/runtime_test_models.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/presentation/main_screen.dart';
import 'package:doujin_audio/app/presentation/windows_window_title_bar.dart';
import 'package:doujin_audio/app/presentation/work_detail_navigation.dart';
import 'package:doujin_audio/app/presentation/mobile_dock_capsule_content.dart';
import 'package:doujin_audio/app/presentation/app_orientation_controller.dart';
import 'package:doujin_audio/features/player/presentation/bedtime_canvas_page.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_manager.dart';
import 'package:doujin_audio/features/asmr/application/asmr_library_controller.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_download_page.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_tab.dart';
import 'package:doujin_audio/features/library/presentation/audio_detail_sheet.dart';
import 'package:doujin_audio/features/library/presentation/library_cover_ui_controller.dart';
import 'package:doujin_audio/features/library/presentation/library_providers.dart';
import 'package:doujin_audio/features/library/presentation/library_tab.dart';
import 'package:doujin_audio/features/library/presentation/library_tab_empty_scan.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_entry_tile.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_page.dart';
import 'package:doujin_audio/features/player/presentation/playlist_tab.dart';
import 'package:doujin_audio/features/player/application/playback_facade.dart';
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/core/cache/app_cache_service.dart';
import 'package:doujin_audio/core/errors/native_result.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/features/settings/application/app_update_service.dart';
import 'support/test_persistence_repository.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/settings/application/settings_repository.dart';
import 'package:doujin_audio/features/player/application/native_playback_repository.dart';
import 'package:doujin_audio/features/player/application/playback_notification_service.dart';
import 'package:doujin_audio/features/player/domain/playback_persistence_repository.dart';
import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:doujin_audio/core/platform/app_lifecycle_platform_service.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/ui/cover_image_retention.dart';
import 'package:doujin_audio/core/ui/ui_operation_service.dart';
import 'package:doujin_audio/core/ui/warmup_scheduler.dart';
import 'package:doujin_audio/core/widgets/async_cover_image.dart';
import 'package:doujin_audio/core/widgets/app_search_page.dart';
import 'package:doujin_audio/core/widgets/glass_refresh_indicator.dart';
import 'package:doujin_audio/core/widgets/app_entry_ink_well.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/core/widgets/marquee_text.dart';
import 'package:doujin_audio/core/widgets/mobile_overlay_inset.dart';
import 'package:doujin_audio/core/widgets/shimmer_loading.dart';
import 'package:doujin_audio/core/widgets/swipe_reveal_card.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/core/widgets/unified_popup_menu.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/interaction_effects.dart';
import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'package:doujin_audio/core/widgets/app_edge_fade_mask.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/features/player/presentation/active_session_carousel.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/app_runtime_test_fixture.dart';

List<Override> _testRuntimeOverrides(
  AppRuntimeGraph graph, {
  PlaybackSubtitleService? subtitleService,
}) {
  return createAppRuntimeOverrides(
    persistence: graph.persistence,
    runtime: graph.runtime,
    warmup: graph.warmup,
    playbackCommands: graph.playbackCommands,
    keepAlive: graph.keepAlive,
    library: graph.library,
    playback: graph.playback,
    subtitles: subtitleService ?? graph.subtitles,
    timer: graph.timer,
    notifications: graph.notifications,
    settings: graph.settings,
  );
}

void _hideWindow() {
  WidgetsBinding.instance
    ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
    ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
}

void _restoreWindow() {
  WidgetsBinding.instance
    ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
    ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
}

void _setPhysicalViewport(
  WidgetTester tester,
  Size physicalSize, {
  double dpr = 3,
}) {
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = physicalSize;
  addTearDown(() {
    tester.view.resetDevicePixelRatio();
    tester.view.resetPhysicalSize();
  });
}

Future<void> _pumpAsmrTab(
  WidgetTester tester,
  AppRuntimeWidgetTestFixture harness,
  AsmrLibraryController controller, {
  bool wait = true,
}) async {
  await tester.pumpWidget(
    harness.build(
      const AsmrTab(),
      overrides: [asmrLibraryControllerProvider.overrideWithValue(controller)],
    ),
  );
  if (wait) await _waitForAsmrContent(tester);
}

PlaybackSession _createSession({
  required String id,
  required String currentTrackPath,
  SessionLoopMode loopMode = SessionLoopMode.single,
  SessionLoopMode nonSingleLoopMode = SessionLoopMode.single,
  double volume = 1,
  DateTime? createdAt,
  PlayerState state = const PlayerState(false, ProcessingState.ready),
  List<MusicTrack>? customQueueTracks,
  PlaybackQueueDefinition? playbackQueue,
  bool isTemporary = false,
  bool autoShutdown = true,
}) {
  final session = PlaybackSession(
    id: id,
    currentTrackPath: currentTrackPath,
    loopMode: loopMode,
    nonSingleLoopMode: nonSingleLoopMode,
    volume: volume,
    createdAt: createdAt ?? DateTime(2026),
    state: state,
    customQueueTracks: customQueueTracks,
    playbackQueue: playbackQueue,
    isTemporary: isTemporary,
  );
  if (autoShutdown) addTearDown(session.shutdown);
  return session;
}

void _syncSessions(
  PlaybackSessionService playbackService,
  List<PlaybackSession> activeSessions, {
  String? focusedSessionId,
  int playingSessionCount = 0,
  int coverGeneration = 0,
  bool isInitialized = true,
}) {
  playbackService.syncSlice(
    activeSessions: activeSessions,
    playingSessionCount: playingSessionCount,
    focusedSessionId: focusedSessionId,
    coverGeneration: coverGeneration,
    isInitialized: isInitialized,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    final database = await AppRuntimeTestFixture.installSharedDatabase();
    addTearDown(() => AppRuntimeTestFixture.disposeSharedDatabase(database));
  });

  setUp(() {
    UiInteractionCoordinator.instance.resetForTest();
    SharedPreferences.setMockInitialValues(const <String, Object>{
      AppPreferences.onboardingCompletedKey: true,
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(SubtitleOverlayChannel.name),
          (call) async {
            return switch (call.method) {
              SubtitleOverlayMethod.canDrawOverlays => false,
              SubtitleOverlayMethod.openOverlaySettings => false,
              _ => null,
            };
          },
        );
  });

  tearDown(UiInteractionCoordinator.instance.resetForTest);

  testWidgets('portrait My and settings keep separate retained pages', (
    tester,
  ) async {
    setTestViewport(tester, const Size(390, 820));
    await _pumpAppShell(tester, includePlaybackSession: false);
    final my = find.byKey(const ValueKey('main_destination_nav_my'));
    final playlist = find.byKey(const ValueKey('main_destination_nav_sessions'));
    final settings = find.byKey(const ValueKey('main_destination_nav_settings'));
    final navigation = find.byKey(const ValueKey('mobile_dock_navigation'));
    expect(tester.getRect(playlist).right, closeTo(tester.getRect(my).left, 0.01));
    expect(tester.getRect(my).right, closeTo(tester.getRect(settings).left, 0.01));
    expect(find.byType(MyPage), findsNothing);
    expect(find.byType(SettingsTab), findsNothing);

    Future<void> open(Finder destination) async {
      await tester.tap(destination);
      await _pumpMainScreenAnimations(tester);
      await _waitForAppShellInteractionIdle(tester);
      expect(tester.widget<Semantics>(destination).properties.selected, isTrue);
      final highlight = tester.getRect(
        find.byKey(const ValueKey('mobile_navigation_indicator')),
      );
      final expected = tester.getRect(destination).intersect(
        tester.getRect(navigation).deflate(6),
      );
      expect(highlight.left, closeTo(expected.left, 0.01));
      expect(highlight.top, closeTo(expected.top, 0.01));
      expect(highlight.right, closeTo(expected.right, 0.01));
      expect(highlight.bottom, closeTo(expected.bottom, 0.01));
      final icon = find.descendant(
        of: destination,
        matching: find.byType(Icon),
      );
      final caption = find.descendant(
        of: destination,
        matching: find.byType(Text),
      );
      expect(tester.getCenter(icon).dx, closeTo(highlight.center.dx, 0.01));
      expect(tester.getRect(icon).top, greaterThanOrEqualTo(highlight.top));
      expect(
        tester.getRect(caption).top,
        greaterThanOrEqualTo(tester.getRect(icon).bottom),
      );
      expect(
        tester.getRect(caption).bottom,
        lessThanOrEqualTo(highlight.bottom),
      );
    }

    await open(my);
    final myState = tester.state(find.byType(MyPage));
    expect(find.byType(SettingsTab).hitTestable(), findsNothing);
    await open(settings);
    final settingsState = tester.state(find.byType(SettingsTab));
    await open(my);
    expect(tester.state(find.byType(MyPage)), same(myState));
    await open(settings);
    expect(tester.state(find.byType(SettingsTab)), same(settingsState));
    await open(find.byKey(const ValueKey('main_destination_show_asmr_one')));
    expect(tester.takeException(), isNull);
  });

  for (final (platform, size) in [
    (TargetPlatform.windows, const Size(1280, 800)),
    (TargetPlatform.android, const Size(1000, 650)),
    (TargetPlatform.android, const Size(720, 360)),
  ]) {
    testWidgets('landscape separates My and settings on $platform at $size', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      setTestViewport(tester, size);
      final harness = await _pumpAppShell(
        tester,
        includePlaybackSession: false,
      );
      NavigationRail rail() =>
          tester.widget<NavigationRail>(find.byType(NavigationRail));
      expect(rail().destinations.length, 5);
      final myLabel = find.descendant(
        of: find.byType(NavigationRail),
        matching: find.text(harness.language.tr('nav_my')),
      );
      final settingsLabel = find.descendant(
        of: find.byType(NavigationRail),
        matching: find.text(harness.language.tr('nav_settings')),
      );
      expect(myLabel, findsOneWidget);
      expect(settingsLabel, findsOneWidget);
      if (size.height < 400) {
        await tester.ensureVisible(settingsLabel);
        await _pumpMainScreenAnimations(tester);
      }
      await _tapSettingsDestination(tester);
      await _pumpMainScreenAnimations(tester);
      await _waitForAppShellInteractionIdle(tester);
      final settingsState = tester.state(find.byType(SettingsTab));
      expect(rail().selectedIndex, 4);
      expect(
        find.byKey(const ValueKey('main_destination_nav_my')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('main_destination_nav_settings')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('switch-to-my')), findsNothing);
      rail().onDestinationSelected!(3);
      await _pumpMainScreenAnimations(tester);
      await _waitForAppShellInteractionIdle(tester);
      final myState = tester.state(find.byType(MyPage));
      expect(rail().selectedIndex, 3);
      expect(find.byKey(const ValueKey('switch-to-settings')), findsNothing);
      rail().onDestinationSelected!(4);
      await _pumpMainScreenAnimations(tester);
      await _waitForAppShellInteractionIdle(tester);
      expect(tester.state(find.byType(SettingsTab)), same(settingsState));
      rail().onDestinationSelected!(3);
      await _pumpMainScreenAnimations(tester);
      await _waitForAppShellInteractionIdle(tester);
      expect(tester.state(find.byType(MyPage)), same(myState));
      final navigation = WorkDetailNavigationScope.maybeOf(
        tester.element(find.byType(MyPage)),
      )!;
      for (final target in [4, 3]) {
        unawaited(
          navigation.contentNavigatorKey.currentState!.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Retained subpage')),
            ),
          ),
        );
        await _pumpMainScreenAnimations(tester);
        await pumpUntilUiIdle(tester);
        expect(find.text('Retained subpage'), findsOneWidget);
        rail().onDestinationSelected!(target);
        await _pumpMainScreenAnimations(tester);
        await pumpUntilUiIdle(tester);
        expect(find.text('Retained subpage'), findsNothing);
        expect(rail().selectedIndex, target);
      }
      if (platform == TargetPlatform.windows) {
        Future<void> shortcut(
          LogicalKeyboardKey key, {
          bool backwards = false,
        }) async {
          Focus.of(
            tester.element(find.byKey(const ValueKey('main_page_stack'))),
          ).requestFocus();
          await tester.pump();
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          if (backwards) {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          }
          await tester.sendKeyEvent(key);
          if (backwards) {
            await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          }
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await _pumpMainScreenAnimations(tester);
          await pumpUntilUiIdle(tester);
        }

        await shortcut(LogicalKeyboardKey.digit5);
        expect(rail().selectedIndex, 4);
        expect(tester.state(find.byType(SettingsTab)), same(settingsState));
        await shortcut(LogicalKeyboardKey.tab, backwards: true);
        expect(rail().selectedIndex, 3);
        expect(tester.state(find.byType(MyPage)), same(myState));
        await shortcut(LogicalKeyboardKey.tab);
        expect(rail().selectedIndex, 4);
        await shortcut(LogicalKeyboardKey.tab);
        expect(rail().selectedIndex, 0);
        await shortcut(LogicalKeyboardKey.digit4);
        expect(rail().selectedIndex, 3);
      }
      if (platform == TargetPlatform.android) {
        tester.view.physicalSize = const Size(390, 820);
        await _pumpMainScreenAnimations(tester);
        await pumpUntilUiIdle(tester);
        expect(find.byType(NavigationRail), findsNothing);
        expect(tester.state(find.byType(MyPage)), same(myState));
        await _tapSettingsDestination(tester);
        await _pumpMainScreenAnimations(tester);
        await pumpUntilUiIdle(tester);
        expect(tester.state(find.byType(SettingsTab)), same(settingsState));
        tester.view.physicalSize = size;
        await _pumpMainScreenAnimations(tester);
        await pumpUntilUiIdle(tester);
        expect(rail().selectedIndex, 4);
        expect(find.byKey(const ValueKey('switch-to-my')), findsNothing);
        expect(tester.state(find.byType(SettingsTab)), same(settingsState));
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpMainScreenAnimations(tester);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets(
    'My page display switch updates navigation and startup choices',
    (tester) async {
      setTestViewport(
        tester,
        defaultTargetPlatform == TargetPlatform.windows
            ? const Size(1280, 800)
            : const Size(390, 820),
      );
      final harness = await _pumpAppShell(
        tester,
        includePlaybackSession: false,
        configureSettings: (settings) => settings.startupPage = StartupPage.my,
      );
      await _tapSettingsDestination(tester);
      await _pumpMainScreenAnimations(tester);
      await pumpUntilUiIdle(tester);
      await tester.tap(find.text(harness.language.tr('section_common')));
      await _pumpMainScreenAnimations(tester);
      await pumpUntilUiIdle(tester);

      final mySwitch = find.byKey(
        const ValueKey('settings_show_my_page_switch'),
      );
      final myDestination = find.byKey(
        const ValueKey('main_destination_nav_my'),
        skipOffstage: false,
      );
      final stack = find.byKey(
        const ValueKey('main_page_stack'),
        skipOffstage: false,
      );
      final settings = ProviderScope.containerOf(
        tester.element(mySwitch),
        listen: false,
      ).read(settingsRepositoryProvider);
      DropdownButton<StartupPage> startupChoice() =>
          tester.widget(find.byType(DropdownButton<StartupPage>));
      Future<void> toggleMyPage() async {
        await tester.ensureVisible(mySwitch);
        await tester.runAsync(() async {
          await tester.tap(mySwitch);
          await settings.flushPendingWrites();
        });
        await _pumpMainScreenAnimations(tester);
        await _waitForAppShellInteractionIdle(tester);
      }

      expect(tester.widget<SwitchListTile>(mySwitch).value, isTrue);
      expect(startupChoice().value, StartupPage.my);
      await toggleMyPage();
      expect(tester.widget<SwitchListTile>(mySwitch).value, isFalse);
      expect(myDestination, findsNothing);
      expect(tester.widget<AppFadeThroughIndexedStack>(stack).index, 3);
      expect(startupChoice().value, StartupPage.playlist);
      expect(
        startupChoice().items!.map((item) => item.value),
        isNot(contains(StartupPage.my)),
      );

      await toggleMyPage();
      expect(tester.widget<SwitchListTile>(mySwitch).value, isTrue);
      expect(myDestination, findsOneWidget);
      expect(tester.widget<AppFadeThroughIndexedStack>(stack).index, 4);
      expect(
        startupChoice().items!.map((item) => item.value),
        contains(StartupPage.my),
      );
      final switchNavigator = Navigator.of(tester.element(mySwitch));
      if (switchNavigator.canPop()) {
        switchNavigator.pop();
        await _pumpMainScreenAnimations(tester);
        await _waitForAppShellInteractionIdle(tester);
      }
      expect(find.byType(SettingsTab), findsOneWidget);
      expect(find.byType(MyPage), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'destination visibility preserves open tabs as their indices move',
    (tester) async {
      setTestViewport(
        tester,
        defaultTargetPlatform == TargetPlatform.windows
            ? const Size(1280, 800)
            : const Size(390, 820),
      );
      await _pumpAppShell(tester, includePlaybackSession: false);
      final library = find.byType(LibraryTab, skipOffstage: false);
      final libraryState = tester.state(library);
      await _tapSettingsDestination(tester);
      await _pumpMainScreenAnimations(tester);
      final settings = find.byType(SettingsTab, skipOffstage: false);
      final settingsState = tester.state(settings);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MainScreen)),
        listen: false,
      );
      final repository = container.read(settingsRepositoryProvider);

      for (final visible in [false, true]) {
        await tester.runAsync(() => repository.setShowAsmrOne(visible));
        await _pumpMainScreenAnimations(tester);
        expect(tester.widget<LibraryTab>(library).tabIndex, visible ? 1 : 0);
        expect(tester.state(library), same(libraryState));
        expect(tester.widget<SettingsTab>(settings).tabIndex, visible ? 4 : 3);
        expect(tester.state(settings), same(settingsState));
        expect(find.byType(SettingsTab), findsOneWidget);
      }
    },
  );

  for (final (startup, restored, showMy, expectedIndex, pageType) in [
    (StartupPage.my, null, true, 3, MyPage),
    (StartupPage.settings, null, true, 4, SettingsTab),
    (StartupPage.settings, 'my', true, 3, MyPage),
    (StartupPage.my, 'settings', true, 4, SettingsTab),
    (StartupPage.playlist, 'my', false, 2, PlaylistTab),
    (StartupPage.my, null, false, 2, PlaylistTab),
  ]) {
    testWidgets(
      'startup $startup restores destination $restored with My visible $showMy',
      (tester) async {
        setTestViewport(tester, const Size(390, 820));
        final browse = BrowsePageStateStore();
        if (restored != null) browse.update('main', {'destination': restored});
        await _pumpAppShell(
          tester,
          includePlaybackSession: false,
          configureSettings: (settings) => settings
            ..startupPage = startup
            ..showMyPage = showMy,
          additionalOverrides: [
            browsePageStateStoreProvider.overrideWithValue(browse),
          ],
        );
        final stack = tester.widget<AppFadeThroughIndexedStack>(
          find.byKey(const ValueKey('main_page_stack')),
        );
        expect(stack.itemCount, showMy ? 5 : 4);
        expect(stack.index, expectedIndex);
        expect(find.byType(pageType), findsOneWidget);
      },
    );
  }

  testWidgets(
    'cached pages update language without losing state',
    (tester) async {
      setTestViewport(
        tester,
        defaultTargetPlatform == TargetPlatform.windows
            ? const Size(1280, 800)
            : const Size(390, 820),
      );
      final sessions = List<PlaybackSession>.generate(12, (index) {
        final session = _createSession(id: 'language_session_$index', currentTrackPath: '/audio/language-$index.mp3', createdAt: DateTime(2026, 1, index + 1), state: const PlayerState(false, ProcessingState.idle));
        return session;
      });
      final harness = await _pumpAppShell(
        tester,
        includePlaybackSession: false,
        additionalPlaybackSessions: sessions,
      );
      final library = find.byType(LibraryTab, skipOffstage: false);
      final libraryState = tester.state(library);
      final stack = tester.widget<AppFadeThroughIndexedStack>(
        find.byKey(const ValueKey<String>('main_page_stack')),
      );
      final pageIndex = stack.indexListenable as ValueNotifier<int>;
      final libraryIndex = pageIndex.value;
      Future<void> selectPage(int index) async {
        pageIndex.value = index;
        await _pumpMainScreenAnimations(tester);
        await _waitForAppShellInteractionIdle(tester);
      }

      await selectPage(2);
      final playlist = find.byType(PlaylistTab, skipOffstage: false);
      final playlistState = tester.state(playlist);
      final scroll = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byKey(const PageStorageKey<String>('playlist_list')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      scroll.position.jumpTo(
        120.0.clamp(0.0, scroll.position.maxScrollExtent / 2),
      );
      await _pumpMainScreenAnimations(tester);
      final offset = scroll.position.pixels;
      expect(offset, greaterThan(0));
      for (final language in AppLanguage.values) {
        await _tapSettingsDestination(tester);
        await harness.language.setLanguage(language);
        await _pumpMainScreenAnimations(tester);
        await _waitForAppShellInteractionIdle(tester);
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).locale,
          harness.language.locale,
        );
        await selectPage(libraryIndex);
        expect(
          tester
              .widgetList<TopPageHeader>(find.byType(TopPageHeader))
              .any(
                (header) =>
                    header.topCapsuleTitle ==
                    harness.language.tr('music_library'),
              ),
          isTrue,
        );
        expect(tester.state(library), same(libraryState));
        await selectPage(2);
        expect(
          tester
              .widgetList<TopPageHeader>(find.byType(TopPageHeader))
              .any(
                (header) =>
                    header.topCapsuleTitle ==
                    harness.language.tr('playback_sessions'),
              ),
          isTrue,
        );
        expect(tester.state(playlist), same(playlistState));
        expect(scroll.position.pixels, offset);
      }
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'main pages load on demand and retain state without activating paused playback sessions',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      setTestViewport(tester, const Size(390, 820));
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final playbackCalls = <String>[];
      final subtitleLoads = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(nativePlaybackChannel, (call) async {
        playbackCalls.add(call.method);
        return <String, Object?>{'ok': true, 'value': null};
      });
      messenger.setMockMethodCallHandler(fileCacheChannel, (call) async {
        if (call.method == FileCacheMethod.resolveTrackSubtitle) {
          subtitleLoads.add(call);
        }
        return <String, Object?>{'ok': true, 'value': null};
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(nativePlaybackChannel, null);
        messenger.setMockMethodCallHandler(fileCacheChannel, null);
      });
      final sessions = List<PlaybackSession>.generate(12, (index) {
        final session = _createSession(id: 'cold_page_session_$index', currentTrackPath: 'content://test/audio-$index.mp3', createdAt: DateTime(2026, 1, index + 1), state: const PlayerState(false, ProcessingState.idle));
        return session;
      });
      final harness = await _pumpAppShell(
        tester,
        includePlaybackSession: false,
        additionalPlaybackSessions: sessions,
      );
      final libraryFinder = find.byType(LibraryTab, skipOffstage: false);
      final asmrFinder = find.byType(AsmrTab, skipOffstage: false);
      final playlistFinder = find.byType(PlaylistTab, skipOffstage: false);
      expect(harness.playback.sessions.length, 12);
      expect(libraryFinder, findsOneWidget);
      expect(find.byType(AsmrTab).hitTestable(), findsNothing);
      expect(find.byType(PlaylistTab).hitTestable(), findsNothing);
      final libraryState = tester.state(libraryFinder);

      Future<void> selectPage(String destination) async {
        final ink = find.byKey(
          ValueKey<String>('main_destination_ink_$destination'),
        );
        tester.widget<InkResponse>(ink).onTap!.call();
        await _pumpMainScreenAnimations(tester);
      }

      await selectPage('show_asmr_one');
      expect(asmrFinder, findsOneWidget);
      final asmrState = tester.state(asmrFinder);
      expect(find.byType(PlaylistTab).hitTestable(), findsNothing);

      await selectPage('nav_sessions');
      expect(playlistFinder, findsOneWidget);
      final playlistState = tester.state(playlistFinder);
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();
      final scrollable = find
          .descendant(
            of: find.byKey(const PageStorageKey<String>('playlist_list')),
            matching: find.byType(Scrollable),
          )
          .first;
      final scrollState = tester.state<ScrollableState>(scrollable);
      scrollState.position.jumpTo(120);
      await tester.pump();
      final offset = scrollState.position.pixels;
      expect(offset, greaterThan(0));
      for (final destination in [
        'music_library',
        'show_asmr_one',
        'nav_sessions',
      ]) {
        await selectPage(destination);
      }
      expect(tester.state(libraryFinder), same(libraryState));
      expect(tester.state(asmrFinder), same(asmrState));
      expect(tester.state(playlistFinder), same(playlistState));
      expect(scrollState.position.pixels, offset);
      expect(
        playbackCalls.where(
          (method) => {
            NativePlaybackMethod.prepareSession,
            NativePlaybackMethod.play,
          }.contains(method),
        ),
        isEmpty,
      );
      expect(subtitleLoads, isEmpty);
      expect(sessions.every((session) => session.loadedPath == null), isTrue);
      debugDefaultTargetPlatformOverride = null;
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('app shell renders portrait tab navigation', (tester) async {
    setTestViewport(tester, const Size(390, 800));
    final previousHaptics = AppInteractionFeedback.hapticFeedbackEnabled;
    addTearDown(() {
      AppInteractionFeedback.hapticFeedbackEnabled = previousHaptics;
    });
    final platformCalls = <MethodCall>[];
    mockMethodChannel(SystemChannels.platform, (call) async {
          platformCalls.add(call);
          return null;
        });

    await _pumpAppShell(tester, includePlaybackSession: false);
    AppInteractionFeedback.hapticFeedbackEnabled = true;

    expect(find.byType(MainScreen), findsOneWidget);
    for (final destination in [
      'music_library',
      'nav_sessions',
      'nav_my',
      'nav_settings',
    ]) {
      expect(
        find.byKey(ValueKey<String>('main_destination_$destination')),
        findsOneWidget,
      );
    }
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppFadeThroughIndexedStack &&
            widget.key == const ValueKey<String>('main_page_stack'),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<AppFadeThroughIndexedStack>(
            find.byKey(const ValueKey<String>('main_page_stack')),
          )
          .separateHeader,
      isTrue,
    );
    expect(find.byKey(const ValueKey<String>('main_page_fade_library')), findsOne);
    expect(
      find.byKey(const ValueKey<String>('main_page_fade_asmrOne')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('main_page_fade_playlist')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('main_page_fade_my')),
      findsNothing,
    );
    expect(
      tester
          .widget<InkResponse>(
            find.byKey(
              const ValueKey<String>('main_destination_ink_nav_settings'),
            ),
          )
          .splashFactory,
      NoSplash.splashFactory,
    );
    platformCalls.clear();
    await tester.tap(
      find.byKey(const ValueKey<String>('main_destination_nav_settings')),
    );
    await _pumpMainScreenAnimations(tester);

    expect(find.byKey(const ValueKey<String>('main_page_fade_settings')), findsOne);
    final settingsCanvas = tester.widget<ColoredBox>(
      find.byKey(const ValueKey<String>('main_page_canvas')),
    );
    expect(settingsCanvas.color, isNot(Colors.transparent));
    expect(
      find.byKey(const ValueKey<String>('main_page_fade_library')),
      findsNothing,
    );
    expect(
      platformCalls
          .where((call) => call.method == 'HapticFeedback.vibrate')
          .map((call) => call.arguments),
      ['HapticFeedbackType.selectionClick'],
    );
    platformCalls.clear();
    await _tapSettingsDestination(tester);
    await _pumpMainScreenAnimations(tester);
    expect(
      platformCalls
          .where((call) => call.method == 'HapticFeedback.vibrate')
          .map((call) => call.arguments),
      ['HapticFeedbackType.selectionClick'],
    );
    platformCalls.clear();

    final mainPageStack = find.byKey(const ValueKey<String>('main_page_stack'));
    final libraryDestination = find.byKey(
      const ValueKey('main_destination_music_library'),
    );
    final settingsDestination = find.byKey(
      const ValueKey('main_destination_nav_settings'),
    );
    final libraryCenter = tester.getCenter(libraryDestination);
    final settingsCenter = tester.getCenter(settingsDestination);
    await tester.dragFrom(settingsCenter, libraryCenter - settingsCenter);
    await _pumpMainScreenAnimations(tester);
    expect(tester.widget<AppFadeThroughIndexedStack>(mainPageStack).index, 4);
    await tester.dragFrom(libraryCenter, settingsCenter - libraryCenter);
    await _pumpMainScreenAnimations(tester);
    expect(tester.widget<AppFadeThroughIndexedStack>(mainPageStack).index, 4);
    expect(
      platformCalls.where((call) => call.method == 'HapticFeedback.vibrate'),
      isEmpty,
    );

    await tester.drag(mainPageStack, const Offset(600, 0));
    await _pumpMainScreenAnimations(tester);
    expect(tester.widget<AppFadeThroughIndexedStack>(mainPageStack).index, 3);
    expect(
      platformCalls
          .where((call) => call.method == 'HapticFeedback.vibrate')
          .map((call) => call.arguments),
      ['HapticFeedbackType.selectionClick'],
    );
    platformCalls.clear();

    // Swiping left past the last page switches back and clamps at boundary 4.
    await tester.drag(mainPageStack, const Offset(-600, 0));
    await _pumpMainScreenAnimations(tester);
    expect(tester.widget<AppFadeThroughIndexedStack>(mainPageStack).index, 4);
    await tester.drag(mainPageStack, const Offset(-600, 0));
    await _pumpMainScreenAnimations(tester);
    expect(tester.widget<AppFadeThroughIndexedStack>(mainPageStack).index, 4);
    platformCalls.clear();

    AppInteractionFeedback.hapticFeedbackEnabled = false;
    await tester.tap(
      find.byKey(const ValueKey<String>('main_destination_ink_nav_sessions')),
    );
    await _pumpMainScreenAnimations(tester);
    expect(tester.widget<AppFadeThroughIndexedStack>(mainPageStack).index, 2);
    expect(
      platformCalls.where((call) => call.method == 'HapticFeedback.vibrate'),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('main navigation retargets the active transition ($platform)', (
      tester,
    ) async {
      await _pumpAppShell(tester, includePlaybackSession: false);
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.element(find.byType(MainScreen)).markNeedsBuild();
      await tester.pump();
      final stack = find.byKey(const ValueKey<String>('main_page_stack'));
      void selectPage(int index) {
        final rail = find.byType(NavigationRail);
        if (rail.evaluate().isNotEmpty) {
          tester.widget<NavigationRail>(rail).onDestinationSelected!(index);
        } else {
          final destination = [
            'show_asmr_one',
            'music_library',
            'nav_sessions',
            'nav_my',
            'nav_settings',
          ][index];
          tester
              .widget<InkResponse>(
                find.byKey(
                  ValueKey<String>('main_destination_ink_$destination'),
                ),
              )
              .onTap!();
        }
      }

      selectPage(3);
      selectPage(2);
      expect(tester.widget<AppFadeThroughIndexedStack>(stack).index, 2);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      selectPage(1);
      expect(tester.widget<AppFadeThroughIndexedStack>(stack).index, 1);
      await tester.pumpAndSettle();
      expect(find.byType(LibraryTab), findsOneWidget);
      selectPage(2);
      expect(tester.widget<AppFadeThroughIndexedStack>(stack).index, 2);
      await tester.pumpAndSettle();
      expect(find.byType(PlaylistTab), findsOneWidget);
      expect(UiInteractionCoordinator.instance.navigationAllowed.value, isTrue);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('Windows keyboard navigates visible main destinations', (
    tester,
  ) async {
    await _pumpAppShell(tester);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.element(find.byType(MainScreen)).markNeedsBuild();
    await tester.pump();
    final stack = find.byKey(const ValueKey<String>('main_page_stack'));
    Focus.of(tester.element(stack)).requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit4);
    expect(tester.widget<AppFadeThroughIndexedStack>(stack).index, 3);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(tester.widget<AppFadeThroughIndexedStack>(stack).index, 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(tester.widget<AppFadeThroughIndexedStack>(stack).index, 2);
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistTab), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(tester.widget<AppFadeThroughIndexedStack>(stack).index, 1);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(tester.widget<AppFadeThroughIndexedStack>(stack).index, 2);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Windows floating player entry enables for paused playlist audio', (
    tester,
  ) async {
    setTestViewport(tester, const Size(1280, 800));
    final harness = await _pumpAppShell(tester, includePlaybackSession: false);
    final entry = find.byKey(const ValueKey('open_floating_player'));
    final icon = find.descendant(of: entry, matching: find.byType(Icon));
    expect(tester.widget<AppEntryInkWell>(entry).onTap, isNull);
    final disabledColor = tester.widget<Icon>(icon).color;

    for (final isTemporary in [false, true]) {
      final session = _createSession(id: 'floating_session_$isTemporary', currentTrackPath: '/audio/paused.mp3', isTemporary: isTemporary);
      harness.playbackService.registerSession(session);
      await tester.pumpAndSettle();
      expect(tester.widget<AppEntryInkWell>(entry).onTap, isNotNull);
      expect(tester.widget<Icon>(icon).color, isNot(disabledColor));

      harness.playbackService.removeSessions([session.id]);
      await tester.pumpAndSettle();
      expect(tester.widget<AppEntryInkWell>(entry).onTap, isNull);
    }

    final queue = _createSession(id: 'floating_queue_without_current_track', currentTrackPath: '', state: const PlayerState(false, ProcessingState.idle), playbackQueue: PlaybackQueueDefinition(name: 'Saved queue', entries: []));
    harness.playbackService.registerSession(queue);
    await tester.pumpAndSettle();
    expect(tester.widget<AppEntryInkWell>(entry).onTap, isNull);

    queue.playbackQueue = PlaybackQueueDefinition(
      name: 'Saved queue',
      entries: [
        PlaybackQueueEntry(
          id: 'saved-audio',
          kind: PlaybackQueueEntryKind.track,
          title: 'Saved audio',
          tracks: [
            MusicTrack(
              path: '/audio/saved.mp3',
              displayName: 'Saved audio',
              groupKey: '/audio',
              groupTitle: '',
              groupSubtitle: '',
              isSingle: true,
            ),
          ],
        ),
      ],
    );
    harness.playbackService.publishSession(queue);
    await tester.pumpAndSettle();
    expect(tester.widget<AppEntryInkWell>(entry).onTap, isNotNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('Windows playback detail and fullscreen routes cover drawn title bar', (
    tester,
  ) async {
    final windowCalls = <MethodCall>[];
    const channel = MethodChannel('doujin_audio/windows_desktop');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      windowCalls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    setTestViewport(tester, const Size(1280, 800));
    await _pumpAppShell(tester, showWindowsTitleBar: true);
    final main = find.byType(MainScreen, skipOffstage: false);
    final titleBar = find.byType(WindowsWindowTitleBar, skipOffstage: false);
    final mainState = tester.state(main);
    final mainRect = tester.getRect(main);
    final titleRect = tester.getRect(titleBar);
    expect(titleRect.top, 0);
    expect(mainRect.top, titleRect.bottom);
    final titleIcon = find.descendant(of: titleBar, matching: find.byType(Image));
    expect(tester.getSize(titleIcon), const Size.square(32));
    expect(
      (tester.widget<Image>(titleIcon).image as ResizeImage).width,
      (32 * tester.view.devicePixelRatio).round(),
    );
    final titleSurface = tester.widget<Material>(
      find.descendant(of: titleBar, matching: find.byType(Material)).first,
    );
    final sidebar = tester.widget<Container>(
      find.ancestor(
        of: find.byType(NavigationRail),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Container && widget.key == const ValueKey(true),
        ),
      ),
    );
    expect(titleSurface.color, (sidebar.decoration! as BoxDecoration).color);
    final outline = tester.widget<CustomPaint>(
      find.byKey(const ValueKey('content_pane_outline')),
    );
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      outline.painter!.paint(Canvas(recorder), const Size(1280, 770));
      final picture = recorder.endRecording();
      final image = await picture.toImage(1280, 770);
      final pixels = (await image.toByteData())!;
      int alphaAt(int x, int y) => pixels.getUint8((y * 1280 + x) * 4 + 3);
      // No outline separates the content from the title bar or navigation.
      expect(alphaAt(600, 0), 0);
      expect(alphaAt(260, 100), 0);
      expect(alphaAt(1279, 100), greaterThan(0));
      image.dispose();
      picture.dispose();
    });

    final minimizeBtn = find.descendant(
      of: titleBar,
      matching: find.byKey(const ValueKey(WindowsWindowCommand.minimize)),
    );
    final closeBtn = find.descendant(
      of: titleBar,
      matching: find.byKey(const ValueKey(WindowsWindowCommand.close)),
    );
    final titleMouse = await tester.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    await titleMouse.addPointer(location: Offset.zero);
    addTearDown(titleMouse.removePointer);
    await titleMouse.moveTo(tester.getCenter(minimizeBtn));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Material>(
            find
                .descendant(of: minimizeBtn, matching: find.byType(Material))
                .last,
          )
          .color,
      isNot(Colors.transparent),
    );
    await titleMouse.moveTo(tester.getCenter(closeBtn));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Material>(
            find
                .descendant(of: closeBtn, matching: find.byType(Material))
                .last,
          )
          .color,
      const Color(0xFFC42B1C),
    );
    expect(
      IconTheme.of(
        tester.element(find.descendant(of: closeBtn, matching: find.byType(CustomPaint)).last),
      ).color,
      Colors.white,
    );
    await titleMouse.removePointer();
    await tester.pumpAndSettle();

    final navigator = Navigator.of(
      tester.element(find.byType(MainScreen)),
      rootNavigator: true,
    );

    final detailRoute = buildSessionDetailRoute(sessionId: 'orientation_session');
    unawaited(navigator.push(detailRoute));
    await tester.pumpAndSettle();
    final detail = find.byType(SessionDetailPage);
    expect(
      tester.getRect(detail),
      const Rect.fromLTWH(0, 0, 1280, 800),
    );
    expect(titleBar.hitTestable(), findsNothing);

    final fullscreenRoute = MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => const SizedBox.expand(key: ValueKey('fullscreen_probe')),
    );
    unawaited(navigator.push(fullscreenRoute));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byKey(const ValueKey('fullscreen_probe'))),
      const Rect.fromLTWH(0, 0, 1280, 800),
    );
    expect(titleBar.hitTestable(), findsNothing);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(titleBar.hitTestable(), findsNothing);

    await tester.tap(find.byKey(const ValueKey('session_detail_close_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(detailRoute.animation?.status, AnimationStatus.reverse);
    expect(tester.getRect(main), mainRect);
    await tester.pumpAndSettle();
    expect(tester.state(main), same(mainState));
    expect(tester.getRect(main), mainRect);
    expect(tester.getRect(titleBar), titleRect);
    expect(titleBar.hitTestable(), findsOneWidget);
    expect(
      windowCalls.where((call) => call.method == 'windowCommand'),
      isEmpty,
    );
    expect(
      windowCalls
          .where((call) => call.method == 'setCaptionVisible')
          .map((call) => (call.arguments as Map)['visible']),
      [true, false, true],
    );
    UiInteractionCoordinator.instance.finishInteractionsForTest();
    await tester.pump(const Duration(milliseconds: 200));
  }, variant: kWindowsPlatform);

  testWidgets('Windows foreground restore keeps subtitle overlay enabled', (
    tester,
  ) async {
    final calls = <String>[];
    var overlayVisible = false;
    const channel = MethodChannel('doujin_audio/subtitle_overlay');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call.method);
      if (call.method == 'startOverlay') overlayVisible = true;
      if (call.method == 'stopOverlay') overlayVisible = false;
      return <String, Object?>{'ok': true, 'value': true};
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final subtitles = PlaybackSubtitleService(
      trackResolver: (_) => null,
      subtitleLoader: (path, _) async => SubtitleTrack(
        sourcePath: '$path.srt',
        cues: const [
          SubtitleCue(
            start: Duration.zero,
            end: Duration(seconds: 1),
            text: 'Cue',
          ),
        ],
      ),
    );
    addTearDown(subtitles.dispose);
    final harness = await _pumpAppShell(tester, subtitleService: subtitles);
    final session = harness.playbackService.sessions['orientation_session']!;
    session.setOptimisticState(playing: true);
    harness.playbackService.publishSession(session);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MainScreen)),
    );
    container
        .read(subtitleSettingsProvider.notifier)
        .setGlobalEnabled('orientation_session', true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(calls.where((method) => method == 'startOverlay'), hasLength(1));
    expect(overlayVisible, isTrue);
    _hideWindow();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    calls.clear();
    _restoreWindow();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(overlayVisible, isTrue);
    expect(calls, isNot(contains('startOverlay')));
    expect(calls, isNot(contains('stopOverlay')));
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('app lifecycle disposes downloads only when detached', (
    tester,
  ) async {
    final downloads = _TrackingAsmrDownloadManager();
    await _pumpAppShell(tester, downloads: downloads);

    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.paused,
    );
    await tester.pump();

    expect(downloads.shutdownCalls, 0);

    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.detached,
    );
    await tester.runAsync(
      () => downloads.shutdownComplete.timeout(const Duration(seconds: 2)),
    );

    expect(downloads.shutdownCalls, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  for (final lifecycle in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
    testWidgets(
      'main screen mounted $lifecycle defers maintenance until foreground',
      (tester) async {
        final repository = _StartupMaintenanceCountingRepository();
        final fixture = AppRuntimeWidgetTestFixture(
          providedPersistenceRepository: repository,
          providedNativePlaybackRepository: _AppShellNativePlaybackRepository(),
        );
        addTearDown(fixture.dispose);
        final binding = tester.binding;
        binding.handleAppLifecycleStateChanged(lifecycle);
        addTearDown(() {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        });
        await tester.pumpWidget(
          fixture.build(
            const MainScreen(),
            overrides: [coreRuntimeReadyProvider.overrideWithValue(false)],
          ),
        );
        // Finish an already requested frame after the app became hidden.
        binding.scheduleForcedFrame();
        await tester.pump();
        expect(find.byType(MainScreen), findsOneWidget);
        final coordinator = UiInteractionCoordinator.instance;
        expect(coordinator.isVisualUpdateDeferred, isFalse);
        await tester.runAsync(fixture.runtimeGraph.runtime.start);
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3200)),
        );
        await tester.pump(const Duration(seconds: 4));
        expect(repository.maintenanceReads, 0);

        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        expect(coordinator.isVisualUpdateDeferred, isTrue);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 161));
        await _pumpMainScreenAnimations(tester);
        await pumpUntilUiIdle(tester);
        expect(coordinator.isVisualUpdateDeferred, isFalse);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3200)),
        );
        await tester.pump(const Duration(seconds: 4));
        await tester.pump();
        expect(repository.maintenanceReads, greaterThan(0));
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kAndroidPlatform,
    );
  }

  testWidgets(
    'foreground restore defers presentation work past cached first frame',
    (tester) async {
      await _pumpAppShell(tester);
      final stack = find.byKey(const ValueKey<String>('main_page_stack'));
      final cachedElement = tester.element(stack);
      final coordinator = UiInteractionCoordinator.instance;
      _hideWindow();
      expect(coordinator.isInteracting, isFalse);
      _restoreWindow();
      var commits = 0;
      coordinator.scheduleCommit(
        key: 'resume-cache-test',
        allowDuringScroll: true,
        commit: () => commits++,
      );
      expect(coordinator.isVisualUpdateDeferred, isTrue);
      expect(coordinator.navigationAllowed.value, isTrue);
      await tester.pump();
      expect(tester.element(stack), same(cachedElement));
      expect(commits, 0);
      await tester.pump(const Duration(milliseconds: 161));
      await tester.pump();
      expect(commits, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(coordinator.isInteracting, isFalse);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'startup protects cover commits without blocking navigation',
    (tester) async {
      final coordinator = UiInteractionCoordinator.instance;
      final protection = <(bool, bool)>[];
      void recordProtection() => protection.add((
        coordinator.isVisualUpdateDeferred,
        coordinator.navigationAllowed.value,
      ));
      coordinator.addListener(recordProtection);
      addTearDown(() => coordinator.removeListener(recordProtection));
      await _pumpAppShell(tester, waitForStartup: false);
      await tester.pump();
      expect(find.byType(MainScreen), findsOneWidget);
      expect(protection, contains((true, true)));
      expect(coordinator.isVisualUpdateDeferred, isFalse);
      expect(coordinator.navigationAllowed.value, isTrue);
      var commits = 0;
      coordinator.scheduleCommit(
        key: 'startup-cover',
        allowDuringScroll: true,
        commit: () => commits++,
      );
      await tester.pump();
      expect(commits, 1);
      await _pumpMainScreenAnimations(tester, startup: true);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'a stale restored-frame callback cannot release a newer restore guard',
    (tester) async {
      await _pumpAppShell(tester);
      final binding = WidgetsBinding.instance;
      final coordinator = UiInteractionCoordinator.instance;
      _hideWindow();
      // This callback precedes the first restore callback but starts a new
      // restoration whose first frame will be drawn in the following pump.
      binding.addPostFrameCallback((_) {
        _hideWindow();
        expect(coordinator.isVisualUpdateDeferred, isFalse);
        _restoreWindow();
      });
      _restoreWindow();
      await tester.pump();
      expect(coordinator.isVisualUpdateDeferred, isTrue);
      expect(coordinator.navigationAllowed.value, isTrue);
      await tester.pump();
      expect(coordinator.isVisualUpdateDeferred, isFalse);
      _hideWindow();
      _restoreWindow();
      expect(coordinator.isVisualUpdateDeferred, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(coordinator.isVisualUpdateDeferred, isFalse);
      expect(coordinator.isInteracting, isFalse);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'navigation immediately after restore keeps cover commits deferred',
    (tester) async {
      await _pumpAppShell(tester);
      final coordinator = UiInteractionCoordinator.instance;
      _hideWindow();
      _restoreWindow();
      final settingsIcon = find.byKey(
        const ValueKey('main_destination_nav_settings'),
      );
      await tester.tapAt(tester.getCenter(settingsIcon));
      expect(coordinator.navigationAllowed.value, isFalse);
      var commits = 0;
      coordinator.scheduleCommit(
        key: 'restore-navigation-cover',
        allowDuringScroll: true,
        commit: () => commits++,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 161));
      expect(commits, 0);
      await _pumpMainScreenAnimations(tester);
      expect(commits, 1);
      expect(coordinator.navigationAllowed.value, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets('capsule dock motion keeps static content out of frame rebuilds', (
    tester,
  ) async {
    setTestViewport(tester, const Size(390, 800));
    await _pumpAppShell(tester);
    final rebuilds = <String, int>{};
    const libraryDestinationKey = ValueKey<String>(
      'main_destination_ink_music_library',
    );
    final previous = debugOnRebuildDirtyWidget;
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (element.findAncestorWidgetOfExactType<MobileDockCapsuleContent>() ==
          null) {
        return;
      }
      // The tapped destination legitimately animates its press tint even while
      // the dock is collapsing. Count it separately from untouched icons.
      var isDestinationPressIcon = false;
      if (element.widget is Icon) {
        // The destination ink is an InkResponse subclass, so match its key.
        element.visitAncestorElements((ancestor) {
          isDestinationPressIcon = ancestor.widget.key == libraryDestinationKey;
          return !isDestinationPressIcon;
        });
      }
      final type = isDestinationPressIcon
          ? 'DestinationPressIcon'
          : element.widget.runtimeType.toString();
      rebuilds.update(type, (count) => count + 1, ifAbsent: () => 1);
    };
    for (final expanding in [true, false]) {
      rebuilds.clear();
      final lateRebuildFrames = <String, int>{};
      await tester.tap(
        find.byKey(
          expanding
              ? const ValueKey<String>(
                  'active_session_card_orientation_session',
                )
              : libraryDestinationKey,
        ),
      );
      await tester.pump();
      for (var frame = 0; frame < 22; frame++) {
        if (frame == 11) {
          expect(
            (rebuilds['Icon'] ?? 0) + (rebuilds['DestinationPressIcon'] ?? 0),
            lessThanOrEqualTo(18),
            reason:
                'Icon rebuilt excessively during tap tint / branch change (expanding: $expanding)',
          );
        }
        if (frame >= 11) rebuilds.clear();
        await tester.pump(const Duration(milliseconds: 16));
        if (frame >= 11) {
          for (final type in rebuilds.keys) {
            lateRebuildFrames.update(
              type,
              (count) => count + 1,
              ifAbsent: () => 1,
            );
          }
        }
      }
      // Dock motion must not rebuild untouched icons or the static playback
      // subtree frame by frame.
      for (final type in [
        'Icon',
        'PageView',
        '_ActiveSessionCard',
        '_ActiveSessionCover',
        '_ActiveSessionTitleSubtitle',
      ]) {
        expect(
          lateRebuildFrames[type] ?? 0,
          lessThanOrEqualTo(2),
          reason: '$type rebuilt across animation frames (expanding: $expanding)',
        );
      }
    }
    debugOnRebuildDirtyWidget = previous;
    expect(tester.takeException(), isNull);
  });

  testWidgets('capsule dock toggles between page icons and embedded playback', (
    tester,
  ) async {
    _setPhysicalViewport(tester, const Size(1080, 2400));

    final harness = await _pumpAppShell(tester);

    final destinationInkResponse = tester.widget<InkResponse>(
      find.byKey(const ValueKey<String>('main_destination_ink_nav_settings')),
    );
    expect(destinationInkResponse.highlightColor, Colors.transparent);
    expect(destinationInkResponse.customBorder, isA<StadiumBorder>());
    expect(destinationInkResponse.splashFactory, NoSplash.splashFactory);
    final bottomCapsule = tester.widget<FractionallySizedBox>(
      find.byKey(const ValueKey<String>('mobile_bottom_capsule_panel')),
    );
    expect(bottomCapsule.widthFactor, 1.0);
    final fadeMaskFinder = find.byKey(
      const ValueKey<String>('mobile_bottom_capsule_fade_mask'),
    );
    final fadeMask = tester.widget<AppEdgeFadeMask>(fadeMaskFinder);
    expect(fadeMask.direction, AppEdgeFadeDirection.towardBottom);
    final fadeMaskDecoration = tester.widget<DecoratedBox>(
      find.descendant(of: fadeMaskFinder, matching: find.byType(DecoratedBox)),
    );
    final fadeGradient =
        (fadeMaskDecoration.decoration as BoxDecoration).gradient!
            as LinearGradient;
    final maskTheme = Theme.of(tester.element(fadeMaskFinder));
    expect(fadeGradient.stops, const <double>[0.0, 0.18, 0.42, 0.65, 1.0]);
    expect(fadeGradient.colors.first.a, 0);
    expect(
      fadeGradient.colors.last.a,
      closeTo((maskTheme.brightness == Brightness.dark ? 0.86 : 0.82) * 0.9, 1e-6),
    );
    expect(
      tester.getSize(fadeMaskFinder).height,
      70 + MediaQuery.paddingOf(tester.element(fadeMaskFinder)).bottom,
    );
    expect(
      tester
          .widget<IgnorePointer>(
            find.descendant(
              of: fadeMaskFinder,
              matching: find.byType(IgnorePointer),
            ),
          )
          .ignoring,
      isTrue,
    );
    final playbackCard = find.byKey(
      const ValueKey<String>('active_session_card_orientation_session'),
    );
    final playbackCover = find.byKey(
      const ValueKey<String>('active_session_cover_orientation_session'),
    );
    final menuSurface = find.byKey(
      const ValueKey<String>('mobile_bottom_capsule_surface'),
    );
    final navigation = find.byKey(
      const ValueKey<String>('mobile_dock_navigation'),
    );
    final playback = find.byKey(const ValueKey<String>('mobile_dock_playback'));
    expect(
      tester
          .widget<ActiveSessionCarousel>(find.byType(ActiveSessionCarousel))
          .presentation,
      ActiveSessionCarouselPresentation.embedded,
    );
    expect(tester.getSize(playbackCard), const Size.square(56));
    expect(tester.getSize(playbackCover), const Size.square(48));
    expect(tester.getSize(menuSurface).height, 56);
    expect(
      tester.getCenter(playbackCard),
      Offset(
        tester.getRect(menuSurface).left + 28,
        tester.getRect(menuSurface).center.dy,
      ),
    );
    final collapsedSurfaceRect = tester.getRect(menuSurface);
    final collapsedCoverRect = tester.getRect(playbackCover);
    expect(collapsedCoverRect.left, collapsedSurfaceRect.left + 4);
    expect(collapsedCoverRect.top, collapsedSurfaceRect.top + 4);
    expect(collapsedCoverRect.bottom, collapsedSurfaceRect.bottom - 4);
    expect(tester.getSize(navigation).width, greaterThan(200));
    expect(tester.getSize(playback).width, 56);
    for (final (destination, caption) in const [
      ('show_asmr_one', 'nav_short_online'),
      ('music_library', 'nav_short_local'),
      ('nav_sessions', 'nav_short_playlist'),
      ('nav_my', 'nav_short_my'),
      ('nav_settings', 'nav_settings'),
    ]) {
      final button = find.byKey(ValueKey('main_destination_$destination'));
      final label = find.descendant(
        of: button,
        matching: find.text(harness.language.tr(caption)),
      );
      final icon = find.descendant(
        of: button,
        matching: find.byType(
          destination == 'nav_sessions' ? PlaylistIcon : Icon,
        ),
      );
      expect(label, findsOneWidget);
      final center = tester.getCenter(icon);
      expect(tester.getCenter(label).dx, closeTo(center.dx, 0.1));
      expect(tester.getCenter(label).dy, greaterThan(center.dy));
      final ink = find.byKey(ValueKey('main_destination_ink_$destination'));
      final box = tester.renderObject<RenderBox>(ink);
      final bounds = tester.widget<InkResponse>(ink).getRectCallback(box)!()
          .shift(box.localToGlobal(Offset.zero));
      final highlight = const StadiumBorder().getOuterPath(bounds);
      for (final child in [icon, label]) {
        expect(highlight.contains(tester.getTopLeft(child)), isTrue);
        expect(highlight.contains(tester.getTopRight(child)), isTrue);
        expect(highlight.contains(tester.getBottomLeft(child)), isTrue);
        expect(highlight.contains(tester.getBottomRight(child)), isTrue);
      }
      expect(bounds.bottom - tester.getBottomLeft(label).dy, closeTo(4, 0.1));
      expect(
        tester.widget<Semantics>(button).properties.label,
        harness.language.tr(destination),
      );
    }
    for (final icon in tester.widgetList<Icon>(
      find.descendant(of: navigation, matching: find.byType(Icon)),
    )) {
      expect(
        icon.size,
        closeTo(AppDesignTokens.opticalIconSize(icon.icon, 22), 0.001),
      );
    }
    expect(
      tester
          .widget<PlaylistIcon>(
            find.descendant(of: navigation, matching: find.byType(PlaylistIcon)),
          )
          .size,
      closeTo(22, 0.001),
    );
    final focusedDestination = find.byKey(
      const ValueKey<String>('main_destination_music_library'),
    );
    final anchorDestination = find.byKey(
      const ValueKey<String>('main_destination_show_asmr_one'),
    );
    final trailingDestination = find.byKey(
      const ValueKey<String>('main_destination_nav_settings'),
    );
    final expandedFocusX = tester.getCenter(focusedDestination).dx;
    final expandedAnchorX = tester.getCenter(anchorDestination).dx;
    final expandedTrailingX = tester.getCenter(trailingDestination).dx;
    final navigationRect = tester.getRect(navigation);
    final selectedIndicator = find.byKey(
      const ValueKey<String>('mobile_navigation_indicator'),
    );
    final slotWidth = (navigationRect.width - 12) / 5;
    expect(
      tester.getRect(anchorDestination).left,
      closeTo(navigationRect.left, 0.01),
    );
    expect(
      tester.getRect(trailingDestination).right,
      closeTo(navigationRect.right, 0.01),
    );
    expect(tester.getSize(selectedIndicator).width, closeTo(slotWidth, 0.01));
    Rect globalInkRect(String labelKey) {
      final finder = find.byKey(
        ValueKey<String>('main_destination_ink_$labelKey'),
      );
      final box = tester.renderObject<RenderBox>(finder);
      final local = tester.widget<InkResponse>(finder).getRectCallback(box)!();
      return box.localToGlobal(local.topLeft) & local.size;
    }

    final selectedIndicatorRect = tester.getRect(selectedIndicator);
    final selectedInkRect = globalInkRect('music_library');
    expect(selectedInkRect.left, closeTo(selectedIndicatorRect.left, 0.01));
    expect(selectedInkRect.top, closeTo(selectedIndicatorRect.top, 0.01));
    expect(selectedInkRect.right, closeTo(selectedIndicatorRect.right, 0.01));
    expect(selectedInkRect.bottom, closeTo(selectedIndicatorRect.bottom, 0.01));
    final trailingInkRect = globalInkRect('nav_settings');
    expect(trailingInkRect.right, closeTo(navigationRect.right - 6, 0.01));
    expect(trailingInkRect.width, closeTo(slotWidth, 0.01));
    expect(trailingInkRect.height, closeTo(selectedIndicatorRect.height, 0.01));
    expect(
      tester
          .getCenter(
            find.descendant(
              of: anchorDestination,
              matching: find.byType(Icon),
            ),
          )
          .dx,
      closeTo(navigationRect.left + 6 + slotWidth / 2, 0.01),
    );
    expect(
      tester
          .getCenter(
            find.descendant(
              of: trailingDestination,
              matching: find.byType(Icon),
            ),
          )
          .dx,
      closeTo(navigationRect.right - 6 - slotWidth / 2, 0.01),
    );

    final collapsedCoverCenter = tester.getCenter(playbackCover);
    final playbackInk = find.byKey(
      const ValueKey<String>('active_session_ink_orientation_session_expanded'),
    );
    final collapsedInkElement = tester.element(playbackInk);
    await tester.tap(playbackCard);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      tester.getCenter(anchorDestination).dx,
      inInclusiveRange(expandedAnchorX, tester.getRect(navigation).right),
    );
    expect(
      tester.getCenter(focusedDestination).dx,
      inInclusiveRange(expandedFocusX, tester.getRect(navigation).right),
    );
    expect(
      tester.getCenter(trailingDestination).dx,
      inInclusiveRange(
        expandedTrailingX - 0.01,
        tester.getRect(navigation).right,
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester.getSize(selectedIndicator).height,
      kActiveSessionCarouselDockHeight - 12,
    );
    expect(tester.getSize(selectedIndicator).width, greaterThan(0));
    expect(tester.element(playbackInk), same(collapsedInkElement));
    final transitioningCoverCenter = tester.getCenter(playbackCover);
    expect(transitioningCoverCenter.dx, closeTo(collapsedCoverCenter.dx, 0.1));
    expect(
      tester.getRect(navigation).contains(tester.getCenter(trailingDestination)),
      isTrue,
    );
    expect(
      transitioningCoverCenter.dx,
      closeTo(tester.getRect(menuSurface).left + 28, 0.1),
    );
    await tester.pump(const Duration(milliseconds: 210));
    expect(
      tester.getSize(selectedIndicator),
      const Size.square(kActiveSessionCarouselDockHeight - 12),
    );
    final focusedLabel = find.descendant(
      of: focusedDestination,
      matching: find.byType(Text),
    );
    final highlight = tester.getRect(selectedIndicator);
    expect(highlight.bottom - tester.getBottomLeft(focusedLabel).dy, closeTo(4, 0.1));
    expect(const StadiumBorder().getOuterPath(highlight).contains(
      tester.getBottomRight(focusedLabel),
    ), isTrue);
    expect(tester.getSize(navigation).width, closeTo(56, 0.1));
    expect(tester.getSize(playback).width, greaterThan(200));
    expect(tester.getRect(playbackCard).top, tester.getRect(menuSurface).top);
    expect(
      tester.getRect(playbackCard).bottom,
      tester.getRect(menuSurface).bottom,
    );
    expect(
      tester.getRect(playbackCard).right,
      tester.getRect(menuSurface).right - 56,
    );
    expect(
      tester
          .widget<ClipRRect>(
            find.byKey(const ValueKey<String>('mobile_dock_playback_viewport')),
          )
          .borderRadius,
      BorderRadius.circular(kActiveSessionCarouselDockHeight / 2),
    );
    expect(
      tester.getCenter(
        find.byKey(
          const ValueKey<String>('main_destination_ink_music_library'),
        ),
      ),
      Offset(
        tester.getRect(menuSurface).right - 28,
        tester.getRect(menuSurface).center.dy,
      ),
    );
    expect(
      tester
          .widget<ActiveSessionCarousel>(find.byType(ActiveSessionCarousel))
          .presentation,
      ActiveSessionCarouselPresentation.embedded,
    );
    expect(
      find.byKey(const ValueKey<String>('main_destination_music_library')),
      findsOneWidget,
    );
    expect(trailingDestination, findsNothing);

    await tester.tap(
      find.byKey(const ValueKey<String>('main_destination_ink_music_library')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      tester.getCenter(focusedDestination).dx,
      inInclusiveRange(expandedFocusX, tester.getRect(navigation).right),
    );
    expect(trailingDestination, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 90));
    expect(
      tester.getCenter(trailingDestination).dx,
      greaterThan(tester.getCenter(focusedDestination).dx),
    );
    await tester.pump(const Duration(milliseconds: 210));
    expect(tester.getSize(navigation).width, greaterThan(200));
    expect(tester.getSize(playback).width, closeTo(56, 0.1));
    expect(
      tester.getCenter(focusedDestination).dx,
      closeTo(expandedFocusX, 0.1),
    );
    expect(
      tester.getCenter(trailingDestination).dx,
      closeTo(expandedTrailingX, 0.1),
    );
  });

  testWidgets('narrow dock captions follow the interface language', (tester) async {
    setTestViewport(tester, const Size(320, 720));
    final harness = await _pumpAppShell(tester);
    for (final language in AppLanguage.values) {
      await harness.language.setLanguage(language);
      await _pumpMainScreenAnimations(tester);
      final button = find.byKey(const ValueKey('main_destination_show_asmr_one'));
      final caption = find.descendant(
        of: button,
        matching: find.text(harness.language.tr('nav_short_online')),
      );
      expect(caption, findsOneWidget);
      final bounds = tester.getRect(button);
      expect(bounds.contains(tester.getTopLeft(caption)), isTrue);
      expect(bounds.contains(tester.getBottomRight(caption)), isTrue);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('dock captions scale uniformly and stay inside stadium path under large bold text', (
    tester,
  ) async {
    setTestViewport(tester, const Size(390, 820));
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(boldText: true);
    addTearDown(() {
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    });
    final harness = await _pumpAppShell(tester);
    await harness.language.setLanguage(AppLanguage.en);
    await _pumpMainScreenAnimations(tester);

    final fontSizes = <double>{};
    for (final (destination, caption) in const [
      ('show_asmr_one', 'nav_short_online'),
      ('music_library', 'nav_short_local'),
      ('nav_sessions', 'nav_short_playlist'),
      ('nav_my', 'nav_short_my'),
      ('nav_settings', 'nav_settings'),
    ]) {
      final button = find.byKey(ValueKey('main_destination_$destination'));
      final labelFinder = find.descendant(
        of: button,
        matching: find.text(harness.language.tr(caption)),
      );
      expect(labelFinder, findsOneWidget);
      // No per-label FittedBox scaling so rendered scale matches declared size.
      expect(
        find.ancestor(of: labelFinder, matching: find.byType(FittedBox)),
        findsNothing,
      );
      final textWidget = tester.widget<Text>(labelFinder);
      fontSizes.add(textWidget.style!.fontSize!);
      final ink = find.byKey(ValueKey('main_destination_ink_$destination'));
      final box = tester.renderObject<RenderBox>(ink);
      final bounds = tester.widget<InkResponse>(ink).getRectCallback(box)!()
          .shift(box.localToGlobal(Offset.zero));
      final highlight = const StadiumBorder().getOuterPath(bounds);
      expect(highlight.contains(tester.getTopLeft(labelFinder)), isTrue);
      expect(highlight.contains(tester.getTopRight(labelFinder)), isTrue);
      expect(highlight.contains(tester.getBottomLeft(labelFinder)), isTrue);
      expect(highlight.contains(tester.getBottomRight(labelFinder)), isTrue);
    }
    expect(fontSizes.length, 1);

    // Verify Chinese short captions (2 chars each) actually scale above 11px
    // under 1.5x text scale while staying inside their stadium path.
    await harness.language.setLanguage(AppLanguage.zh);
    await _pumpMainScreenAnimations(tester);
    final zhFontSizes = <double>{};
    for (final (destination, caption) in const [
      ('show_asmr_one', 'nav_short_online'),
      ('music_library', 'nav_short_local'),
      ('nav_sessions', 'nav_short_playlist'),
      ('nav_my', 'nav_short_my'),
      ('nav_settings', 'nav_settings'),
    ]) {
      final button = find.byKey(ValueKey('main_destination_$destination'));
      final labelFinder = find.descendant(
        of: button,
        matching: find.text(harness.language.tr(caption)),
      );
      zhFontSizes.add(tester.widget<Text>(labelFinder).style!.fontSize!);
      final ink = find.byKey(ValueKey('main_destination_ink_$destination'));
      final box = tester.renderObject<RenderBox>(ink);
      final bounds = tester.widget<InkResponse>(ink).getRectCallback(box)!()
          .shift(box.localToGlobal(Offset.zero));
      final highlight = const StadiumBorder().getOuterPath(bounds);
      expect(highlight.contains(tester.getBottomLeft(labelFinder)), isTrue);
      expect(highlight.contains(tester.getBottomRight(labelFinder)), isTrue);
    }
    expect(zhFontSizes.length, 1);
    expect(zhFontSizes.single, greaterThan(11.0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('capsule icons share the ASMR collapse path for every focus', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    setTestViewport(tester, const Size(390, 820));
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await _pumpAppShell(tester);

    const destinations = <String, IconData?>{
      'show_asmr_one': Icons.cloud_rounded,
      'music_library': Icons.library_music_rounded,
      'nav_sessions': null,
      'nav_my': Icons.person_rounded,
      'nav_settings': Icons.settings_rounded,
    };
    final navigation = find.byKey(
      const ValueKey<String>('mobile_dock_navigation'),
    );
    List<double> iconPositions() {
      final left = tester.getRect(navigation).left;
      return [
        for (final label in destinations.keys)
          if (find
              .byKey(ValueKey('main_destination_$label'))
              .evaluate()
              .isNotEmpty)
            tester
                    .getCenter(find.byKey(ValueKey('main_destination_$label')))
                    .dx -
                left,
      ]..sort();
    }

    Future<List<List<double>>> sampleMotion() async {
      final frames = [iconPositions()];
      for (var frame = 0; frame < 12; frame++) {
        await tester.pump(const Duration(milliseconds: 30));
        frames.add(iconPositions());
      }
      return frames;
    }

    void expectSamePath(
      List<List<double>> actual,
      List<List<double>> expected,
    ) {
      expect(actual.length, expected.length);
      for (var frame = 0; frame < actual.length; frame++) {
        expect(
          actual[frame],
          orderedEquals(expected[frame].map((x) => closeTo(x, 0.1))),
        );
      }
    }

    List<List<double>>? asmrCollapse;
    List<List<double>>? asmrExpand;
    for (final entry in destinations.entries) {
      tester
          .widget<InkResponse>(
            find.byKey(ValueKey('main_destination_ink_${entry.key}')),
          )
          .onTap!();
      await _pumpMainScreenAnimations(tester);
      await tester.tap(
        find.byKey(const ValueKey('active_session_card_orientation_session')),
      );
      await tester.pump();
      final collapse = await sampleMotion();
      final focused = find.byKey(ValueKey('main_destination_${entry.key}'));
      expect(tester.widget<Semantics>(focused).properties.selected, isTrue);
      expect(
        find.descendant(
          of: navigation,
          matching: entry.value != null
              ? find.byType(Icon)
              : find.byType(PlaylistIcon),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: focused,
          matching: entry.value != null
              ? find.byIcon(entry.value!)
              : find.byType(PlaylistIcon),
        ),
        findsOneWidget,
      );
      if (entry.value == null) {
        expect(
          tester
              .widget<PlaylistIcon>(
                find.descendant(
                  of: focused,
                  matching: find.byType(PlaylistIcon),
                ),
              )
              .filled,
          isTrue,
        );
      }
      expect(
        tester.getCenter(focused).dx,
        tester.getRect(navigation).left + 28,
      );
      await tester.tap(focused);
      await tester.pump();
      // While expansion begins, the remaining icon still belongs to its page.
      tester
          .widget<InkResponse>(
            find.byKey(ValueKey('main_destination_ink_${entry.key}')),
          )
          .onTap!();
      await tester.pump();
      expect(tester.widget<Semantics>(focused).properties.selected, isTrue);
      final expand = await sampleMotion();
      expect(expand.last.length, destinations.length);
      if (asmrCollapse == null) {
        asmrCollapse = collapse;
        asmrExpand = expand;
      } else {
        expectSamePath(collapse, asmrCollapse);
        expectSamePath(expand, asmrExpand!);
      }
    }
    debugDefaultTargetPlatformOverride = null;
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'capsule dock slides circular playback in and out at a fixed size',
    (tester) async {
      _setPhysicalViewport(tester, const Size(1080, 2400));

      final harness = await _pumpAppShell(
        tester,
        includePlaybackSession: false,
      );
      final navigation = find.byKey(
        const ValueKey<String>('mobile_dock_navigation'),
      );
      final playback = find.byKey(
        const ValueKey<String>('mobile_dock_playback'),
      );
      var cover = find.byKey(
        const ValueKey<String>('active_session_cover_anim_test_session'),
      );

      expect(playback, findsNothing);
      final initialNavWidth = tester.getSize(navigation).width;
      final initialNavRect = tester.getRect(navigation);
      expect(initialNavWidth, greaterThan(200));

      final session = _createSession(id: 'anim_test_session', currentTrackPath: '/audio/anim_test.mp3', state: const PlayerState(true, ProcessingState.ready));
      final nextSession = _createSession(id: 'anim_next_session', currentTrackPath: '/audio/anim_next.mp3', state: const PlayerState(true, ProcessingState.ready));

      harness.playbackService.registerSession(session);
      _syncSessions(harness.playbackService, <PlaybackSession>[session], focusedSessionId: session.id, playingSessionCount: 1);

      // Let stream deliver and trigger forward animation
      await tester.pump(const Duration(milliseconds: 16));
      expect(playback, findsOneWidget);

      var previousCoverX = tester.getCenter(cover).dx;
      for (var frame = 0; frame < 18; frame++) {
        if (frame == 2) {
          harness.playbackService.registerSession(nextSession);
          _syncSessions(harness.playbackService, <PlaybackSession>[session, nextSession], focusedSessionId: nextSession.id, playingSessionCount: 2);
          ProviderScope.containerOf(tester.element(find.byType(MainScreen)))
              .read(playlistUiControllerProvider)
              .requestCarouselSnap(nextSession.id);
          await tester.pump();
          await tester.pump();
          cover = find.byKey(
            const ValueKey<String>('active_session_cover_anim_next_session'),
          );
        }
        await tester.pump(const Duration(milliseconds: 16));
        final coverRect = tester.getRect(cover);
        final playbackRect = tester.getRect(playback);
        expect(tester.getSize(playback), const Size.square(56));
        expect(coverRect.width, closeTo(48, 0.001));
        expect(coverRect.height, closeTo(48, 0.001));
        expect(coverRect.left, closeTo(playbackRect.left + 4, 0.1));
        expect(coverRect.center.dx, greaterThanOrEqualTo(previousCoverX - 0.1));
        previousCoverX = coverRect.center.dx;
        if (frame == 8) {
          final midNavWidth = tester.getSize(navigation).width;
          expect(midNavWidth, greaterThan(initialNavWidth - 56));
          expect(midNavWidth, lessThan(initialNavWidth));
          expect(
            playbackRect.right,
            closeTo(tester.getRect(navigation).left, 0.5),
          );
          expect(playbackRect.left, lessThan(initialNavRect.left));
          expect(playbackRect.left, greaterThan(initialNavRect.left - 56));
          expect(playbackRect.center.dy, initialNavRect.center.dy);
        }
      }

      expect(
        find.ancestor(of: cover, matching: find.byType(Opacity)),
        findsNothing,
      );

      expect(tester.getSize(playback).width, closeTo(56, 0.1));
      expect(
        tester.getRect(playback).left,
        closeTo(initialNavRect.left, 0.5),
      );
      expect(
        tester.getSize(navigation).width,
        closeTo(initialNavWidth - 56, 0.5),
      );

      harness.playbackService.removeSessions([session.id, nextSession.id]);
      _syncSessions(harness.playbackService, const <PlaybackSession>[]);

      // Let stream deliver and trigger reverse animation
      await tester.pump(const Duration(milliseconds: 16));
      expect(playback, findsOneWidget);

      previousCoverX = tester.getCenter(cover).dx;
      for (var frame = 0; frame < 19; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (frame == 18) break;
        final coverRect = tester.getRect(cover);
        final playbackRect = tester.getRect(playback);
        expect(tester.getSize(playback), const Size.square(56));
        expect(coverRect.width, closeTo(48, 0.001));
        expect(coverRect.height, closeTo(48, 0.001));
        expect(coverRect.left, closeTo(playbackRect.left + 4, 0.1));
        expect(coverRect.center.dx, lessThanOrEqualTo(previousCoverX + 0.1));
        previousCoverX = coverRect.center.dx;
        expect(
          playbackRect.right,
          closeTo(tester.getRect(navigation).left, 0.5),
        );
        expect(playbackRect.center.dy, initialNavRect.center.dy);
      }
      expect(playback, findsNothing);
      expect(tester.getSize(navigation).width, closeTo(initialNavWidth, 0.5));
    },
  );

  testWidgets('mobile playback dock restores its layout on app restart', (
    tester,
  ) async {
    setTestViewport(tester, const Size(390, 820));
    await _pumpAppShell(tester);
    final card = find.byKey(const ValueKey('mobile_dock_playback'));
    final menu = find.byKey(const ValueKey('mobile_dock_navigation'));
    await tester.tap(card);
    await tester.pumpAndSettle();
    final expanded = tester.getRect(card);
    expect(expanded.width, greaterThan(expanded.height));
    await tester.longPress(card);
    await tester.pumpAndSettle();
    final raised = tester.getRect(card);
    expect(raised.bottom, closeTo(tester.getRect(menu).top, 0.01));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await _pumpAppShell(tester);
    await tester.pumpAndSettle();
    expect(tester.getRect(card), raised);

    await tester.longPress(card);
    await tester.pumpAndSettle();
    expect(tester.getRect(card), expanded);
    UiInteractionCoordinator.instance.finishInteractionsForTest();
    await tester.pump();
  });

  testWidgets('long press moves the mobile dock without remounting the cover', (
    tester,
  ) async {
    setTestViewport(tester, const Size(390, 820));
    await _pumpAppShell(tester);
    final card = find.byKey(const ValueKey('mobile_dock_playback'));
    final surface = find.byKey(const ValueKey('mobile_bottom_capsule_surface'));
    final cover = find.byKey(
      const ValueKey('active_session_cover_orientation_session'),
    ).hitTestable();
    final mask = find.byKey(const ValueKey('mobile_bottom_capsule_fade_mask'));
    final visibleCard = find.ancestor(
      of: cover,
      matching: find.byKey(
        const ValueKey('active_session_card_orientation_session'),
      ),
    );
    final playButton = find.descendant(
      of: visibleCard,
      matching: find.byType(IconButton),
    );
    final textViewport = find.descendant(
      of: visibleCard,
      matching: find.byKey(const ValueKey('active_session_title_overflow_box')),
    );
    final coverElement = tester.element(cover);
    final inline = tester.getRect(card);
    final surfaceRight = tester.getRect(surface).right;
    final maskTop = tester.getRect(mask).top;
    Future<void> openTab(String destination) async {
      await tester.tap(find.byKey(ValueKey('main_destination_$destination')));
      await _pumpMainScreenAnimations(tester);
      await _waitForAppShellInteractionIdle(tester);
    }

    await openTab('nav_settings');
    await openTab('music_library');
    final retainedSettings = tester.element(
      find.byType(SettingsTab, skipOffstage: false),
    );
    expect(find.byType(LibraryTab).hitTestable(), findsOneWidget);
    var shellRebuilds = 0;
    var hiddenSettingsRebuilds = 0;
    final previousRebuildCallback = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previousRebuildCallback?.call(element, builtOnce);
      if (element.widget is MainScreen) shellRebuilds++;
      if (identical(element, retainedSettings)) hiddenSettingsRebuilds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previousRebuildCallback);
    for (final raising in [true, false]) {
      final textWidth = tester.widget<OverflowBox>(textViewport).maxWidth;
      var previous = tester.getRect(card);
      await tester.longPress(card);
      await tester.pump();

      for (var frame = 0; frame < 29; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (frame == 10) {
          expect(tester.widget<AppDockPanel>(surface).blurSigma, 8);
        }
        final current = tester.getRect(card);
        expect(
          current.top,
          raising
              ? lessThanOrEqualTo(previous.top)
              : greaterThanOrEqualTo(previous.top),
        );
        expect(
          current.width,
          raising
              ? greaterThanOrEqualTo(previous.width)
              : lessThanOrEqualTo(previous.width),
        );
        expect((current.top - previous.top).abs(), lessThan(4));
        expect(tester.element(cover), same(coverElement));
        expect(tester.getRect(cover).left, closeTo(current.left + 4, 0.01));
        if (raising || current.width > inline.width) {
          // The collapsed clip hides the play button completely.
          expect(
            tester.getRect(playButton).right,
            closeTo(surfaceRight - 6, 0.01),
            reason: 'raising=$raising, frame=$frame, card=$current',
          );
        }
        expect(
          tester.getRect(mask).top - maskTop,
          closeTo(current.top - inline.top, 0.01),
        );
        if (frame < 26) {
          expect(
            tester.widget<OverflowBox>(textViewport).maxWidth,
            textWidth,
            reason: 'raising=$raising, frame=$frame, card=$current',
          );
        }
        previous = current;
      }
      expect(
        previous.top,
        closeTo(inline.top - (raising ? inline.height : 0), 0.01),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<AppDockPanel>(surface).blurSigma, 16);
      expect(hiddenSettingsRebuilds, 0);
      if (raising) {
        final raisedInset = MobileOverlayInset.of(
          tester.element(find.byType(LibraryTab)),
        );
        await openTab('nav_settings');
        expect(tester.element(find.byType(SettingsTab)), same(retainedSettings));
        expect(MobileOverlayInset.of(retainedSettings), raisedInset);
        await openTab('music_library');
        hiddenSettingsRebuilds = 0;
      }
    }
    expect(tester.getRect(card), inline);
    expect(shellRebuilds, 0);
    UiInteractionCoordinator.instance.finishInteractionsForTest();
    await tester.pump();
  });

  testWidgets('raised home playback ink stays inside the capsule', (
    tester,
  ) async {
    setTestViewport(tester, const Size(390, 820));
    final captureKey = GlobalKey();
    await _pumpAppShell(tester, captureKey: captureKey);
    final card = find.byKey(const ValueKey('mobile_dock_playback'));
    await tester.longPress(card);
    await tester.pumpAndSettle();
    final bounds = tester.getRect(card);
    final inside = bounds.centerLeft + const Offset(100, 0);
    final leftCorner = bounds.bottomLeft + const Offset(1, -2);
    final rightCorner = bounds.bottomRight + const Offset(-6, -8);

    Future<List<int>> sampleInk() async =>
        (await tester.runAsync(() async {
          final capture = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(captureKey),
          );
          final image = await capture.toImage();
          try {
            final bytes = (await image.toByteData())!;
            final colors = <int>[];
            for (final point in [inside, leftCorner, rightCorner]) {
              final local = capture.globalToLocal(point);
              colors.add(
                bytes.getUint32(
                  (local.dy.floor() * image.width + local.dx.floor()) * 4,
                ),
              );
            }
            return colors;
          } finally {
            image.dispose();
          }
        }))!;

    final rest = await sampleInk();
    final gesture = await tester.startGesture(inside);
    await tester.pump(const Duration(milliseconds: 110));
    await tester.pump(const Duration(milliseconds: 210));
    final pressed = await sampleInk();
    await gesture.cancel();
    await tester.pumpAndSettle();

    expect(pressed[0], isNot(rest[0]));
    expect(pressed[1], rest[1]);
    expect(pressed[2], rest[2]);
  });

  testWidgets('raised dock slides horizontally in the upper row', (
    tester,
  ) async {
    setTestViewport(tester, const Size(390, 820));
    final harness = await _pumpAppShell(tester, includePlaybackSession: false);
    final session = _createSession(id: 'raised_slide_session', currentTrackPath: '/audio/raised.mp3', state: const PlayerState(true, ProcessingState.ready));
    void setPlayback(bool active) {
      if (active) {
        harness.playbackService.registerSession(session);
      } else {
        harness.playbackService.removeSessions([session.id]);
      }
      _syncSessions(harness.playbackService, active ? [session] : [], focusedSessionId: active ? session.id : null, playingSessionCount: active ? 1 : 0);
    }

    final card = find.byKey(const ValueKey('mobile_dock_playback'));
    final menu = find.byKey(const ValueKey('mobile_dock_navigation'));
    final surface = find.byKey(const ValueKey('mobile_bottom_capsule_surface'));
    setPlayback(true);
    await tester.pumpAndSettle();
    await tester.longPress(card);
    await tester.pumpAndSettle();
    final raisedRect = tester.getRect(card);
    expect(raisedRect.bottom, closeTo(tester.getRect(menu).top, 0.01));

    setPlayback(false);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final exiting = tester.getRect(card);
    expect(exiting.left, lessThan(raisedRect.left));
    expect(exiting.top, closeTo(raisedRect.top, 0.01));
    expect(exiting.width, raisedRect.width);
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    expect(tester.getRect(surface).height, tester.getRect(menu).height);

    setPlayback(true);
    await tester.pump(const Duration(milliseconds: 16));
    final offscreen = tester.getRect(card);
    expect(offscreen.right, closeTo(tester.getRect(surface).left, 0.01));
    expect(offscreen.top, closeTo(raisedRect.top, 0.01));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final entering = tester.getRect(card);
    expect(entering.left, greaterThan(offscreen.left));
    expect(entering.left, lessThan(raisedRect.left));
    expect(entering.top, closeTo(raisedRect.top, 0.01));
    await tester.pumpAndSettle();
    expect(tester.getRect(card), raisedRect);
    UiInteractionCoordinator.instance.finishInteractionsForTest();
    await tester.pump();
  });

  for (final (platform, size, preparationDelay) in [
    (TargetPlatform.android, const Size(390, 820), 96),
    (TargetPlatform.android, const Size(390, 820), 640),
    (TargetPlatform.android, const Size(1280, 800), 96),
    (TargetPlatform.android, const Size(1280, 800), 640),
    (TargetPlatform.windows, const Size(1280, 800), 96),
    (TargetPlatform.windows, const Size(1280, 800), 640),
  ]) {
    testWidgets(
      'menu playback remains visible between cold preparation and play ($platform, $size, $preparationDelay ms)',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        setTestViewport(tester, size);
        final harness = await _pumpAppShell(
          tester,
          includePlaybackSession: false,
        );
        final session = _createSession(id: 'cold_menu_session', currentTrackPath: '/audio/cold_menu.mp3', state: const PlayerState(false, ProcessingState.idle));
        final preparation = session.beginPreparation(
          showLoading: true,
          autoPlay: true,
        );
        harness.playbackService.registerSession(session);
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(Duration(milliseconds: preparationDelay));
        final carousel = find.byType(ActiveSessionCarousel);
        final carouselState = tester.state(carousel);
        final cover = find.byKey(
          const ValueKey<String>('active_session_cover_cold_menu_session'),
        );
        var previousX = tester.getCenter(cover).dx;
        final portrait = size.width < size.height;

        // Native prepare returns paused/idle before play creates its player.
        // Check preparation both before and after the loading indicator delay.
        session.finishPreparation(
          preparation.generation,
          prepared: true,
          autoPlay: true,
        );
        harness.playbackService.publishSession(session);
        await tester.pump(const Duration(milliseconds: 16));
        expect(session.isLoading, false);
        expect(carousel, findsOneWidget);

        void expectStableCard() {
          expect(tester.state(carousel), same(carouselState));
          final dimension = !portrait && platform == TargetPlatform.android
              ? 52.0
              : 48.0;
          expect(tester.getSize(cover), Size.square(dimension));
          final x = tester.getCenter(cover).dx;
          if (portrait) {
            expect(x, greaterThanOrEqualTo(previousX - 0.1));
          } else {
            expect(x, closeTo(previousX, 0.1));
          }
          previousX = x;
        }

        expectStableCard();
        session.beginTransportCommand(commandId: 1, playing: true);
        expect(session.isPlaybackLoading, false);
        harness.playbackService.publishSession(session);
        for (var frame = 0; frame < 8; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expectStableCard();
        }
        for (final processing in [
          ProcessingState.loading,
          ProcessingState.buffering,
          ProcessingState.ready,
        ]) {
          session.setOptimisticState(
            playing: true,
            processingState: processing,
          );
          harness.playbackService.publishSession(session);
          await tester.pump(const Duration(milliseconds: 16));
          expectStableCard();
        }
        await tester.pump(PlaybackSession.loadingIndicatorThreshold);
        expectStableCard();
        debugDefaultTargetPlatformOverride = null;
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('unrelated routes do not show a routed playback dock', (
    tester,
  ) async {
    _setPhysicalViewport(tester, const Size(1080, 2400));

    await _pumpAppShell(tester);
    final mainDockRect = tester.getRect(
      find.byKey(const ValueKey<String>('mobile_bottom_capsule_surface')),
    );
    double detailBottomInset = 0;
    final navigator = Navigator.of(tester.element(find.byType(MainScreen)));
    final unrelatedRoute = navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('routed_playback_dock')),
      findsNothing,
    );
    navigator.pop();
    await unrelatedRoute;
    await tester.pump();
    await tester.pump();

    final routeFuture = navigator.push<void>(
      buildAppPageRoute<void>(
        context: navigator.context,
        settings: const RouteSettings(name: workDetailRouteName),
        child: Builder(
          builder: (context) {
            detailBottomInset = MobileOverlayInset.of(context);
            return const Scaffold(
              key: ValueKey<String>('test_detail_route'),
              body: SizedBox.expand(),
            );
          },
        ),
      ),
    );

    await tester.pump();
    await tester.pump();
    final routeDock = find.byKey(
      const ValueKey<String>('routed_playback_dock'),
    );
    final retainedRouteDock = find.byKey(
      const ValueKey<String>('routed_playback_dock'),
      skipOffstage: false,
    );
    final routeDockInteraction = find.byKey(
      const ValueKey<String>('routed_playback_dock_interaction'),
      skipOffstage: false,
    );
    final hiddenRouteDock = find.ancestor(
      of: retainedRouteDock,
      matching: find.byWidgetPredicate(
        (widget) => widget is Opacity && widget.opacity == 0,
        skipOffstage: false,
      ),
    );
    final routeWidth = find.byKey(
      const ValueKey<String>('routed_playback_dock_width'),
    );
    final routeCover = find.descendant(
      of: routeDock,
      matching: find.byKey(
        const ValueKey<String>('active_session_cover_orientation_session'),
      ),
    );
    expect(routeDock, findsOneWidget);
    expect(hiddenRouteDock, findsNothing);
    expect(tester.getSize(routeWidth).width, 56);
    expect(detailBottomInset, greaterThan(56));
    final routeMediaQuery = MediaQuery.of(tester.element(routeDock));
    expect(
      tester.getRect(routeDock).bottom,
      routeMediaQuery.size.height -
          (routeMediaQuery.padding.bottom > 12
              ? routeMediaQuery.padding.bottom
              : 12),
    );
    final routeCoverRect = tester.getRect(routeCover);
    final routeDockRect = tester.getRect(routeDock);
    expect(routeCoverRect.right, routeDockRect.right - 4);
    expect(routeCoverRect.top, routeDockRect.top + 4);
    expect(routeCoverRect.bottom, routeDockRect.bottom - 4);
    expect(
      find.descendant(
        of: routeDock,
        matching: find.byKey(
          const ValueKey<String>('main_destination_music_library'),
        ),
      ),
      findsNothing,
    );
    final collapsedCenter = tester.getCenter(routeCover);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    final enteringWidth = tester.getSize(routeWidth).width;
    expect(enteringWidth, greaterThan(56));
    expect(tester.getCenter(routeCover).dx, closeTo(collapsedCenter.dx, 0.01));

    await tester.pump(const Duration(milliseconds: 210));
    final expandedWidth = tester.getSize(routeWidth).width;
    final routeDockElement = tester.element(routeDock);
    expect(expandedWidth, greaterThan(200));
    expect(tester.getSize(routeDock).width, closeTo(mainDockRect.width, 0.01));
    expect(tester.getRect(routeDock).left, closeTo(mainDockRect.left, 0.01));
    expect(tester.getRect(routeDock).right, closeTo(mainDockRect.right, 0.01));

    final rootOverlayInset = find.byType(MobileOverlayInset).first;
    final reservedDetailInset = tester
        .widget<MobileOverlayInset>(rootOverlayInset)
        .bottomInset;
    final detailRoute = find.byKey(
      const ValueKey<String>('test_detail_route'),
      skipOffstage: false,
    );
    final detailRectBeforePlayback = tester.getRect(detailRoute);
    unawaited(
      navigator.push<void>(
        buildSessionDetailRoute(sessionId: 'orientation_session'),
      ),
    );
    await tester.idle();
    await tester.pump();
    final playbackDetail = find.byType(SessionDetailPage, skipOffstage: false);
    expect(playbackDetail, findsOneWidget);
    final detailContent = find.byKey(
      const ValueKey('session_detail_content_cache'),
      skipOffstage: false,
    );
    final detailFade = find
        .ancestor(
          of: detailContent,
          matching: find.byType(AppPreparedFadeTransition, skipOffstage: false),
        )
        .first;
    expect(tester.widget<FadeTransition>(detailFade).opacity.value, 0);
    final firstFramePaintOrder = find
        .byWidgetPredicate((_) => true, skipOffstage: false)
        .evaluate()
        .map((element) => element.widget)
        .toList(growable: false);
    expect(
      firstFramePaintOrder.indexOf(tester.widget(retainedRouteDock)),
      lessThan(firstFramePaintOrder.indexOf(tester.widget(playbackDetail))),
      reason: 'The dock must stay behind playback detail from its first frame.',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    expect(
      tester.widget<FadeTransition>(detailFade).opacity.value,
      inExclusiveRange(0, 1),
    );
    expect(tester.getTopLeft(detailContent).dy, greaterThan(0));
    expect(tester.widget<MobileOverlayInset>(rootOverlayInset).bottomInset, 0);
    expect(tester.getRect(detailRoute), detailRectBeforePlayback);
    expect(routeDock, findsOneWidget);
    expect(retainedRouteDock, findsOneWidget);
    expect(tester.element(retainedRouteDock), same(routeDockElement));
    expect(tester.widget<IgnorePointer>(routeDockInteraction).ignoring, isTrue);
    expect(hiddenRouteDock, findsNothing);
    final playbackDetailPaintOrder = tester.allWidgets.toList(growable: false);
    expect(
      playbackDetailPaintOrder.indexOf(tester.widget(retainedRouteDock)),
      lessThan(playbackDetailPaintOrder.indexOf(tester.widget(playbackDetail))),
    );

    navigator.pop();
    await tester.pump();
    expect(
      tester.widget<MobileOverlayInset>(rootOverlayInset).bottomInset,
      reservedDetailInset,
    );
    expect(tester.getRect(detailRoute), detailRectBeforePlayback);
    expect(routeDock, findsOneWidget);
    expect(tester.widget<IgnorePointer>(routeDockInteraction).ignoring, isTrue);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(
      tester.widget<IgnorePointer>(routeDockInteraction).ignoring,
      isFalse,
    );
    expect(hiddenRouteDock, findsNothing);
    expect(tester.getSize(routeWidth).width, closeTo(expandedWidth, 0.1));

    final coveringRouteFuture = navigator.push<void>(
      PageRouteBuilder<void>(
        pageBuilder: (_, _, _) => const Scaffold(
          key: ValueKey<String>('test_covering_route'),
          body: SizedBox.expand(),
        ),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
    await tester.pump();
    await tester.pump();
    final enteringCoveringRoute = find.byKey(
      const ValueKey<String>('test_covering_route'),
    );
    final enteringPaintOrder = tester.allWidgets.toList(growable: false);
    expect(tester.element(retainedRouteDock), same(routeDockElement));
    expect(hiddenRouteDock, findsNothing);
    expect(
      enteringPaintOrder.indexOf(tester.widget(retainedRouteDock)),
      lessThan(
        enteringPaintOrder.indexOf(tester.widget(enteringCoveringRoute)),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<MobileOverlayInset>(rootOverlayInset).bottomInset, 0);
    expect(retainedRouteDock, findsOneWidget);
    expect(tester.element(retainedRouteDock), same(routeDockElement));
    expect(tester.widget<IgnorePointer>(routeDockInteraction).ignoring, isTrue);
    expect(hiddenRouteDock, findsNothing);

    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final coveringRoute = find.byKey(
      const ValueKey<String>('test_covering_route'),
    );
    expect(coveringRoute, findsOneWidget);
    expect(tester.element(retainedRouteDock), same(routeDockElement));
    expect(tester.widget<IgnorePointer>(routeDockInteraction).ignoring, isTrue);
    expect(hiddenRouteDock, findsNothing);
    await tester.pump(const Duration(milliseconds: 250));
    await coveringRouteFuture;
    await tester.pump();
    await tester.pump();
    expect(
      tester.widget<MobileOverlayInset>(rootOverlayInset).bottomInset,
      reservedDetailInset,
    );
    expect(
      find.byKey(const ValueKey<String>('test_covering_route')),
      findsNothing,
    );
    expect(
      tester.widget<IgnorePointer>(routeDockInteraction).ignoring,
      isFalse,
    );
    expect(hiddenRouteDock, findsNothing);
    expect(tester.getSize(routeWidth).width, closeTo(expandedWidth, 0.1));

    navigator.pop();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    expect(tester.getSize(routeWidth).width, lessThan(expandedWidth));
    expect(tester.getSize(routeWidth).width, greaterThan(48));
    expect(
      tester.getCenter(routeCover).dx,
      closeTo(collapsedCenter.dx, 0.01),
    );
    expect(routeDock, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 60));
    expect(routeDock, findsOneWidget);
    await routeFuture;
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(routeDock, findsNothing);
    expect(
      find.byKey(const ValueKey<String>('mobile_bottom_capsule_surface')),
      findsOneWidget,
    );
    // Navigation releases its idle protection after the final route frame.
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets(
    'playback menus keep the work detail dock behind playback detail',
    (tester) async {
      _setPhysicalViewport(tester, const Size(1800, 2400));

      final track = MusicTrack(
        path: '/audio/work/first.mp3',
        displayName: 'First track',
        groupKey: '/audio/work',
        groupTitle: 'Work',
        groupSubtitle: 'Work',
        isSingle: false,
      );
      final sibling = MusicTrack(
        path: '/audio/work/second.mp3',
        displayName: 'Second track',
        groupKey: '/audio/work',
        groupTitle: 'Work',
        groupSubtitle: 'Work',
        isSingle: false,
      );
      final harness = await _pumpAppShell(
        tester,
        playbackTrack: track,
        extraPlaybackTracks: [sibling],
      );
      final navigator = Navigator.of(tester.element(find.byType(MainScreen)));
      unawaited(
        navigator.push<void>(
          buildAppPageRoute<void>(
            context: navigator.context,
            settings: const RouteSettings(name: workDetailRouteName),
            child: const Scaffold(body: SizedBox.expand()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      unawaited(
        navigator.push<void>(
          buildSessionDetailRoute(sessionId: 'orientation_session'),
        ),
      );
      await tester.pumpAndSettle();

      final dock = find.byKey(
        const ValueKey<String>('routed_playback_dock'),
        skipOffstage: false,
      );
      final detail = find.byType(SessionDetailPage, skipOffstage: false);
      expect(dock, findsOneWidget);
      expect(detail, findsOneWidget);

      for (final menuButton in [
        find.byKey(const ValueKey('session_loop_button_anchor')),
        find.byKey(const ValueKey('session_subtitle_menu_button')),
        find.descendant(
          of: detail,
          matching: find.byTooltip(harness.language.tr('switch_audio')),
        ),
      ]) {
        await tester.tap(menuButton);
        await pumpUntilFound(tester, find.byType(BottomSheet));
        await pumpAndSettleWithAsync(tester);
        expect(find.byType(BottomSheet), findsOneWidget);
        expect(dock, findsOneWidget);
        expect(dock.hitTestable(), findsNothing);
        navigator.pop();
        await tester.pumpAndSettle();
        expect(dock, findsOneWidget);
        expect(dock.hitTestable(), findsNothing);
        final paintOrder = tester.allWidgets.toList(growable: false);
        expect(
          paintOrder.indexOf(tester.widget(dock)),
          lessThan(paintOrder.indexOf(tester.widget(detail))),
        );
      }

      navigator.pop();
      await tester.pumpAndSettle();
      expect(dock, findsOneWidget);
      expect(dock.hitTestable(), findsOneWidget);
      navigator.pop();
      await _waitForAppShellInteractionIdle(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MainScreen)),
      );
      for (var frame = 0; frame < 200; frame++) {
        if (container.read(librarySortedSnapshotUiProvider).nodes.isNotEmpty) {
          break;
        }
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(container.read(librarySortedSnapshotUiProvider).nodes, isNotEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets('playback detail preserves the shared cover placeholder', (
    tester,
  ) async {
    setTestViewport(
      tester,
      defaultTargetPlatform == TargetPlatform.windows
          ? const Size(1280, 800)
          : const Size(390, 820),
    );
    await _pumpAppShell(tester);
    final source = find.byWidgetPredicate(
      (widget) => widget is SessionCoverAnchor && widget.isDock,
    );
    final placeholder = find.descendant(
      of: source,
      matching: find.byType(CoverFallbackArtwork),
    );
    final decodedPlaceholder = find.descendant(
      of: placeholder,
      matching: find.byWidgetPredicate(
        (widget) => widget is RawImage && widget.image != null,
      ),
    );
    for (
      var attempt = 0;
      attempt < 30 && decodedPlaceholder.evaluate().isEmpty;
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(decodedPlaceholder, findsOneWidget);
    final anchor = tester.state<SessionCoverAnchorState>(source);
    expect(anchor.decodedImage, isNull);
    final route = SessionDetailRoute(
      sessionId: anchor.widget.sessionId,
      source: anchor,
      sourceTrackPath: '/audio/uncovered.mp3',
    );
    expect(route.coverPreviewFor('/audio/uncovered.mp3'), isNull);
    unawaited(
      Navigator.of(tester.element(source), rootNavigator: true).push(route),
    );
    await _pumpMainScreenAnimations(tester);
    final detailCover = find.byKey(
      ValueKey('session_detail_cover_${anchor.widget.sessionId}'),
    );
    expect(detailCover, findsOneWidget);
    expect(
      find.descendant(of: detailCover, matching: find.byType(CoverFallbackArtwork)),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('session_detail_cover_preview')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(UiInteractionCoordinator.instance.idleDelay);
  }, variant: kBothPlatforms);

  testWidgets('Android main dock preserves cover flights across metrics events', (
    tester,
  ) async {
    setTestViewport(tester, const Size(390, 820));
    final cover = (await tester.runAsync(() async {
      final folder = await Directory.systemTemp.createTemp('dock-cover-');
      addTearDown(() async {
        releaseRetainedCoverImages();
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() => folder.delete(recursive: true));
      });
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(Colors.red, ui.BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(32, 32);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      image.dispose();
      picture.dispose();
      return File('${folder.path}/cover.png')
        ..writeAsBytesSync(bytes.buffer.asUint8List());
    }))!;
    await _pumpAppShell(
      tester,
      playbackTrack: MusicTrack(
        path: '/audio/cover-flight.mp3',
        displayName: 'Cover flight',
        manualCoverPath: cover.path,
        groupKey: '/audio',
        groupTitle: 'Audio',
        groupSubtitle: '',
        isSingle: true,
      ),
    );
    final source = find.byWidgetPredicate(
      (widget) => widget is SessionCoverAnchor && widget.isDock,
    );
    await tester.tap(source);
    await _pumpMainScreenAnimations(tester);
    final anchor = tester.state<SessionCoverAnchorState>(source);
    for (
      var attempt = 0;
      attempt < 30 && anchor.decodedImage == null;
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(anchor.bounds(), isNotNull);
    expect(anchor.decodedImage, isNotNull);
    final sourceRect = anchor.bounds()!;
    await tester.tap(source);
    await tester.pump();
    await tester.pump();
    tester.binding.handleMetricsChanged();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final flight = find.byKey(const ValueKey('session_detail_cover_flight'));
    expect(flight, findsOneWidget);
    final entering =
        tester.widget<CustomPaint>(flight).painter! as SessionCoverFlight;
    expect(entering.from, sourceRect);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump();
    await tester.pump();
    tester.binding.handleMetricsChanged();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(flight, findsOneWidget);
    final leaving =
        tester.widget<CustomPaint>(flight).painter! as SessionCoverFlight;
    expect(leaving.reverse, isTrue);
    expect(leaving.to, anchor.bounds());
    await _pumpMainScreenAnimations(tester);
    expect(find.byType(SessionDetailPage), findsNothing);
    await _settleSessionDetailAsyncWork(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(UiInteractionCoordinator.instance.idleDelay);
    await tester.pump(const Duration(seconds: 6));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  }, variant: kAndroidPlatform);

  testWidgets('closing playback detail fades over its previous page', (
    tester,
  ) async {
    final platformCalls = <MethodCall>[];
    mockMethodChannel(SystemChannels.platform, (call) async {
          platformCalls.add(call);
          return null;
        });
    _setPhysicalViewport(tester, const Size(1080, 2400));

    await _pumpAppShell(tester);
    final navigator = Navigator.of(tester.element(find.byType(MainScreen)));
    unawaited(
      navigator.push<void>(
        buildAppPageRoute<void>(
          context: navigator.context,
          settings: const RouteSettings(name: workDetailRouteName),
          child: const Scaffold(
            key: ValueKey<String>('under_playback_detail'),
            body: SizedBox.expand(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    unawaited(
      navigator.push<void>(
        buildSessionDetailRoute(sessionId: 'orientation_session'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      platformCalls.where(
        (call) => call.method == 'SystemChrome.setEnabledSystemUIMode',
      ).map((c) => c.arguments),
      contains('SystemUiMode.immersiveSticky'),
    );

    platformCalls.clear();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final detail = find.byKey(const ValueKey('session_detail_content_cache'));
    final fade = tester.widget<FadeTransition>(
      find.ancestor(of: detail, matching: find.byType(AppPreparedFadeTransition)),
    );
    expect(fade.opacity.value, inExclusiveRange(0, 1));
    expect(tester.getTopLeft(detail).dy, inInclusiveRange(0, 24));
    expect(
      find.byKey(const ValueKey<String>('under_playback_detail')),
      findsOneWidget,
    );

    await tester.pumpAndSettle();
    expect(find.byType(SessionDetailPage), findsNothing);
    expect(
      platformCalls.where(
        (call) => call.method == 'SystemChrome.setEnabledSystemUIMode',
      ).map((c) => c.arguments),
      ['SystemUiMode.edgeToEdge'],
    );
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    UiInteractionCoordinator.instance.finishInteractionsForTest();
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('capsule fade passes pointer input through and hides in tiny mode', (
    tester,
  ) async {
    setTestViewport(tester, const Size(390, 820));
    await _pumpAppShell(tester, includePlaybackSession: false);
    final mask = find.byKey(
      const ValueKey<String>('mobile_bottom_capsule_fade_mask'),
    );
    final listener = find.ancestor(
      of: mask,
      matching: find.byWidgetPredicate(
        (widget) => widget is IgnorePointer && widget.child is AppEdgeFadeMask,
      ),
    );
    expect(listener, findsOneWidget);
    final barrier = tester.renderObject<RenderIgnorePointer>(listener);
    expect(barrier.ignoring, isTrue);
    final bounds = tester.getRect(mask);
    final capsule = tester.getRect(find.byKey(
      const ValueKey<String>('mobile_bottom_capsule_surface'),
    ));
    for (final point in [
      Offset(bounds.left + 1, capsule.center.dy),
      Offset(bounds.right - 1, capsule.center.dy),
      Offset(bounds.center.dx, bounds.bottom - 1),
      Offset(bounds.center.dx, bounds.top + 1),
    ]) {
      expect(
        tester.hitTestOnBinding(point).path.map((entry) => entry.target),
        isNot(contains(barrier)),
        reason: 'The fade must pass input through at $point.',
      );
    }
    expect(
      tester.hitTestOnBinding(Offset(bounds.center.dx, bounds.top - 2))
          .path.map((entry) => entry.target),
      isNot(contains(barrier)),
    );
    tester.view.physicalSize = const Size(280, 500) * tester.view.devicePixelRatio;
    await tester.pumpAndSettle();
    expect(mask, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('capsule dock keeps a fixed height without playback', (
    tester,
  ) async {
    _setPhysicalViewport(tester, const Size(1080, 2400));

    await _pumpAppShell(tester, includePlaybackSession: false);

    final fadeMaskFinder = find.byKey(
      const ValueKey<String>('mobile_bottom_capsule_fade_mask'),
    );
    expect(
      tester.getSize(fadeMaskFinder).height,
      70 + MediaQuery.paddingOf(tester.element(fadeMaskFinder)).bottom,
    );
    expect(find.byType(ActiveSessionCarousel), findsNothing);
    expect(
      tester
          .getSize(find.byKey(const ValueKey<String>('mobile_dock_navigation')))
          .height,
      kActiveSessionCarouselDockHeight,
    );
    for (final width in [360.0, 430.0]) {
      tester.view.physicalSize = Size(width * 3, 2400);
      await tester.pump();
      final capsule = tester.getRect(
        find.byKey(const ValueKey<String>('mobile_bottom_capsule_surface')),
      );
      const labels = [
        'show_asmr_one',
        'music_library',
        'nav_sessions',
        'nav_my',
        'nav_settings',
      ];
      const inset = 6.0;
      final innerSlotWidth = (capsule.width - inset * 2) / labels.length;
      for (final (index, label) in labels.indexed) {
        final button = tester.getRect(
          find.byKey(ValueKey<String>('main_destination_$label')),
        );
        final expectedLeft = index == 0
            ? capsule.left
            : capsule.left + inset + index * innerSlotWidth;
        final expectedWidth =
            innerSlotWidth +
            (index == 0 || index == labels.length - 1 ? inset : 0.0);
        expect(button.height, capsule.height);
        expect(button.left, closeTo(expectedLeft, 0.01));
        expect(button.width, closeTo(expectedWidth, 0.01));
      }

    }
  });

  testWidgets('work detail dock starts from the main dock cover position', (
    tester,
  ) async {
    _setPhysicalViewport(tester, const Size(1080, 2400));

    await _pumpAppShell(tester);
    final mainCover = find.byKey(
      const ValueKey<String>('active_session_cover_orientation_session'),
    );
    await tester.tap(mainCover);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    final mainCoverCenter = tester.getCenter(mainCover);
    final geometry = tester
        .widget<MainScreen>(find.byType(MainScreen))
        .playbackDockGeometry!;
    expect(geometry.mainCoverRect?.center.dx, closeTo(mainCoverCenter.dx, 0.5));

    final navigator = Navigator.of(tester.element(find.byType(MainScreen)));
    final routeFuture = navigator.push<void>(
      buildAppPageRoute<void>(
        context: navigator.context,
        settings: const RouteSettings(name: workDetailRouteName),
        child: const Scaffold(body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await tester.pump();

    final routeDock = find.byKey(
      const ValueKey<String>('routed_playback_dock'),
    );
    final routeCover = find.descendant(
      of: routeDock,
      matching: find.byKey(
        const ValueKey<String>('active_session_cover_orientation_session'),
      ),
    );
    expect(routeCover, findsOneWidget);
    expect(tester.getCenter(routeCover).dx, closeTo(mainCoverCenter.dx, 0.5));

    navigator.pop();
    await routeFuture;
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    UiInteractionCoordinator.instance.finishInteractionsForTest();
    await tester.pump();
  });

  for (final (layout, expanded, raised) in [
    ('compact', false, false),
    ('expanded', true, false),
    ('raised', false, true),
  ]) {
    testWidgets(
      'first playback created in work detail returns to the $layout dock',
      (tester) async {
        setTestViewport(tester, const Size(390, 820));
        SharedPreferences.setMockInitialValues({
          AppPreferences.onboardingCompletedKey: true,
          'mobile_playback_expanded': expanded,
          'mobile_playback_raised': raised,
        });
        final track = testMusicTrack(
          name: 'First track',
          path: 'C:/works/first-work/first.mp3',
          groupKey: 'C:/works/first-work',
          groupTitle: 'First work',
        );
        mockMethodChannel(
          fileCacheChannel,
          (_) async => {'ok': true, 'value': null},
        );
        mockMethodChannel(nativePlaybackChannel, (call) async {
          final args = call.arguments as Map?;
          final playing = call.method == NativePlaybackMethod.play;
          return <String, Object?>{
            'ok': true,
            'value': switch (call.method) {
              NativePlaybackMethod.prepareSession ||
              NativePlaybackMethod.play => {
                'sessionId': args?['sessionId'],
                'transportCommandId': args?['transportCommandId'],
                'path': track.path,
                'uri': Uri.file(track.path, windows: true).toString(),
                'title': track.displayName,
                'playing': playing,
                'playWhenReady': playing,
                'processingState': 'ready',
                'durationMs': 1000,
              },
              _ => null,
            },
          };
        });
        final harness = await _pumpAppShell(
          tester,
          includePlaybackSession: false,
        );
        final homeCard = find.byKey(const ValueKey('mobile_dock_playback'));
        final routedCard = find.byKey(const ValueKey('routed_playback_dock'));
        final main = find.byType(MainScreen);
        final context = tester.element(main);
        final navigation = WorkDetailNavigationScope.maybeOf(context)!;
        final library = ProviderScope.containerOf(
          context,
        ).read(libraryFacadeProvider);
        final target = AudioDetailTarget.libraryRootFolder(track.groupKey);
        await tester.runAsync(() async {
          library.addWatchedFolder(track.groupKey, notify: false);
          library.addTracks([track], persist: false);
          await library.loadAudioDetail(target);
          await library.loadLibraryFolderTree(track.groupKey);
        });
        expect(homeCard, findsNothing);
        unawaited(showAudioDetailSheet(context, target));
        await tester.pump();
        await tester.pump(kAppPagePushDuration);
        expect(routedCard, findsNothing);
        final entry = find.byType(WorkDetailEntryTile).hitTestable();
        for (var frame = 0; frame < 30 && entry.evaluate().isEmpty; frame++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.tap(entry);
        await tester.pump();
        expect(harness.playback.activeSessions, hasLength(1));
        final detailRect = tester.getRect(routedCard);
        final popDuration = ModalRoute.of(
          tester.element(find.byType(WorkDetailPage)),
        )!.reverseTransitionDuration;
        navigation.navigatorKey.currentState!.pop();
        await tester.pump();
        final homeRect = tester.getRect(homeCard);
        expect(tester.getRect(routedCard), detailRect);
        await tester.pump(popDuration ~/ 2);
        final middle = tester.getRect(routedCard);
        expect(middle.left, closeTo(homeRect.left, 0.01));
        if (raised) expect(middle.top, lessThan(detailRect.top));
        await tester.pump(popDuration ~/ 2 + const Duration(milliseconds: 1));
        final landing = tester.getRect(routedCard);
        expect((landing.topLeft - homeRect.topLeft).distance, lessThan(0.1));
        expect(
          (landing.bottomRight - homeRect.bottomRight).distance,
          lessThan(0.1),
        );
        await tester.pump(Duration.zero);
        await tester.pump();
        expect(routedCard, findsNothing);
        expect(tester.getRect(homeCard), homeRect);
        await tester.pump(PlaybackSession.loadingIndicatorThreshold);
        expect(harness.playback.activeSessions.single.state.playing, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(library.flushPendingPersistence);
      },
      variant: kAndroidPlatform,
    );
  }

  testWidgets('raised playback card folds down and returns without a gap', (
    tester,
  ) async {
    setTestViewport(tester, const Size(390, 820));
    final captureKey = GlobalKey();
    await _pumpAppShell(tester, captureKey: captureKey);
    final mainCard = find.byKey(const ValueKey('mobile_dock_playback'));
    await tester.longPress(mainCard);
    await tester.pumpAndSettle();
    tester.view.padding = const FakeViewPadding(bottom: 32);
    tester.view.viewPadding = const FakeViewPadding(bottom: 32);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    await tester.pumpAndSettle();
    final homeRect = tester.getRect(mainCard);
    final main = find.byType(MainScreen);
    final navigation = WorkDetailNavigationScope.maybeOf(tester.element(main))!;
    final navigator = navigation.navigatorKey.currentState!;
    void openDetail() {
      unawaited(
        navigation.open(
          'raised dock work',
          (context) => buildAppPageRoute<void>(
            context: context,
            settings: const RouteSettings(name: workDetailRouteName),
            child: const Scaffold(backgroundColor: Color(0xFF324578)),
          ),
        ),
      );
    }

    final routedCard = find.byKey(const ValueKey('routed_playback_dock'));
    openDetail();
    await tester.pump();
    await tester.pump();
    expect(tester.getRect(routedCard), homeRect);
    await tester.pump(kAppPagePushDuration ~/ 2);
    final midpoint = tester.getRect(routedCard);
    expect(midpoint.height, closeTo(homeRect.height / 2, 0.1));
    expect(midpoint.top, lessThan(homeRect.bottom));
    expect(midpoint.bottom, greaterThan(homeRect.bottom));

    // A quick back action starts from the currently visible bounds.
    navigator.pop();
    await tester.pump();
    expect(tester.getRect(routedCard), midpoint);
    await tester.pump(const Duration(milliseconds: 24));
    expect(tester.getRect(routedCard).top, lessThan(midpoint.top));
    await tester.pumpAndSettle();
    expect(tester.getRect(mainCard), homeRect);

    openDetail();
    await tester.pump();
    await tester.pump();
    var previous = tester.getRect(routedCard);
    for (var frame = 0; frame < 18; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final current = tester.getRect(routedCard);
      expect(current.top, greaterThanOrEqualTo(previous.top - 0.01));
      expect(current.bottom, greaterThanOrEqualTo(previous.bottom - 0.01));
      expect(current.height, greaterThanOrEqualTo(homeRect.height / 2 - 0.01));
      previous = current;
    }
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(390, 850);
    await tester.pumpAndSettle();
    final settledDetailRect = tester.getRect(routedCard);
    expect(settledDetailRect.bottom, 850 - 32);
    final capsuleRadius = BorderRadius.circular(settledDetailRect.height / 2);
    expect(tester.widget<ClipRRect>(routedCard).borderRadius, capsuleRadius);
    final cardClip = find.descendant(
      of: routedCard,
      matching: find.byKey(
        const ValueKey('active_session_card_orientation_session'),
      ),
    );
    expect(tester.widget<ClipRRect>(cardClip).borderRadius, capsuleRadius);
    final ink = find.descendant(
      of: cardClip,
      matching: find.byKey(
        const ValueKey('active_session_ink_orientation_session_expanded'),
      ),
    );
    expect(tester.widget<InkResponse>(ink).customBorder, const StadiumBorder());

    final pixels = (await tester.runAsync(() async {
      final capture = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(captureKey),
      );
      final image = await capture.toImage();
      try {
        final bytes = (await image.toByteData())!;
        int sample(Offset point) {
          final local = capture.globalToLocal(point);
          return bytes.getUint32(
            (local.dy.floor() * image.width + local.dx.floor()) * 4,
          );
        }

        final origin = settledDetailRect.bottomLeft;
        return (
          sample(origin + const Offset(-3, -8)),
          sample(origin + const Offset(5, -8)),
          sample(origin + const Offset(64, -8)),
        );
      } finally {
        image.dispose();
      }
    }))!;
    expect(pixels.$2, pixels.$1);
    expect(pixels.$3, isNot(pixels.$1));
    final returnRect = tester.getRect(mainCard);
    expect(returnRect.top, 850 - 32 - homeRect.height * 2);
    expect(returnRect.size, homeRect.size);
    final mobileDock = find.byType(
      MobileDockCapsuleContent,
      skipOffstage: false,
    );
    var previousRect = settledDetailRect;
    expect(previousRect.top, greaterThan(returnRect.top));
    navigator.pop();
    await tester.pump();
    expect(tester.getRect(routedCard), settledDetailRect);
    var largestStep = 0.0;
    for (var frame = 0; frame < 45; frame++) {
      await tester.pump(const Duration(milliseconds: 8));
      final inFlight = routedCard.evaluate().isNotEmpty;
      expect(
        tester.widget<MobileDockCapsuleContent>(mobileDock).isPlaybackHidden,
        inFlight,
      );
      final rect = tester.getRect(inFlight ? routedCard : mainCard);
      final step = previousRect.top - rect.top;
      expect(step, greaterThanOrEqualTo(-0.01));
      expect(rect.top, greaterThanOrEqualTo(returnRect.top - 0.01));
      if (!inFlight) {
        expect(step, lessThan(largestStep / 2));
        expect(
          (previousRect.topLeft - returnRect.topLeft).distance,
          lessThan(0.1),
        );
        expect(
          (previousRect.bottomRight - returnRect.bottomRight).distance,
          lessThan(0.1),
        );
        break;
      }
      if (step > largestStep) largestStep = step;
      previousRect = rect;
    }
    expect(routedCard, findsNothing);
    expect(tester.getRect(mainCard), returnRect);
    await tester.pumpAndSettle();
    UiInteractionCoordinator.instance.finishInteractionsForTest();
    await tester.pump();
  });

  testWidgets('mobile destination long press does not show its name', (
    tester,
  ) async {
    setTestViewport(tester, const Size(390, 800));
    final harness = await _pumpAppShell(tester, includePlaybackSession: false);
    final destination = find.byKey(
      const ValueKey<String>('main_destination_nav_settings'),
    );
    final label = harness.language.tr('nav_settings');
    expect(tester.widget<Semantics>(destination).properties.label, label);
    expect(
      find.ancestor(of: destination, matching: find.byType(Tooltip)),
      findsNothing,
    );
    final originalTextCount = find.text(label).evaluate().length;
    final pageStack = find.byKey(const ValueKey<String>('main_page_stack'));
    final originalPageIndex = tester
        .widget<AppFadeThroughIndexedStack>(pageStack)
        .index;

    await tester.longPress(destination);
    await tester.pump();
    expect(
      tester.widget<AppFadeThroughIndexedStack>(pageStack).index,
      originalPageIndex,
    );
    expect(find.text(label).evaluate().length, originalTextCount);
  });

  testWidgets('Windows app shows button names after a hover delay', (
    tester,
  ) async {
    setTestViewport(tester, const Size(1280, 800));
    final harness = await _pumpAppShell(
      tester,
      includePlaybackSession: false,
      showWindowsTitleBar: true,
    );
    final sourceButton = find.byKey(
      const ValueKey<String>('library_source_menu_button'),
    );
    if (sourceButton.evaluate().isEmpty) {
      final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      rail.onDestinationSelected!(1);
      await pumpUntilFound(tester, sourceButton);
    }
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    const outside = Offset(2, 2);
    await gesture.addPointer(location: outside);
    try {
      for (final (target, label) in [
        (sourceButton, harness.language.tr('remote_source_manage')),
      ]) {
        final tooltip = find.text(label, findRichText: true);
        await gesture.moveTo(tester.getCenter(target));
        await tester.pump(const Duration(milliseconds: 599));
        expect(tooltip, findsNothing);
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pumpAndSettle();
        expect(tooltip, findsOneWidget);

        final tipCenter = tester.getCenter(tooltip);
        expect(tester.getRect(target).contains(tipCenter), isFalse);
        final hitWhileVisible = tester
            .hitTestOnBinding(tipCenter)
            .path
            .whereType<HitTestEntry<RenderBox>>()
            .first
            .target;
        await gesture.moveTo(tipCenter);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(tooltip, findsNothing);
        expect(
          tester
              .hitTestOnBinding(tipCenter)
              .path
              .whereType<HitTestEntry<RenderBox>>()
              .first
              .target,
          same(hitWhileVisible),
        );
      }

      final captionButton = find
          .descendant(
            of: find.byType(WindowsWindowTitleBar),
            matching: find.byType(IconButton),
          )
          .first;
      final caption = find.text(
        harness.language.tr('window_minimize'),
        findRichText: true,
      );
      await gesture.moveTo(tester.getCenter(captionButton));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(caption, findsOneWidget);
      await gesture.moveTo(outside);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(caption, findsNothing);
    } finally {
      await gesture.removePointer();
    }
  }, variant: kWindowsPlatform);

  testWidgets('update download progress stays visible at the top of the app', (
    tester,
  ) async {
    final harness = await _pumpAppShell(tester);
    final operations = ProviderScope.containerOf(
      tester.element(find.byType(MainScreen)),
    ).read(uiOperationServiceProvider);
    addTearDown(() => operations.clear(UiOperationScope.settingsUpdate));
    final pending = Completer<void>();

    final download = operations.run<void>(
      scope: UiOperationScope.settingsUpdate,
      labelKey: 'downloading_update',
      task: (progress) {
        progress.report(0.37);
        return pending.future;
      },
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.text(harness.language.tr('downloading_update', {'percent': '37'})),
      findsOneWidget,
    );
    final feedback = find.byType(AppFeedbackSurface);
    expect(feedback, findsOneWidget);
    final canvas = find.byKey(const ValueKey('main_page_canvas'));
    expect(
      tester.getTopLeft(feedback).dy,
      lessThan(
        tester.getTopLeft(canvas).dy + 2 * AppPageHeaderMetrics.secondRowOffset,
      ),
    );

    pending.complete();
    await download;
    await tester.pump();
  });

  testWidgets('update download errors use a generic message', (tester) async {
    final harness = await _pumpAppShell(tester);
    final operations = ProviderScope.containerOf(
      tester.element(find.byType(MainScreen)),
    ).read(uiOperationServiceProvider);
    addTearDown(() => operations.clear(UiOperationScope.settingsUpdate));
    const privateDetail = 'private path /token=secret';

    final failure = operations.run<void>(
      scope: UiOperationScope.settingsUpdate,
      labelKey: 'downloading_update',
      task: (_) async => throw StateError(privateDetail),
    );
    await expectLater(failure, throwsA(isA<StateError>()));
    await tester.pump();
    await tester.pump();

    expect(
      find.text(harness.language.tr('update_download_failed_next_step')),
      findsOneWidget,
    );
    expect(find.textContaining(privateDetail), findsNothing);
  });

  testWidgets(
    'search dock animates from home and stays above work detail transitions',
    (tester) async {
      setTestViewport(tester, const Size(390, 820));
      const systemPadding = FakeViewPadding(bottom: 30);
      tester.view.padding = systemPadding;
      tester.view.viewPadding = systemPadding;
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.view.resetViewInsets);
      await _pumpAppShell(
        tester,
        playbackTrack: testMusicTrack(
          name: 'Fade search work',
          path: '/library/Fade search work/track.mp3',
          groupKey: '/library/Fade search work',
          groupTitle: 'Fade search work',
        ),
      );
      final homeCard = find.byKey(const ValueKey('mobile_dock_playback'));
      final homeRect = tester.getRect(homeCard);
      final card = find.byKey(const ValueKey('routed_playback_dock'));
      await tester.tap(find.byKey(const ValueKey('library_search_button')));
      await tester.pump();
      await tester.pump();
      expect(tester.getRect(card), homeRect);
      await tester.pump(const Duration(milliseconds: 80));
      final enteringWidth = tester.getSize(card).width;
      expect(enteringWidth, greaterThan(homeRect.width));
      await _waitForSearchRoute(tester);
      await _submitSearchQuery(tester, 'Fade search work');
      final result = find.descendant(
        of: find.byKey(const ValueKey('library_search_confirmed')),
        matching: find.text('Fade search work', findRichText: true),
      );
      await pumpUntilFound(tester, result);
      await _waitForAppShellInteractionIdle(tester);

      final searchCardRect = tester.getRect(card);
      expect(searchCardRect.width, greaterThan(enteringWidth));
      final carousel = find.descendant(
        of: card,
        matching: find.byType(ActiveSessionCarousel),
      );
      final carouselState = tester.state(carousel);
      final searchCardInteraction = find.byKey(
        const ValueKey('routed_playback_dock_interaction'),
      );
      double resultsDockInset() =>
          MobileOverlayInset.of(tester.element(result.first));
      bool ignoresInput() =>
          tester.widget<IgnorePointer>(searchCardInteraction).ignoring;
      expect(searchCardRect.bottom, 790);
      final reservedInset = 820 - searchCardRect.top + 6;
      expect(resultsDockInset(), reservedInset);
      expect(ignoresInput(), isFalse);

      tester.view.padding = FakeViewPadding.zero;
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      expect(tester.getRect(card), searchCardRect);
      expect(searchCardRect.top, greaterThan(820 - 300));
      expect(resultsDockInset(), 0);
      expect(ignoresInput(), isTrue);

      tester.view.resetViewInsets();
      tester.view.padding = systemPadding;
      await tester.pump();
      await _waitForAppShellInteractionIdle(tester);
      expect(tester.getRect(card), searchCardRect);
      expect(resultsDockInset(), reservedInset);
      expect(ignoresInput(), isFalse);

      Future<void> checkDockDuringTransition() async {
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(card, findsOneWidget);
          expect(tester.getRect(card), searchCardRect);
          expect(tester.state(carousel), same(carouselState));
          final fades = tester.widgetList<FadeTransition>(
            find.ancestor(of: card, matching: find.byType(FadeTransition)),
          );
          expect(fades.map((fade) => fade.opacity.value), everyElement(1));
          final detail = find.byType(WorkDetailPage);
          if (detail.evaluate().isNotEmpty) {
            final paintOrder = tester.allWidgets.toList(growable: false);
            expect(
              paintOrder.indexOf(tester.widget(card)),
              greaterThan(paintOrder.indexOf(tester.widget(detail))),
            );
          }
        }
      }

      await tester.tap(result.first);
      await checkDockDuringTransition();
      expect(find.byType(WorkDetailPage), findsOneWidget);

      Navigator.of(tester.element(find.byType(WorkDetailPage))).pop();
      await checkDockDuringTransition();
      expect(result, findsWidgets);

      Navigator.of(tester.element(result.first)).pop();
      await tester.pump();
      expect(tester.getRect(card), searchCardRect);
      await tester.pump(const Duration(milliseconds: 45));
      expect(
        tester.getSize(card).width,
        inExclusiveRange(homeRect.width, searchCardRect.width),
      );
      await pumpUntilNotFound(tester, card);
      expect(tester.getRect(homeCard), homeRect);
      await _waitForAppShellInteractionIdle(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'search from a work detail tag keeps the same playback card above the page',
    (tester) async {
      setTestViewport(tester, const Size(390, 820));
      const tag = 'Search tag from work detail';
      final harness = await _pumpAppShell(
        tester,
        playbackTrack: testMusicTrack(
          name: tag,
          path: '/library/Search tag from work detail/track.mp3',
          groupKey: '/library/Search tag from work detail',
          groupTitle: tag,
        ),
      );
      final main = tester.element(find.byType(MainScreen));
      final navigation = WorkDetailNavigationScope.maybeOf(main)!;
      const originTagKey = ValueKey('source_work_detail_tag');
      unawaited(
        navigation.open(
          'work with tag',
          (context) => buildAppPageRoute<void>(
            context: context,
            settings: const RouteSettings(name: workDetailRouteName),
            child: Scaffold(
              body: Center(
                child: ElementActionMenu(
                  value: tag,
                  onCopy: () {},
                  child: const Text(tag, key: originTagKey),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('routed_playback_dock'));
      final carousel = find.descendant(
        of: card,
        matching: find.byType(ActiveSessionCarousel),
      );
      final playingCard = tester.state(carousel);
      final cardRect = tester.getRect(card);
      await tester.longPress(find.byKey(originTagKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text(harness.language.tr('element_local_search')));
      for (var frame = 0; frame < 32; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getRect(card), cardRect);
        expect(tester.state(carousel), same(playingCard));
      }
      final result = find.descendant(
        of: find.byKey(const ValueKey('library_search_confirmed')),
        matching: find.text(tag, findRichText: true),
      );
      await pumpUntilFound(tester, result);
      expect(find.byKey(originTagKey), findsNothing);
      await _waitForAppShellInteractionIdle(tester);
      await tester.tap(result.first);
      await pumpUntilFound(tester, find.byType(WorkDetailPage));
      expect(tester.state(carousel), same(playingCard));
      Navigator.of(tester.element(find.byType(WorkDetailPage))).pop();
      await tester.pumpAndSettle();
      expect(result, findsWidgets);
      expect(tester.state(carousel), same(playingCard));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kAndroidPlatform,
  );

  testWidgets('app shell search controls follow the 300 ms route fade', (
    tester,
  ) async {
    await _pumpAppShell(tester, includePlaybackSession: false);
    await _swipeToAsmrPage(tester);
    await _waitForMainPage(tester, 0);
    await tester.pump(const Duration(seconds: 4));
    await tester.tap(find.byKey(const ValueKey('asmr_search_button')));
    await tester.pump();
    await tester.pump();
    final field = find.byKey(const ValueKey('app_search_field'));
    final route = ModalRoute.of(tester.element(field))!;
    double opacity(Finder target) => tester
        .widgetList<Widget>(
          find.ancestor(
            of: target,
            matching: find.byWidgetPredicate(
              (widget) => widget is FadeTransition || widget is Opacity,
            ),
          ),
        )
        .fold(1.0, (value, widget) => value * (widget is Opacity
            ? widget.opacity
            : (widget as FadeTransition).opacity.value));
    const controls = [
      'app_search_field',
      'app_search_close',
      'app_search_category_shell',
    ];
    for (final key in controls) {
      expect(opacity(find.byKey(ValueKey(key))), 0, reason: key);
    }
    await tester.pump(kAppMotionStandard ~/ 2);
    expect(route.animation!.value, closeTo(0.5, 0.001));
    for (final key in controls) {
      expect(
        opacity(find.byKey(ValueKey(key))),
        closeTo(kAppFadeCurve.transform(0.5), 0.001),
        reason: key,
      );
    }
    await _waitForSearchRoute(tester);
    await tester.tap(find.byKey(const ValueKey('app_search_close')));
    await tester.pump();
    await tester.pump(kAppMotionFast ~/ 2);
    expect(opacity(field), closeTo(kAppFadeCurve.transform(0.5), 0.001));
    await pumpUntilNotFound(tester, field);
    await _waitForAppShellInteractionIdle(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('ASMR main page moves category and search controls to search', (
    tester,
  ) async {
    final harness = await _pumpAppShell(tester, includePlaybackSession: false);

    await _swipeToAsmrPage(tester);
    await _waitForMainPage(tester, 0);
    await tester.pump(const Duration(seconds: 4));

    expect(
      find.text(harness.language.tr('asmr_category_collected')),
      findsOneWidget,
    );
    expect(
      find.text(harness.language.tr('asmr_category_recommendation')),
      findsOneWidget,
    );
    expect(
      find.text(harness.language.tr('search_listen_status')),
      findsNothing,
    );
    expect(
      find.text(harness.language.tr('asmr_category_history')),
      findsOneWidget,
    );
    expect(find.byType(TextField), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('asmr_search_button')),
      findsOneWidget,
    );
    expect(find.byType(LibraryLikeSkeletonCard), findsWidgets);
    expect(find.text(harness.language.tr('asmr_empty_category')), findsNothing);

    await tester.pump(const Duration(seconds: 4));
    await tester.tap(find.byKey(const ValueKey<String>('asmr_search_button')));
    await _waitForSearchRoute(tester);

    expect(
      find.byKey(const ValueKey<String>('app_search_field')),
      findsOneWidget,
    );
    expect(
      find.text('${harness.language.tr('asmr_category_collected')} ↓'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('asmr_search_collected')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('asmr_search_suggestions')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('recent_search_list')),
      findsNothing,
    );
    expect(
      find.text(harness.language.tr('search_listen_status')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('search_other_filters')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('search_subtitle_filter')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('search_listen_status')), findsNothing);
    await tester.tap(find.byKey(const ValueKey<String>('app_search_close')));
    await pumpUntilNotFound(
      tester,
      find.byKey(const ValueKey<String>('app_search_field')),
    );
    await _waitForAppShellInteractionIdle(tester);
    expect(
      find.byKey(const ValueKey<String>('app_search_field')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('asmr_search_button')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('ASMR categories keep independent scroll controllers', (
    tester,
  ) async {
    final activePageIndex = ValueNotifier<int>(0);
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
    );
    final harness = AppRuntimeWidgetTestFixture();
    addTearDown(activePageIndex.dispose);
    addTearDown(controller.dispose);
    addTearDown(harness.dispose);

    await tester.pumpWidget(
      harness.build(
        AsmrTab(activeTabIndexListenable: activePageIndex),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      ),
    );
    await _waitForAsmrContent(tester);

    final collectedList = tester.widget<ScrollView>(
      find.descendant(
        of: find.byKey(const ValueKey(AsmrCategoryType.collected)),
        matching: find.byKey(const PageStorageKey(AsmrCategoryType.collected)),
      ),
    );
    final collectedController = collectedList.controller;
    expect(collectedList.physics, isA<AlwaysScrollableScrollPhysics>());
    expect(
      collectedList.physics?.parent,
      isA<GlassRefreshIndicatorScrollPhysics>(),
    );
    expect(
      tester
          .widget<GlassRefreshIndicator>(
            find.descendant(
              of: find.byKey(const ValueKey(AsmrCategoryType.collected)),
              matching: find.byType(GlassRefreshIndicator),
            ),
          )
          .lockChildWhileRefreshing,
      isTrue,
    );

    final collectedListFinder = find.descendant(
      of: find.byKey(const ValueKey(AsmrCategoryType.collected)),
      matching: find.byKey(const PageStorageKey(AsmrCategoryType.collected)),
    );
    final pull = await tester.startGesture(
      tester.getCenter(collectedListFinder),
    );
    await pull.moveBy(const Offset(0, 60));
    await tester.pump();
    final indicator = find.descendant(
      of: find.byKey(const ValueKey(AsmrCategoryType.collected)),
      matching: find.byType(RefreshProgressIndicator),
    );
    final initialProgress = tester.widget<RefreshProgressIndicator>(indicator).value!;
    expect(initialProgress, inExclusiveRange(0.0, 1.0));
    await pull.moveBy(const Offset(0, 60));
    await tester.pump();
    expect(
      tester.widget<RefreshProgressIndicator>(indicator).value,
      greaterThan(initialProgress),
    );
    await pull.moveBy(const Offset(0, -20));
    await tester.pump();
    expect(collectedController?.offset, 0);
    await pull.up();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    await tester.tap(
      find.text(harness.languageProvider.tr('asmr_category_recommendation')),
    );
    await tester.pump();
    controller.completeRecommendationRefresh();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tester.pump(UiInteractionCoordinator.instance.idleDelay);
    await tester.pump();
    final recommendationView = find.byKey(
      const ValueKey(AsmrCategoryType.recommendation),
    );
    expect(recommendationView, findsOneWidget);
    final recommendationController = tester
        .widget<ScrollView>(
          find.descendant(
            of: recommendationView,
            matching: find.byKey(
              const PageStorageKey(AsmrCategoryType.recommendation),
            ),
          ),
        )
        .controller;
    expect(recommendationController, isNot(same(collectedController)));

    await tester.tap(
      find.text('${harness.languageProvider.tr('asmr_category_collected')} ↓'),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final restoredCollectedController = tester
        .widget<ScrollView>(
          find.descendant(
            of: find.byKey(const ValueKey(AsmrCategoryType.collected)),
            matching: find.byKey(
              const PageStorageKey(AsmrCategoryType.collected),
            ),
          ),
        )
        .controller;
    expect(restoredCollectedController, same(collectedController));
    expect(tester.takeException(), isNull);
  });

  testWidgets('ASMR search results support multi-selection mode', (
    tester,
  ) async {
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
    );
    final harness = AppRuntimeWidgetTestFixture();
    final collections = TestCollectionStore();
    addTearDown(collections.dispose);
    addTearDown(controller.dispose);
    addTearDown(harness.dispose);

    await tester.pumpWidget(
      harness.build(
        const AsmrTab(),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
          asmrPlaybackCoordinatorProvider.overrideWithValue(
            AsmrPlaybackCoordinator(source: controller, launcher: harness.playback),
          ),
          collectionStoreProvider.overrideWithValue(collections),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('asmr_search_button')));
    await _waitForSearchRoute(tester);
    await _submitSearchQuery(tester, 'work');
    await _waitForAsmrContent(tester);

    final firstWork = find.text('Loaded work', findRichText: true);
    final secondWork = find.text('Second loaded work', findRichText: true);
    expect(firstWork, findsOneWidget);
    expect(secondWork, findsOneWidget);
    final initialTop = tester.getTopLeft(firstWork).dy;

    await tester.longPress(firstWork);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(firstWork).dy, initialTop);
    expect(
      find.byKey(const ValueKey<String>('asmr_search_batch_selection_header')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('asmr_search_batch_add_button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('app_search_field')),
      findsNothing,
    );

    await tester.tap(secondWork);
    await tester.pumpAndSettle();
    expect(
      find.bySemanticsLabel(harness.languageProvider.tr('selected_count', {'count': '2'})),
      findsOneWidget,
    );

    final collectLabel = harness.languageProvider.tr('collection_choose');
    final batchHeader = find.byKey(
      const ValueKey<String>('asmr_search_batch_selection_header'),
    );
    final collectByText = find.descendant(
      of: batchHeader,
      matching: find.text(collectLabel),
    );
    expect(
      collectByText.evaluate().isNotEmpty
          ? collectByText
          : find.byTooltip(collectLabel),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('asmr_search_exit_selection_button')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('asmr_search_batch_selection_header')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('app_search_element_summary')),
      findsOneWidget,
    );
    expect(tester.getTopLeft(firstWork).dy, initialTop);
  });

  testWidgets(
    'first ASMR activation keeps a steady skeleton until load completes',
    (tester) async {
      final activePageIndex = ValueNotifier<int>(0);
      final controller = _QueuedEmptyAsmrLibraryController(
        services: createTestAsmrServices(),
        emptyCollectedOnInitialLoad: true,
        delayInitialCollectedRefresh: true,
      );
      final harness = AppRuntimeWidgetTestFixture();
      addTearDown(activePageIndex.dispose);
      addTearDown(controller.dispose);
      addTearDown(harness.dispose);

      const captureKey = ValueKey('asmr-opening-frame');
      await tester.pumpWidget(
        harness.build(
          Builder(
            builder: (context) {
              final theme = Theme.of(context);
              return Theme(
                data: theme.copyWith(
                  colorScheme: const ColorScheme.light(
                    surfaceContainerLowest: Color(0xFFB0B0B0),
                    surfaceContainerHighest: Color(0xFFB0B0B0),
                  ),
                ),
                child: RepaintBoundary(
                  key: captureKey,
                  child: AsmrTab(activeTabIndexListenable: activePageIndex),
                ),
              );
            },
          ),
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byType(LibraryLikeSkeletonCard), findsWidgets);
      expect(
        find.text(harness.languageProvider.tr('asmr_empty_category')),
        findsNothing,
      );
      final loadingList = tester.widget<ListView>(
        find.descendant(
          of: find.byType(LibrarySkeletonListView),
          matching: find.byType(ListView),
        ),
      );
      expect(loadingList.physics, isA<NeverScrollableScrollPhysics>());

      final captureFinder = find.byKey(captureKey);
      final cover = find
          .descendant(
            of: find.byType(LibraryLikeSkeletonCard).first,
            matching: find.byType(ShimmerContainer),
          )
          .first;
      final point = tester.getCenter(cover) - tester.getTopLeft(captureFinder);
      final capture = tester.renderObject<RenderRepaintBoundary>(captureFinder);
      Future<int> coverPixel() async => (await tester.runAsync(() async {
        final image = await capture.toImage();
        try {
          final bytes = (await image.toByteData())!;
          final pixel = point.dy.round() * image.width + point.dx.round();
          return bytes.getUint32(pixel * 4);
        } finally {
          image.dispose();
        }
      }))!;
      final initialCoverPixel = await coverPixel();

      final openingPlaceholder = find.byKey(
        const ValueKey<String>('deferred_placeholder'),
      );
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
        expect(
          await coverPixel(),
          initialCoverPixel,
          reason: 'loading frame $frame',
        );
      }
      expect(controller.collectedRefreshCount, 1);
      await tester.pump(kPlaceholderContentTransitionDuration);
      expect(openingPlaceholder, findsOneWidget);
      expect(find.byType(LibrarySkeletonListView), findsOneWidget);
      expect(await coverPixel(), initialCoverPixel);

      controller.completeInitialCollectedRefresh();
      await _waitForAsmrContent(tester);
      expect(find.byType(LibrarySkeletonListView), findsNothing);
    },
  );

  testWidgets('main page header actions use the compact trailing inset', (
    tester,
  ) async {
    final harness = await _pumpAppShell(tester);
    await _pumpMainScreenAnimations(tester);

    await _swipeToAsmrPage(tester);
    await _waitForMainPage(tester, 0);
    final navigationRail = find.byType(NavigationRail);
    if (navigationRail.evaluate().isNotEmpty) {
      tester.widget<NavigationRail>(navigationRail).onDestinationSelected!(2);
    } else {
      await tester.tap(
        find.byKey(const ValueKey<String>('main_destination_ink_nav_sessions')),
      );
    }
    await _waitForMainPage(tester, 2);

    final mainHeaderTitles = <String>{
      harness.language.tr('online_audio_library'),
      harness.language.tr('music_library'),
      harness.language.tr('playback_sessions'),
    };
    final mainHeaders = tester
        .widgetList<TopPageHeader>(
          find.byType(TopPageHeader, skipOffstage: false),
        )
        .where((header) => mainHeaderTitles.contains(header.title))
        .toList();

    expect(mainHeaders, hasLength(3));
    for (final header in mainHeaders) {
      expect(header.padding, AppPageHeaderMetrics.mainTabPadding);
    }
  });

  testWidgets(
    'switching between local library and ASMR tabs updates visible page',
    (tester) async {
      setTestViewport(tester, const Size(360, 800));
      await _pumpAppShell(tester, includePlaybackSession: false);

      expect(
        find.byKey(const ValueKey<String>('main_page_fade_library')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('main_page_fade_asmrOne')),
        findsNothing,
      );

      // Switch to the online audio library tab.
      final asmrDestination = find.byKey(
        const ValueKey<String>('main_destination_ink_show_asmr_one'),
      );
      expect(asmrDestination, findsOneWidget);
      await tester.tap(asmrDestination);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();

      expect(
        find.byKey(const ValueKey<String>('main_page_fade_asmrOne')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('main_page_fade_library')),
        findsNothing,
      );

      // Switch back to Music Library tab
      final libraryDestination = find.byKey(
        const ValueKey<String>('main_destination_ink_music_library'),
      );
      expect(libraryDestination, findsOneWidget);
      await tester.tap(libraryDestination);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();

      expect(
        find.byKey(const ValueKey<String>('main_page_fade_library')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('main_page_fade_asmrOne')),
        findsNothing,
      );
    },
  );

  testWidgets('ASMR library initializes only after its tab is visible', (
    tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
    );
    final activePageIndex = ValueNotifier<int>(1);
    addTearDown(fixture.dispose);
    addTearDown(controller.dispose);
    addTearDown(activePageIndex.dispose);

    await tester.pumpWidget(
      fixture.build(
        AsmrTab(
          key: const ValueKey<String>('audio_library_asmr_page'),
          activeTabIndexListenable: activePageIndex,
        ),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      ),
    );
    await tester.pump();
    expect(controller.initializeCount, 0);

    activePageIndex.value = 0;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.initializeCount, 1);

    activePageIndex.value = 1;
    await tester.pump();
    activePageIndex.value = 0;
    await tester.pump();
    expect(controller.initializeCount, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'ASMR retains category widgets across unrelated rebuilds on $platform',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final fixture = AppRuntimeWidgetTestFixture();
        final controller = _QueuedEmptyAsmrLibraryController(
          services: createTestAsmrServices(),
        );
        final rebuild = ValueNotifier<int>(0);
        final inset = ValueNotifier<double>(0);
        addTearDown(fixture.dispose);
        addTearDown(controller.dispose);
        addTearDown(rebuild.dispose);
        addTearDown(inset.dispose);
        await tester.pumpWidget(
          fixture.build(
            ValueListenableBuilder<double>(
              valueListenable: inset,
              builder: (_, bottomInset, _) => MobileOverlayInset(
                bottomInset: bottomInset,
                child: ValueListenableBuilder<int>(
                  valueListenable: rebuild,
                  // Recreate the tab to exercise an unrelated parent rebuild.
                  // ignore: prefer_const_constructors
                  builder: (_, _, _) => AsmrTab(),
                ),
              ),
            ),
            overrides: [
              asmrLibraryControllerProvider.overrideWithValue(controller),
            ],
          ),
        );
        await tester.pumpAndSettle();
        final categories = find.byWidgetPredicate(
          (widget) => widget.runtimeType.toString() == '_AsmrCategoryList',
        );
        final original = tester.widget(categories.first);
        final state = tester.state(categories.first);
        rebuild.value++;
        await tester.pumpAndSettle();
        expect(tester.widget(categories.first), same(original));

        // A real constructor-input change still refreshes the retained page.
        inset.value = 96;
        await tester.pumpAndSettle();
        expect(tester.widget(categories.first), isNot(same(original)));
        expect(tester.state(categories.first), same(state));
        final refreshed = tester.widget(categories.first);
        rebuild.value++;
        await tester.pumpAndSettle();
        expect(tester.widget(categories.first), same(refreshed));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets('inactive ASMR tab pauses category projections until return', (
    tester,
  ) async {
    final fixture = AppRuntimeWidgetTestFixture();
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
    );
    final activePageIndex = ValueNotifier<int>(0);
    addTearDown(fixture.dispose);
    addTearDown(controller.dispose);
    addTearDown(activePageIndex.dispose);

    await tester.pumpWidget(
      fixture.build(
        AppFadeThroughIndexedStack.lazy(
          indexListenable: activePageIndex,
          itemCount: 2,
          itemBuilder: (_, i) => [
            AsmrTab(
              key: const ValueKey<String>('audio_library_asmr_page'),
              activeTabIndexListenable: activePageIndex,
            ),
            const SizedBox.shrink(),
          ][i],
        ),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    activePageIndex.value = 1;
    await tester.pump();
    await tester.pumpAndSettle();
    final inactiveReadCount = controller.categoryViewReadCount;
    controller.emitPresentationChange();
    await tester.pump();
    await tester.pump();
    expect(controller.categoryViewReadCount, inactiveReadCount);

    activePageIndex.value = 0;
    await tester.pump();
    await tester.pumpAndSettle();
    await tester.pump(UiInteractionCoordinator.instance.idleDelay);
    await tester.pumpAndSettle();
    expect(controller.categoryViewReadCount, greaterThan(inactiveReadCount));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final leaveBeforeIdle in [false, true]) {
      testWidgets(
        'ASMR language changes wait for idle on $platform, leave=$leaveBeforeIdle',
        (tester) async {
          final interaction = UiInteractionCoordinator.instance;
          final fixture = AppRuntimeWidgetTestFixture();
          await fixture.languageProvider.setLanguage(AppLanguage.zh);
          final controller = _QueuedEmptyAsmrLibraryController(
            services: createTestAsmrServices(),
            trackPageLanguageChanges: true,
          );
          final activePageIndex = ValueNotifier<int>(0);
          addTearDown(fixture.dispose);
          addTearDown(controller.dispose);
          addTearDown(activePageIndex.dispose);
          await tester.pumpWidget(
            fixture.build(
              AsmrTab(activeTabIndexListenable: activePageIndex),
              overrides: [
                asmrLibraryControllerProvider.overrideWithValue(controller),
              ],
            ),
          );
          await tester.pumpAndSettle();
          controller.categoryLoadRequests.clear();
          controller.categoryLoadLanguages.clear();
          final navigation = Object();
          interaction.beginInteraction(navigation);
          final categories = tester.widget<HeaderSegmentedCategoryBar<AsmrCategoryType>>(
            find.byType(HeaderSegmentedCategoryBar<AsmrCategoryType>),
          );
          categories.onSelected(AsmrCategoryType.recommendation);
          await tester.pump();
          categories.onSelected(AsmrCategoryType.history);
          await tester.pump();
          await fixture.languageProvider.setLanguage(AppLanguage.en);
          await fixture.languageProvider.setLanguage(AppLanguage.ja);
          await tester.pump();
          expect(controller.pageLanguageChanges, isEmpty);
          expect(controller.categoryLoadRequests, isEmpty);
          if (leaveBeforeIdle) {
            activePageIndex.value = 1;
            await tester.pump();
            await tester.pumpWidget(const SizedBox.shrink());
          }
          interaction.endInteraction(navigation);
          await tester.pumpAndSettle();
          await tester.pump(interaction.idleDelay);
          await tester.pumpAndSettle();
          expect(
            controller.pageLanguageChanges,
            leaveBeforeIdle ? isEmpty : [AppLanguage.ja],
          );
          expect(
            controller.categoryLoadRequests,
            leaveBeforeIdle ? isEmpty : [AsmrCategoryType.history],
          );
          expect(
            controller.categoryLoadLanguages,
            leaveBeforeIdle ? isEmpty : [AppLanguage.ja],
          );
          if (!leaveBeforeIdle) {
            controller.pageLanguageChanges.clear();
            controller.categoryLoadRequests.clear();
            interaction.beginInteraction(navigation);
            await fixture.languageProvider.setLanguage(AppLanguage.en);
            await fixture.languageProvider.setLanguage(AppLanguage.ja);
            interaction.endInteraction(navigation);
            await tester.pump(interaction.idleDelay);
            await tester.pumpAndSettle();
            expect(controller.pageLanguageChanges, isEmpty);
            expect(controller.categoryLoadRequests, isEmpty);
          }
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }
    testWidgets(
      'ASMR restored category keeps its opening skeleton until loaded on $platform',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        final initialization = Completer<void>();
        final controller = _QueuedEmptyAsmrLibraryController(
          services: createTestAsmrServices(),
        )..initializationWait = initialization.future;
        addTearDown(fixture.dispose);
        addTearDown(controller.dispose);
        await _pumpAsmrTab(tester, fixture, controller, wait: false);
        ProviderScope.containerOf(
          tester.element(find.byType(AsmrTab)),
        ).read(browsePageStateStoreProvider).update(
          'asmr_root:${controller.browseCacheScope}',
          {'category': AsmrCategoryType.recommendation.name},
        );
        final placeholder = find.byKey(const ValueKey('deferred_placeholder'));
        final categoryStack = find.byKey(
          const ValueKey<String>('asmr_category_stack'),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(placeholder, findsOneWidget);
        expect(categoryStack, findsNothing);
        expect(controller.categoryLoadRequests, isEmpty);

        initialization.complete();
        await pumpUntilUiIdle(tester);
        expect(controller.categoryLoadRequests, [
          AsmrCategoryType.recommendation,
        ]);
        expect(controller.recommendationRefreshCount, 1);
        await tester.pump(kPlaceholderContentTransitionDuration);
        expect(placeholder, findsOneWidget);
        expect(categoryStack, findsNothing);

        controller.completeRecommendationRefresh();
        await _waitForAsmrContent(tester);
        expect(categoryStack, findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );
    for (final leaveBeforeIdle in [false, true]) {
      testWidgets(
        'ASMR activation and category loads wait for idle on $platform, leave=$leaveBeforeIdle',
        (tester) async {
          final interaction = UiInteractionCoordinator.instance;
          final fixture = AppRuntimeWidgetTestFixture();
          final controller = _QueuedEmptyAsmrLibraryController(
            services: createTestAsmrServices(),
          );
          final activePageIndex = ValueNotifier<int>(0);
          addTearDown(fixture.dispose);
          addTearDown(controller.dispose);
          addTearDown(activePageIndex.dispose);
          await tester.pumpWidget(
            fixture.build(
              AsmrTab(activeTabIndexListenable: activePageIndex),
              overrides: [
                asmrLibraryControllerProvider.overrideWithValue(controller),
              ],
            ),
          );
          await tester.pumpAndSettle();
          await tester.pump(interaction.idleDelay);
          await tester.pumpAndSettle();
          expect(controller.categoryLoadRequests, [AsmrCategoryType.collected]);
          activePageIndex.value = 1;
          await tester.pump();
          final navigation = Object();
          interaction.beginInteraction(navigation);
          activePageIndex.value = 0;
          await tester.pump();
          expect(controller.categoryLoadRequests, [AsmrCategoryType.collected]);
          interaction.endInteraction(navigation);
          await tester.pump(interaction.idleDelay);
          await tester.pumpAndSettle();
          expect(controller.categoryLoadRequests, [
            AsmrCategoryType.collected,
            AsmrCategoryType.collected,
          ]);

          interaction.beginInteraction(navigation);
          final categories = tester.widget<HeaderSegmentedCategoryBar<AsmrCategoryType>>(
            find.byType(HeaderSegmentedCategoryBar<AsmrCategoryType>),
          );
          categories.onSelected(AsmrCategoryType.recommendation);
          await tester.pump();
          categories.onSelected(AsmrCategoryType.history);
          await tester.pump();
          expect(controller.categoryLoadRequests, hasLength(2));
          if (leaveBeforeIdle) {
            activePageIndex.value = 1;
            await tester.pump();
            await tester.pumpWidget(const SizedBox.shrink());
          }
          interaction.endInteraction(navigation);
          await tester.pump(const Duration(milliseconds: 700));
          await tester.pump(interaction.idleDelay);
          await tester.pumpAndSettle();
          await tester.pump(interaction.idleDelay);
          await tester.pump();
          expect(controller.categoryLoadRequests, [
            AsmrCategoryType.collected,
            AsmrCategoryType.collected,
            if (!leaveBeforeIdle) AsmrCategoryType.history,
          ]);
          expect(controller.recommendationRefreshCount, 0);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }
  }

  testWidgets('local and ASMR library cards start at the same height', (
    tester,
  ) async {
    setTestViewport(tester, const Size(360, 800));
    mockMethodChannel(fileCacheChannel, (call) async {
          return <String, Object?>{'ok': true, 'value': null};
        });
    final fixture = AppRuntimeWidgetTestFixture();
    final asmrController = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
    );
    final coverScheduler = WarmupScheduler()..setPaused(true);
    final coverUi = LibraryCoverUiController(
      library: fixture.library,
      scheduler: coverScheduler,
    );
    final activePageIndex = ValueNotifier<int>(1);
    addTearDown(fixture.dispose);
    addTearDown(asmrController.dispose);
    addTearDown(activePageIndex.dispose);
    fixture.runtimeGraph.library.addTracks(
      <MusicTrack>[
        testMusicTrack(
          name: 'Local work',
          path: '/library/local-work/track.mp3',
          groupKey: '/library/local-work',
          groupTitle: 'Local work',
          isSingle: true,
        ),
      ],
      persist: false,
    );
    fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

    await tester.pumpWidget(
      fixture.build(
        Stack(
          children: [
            LibraryTab(
              key: const ValueKey<String>('audio_library_local_page'),
              activeTabIndexListenable: activePageIndex,
            ),
            AsmrTab(
              key: const ValueKey<String>('audio_library_asmr_page'),
              activeTabIndexListenable: activePageIndex,
            ),
          ],
        ),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(asmrController),
          libraryCoverUiControllerProvider.overrideWithValue(coverUi),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();
    await pumpUntilFound(tester, find.text('Local work', findRichText: true));
    activePageIndex.value = 0;
    await tester.pump();
    await tester.pump(kAppFadeDuration);
    await pumpUntilFound(tester, find.text('Loaded work', findRichText: true));

    final localCard = find
        .descendant(
          of: find.byKey(
            const ValueKey<String>('audio_library_local_page'),
            skipOffstage: false,
          ),
          matching: find.byType(SwipeRevealCard, skipOffstage: false),
          skipOffstage: false,
        )
        .first;
    final asmrCard = find
        .descendant(
          of: find.byKey(
            const ValueKey<String>('audio_library_asmr_page'),
            skipOffstage: false,
          ),
          matching: find.byType(UnifiedContextMenuRegion, skipOffstage: false),
          skipOffstage: false,
        )
        .first;
    expect(
      tester.getTopLeft(asmrCard).dy,
      closeTo(tester.getTopLeft(localCard).dy, 0.01),
    );
    for (final card in [localCard, asmrCard]) {
      final ink = find.descendant(
        of: card,
        matching: find.byType(AppEntryInkWell),
      ).first;
      expect(
        tester.widget<AppEntryInkWell>(ink).customBorder,
        card == localCard
            ? tester.widget<SwipeRevealCard>(card).shape
            : tester.widget<UnifiedContextMenuRegion>(card).shape,
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
    unawaited(coverUi.dispose());
  });

  testWidgets(
    'ASMR queued empty category shows skeleton until empty is confirmed',
    (tester) async {
      final coordinator = UiInteractionCoordinator.instance;
      coordinator.resetForTest();
      final controller = _QueuedEmptyAsmrLibraryController(
        services: createTestAsmrServices(),
      );
      addTearDown(controller.dispose);
      addTearDown(coordinator.resetForTest);
      final harness = AppRuntimeWidgetTestFixture();
      addTearDown(harness.dispose);

      await _pumpAsmrTab(tester, harness, controller, wait: false);
      await tester.pump();
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey<String>('asmr_search_button')),
      );
      await _waitForSearchRoute(tester);
      await tester.enterText(
        find.byKey(const ValueKey<String>('app_search_field')),
        'sleep',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await _waitForAsmrContent(tester);

      final interactionSource = Object();
      coordinator.beginInteraction(interactionSource);
      addTearDown(() => coordinator.cancelInteraction(interactionSource));
      final recommendationLabel = harness.languageProvider.tr(
        'asmr_category_recommendation',
      );
      await tester.tap(find.text(recommendationLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      final recommendationList = find.byKey(
        const ValueKey<String>('asmr_search_recommendation'),
      );
      expect(recommendationList, findsOneWidget);
      final recommendationSkeletons = find.descendant(
        of: recommendationList,
        matching: find.byType(LibraryLikeSkeletonCard),
      );
      final recommendationEmptyState = find.descendant(
        of: recommendationList,
        matching: find.text(harness.languageProvider.tr('no_search_results')),
      );
      expect(controller.recommendationRefreshCount, 0);
      expect(recommendationSkeletons, findsWidgets);
      expect(recommendationEmptyState, findsNothing);

      coordinator.endInteraction(interactionSource);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(coordinator.idleDelay);
      await tester.pump();
      for (
        var frame = 0;
        frame < 20 && controller.recommendationRefreshCount == 0;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(controller.recommendationRefreshCount, 1);
      expect(recommendationSkeletons, findsWidgets);
      expect(recommendationEmptyState, findsNothing);

      controller.completeRecommendationRefresh();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));

      expect(recommendationEmptyState, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'ASMR search waits for confirmation and editing restores suggestions on $platform',
      (tester) async {
        final controller = _QueuedEmptyAsmrLibraryController(
          services: createTestAsmrServices(),
        );
        addTearDown(controller.dispose);
        final harness = AppRuntimeWidgetTestFixture();
        addTearDown(harness.dispose);
        await _pumpAsmrTab(tester, harness, controller, wait: false);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('asmr_search_button')),
        );
        await tester.pumpAndSettle();
        controller.refreshRequests.clear();
        controller.searchInputs.clear();
        final field = find.byKey(const ValueKey<String>('app_search_field'));
        await tester.enterText(field, 'old');
        expect(controller.searchInputs, isEmpty);
        await tester.pump(const Duration(seconds: 1));
        expect(controller.refreshRequests, isEmpty);
        expect(
          find.byKey(const ValueKey('asmr_search_suggestions')),
          findsOneWidget,
        );
        await tester.enterText(field, 'old ');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('app_search_confirm')));
        for (var i = 0; i < 20 && controller.refreshRequests.isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(controller.refreshRequests, [
          (AsmrCategoryType.collected, 'old'),
        ]);
        await tester.tap(find.byKey(const ValueKey('app_search_element_summary')));
        await tester.pumpAndSettle();
        await tester.enterText(field, 'new');
        await tester.pump(const Duration(milliseconds: 100));
        await tester.enterText(field, 'newest');
        await tester.pump(const Duration(seconds: 1));
        expect(
          find.byKey(const ValueKey('asmr_search_suggestions')),
          findsOneWidget,
        );
        expect(controller.refreshRequests, hasLength(1));
        await tester.tap(find.byKey(const ValueKey('app_search_confirm')));
        for (var i = 0; i < 20 && controller.refreshRequests.length < 2; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(controller.refreshRequests, [
          (AsmrCategoryType.collected, 'old'),
          (AsmrCategoryType.collected, 'newest'),
        ]);
        expect(controller.searchInputs.where((input) => input.$2.isNotEmpty), [
          (AsmrCategoryType.collected, 'old'),
          (AsmrCategoryType.collected, 'newest'),
        ]);
        await tester.tap(
          find.byKey(const ValueKey<String>('app_search_close')),
        );
        await tester.pumpAndSettle();
        expect(controller.searchInputs.last.$2, '');
        await tester.tap(
          find.byKey(const ValueKey<String>('app_search_close')),
        );
        await tester.pumpAndSettle();
        expect(controller.searchSessionEnds, 1);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  for (final leavePage in [false, true]) {
    testWidgets(
      'ASMR search skips initialization waits superseded by ${leavePage ? 'page exit' : 'new input'}',
      (tester) async {
        final controller = _QueuedEmptyAsmrLibraryController(
          services: createTestAsmrServices(),
        );
        addTearDown(controller.dispose);
        final harness = AppRuntimeWidgetTestFixture();
        addTearDown(harness.dispose);
        await _pumpAsmrTab(tester, harness, controller, wait: false);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('asmr_search_button')),
        );
        await tester.pumpAndSettle();
        controller.refreshRequests.clear();
        final initialization = Completer<void>();
        controller.initializationWait = initialization.future;
        final field = find.byKey(const ValueKey<String>('app_search_field'));
        await tester.enterText(field, 'old');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pump(const Duration(milliseconds: 250));
        if (leavePage) {
          await tester.pumpWidget(const SizedBox.shrink());
        } else {
          await tester.tap(find.byKey(const ValueKey('app_search_element_summary')));
          await tester.pump();
          await tester.enterText(field, 'new');
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await tester.pump(const Duration(milliseconds: 250));
        }
        initialization.complete();
        await tester.pumpAndSettle();
        expect(
          controller.refreshRequests,
          leavePage ? isEmpty : [(AsmrCategoryType.collected, 'new')],
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('ASMR search loading and manual refresh keep expected content', (
    tester,
  ) async {
    setTestViewport(tester, const Size(400, 240));
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
      delayCollectedSearch: true,
    );
    addTearDown(controller.dispose);
    final harness = AppRuntimeWidgetTestFixture();
    addTearDown(harness.dispose);

    await _pumpAsmrTab(tester, harness, controller);

    await tester.tap(find.byKey(const ValueKey<String>('asmr_search_button')));
    await _waitForSearchRoute(tester);
    await _submitSearchQuery(tester, 'initial');
    await _waitForAsmrContent(tester);
    expect(controller.collectedSearchRefreshCount, 1);
    controller.completeCollectedSearchRefresh();
    await pumpUntilFound(tester, find.text('Loaded work', findRichText: true));
    await _waitForAsmrContent(tester);

    final searchPage = find.byKey(
      const ValueKey<String>('asmr_search_collected'),
    );
    final contentList = find.descendant(
      of: searchPage,
      matching: find.byKey(const PageStorageKey(AsmrCategoryType.collected)),
    );
    var scrollController = tester.widget<ScrollView>(contentList).controller!;
    expect(scrollController.position.maxScrollExtent, greaterThan(0));
    scrollController.jumpTo(scrollController.position.maxScrollExtent);
    await tester.pump();
    expect(scrollController.offset, greaterThan(0));

    await tester.tap(find.byKey(const ValueKey('app_search_element_summary')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('app_search_field')),
      'sleep',
    );
    await tester.pump();
    await tester.pump(kAppFadeDuration);
    await pumpUntilNotFound(tester, searchPage);
    expect(searchPage, findsNothing);
    expect(
      find.byKey(const ValueKey('asmr_search_suggestions')),
      findsOneWidget,
    );
    expect(controller.collectedSearchRefreshCount, 1);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();

    await _waitForAsmrContent(tester);
    expect(controller.collectedSearchRefreshCount, 2);
    expect(
      find.descendant(
        of: searchPage,
        matching: find.byType(LibraryLikeSkeletonCard),
      ),
      findsWidgets,
    );

    controller.completeCollectedSearchRefresh();
    await _waitForAsmrContent(tester);
    scrollController = tester.widget<ScrollView>(contentList).controller!;
    expect(scrollController.offset, 0);
    final refreshIndicator = tester.widget<GlassRefreshIndicator>(
      find.descendant(
        of: searchPage,
        matching: find.byType(GlassRefreshIndicator),
      ),
    );
    final refreshFuture = refreshIndicator.onRefresh();
    await tester.pump();

    expect(controller.collectedSearchRefreshCount, 3);
    expect(
      find.descendant(
        of: searchPage,
        matching: find.text('Loaded work', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: searchPage,
        matching: find.byType(LibraryLikeSkeletonCard),
      ),
      findsNothing,
    );

    controller.completeCollectedSearchRefresh();
    await refreshFuture;
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('leaving ASMR search restores the main category results', (
    tester,
  ) async {
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
      separateSearchResults: true,
    );
    addTearDown(controller.dispose);
    final harness = AppRuntimeWidgetTestFixture();
    addTearDown(harness.dispose);
    await _pumpAsmrTab(tester, harness, controller);
    expect(find.text('Loaded work', findRichText: true), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('asmr_search_button')));
    await _waitForSearchRoute(tester);
    await tester.enterText(
      find.byKey(const ValueKey<String>('app_search_field')),
      'sleep',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump(const Duration(milliseconds: 250));
    await _waitForAsmrContent(tester);
    expect(find.text('Second loaded work', findRichText: true), findsOneWidget);

    Navigator.of(
      tester.element(
        find.byKey(const ValueKey<String>('asmr_search_collected')),
      ),
    ).pop();
    await pumpUntilNotFound(
      tester,
      find.byKey(const ValueKey<String>('asmr_search_collected')),
    );
    await _waitForAsmrContent(tester);
    expect(controller.refreshRequests, [(AsmrCategoryType.collected, 'sleep')]);
    expect(find.byType(LibraryLikeSkeletonCard), findsNothing);
    expect(find.text('Loaded work', findRichText: true), findsOneWidget);
    expect(find.text('Second loaded work', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ASMR work cards blend into the page surface', (tester) async {
    setTestViewport(tester, const Size(360, 800));
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
    );
    addTearDown(controller.dispose);
    final harness = AppRuntimeWidgetTestFixture();
    addTearDown(harness.dispose);

    final captureKey = GlobalKey();
    await tester.pumpWidget(
      harness.build(
        RepaintBoundary(key: captureKey, child: const AsmrTab()),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      ),
    );
    await _waitForAsmrContent(tester);

    final workTitle = find.text('Loaded work', findRichText: true);
    expect(workTitle, findsOneWidget);
    final ink = find.ancestor(
      of: workTitle,
      matching: find.byType(AppEntryInkWell),
    ).first;
    final bounds = tester.getRect(ink);
    Future<(int, int)> sampleInk() async =>
        (await tester.runAsync(() async {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(captureKey),
          );
          final image = await boundary.toImage();
          try {
            final bytes = (await image.toByteData())!;
            int colorAt(Offset point) {
              final local = boundary.globalToLocal(point);
              return bytes.getUint32(
                (local.dy.floor() * image.width + local.dx.floor()) * 4,
              );
            }

            return (
              colorAt(bounds.bottomLeft + const Offset(2, -2)),
              colorAt(bounds.bottomCenter + const Offset(0, -2)),
            );
          } finally {
            image.dispose();
          }
        }))!;
    final resting = await sampleInk();
    final press = await tester.startGesture(
      bounds.bottomCenter + const Offset(0, -6),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    final pressed = await sampleInk();
    await press.cancel();
    await tester.pumpAndSettle();
    expect(pressed.$1, resting.$1);
    expect(pressed.$2, isNot(resting.$2));

    final workCard = tester.widget<Material>(
      find.ancestor(of: workTitle, matching: find.byType(Material)).first,
    );
    expect(workCard.color, Colors.transparent);
    expect(workCard.elevation, 0);
    expect(workCard.shadowColor, Colors.transparent);
    expect(workCard.surfaceTintColor, Colors.transparent);
    expect(workCard.type, MaterialType.canvas);
    expect(workCard.clipBehavior, Clip.none);
    expect(workCard.shape, isNull);
    final codeRow = tester.widget<LibraryLikeDetailInfoLine>(
      find.ancestor(
        of: find.text('RJ000001', findRichText: true),
        matching: find.byType(LibraryLikeDetailInfoLine),
      ),
    );
    expect(codeRow.icon, Icons.storefront_rounded);
    expect(codeRow.trailingText, 'RJ000001');
    final region = tester.widget<UnifiedContextMenuRegion>(
      find.ancestor(of: workTitle, matching: find.byType(UnifiedContextMenuRegion)),
    );
    expect((region.shape as RoundedRectangleBorder).side, BorderSide.none);
    final decoration = (region.child as DecoratedBox).decoration as BoxDecoration;
    expect(decoration.color, Theme.of(tester.element(workTitle)).colorScheme.surface);
    expect(
      (await region.buildEntries()).map((item) => item.label),
      isNot(contains(harness.languageProvider.tr('download'))),
    );
    expect(find.ancestor(of: workTitle, matching: find.byType(SwipeRevealCard)), findsNothing);
    final collectedCategory = find.byKey(
      const ValueKey(AsmrCategoryType.collected),
    );
    final contentListFinder = find.descendant(
      of: collectedCategory,
      matching: find.byKey(const PageStorageKey(AsmrCategoryType.collected)),
    );
    final listPadding = tester
        .widget<SliverPadding>(
          find
              .descendant(
                of: contentListFinder,
                matching: find.byType(SliverPadding),
              )
              .first,
        )
        .padding
        .resolve(TextDirection.ltr);
    expect(listPadding.left, LibraryLikeCardMetrics.listHorizontalPadding);
    expect(listPadding.right, LibraryLikeCardMetrics.listHorizontalPadding);
    final workCards = find.descendant(
      of: contentListFinder,
      matching: find.byType(UnifiedContextMenuRegion),
    );
    expect(workCards, findsNWidgets(2));
    expect(
      tester.getBottomLeft(workCards.at(0)).dy,
      closeTo(tester.getTopLeft(workCards.at(1)).dy, 0.01),
    );
  });

  testWidgets('ASMR quick return to top keeps content below expanded header', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(450, 280);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final activePageIndex = ValueNotifier<int>(0);
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
    );
    final harness = AppRuntimeWidgetTestFixture();
    addTearDown(activePageIndex.dispose);
    addTearDown(controller.dispose);
    addTearDown(harness.dispose);

    await tester.pumpWidget(
      harness.build(
        AsmrTab(activeTabIndexListenable: activePageIndex),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      ),
    );
    Finder contentList() => find.descendant(
      of: find.byKey(const ValueKey(AsmrCategoryType.collected)),
      matching: find.byKey(const PageStorageKey(AsmrCategoryType.collected)),
    );

    await pumpUntilFound(tester, contentList());
    final scrollController = tester
        .widget<ScrollView>(contentList())
        .controller!;
    scrollController.jumpTo(scrollController.position.maxScrollExtent);
    await tester.pump();
    expect(scrollController.offset, greaterThan(0));

    activePageIndex.value = 1;
    await tester.pump();
    activePageIndex.value = 0;
    await tester.pump();
    await tester.pump();

    ProviderScope.containerOf(
      tester.element(find.byType(AsmrTab)),
      listen: false,
    ).read(mainScreenControllerProvider).requestScrollToTop(0);
    await tester.pump();
    await tester.pumpAndSettle();

    final firstCard = find
        .descendant(of: contentList(), matching: find.byType(UnifiedContextMenuRegion))
        .first;
    final headerBottom = tester.getBottomLeft(find.byType(TopPageHeader)).dy;
    final firstCardTop = tester.getTopLeft(firstCard).dy;

    expect(scrollController.offset, 0);
    expect(firstCardTop, greaterThanOrEqualTo(headerBottom));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('ASMR work detail builds descendants after entering a folder', (
    tester,
  ) async {
    final nestedTrack = AsmrTrackFile(
      hash: 'nested-track',
      title: 'Nested track',
      type: 'audio',
      streamUrl: 'https://example.com/nested.mp3',
      downloadUrl: 'https://example.com/nested.mp3',
      lowQualityUrl: null,
      duration: const Duration(minutes: 1),
      size: 1024,
      children: const <AsmrTrackFile>[],
      workId: 1,
      workTitle: 'Loaded work',
      sourceId: 'RJ000001',
      relativePath: 'Disc 1/Nested track.mp3',
    );
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
      trackTree: <AsmrTrackFile>[
        AsmrTrackFile(
          hash: 'disc-1',
          title: 'Disc 1',
          type: 'folder',
          streamUrl: null,
          downloadUrl: null,
          lowQualityUrl: null,
          duration: Duration.zero,
          size: 0,
          children: <AsmrTrackFile>[nestedTrack],
          workId: 1,
          workTitle: 'Loaded work',
          sourceId: 'RJ000001',
          relativePath: 'Disc 1',
        ),
      ],
    );
    addTearDown(controller.dispose);
    final harness = AppRuntimeWidgetTestFixture();
    addTearDown(harness.dispose);

    await _pumpAsmrTab(tester, harness, controller);

    await tester.tap(find.text('Loaded work', findRichText: true));
    final folder = find.text('Disc 1', skipOffstage: false);
    for (var i = 0; i < 30 && folder.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }

    await tester.pumpAndSettle();
    await tester.ensureVisible(folder);
    await tester.pumpAndSettle();
    expect(find.text('Disc 1'), findsOneWidget);
    expect(find.text('Nested track'), findsNothing);

    await tester.tap(find.text('Disc 1'));
    await tester.pumpAndSettle();
    expect(find.text('Nested track'), findsOneWidget);
  });

  testWidgets('large ASMR track trees only build visible rows', (
    WidgetTester tester,
  ) async {
    final tree = List<AsmrTrackFile>.generate(
      2000,
      (index) => AsmrTrackFile(
        hash: 'large-$index',
        title: 'Large ASMR track ${index.toString().padLeft(4, '0')}.mp3',
        type: 'audio',
        streamUrl: 'https://example.com/large-$index.mp3',
        downloadUrl: 'https://example.com/large-$index.mp3',
        lowQualityUrl: null,
        duration: const Duration(minutes: 1),
        size: 1024,
        children: const <AsmrTrackFile>[],
        workId: 1,
        workTitle: 'Loaded work',
        sourceId: 'RJ000001',
        relativePath: 'Large ASMR track $index.mp3',
      ),
      growable: false,
    );
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
      trackTree: tree,
    );
    addTearDown(controller.dispose);
    final harness = AppRuntimeWidgetTestFixture();
    addTearDown(harness.dispose);

    await _pumpAsmrTab(tester, harness, controller);
    await tester.tap(find.text('Loaded work', findRichText: true));
    for (
      var i = 0;
      i < 30 &&
          find
              .textContaining('Large ASMR track', findRichText: true)
              .evaluate()
              .isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }

    await tester.pumpAndSettle();
    final builtRows = find.textContaining(
      'Large ASMR track',
      findRichText: true,
    );
    expect(builtRows.evaluate().length, lessThan(100));
    expect(
      find.text('Large ASMR track 1999', findRichText: true),
      findsNothing,
    );

    final trackScroll = Scrollable.of(
      tester.element(builtRows.first),
      axis: Axis.vertical,
    );
    await tester.scrollUntilVisible(
      find.text('Large ASMR track 1999', findRichText: true),
      600,
      scrollable: find.byElementPredicate((element) => element == trackScroll.context),
      maxScrolls: 400,
    );
    expect(
      find.text('Large ASMR track 1999', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets('ASMR download summary stays above content with a long title', (
    WidgetTester tester,
  ) async {
    setTestViewport(tester, const Size(390, 800));
    final work = AsmrWork(
      id: 42,
      title:
          'A deliberately long ASMR work title that wraps across all three supported lines without covering the file list below',
      circleName: 'Circle',
      sourceId: 'RJ000042',
      sourceType: 'DLSITE',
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
    );
    final track = AsmrTrackFile(
      hash: 'track',
      title: 'Track.mp3',
      type: 'audio',
      streamUrl: 'https://example.invalid/track.mp3',
      downloadUrl: 'https://example.invalid/track.mp3',
      lowQualityUrl: null,
      duration: const Duration(minutes: 1),
      size: 1024,
      children: const <AsmrTrackFile>[],
      workId: work.id,
      workTitle: work.title,
      sourceId: work.sourceId,
      relativePath: 'Track.mp3',
    );
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
      trackTree: <AsmrTrackFile>[track],
    );
    final downloads = AsmrDownloadManager(persistTasks: false);
    final harness = AppRuntimeWidgetTestFixture();
    addTearDown(controller.dispose);
    addTearDown(downloads.dispose);
    addTearDown(harness.dispose);
    await harness.languageProvider.setLanguage(AppLanguage.zh);

    await tester.pumpWidget(
      harness.build(
        AsmrDownloadPage(work: work),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
          asmrDownloadManagerProvider.overrideWithValue(downloads),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final summary = find.byKey(const ValueKey<String>('asmr_download_summary'));
    final fileList = find.byKey(
      const ValueKey<String>('asmr_download_file_list'),
    );
    final downloadButton = find.byKey(
      const ValueKey<String>('asmr_download_start_button'),
    );
    expect(summary, findsOneWidget);
    expect(fileList, findsOneWidget);
    expect(downloadButton, findsOneWidget);
    expect(
      find.descendant(of: downloadButton, matching: find.text('下载')),
      findsOneWidget,
    );
    expect(tester.getSize(summary).height, greaterThan(100));
    expect(
      tester.getRect(find.text('Track.mp3')).top -
          tester.getRect(summary).bottom,
      greaterThanOrEqualTo(8),
    );
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final inSearch in [false, true]) {
      testWidgets(
        'hidden ASMR category retains its subtree on $platform, search=$inSearch',
        (tester) async {
          setTestViewport(tester, const Size(360, 650));
          final fixture = AppRuntimeWidgetTestFixture();
          final controller = _QueuedEmptyAsmrLibraryController(
            services: createTestAsmrServices(),
          );
          addTearDown(fixture.dispose);
          addTearDown(controller.dispose);
          await _pumpAsmrTab(tester, fixture, controller, wait: false);
          await tester.pumpAndSettle();
          if (inSearch) {
            await tester.tap(
              find.byKey(const ValueKey<String>('asmr_search_button')),
            );
            await tester.pumpAndSettle();
            await _submitSearchQuery(tester, 'work');
            await tester.pumpAndSettle();
          }
          void select(AsmrCategoryType category) {
            if (inSearch) {
              tester
                  .widget<AppSearchPageScaffold<AsmrCategoryType>>(
                    find.byType(AppSearchPageScaffold<AsmrCategoryType>),
                  )
                  .onCategorySelected!(category);
            } else {
              tester
                  .widget<HeaderSegmentedCategoryBar<AsmrCategoryType>>(
                    find.byType(HeaderSegmentedCategoryBar<AsmrCategoryType>),
                  )
                  .onSelected(category);
            }
          }

          final collectedList = find.descendant(
            of: find.byKey(
              inSearch
                  ? const ValueKey<String>('asmr_search_collected')
                  : const ValueKey(AsmrCategoryType.collected),
            ),
            matching: find.byKey(
              const PageStorageKey(AsmrCategoryType.collected),
            ),
          );
          final outgoingScroll = tester
              .widget<ScrollView>(collectedList)
              .controller!;
          final collectedElement = tester.element(collectedList);
          unawaited(
            outgoingScroll.animateTo(
              outgoingScroll.offset + 100,
              duration: const Duration(seconds: 1),
              curve: Curves.linear,
            ),
          );
          expect(outgoingScroll.position.isScrollingNotifier.value, isTrue);
          final outgoingOffset = outgoingScroll.offset;
          controller.completeRecommendationRefresh();
          select(AsmrCategoryType.recommendation);
          expect(outgoingScroll.position.isScrollingNotifier.value, isFalse);
          expect(outgoingScroll.offset, outgoingOffset);
          await tester.pumpAndSettle();
          await tester.pump(UiInteractionCoordinator.instance.idleDelay);
          await tester.pumpAndSettle();
          final collectedReads =
              controller.categoryViewReadCounts[AsmrCategoryType.collected];
          select(AsmrCategoryType.history);
          await tester.pumpAndSettle();
          await tester.pump(UiInteractionCoordinator.instance.idleDelay);
          await tester.pumpAndSettle();
          expect(
            controller.categoryViewReadCounts[AsmrCategoryType.collected],
            collectedReads,
          );
          select(AsmrCategoryType.collected);
          await tester.pumpAndSettle();
          await tester.pump(UiInteractionCoordinator.instance.idleDelay);
          await tester.pumpAndSettle();
          expect(tester.element(collectedList), same(collectedElement));
          expect(
            tester.widget<ScrollView>(collectedList).controller,
            same(outgoingScroll),
          );
          if (!inSearch) {
            expect(
              controller.categoryViewReadCounts[AsmrCategoryType.collected],
              greaterThan(collectedReads!),
            );
          }
          expect(find.text('Loaded work', findRichText: true), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }
    testWidgets(
      'ASMR search resumes a covered pending refresh on $platform',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        final controller = _QueuedEmptyAsmrLibraryController(
          services: createTestAsmrServices(),
          delayCollectedSearch: true,
        );
        addTearDown(fixture.dispose);
        addTearDown(controller.dispose);
        await _pumpAsmrTab(tester, fixture, controller, wait: false);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('asmr_search_button')),
        );
        await tester.pumpAndSettle();
        final source = Object();
        final interaction = UiInteractionCoordinator.instance;
        interaction.beginInteraction(source);
        addTearDown(() => interaction.cancelInteraction(source));
        final search = find.byType(AppSearchPageScaffold<AsmrCategoryType>);
        tester
            .widget<AppSearchPageScaffold<AsmrCategoryType>>(search)
            .onSubmitted('sleep');
        final navigator = Navigator.of(tester.element(search));
        unawaited(
          navigator.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Covered search')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        interaction.endInteraction(source);
        await tester.pump(interaction.idleDelay);
        await tester.pump(interaction.idleDelay);
        await tester.pump();
        expect(controller.collectedSearchRefreshCount, 0);
        navigator.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(interaction.idleDelay);
        await tester.pump(interaction.idleDelay);
        await tester.pump();
        expect(controller.collectedSearchRefreshCount, 1);
        controller.completeCollectedSearchRefresh();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );
    for (final leaveBeforeIdle in [false, true]) {
      testWidgets(
        'ASMR automatic pagination waits for idle on $platform, leave=$leaveBeforeIdle',
        (tester) async {
          final interaction = UiInteractionCoordinator.instance;
          final fixture = AppRuntimeWidgetTestFixture();
          final controller = _QueuedEmptyAsmrLibraryController(
            services: createTestAsmrServices(),
            collectedHasMore: true,
          );
          addTearDown(fixture.dispose);
          addTearDown(controller.dispose);
          final source = Object();
          interaction.beginInteraction(source);
          addTearDown(() => interaction.cancelInteraction(source));
          await _pumpAsmrTab(tester, fixture, controller, wait: false);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          expect(controller.loadMoreCount, 0);
          if (leaveBeforeIdle) await tester.pumpWidget(const SizedBox.shrink());
          interaction.endInteraction(source);
          await tester.pump(interaction.idleDelay);
          if (!leaveBeforeIdle) await _waitForAsmrContent(tester);
          expect(controller.loadMoreCount, leaveBeforeIdle ? 0 : 1);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }
  }

  testWidgets('ASMR pagination shows progress without a pull-up hint', (
    tester,
  ) async {
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
      collectedHasMore: true,
    );
    addTearDown(controller.dispose);
    final harness = AppRuntimeWidgetTestFixture();
    addTearDown(harness.dispose);

    await _pumpAsmrTab(tester, harness, controller);

    final collectedList = find.byKey(
      const ValueKey(AsmrCategoryType.collected),
    );
    expect(
      find.descendant(
        of: collectedList,
        matching: find.byKey(const ValueKey<String>('asmr_load_more_progress')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: collectedList,
        matching: find.byKey(
          const ValueKey<String>('asmr_load_more_retry_hint'),
        ),
      ),
      findsNothing,
    );
    expect(controller.loadMoreCount, 1);
  });

  testWidgets('ASMR pagination failure retries only after a manual pull-up', (
    tester,
  ) async {
    final coordinator = UiInteractionCoordinator.instance;
    coordinator.resetForTest();
    addTearDown(coordinator.resetForTest);
    final controller = _QueuedEmptyAsmrLibraryController(
      services: createTestAsmrServices(),
      collectedHasMore: true,
      needsRetry: true,
    );
    addTearDown(controller.dispose);
    final harness = AppRuntimeWidgetTestFixture();
    addTearDown(harness.dispose);

    await _pumpAsmrTab(tester, harness, controller);

    final collectedList = find.byKey(
      const ValueKey(AsmrCategoryType.collected),
    );
    expect(
      find.descendant(
        of: collectedList,
        matching: find.byKey(
          const ValueKey<String>('asmr_load_more_retry_hint'),
        ),
      ),
      findsOneWidget,
    );
    expect(controller.loadMoreCount, 0);

    await tester.drag(collectedList, const Offset(0, -180));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));

    expect(controller.loadMoreCount, 1);
    coordinator.finishInteractionsForTest();
    final progress = find.descendant(
      of: collectedList,
      matching: find.byKey(const ValueKey<String>('asmr_load_more_progress')),
    );
    for (var frame = 0; frame < 20 && progress.evaluate().isEmpty; frame++) {
      await tester.pump();
    }
    expect(progress, findsOneWidget);
    final retryHint = find.descendant(
      of: collectedList,
      matching: find.byKey(
        const ValueKey<String>('asmr_load_more_retry_hint'),
      ),
    );
    expect(retryHint, findsOneWidget);
    await tester.pump(kAppFadeDuration ~/ 2);
    final fade = find.ancestor(
      of: retryHint,
      matching: find.byType(FadeTransition),
    );
    expect(
      tester.widget<FadeTransition>(fade.first).opacity.value,
      inExclusiveRange(0, 1),
    );
    await tester.pump(
      kAppFadeDuration -
          (kAppFadeDuration ~/ 2) +
          const Duration(milliseconds: 1),
    );
    await tester.pump();
    expect(retryHint, findsNothing);
  });

  testWidgets('app shell does not render a custom startup overlay', (
    tester,
  ) async {
    await _pumpAppShell(tester, waitForStartup: false);
    await tester.pump();

    const overlayKey = ValueKey<String>('main_bootstrap_overlay');
    expect(find.byKey(overlayKey), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('main_page_stack')),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 750));
    await tester.pump();
  });

  testWidgets('presentation preferences settle before mounting the framework', (
    tester,
  ) async {
    final presentation = Completer<void>();
    var settledCalls = 0;
    await _pumpAppShell(
      tester,
      waitForStartup: false,
      presentationInitializer: () => presentation.future,
      onBootstrapSettled: () => settledCalls++,
    );
    await tester.pump();
    expect(find.byType(MainScreen), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('app_bootstrap_loading')),
      findsOneWidget,
    );
    expect(settledCalls, 0);
    presentation.complete();
    await tester.pump();
    await tester.pump();
    expect(find.byType(MainScreen), findsOneWidget);
    expect(settledCalls, 1);
    await tester.pump(const Duration(milliseconds: 750));
  });

  testWidgets(
    'startup framework keeps its destination while core and secondary data load',
    (tester) async {
      final runtime = Completer<void>();
      final downloads = Completer<void>();
      final asmrLibrary = Completer<void>();
      var settledCalls = 0;

      await _pumpAppShell(
        tester,
        waitForStartup: false,
        runtimeInitializer: () => runtime.future,
        secondaryInitializer: () =>
            Future.wait<void>([downloads.future, asmrLibrary.future]),
        configureSettings: (settings) {
          settings.showLocalLibrary = false;
          settings.showMyPage = false;
          settings.startupPage = StartupPage.playlist;
        },
        onBootstrapSettled: () => settledCalls++,
      );
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey<String>('app_bootstrap_loading')),
        findsNothing,
      );
      expect(find.byType(MainScreen), findsOneWidget);
      final mainScreen = tester.element(find.byType(MainScreen));
      final stackFinder = find.byKey(const ValueKey<String>('main_page_stack'));
      final stack = tester.widget<AppFadeThroughIndexedStack>(stackFinder);
      expect(stack.itemCount, 3);
      expect(stack.index, 1);
      expect(settledCalls, 1);

      await _pumpMainScreenAnimations(tester, startup: true);
      await _tapSettingsDestination(tester);
      expect(tester.widget<AppFadeThroughIndexedStack>(stackFinder).index, 2);

      runtime.complete();
      downloads.complete();
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('app_bootstrap_loading')),
        findsNothing,
      );
      expect(tester.element(find.byType(MainScreen)), same(mainScreen));
      expect(tester.widget<AppFadeThroughIndexedStack>(stackFinder).index, 2);
      expect(settledCalls, 1);

      asmrLibrary.complete();
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const ValueKey<String>('app_bootstrap_loading')),
        findsNothing,
      );
      expect(find.byType(MainScreen), findsOneWidget);
      expect(tester.element(find.byType(MainScreen)), same(mainScreen));
      expect(tester.widget<AppFadeThroughIndexedStack>(stackFinder).index, 2);
      expect(settledCalls, 1);
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pump();
      expect(settledCalls, 1);
    },
  );

  testWidgets('core startup retry preserves the mounted main screen', (
    tester,
  ) async {
    var attempts = 0;
    var secondaryStarts = 0;
    await _pumpAppShell(
      tester,
      waitForStartup: false,
      runtimeInitializer: () async {
        if (++attempts == 1) throw StateError('core unavailable');
      },
      secondaryInitializer: () async => secondaryStarts++,
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();
    final mainScreen = tester.element(find.byType(MainScreen));
    expect(
      find.byKey(const ValueKey<String>('app_error_view')),
      findsOneWidget,
    );
    expect(secondaryStarts, 0);
    await tester.tap(
      find.byKey(const ValueKey<String>('startup_retry_button')),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('app_error_view')), findsNothing);
    expect(tester.element(find.byType(MainScreen)), same(mainScreen));
    expect(attempts, 2);
    await tester.pump(const Duration(milliseconds: 750));
    await pumpAndSettleWithAsync(tester);
    expect(secondaryStarts, 1);
  });

  testWidgets(
    'secondary startup waits for interaction idle after a generation change',
    (tester) async {
      final interaction = UiInteractionCoordinator.instance;
      final scrolling = Object();
      var secondaryStarts = 0;
      interaction.beginInteraction(scrolling);
      await _pumpAppShell(
        tester,
        waitForStartup: false,
        secondaryInitializer: () async => secondaryStarts++,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(MainScreen), findsOneWidget);
      expect(secondaryStarts, 0);
      interaction.beginGeneration();
      await tester.pump(const Duration(milliseconds: 200));
      expect(secondaryStarts, 0);
      interaction.finishInteractionsForTest();
      await tester.pump();
      expect(secondaryStarts, 1);
      await tester.pump(const Duration(milliseconds: 750));
      expect(secondaryStarts, 1);
    },
  );

  testWidgets('fresh install settles startup while onboarding is visible', (
    tester,
  ) async {
    final initialization = Completer<void>();
    var settledCalls = 0;

    await _pumpAppShell(
      tester,
      waitForStartup: false,
      shouldShowOnboarding: true,
      runtimeInitializer: () => initialization.future,
      onBootstrapSettled: () => settledCalls++,
    );
    await tester.pump();

    expect(settledCalls, 1);
    expect(find.byType(MainScreen), findsNothing);

    initialization.complete();
    await tester.pump();
    await tester.pump();

    expect(settledCalls, 1);
    expect(find.byType(MainScreen), findsNothing);
  });

  testWidgets('app root releases runtime ownership before leaving onboarding', (
    tester,
  ) async {
    var released = 0;
    final releaseComplete = Completer<void>();
    await _pumpAppShell(
      tester,
      shouldShowOnboarding: true,
      disposeSecondaryData: () {
        released++;
        releaseComplete.complete();
      },
    );
    expect(find.byType(MainScreen), findsNothing);
    expect(released, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    // Shutdown drains startup futures after the root stops scheduling frames.
    for (var frame = 0; frame < 100 && !releaseComplete.isCompleted; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    expect(released, 1);
  });

  testWidgets(
    'MusicPlayerApp phone orientation follows visible page routes',
    (tester) async {
      setTestViewport(tester, const Size(390, 820));
      tester.view.display.size = const Size(1170, 2460);
      tester.view.display.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(1170, 2460);
      addTearDown(tester.view.display.reset);
      final calls = <List<DeviceOrientation>>[];
      final orientation = AppOrientationController(
        setPreferredOrientations: (value) async => calls.add(List.of(value)),
      );
      await _pumpAppShell(tester, orientationController: orientation);
      expect(calls.last, AppOrientationPolicy.portrait.allowedOrientations);
      final root = Navigator.of(
        tester.element(find.byType(MainScreen)),
        rootNavigator: true,
      );
      unawaited(
        root.push(buildSessionDetailRoute(sessionId: 'orientation_session')),
      );
      await _pumpMainScreenAnimations(tester);
      expect(calls.last, AppOrientationPolicy.rotatable.allowedOrientations);
      final detailCalls = calls.length;
      unawaited(
        showDialog<void>(
          context: root.context,
          builder: (_) =>
              const AlertDialog(content: Text('Orientation dialog')),
        ),
      );
      await _pumpMainScreenAnimations(tester);
      expect(calls.length, detailCalls);
      root.pop();
      await _pumpMainScreenAnimations(tester);
      expect(calls.length, detailCalls);
      unawaited(
        root.push(
          buildAppPageRoute<void>(
            context: root.context,
            child: const Scaffold(body: Text('Ordinary covering page')),
          ),
        ),
      );
      await _pumpMainScreenAnimations(tester);
      expect(calls.last, AppOrientationPolicy.portrait.allowedOrientations);
      root.pop();
      await _pumpMainScreenAnimations(tester);
      expect(calls.last, AppOrientationPolicy.rotatable.allowedOrientations);
      await tester.tap(
        find.byKey(const ValueKey('session_detail_close_button')),
      );
      await _pumpMainScreenAnimations(tester);
      await tester.pumpAndSettle();
      expect(calls.last, AppOrientationPolicy.portrait.allowedOrientations);
      expect(calls, [
        AppOrientationPolicy.portrait.allowedOrientations,
        AppOrientationPolicy.rotatable.allowedOrientations,
        AppOrientationPolicy.portrait.allowedOrientations,
        AppOrientationPolicy.rotatable.allowedOrientations,
        AppOrientationPolicy.portrait.allowedOrientations,
      ]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 200));
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'sleep mode opened from large-screen landscape playback fills the view and restores rotation',
    (tester) async {
      const portrait = Size(640, 1024);
      const landscape = Size(1024, 640);
      setTestViewport(tester, portrait);
      final orientations = <List<DeviceOrientation>>[];
      final modes = <SystemUiMode>[];
      final session = _createSession(id: 'sleep_session', currentTrackPath: '/audio/sleep.mp3', state: const PlayerState(true, ProcessingState.ready));
      await _pumpAppShell(
        tester,
        additionalPlaybackSessions: [session],
        orientationController: AppOrientationController(
          setPreferredOrientations: (value) async => orientations.add(value),
          setSystemUiMode: (mode) async => modes.add(mode),
        ),
      );
      final navigator = Navigator.of(tester.element(find.byType(MainScreen)));
      unawaited(navigator.push(buildSessionDetailRoute(sessionId: session.id)));
      await _pumpMainScreenAnimations(tester);
      tester.view.physicalSize = landscape;
      await _pumpMainScreenAnimations(tester);

      expect(
        find.byKey(const ValueKey('session_detail_sleep_button')),
        findsNothing,
      );
      unawaited(
        BedtimeCanvasPage.open(tester.element(find.byType(SessionDetailPage))),
      );
      await _pumpMainScreenAnimations(tester);
      final canvas = find.byType(BedtimeCanvasPage);
      expect(tester.getRect(canvas), Offset.zero & landscape);
      expect(
        orientations.last,
        AppOrientationPolicy.landscape.allowedOrientations,
      );
      expect(modes, [SystemUiMode.immersiveSticky]);

      navigator.pop();
      await _pumpMainScreenAnimations(tester);
      expect(canvas, findsNothing);
      expect(
        orientations.last,
        AppOrientationPolicy.rotatable.allowedOrientations,
      );
      expect(modes, [SystemUiMode.immersiveSticky]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kAndroidPlatform,
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'MusicPlayerApp route orientation applies on large displays on $platform',
      (tester) async {
        setTestViewport(tester, const Size(390, 820));
        tester.view.display.size = const Size(1600, 2560);
        tester.view.display.devicePixelRatio = 2;
        tester.view.physicalSize = platform == TargetPlatform.windows
            ? const Size(2560, 1600)
            : const Size(780, 1640);
        addTearDown(tester.view.display.reset);
        final calls = <List<DeviceOrientation>>[];
        final orientation = AppOrientationController(
          setPreferredOrientations: (value) async => calls.add(List.of(value)),
        );
        await _pumpAppShell(tester, orientationController: orientation);
        if (platform == TargetPlatform.android) {
          expect(calls.last, AppOrientationPolicy.portrait.allowedOrientations);
        } else {
          expect(calls, isEmpty);
        }
        final root = Navigator.of(
          tester.element(find.byType(MainScreen)),
          rootNavigator: true,
        );
        unawaited(
          root.push(buildSessionDetailRoute(sessionId: 'orientation_session')),
        );
        await _pumpMainScreenAnimations(tester);
        root.pop();
        await _pumpMainScreenAnimations(tester);
        tester.view.physicalSize = platform == TargetPlatform.windows
            ? const Size(2400, 1600)
            : const Size(860, 1640);
        await _pumpMainScreenAnimations(tester);
        if (platform == TargetPlatform.android) {
          expect(calls, [
            AppOrientationPolicy.portrait.allowedOrientations,
            AppOrientationPolicy.rotatable.allowedOrientations,
            AppOrientationPolicy.portrait.allowedOrientations,
          ]);
        } else {
          expect(calls, isEmpty);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets('app shell supports Android landscape navigation', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = const Size(2400, 1080);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetPhysicalSize();
    });
    final captureKey = GlobalKey();
    await _pumpAppShell(
      tester,
      captureKey: captureKey,
      includePlaybackSession: false,
    );

    final navigationRail = find.byType(NavigationRail);
    expect(navigationRail, findsOneWidget);
    final expandedRail = tester.widget<NavigationRail>(navigationRail);
    expect(expandedRail.extended, isTrue);
    expect(expandedRail.minWidth, 64);
    expect(expandedRail.minExtendedWidth, 244);
    final sidebarShell = find.ancestor(
      of: navigationRail,
      matching: find.byWidgetPredicate(
        (widget) => widget is Container && widget.key == const ValueKey(true),
      ),
    );
    expect(sidebarShell, findsOneWidget);
    expect(
      find.ancestor(
        of: navigationRail,
        matching: find.byType(AnimatedContainer),
      ),
      findsNothing,
    );
    expect(
      tester
          .widgetList<Theme>(
            find.ancestor(of: navigationRail, matching: find.byType(Theme)),
          )
          .any((theme) => theme.data.splashFactory == NoSplash.splashFactory),
      isTrue,
    );
    expect(
      tester
          .widgetList<Theme>(
            find.ancestor(of: navigationRail, matching: find.byType(Theme)),
          )
          .any(
            (theme) =>
                theme.data.navigationRailTheme.indicatorShape is CircleBorder,
          ),
      isTrue,
    );
    expect(
      find.ancestor(
        of: navigationRail,
        matching: find.byType(SingleChildScrollView),
      ),
      findsNothing,
    );
    expect(
      find.ancestor(of: navigationRail, matching: find.byType(FittedBox)),
      findsNothing,
    );
    final settingsNavigationIcon = find.byKey(
      const ValueKey<String>('main_destination_nav_settings'),
    );
    expect(settingsNavigationIcon, findsOneWidget);
    expect(
      tester.widget<Icon>(settingsNavigationIcon).size,
      closeTo(
        AppDesignTokens.opticalIconSize(Icons.settings_outlined, 21),
        0.001,
      ),
    );
    expect(
      find.descendant(
        of: navigationRail,
        matching: find.byIcon(Icons.settings_outlined),
      ),
      findsNothing,
    );

    final expandedMenuButton = find.descendant(
      of: navigationRail,
      matching: find.byIcon(Icons.menu_open_rounded),
    );
    expect(expandedMenuButton, findsOneWidget);
    expect(tester.getSize(expandedMenuButton), isNot(Size.zero));
    final menuButton = tester.widget<IconButton>(
      find.ancestor(of: expandedMenuButton, matching: find.byType(IconButton)),
    );
    expect(
      (menuButton.style?.shape ??
              IconButtonTheme.of(
                tester.element(expandedMenuButton),
              ).style?.shape)
          ?.resolve({}) is CircleBorder,
      isTrue,
    );
    final expandedMenuX = tester.getCenter(expandedMenuButton).dx;
    final viewport = find.byKey(
      const ValueKey('landscape_navigation_viewport'),
    );
    final expandedWidth = tester.getSize(viewport).width;
    final focusedIcon = find.byKey(
      const ValueKey<String>('main_destination_show_asmr_one'),
    );
    final settingsIcon = find.byKey(
      const ValueKey<String>('main_destination_nav_settings'),
    );
    void expectSettingsIconVisible() {
      expect(settingsIcon, findsOneWidget);
      expect(tester.getSize(settingsIcon).isEmpty, isFalse);
      expect(
        tester.getRect(viewport).contains(tester.getCenter(settingsIcon)),
        isTrue,
      );
      final fades = find.ancestor(
        of: settingsIcon,
        matching: find.bySubtype<FadeTransition>(),
      );
      expect(
        tester
            .widgetList<FadeTransition>(fades)
            .every((fade) => fade.opacity.value == 1),
        isTrue,
      );
    }

    final expandedIconGap =
        tester.getCenter(settingsIcon).dy - tester.getCenter(focusedIcon).dy;
    expect(expandedIconGap, greaterThan(0));

    Future<int> railPixel(Offset point) async =>
        (await tester.runAsync(() async {
          final capture = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(captureKey),
          );
          final image = await capture.toImage();
          try {
            final bytes = (await image.toByteData())!;
            final local = capture.globalToLocal(point);
            return bytes.getUint32(
              (local.dy.floor() * image.width + local.dx.floor()) * 4,
            );
          } finally {
            image.dispose();
          }
        }))!;
    final viewportRect = tester.getRect(viewport);
    final outerHighlight = Offset(
      viewportRect.right - 48,
      tester.getCenter(focusedIcon).dy,
    );
    final background = await railPixel(
      Offset(viewportRect.right - 48, tester.getCenter(settingsIcon).dy),
    );
    final highlight = await railPixel(outerHighlight);
    expect(highlight, isNot(background));

    await tester.tap(expandedMenuButton);
    await tester.pump();
    final collapsingStartX = tester
        .getCenter(find.byIcon(Icons.menu_rounded))
        .dx;
    expect(collapsingStartX, closeTo(tester.getCenter(focusedIcon).dx, 0.1));
    expect(collapsingStartX, closeTo(tester.getCenter(settingsIcon).dx, 0.1));
    expect(tester.getSize(viewport).width, expandedWidth);
    expect(await railPixel(outerHighlight), highlight);
    await tester.pump(const Duration(milliseconds: 100));
    final collapsingMiddleX = tester
        .getCenter(find.byIcon(Icons.menu_rounded))
        .dx;
    expect(collapsingMiddleX, closeTo(tester.getCenter(focusedIcon).dx, 0.1));
    expect(collapsingMiddleX, closeTo(tester.getCenter(settingsIcon).dx, 0.1));
    final animatingWidth = tester.getSize(viewport).width;
    expect(
      animatingWidth,
      inExclusiveRange(expandedRail.minWidth!, expandedWidth),
    );
    final collapsingIconGap =
        tester.getCenter(settingsIcon).dy - tester.getCenter(focusedIcon).dy;
    expect(collapsingIconGap, greaterThan(0));
    expectSettingsIconVisible();
    await tester.pumpAndSettle();
    final collapsedMenuX = tester.getCenter(find.byIcon(Icons.menu_rounded)).dx;
    expect((expandedMenuX - collapsedMenuX).abs(), lessThan(20));
    expect(collapsedMenuX, closeTo(tester.getCenter(focusedIcon).dx, 0.1));
    expect(collapsedMenuX, closeTo(tester.getCenter(settingsIcon).dx, 0.1));
    for (final x in [collapsingStartX, collapsingMiddleX]) {
      expect(x, inInclusiveRange(collapsedMenuX - 1, expandedMenuX + 1));
    }
    expect(tester.getSize(viewport).width, expandedRail.minWidth);
    expect(
      tester.getCenter(settingsIcon).dy - tester.getCenter(focusedIcon).dy,
      greaterThan(0),
    );
    expectSettingsIconVisible();
    await tester.tap(find.byIcon(Icons.menu_rounded));
    await tester.pump();
    final expandingStartX = tester
        .getCenter(find.byIcon(Icons.menu_open_rounded))
        .dx;
    await tester.pump(const Duration(milliseconds: 100));
    final expandingMiddleX = tester
        .getCenter(find.byIcon(Icons.menu_open_rounded))
        .dx;
    final expandingIconGap =
        tester.getCenter(settingsIcon).dy - tester.getCenter(focusedIcon).dy;
    expect(expandingIconGap, greaterThan(0));
    expectSettingsIconVisible();
    await tester.pumpAndSettle();
    for (final x in [expandingStartX, expandingMiddleX]) {
      expect(x, inInclusiveRange(collapsedMenuX - 1, expandedMenuX + 1));
    }
    expect(
      tester.getCenter(find.byIcon(Icons.menu_open_rounded)).dx,
      closeTo(expandedMenuX, 0.1),
    );
    expect(
      tester.getCenter(settingsIcon).dy - tester.getCenter(focusedIcon).dy,
      closeTo(expandedIconGap, 0.1),
    );
    expect(find.byType(ActiveSessionCarousel), findsNothing);
    debugDefaultTargetPlatformOverride = null;
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile landscape menu toggle aligns with collapsed icons', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(2310, 1080);
    tester.view.padding = const FakeViewPadding(top: 72);
    tester.view.viewPadding = const FakeViewPadding(top: 72);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
      tester.view.resetPadding();
      tester.view.resetViewPadding();
    });
    await _pumpAppShell(tester, includePlaybackSession: false);

    await tester.tap(find.byIcon(Icons.menu_open_rounded));
    await tester.pumpAndSettle();

    final menuX = tester.getCenter(find.byIcon(Icons.menu_rounded)).dx;
    for (final label in ['show_asmr_one', 'nav_settings']) {
      final icon = find.byKey(ValueKey<String>('main_destination_$label'));
      expect(icon, findsOneWidget);
      expect(tester.getCenter(icon).dx, closeTo(menuX, 0.1));
    }
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows menu icons stay visible when collapsed', (tester) async {
    setTestViewport(tester, const Size(1280, 800));
    await _pumpAppShell(tester, includePlaybackSession: false);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.element(find.byType(MainScreen)).markNeedsBuild();
    await tester.pump();

    final selectedIcon = find.byKey(
      const ValueKey<String>('main_destination_show_asmr_one'),
    );
    final otherIcon = find.byKey(
      const ValueKey<String>('main_destination_nav_settings'),
    );
    double iconGap() =>
        (tester.getCenter(otherIcon) - tester.getCenter(selectedIcon)).distance;

    final expandedGap = iconGap();
    expect(expandedGap, greaterThan(0));
    final expandedMenuX = tester
        .getCenter(find.byIcon(Icons.menu_open_rounded))
        .dx;
    await tester.tap(find.byIcon(Icons.menu_open_rounded));
    await tester.pump();
    final collapsingStartX = tester
        .getCenter(find.byIcon(Icons.menu_rounded))
        .dx;
    expect(collapsingStartX, closeTo(tester.getCenter(selectedIcon).dx, 0.1));
    expect(collapsingStartX, closeTo(tester.getCenter(otherIcon).dx, 0.1));
    await tester.pump(const Duration(milliseconds: 100));
    final collapsingMiddleX = tester
        .getCenter(find.byIcon(Icons.menu_rounded))
        .dx;
    expect(collapsingMiddleX, closeTo(tester.getCenter(selectedIcon).dx, 0.1));
    expect(collapsingMiddleX, closeTo(tester.getCenter(otherIcon).dx, 0.1));
    await tester.pumpAndSettle();
    final collapsedMenuX = tester.getCenter(find.byIcon(Icons.menu_rounded)).dx;
    expect((expandedMenuX - collapsedMenuX).abs(), lessThan(20));
    expect(collapsedMenuX, closeTo(tester.getCenter(selectedIcon).dx, 0.1));
    expect(collapsedMenuX, closeTo(tester.getCenter(otherIcon).dx, 0.1));
    for (final x in [collapsingStartX, collapsingMiddleX]) {
      expect(x, inInclusiveRange(collapsedMenuX - 1, expandedMenuX + 1));
    }
    expect(
      tester
          .getSize(find.byKey(const ValueKey('landscape_navigation_viewport')))
          .width,
      64,
    );
    expect(iconGap(), closeTo(expandedGap, 0.1));
    final viewport = find.byKey(const ValueKey('landscape_navigation_viewport'));
    expect(tester.getSize(otherIcon).isEmpty, isFalse);
    expect(
      tester.getRect(viewport).contains(tester.getCenter(otherIcon)),
      isTrue,
    );

    await tester.tap(find.byIcon(Icons.menu_rounded));
    await tester.pump();
    final expandingStartX = tester
        .getCenter(find.byIcon(Icons.menu_open_rounded))
        .dx;
    await tester.pump(const Duration(milliseconds: 100));
    final expandingMiddleX = tester
        .getCenter(find.byIcon(Icons.menu_open_rounded))
        .dx;
    await tester.pumpAndSettle();
    for (final x in [expandingStartX, expandingMiddleX]) {
      expect(x, inInclusiveRange(collapsedMenuX - 1, expandedMenuX + 1));
    }
    expect(
      tester.getCenter(find.byIcon(Icons.menu_open_rounded)).dx,
      closeTo(expandedMenuX, 0.1),
    );
    expect(iconGap(), closeTo(expandedGap, 0.1));
    await tester.tapAt(tester.getCenter(otherIcon));
    await _pumpMainScreenAnimations(tester);
    expect(find.byType(SettingsTab).hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final hideBeforeRotation in [false, true]) {
    testWidgets(
      'fullscreen video exit retains system bar inset on first rotation '
      'with bars hidden before rotation $hideBeforeRotation',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        setTestViewport(tester, const Size(800, 1400));
        tester.view.padding = const FakeViewPadding(top: 32);
        tester.view.viewPadding = const FakeViewPadding(top: 32);
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPadding();
          tester.view.resetViewPadding();
        });
        final orientation = AppOrientationController(
          setPreferredOrientations: (_) async {},
          setSystemUiMode: (_) async {},
        );
        final capture = GlobalKey();
        await _pumpAppShell(
          tester,
          captureKey: capture,
          playbackTrack: testMusicTrack(
            name: 'Video',
            path: '/videos/insets.mp4',
            groupKey: '/videos',
            groupTitle: 'Videos',
          ).copyWith(isVideo: true),
          orientationController: orientation,
        );
        final navigator = Navigator.of(tester.element(find.byType(MainScreen)));
        final lease = await orientation.enterVideoFullscreen();
        addTearDown(lease.release);
        unawaited(
          navigator.push<void>(
            buildAppPageRoute<void>(
              context: navigator.context,
              fullscreenDialog: true,
              child: SessionVideoFullscreenPage(
                sessionId: 'orientation_session',
                trackPath: '/videos/insets.mp4',
                fullscreenLease: lease,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final exit = find.byKey(const ValueKey('fullscreen_video_exit'));
        final headerCenterY =
            AppPageHeaderMetrics.padding.top +
            AppPageHeaderMetrics.buttonSize / 2;
        expect(tester.getCenter(exit).dy, 32 + headerCenterY);

        if (hideBeforeRotation) {
          tester.view.padding = FakeViewPadding.zero;
          tester.view.viewPadding = FakeViewPadding.zero;
          await tester.pump();
          expect(tester.getCenter(exit).dy, 32 + headerCenterY);
        }
        tester.view.physicalSize = const Size(1400, 800);
        if (!hideBeforeRotation) {
          tester.view.padding = const FakeViewPadding(top: 24);
          tester.view.viewPadding = const FakeViewPadding(top: 24);
        }
        await tester.pumpAndSettle();
        final landscapeInset = hideBeforeRotation ? 32.0 : 24.0;
        expect(tester.getCenter(exit).dy, landscapeInset + headerCenterY);

        tester.view.padding = FakeViewPadding.zero;
        tester.view.viewPadding = FakeViewPadding.zero;
        await tester.pump();
        expect(tester.getCenter(exit).dy, landscapeInset + headerCenterY);
        // Once reported, the actual landscape inset replaces the portrait fallback.
        tester.view.padding = const FakeViewPadding(top: 24);
        tester.view.viewPadding = const FakeViewPadding(top: 24);
        await tester.pump();
        expect(tester.getCenter(exit).dy, 24 + headerCenterY);
        tester.view.padding = FakeViewPadding.zero;
        tester.view.viewPadding = FakeViewPadding.zero;
        await tester.pump();
        expect(tester.getCenter(exit).dy, 24 + headerCenterY);

        Future<int> exitWhitePixels() async {
          final rect = tester.getRect(exit);
          return (await tester.runAsync(() async {
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(capture),
            );
            final image = await boundary.toImage();
            final bytes = (await image.toByteData())!;
            var count = 0;
            for (var y = rect.top.ceil(); y < rect.bottom.floor(); y++) {
              for (var x = rect.left.ceil(); x < rect.right.floor(); x++) {
                final index = (y * image.width + x) * 4;
                if (bytes.getUint8(index) > 200 &&
                    bytes.getUint8(index + 1) > 200 &&
                    bytes.getUint8(index + 2) > 200) {
                  count++;
                }
              }
            }
            image.dispose();
            return count;
          }))!;
        }

        for (var cycle = 0; cycle < 3; cycle++) {
          await tester.pump(const Duration(seconds: 3));
          await tester.pumpAndSettle();
          tester.view.physicalSize = cycle.isEven
              ? const Size(800, 1400)
              : const Size(1400, 800);
          await tester.pumpAndSettle();
          expect(await exitWhitePixels(), 0);
          await tester.tap(
            find.byKey(const ValueKey('fullscreen_video_gesture_surface')),
          );
          // Single taps wait for the double-tap recognition window.
          await tester.pump(const Duration(milliseconds: 350));
          await tester.pumpAndSettle();
          expect(
            tester.widget<AnimatedOpacity>(find.byKey(
              const ValueKey('fullscreen_video_controls'),
            )).opacity,
            1,
          );
          expect(await exitWhitePixels(), greaterThan(10));
        }
        tester.view.physicalSize = const Size(1400, 800);
        await tester.pumpAndSettle();
        await tester.tap(exit);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        // Prepared routes finalize after their last painted exit frame.
        await tester.pump(Duration.zero);
        expect(find.byType(SessionVideoFullscreenPage), findsNothing);
        unawaited(
          navigator.push<void>(
            buildAppPageRoute<void>(
              context: navigator.context,
              child: const Scaffold(
                body: TopPageHeader(
                  title: 'Detail',
                  leading: BackButton(key: ValueKey('reference_video_back')),
                ),
              ),
            ),
          ),
        );
        // The underlying session can keep a loading spinner ticking after the
        // long rotation sequence; wait only for the finite route transitions.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          tester
              .getCenter(find.byKey(const ValueKey('reference_video_back')))
              .dy,
          24 + headerCenterY,
        );
        navigator.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 200));
        debugDefaultTargetPlatformOverride = null;
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('landscape shell keeps its top inset when status bar hides', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    setTestViewport(tester, const Size(1400, 800));
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    tester.view.padding = const FakeViewPadding(top: 24);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetViewPadding();
      tester.view.resetPadding();
    });
    await _pumpAppShell(tester, includePlaybackSession: false);
    final rail = find.byType(NavigationRail);
    expect(MediaQuery.paddingOf(tester.element(rail)).top, 24);

    tester.view.padding = FakeViewPadding.zero;
    tester.view.viewPadding = FakeViewPadding.zero;
    await tester.pump();
    expect(MediaQuery.paddingOf(tester.element(rail)).top, 24);
    expect(MediaQuery.viewPaddingOf(tester.element(rail)).top, 24);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'playback detail keeps immersive mode across rotations and restores system bars on close',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      setTestViewport(tester, const Size(800, 1400));
      tester.view.padding = const FakeViewPadding(top: 32);
      tester.view.viewPadding = const FakeViewPadding(top: 32);
      final platformCalls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        platformCalls.add(call);
        return null;
      });
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPadding();
        tester.view.resetViewPadding();
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });
      await _pumpAppShell(tester);
      platformCalls.clear();
      final navigator = Navigator.of(tester.element(find.byType(MainScreen)));
      unawaited(
        navigator.push(buildSessionDetailRoute(sessionId: 'orientation_session')),
      );
      await tester.pumpAndSettle();
      expect(
        platformCalls
            .where((call) => call.method == 'SystemChrome.setEnabledSystemUIMode')
            .map((call) => call.arguments),
        ['SystemUiMode.immersiveSticky'],
      );
      // The immersive header ignores the shell's retained status-bar inset.
      expect(tester.getRect(find.byType(SessionDetailContent)).top, 12);
      tester.view.physicalSize = const Size(1400, 800);
      tester.view.padding = const FakeViewPadding(top: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 24);
      await tester.pumpAndSettle();
      final closeButton = find.byKey(
        const ValueKey('session_detail_close_button'),
      );
      final closeRect = tester.getRect(closeButton);
      expect(closeRect.topLeft, Offset(AppPageHeaderMetrics.padding.left, AppSpacing.sm));
      expect(tester.getRect(find.byType(SessionDetailContent)).top, 0);
      expect(
        tester
            .getRect(
              find.byKey(const ValueKey('title_marquee_orientation_session')),
            )
            .top,
        closeTo(20, 0.5),
      );
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.padding = const FakeViewPadding(top: 32);
      tester.view.viewPadding = const FakeViewPadding(top: 32);
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(SessionDetailContent)).top, 12);
      expect(
        platformCalls
            .where((call) => call.method == 'SystemChrome.setEnabledSystemUIMode')
            .map((call) => call.arguments),
        ['SystemUiMode.immersiveSticky'],
      );
      tester.view.physicalSize = const Size(1400, 800);
      tester.view.padding = const FakeViewPadding(top: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 24);
      await tester.pumpAndSettle();
      await tester.tap(closeButton);
      await tester.pumpAndSettle();
      expect(platformCalls.lastWhere((call) => call.method == 'SystemChrome.setEnabledSystemUIMode').arguments, 'SystemUiMode.edgeToEdge');
      unawaited(
        navigator.push<void>(
          buildAppPageRoute<void>(
            context: navigator.context,
            child: const Scaffold(
              body: TopPageHeader(title: 'Detail', leading: BackButton()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final standardBackRect = tester.getRect(find.byType(HeaderFloatingButton));
      expect(
        standardBackRect.topLeft,
        Offset(AppPageHeaderMetrics.padding.left, 30),
      );
      expect(standardBackRect.size, closeRect.size);
      navigator.pop();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 200));
      debugDefaultTargetPlatformOverride = null;
      expect(tester.takeException(), isNull);
    },
  );

  for (final hideBeforeOpen in [false, true]) {
    testWidgets(
      'landscape playback shortcut header stays stable after status bar hides '
      'before open $hideBeforeOpen',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        setTestViewport(tester, const Size(1400, 800));
        tester.view.padding = const FakeViewPadding(top: 24);
        tester.view.viewPadding = const FakeViewPadding(top: 24);
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPadding();
          tester.view.resetViewPadding();
        });
        await _pumpAppShell(tester);
        final navigator = Navigator.of(tester.element(find.byType(MainScreen)));
        unawaited(
          navigator.push<void>(
            buildAppPageRoute<void>(
              context: navigator.context,
              child: const Scaffold(
                body: TopPageHeader(
                  title: 'Detail',
                  leading: BackButton(key: ValueKey('reference_back_button')),
                ),
              ),
            ),
          ),
        );
        final referenceButton = find.ancestor(
          of: find.byKey(const ValueKey('reference_back_button')),
          matching: find.byType(HeaderFloatingButton),
        );
        await tester.pumpAndSettle();
        final referenceRect = tester.getRect(referenceButton);
        expect(
          referenceRect.topLeft,
          Offset(AppPageHeaderMetrics.padding.left, 30),
        );

        if (hideBeforeOpen) {
          tester.view.padding = FakeViewPadding.zero;
          tester.view.viewPadding = FakeViewPadding.zero;
          await tester.pump();
        }
        unawaited(
          navigator.push<void>(
            buildSessionDetailRoute(sessionId: 'orientation_session'),
          ),
        );
        await tester.pumpAndSettle();
        final contentRect = tester.getRect(find.byType(SessionDetailContent));
        expect(contentRect.top, 0);
        final title = find.byKey(
          const ValueKey('title_marquee_orientation_session'),
        );
        final titleRect = tester.getRect(title);
        expect(titleRect.top, closeTo(20, 0.5));
        tester.view.padding = FakeViewPadding.zero;
        tester.view.viewPadding = FakeViewPadding.zero;
        await tester.pumpAndSettle();

        final closeRect = tester.getRect(
          find.byKey(const ValueKey('session_detail_close_button')),
        );
        expect(closeRect.topLeft, Offset(AppPageHeaderMetrics.padding.left, AppSpacing.sm));
        expect(closeRect.size, referenceRect.size);
        expect(tester.getRect(find.byType(SessionDetailContent)), contentRect);
        expect(tester.getRect(title), titleRect);
        await tester.tap(
          find.byKey(const ValueKey('session_detail_close_button')),
        );
        await pumpUntilFound(tester, referenceButton);
        await tester.pumpAndSettle();
        expect(tester.getRect(referenceButton), referenceRect);
        navigator.pop();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets('expanded landscape dock stays unchanged on detail routes', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 800);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    await _pumpAppShell(tester);

    final mainCard = find.byKey(
      const ValueKey<String>('active_session_card_orientation_session'),
    );
    expect(tester.getSize(mainCard).height, kLandscapePlaybackHeight);
    final region = tester.getRect(
      find.byKey(const ValueKey('main_content_region')),
    );
    expect(tester.getRect(mainCard).bottomLeft, region.bottomLeft);
    expect(tester.getRect(mainCard).bottomRight, region.bottomRight);
    final controls = [
      find.byKey(const ValueKey('active_session_cover_orientation_session')),
      find.byType(SessionProgressBar),
      find.byIcon(Icons.skip_previous_rounded),
      find.byKey(const ValueKey('session_detail_play_pause_button')),
      find.byIcon(Icons.skip_next_rounded),
      find.byIcon(Icons.queue_music_rounded),
    ];
    var edge = region.left;
    for (final control in controls) {
      final rect = tester.getRect(
        find.descendant(of: mainCard, matching: control),
      );
      expect(rect.left, greaterThanOrEqualTo(edge));
      edge = rect.right;
    }
    expect(edge, lessThanOrEqualTo(region.right));
    expect(
      tester
          .widget<ActiveSessionCarousel>(find.byType(ActiveSessionCarousel))
          .presentation,
      ActiveSessionCarouselPresentation.landscapeBar,
    );

    final mainDockRect = tester.getRect(mainCard);
    final navigator = Navigator.of(tester.element(find.byType(MainScreen)));
    double detailBottomInset = 0;
    final routeFuture = navigator.push<void>(
      buildAppPageRoute<void>(
        context: navigator.context,
        settings: const RouteSettings(name: workDetailRouteName),
        child: Builder(
          builder: (context) {
            detailBottomInset = MobileOverlayInset.of(context);
            return const Scaffold(body: SizedBox.expand());
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final routeDock = find.byKey(
      const ValueKey<String>('routed_playback_dock'),
    );
    expect(routeDock, findsOneWidget);
    final initialDetailDockRect = tester.getRect(routeDock);
    expect(initialDetailDockRect.left, closeTo(mainDockRect.left, 1));
    expect(initialDetailDockRect.top, closeTo(mainDockRect.top, 1));
    expect(initialDetailDockRect.size, mainDockRect.size);
    expect(detailBottomInset, greaterThan(kLandscapePlaybackHeight));
    await tester.pump(const Duration(milliseconds: 140));
    expect(tester.getRect(routeDock), initialDetailDockRect);

    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getRect(routeDock), initialDetailDockRect);
    await routeFuture;
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(Duration.zero);
    expect(routeDock, findsNothing);
    UiInteractionCoordinator.instance.finishInteractionsForTest();
    await tester.pump(const Duration(milliseconds: 200));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('landscape bar stays full width with collapsed navigation', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 800);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    await _pumpAppShell(tester);
    await tester.tap(find.byIcon(Icons.menu_open_rounded));
    await tester.pumpAndSettle();

    final mainCard = find.byKey(
      const ValueKey<String>('active_session_card_orientation_session'),
    );
    final collapsedRect = tester.getRect(mainCard);
    final region = tester.getRect(
      find.byKey(const ValueKey('main_content_region')),
    );
    expect(collapsedRect.bottomLeft, region.bottomLeft);
    expect(collapsedRect.bottomRight, region.bottomRight);
    final navigator = Navigator.of(tester.element(find.byType(MainScreen)));
    double detailBottomInset = 0;
    final routeFuture = navigator.push<void>(
      buildAppPageRoute<void>(
        context: navigator.context,
        settings: const RouteSettings(name: workDetailRouteName),
        child: Builder(
          builder: (context) {
            detailBottomInset = MobileOverlayInset.of(context);
            return const Scaffold(body: SizedBox.expand());
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final routeDock = find.byKey(
      const ValueKey<String>('routed_playback_dock'),
    );
    final initialRect = tester.getRect(routeDock);
    expect(initialRect.left, closeTo(collapsedRect.left, 1));
    expect(initialRect.top, closeTo(collapsedRect.top, 1));
    expect(initialRect.size, collapsedRect.size);
    expect(detailBottomInset, greaterThan(kLandscapePlaybackHeight));

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    final enteringRect = tester.getRect(routeDock);
    expect(enteringRect, collapsedRect);
    await tester.pump(const Duration(milliseconds: 210));
    final expandedRect = tester.getRect(routeDock);
    expect(expandedRect.width, greaterThan(200));
    expect(expandedRect.left, closeTo(collapsedRect.left, 0.01));

    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    final exitingRect = tester.getRect(routeDock);
    expect(exitingRect, collapsedRect);
    await routeFuture;
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(Duration.zero);
    expect(routeDock, findsNothing);
    UiInteractionCoordinator.instance.finishInteractionsForTest();
    await tester.pump(const Duration(milliseconds: 200));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('app shell keeps the active page after orientation changes', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1080, 2400);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    await _pumpAppShell(tester, includePlaybackSession: false);
    await _swipeToAsmrPage(tester);
    await _waitForMainPage(tester, 0);
    final libraryState = tester.state(
      find.byType(LibraryTab, skipOffstage: false),
    );
    final asmrState = tester.state(find.byType(AsmrTab, skipOffstage: false));
    await _tapSettingsDestination(tester);
    await _pumpMainScreenAnimations(tester);

    AppFadeThroughIndexedStack mainPageStack() =>
        tester.widget<AppFadeThroughIndexedStack>(
          find.byKey(const ValueKey<String>('main_page_stack')),
        );

    expect(mainPageStack().index, 4);

    tester.view.physicalSize = const Size(2400, 1080);
    await tester.pump(const Duration(milliseconds: 32));
    await _pumpMainScreenAnimations(tester);

    expect(mainPageStack().index, 4);
    expect(
      tester.state(find.byType(LibraryTab, skipOffstage: false)),
      same(libraryState),
    );
    expect(
      tester.state(find.byType(AsmrTab, skipOffstage: false)),
      same(asmrState),
    );
    expect(find.byKey(const ValueKey<String>('main_page_fade_settings')), findsOne);
    expect(
      find.byKey(const ValueKey<String>('main_destination_music_library')),
      findsOneWidget,
    );

    await tester.tapAt(
      tester.getCenter(
        find.byKey(const ValueKey<String>('main_destination_music_library')),
      ),
    );
    await _pumpMainScreenAnimations(tester);
    expect(mainPageStack().index, 1);

    tester.view.physicalSize = const Size(1080, 2400);
    await tester.pump(const Duration(milliseconds: 32));
    await _pumpMainScreenAnimations(tester);

    expect(mainPageStack().index, 1);
    expect(
      tester.state(find.byType(LibraryTab, skipOffstage: false)),
      same(libraryState),
    );
    expect(
      tester.state(find.byType(AsmrTab, skipOffstage: false)),
      same(asmrState),
    );
    expect(find.byKey(const ValueKey<String>('main_page_fade_library')), findsOne);
    debugDefaultTargetPlatformOverride = null;
    expect(tester.takeException(), isNull);
  });

  testWidgets('app shell handles keyboard and dynamic portrait sizes', (
    tester,
  ) async {
    await _pumpAppShell(tester);
    await _tapSettingsDestination(tester);
    await _pumpMainScreenAnimations(tester);

    AppFadeThroughIndexedStack mainPageStack() =>
        tester.widget<AppFadeThroughIndexedStack>(
          find.byKey(const ValueKey<String>('main_page_stack')),
        );

    expect(mainPageStack().index, 4);
    tester.view.viewInsets = const FakeViewPadding(bottom: 600);
    tester.view.physicalSize = const Size(1080, 1800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetViewInsets();
    });
    await tester.pump(const Duration(milliseconds: 32));

    expect(mainPageStack().index, 4);
    expect(
      tester
          .widget<MediaQuery>(
            find.byKey(
              const ValueKey<String>('main_screen_keyboard_inset_boundary'),
            ),
          )
          .data
          .viewInsets
          .bottom,
      0,
    );
    expect(find.byType(ActiveSessionCarousel), findsOneWidget);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(1080, 2400);
    await _pumpMainScreenAnimations(tester);
    expect(tester.takeException(), isNull);
  });

  for (final (platform, size) in [
    (TargetPlatform.android, const Size(390, 820)),
    (TargetPlatform.android, const Size(820, 390)),
    (TargetPlatform.windows, const Size(1280, 800)),
  ]) {
    for (final dialog in [false, true]) {
      testWidgets(
        'keyboard motion retains app shell and forwards routed insets '
        '${platform.name} $size dialog=$dialog',
        (tester) async {
          setTestViewport(tester, size);
          addTearDown(tester.view.resetViewInsets);
          await _pumpAppShell(tester);
          await _tapSettingsDestination(tester);
          await _pumpMainScreenAnimations(tester);
          final main = tester.element(find.byType(MainScreen));
          final navigation = WorkDetailNavigationScope.maybeOf(main)!;
          double? routedInset;
          Widget inputPage(BuildContext context) {
            routedInset = MediaQuery.viewInsetsOf(context).bottom;
            return dialog
                ? const AlertDialog(content: TextField())
                : const Scaffold(
                    body: Align(
                      alignment: Alignment.bottomCenter,
                      child: TextField(),
                    ),
                  );
          }

          unawaited(
            dialog
                ? showDialog<void>(context: main, builder: inputPage)
                : navigation.contentNavigatorKey.currentState!.push<void>(
                    MaterialPageRoute<void>(builder: inputPage),
                  ),
          );
          await tester.pumpAndSettle();
          final shellElements = <Element>{
            main,
            ...find
                .byType(MainContentNavigator, skipOffstage: false)
                .evaluate(),
            ...find
                .byType(MobileDockCapsuleContent, skipOffstage: false)
                .evaluate(),
            ...find.byType(SettingsTab, skipOffstage: false).evaluate(),
          };
          final rebuilds = <String, int>{};
          final previous = debugOnRebuildDirtyWidget;
          debugOnRebuildDirtyWidget = (element, builtOnce) {
            previous?.call(element, builtOnce);
            if (shellElements.contains(element)) {
              final type = element.widget.runtimeType.toString();
              rebuilds.update(type, (count) => count + 1, ifAbsent: () => 1);
            }
          };
          addTearDown(() => debugOnRebuildDirtyWidget = previous);
          for (final bottom in [
            80.0,
            160.0,
            240.0,
            320.0,
            240.0,
            160.0,
            80.0,
            0.0,
          ]) {
            tester.view.viewInsets = FakeViewPadding(bottom: bottom);
            await tester.pump(const Duration(milliseconds: 16));
            expect(routedInset, bottom);
          }
          expect(rebuilds, isEmpty);
          debugOnRebuildDirtyWidget = previous;
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }
  }

  testWidgets('ASMR playback errors show retry subtitle and retry spinner', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final themeProvider = ThemeProvider();
    final languageProvider = AppLanguageProvider();
    final notificationService = PlaybackNotificationService();
    final persistenceRepository = TestPersistenceRepository();
    final nativePlaybackRepository = NativePlaybackRepository();
    final libraryService = LibraryService();
    final playbackService = PlaybackSessionService();
    final timerService = TimerService();
    final notificationCoordinatorService = NotificationCoordinatorService();
    final settingsRepository = SettingsRepository();
    final runtimeGraph = createTestRuntimeGraph(
      notificationService: notificationService,
      persistenceRepository: persistenceRepository,
      nativePlaybackRepository: nativePlaybackRepository,
      libraryService: libraryService,
      playbackService: playbackService,
      timerService: timerService,
      notificationStateService: notificationCoordinatorService,
      settingsRepository: settingsRepository,
    );
    final track = MusicTrack(
      path: 'https://asmr.one/media/work/track.mp3',
      displayName: 'ASMR remote track',
      groupKey: 'RJ123456',
      groupTitle: 'ASMR work',
      groupSubtitle: 'ASMR work',
      isSingle: false,
      remoteMetadataKind: 'asmr.one',
    );
    final session =
        PlaybackSession(
          id: 'asmr_error_session',
          currentTrackPath: track.path,
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 1,
          createdAt: DateTime(2026),
          state: const PlayerState(false, ProcessingState.idle),
        )..finishPreparation(
          0,
          prepared: false,
          autoPlay: false,
          error: 'network failed',
        );
    addTearDown(() => unawaited(runtimeGraph.runtime.dispose()));
    addTearDown(session.shutdown);
    runtimeGraph.library.addTracks([track], persist: false);
    playbackService.registerSession(session);
    _syncSessions(playbackService, [session], focusedSessionId: session.id);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ..._testRuntimeOverrides(runtimeGraph),
          themeProviderInstanceProvider.overrideWith((ref) => themeProvider),
          appLanguageProviderInstanceProvider.overrideWithValue(
            languageProvider,
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: ActiveSessionCarousel(
                sessions: [PlaybackSessionSnapshot.fromRuntime(session)],
                onOpenSession: (_, _) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final sessionCard = find
        .byKey(const ValueKey('active_session_card_asmr_error_session'))
        .first;
    Finder inSessionCard(Finder matching) =>
        find.descendant(of: sessionCard, matching: matching);

    expect(
      tester.getSize(
        find
            .byKey(const ValueKey('active_session_cover_asmr_error_session'))
            .first,
      ),
      const Size.square(48),
    );
    final playbackCardRect = tester.getRect(
      find
          .byKey(const ValueKey('active_session_card_asmr_error_session'))
          .first,
    );
    final playbackCoverRect = tester.getRect(
      find
          .byKey(const ValueKey('active_session_cover_asmr_error_session'))
          .first,
    );
    expect(playbackCoverRect.left - playbackCardRect.left, 4);
    expect(playbackCoverRect.top - playbackCardRect.top, 4);
    expect(playbackCardRect.bottom - playbackCoverRect.bottom, 4);
    expect(
      tester
          .widget<AsyncLocalCoverImage>(find.byType(AsyncLocalCoverImage).first)
          .fit,
      BoxFit.cover,
    );
    expect(
      (tester.widget<Ink>(inSessionCard(find.byType(Ink)).first).decoration
              as BoxDecoration)
          .borderRadius,
      BorderRadius.circular(LibraryLikeCardMetrics.coverRadius + 4),
    );
    expect(
      tester
          .widget<CoverArtworkFrame>(
            find.descendant(
              of: find
                  .byKey(
                    const ValueKey('active_session_cover_asmr_error_session'),
                  )
                  .first,
              matching: find.byType(CoverArtworkFrame),
            ),
          )
          .borderRadius,
      BorderRadius.circular(21.5),
    );

    expect(
      inSessionCard(
        find.text(languageProvider.tr('asmr_playback_network_failed_retry')),
      ),
      findsOneWidget,
    );
    expect(find.text('network failed'), findsNothing);
    expect(inSessionCard(find.byIcon(Icons.pause_rounded)), findsNothing);
    expect(inSessionCard(find.byIcon(Icons.play_arrow_rounded)), findsNothing);
    expect(inSessionCard(find.byKey(const ValueKey('loading'))), findsNothing);
    expect(
      inSessionCard(find.byKey(const ValueKey('retry'))),
      findsOneWidget,
    );
    expect(inSessionCard(find.byIcon(Icons.subtitles_rounded)), findsNothing);

    session.beginTransportCommand(
      commandId: 1,
      playing: true,
      threshold: Duration.zero,
    );
    session.beginPreparation(showLoading: true, autoPlay: true);
    session.beginLoadingIndicatorThreshold(threshold: Duration.zero);
    session.setOptimisticState(playing: true);
    playbackService.markActiveSessionsDirty();
    _syncSessions(playbackService, [session], focusedSessionId: session.id, playingSessionCount: 1);
    await tester.pump();

    expect(
      inSessionCard(find.byType(CircularProgressIndicator)),
      findsOneWidget,
    );
    expect(
      inSessionCard(find.text(languageProvider.tr('playback_loading'))),
      findsOneWidget,
    );
    expect(inSessionCard(find.byIcon(Icons.pause_rounded)), findsNothing);

    session.finishPreparation(
      session.loadGeneration,
      prepared: false,
      autoPlay: true,
    );
    session.failTransportCommand(session.transportCommandId);
    session.setOptimisticState(
      playing: false,
      processingState: ProcessingState.buffering,
    );
    playbackService.markActiveSessionsDirty();
    _syncSessions(playbackService, [session], focusedSessionId: session.id);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(inSessionCard(find.byType(CircularProgressIndicator)), findsOneWidget);
    expect(
      inSessionCard(find.text(languageProvider.tr('playback_loading'))),
      findsOneWidget,
    );
    expect(inSessionCard(find.byIcon(Icons.pause_rounded)), findsNothing);
    expect(inSessionCard(find.byIcon(Icons.play_arrow_rounded)), findsNothing);

    session.setOptimisticState(
      playing: true,
      processingState: ProcessingState.ready,
    );
    playbackService.markActiveSessionsDirty();
    _syncSessions(playbackService, [session], focusedSessionId: session.id, playingSessionCount: 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 1));

    expect(inSessionCard(find.byType(CircularProgressIndicator)), findsNothing);
    expect(inSessionCard(find.byIcon(Icons.pause_rounded)), findsWidgets);
    expect(
      find
          .byWidgetPredicate(
            (widget) =>
                widget is Semantics && widget.properties.value == '1 / 1',
          )
          .first,
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    semantics.dispose();
  });

  testWidgets('playback carousel wraps between the first and last session', (
    tester,
  ) async {
    final themeProvider = ThemeProvider();
    final languageProvider = AppLanguageProvider();
    final notificationService = PlaybackNotificationService();
    final persistenceRepository = TestPersistenceRepository();
    final nativePlaybackRepository = NativePlaybackRepository();
    final libraryService = LibraryService();
    final playbackService = PlaybackSessionService();
    final timerService = TimerService();
    final notificationCoordinatorService = NotificationCoordinatorService();
    final settingsRepository = SettingsRepository();
    final runtimeGraph = createTestRuntimeGraph(
      notificationService: notificationService,
      persistenceRepository: persistenceRepository,
      nativePlaybackRepository: nativePlaybackRepository,
      libraryService: libraryService,
      playbackService: playbackService,
      timerService: timerService,
      notificationStateService: notificationCoordinatorService,
      settingsRepository: settingsRepository,
    );
    final firstTrack = MusicTrack(
      path: '/audio/first.mp3',
      displayName: 'First track',
      groupKey: 'first',
      groupTitle: 'First',
      groupSubtitle: 'First',
      isSingle: true,
    );
    final secondTrack = MusicTrack(
      path: '/audio/second.mp3',
      displayName: 'Second track',
      groupKey: 'second',
      groupTitle: 'Second',
      groupSubtitle: 'Second',
      isSingle: true,
    );
    final firstSession = _createSession(id: 'first_session', currentTrackPath: firstTrack.path, state: const PlayerState(true, ProcessingState.ready), autoShutdown: false);
    final secondSession = _createSession(id: 'second_session', currentTrackPath: secondTrack.path, autoShutdown: false);
    addTearDown(() => unawaited(runtimeGraph.runtime.dispose()));
    addTearDown(firstSession.shutdown);
    addTearDown(secondSession.shutdown);
    runtimeGraph.library.addTracks(
      [firstTrack, secondTrack],
      persist: false,
    );
    playbackService
      ..registerSession(firstSession)
      ..registerSession(secondSession)
      ..syncSlice(
        activeSessions: [firstSession, secondSession],
        playingSessionCount: 0,
        focusedSessionId: firstSession.id,
        coverGeneration: 0,
        isInitialized: true,
      );

    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ..._testRuntimeOverrides(runtimeGraph),
          themeProviderInstanceProvider.overrideWith((ref) => themeProvider),
          appLanguageProviderInstanceProvider.overrideWithValue(
            languageProvider,
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: ActiveSessionCarousel(
                sessions: [
                  PlaybackSessionSnapshot.fromRuntime(firstSession),
                  PlaybackSessionSnapshot.fromRuntime(secondSession),
                ],
                onOpenSession: (_, _) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    Finder pageIndicator(String label) => find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.label == label,
    );

    final indicatorFinder = pageIndicator('1 / 2');
    expect(indicatorFinder, findsOneWidget);
    final activeCardFinder = find.byKey(
      ValueKey<String>('active_session_card_${firstSession.id}'),
    );
    expect(activeCardFinder, findsOneWidget);
    final indicatorRect = tester.getRect(indicatorFinder);
    final cardRect = tester.getRect(activeCardFinder);
    expect(indicatorRect.right, lessThan(cardRect.right));
    expect(indicatorRect.left, greaterThan(cardRect.left));
    expect(indicatorRect.bottom, lessThanOrEqualTo(cardRect.bottom));
    expect(indicatorRect.top, greaterThan(cardRect.top));

    await tester.drag(find.byType(PageView), const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(pageIndicator('2 / 2'), findsOneWidget);
    await tester.drag(find.byType(PageView), const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(pageIndicator('1 / 2'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('bottom dock keeps its surface during UI interaction', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    addTearDown(tester.view.resetPhysicalSize);
    await _pumpAppShell(tester);
    final interactionSource = Object();
    addTearDown(
      () => UiInteractionCoordinator.instance.cancelInteraction(
        interactionSource,
      ),
    );

    final panel = find.byType(AppDockPanel).first;
    final panelElement = tester.element(panel);
    final surface = find
        .descendant(of: panel, matching: find.byType(DecoratedBox))
        .first;
    final decoration = tester.widget<DecoratedBox>(surface).decoration;
    expect(
      find.descendant(of: panel, matching: find.byType(BackdropFilter)),
      findsNothing,
    );

    UiInteractionCoordinator.instance.beginInteraction(interactionSource);
    await tester.pump();

    expect(tester.element(panel), same(panelElement));
    expect(tester.widget<DecoratedBox>(surface).decoration, decoration);
    expect(
      find.descendant(of: panel, matching: find.byType(BackdropFilter)),
      findsNothing,
    );
  });

  testWidgets('mobile content inset stays fixed with playback visibility', (
    tester,
  ) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = previousPlatform);
    setTestViewport(tester, const Size(420, 840));
    final harness = await _pumpAppShell(tester, includePlaybackSession: false);

    double currentInset() => tester
        .widget<MobileOverlayInset>(find.byType(MobileOverlayInset).first)
        .bottomInset;

    final withoutCard = currentInset();
    final session = _createSession(id: 'inset-session', currentTrackPath: '/audio/inset.mp3', state: const PlayerState(true, ProcessingState.ready));
    harness.playbackService.registerSession(session);
    _syncSessions(harness.playbackService, <PlaybackSession>[session], focusedSessionId: session.id);

    for (
      var frame = 0;
      frame < 10 && find.byType(ActiveSessionCarousel).evaluate().isEmpty;
      frame++
    ) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(ActiveSessionCarousel), findsOneWidget);
    final withCard = currentInset();
    expect(withCard, closeTo(withoutCard, 0.1));

    harness.playbackService.removeSessions([session.id]);
    _syncSessions(harness.playbackService, const <PlaybackSession>[]);
    for (
      var frame = 0;
      frame < 10 && find.byType(ActiveSessionCarousel).evaluate().isNotEmpty;
      frame++
    ) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(ActiveSessionCarousel), findsNothing);

    expect(currentInset(), closeTo(withoutCard, 0.1));
    debugDefaultTargetPlatformOverride = previousPlatform;
  });

  testWidgets('mobile content inset adapts between one and two dock layers', (
    tester,
  ) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = previousPlatform);
    setTestViewport(tester, const Size(420, 840));
    await _pumpAppShell(tester);

    double currentInset() =>
        MobileOverlayInset.of(tester.element(find.byType(LibraryTab)));

    double currentBottomPadding() => tester
        .widget<LibraryEmptyState>(find.byType(LibraryEmptyState))
        .bottomInset;

    final card = find.byKey(const ValueKey('mobile_dock_playback'));
    final menu = find.byKey(const ValueKey('mobile_dock_navigation'));
    expect(find.byType(ActiveSessionCarousel), findsOneWidget);

    const oneLayerInset =
        kActiveSessionCarouselDockHeight + kMobileDockBottomMargin;
    const twoLayerInset =
        oneLayerInset + MobileDockCapsuleContentState.rowTravel;
    expect(currentInset(), closeTo(oneLayerInset, 0.1));
    expect(currentInset(), closeTo(840 - tester.getRect(menu).top, 0.1));
    expect(currentBottomPadding(), closeTo(oneLayerInset + 16, 0.1));

    await tester.longPress(card);
    await tester.pumpAndSettle();
    expect(currentInset(), closeTo(twoLayerInset, 0.1));
    expect(currentInset(), closeTo(840 - tester.getRect(card).top, 0.1));
    expect(currentBottomPadding(), closeTo(twoLayerInset + 16, 0.1));

    // Restarting with raised preference restored updates inset to two layers.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    final restarted = await _pumpAppShell(tester);
    await tester.pumpAndSettle();
    expect(
      MobileOverlayInset.of(tester.element(find.byType(LibraryTab))),
      closeTo(twoLayerInset, 0.1),
    );
    expect(currentBottomPadding(), closeTo(twoLayerInset + 16, 0.1));

    // Removing playback collapses back to one layer even when raised is true.
    restarted.playbackService.removeSessions(
      restarted.playbackService.activeSessions.map((s) => s.id).toList(),
    );
    _syncSessions(restarted.playbackService, const <PlaybackSession>[]);
    await tester.pumpAndSettle();
    expect(currentInset(), closeTo(oneLayerInset, 0.1));
    expect(currentBottomPadding(), closeTo(oneLayerInset + 16, 0.1));

    UiInteractionCoordinator.instance.finishInteractionsForTest();
    await tester.pump();
    debugDefaultTargetPlatformOverride = previousPlatform;
  });

  testWidgets('single audio detail uses the standard artwork layout', (
    tester,
  ) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = previousPlatform;
    });
    setTestViewport(tester, const Size(1080, 2400));
    final track = MusicTrack(
      path: '/imports/standalone.mp3',
      displayName: 'Standalone audio',
      groupKey: '__single_files__',
      groupTitle: 'Imported files',
      groupSubtitle: '',
      isSingle: true,
    );
    await _pumpAppShell(tester, playbackTrack: track);
    final expectedAccent = Theme.of(
      tester.element(find.byType(Scaffold).first),
    ).colorScheme.primary;
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(buildSessionDetailRoute(sessionId: 'orientation_session')),
    );
    await tester.pumpAndSettle();

    final detail = find.byType(SessionDetailPage);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('artwork_orientation_session')),
        matching: find.byType(AsyncLocalCoverImage),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('segments_pinned_artwork')), findsNothing);
    final detailThemeContext = tester.element(detail);
    expect(Theme.of(detailThemeContext).colorScheme.primary, expectedAccent);

    await _settleSessionDetailAsyncWork(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = previousPlatform;
  });

  testWidgets('ASMR session detail follows the global accent theme', (
    tester,
  ) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = previousPlatform;
    });
    setTestViewport(tester, const Size(1080, 2400));
    final track = MusicTrack(
      path: 'https://asmr.one/media/work/detail-track.mp3',
      displayName: 'ASMR detail track',
      groupKey: 'asmr-work-123456',
      groupTitle: 'ASMR detail work',
      groupSubtitle: 'RJ123456',
      isSingle: false,
      remoteMetadataKind: 'asmr.one',
    );
    await _pumpAppShell(tester, playbackTrack: track);
    final appContext = tester.element(find.byType(Scaffold).first);
    final theme = ProviderScope.containerOf(
      appContext,
      listen: false,
    ).read(themeProviderInstanceProvider);
    await theme.setAppThemeColor(ThemeAccentPreset.teal);
    await pumpAndSettleWithAsync(tester);
    final expectedAccent = Theme.of(appContext).colorScheme.primary;
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(buildSessionDetailRoute(sessionId: 'orientation_session')),
    );
    await tester.pumpAndSettle();

    final detailThemeContext = tester.element(
      find
          .descendant(
            of: find.byType(SessionDetailPage),
            matching: find.byType(MarqueeText),
          )
          .first,
    );
    final artworkCover = tester.widget<AsyncLocalCoverImage>(
      find.descendant(
        of: find.byKey(const ValueKey('artwork_orientation_session')),
        matching: find.byType(AsyncLocalCoverImage),
      ),
    );
    expect(Theme.of(detailThemeContext).colorScheme.primary, expectedAccent);
    expect(artworkCover.duration, kCoverImageTransitionDuration);
    await _settleSessionDetailAsyncWork(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = previousPlatform;
  });

  testWidgets('light session detail uses white artwork titles and layered controls', (
    tester,
  ) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = previousPlatform;
    });
    setTestViewport(tester, const Size(1080, 2400));
    final track = MusicTrack(
      path: 'https://asmr.one/media/work/color-hierarchy.mp3',
      displayName: 'Color hierarchy track',
      groupKey: 'asmr-color-hierarchy',
      groupTitle: 'Color hierarchy work',
      groupSubtitle: 'RJ000001',
      isSingle: false,
      remoteMetadataKind: 'asmr.one',
    );
    await _pumpAppShell(tester, playbackTrack: track);
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(buildSessionDetailRoute(sessionId: 'orientation_session')),
    );
    await tester.pumpAndSettle();

    final detail = find.byType(SessionDetailPage);
    final detailContext = tester.element(detail);
    final scheme = Theme.of(detailContext).colorScheme;
    expect(scheme.brightness, Brightness.light);

    final artworkTitle = tester.widget<MarqueeText>(
      find.descendant(
        of: detail,
        matching: find.byKey(const ValueKey('title_marquee_orientation_session')),
      ),
    );
    expect(artworkTitle.text, 'Color hierarchy track');
    final titleColor = artworkTitle.style!.color!;
    Color iconColor(IconData icon) {
      final finder = find.descendant(of: detail, matching: find.byIcon(icon));
      return tester.widget<Icon>(finder).color ??
          IconTheme.of(tester.element(finder)).color!;
    }

    final closeColor = iconColor(Icons.keyboard_arrow_down_rounded);
    final forwardColor = iconColor(Icons.forward_5_rounded);
    final timecodes = find.descendant(
      of: detail,
      matching: find.byType(TimecodeLabel),
    );
    final timecodeText = find.descendant(
      of: timecodes.first,
      matching: find.byType(Text),
    );
    final timeColor = tester.widget<Text>(timecodeText.first).style!.color!;
    final secondaryButton = tester.widget<IconButton>(
      find
          .ancestor(
            of: find.descendant(
              of: detail,
              matching: find.byIcon(Icons.tune_rounded),
            ),
            matching: find.byType(IconButton),
          )
          .first,
    );
    final secondaryColor = secondaryButton.style!.foregroundColor!.resolve({})!;

    expect(titleColor, isNot(Colors.black));
    expect(titleColor, Colors.white);
    expect(forwardColor, isNot(closeColor));
    expect(closeColor, Colors.white);
    expect(timeColor.a, closeTo(0.82, 0.001));
    expect(secondaryColor, timeColor);

    await _settleSessionDetailAsyncWork(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = previousPlatform;
  });

  testWidgets(
    'playback detail prepares its full entrance and retains the final return frame',
    (tester) async {
      setTestViewport(
        tester,
        defaultTargetPlatform == TargetPlatform.windows
            ? const Size(1400, 800)
            : const Size(360, 800),
      );
      await _pumpAppShell(tester);
      final navigator = Navigator.of(tester.element(find.byType(MainScreen)));
      final route = buildSessionDetailRoute(sessionId: 'orientation_session');
      final effects = AppInteractionEffects.forPlatform(defaultTargetPlatform);
      final entranceDuration = effects.sessionDetailPushDuration;
      final exitDuration = effects.sessionDetailPopDuration;
      expect(route.transitionDuration, entranceDuration);
      expect(route.reverseTransitionDuration, exitDuration);
      unawaited(navigator.push(route));
      await tester.pump(const Duration(milliseconds: 500));
      expect(route.animation!.value, 0);
      await tester.pump(const Duration(milliseconds: 500));
      expect(route.animation!.value, 0);
      final content = find.byKey(
        const ValueKey('session_detail_content_cache'),
      );
      final fade = tester.widget<FadeTransition>(
        find.ancestor(
          of: content,
          matching: find.byType(AppPreparedFadeTransition),
        ),
      );
      final entryOffset = tester.getTopLeft(content).dy;
      expect(entryOffset, greaterThan(0));
      expect(fade.opacity.value, 0);
      await tester.pump(entranceDuration ~/ 4);
      expect(route.animation!.value, closeTo(0.25, 0.001));
      expect(tester.getTopLeft(content).dy, inExclusiveRange(0, entryOffset));
      expect(
        fade.opacity.value,
        closeTo(kAppSpringCurve.transform(0.25), 0.001),
      );
      await tester.pump(
        entranceDuration * 3 ~/ 4 + const Duration(milliseconds: 1),
      );
      expect(route.animation!.status, AnimationStatus.completed);
      expect(tester.getTopLeft(content).dy, closeTo(0, 0.1));

      navigator.pop();
      await tester.pump();
      var finalFrameRetained = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        finalFrameRetained =
            route.animation!.value == 0 &&
            route.animation!.status == AnimationStatus.reverse &&
            content.evaluate().isNotEmpty;
      });
      await tester.pump(exitDuration + const Duration(milliseconds: 1));
      expect(finalFrameRetained, isTrue);
      await tester.pumpAndSettle();
      expect(find.byType(SessionDetailPage), findsNothing);
      for (final remove in [false, true]) {
        final interrupted = buildSessionDetailRoute(
          sessionId: 'orientation_session',
        );
        unawaited(navigator.push(interrupted));
        await tester.pump();
        if (remove) {
          navigator.removeRoute(interrupted);
        } else {
          navigator.pop();
        }
        await tester.pumpAndSettle();
        expect(find.byType(SessionDetailPage), findsNothing);
      }
      expect(tester.takeException(), isNull);
      await _settleSessionDetailAsyncWork(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'playback detail reduced motion completes without a hidden transition',
    (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      setTestViewport(tester, const Size(1400, 800));
      await _pumpAppShell(tester);
      final navigator = Navigator.of(tester.element(find.byType(MainScreen)));
      final route = buildSessionDetailRoute(sessionId: 'orientation_session');
      unawaited(navigator.push(route));
      await tester.pump();
      await tester.pump();
      expect(route.transitionDuration, Duration.zero);
      expect(route.reverseTransitionDuration, Duration.zero);
      expect(route.animation!.status, AnimationStatus.completed);
      for (final name in ['close', 'title']) {
        final fade = tester.widget<FadeTransition>(
          find.descendant(
            of: find.byKey(ValueKey('session_detail_${name}_fade')),
            matching: find.bySubtype<FadeTransition>(),
          ).first,
        );
        expect(fade.opacity.value, 1);
      }
      final content = find.byKey(
        const ValueKey('session_detail_content_cache'),
      );
      expect(tester.getTopLeft(content).dy, closeTo(0, 0.1));
      navigator.pop();
      await pumpUntilNotFound(tester, find.byType(SessionDetailPage));
      expect(tester.takeException(), isNull);
      await _settleSessionDetailAsyncWork(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'session loop and volume controls open corresponding modes and allow configuration',
    (tester) async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = previousPlatform;
      });
      setTestViewport(tester, const Size(1080, 2400));
      final harness = await _pumpAppShell(tester);
      unawaited(
        tester
            .state<NavigatorState>(find.byType(Navigator).first)
            .push(buildSessionDetailRoute(sessionId: 'orientation_session')),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('session_loop_button_anchor')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('loop_mode_single_row')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('loop_mode_scope_row')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('loop_mode_playback_row')),
        findsOneWidget,
      );
      final singleRect = tester.getRect(
        find.byKey(const ValueKey('loop_mode_single_row')),
      );
      final pauseAfterRoundRect = tester.getRect(
        find.byKey(const ValueKey('loop_mode_pause_after_round_row')),
      );
      final scopeRect = tester.getRect(
        find.byKey(const ValueKey('loop_mode_scope_row')),
      );
      final playbackRect = tester.getRect(
        find.byKey(const ValueKey('loop_mode_playback_row')),
      );
      expect(singleRect.bottom, lessThan(pauseAfterRoundRect.top));
      expect(pauseAfterRoundRect.bottom, lessThan(scopeRect.top));
      expect(scopeRect.bottom, lessThan(playbackRect.top));
      expect(singleRect.width, closeTo(scopeRect.width, 0.1));
      expect(pauseAfterRoundRect.width, closeTo(scopeRect.width, 0.1));
      expect(singleRect.left, closeTo(scopeRect.left, 0.1));
      expect(pauseAfterRoundRect.left, closeTo(scopeRect.left, 0.1));
      expect(find.text(harness.language.tr('loop_playback')), findsOneWidget);

      void expectLoopIcon(String rowKey, IconData icon, bool selected) {
        final row = find.byKey(ValueKey(rowKey));
        expect(
          find.descendant(of: row, matching: find.byIcon(icon)),
          selected ? findsNothing : findsOneWidget,
        );
        if (selected) {
          expect(
            find.descendant(of: row, matching: find.byIcon(Icons.check)),
            findsOneWidget,
          );
        }
      }

      expectLoopIcon('loop_mode_single_row', Icons.repeat_one_rounded, true);
      expectLoopIcon(
        'loop_mode_pause_after_round_row',
        Icons.pause_circle_outline_rounded,
        false,
      );
      expectLoopIcon('loop_mode_scope_row', Icons.folder_rounded, true);
      expectLoopIcon('loop_mode_scope_row', Icons.folder_copy_rounded, false);
      expectLoopIcon('loop_mode_playback_row', Icons.repeat_rounded, true);
      expectLoopIcon('loop_mode_playback_row', Icons.shuffle_rounded, false);

      final ignorePointer = tester.widget<IgnorePointer>(
        find
            .descendant(
              of: find.byType(Column),
              matching: find.byWidgetPredicate(
                (w) => w is IgnorePointer && w.ignoring == true,
              ),
            )
            .first,
      );
      expect(ignorePointer.ignoring, isTrue);

      await tester.tap(find.text(harness.language.tr('single_loop')));
      await tester.pump();
      expectLoopIcon('loop_mode_single_row', Icons.repeat_one_rounded, false);
      await tester.tap(find.text(harness.language.tr('cross_folder')));
      await tester.pump();
      expectLoopIcon('loop_mode_scope_row', Icons.folder_copy_rounded, true);
      expectLoopIcon('loop_mode_scope_row', Icons.folder_rounded, false);
      await tester.tap(find.text(harness.language.tr('current_folder')));
      await tester.pump();
      await tester.tap(find.text(harness.language.tr('pause_after_playback')));
      await tester.pump();
      expectLoopIcon(
        'loop_mode_pause_after_round_row',
        Icons.pause_circle_outline_rounded,
        true,
      );
      await tester.tap(find.byKey(const ValueKey('loop_mode_confirm')));
      await tester.pumpAndSettle();
      expect(
        harness.playbackService.sessions['orientation_session']?.loopMode,
        SessionLoopMode.folderOnce,
      );

      await tester.tap(
        find.byKey(const ValueKey('session_loop_button_anchor')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(harness.language.tr('shuffle_playback')));
      await tester.pump();
      expectLoopIcon('loop_mode_playback_row', Icons.shuffle_rounded, true);
      expectLoopIcon('loop_mode_playback_row', Icons.repeat_rounded, false);
      await tester.tap(find.byKey(const ValueKey('loop_mode_confirm')));
      await tester.pumpAndSettle();
      expect(
        harness.playbackService.sessions['orientation_session']?.loopMode,
        SessionLoopMode.folderRandomOnce,
      );

      await tester.tap(
        find.byKey(const ValueKey('session_loop_button_anchor')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(harness.language.tr('loop_playback')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('loop_mode_confirm')));
      await tester.pumpAndSettle();
      expect(
        harness.playbackService.sessions['orientation_session']?.loopMode,
        SessionLoopMode.folderOnce,
      );

      await tester.tap(
        find.byKey(const ValueKey('session_volume_button_anchor')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('session_volume_exit_button')),
        findsOneWidget,
      );
      final volumeExit = find.byKey(
        const ValueKey('session_volume_exit_button'),
      );
      expect(
        find.descendant(
          of: volumeExit,
          matching: find.byIcon(Icons.arrow_back_rounded),
        ),
        findsOneWidget,
      );
      expect(
        tester.widget<IconButton>(volumeExit).tooltip,
        harness.language.tr('back'),
      );
      expect(
        find.byKey(const ValueKey('session_volume_mute_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('session_volume_slider')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('session_volume_percent_text')),
        findsOneWidget,
      );

      final initialVol =
          harness.playbackService.sessions['orientation_session']?.volume ??
          1.0;
      expect(initialVol, greaterThan(0.0));

      await tester.tap(
        find.byKey(const ValueKey('session_volume_mute_button')),
      );
      await tester.pumpAndSettle();
      expect(
        harness.playbackService.sessions['orientation_session']?.volume,
        0.0,
      );

      await tester.tap(
        find.byKey(const ValueKey('session_volume_mute_button')),
      );
      await tester.pumpAndSettle();
      expect(
        (harness.playbackService.sessions['orientation_session']?.volume ??
                0.0) -
            initialVol,
        closeTo(0.0, 0.01),
      );

      await tester.tap(
        find.byKey(const ValueKey('session_volume_exit_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('session_volume_exit_button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('session_volume_button_anchor')),
        findsOneWidget,
      );

      await _settleSessionDetailAsyncWork(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = previousPlatform;
    },
  );

  testWidgets('playback queue loop mode includes folder scope selection', (
    tester,
  ) async {
    setTestViewport(tester, const Size(1080, 2400));
    final harness = await _pumpAppShell(tester);
    final session = harness.playbackService.sessions['orientation_session']!;
    session.playbackQueue = PlaybackQueueDefinition(
      name: 'Queue',
      entries: const <PlaybackQueueEntry>[],
    );
    harness.playbackService.markSessionStateDirty();
    _syncSessions(harness.playbackService, <PlaybackSession>[session], focusedSessionId: session.id);

    unawaited(
      showLoopModeBottomSheet(
        context: tester.element(find.byType(Scaffold).first),
        session: PlaybackSessionSnapshot.fromRuntime(session),
        playback: harness.playback,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('loop_mode_scope_row')), findsOneWidget);
    final headerIcon = find.byKey(const ValueKey('loop_mode_header_icon'));
    expect(headerIcon, findsOneWidget);
    expect(
      find.ancestor(of: headerIcon, matching: find.byType(Scrollable)),
      findsNothing,
    );
    expect(tester.widget<Icon>(headerIcon).size, 22);
    expect(tester.widget<Icon>(headerIcon).icon, Icons.repeat_rounded);
    final actions = find.byKey(const ValueKey('loop_mode_actions'));
    final cancel = find.byKey(const ValueKey('loop_mode_cancel'));
    final confirm = find.byKey(const ValueKey('loop_mode_confirm'));
    expect(tester.widget(cancel), isA<AppSecondaryButton>());
    expect(
      find.descendant(of: confirm, matching: find.byType(FilledButton)),
      findsOneWidget,
    );
    final cancelRect = tester.getRect(cancel);
    final confirmRect = tester.getRect(confirm);
    expect(confirmRect.right, closeTo(tester.getRect(actions).right, 0.01));
    expect(confirmRect.left - cancelRect.right, closeTo(8, 0.01));
    expect(confirmRect.center.dy, closeTo(cancelRect.center.dy, 0.01));
    await tester.tap(find.text(harness.language.tr('single_loop')));
    await tester.pump();
    await tester.tap(find.text(harness.language.tr('cross_folder')));
    await tester.pump();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(session.loopMode, SessionLoopMode.crossSequential);
    await _settleSessionDetailAsyncWork(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('session volume slider keeps its released value visible', (
    tester,
  ) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = previousPlatform;
    });
    setTestViewport(tester, const Size(1080, 2400));
    final harness = await _pumpAppShell(tester, playbackVolume: 2);
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(buildSessionDetailRoute(sessionId: 'orientation_session')),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('session_volume_button_anchor')),
    );
    await tester.pumpAndSettle();
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('session_volume_slider')),
    );
    expect(slider.max, 1.5);
    expect(slider.value, 1.25);
    expect(find.text('125%'), findsOneWidget);

    slider.onChanged!(1.5);
    await tester.pump();
    expect(find.text('150%'), findsOneWidget);
    expect(harness.playbackService.sessions['orientation_session']?.volume, 3);

    slider.onChangeEnd!(1.5);
    await tester.pump();
    expect(find.text('150%'), findsOneWidget);
    expect(harness.playbackService.sessions['orientation_session']?.volume, 3);

    await _settleSessionDetailAsyncWork(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = previousPlatform;
  });

  testWidgets('session volume input maps 150 percent to threefold gain', (
    tester,
  ) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = previousPlatform;
    });
    setTestViewport(tester, const Size(1080, 2400));
    final harness = await _pumpAppShell(tester);
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(buildSessionDetailRoute(sessionId: 'orientation_session')),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('session_volume_button_anchor')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('100%'));
    await tester.pumpAndSettle();

    final input = find.byKey(const ValueKey('session_volume_input'));
    await tester.enterText(input, '151');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(input, findsOneWidget);
    expect(harness.playbackService.sessions['orientation_session']?.volume, 1);

    await tester.enterText(input, '150');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(input, findsNothing);
    expect(harness.playbackService.sessions['orientation_session']?.volume, 3);

    await _settleSessionDetailAsyncWork(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = previousPlatform;
  });

  testWidgets(
    'playback detail ignores swipe and closes with the platform back action',
    (tester) async {
      setTestViewport(tester, const Size(1080, 2400));
      await _pumpAppShell(tester);
      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      unawaited(
        navigator.push(
          buildSessionDetailRoute(sessionId: 'orientation_session'),
        ),
      );
      await tester.pumpAndSettle();

      final detail = find.byType(SessionDetailPage);
      await tester.dragFrom(
        tester.getTopLeft(detail) + const Offset(48, 72),
        const Offset(420, 0),
      );
      await tester.pumpAndSettle();
      expect(detail, findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      if (defaultTargetPlatform == TargetPlatform.android) {
        expect(detail, findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      expect(detail, findsNothing);
      expect(navigator.canPop(), isFalse);
      expect(tester.takeException(), isNull);
      await _settleSessionDetailAsyncWork(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
    variant: kBothPlatforms,
  );

  for (final systemSetting in [false, true]) {
    final motionSource = systemSetting ? 'system' : 'application';
    testWidgets(
      'theme changes snap with $motionSource reduced motion and retain pages',
      (tester) async {
        await AppPreferences.init();
        setTestViewport(
          tester,
          defaultTargetPlatform == TargetPlatform.windows
              ? const Size(1280, 800)
              : const Size(390, 820),
        );
        await _pumpAppShell(tester, includePlaybackSession: false);
        final mainScreen = find.byType(MainScreen);
        final originalState = tester.state(mainScreen);
        final container = ProviderScope.containerOf(
          tester.element(mainScreen),
          listen: false,
        );
        final settings = container.read(settingsRepositoryProvider);
        final theme = container.read(themeProviderInstanceProvider);
        if (systemSetting) {
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
        } else {
          await tester.runAsync(() => settings.setReduceAnimations(true));
        }
        await tester.pump();
        await tester.pump();
        expect(
          MediaQuery.disableAnimationsOf(tester.element(mainScreen)),
          isTrue,
        );

        await theme.setThemeMode(ThemeMode.dark);
        await tester.pump();
        await tester.pump();
        expect(
          Theme.of(tester.element(mainScreen)).colorScheme.surface,
          theme.darkTheme.colorScheme.surface,
        );
        await theme.setAppThemeColor(ThemeAccentPreset.teal);
        await tester.pump();
        await tester.pump();
        expect(
          Theme.of(tester.element(mainScreen)).colorScheme.primary,
          theme.darkTheme.colorScheme.primary,
        );
        expect(tester.state(mainScreen), same(originalState));

        if (systemSetting) {
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
        } else {
          await tester.runAsync(() => settings.setReduceAnimations(false));
        }
        await tester.pump();
        await tester.pump();
        await theme.setThemeMode(ThemeMode.light);
        await tester.pump();
        expect(
          Theme.of(tester.element(mainScreen)).colorScheme.surface,
          theme.lightTheme.colorScheme.surface,
        );
        expect(tester.state(mainScreen), same(originalState));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'sidebar snaps without overflow with $motionSource reduced motion',
      (tester) async {
        await AppPreferences.init();
        setTestViewport(tester, const Size(1280, 800));
        await _pumpAppShell(tester, includePlaybackSession: false);
        final mainScreen = find.byType(MainScreen);
        final container = ProviderScope.containerOf(
          tester.element(mainScreen),
          listen: false,
        );
        if (systemSetting) {
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
        } else {
          final settings = container.read(settingsRepositoryProvider);
          await tester.runAsync(() => settings.setReduceAnimations(true));
        }
        await tester.pump();
        await tester.pump();

        for (final collapsed in [true, false, true]) {
          final menuIcon = find.byIcon(
            collapsed ? Icons.menu_open_rounded : Icons.menu_rounded,
          );
          final menuFocus = Focus.of(tester.element(menuIcon));
          menuFocus.requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          final viewport = find.byKey(
            const ValueKey('landscape_navigation_viewport'),
          );
          expect(
            tester.getSize(viewport).width,
            collapsed
                ? 64
                : (defaultTargetPlatform == TargetPlatform.windows ? 208 : 244),
          );
          expect(menuFocus.hasPrimaryFocus, isTrue);
          expect(tester.takeException(), isNull);
        }
        final originalState = tester.state(mainScreen);
        final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
        final destination = find
            .descendant(
              of: find.byType(NavigationRail),
              matching: find.byType(CompositedTransformTarget),
            )
            .last;
        Focus.of(tester.element(destination)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump();
        expect(
          tester
              .widget<NavigationRail>(find.byType(NavigationRail))
              .selectedIndex,
          rail.destinations.length - 1,
        );
        expect(Focus.of(tester.element(destination)).hasPrimaryFocus, isTrue);
        expect(tester.state(mainScreen), same(originalState));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets('Android playback detail opens once after startup and on tap', (
    tester,
  ) async {
    const channel = MethodChannel(AppLifecycleChannel.name);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const id = 'orientation_session';
    String? pending = id;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final value = call.method == AppLifecycleMethod.takePlaybackDetail ? pending : null;
      if (value != null) pending = null;
      return <String, Object?>{'ok': true, 'value': value};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final ready = Completer<void>();
    await _pumpAppShell(
      tester,
      shouldShowOnboarding: false,
      waitForStartup: false,
      runtimeInitializer: () => ready.future,
      additionalOverrides: [
        appLifecyclePlatformServiceProvider.overrideWithValue(
          AppLifecyclePlatformService(isAndroidOverride: true),
        ),
      ],
    );
    final detail = find.byType(SessionDetailPage, skipOffstage: false);
    await tester.pump();
    expect(detail, findsNothing);
    ready.complete();
    await _pumpMainScreenAnimations(tester, startup: true);
    expect(tester.widget<SessionDetailPage>(detail).sessionId, id);

    Future<void> tap(String target) async {
      pending = target;
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall(AppLifecycleMethod.playbackDetailAvailable),
        ),
        (_) {},
      );
      await _pumpMainScreenAnimations(tester);
    }

    await tap(id);
    expect(detail, findsOneWidget);
    Navigator.of(tester.element(detail)).pop();
    await _pumpMainScreenAnimations(tester);
    await tap('expired');
    expect(detail, findsNothing);
    await tap(id);
    expect(tester.widget<SessionDetailPage>(detail).sessionId, id);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
  }, variant: kAndroidPlatform);

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final scenario in ['success', 'rollback', 'superseded failure']) {
      testWidgets(
        'app theme sync $scenario on ${platform.name}',
        (tester) async {
          final calls = <Object?>[];
          final writes = <Completer<bool>>[];
          const channel = MethodChannel(AppLifecycleChannel.name);
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(channel, (call) async {
            if (call.method == AppLifecycleMethod.syncAppTheme) {
              final arguments = Map<Object?, Object?>.of(call.arguments as Map);
              expect(arguments.remove('pureBlack'), isFalse);
              if (platform == TargetPlatform.android) {
                final colors = arguments.remove('widgetColors') as Map;
                expect(colors['lightPrimary'], isA<int>());
                expect(colors['darkPrimary'], isA<int>());
              }
              if (platform == TargetPlatform.windows) {
                expect(arguments.remove('lightWindowBorderColor'), isA<int>());
                expect(arguments.remove('darkWindowBorderColor'), isA<int>());
              }
              calls.add(arguments);
            }
            return <String, Object?>{'ok': true, 'value': null};
          });
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
          await AppPreferences.init();
          final theme = ThemeProvider(
            preferenceWriter: scenario == 'superseded failure'
                ? (_, _) {
                    final write = Completer<bool>();
                    writes.add(write);
                    return write.future;
                  }
                : scenario == 'rollback'
                ? (_, _) async => false
                : null,
          );
          await _pumpAppShell(
            tester,
            includePlaybackSession: false,
            theme: theme,
            additionalOverrides: [
              appLifecyclePlatformServiceProvider.overrideWithValue(
                AppLifecyclePlatformService(
                  isAndroidOverride: platform == TargetPlatform.android
                      ? true
                      : null,
                ),
              ),
            ],
          );
          expect(
            calls,
            platform == TargetPlatform.windows
                ? [{'preset': 'rose', 'themeMode': 'system'}]
                : isEmpty,
          );
          calls.clear();
          if (scenario == 'superseded failure') {
            final older = theme.setThemeMode(ThemeMode.dark);
            final newer = theme.setThemeMode(ThemeMode.light);
            await tester.pump();
            expect(writes, hasLength(1));
            writes.first.complete(false);
            expect(await older, isFalse);
            await tester.pump();
            expect(theme.themeMode, ThemeMode.light);
            expect(writes, hasLength(2));
            writes.last.complete(true);
            expect(await newer, isTrue);
            await tester.pump();
            expect(calls, [
              {'preset': 'rose', 'themeMode': 'dark'},
              {'preset': 'rose', 'themeMode': 'light'},
            ]);
          } else if (scenario == 'rollback') {
            expect(await theme.setThemeMode(ThemeMode.dark), isFalse);
            await tester.pump();
            expect(
              await theme.setAppThemeColor(ThemeAccentPreset.teal),
              isFalse,
            );
            await tester.pump();
            expect(calls, [
              {'preset': 'rose', 'themeMode': 'dark'},
              {'preset': 'rose', 'themeMode': 'system'},
              {'preset': 'teal', 'themeMode': 'system'},
              {'preset': 'rose', 'themeMode': 'system'},
            ]);
            expect(theme.themeMode, ThemeMode.system);
            expect(theme.appThemeColor, ThemeAccentPreset.rose);
          } else {
            expect(await theme.setThemeMode(ThemeMode.dark), isTrue);
            await tester.pump();
            expect(await theme.setThemeMode(ThemeMode.dark), isTrue);
            expect(
              await theme.setAppThemeColor(ThemeAccentPreset.teal),
              isTrue,
            );
            await tester.pump();
            expect(
              await theme.setAppThemeColor(ThemeAccentPreset.teal),
              isTrue,
            );
            await tester.pump();
            expect(calls, [
              {'preset': 'rose', 'themeMode': 'dark'},
              {'preset': 'teal', 'themeMode': 'dark'},
            ]);
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }
  }

  testWidgets('Windows tray labels follow the app language', (tester) async {
    final labels = <Object?>[];
    const channel = MethodChannel(AppLifecycleChannel.name);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == AppLifecycleMethod.syncTrayMenu) {
        labels.add(call.arguments);
      }
      return <String, Object?>{'ok': true, 'value': null};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await AppPreferences.init();
    await AppPreferences.setString('app_language', 'ja');
    final harness = await _pumpAppShell(tester, includePlaybackSession: false);
    expect(labels.last, {
      'open': '開く',
      'toggle': '再生 / 一時停止',
      'play': '再生',
      'pause': '一時停止',
      'previous': '前の曲',
      'next': '次の曲',
      'exit': '終了',
    });
    await harness.language.setLanguage(AppLanguage.zh);
    await tester.pumpAndSettle();
    expect(labels.last, {
      'open': '打开',
      'toggle': '播放或暂停',
      'play': '播放',
      'pause': '暂停',
      'previous': '上一首',
      'next': '下一首',
      'exit': '退出',
    });
  }, variant: kWindowsPlatform);

  testWidgets('main screen background follows the active theme surface', (
    tester,
  ) async {
    await AppPreferences.init();
    await _pumpAppShell(tester, includePlaybackSession: false);

    final mainScreen = find.byType(MainScreen);
    final themeProvider = ProviderScope.containerOf(
      tester.element(mainScreen),
      listen: false,
    ).read(themeProviderInstanceProvider);
    Finder rootScaffold() =>
        find.descendant(of: mainScreen, matching: find.byType(Scaffold));

    expect(
      tester.widget<Scaffold>(rootScaffold()).backgroundColor,
      themeProvider.lightTheme.colorScheme.surface,
    );
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).color,
      themeProvider.lightTheme.colorScheme.surface,
    );

    await themeProvider.setThemeMode(ThemeMode.dark);
    await tester.pumpAndSettle();

    expect(
      tester.widget<Scaffold>(rootScaffold()).backgroundColor,
      themeProvider.darkTheme.colorScheme.surface,
    );
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).color,
      themeProvider.darkTheme.colorScheme.surface,
    );

    await themeProvider.setAppThemeColor(ThemeAccentPreset.teal);
    await tester.pumpAndSettle();

    expect(
      tester.widget<Scaffold>(rootScaffold()).backgroundColor,
      themeProvider.darkTheme.colorScheme.surface,
    );
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).color,
      themeProvider.darkTheme.colorScheme.surface,
    );
  });

  testWidgets('theme changes rebuild pages while an interaction is active', (
    tester,
  ) async {
    await AppPreferences.init();
    await _pumpAppShell(tester, includePlaybackSession: false);
    final mainScreen = find.byType(MainScreen);
    final container = ProviderScope.containerOf(
      tester.element(mainScreen),
      listen: false,
    );
    final themeProvider = container.read(themeProviderInstanceProvider);
    final interaction = UiInteractionCoordinator.instance;
    final source = Object();
    interaction.beginInteraction(source);
    addTearDown(() => interaction.cancelInteraction(source));

    await themeProvider.setAppThemeColor(ThemeAccentPreset.teal);
    await tester.pump();

    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).color,
      themeProvider.lightTheme.colorScheme.surface,
    );
  });
}

final class _AppShellHarness {
  const _AppShellHarness({
    required this.language,
    required this.playback,
    required this.playbackService,
  });

  final AppLanguageProvider language;
  final PlaybackFacade playback;
  final PlaybackSessionService playbackService;
}

final class _AppShellTestPersistenceRepository
    extends TestPersistenceRepository {
  @override
  Future<List<MusicTrack>> loadStartupTracks() async => const <MusicTrack>[];

  @override
  Future<List<LibraryEntry>> loadAllLibraryEntries() async =>
      const <LibraryEntry>[];

  @override
  Future<List<AudioDetail>> loadMany(
    Iterable<AudioDetailTarget> targets,
  ) async => const <AudioDetail>[];

  @override
  Future<List<PersistedPlaybackSession>> loadAllSessions() async =>
      const <PersistedPlaybackSession>[];

  @override
  Future<String?> loadAppSetting(String key) async => null;

  @override
  Future<List<TimeSegmentLabel>> loadTimeSegmentLabels(String trackKey) async {
    return const <TimeSegmentLabel>[];
  }
}

final class _StartupMaintenanceCountingRepository
    extends _AppShellTestPersistenceRepository {
  int maintenanceReads = 0;

  @override
  Future<String?> loadAppSetting(String key) async {
    if (key == 'cover_artwork_cache_migration_v1' ||
        key == 'audio_detail_document_read_only_import_v3') {
      maintenanceReads++;
      return '1';
    }
    return super.loadAppSetting(key);
  }
}

final class _AppShellNativePlaybackRepository extends NativePlaybackRepository {
  @override
  Future<NativeResult<void>> setPlaybackBehavior({
    required bool headphonesOnly,
    required bool privatePlayback,
    required bool pauseOnAudioDeviceDisconnect,
    required bool requestAudioFocus,
    required bool pauseOnTransientAudioFocusLoss,
    required bool resumeAfterTransientAudioFocusGain,
    bool softTransitionFade = false,
    bool resumeOnHeadphoneReconnect = false,
    String? audioOutputDeviceId,
  }) async => const NativeSuccess<void>();

  @override
  void startListening() {}

  @override
  Future<void> stopListening() async {}

  @override
  Future<void> dispose() async {}
}

final class _QueuedEmptyAsmrLibraryController extends AsmrLibraryController
    with TestAsmrCategoryViewOverrides {
  @override
  Future<void> ensureSearchSuggestions({bool force = false}) async {}

  @override
  Future<void> ensureCategoryLoaded(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) {
    categoryLoadRequests.add(category);
    categoryLoadLanguages.add(pageLanguage);
    final state = categoryViewState(
      category,
      searchQuery: searchQuery,
      searchSession: searchSession,
    );
    if (state.hasAttemptedLoad) return Future<void>.value();
    return refreshCategory(
      category,
      searchQuery: searchQuery,
      searchSession: searchSession,
    );
  }

  _QueuedEmptyAsmrLibraryController({
    required TestAsmrServices services,
    this.collectedHasMore = false,
    this.needsRetry = false,
    this.delayCollectedSearch = false,
    this.emptyCollectedOnInitialLoad = false,
    this.delayInitialCollectedRefresh = false,
    this.separateSearchResults = false,
    this.trackPageLanguageChanges = false,
    this.trackTree,
  }) : super(
         preferencesStore: services.preferencesStore,
         remoteCatalogService: services.remoteCatalogService,
         accountSyncService: services.accountSyncService,
       );

  final Completer<void> _recommendationRefresh = Completer<void>();
  Future<void>? initializationWait;
  final refreshRequests = <(AsmrCategoryType, String)>[];
  final searchInputs = <(AsmrCategoryType, String)>[];
  int searchSessionEnds = 0;

  @override
  void setSearchQuery(String query, AsmrCategoryType category) {
    searchInputs.add((category, query));
    super.setSearchQuery(query, category);
  }

  @override
  void endSearchSession() {
    searchSessionEnds++;
    super.endSearchSession();
  }

  final categoryLoadRequests = <AsmrCategoryType>[];
  final categoryLoadLanguages = <AppLanguage>[];
  final pageLanguageChanges = <AppLanguage>[];
  final bool trackPageLanguageChanges;
  AppLanguage? _trackedPageLanguage;

  @override
  bool get initialized => trackPageLanguageChanges || super.initialized;

  @override
  AppLanguage get pageLanguage => _trackedPageLanguage ?? super.pageLanguage;

  @override
  bool setPageLanguage(AppLanguage language) {
    if (!trackPageLanguageChanges) return super.setPageLanguage(language);
    if (pageLanguage == language) return false;
    _trackedPageLanguage = language;
    pageLanguageChanges.add(language);
    return true;
  }

  final List<Completer<void>> _collectedSearchRefreshes = <Completer<void>>[];
  final Completer<void> _initialCollectedRefresh = Completer<void>();
  final bool collectedHasMore;
  final bool delayCollectedSearch;
  final bool emptyCollectedOnInitialLoad;
  final bool delayInitialCollectedRefresh;
  final bool separateSearchResults;
  final Set<String> _loadedCollectedQueries = {};
  final List<AsmrTrackFile>? trackTree;
  bool needsRetry;
  bool _recommendationLoading = false;
  bool _collectedLoading = false;
  bool _isLoadingMore = false;
  int _revision = 0;
  int recommendationRefreshCount = 0;
  int collectedSearchRefreshCount = 0;
  int collectedRefreshCount = 0;
  int loadMoreCount = 0;
  int initializeCount = 0;
  int categoryViewReadCount = 0;
  final categoryViewReadCounts = <AsmrCategoryType, int>{};

  static final AsmrWork _collectedWork = AsmrWork(
    id: 1,
    title: 'Loaded work',
    circleName: 'Circle',
    sourceId: 'RJ000001',
    sourceType: 'DLSITE',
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
  );

  @override
  Future<List<AsmrTrackFile>> ensureTrackTree(
    AsmrWork work, {
    bool forceRefresh = false,
  }) {
    final resolvedTree = trackTree;
    if (resolvedTree != null) {
      return SynchronousFuture<List<AsmrTrackFile>>(resolvedTree);
    }
    return super.ensureTrackTree(work, forceRefresh: forceRefresh);
  }

  static final AsmrWork _secondCollectedWork = AsmrWork(
    id: 2,
    title: 'Second loaded work',
    circleName: 'Circle',
    sourceId: 'RJ000002',
    sourceType: 'DLSITE',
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
  );

  static final AsmrTrackFile _nestedTrack = AsmrTrackFile(
    hash: 'nested-track',
    title: 'Nested track',
    type: 'audio',
    streamUrl: 'https://example.com/nested-track.mp3',
    downloadUrl: 'https://example.com/nested-track.mp3',
    lowQualityUrl: null,
    duration: const Duration(minutes: 1),
    size: 1024,
    children: const <AsmrTrackFile>[],
    workId: 1,
    workTitle: 'Loaded work',
    sourceId: 'RJ000001',
    relativePath: 'Disc 1/Nested track.mp3',
  );

  static final AsmrTrackFile _trackFolder = AsmrTrackFile(
    hash: 'disc-1',
    title: 'Disc 1',
    type: 'folder',
    streamUrl: null,
    downloadUrl: null,
    lowQualityUrl: null,
    duration: const Duration(minutes: 1),
    size: 1024,
    children: <AsmrTrackFile>[_nestedTrack],
    workId: 1,
    workTitle: 'Loaded work',
    sourceId: 'RJ000001',
    relativePath: 'Disc 1',
  );

  @override
  Future<void> initialize({AsmrContentLanguage? defaultLanguage}) async {
    initializeCount++;
    await initializationWait;
    scheduleMicrotask(notifyListeners);
  }

  @override
  Future<void> restoreAsmrAccountSession({bool force = false}) async {}

  @override
  AsmrLibraryGlobalViewState get globalViewState => AsmrLibraryGlobalViewState(
    initialized: true,
    visibleCategories: kDefaultVisibleAsmrCategories,
    contentLanguage: AsmrContentLanguage.zh,
    contentLanguagePreference: ContentLanguagePreference.followPage,
    revision: 0,
  );

  @override
  List<AsmrWork> worksFor(AsmrCategoryType category) {
    if (category != AsmrCategoryType.collected) return const <AsmrWork>[];
    if (separateSearchResults) return <AsmrWork>[_collectedWork];
    if (emptyCollectedOnInitialLoad) return const <AsmrWork>[];
    return <AsmrWork>[_collectedWork, _secondCollectedWork];
  }

  @override
  bool hasLoadedCategory(AsmrCategoryType category) =>
      category == AsmrCategoryType.recommendation
      ? recommendationRefreshCount > 0 && !_recommendationLoading
      : category == AsmrCategoryType.collected && delayInitialCollectedRefresh
      ? _initialCollectedRefresh.isCompleted
      : true;

  int totalCountFor(AsmrCategoryType category) => worksFor(category).length;

  @override
  AsmrCategoryViewState categoryViewState(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) {
    categoryViewReadCount++;
    categoryViewReadCounts.update(
      category,
      (count) => count + 1,
      ifAbsent: () => 1,
    );
    final isSearch =
        category == AsmrCategoryType.collected && searchQuery.isNotEmpty;
    final searchPending =
        isSearch &&
        delayCollectedSearch &&
        _collectedSearchRefreshes.any((task) => !task.isCompleted);
    final searchLoaded = _loadedCollectedQueries.contains(searchQuery);
    final works = separateSearchResults && isSearch
        ? <AsmrWork>[_secondCollectedWork]
        : isSearch && delayCollectedSearch && !searchLoaded
        ? const <AsmrWork>[]
        : worksFor(category);
    final isLoading =
        searchPending ||
        (category == AsmrCategoryType.recommendation &&
            _recommendationLoading) ||
        (category == AsmrCategoryType.collected && _collectedLoading);
    final isPaginated =
        category == AsmrCategoryType.collected && collectedHasMore;
    return AsmrCategoryViewState(
      category: category,
      works: works,
      isLoading: isLoading,
      isLoadingMore: isPaginated && _isLoadingMore,
      isRefreshing: isLoading && works.isNotEmpty,
      isStale: isLoading && works.isNotEmpty,
      hasAttemptedLoad: isSearch
          ? searchLoaded || searchPending
          : category == AsmrCategoryType.recommendation
          ? recommendationRefreshCount > 0
          : category == AsmrCategoryType.collected &&
                delayInitialCollectedRefresh
          ? _collectedLoading || _initialCollectedRefresh.isCompleted
          : true,
      hasMore: isPaginated,
      needsLoadMoreRetry: isPaginated && needsRetry,
      totalCount: isPaginated ? works.length + 1 : works.length,
      activeQuery: searchQuery,
      lastError: null,
      operationError: null,
      revision: _revision,
    );
  }

  @override
  AsmrTrackTreeViewState trackTreeViewState(String workId) {
    final tree = workId == _collectedWork.workKey
        ? trackTree ?? <AsmrTrackFile>[_trackFolder]
        : const <AsmrTrackFile>[];
    return AsmrTrackTreeViewState(
      workKey: workId,
      tree: tree,
      visibleTree: tree,
      isLoading: false,
      isRefreshing: false,
      isStale: false,
      operationError: null,
      revision: _revision,
    );
  }

  @override
  Future<void> refreshCategory(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) async {
    refreshRequests.add((category, searchQuery));
    if (category == AsmrCategoryType.collected &&
        searchQuery.isEmpty &&
        delayInitialCollectedRefresh) {
      collectedRefreshCount++;
      _collectedLoading = true;
      notifyListeners();
      await _initialCollectedRefresh.future;
      _collectedLoading = false;
      _revision++;
      notifyListeners();
      return;
    }
    if (category == AsmrCategoryType.collected &&
        searchQuery.isNotEmpty &&
        delayCollectedSearch) {
      collectedSearchRefreshCount++;
      final refresh = Completer<void>();
      _collectedSearchRefreshes.add(refresh);
      notifyListeners();
      await refresh.future;
      _loadedCollectedQueries.add(searchQuery);
      _revision++;
      notifyListeners();
      return;
    }
    if (category != AsmrCategoryType.recommendation) {
      if (category == AsmrCategoryType.collected && searchQuery.isNotEmpty) {
        _loadedCollectedQueries.add(searchQuery);
        _revision++;
        notifyListeners();
      }
      return;
    }
    recommendationRefreshCount++;
    _recommendationLoading = true;
    notifyListeners();
    await _recommendationRefresh.future;
    _recommendationLoading = false;
    _revision++;
    notifyListeners();
  }

  void completeRecommendationRefresh() {
    if (!_recommendationRefresh.isCompleted) {
      _recommendationRefresh.complete();
    }
  }

  void completeInitialCollectedRefresh() {
    if (!_initialCollectedRefresh.isCompleted) {
      _initialCollectedRefresh.complete();
    }
  }

  void completeCollectedSearchRefresh() {
    for (final refresh in _collectedSearchRefreshes) {
      if (refresh.isCompleted) continue;
      refresh.complete();
      return;
    }
  }

  void emitPresentationChange() {
    _revision++;
    notifyListeners();
  }

  @override
  Future<void> loadMoreCategory(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
    Object? expectedPaginationToken,
  }) async {
    if (!collectedHasMore ||
        category != AsmrCategoryType.collected ||
        _isLoadingMore) {
      return;
    }
    loadMoreCount++;
    _isLoadingMore = true;
    needsRetry = false;
    _revision++;
    notifyListeners();
  }
}

Future<_AppShellHarness> _pumpAppShell(
  WidgetTester tester, {
  GlobalKey? captureKey,
  bool includePlaybackSession = true,
  double playbackVolume = 1,
  MusicTrack? playbackTrack,
  List<MusicTrack> extraPlaybackTracks = const [],
  List<PlaybackSession> additionalPlaybackSessions = const [],
  PlaybackSubtitleService? subtitleService,
  ThemeProvider? theme,
  bool waitForStartup = true,
  AsmrDownloadManager? downloads,
  Future<void> Function()? presentationInitializer,
  Future<void> Function()? runtimeInitializer,
  Future<void> Function()? secondaryInitializer,
  void Function()? disposeSecondaryData,
  void Function(SettingsRepository settings)? configureSettings,
  bool? shouldShowOnboarding,
  VoidCallback? onBootstrapSettled,
  List<Override> additionalOverrides = const [],
  AppOrientationController? orientationController,
  bool showWindowsTitleBar = false,
}) async {
  AppCacheService.scheduledEnforceEnabled = false;
  addTearDown(AppCacheService.resetForTest);
  final themeProvider = theme ?? ThemeProvider();
  final languageProvider = AppLanguageProvider();
  final notificationService = PlaybackNotificationService();
  final persistenceRepository = _AppShellTestPersistenceRepository();
  final nativePlaybackRepository = _AppShellNativePlaybackRepository();
  final libraryService = LibraryService();
  final playbackService = PlaybackSessionService();
  final timerService = TimerService();
  final notificationCoordinatorService = NotificationCoordinatorService();
  final settingsRepository = SettingsRepository();
  final runtimeGraph = createTestRuntimeGraph(
    notificationService: notificationService,
    persistenceRepository: persistenceRepository,
    nativePlaybackRepository: nativePlaybackRepository,
    libraryService: libraryService,
    playbackService: playbackService,
    timerService: timerService,
    notificationStateService: notificationCoordinatorService,
    settingsRepository: settingsRepository,
    asmrDownloads: downloads,
    initializeSecondaryData: secondaryInitializer,
    disposeSecondaryData: disposeSecondaryData,
  );
  addTearDown(() => unawaited(runtimeGraph.runtime.dispose()));
  settingsRepository.syncSlice(isInitialized: true);
  libraryService.syncSlice(isInitialized: true, detailRevision: 0);
  await tester.runAsync(runtimeGraph.runtime.start);
  configureSettings?.call(settingsRepository);
  settingsRepository.syncSlice(isInitialized: true);
  if (includePlaybackSession) {
    if (playbackTrack != null || extraPlaybackTracks.isNotEmpty) {
      runtimeGraph.library.addTracks(
        [?playbackTrack, ...extraPlaybackTracks],
        persist: false,
      );
    }
    final session = _createSession(id: 'orientation_session', currentTrackPath: playbackTrack?.path ?? '/audio/orientation.mp3', volume: playbackVolume, isTemporary: true);
    playbackService.registerSession(session);
    _syncSessions(playbackService, [session], focusedSessionId: session.id);
  }

  for (final session in additionalPlaybackSessions) {
    playbackService.registerSession(session);
  }

  final app = ProviderScope(
    overrides: [
      ..._testRuntimeOverrides(runtimeGraph, subtitleService: subtitleService),
      themeProviderInstanceProvider.overrideWith((ref) => themeProvider),
      appLanguageProviderInstanceProvider.overrideWithValue(languageProvider),
      appOrientationControllerProvider.overrideWithValue(
        orientationController ??
            AppOrientationController(setPreferredOrientations: (_) async {}),
      ),
      appUpdateServiceProvider.overrideWithValue(AppUpdateService()),
      ...additionalOverrides,
    ],
    child: MusicPlayerApp(
      showWindowsTitleBar: showWindowsTitleBar,
      shouldShowOnboarding: shouldShowOnboarding,
      presentationInitializer: presentationInitializer,
      runtimeInitializer: runtimeInitializer,
      onBootstrapSettled: onBootstrapSettled,
    ),
  );
  await tester.pumpWidget(
    captureKey == null ? app : RepaintBoundary(key: captureKey, child: app),
  );
  if (waitForStartup) {
    await _pumpMainScreenAnimations(tester, startup: true);
  }
  return _AppShellHarness(
    language: languageProvider,
    playback: runtimeGraph.playback,
    playbackService: playbackService,
  );
}

final class _TrackingAsmrDownloadManager extends AsmrDownloadManager {
  _TrackingAsmrDownloadManager() : super(persistTasks: false);

  final Completer<void> _shutdownComplete = Completer<void>();
  Future<void>? _shutdown;
  int shutdownCalls = 0;

  Future<void> get shutdownComplete => _shutdownComplete.future;

  @override
  Future<void> shutdown() => _shutdown ??= _shutdownOnce();

  Future<void> _shutdownOnce() async {
    shutdownCalls++;
    await super.shutdown();
    _shutdownComplete.complete();
  }
}

Future<void> _pumpMainScreenAnimations(
  WidgetTester tester, {
  bool startup = false,
}) async {
  await tester.pump();
  if (startup) {
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
  } else {
    await tester.pump(kAppMotionSlow);
    await tester.pump(kAppMotionSlow);
  }
  await tester.pump();
}

Future<void> _waitForAppShellInteractionIdle(WidgetTester tester) async {
  // Offstage retained pages keep commits queued until they become visible.
  // Wait for navigation to finish, then let the visible page adopt its state.
  for (var frame = 0; frame < 625; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (!UiInteractionCoordinator.instance.isInteracting) {
      await tester.pump();
      return;
    }
  }
  fail('App shell interaction did not become idle');
}

Future<void> _waitForSearchRoute(WidgetTester tester) async {
  // Preparation keeps the first frame at zero; a single large pump only starts
  // the visible fade. Wait for route completion before typing or counting rows.
  final page = find.byKey(const ValueKey<String>('app_search_field'));
  for (var frame = 0; frame < 100; frame++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (page.evaluate().isEmpty) continue;
    final route = ModalRoute.of(tester.element(page));
    if (route?.animation?.status == AnimationStatus.completed) {
      // The page behind the search route may have commits queued until it is
      // visible again. Only the current route's transition needs to be idle.
      await _waitForAppShellInteractionIdle(tester);
      return;
    }
  }
  fail('Search route did not complete its prepared entrance fade');
}

Future<void> _submitSearchQuery(WidgetTester tester, String query) async {
  await tester.enterText(
    find.byKey(const ValueKey<String>('app_search_field')),
    query,
  );
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
}

Future<void> _waitForAsmrContent(WidgetTester tester) async {
  final placeholder = find.byKey(const ValueKey('deferred_placeholder'));
  final coordinator = UiInteractionCoordinator.instance;
  for (var frame = 0; frame < 100; frame++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (placeholder.evaluate().isEmpty &&
        !coordinator.isInteracting &&
        coordinator.pendingCommitCount == 0) {
      return;
    }
  }
  fail('ASMR opening content did not finish its fade and idle commits');
}

Future<void> _settleSessionDetailAsyncWork(WidgetTester tester) async {
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  await tester.pump(const Duration(milliseconds: 120));
}

Future<void> _tapSettingsDestination(WidgetTester tester) async {
  final pageStackFinder = find.byKey(const ValueKey<String>('main_page_stack'));
  final stack = tester.widget<AppFadeThroughIndexedStack>(pageStackFinder);
  final settingsIndex = stack.itemCount - 1;

  final navigationRail = find.byType(NavigationRail);
  if (navigationRail.evaluate().isNotEmpty) {
    final rail = tester.widget<NavigationRail>(navigationRail);
    rail.onDestinationSelected!(rail.destinations.length - 1);
  } else {
    tester
        .widget<InkResponse>(
          find.byKey(
            const ValueKey<String>('main_destination_ink_nav_settings'),
          ),
        )
        .onTap!
        .call();
  }
  await _waitForMainPage(tester, settingsIndex);
}

Future<void> _swipeToAsmrPage(WidgetTester tester) async {
  final destination = find.byKey(
    const ValueKey<String>('main_destination_ink_show_asmr_one'),
  );
  if (destination.evaluate().isNotEmpty) {
    await tester.tap(destination);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    return;
  }
  final navigationRail = find.byType(NavigationRail);
  if (navigationRail.evaluate().isNotEmpty) {
    tester
        .widget<NavigationRail>(navigationRail)
        .onDestinationSelected
        ?.call(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }
}

Future<void> _waitForMainPage(WidgetTester tester, int targetPage) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump();
}
