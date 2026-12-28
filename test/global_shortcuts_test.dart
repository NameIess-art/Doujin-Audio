import 'support/test_helpers.dart';
import 'package:doujin_audio/app/presentation/global_shortcuts.dart';
import 'dart:async';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:doujin_audio/core/errors/native_result.dart';
import 'package:doujin_audio/core/widgets/app_dialog.dart';
import 'package:doujin_audio/core/widgets/unified_popup_menu.dart';
import 'package:doujin_audio/core/widgets/app_glass_surface.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/native_playback_repository.dart';
import 'package:doujin_audio/features/player/application/notification_facade.dart';
import 'package:doujin_audio/features/player/application/playback_facade.dart';
import 'package:doujin_audio/features/player/application/playback_notification_service.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/presentation/playback_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_persistence_repository.dart';
import 'support/test_playback_commands.dart';

void main() {
  late PlaybackFacade playback;
  late NotificationFacade notifications;
  late List<String> resumed;
  late _RecordingRepository native;

  setUp(() {
    resumed = [];
    native = _RecordingRepository();
    playback = PlaybackFacade.create(
      databaseRepository: TestPersistenceRepository(),
      nativeRepository: native,
    );
    playback.configurePersistence(enabled: false);
    notifications = NotificationFacade.create(
      service: PlaybackNotificationService(),
    );
    for (final id in ['first', 'primary']) {
      playback.registerSession(
        PlaybackSession(
          id: id,
          currentTrackPath: '/$id.mp3',
          loopMode: SessionLoopMode.folderSequential,
          nonSingleLoopMode: SessionLoopMode.folderSequential,
          volume: 1,
          createdAt: DateTime(2026),
          state: const PlayerState(false, ProcessingState.ready),
        ),
      );
    }
    notifications.attachActions(
      playback: playback,
      resolveSession: ([id]) => playback.sessionById(id ?? 'primary'),
      resolveActionSession: () => playback.sessionById('primary'),
      resumeSession: (session) async {
        resumed.add(session.id);
      },
      setFocusSessionId: (_) {},
      notify: () {},
      syncKeepAlive: () {},
      notifyNotificationChanged: () {},
    );
  });

  tearDown(() async {
    await notifications.dispose();
    await playback.dispose();
  });

  Widget app(
    Widget child, {
    bool enabled = true,
    GlobalKey<NavigatorState>? navigatorKey,
    String? focusedCardSessionId,
    String? focusedDetailSessionId,
    ValueNotifier<bool>? navigationAllowed,
  }) => ProviderScope(
    key: ValueKey<String>(
      'scope_${focusedCardSessionId}_$focusedDetailSessionId',
    ),
    overrides: [
      playbackFacadeProvider.overrideWithValue(playback),
      notificationFacadeProvider.overrideWithValue(notifications),
      activeVisibleSessionCardIdProvider.overrideWith(
        () => _TestCardIdNotifier(focusedCardSessionId),
      ),
      activeSessionDetailIdsProvider.overrideWith(
        () => _TestDetailIdsNotifier(
          focusedDetailSessionId != null ? [focusedDetailSessionId] : const [],
        ),
      ),
    ],
    child: MaterialApp(
      navigatorKey: navigatorKey,
      builder: (context, child) => GlobalShortcuts(
        enabled: enabled,
        navigatorKey: navigatorKey,
        navigationAllowed: navigationAllowed,
        child: child!,
      ),
      home: Scaffold(body: child),
    ),
  );

  testWidgets(
    'Windows playback shortcuts remain available while navigation is locked',
    (tester) async {
      final allowed = ValueNotifier(true);
      addTearDown(allowed.dispose);
      final advances = <(String, bool)>[];
      playback.attachPlaybackCommands(
        prepareSession:
            (
              _, {
              required nextPath,
              autoPlay = true,
              forceStartAtZero = false,
              showLoading = true,
              targetQueueIndex,
            }) async => true,
        pauseSession: (_) async {},
        startSession: (_, {required shouldStartTriggerCountdown}) async => true,
        resolveAdvance: (session, {required forward}) {
          advances.add((session.id, forward));
          return null;
        },
        hasAdjacent: (_, {required forward}) => true,
      );
      notifications.registerSessionFocus('primary');
      playback.sessionById('primary')!
        ..duration = const Duration(seconds: 10)
        ..loadedPath = '/primary.mp3'
        ..volume = 0.5;
      await tester.pumpWidget(
        app(
          const SizedBox(),
          focusedCardSessionId: 'primary',
          navigationAllowed: allowed,
        ),
      );
      await tester.pump();
      allowed.value = false;
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump(const Duration(milliseconds: 200));
      expect(resumed, ['primary']);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.seeks, [('primary', const Duration(seconds: 5))]);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.volumes, [('primary', 0.45)]);
      playback.sessionById('primary')!.setOptimisticPosition(Duration.zero);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 200));
      expect(advances, [('primary', true), ('primary', false)]);
      unawaited(showDialog<void>(
        context: tester.element(find.byType(Scaffold)),
        builder: (_) => const AlertDialog(content: Text('Modal')),
      ));
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 200));
      expect(advances, [('primary', true), ('primary', false)]);
      expect(resumed, ['primary']);
      expect(allowed.value, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'locked shortcuts preserve editing and startup exclusions',
    (tester) async {
      final allowed = ValueNotifier(false);
      addTearDown(allowed.dispose);
      for (final editing in [true, false]) {
        await tester.pumpWidget(
          app(
            editing ? const TextField(autofocus: true) : const SizedBox(),
            enabled: editing,
            focusedCardSessionId: 'primary',
            navigationAllowed: allowed,
          ),
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump(const Duration(milliseconds: 200));
        expect(resumed, isEmpty);
        expect(native.seeks, isEmpty);
        expect(playback.sessionById('primary')!.volume, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'locked shortcuts block button activation, help and route dismissal',
    (tester) async {
      final allowed = ValueNotifier(true);
      addTearDown(allowed.dispose);
      final navigator = GlobalKey<NavigatorState>();
      var activated = 0;
      await tester.pumpWidget(
        app(
          const Text('home'),
          navigatorKey: navigator,
          focusedCardSessionId: 'primary',
          navigationAllowed: allowed,
        ),
      );
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: TextButton(
                autofocus: true,
                onPressed: () => activated++,
                child: const Text('details'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      allowed.value = false;
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.tap(find.text('details'), warnIfMissed: false);
      await tester.sendKeyEvent(LogicalKeyboardKey.f1);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(activated, 0);
      expect(resumed, isEmpty);
      expect(find.text('details'), findsOneWidget);
      expect(find.bySubtype<AlertDialog>(), findsNothing);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 200));
      expect(resumed, isEmpty);
      allowed.value = true;
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('details'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'space only controls focused audio (detail page or card)',
    (tester) async {
      // 1. When no session is focused, space does not control playback
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(resumed, isEmpty);

      // 2. When card session is focused, space toggles that session
      await tester.pumpWidget(
        app(const SizedBox(), focusedCardSessionId: 'primary'),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(resumed, ['primary']);

      // 3. When detail session is focused, space toggles detail session
      resumed.clear();
      await tester.pumpWidget(
        app(
          const SizedBox(),
          focusedCardSessionId: 'primary',
          focusedDetailSessionId: 'first',
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(resumed, ['first']);
      await tester.pump(const Duration(milliseconds: 200));
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'Windows left and right arrow keys seek 5s on focused audio only',
    (tester) async {
      playback.sessionById('primary')!
        ..duration = const Duration(seconds: 10)
        ..lastKnownPosition = const Duration(seconds: 3);

      // 1. Without focused audio, arrow keys do not seek
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.seeks, isEmpty);
      expect(
        playback.sessionById('primary')!.position,
        const Duration(seconds: 3),
      );

      // 2. With focused audio, plain Right arrow seeks forward 5s (3s -> 8s)
      await tester.pumpWidget(
        app(const SizedBox(), focusedCardSessionId: 'primary'),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        playback.sessionById('primary')!.position,
        const Duration(seconds: 8),
      );
      expect(native.seeks, isEmpty);

      // 3. Plain Left arrow seeks backward 5s (8s -> 3s)
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        playback.sessionById('primary')!.position,
        const Duration(seconds: 3),
      );

      // 4. Plain Left arrow again seeks backward 5s (3s -> clamped to 0s)
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump(const Duration(milliseconds: 200));
      expect(playback.sessionById('primary')!.position, Duration.zero);
      expect(playback.sessionById('first')!.position, Duration.zero);
      expect(native.seeks, isEmpty);
      await tester.pump(const Duration(milliseconds: 200));
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'text editing preserves space and arrow shortcuts',
    (tester) async {
      await tester.pumpWidget(
        app(const TextField(autofocus: true), focusedCardSessionId: 'primary'),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(resumed, isEmpty);
      expect(playback.sessionById('primary')!.volume, 1);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'space activates focused button and Ctrl space leaves playback alone',
    (tester) async {
      var activated = 0;
      await tester.pumpWidget(
        app(
          TextButton(
            autofocus: true,
            onPressed: () => activated++,
            child: const Text('Action'),
          ),
          focusedCardSessionId: 'primary',
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(activated, 1);
      expect(resumed, isEmpty);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(resumed, isEmpty);
      await tester.pump(const Duration(milliseconds: 200));
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'disabled shortcuts leave startup keyboard events alone',
    (tester) async {
      await tester.pumpWidget(app(const SizedBox(), enabled: false));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      expect(resumed, isEmpty);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'Esc pops a route above home',
    (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(app(const Text('home'), navigatorKey: navigator));
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('details')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('details'), findsNothing);
      expect(find.text('home'), findsOneWidget);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'seek and volume shortcuts use focused session and existing bounds',
    (tester) async {
      notifications.registerSessionFocus('primary');
      playback.sessionById('primary')!
        ..duration = const Duration(seconds: 2)
        ..loadedPath = '/primary.mp3'
        ..volume = 0.02;
      await tester.pumpWidget(
        app(const SizedBox(), focusedCardSessionId: 'primary'),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.seeks, [('primary', const Duration(seconds: 2))]);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.seeks.last, ('primary', Duration.zero));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(seconds: 1));
      expect(native.volumes, [('primary', 0.0)]);
      expect(playback.sessionById('first')!.volume, 1);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'plain up and down adjust only the focused session and clamp volume',
    (tester) async {
      for (final id in ['first', 'primary']) {
        playback.sessionById(id)!
          ..loadedPath = '/$id.mp3'
          ..volume = 0.5;
      }
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      expect(native.volumes, isEmpty);

      await tester.pumpWidget(
        app(const SizedBox(), focusedCardSessionId: 'primary'),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.volumes.last, ('primary', 0.55));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.volumes.last, ('primary', 0.5));

      await tester.pumpWidget(
        app(
          const SizedBox(),
          focusedCardSessionId: 'primary',
          focusedDetailSessionId: 'first',
        ),
      );
      await tester.pump();
      playback.sessionById('first')!.volume =
          PlaybackFacade.maxSessionVolume - 0.02;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.volumes.last, ('first', PlaybackFacade.maxSessionVolume));
      playback.sessionById('first')!.volume = 0.02;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.volumes.last, ('first', 0.0));
      expect(playback.sessionById('primary')!.volume, 0.5);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'modified up and down no longer change session volume',
    (tester) async {
      playback.sessionById('primary')!
        ..loadedPath = '/primary.mp3'
        ..volume = 0.5;
      await tester.pumpWidget(
        app(const SizedBox(), focusedCardSessionId: 'primary'),
      );
      await tester.pump();
      for (final modifier in [
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.metaLeft,
      ]) {
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyUpEvent(modifier);
      }
      expect(native.volumes, isEmpty);
      expect(playback.sessionById('primary')!.volume, 0.5);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'focused slider keeps up and down for its own value',
    (tester) async {
      var sliderValue = 0.4;
      await tester.pumpWidget(
        app(
          StatefulBuilder(
            builder: (context, setState) => Slider(
              autofocus: true,
              value: sliderValue,
              divisions: 10,
              onChanged: (value) => setState(() => sliderValue = value),
            ),
          ),
          focusedCardSessionId: 'primary',
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(sliderValue, closeTo(0.5, 0.001));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(sliderValue, closeTo(0.4, 0.001));
      expect(native.volumes, isEmpty);
      expect(playback.sessionById('primary')!.volume, 1);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'popup menu keeps up and down for menu selection',
    (tester) async {
      String? selected;
      await tester.pumpWidget(
        app(
          UnifiedPopupMenuButton<String>(
            icon: Icons.more_vert,
            tooltip: 'Options',
            onSelected: (value) => selected = value,
            entries: const [
              UnifiedMenuEntry.action(value: 'first', label: 'First option'),
              UnifiedMenuEntry.action(value: 'second', label: 'Second option'),
            ],
          ),
          focusedCardSessionId: 'primary',
        ),
      );
      await tester.tap(find.byTooltip('Options'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, 'first');
      expect(native.volumes, isEmpty);
      expect(playback.sessionById('primary')!.volume, 1);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'F1 toggles wide two-column help and Escape also closes it',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 800);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final language = AppLanguageProvider();
      await language.initialized;
      addTearDown(language.dispose);
      const channel = MethodChannel('doujin_audio/windows_desktop');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'unavailable'),
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
          ],
          child: app(const SizedBox(), navigatorKey: navigator),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.f1);
      await tester.pumpAndSettle();
      expect(
        find.textContaining(language.tr('keyboard_shortcuts_status_error')),
        findsOneWidget,
      );
      expect(find.byType(AppDialog), findsOneWidget);
      expect(find.byType(AppGlassSurface), findsOneWidget);
      for (final key in [
        'keyboard_shortcuts_local',
        'keyboard_shortcuts_global',
      ]) {
        final heading = find.text(language.tr(key));
        expect(
          tester.widget<Text>(heading).style?.color,
          Theme.of(tester.element(heading)).colorScheme.primary,
        );
      }
      expect(
        find.descendant(
          of: find.byType(AppModalBackground),
          matching: find.byType(BackdropFilter),
        ),
        findsOneWidget,
      );
      expect(
        tester.getSize(find.byType(AppGlassSurface)).width,
        closeTo(680, 0.5),
      );
      final shortcut = tester.getRect(find.text('Space'));
      final action = tester.getRect(
        find.text(language.tr('keyboard_shortcuts_toggle')).first,
      );
      expect(shortcut.right, lessThan(action.left));
      expect(shortcut.top, closeTo(action.top, 0.5));

      await tester.sendKeyEvent(LogicalKeyboardKey.f1);
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsNothing);

      // Can open again once closed.
      await tester.sendKeyEvent(LogicalKeyboardKey.f1);
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.f1);
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsNothing);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows ignores Alt+ArrowLeft and Alt+ArrowRight instead of seeking',
    (tester) async {
      notifications.registerSessionFocus('primary');
      playback.sessionById('primary')!
        ..duration = const Duration(seconds: 30)
        ..loadedPath = '/primary.mp3';
      await tester.pumpWidget(
        app(const SizedBox(), focusedCardSessionId: 'primary'),
      );
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump(const Duration(milliseconds: 200));

      expect(native.seeks, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Android does not install Windows modified shortcuts',
    (tester) async {
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(resumed, isEmpty);
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'Android space activates focused button instead of toggling playback',
    (tester) async {
      var activated = 0;
      await tester.pumpWidget(
        app(
          TextButton(
            autofocus: true,
            onPressed: () => activated++,
            child: const Text('Press me'),
          ),
          focusedCardSessionId: 'primary',
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(activated, 1);
      expect(resumed, isEmpty);
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'Windows accepts repeat events for seek and volume and ignores plain arrows/space in dialogs and scrollables',
    (tester) async {
      notifications.registerSessionFocus('primary');
      playback.sessionById('primary')!
        ..duration = const Duration(seconds: 60)
        ..loadedPath = '/primary.mp3'
        ..volume = 0.5;
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        app(
          const Text('home'),
          navigatorKey: navigator,
          focusedCardSessionId: 'primary',
        ),
      );
      await tester.pump();

      // KeyRepeatEvent adjusts seek and volume on Windows.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.seeks.length, 2);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.volumes.length, 2);

      // Modal dialog ignores plain arrows and space.
      unawaited(
        showDialog<void>(
          context: navigator.currentContext!,
          builder: (_) => const AlertDialog(
            title: Text('Modal'),
            content: Focus(autofocus: true, child: Text('Dialog body')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final seeksBeforeDialog = native.seeks.length;
      final volumesBeforeDialog = native.volumes.length;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.seeks.length, seeksBeforeDialog);
      expect(native.volumes.length, volumesBeforeDialog);
      expect(resumed, isEmpty);

      // Alt+ArrowLeft pops the modal/route on Windows.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
      expect(find.text('Modal'), findsNothing);

      // browserBack also pops a pushed route on Windows.
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('BrowserBackRoute')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('BrowserBackRoute'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.browserBack);
      await tester.pumpAndSettle();
      expect(find.text('BrowserBackRoute'), findsNothing);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows arrow volume shortcuts follow perceptual boost curve above 100%',
    (tester) async {
      playback.sessionById('primary')!
        ..loadedPath = '/primary.mp3'
        ..volume = 1.0;
      await tester.pumpWidget(
        app(const SizedBox(), focusedCardSessionId: 'primary'),
      );
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump(const Duration(milliseconds: 200));
      // Display 1.0 -> 1.05 maps linearly across boost range (1.0..1.5 -> 1.0..3.0) to gain 1.20.
      expect(native.volumes.last.$1, 'primary');
      expect(native.volumes.last.$2, closeTo(1.20, 0.0001));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 200));
      expect(native.volumes.last.$2, closeTo(1.0, 0.0001));
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows playbackOnly mode allows playback controls while blocking F1 and Escape navigation',
    (tester) async {
      final playbackOnly = ValueNotifier(true);
      addTearDown(playbackOnly.dispose);
      final navigator = GlobalKey<NavigatorState>();
      playback.sessionById('primary')!
        ..duration = const Duration(seconds: 30)
        ..loadedPath = '/primary.mp3'
        ..volume = 0.5;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playbackFacadeProvider.overrideWithValue(playback),
            notificationFacadeProvider.overrideWithValue(notifications),
            activeVisibleSessionCardIdProvider.overrideWith(
              () => _TestCardIdNotifier('primary'),
            ),
            activeSessionDetailIdsProvider.overrideWith(
              () => _TestDetailIdsNotifier(const []),
            ),
          ],
          child: MaterialApp(
            navigatorKey: navigator,
            builder: (context, child) => GlobalShortcuts(
              navigatorKey: navigator,
              playbackOnly: playbackOnly,
              child: child!,
            ),
            home: const Scaffold(body: Text('home')),
          ),
        ),
      );
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('pushed')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // F1 and Escape do not open help or pop routes in floating playbackOnly mode.
      await tester.sendKeyEvent(LogicalKeyboardKey.f1);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsNothing);
      expect(find.text('pushed'), findsOneWidget);

      // Playback shortcuts still work.
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump(const Duration(milliseconds: 200));
      expect(resumed, ['primary']);
      expect(native.seeks, [('primary', const Duration(seconds: 5))]);
      expect(native.volumes.last.$2, closeTo(0.55, 0.0001));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kWindowsPlatform,
  );
}

class _TestCardIdNotifier extends ActiveVisibleSessionCardIdNotifier {
  _TestCardIdNotifier(this._initial);
  final String? _initial;
  @override
  String? build() => _initial;
}

class _TestDetailIdsNotifier extends ActiveSessionDetailIdsNotifier {
  _TestDetailIdsNotifier(this._initial);
  final List<String> _initial;
  @override
  List<String> build() => _initial;
}

class _RecordingRepository extends NativePlaybackRepository {
  final seeks = <(String, Duration)>[];
  final volumes = <(String, double)>[];

  @override
  Future<NativeResult<NativePlaybackSnapshot>> seek(
    String sessionId,
    Duration position,
  ) async {
    seeks.add((sessionId, position));
    return const NativeSuccess();
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setVolume(
    String sessionId,
    double volume,
  ) async {
    volumes.add((sessionId, volume));
    return const NativeSuccess();
  }
}
