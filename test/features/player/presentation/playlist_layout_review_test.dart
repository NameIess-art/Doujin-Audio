import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';
import 'package:doujin_audio/core/widgets/mobile_overlay_inset.dart';
import 'package:doujin_audio/core/widgets/page_header_inset.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/domain/playback_queue.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playback_queue_color_panel.dart';
import 'package:doujin_audio/features/player/presentation/playlist_tab.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/app_runtime_test_fixture.dart';

void main() {
  AppRuntimeTestFixture.initialize(inMemoryDatabase: true);

  setUp(() {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
  });

  group('Playlist page UI and layout review fixes', () {
    testWidgets(
      'normal header action pill shrinks cleanly on 360dp portrait with active timer',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        fixture.timer.configureTimer(
          TimerMode.manual,
          const Duration(hours: 1, minutes: 30),
        );
        fixture.timer.startCountdown();
        fixture.playbackService.syncSlice(
          activeSessions: const [],
          playingSessionCount: 0,
          focusedSessionId: null,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const PlaylistTab()));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final pill = find.byType(HeaderActionPill);
        expect(pill, findsOneWidget);
        expect(
          find.descendant(
            of: pill,
            matching: find.byType(SingleChildScrollView),
          ),
          findsNothing,
        );
        final addQueue = find.byKey(const ValueKey('playlist_add_queue_button'));
        final timerCapsule = find.byType(TimerCountdownCapsule);
        expect(addQueue, findsOneWidget);
        expect(timerCapsule, findsOneWidget);
        expect(
          tester.getRect(addQueue).right,
          lessThan(tester.getRect(timerCapsule).left),
        );
        fixture.timer.cancelTimer();
        await tester.pump();
      },
      variant: kAndroidPlatform,
    );

    testWidgets(
      'TimerCountdownCapsule scales cleanly without overflow under 2x text scale',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: MediaQuery(
                  data: const MediaQueryData(
                    textScaler: TextScaler.linear(2.0),
                  ),
                  child: TimerCountdownCapsule(
                    remaining: const Duration(hours: 2, minutes: 45, seconds: 9),
                    active: true,
                    autoResumeAt: null,
                    onTap: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final capsule = tester.getRect(find.byType(TimerCountdownCapsule));
        expect(capsule.height, 38);
      },
    );

    testWidgets(
      'SessionsEmptyState constrains card width to 520px on wide Windows desktop',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        fixture.playbackService.syncSlice(
          activeSessions: const [],
          playingSessionCount: 0,
          focusedSessionId: null,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const PlaylistTab()));
        await tester.pumpAndSettle();

        final emptyCard = tester.getRect(
          find.byKey(const ValueKey('playlist_empty_state_card')),
        );
        expect(emptyCard.width, closeTo(520, 0.5));
        expect(emptyCard.center.dx, closeTo(640, 0.5));
      },
      variant: kWindowsPlatform,
    );

    testWidgets(
      'PlaylistTab updates PageHeaderInset when top safe area shrinks without orientation change',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(400, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        fixture.playbackService.syncSlice(
          activeSessions: const [],
          playingSessionCount: 0,
          focusedSessionId: null,
          coverGeneration: 0,
          isInitialized: true,
        );

        final topPadding = ValueNotifier<double>(48);
        addTearDown(topPadding.dispose);

        await tester.pumpWidget(
          ValueListenableBuilder<double>(
            valueListenable: topPadding,
            builder: (context, top, _) => MediaQuery(
              data: MediaQueryData(
                size: const Size(400, 800),
                padding: EdgeInsets.only(top: top),
              ),
              child: fixture.build(const PlaylistTab()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final initialInset = tester
            .widget<PageHeaderInset>(find.byType(PageHeaderInset))
            .topInset;
        expect(
          initialInset,
          closeTo(
            48 +
                AppPageHeaderMetrics.padding.vertical +
                AppPageHeaderMetrics.expandedContentHeight +
                AppPageHeaderMetrics.firstContentSpacing,
            0.5,
          ),
        );

        topPadding.value = 0;
        await tester.pumpAndSettle();

        final shrunkInset = tester
            .widget<PageHeaderInset>(find.byType(PageHeaderInset))
            .topInset;
        expect(
          shrunkInset,
          closeTo(
            AppPageHeaderMetrics.padding.vertical +
                AppPageHeaderMetrics.expandedContentHeight +
                AppPageHeaderMetrics.firstContentSpacing,
            0.5,
          ),
        );
      },
    );

    testWidgets(
      'selection mode disables row play button, routes taps to toggle selection, and updates semantics label',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(420, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final track1 = testMusicTrack(
          name: 'Track Alpha',
          path: PathMatcher.normalize('/library/w1/01.mp3'),
          groupKey: PathMatcher.normalize('/library/w1'),
          groupTitle: 'Work Alpha',
        );
        final track2 = testMusicTrack(
          name: 'Track Beta',
          path: PathMatcher.normalize('/library/w2/01.mp3'),
          groupKey: PathMatcher.normalize('/library/w2'),
          groupTitle: 'Work Beta',
        );
        fixture.runtimeGraph.library.addTracks([track1, track2], persist: false);
        final session1 = fixture.runtimeGraph.playback.createTrackSession(
          track1,
        );
        final session2 = fixture.runtimeGraph.playback.createTrackSession(
          track2,
        );
        addTearDown(session1.shutdown);
        addTearDown(session2.shutdown);
        fixture.playbackService.syncSlice(
          activeSessions: [session1, session2],
          playingSessionCount: 0,
          focusedSessionId: session1.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const PlaylistTab()));
        await tester.pumpAndSettle();

        await tester.longPress(find.text('Track Alpha'));
        await tester.pumpAndSettle();

        final secondCard = find.byKey(
          ValueKey<String>('playlist_card_content_${session2.id}'),
        );
        final secondPlayButton = find.descendant(
          of: secondCard,
          matching: find.byIcon(Icons.play_arrow_rounded),
        );
        expect(secondPlayButton, findsOneWidget);

        // Tapping over the disabled play button in selection mode toggles selection
        // instead of starting playback.
        await tester.tapAt(tester.getCenter(secondPlayButton));
        await tester.pumpAndSettle();
        expect(session2.playbackRequested, isFalse);
        expect(
          find.byKey(
            ValueKey<String>('playlist_selection_indicator_${session2.id}'),
          ),
          findsOneWidget,
        );

        final semanticsWidget = tester
            .widgetList<Semantics>(
              find.ancestor(
                of: find.text('Track Beta'),
                matching: find.byType(Semantics),
              ),
            )
            .firstWhere((widget) => widget.properties.selected != null);
        expect(
          semanticsWidget.properties.label,
          fixture.languageProvider.tr('multi_select'),
        );
      },
      variant: kAndroidPlatform,
    );

    testWidgets(
      'error state keeps 64px row height and tints retry icon with error color for sessions and queues',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(420, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final track = testMusicTrack(
          name: 'Broken Track',
          path: PathMatcher.normalize('/library/err/01.mp3'),
          groupKey: PathMatcher.normalize('/library/err'),
          groupTitle: 'Error Work',
        );
        fixture.runtimeGraph.library.addTracks([track], persist: false);
        final regular = fixture.runtimeGraph.playback.createTrackSession(track);
        final queue = fixture.runtimeGraph.playback.createPlaybackQueue(
          'Broken Queue',
        );
        queue
          ..currentTrackPath = track.path
          ..playbackQueue = PlaybackQueueDefinition(
            name: 'Broken Queue',
            entries: [
              PlaybackQueueEntry(
                id: 'e1',
                kind: PlaybackQueueEntryKind.track,
                title: track.displayName,
                tracks: [track],
              ),
            ],
          );
        addTearDown(regular.shutdown);
        addTearDown(queue.shutdown);

        for (final s in [regular, queue]) {
          s.applyNativeSnapshot(
            NativePlaybackSnapshot(
              sessionId: s.id,
              path: track.path,
              playing: false,
              playWhenReady: false,
              processingState: 'idle',
              position: Duration.zero,
              bufferedPosition: Duration.zero,
              volume: 1.0,
              boostGain: 1.0,
              channelSwapEnabled: false,
              error: 'decode failed',
            ),
          );
        }
        fixture.playbackService.syncSlice(
          activeSessions: [queue, regular],
          playingSessionCount: 0,
          focusedSessionId: queue.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const PlaylistTab()));
        await tester.pumpAndSettle();

        final queueContent = find.byKey(
          ValueKey<String>('playback_queue_card_content_${queue.id}'),
        );
        final regularContent = find.byKey(
          ValueKey<String>('playlist_card_content_${regular.id}'),
        );
        expect(tester.getSize(queueContent).height, playlistRowHeight);
        expect(tester.getSize(regularContent).height, playlistRowHeight);
        expect(find.byIcon(Icons.error_outline_rounded), findsNothing);
        expect(
          find.byKey(ValueKey<String>('playback_queue_badge_icon_${queue.id}')),
          findsOneWidget,
        );
        expect(find.text('· 1'), findsOneWidget);

        final cs = Theme.of(tester.element(queueContent)).colorScheme;
        for (final card in [queueContent, regularContent]) {
          final button = tester.widget<IconButton>(
            find.descendant(of: card, matching: find.byType(IconButton)),
          );
          expect(button.style?.foregroundColor?.resolve({}), cs.error);
        }
      },
    );

    testWidgets(
      'Windows queue context menu exposes both edit and destructive remove and list aligns with header',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final queue = fixture.runtimeGraph.playback.createPlaybackQueue(
          'Desktop Queue',
        );
        addTearDown(queue.shutdown);
        fixture.playbackService.syncSlice(
          activeSessions: [queue],
          playingSessionCount: 0,
          focusedSessionId: queue.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(fixture.build(const PlaylistTab()));
        await tester.pumpAndSettle();

        // Cover left edge aligns with TopPageHeader 16px inset and trailing
        // action clears DragOnlyScrollbar's 14px hover strip.
        final content = find.byKey(
          ValueKey<String>('playback_queue_card_content_${queue.id}'),
        );
        final contentRect = tester.getRect(content);
        expect(contentRect.left + playlistRowPadding.left, closeTo(16, 0.5));
        expect(1280 - contentRect.right, greaterThanOrEqualTo(16));

        await tester.tap(
          find.byType(PlaybackQueueCard),
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();

        expect(find.text(fixture.languageProvider.tr('edit')), findsOneWidget);
        expect(
          find.text(fixture.languageProvider.tr('remove')),
          findsOneWidget,
        );
      },
      variant: kWindowsPlatform,
    );

    testWidgets(
      'PlaybackQueueColorPanel scrolls cleanly in short height and PlaybackQueueEditPage keeps header readable',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final queue = fixture.runtimeGraph.playback.createPlaybackQueue(
          'Bright Queue',
        );
        queue.playbackQueue = queue.playbackQueue!.copyWith(
          colorValue: const Color(0xFFFFFFFF).toARGB32(),
        );
        addTearDown(queue.shutdown);
        fixture.playbackService.syncSlice(
          activeSessions: [queue],
          playingSessionCount: 0,
          focusedSessionId: queue.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.pumpWidget(
          fixture.build(
            Center(
              child: SizedBox(
                width: 360,
                height: 240,
                child: PlaybackQueueColorPanel(
                  colorValue: const Color(0xFFFFFFFF).toARGB32(),
                  height: 240,
                  onColorChanged: (_) {},
                  onBack: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('playback_queue_color_panel')),
            matching: find.byType(SingleChildScrollView),
          ),
          findsOneWidget,
        );

        await tester.pumpWidget(
          fixture.build(
            SizedBox(
              width: 420,
              height: 500,
              child: PlaybackQueueEditPage(sessionId: queue.id),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final headerIcon = find.byKey(
          const ValueKey('playback_queue_edit_header_icon'),
        );
        final cs = Theme.of(tester.element(headerIcon)).colorScheme;
        final expectedReadable = appReadableAccentColor(
          const Color(0xFFFFFFFF),
          appFloatingSurfaceColor(cs),
        );
        expect(tester.widget<Icon>(headerIcon).color, expectedReadable);
        expect(expectedReadable, isNot(const Color(0xFFFFFFFF)));
      },
    );

    testWidgets(
      'PlaybackQueueAudioEditPage starts landscape divider below header',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final queue = fixture.runtimeGraph.playback.createPlaybackQueue('Q');
        addTearDown(queue.shutdown);
        fixture.playbackService.syncSlice(
          activeSessions: [queue],
          playingSessionCount: 0,
          focusedSessionId: queue.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.binding.setSurfaceSize(const Size(1000, 700));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          fixture.build(PlaybackQueueAudioEditPage(sessionId: queue.id)),
        );
        await tester.pumpAndSettle();

        final headerRect = tester.getRect(find.byType(TopPageHeader));
        final dividerRect = tester.getRect(find.byType(VerticalDivider));
        expect(dividerRect.top, greaterThanOrEqualTo(headerRect.bottom));
      },
      variant: kWindowsPlatform,
    );

    testWidgets(
      'PlaybackQueueAudioEditPage avoids redundant top-pane bottom inset in portrait',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final queue = fixture.runtimeGraph.playback.createPlaybackQueue('Q');
        addTearDown(queue.shutdown);
        fixture.playbackService.syncSlice(
          activeSessions: [queue],
          playingSessionCount: 0,
          focusedSessionId: queue.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        await tester.binding.setSurfaceSize(const Size(400, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          fixture.build(
            MobileOverlayInset(
              bottomInset: 120,
              child: PlaybackQueueAudioEditPage(sessionId: queue.id),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final emptyPadding = tester.widget<Padding>(
          find
              .ancestor(
                of: find.text(
                  fixture.languageProvider.tr('empty_playback_queue'),
                ),
                matching: find.byType(Padding),
              )
              .first,
        );
        expect(
          emptyPadding.padding.resolve(TextDirection.ltr).bottom,
          lessThan(100),
        );
      },
      variant: kAndroidPlatform,
    );
  });
}
