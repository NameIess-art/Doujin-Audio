import 'package:doujin_audio/app/presentation/app_presentation_providers.dart';
import 'package:doujin_audio/app/presentation/desktop_main_navigation.dart';
import 'package:doujin_audio/app/presentation/main_destination.dart';
import 'package:doujin_audio/app/presentation/mobile_dock_capsule_content.dart';
import 'package:doujin_audio/core/media/cover_image_resolution.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/ui/visual_settings_providers.dart';
import 'package:doujin_audio/core/widgets/app_entry_ink_well.dart';
import 'package:doujin_audio/core/widgets/async_cover_image.dart';
import 'package:doujin_audio/core/widgets/marquee_text.dart';
import 'package:doujin_audio/core/widgets/scroll_activity_gate.dart';
import 'package:doujin_audio/core/widgets/unified_popup_menu.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/presentation/active_session_carousel.dart';
import 'package:doujin_audio/features/player/presentation/playback_position_ui_gate.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_background.dart';
import 'package:doujin_audio/features/player/presentation/playlist_tab.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_runtime_test_fixture.dart';

void main() {
  AppRuntimeTestFixture.initialize(inMemoryDatabase: true);
  final interaction = UiInteractionCoordinator.instance;
  setUp(interaction.resetForTest);
  tearDown(interaction.resetForTest);

  for (final (platform, width) in [
    (TargetPlatform.android, 320.0),
    (TargetPlatform.android, 360.0),
    (TargetPlatform.windows, 320.0),
    (TargetPlatform.windows, 360.0),
    (TargetPlatform.windows, 700.0),
  ]) {
    final wide = width == 700;
    testWidgets(
      'landscape bar updates cues and seeks without paging on $platform at $width',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final tracks = [
          for (final name in ['First', 'Second'])
            testMusicTrack(
              name: name,
              path: '/music/$name.mp3',
              groupKey: '/music',
              groupTitle: 'Music',
            ),
        ];
        fixture.library.addTracks(tracks, persist: false);
        final subtitles = PlaybackSubtitleService(
          trackResolver: (path) =>
              tracks.firstWhere((track) => track.path == path),
          subtitleLoader: (path, _) async => path == tracks.last.path
              ? null
              : SubtitleTrack(
                  sourcePath: '/music/First.srt',
                  cues: [
                    SubtitleCue(
                      start: wide ? const Duration(seconds: 10) : Duration.zero,
                      end: const Duration(minutes: 1),
                      text: 'First cue',
                    ),
                    const SubtitleCue(
                      start: Duration(minutes: 1),
                      end: Duration(minutes: 4),
                      text: 'Second cue',
                    ),
                  ],
                ),
        );
        addTearDown(subtitles.dispose);
        await subtitles.load(tracks.first.path);
        final sessions = tracks.map((track) {
          final session = fixture.playback.createTrackSession(
            track,
            customQueueTracks: tracks,
          )..duration = const Duration(minutes: 4);
          fixture.playback.publishSessionState(session.id);
          return PlaybackSessionSnapshot.fromRuntime(session);
        }).toList();
        await tester.pumpWidget(
          fixture.build(
            Center(
              child: SizedBox(
                width: width,
                child: Builder(
                  builder: (context) => MediaQuery(
                    data: MediaQuery.of(
                      context,
                    ).copyWith(textScaler: TextScaler.linear(wide ? 1.5 : 1)),
                    child: ActiveSessionCarousel(
                      sessions: sessions,
                      presentation:
                          ActiveSessionCarouselPresentation.landscapeBar,
                      viewportFraction: 1,
                      retainDockPages: true,
                    ),
                  ),
                ),
              ),
            ),
            subtitleService: subtitles,
          ),
        );
        await tester.pumpAndSettle();
        final slider = find.byType(Slider).hitTestable();
        final bar = find.byType(ActiveSessionCarousel);
        final windows = platform == TargetPlatform.windows;
        expect(
          find.descendant(
            of: bar,
            matching: find.byType(SessionDetailBlurredCoverBackground),
          ),
          windows ? findsNothing : findsWidgets,
        );
        expect(tester.getSize(bar).height, windows ? 60 : 68);
        final indicator = find.byKey(
          const ValueKey('active_session_indicator'),
        );
        expect(indicator, windows ? findsOneWidget : findsNothing);
        expect(
          find.text('00:00 / 04:00'),
          wide ? findsOneWidget : findsNothing,
        );
        final title = find.text('First');
        final titleY = tester.getCenter(title).dy;
        final cover = find.descendant(
          of: find.byKey(
            ValueKey('active_session_cover_${sessions.first.id}'),
          ),
          matching: find.byType(CoverArtworkFrame),
        );
        final cardRect = tester.getRect(bar);
        final coverRect = tester.getRect(cover);
        final inset = coverRect.left - cardRect.left;
        expect(coverRect.top - cardRect.top, inset);
        expect(cardRect.bottom - coverRect.bottom, inset);
        if (windows) {
          expect(tester.getSize(cover), Size.square(width < 340 ? 40 : 48));
          expect(tester.getCenter(cover).dy, tester.getCenter(bar).dy);
          final entry = find.byKey(
            ValueKey<String>('active_session_cover_ink_${sessions.first.id}'),
          );
          final press = await tester.startGesture(
            tester.getCenter(cover),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump(const Duration(milliseconds: 120));
          expect(
            tester.widget<AppEntryInkWell>(entry).borderRadius,
            tester.widget<CoverArtworkFrame>(cover).borderRadius,
          );
          await press.cancel();
          await tester.pumpAndSettle();
          expect(
            tester.getTopLeft(title).dx,
            tester.getTopLeft(slider).dx + 12,
          );
        }
        if (wide) {
          expect(find.text('First cue'), findsNothing);
          await tester.tapAt(tester.getTopLeft(slider) + const Offset(60, 12));
          await tester.pumpAndSettle();
          expect(tester.getCenter(title).dy, titleY);
          expect(find.text('00:00 / 04:00'), findsNothing);
        }
        final info = find.ancestor(
          of: find.text('First cue'),
          matching: find.byType(AppEntryInkWell),
        );
        final textEntry = tester.widget<AppEntryInkWell>(info);
        expect(textEntry.hoverColor, isNot(Colors.transparent));
        expect(textEntry.splashColor, isNot(Colors.transparent));
        expect(textEntry.onTap, isNotNull);
        expect(
          tester.getCenter(find.text('First')).dy,
          lessThan(tester.getCenter(find.text('First cue')).dy),
        );
        expect(
          tester.getCenter(find.text('First cue')).dy,
          lessThan(tester.getCenter(slider).dy),
        );
        final center = tester.getCenter(slider);
        await tester.dragFrom(
          center - const Offset(28, 0),
          const Offset(28, 0),
        );
        await tester.pumpAndSettle();
        expect(
          fixture.playback.sessionById(sessions.first.id)!.position.inSeconds,
          inInclusiveRange(60, 180),
        );
        expect(find.text('Second cue'), findsOneWidget);
        expect(find.text('First'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.queue_music_rounded).hitTestable());
        await tester.pumpAndSettle();
        final lastTrack = find.byKey(
          ValueKey('queue_switcher_track_${tracks.last.path}'),
        );
        expect(lastTrack, findsOneWidget);
        if (wide) {
          Navigator.of(tester.element(lastTrack)).pop();
          await tester.pumpAndSettle();
          await tester.drag(title, const Offset(-490, 0));
          await tester.pumpAndSettle();
          expect(tester.getCenter(find.text('Second')).dy, greaterThan(titleY));
          expect(tester.widget<Semantics>(indicator).properties.label, '2 / 2');
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  for (final width in [56.0, 240.0]) {
    testWidgets('Windows dock reveals seek and transport at width $width', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final track = testMusicTrack(
        name: 'Track',
        path: '/music/song.mp3',
        groupKey: '/music',
        groupTitle: 'Music',
      );
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(track)
        ..duration = const Duration(minutes: 4);
      fixture.playback.publishSessionState(session.id);
      final opened = <String>[];
      await tester.pumpWidget(
        fixture.build(
          Center(
            child: SizedBox(
              width: width,
              child: ActiveSessionCarousel(
                sessions: [PlaybackSessionSnapshot.fromRuntime(session)],
                presentation: ActiveSessionCarouselPresentation.embedded,
                retainDockPages: true,
                expandedDockWidth: 240,
                onOpenSession: (id, _) => opened.add(id),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final card = find.byType(ActiveSessionCarousel);
      final bounds = tester.getRect(card);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
      await mouse.moveTo(bounds.center);
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(Slider), findsNothing);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
      final slider = find.byType(Slider);
      final center = tester.getCenter(slider);
      expect(tester.getRect(card), bounds);
      if (width == 56) {
        expect(center.dx, greaterThan(bounds.right));
        expect(center.dy, bounds.center.dy);
      } else {
        expect(center.dy, lessThan(bounds.top));
      }
      expect(find.byIcon(Icons.skip_previous_rounded), findsOneWidget);
      expect(find.byIcon(Icons.skip_next_rounded), findsOneWidget);
      expect(find.byType(PrimaryPlaybackControls), findsOneWidget);
      await mouse.moveTo(center);
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(slider).max, 240000);
      expect(slider.hitTestable(), findsOneWidget);
      expect(find.textContaining(RegExp(r'0?2:00')), findsOneWidget);
      await mouse.down(center);
      await mouse.moveTo(center + const Offset(20, -100));
      await tester.pump(const Duration(milliseconds: 600));
      expect(slider, findsOneWidget);
      await mouse.up();
      expect(session.position, greaterThan(Duration.zero));
      await mouse.moveTo(Offset.zero);
      await tester.pump(const Duration(milliseconds: 220));
      expect(slider, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(slider, findsNothing);
      expect(opened, isEmpty);
      await tester.tap(card);
      expect(opened, [session.id]);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets(
    'Windows dock hover stays open for menus and focus and restores card focus on Escape',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() {
        AppTransientOverlayState.openMenuCount.value = 0;
        debugDefaultTargetPlatformOverride = null;
      });
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final track = testMusicTrack(
        name: 'Track',
        path: '/music/song.mp3',
        groupKey: '/music',
        groupTitle: 'Music',
      );
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(track)
        ..duration = const Duration(minutes: 4);
      fixture.playback.publishSessionState(session.id);

      await tester.pumpWidget(
        fixture.build(
          Center(
            child: SizedBox(
              width: 200,
              child: ActiveSessionCarousel(
                sessions: [PlaybackSessionSnapshot.fromRuntime(session)],
                presentation: ActiveSessionCarouselPresentation.embedded,
                retainDockPages: true,
                expandedDockWidth: 200,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final card = find.byType(ActiveSessionCarousel);
      final cardBounds = tester.getRect(card);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      // Hover opens extended controls after 180ms.
      await mouse.moveTo(cardBounds.center);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsOneWidget);

      // Open menu lock prevents auto-collapse even after leaving the card.
      AppTransientOverlayState.openMenuCount.value = 1;
      await mouse.moveTo(Offset.zero);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsOneWidget);

      // Releasing menu lock allows collapse after 280ms.
      AppTransientOverlayState.openMenuCount.value = 0;
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsNothing);

      // Keyboard focus inside extended controls keeps them open, and Escape
      // collapses them while restoring focus to the playback card.
      await mouse.moveTo(cardBounds.center);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      final playButton = find.byIcon(Icons.play_arrow_rounded);
      expect(playButton, findsOneWidget);
      final playFocus = Focus.of(tester.element(playButton));
      playFocus.requestFocus();
      await tester.pump();
      await mouse.moveTo(Offset.zero);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsNothing);

      final primaryFocus = FocusManager.instance.primaryFocus;
      expect(primaryFocus, isNotNull);
      expect(
        find.ancestor(
          of: find.byElementPredicate((e) => e == primaryFocus!.context),
          matching: card,
        ),
        findsOneWidget,
      );
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'expanded playback card opens on tap and ignores upward swipes',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final track = testMusicTrack(
        name: 'Playback card',
        path: '/music/playback-card.mp3',
        groupKey: '/music',
        groupTitle: 'Music',
      );
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(track);
      final opened = <String>[];
      await tester.pumpWidget(
        fixture.build(
          Center(
            child: SizedBox(
              width: 320,
              child: ActiveSessionCarousel(
                sessions: [PlaybackSessionSnapshot.fromRuntime(session)],
                presentation: ActiveSessionCarouselPresentation.embedded,
                onOpenSession: (id, _) => opened.add(id),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final card = find
          .byKey(ValueKey('active_session_card_${session.id}'))
          .hitTestable();

      await tester.drag(card, const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);

      await tester.fling(card, const Offset(0, -40), 900);
      await tester.pumpAndSettle();
      expect(opened, isEmpty);

      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(opened, [session.id]);
    },
    variant: kBothPlatforms,
  );

  for (final (desktop, platform) in [
    (false, TargetPlatform.android),
    (true, TargetPlatform.android),
    (true, TargetPlatform.windows),
  ]) {
    testWidgets(
      '${desktop ? 'desktop' : 'mobile'} dock keeps subtitle layout stable while its progress resizes on $platform',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        const title = '播放中的長いタイトル / Long playback title for marquee motion';
        const firstCue =
            '字幕の長い文章です。播放卡片收起时仍然保持同一行文字排版，'
            '途中反向展开也不应每帧重排。Long subtitle with emoji 🎵 and more text.';
        const nextCue = '字幕更新已恢复 / Subtitle updates resumed';
        final track = testMusicTrack(
          name: title,
          path: '/subtitle-motion/audio.mp3',
          groupKey: '/subtitle-motion',
          groupTitle: 'Subtitle motion',
        );
        fixture.library.addTracks([track], persist: false);
        final session =
            PlaybackSession(
                id: 'subtitle-motion',
                currentTrackPath: track.path,
                customQueueTracks: [track],
                loopMode: SessionLoopMode.single,
                nonSingleLoopMode: SessionLoopMode.single,
                volume: 1,
                createdAt: DateTime(2026),
                state: const PlayerState(false, ProcessingState.ready),
              )
              ..duration = const Duration(minutes: 4)
              ..setOptimisticPosition(const Duration(seconds: 30));
        addTearDown(session.shutdown);
        final subtitles = PlaybackSubtitleService(
          trackResolver: (_) => track,
          subtitleLoader: (_, _) async => SubtitleTrack(
            sourcePath: '/subtitle-motion/audio.srt',
            cues: const [
              SubtitleCue(
                start: Duration.zero,
                end: Duration(minutes: 1),
                text: firstCue,
              ),
              SubtitleCue(
                start: Duration(minutes: 1),
                end: Duration(minutes: 2),
                text: nextCue,
              ),
            ],
          ),
        );
        addTearDown(subtitles.dispose);
        await subtitles.load(track.path);
        final geometryKey = GlobalKey();
        final activeIndex = ValueNotifier(0);
        addTearDown(activeIndex.dispose);
        final iconKeys = List.generate(
          MainDestinationType.values.length,
          (_) => GlobalKey(),
        );
        final iconLinks = List.generate(
          MainDestinationType.values.length,
          (_) => LayerLink(),
        );
        var expanded = true;
        var showPlaybackCalls = 0;
        Widget shell() => fixture.build(
          MediaQuery(
            data: const MediaQueryData(size: Size(1280, 800)),
            child: Center(
              child: SizedBox(
                width: 400,
                height: 500,
                child: desktop
                    ? Align(
                        alignment: Alignment.topLeft,
                        child: DesktopMainNavigation(
                          i18n: fixture.languageProvider,
                          overlaySessions: [
                            PlaybackSessionSnapshot.fromRuntime(session),
                          ],
                          destinations: resolveMainDestinations(
                            showLocalLibrary: true,
                            showAsmrOne: true,
                          ),
                          isMenuCollapsed: !expanded,
                          activePageIndex: activeIndex,
                          menuIconKeys: iconKeys,
                          menuIconLinks: iconLinks,
                          collapseOffset: (_, _) => Offset.zero,
                          onSwitchPage: (_) {},
                          onToggleMenu: () {},
                          playbackGeometryKey: geometryKey,
                          onReportPlaybackRect:
                              ({
                                required dockCollapsed,
                                required dockAreaWidth,
                                required expandedDockWidth,
                              }) {},
                        ),
                      )
                    : MobileDockCapsuleContent(
                        overlaySessions: [
                          PlaybackSessionSnapshot.fromRuntime(session),
                        ],
                        isPlaybackExpanded: expanded,
                        i18n: fixture.languageProvider,
                        mobilePlaybackGeometryKey: geometryKey,
                        onShowPlayback: () => showPlaybackCalls++,
                        onShowDestinations: () {},
                        onReportPlaybackCoverRect: () {},
                        buildBottomBar:
                            (
                              _, {
                              required isPlaybackExpanded,
                              required appearance,
                              required expansion,
                              required rowProgress,
                              required availableWidth,
                              required onCurrentTap,
                            }) => const SizedBox.expand(),
                      ),
              ),
            ),
          ),
          subtitleService: subtitles,
        );
        Finder paragraph(String text) => find.byWidgetPredicate(
          (widget) => widget is RichText && widget.text.toPlainText() == text,
        );
        Finder marqueeViewport(String text) => find.descendant(
          of: find.byWidgetPredicate(
            (widget) => widget is MarqueeText && widget.text == text,
          ),
          matching: find.byType(Scrollable),
        );
        final overflowBox = find.byKey(
          const ValueKey('active_session_title_overflow_box'),
        );
        final expectsMarquee = platform == TargetPlatform.windows;
        void expectSettledTextWidth() {
          final targetWidth = tester.getSize(overflowBox.first).width;
          if (expectsMarquee) {
            expect(
              tester.getSize(marqueeViewport(firstCue).first).width,
              closeTo(targetWidth, 0.001),
            );
          } else {
            expect(find.byType(MarqueeText), findsNothing);
            for (final text in [title, firstCue]) {
              final render = tester.renderObject<RenderParagraph>(
                paragraph(text).first,
              );
              expect(render.constraints.maxWidth, closeTo(targetWidth, 0.001));
              expect(render.maxLines, 1);
              expect(render.overflow, TextOverflow.ellipsis);
              expect(render.didExceedMaxLines, isTrue);
            }
          }
          if (desktop) {
            expect(
              tester.getSize(find.byType(DesktopMainNavigation)).width,
              closeTo(platform == TargetPlatform.windows ? 224 : 260, 0.001),
            );
          }
        }

        await tester.pumpWidget(shell());
        await tester.pumpAndSettle();
        expect(paragraph(firstCue), findsWidgets);
        expectSettledTextWidth();
        final subtitleWidth = tester
            .renderObject<RenderParagraph>(paragraph(firstCue).first)
            .constraints
            .maxWidth;
        final titleWidth = tester
            .renderObject<RenderParagraph>(paragraph(title).first)
            .constraints
            .maxWidth;
        final titlePaintWidth = tester
            .renderObject<RenderParagraph>(paragraph(title).first)
            .size
            .width;
        final progressWidths = <double>{};
        var sampledTextFrames = 0;
        Future<void> sampleFrames(int count) async {
          for (var frame = 0; frame < count; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            if (paragraph(firstCue).evaluate().isNotEmpty) {
              sampledTextFrames++;
              for (final (text, width) in [
                (firstCue, subtitleWidth),
                (title, titleWidth),
              ]) {
                for (final element in paragraph(text).evaluate()) {
                  final render = element.renderObject! as RenderParagraph;
                  expect(
                    render.constraints.maxWidth,
                    width.isFinite ? closeTo(width, 0.001) : equals(width),
                  );
                  if (text == title) {
                    expect(render.size.width, closeTo(titlePaintWidth, 0.001));
                  }
                }
              }
              progressWidths.add(tester.getSize(find.byKey(geometryKey)).width);
            }
            expect(tester.takeException(), isNull);
          }
        }

        final cover = find
            .byKey(const ValueKey('active_session_cover_subtitle-motion'))
            .hitTestable()
            .first;
        final expandedCoverLeft = tester.getRect(cover).left;
        if (desktop) {
          expect(
            expandedCoverLeft -
                tester.getRect(find.byType(DesktopMainNavigation)).left,
            16,
          );
        }

        expanded = false;
        await tester.pumpWidget(shell());
        await sampleFrames(4);
        expanded = true;
        await tester.pumpWidget(shell());
        await sampleFrames(16);
        await tester.pumpAndSettle();
        expanded = false;
        await tester.pumpWidget(shell());
        await sampleFrames(24);
        await tester.pumpAndSettle();
        if (desktop) {
          expect(tester.getSize(find.byKey(geometryKey)).width, 56);
          expect(tester.getRect(cover).left, expandedCoverLeft);
        }
        expect(paragraph(firstCue).hitTestable(), findsNothing);
        if (!desktop) {
          await tester.tap(
            find.byKey(
              const ValueKey<String>('active_session_card_subtitle-motion'),
            ),
          );
          expect(showPlaybackCalls, 1);
        }
        expanded = true;
        await tester.pumpWidget(shell());
        await sampleFrames(24);
        await tester.pumpAndSettle();
        expect(sampledTextFrames, greaterThan(8));
        expect(progressWidths.length, greaterThan(3));
        expect(paragraph(firstCue), findsWidgets);
        expectSettledTextWidth();
        if (expectsMarquee) {
          final titleScroll = tester
              .state<ScrollableState>(marqueeViewport(title).first)
              .position;
          final subtitleScroll = tester
              .state<ScrollableState>(marqueeViewport(firstCue).first)
              .position;
          var titlePrev = titleScroll.pixels;
          var subtitlePrev = subtitleScroll.pixels;
          var titleAdvanced = false;
          var subtitleAdvanced = false;
          for (var frame = 0; frame < 45; frame++) {
            await tester.pump(const Duration(milliseconds: 100));
            if (titleScroll.pixels > titlePrev) titleAdvanced = true;
            if (subtitleScroll.pixels > subtitlePrev) subtitleAdvanced = true;
            titlePrev = titleScroll.pixels;
            subtitlePrev = subtitleScroll.pixels;
          }
          expect(titleAdvanced, isTrue);
          expect(subtitleAdvanced, isTrue);
        } else {
          final titleLeft = tester.getTopLeft(paragraph(title).first);
          final subtitleLeft = tester.getTopLeft(paragraph(firstCue).first);
          for (var frame = 0; frame < 20; frame++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          expect(marqueeViewport(title), findsNothing);
          expect(marqueeViewport(firstCue), findsNothing);
          expect(tester.getTopLeft(paragraph(title).first), titleLeft);
          expect(tester.getTopLeft(paragraph(firstCue).first), subtitleLeft);
        }
        await tester.pump(interaction.idleDelay);
        session.setOptimisticPosition(const Duration(seconds: 90));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(paragraph(firstCue), findsNothing);
        expect(paragraph(nextCue), findsWidgets);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('dock progress resizing avoids frame rebuilds on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final session =
          PlaybackSession(
              id: 'resize-progress',
              currentTrackPath: '/resize-progress.mp3',
              loopMode: SessionLoopMode.single,
              nonSingleLoopMode: SessionLoopMode.single,
              volume: 1,
              createdAt: DateTime(2026),
              state: const PlayerState(false, ProcessingState.ready),
            )
            ..duration = const Duration(minutes: 4)
            ..setOptimisticPosition(const Duration(minutes: 1));
      addTearDown(session.shutdown);
      final geometryKey = GlobalKey();
      var expanded = true;
      Widget shell() => fixture.build(
        Center(
          child: SizedBox(
            width: 400,
            height: kActiveSessionCarouselDockHeight,
            child: MobileDockCapsuleContent(
              overlaySessions: [PlaybackSessionSnapshot.fromRuntime(session)],
              isPlaybackExpanded: expanded,
              i18n: fixture.languageProvider,
              mobilePlaybackGeometryKey: geometryKey,
              onShowPlayback: () {},
              onShowDestinations: () {},
              onReportPlaybackCoverRect: () {},
              buildBottomBar:
                  (
                    _, {
                    required isPlaybackExpanded,
                    required appearance,
                    required expansion,
                    required rowProgress,
                    required availableWidth,
                    required onCurrentTap,
                  }) => const SizedBox.expand(),
            ),
          ),
        ),
      );
      await tester.pumpWidget(shell());
      await tester.pumpAndSettle();
      final progressRing = find.byType(SessionCoverProgressRing);
      expect(progressRing, findsOneWidget);
      SessionCoverProgressRing currentRing() =>
          tester.widget<SessionCoverProgressRing>(progressRing);
      var progressRebuilds = 0;
      Future<void> sampleFrames() async {
        var previous = currentRing();
        for (var frame = 0; frame < 7; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final next = currentRing();
          if (!identical(next, previous)) progressRebuilds++;
          previous = next;
        }
      }

      expanded = false;
      await tester.pumpWidget(shell());
      // Stay above the compact-cover threshold, then reverse mid-motion.
      await sampleFrames();
      expanded = true;
      await tester.pumpWidget(shell());
      await sampleFrames();
      await tester.pumpAndSettle();
      expect(progressRebuilds, 0);
      await tester.pump(interaction.idleDelay);
      await tester.pumpAndSettle();
      for (final position in [
        Duration.zero,
        const Duration(minutes: 2),
        const Duration(minutes: 4),
        const Duration(minutes: 5),
      ]) {
        session.setOptimisticPosition(position);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(progressRing, findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    });
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'carousel keeps dots fixed and slides only the highlight on $platform',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final sessions = [
          for (final id in ['one', 'two', 'three'])
            PlaybackSession(
              id: id,
              currentTrackPath: '/$id.mp3',
              loopMode: SessionLoopMode.single,
              nonSingleLoopMode: SessionLoopMode.single,
              volume: 1,
              createdAt: DateTime(2026),
              state: const PlayerState(false, ProcessingState.idle),
            ),
        ];
        for (final session in sessions) {
          addTearDown(session.shutdown);
        }
        Widget carousel(List<PlaybackSession> shown) => fixture.build(
          Center(
            child: SizedBox(
              width: 320,
              child: ActiveSessionCarousel(
                sessions: shown
                    .map(PlaybackSessionSnapshot.fromRuntime)
                    .toList(),
                viewportFraction: 1,
                presentation: ActiveSessionCarouselPresentation.embedded,
                onOpenSession: (_, _) {},
              ),
            ),
          ),
        );
        await tester.pumpWidget(carousel(sessions));
        await tester.pumpAndSettle();
        final indicator = find.byKey(
          const ValueKey('active_session_indicator'),
        );
        final indicatorRect = tester.getRect(indicator);
        final dots = find.descendant(
          of: indicator,
          matching: find.byType(CustomPaint),
        );
        dynamic painter() => tester.widget<CustomPaint>(dots).painter!;
        Offset highlightCenter() =>
            (painter().highlightBounds(tester.getSize(dots)) as Rect).center;
        List<Offset> dotCenters() => [
          for (var index = 0; index < 3; index++)
            (painter().dotBounds(index, tester.getSize(dots)) as Rect).center,
        ];

        final fixedDots = dotCenters();
        expect(fixedDots, const [
          Offset(5, 1.75),
          Offset(15, 1.75),
          Offset(25, 1.75),
        ]);
        expect(highlightCenter(), fixedDots.first);
        var previous = tester.widget<CustomPaint>(dots);
        var indicatorRebuilds = 0;
        Future<void> move(TestGesture gesture) async {
          await gesture.moveBy(const Offset(-20, 0));
          await tester.pump(const Duration(milliseconds: 40));
          expect(tester.getRect(indicator), indicatorRect);
          expect(dotCenters(), fixedDots);
          final next = tester.widget<CustomPaint>(dots);
          if (!identical(next, previous)) indicatorRebuilds++;
          previous = next;
        }

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(PageView)),
        );
        final initialPage = tester
            .widget<PageView>(find.byType(PageView))
            .controller!
            .page!;
        for (var step = 0; step < 4; step++) {
          await move(gesture);
        }
        final fractionalPage = tester
            .widget<PageView>(find.byType(PageView))
            .controller!
            .page!;
        expect(fractionalPage, greaterThan(initialPage));
        expect(fractionalPage.round(), initialPage.round());
        expect(indicatorRebuilds, 0);
        for (var step = 0; step < 6; step++) {
          await move(gesture);
        }
        expect(indicatorRebuilds, 1);
        expect(tester.widget<Semantics>(indicator).properties.label, '2 / 3');
        await tester.pump(const Duration(milliseconds: 40));
        expect(tester.widget<CustomPaint>(dots), same(previous));
        expect(dotCenters(), fixedDots);
        expect(
          highlightCenter().dx,
          inExclusiveRange(fixedDots[0].dx, fixedDots[1].dx),
        );
        await gesture.up();
        await tester.pumpAndSettle();
        expect(dotCenters(), fixedDots);
        expect(highlightCenter(), fixedDots[1]);
        await tester.pumpWidget(
          carousel([sessions[1], sessions[0], sessions[2]]),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<Semantics>(indicator).properties.label, '1 / 3');

        await tester.pumpWidget(carousel([sessions[1]]));
        await tester.pumpAndSettle();
        expect(indicator, findsNothing);

        await tester.pumpWidget(carousel([sessions[1], sessions[0]]));
        await tester.pumpAndSettle();
        expect(tester.widget<Semantics>(indicator).properties.label, '1 / 2');
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final desktop in [false, true]) {
    testWidgets(
      '${desktop ? 'desktop' : 'mobile'} dock protects motion and releases on reversal, hide, reduced motion and disposal',
      (tester) async {
        debugDefaultTargetPlatformOverride = desktop
            ? TargetPlatform.windows
            : TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final session = PlaybackSession(
          id: 'motion',
          currentTrackPath: '/motion.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 1,
          createdAt: DateTime(2026),
          state: const PlayerState(false, ProcessingState.idle),
        );
        addTearDown(session.shutdown);
        final geometryKey = GlobalKey();
        final index = ValueNotifier<int>(0);
        addTearDown(index.dispose);
        final iconKeys = List.generate(
          MainDestinationType.values.length,
          (_) => GlobalKey(),
        );
        final iconLinks = List.generate(
          MainDestinationType.values.length,
          (_) => LayerLink(),
        );
        var expanded = false;
        var visible = true;
        var reduced = false;
        var hasPlayback = desktop;
        var geometryReports = 0;
        Widget shell() {
          final sessions = hasPlayback
              ? [PlaybackSessionSnapshot.fromRuntime(session)]
              : <PlaybackSessionSnapshot>[];
          final dock = desktop
              ? DesktopMainNavigation(
                  i18n: fixture.languageProvider,
                  overlaySessions: sessions,
                  destinations: resolveMainDestinations(
                    showLocalLibrary: true,
                    showAsmrOne: true,
                  ),
                  isMenuCollapsed: !expanded,
                  activePageIndex: index,
                  menuIconKeys: iconKeys,
                  menuIconLinks: iconLinks,
                  collapseOffset: (_, _) => Offset.zero,
                  onSwitchPage: (_) {},
                  onToggleMenu: () {},
                  playbackGeometryKey: geometryKey,
                  onReportPlaybackRect:
                      ({
                        required dockCollapsed,
                        required dockAreaWidth,
                        required expandedDockWidth,
                      }) {
                        geometryReports++;
                      },
                )
              : MobileDockCapsuleContent(
                  overlaySessions: sessions,
                  isPlaybackExpanded: expanded,
                  i18n: fixture.languageProvider,
                  mobilePlaybackGeometryKey: geometryKey,
                  onShowPlayback: () {},
                  onShowDestinations: () {},
                  onReportPlaybackCoverRect: () => geometryReports++,
                  buildBottomBar:
                      (
                        _, {
                        required isPlaybackExpanded,
                        required appearance,
                        required expansion,
                        required rowProgress,
                        required availableWidth,
                        required onCurrentTap,
                      }) => const SizedBox.expand(),
                );
          return fixture.build(
            MediaQuery(
              data: MediaQueryData(
                size: const Size(1280, 800),
                disableAnimations: reduced,
              ),
              child: TickerMode(
                enabled: visible,
                child: Center(
                  child: SizedBox(width: 400, height: 500, child: dock),
                ),
              ),
            ),
          );
        }

        void expectVisualProtection(bool protected) {
          if (!desktop) {
            expect(interaction.isVisualUpdateDeferred, protected);
          }
        }

        await tester.pumpWidget(shell());
        await tester.pumpAndSettle();
        expectVisualProtection(false);
        if (!desktop) {
          hasPlayback = true;
          await tester.pumpWidget(shell());
          expect(interaction.isInteracting, isTrue);
          expectVisualProtection(true);
          await tester.pump(const Duration(milliseconds: 40));
          expectVisualProtection(true);
          await tester.pumpAndSettle();
          await tester.pump(interaction.idleDelay);
          expectVisualProtection(false);
        }
        final progress = PlaybackPositionUiGate(
          session: PlaybackSessionSnapshot.fromRuntime(session),
          minUpdateInterval: Duration.zero,
        );
        addTearDown(progress.dispose);
        var progressNotifications = 0;
        progress.addListener(() => progressNotifications++);
        expanded = true;
        await tester.pumpWidget(shell());
        expect(interaction.isInteracting, isTrue);
        expectVisualProtection(true);
        var dataCommits = 0;
        interaction.scheduleCommit(
          key: 'dock_motion_data',
          commit: () => dataCommits++,
        );
        for (var value = 1; value <= 20; value++) {
          session.setOptimisticPosition(Duration(seconds: value));
        }
        expect(session.position, const Duration(seconds: 20));
        await tester.pump(const Duration(milliseconds: 80));
        expect(dataCommits, 0);
        expect(progressNotifications, 0);
        expanded = false;
        await tester.pumpWidget(shell());
        expect(interaction.isInteracting, isTrue);
        expectVisualProtection(true);
        for (var value = 21; value <= 40; value++) {
          session.setOptimisticPosition(Duration(seconds: value));
        }
        expect(session.position, const Duration(seconds: 40));
        await tester.pump(const Duration(milliseconds: 40));
        expect(progressNotifications, 0);
        await tester.pumpAndSettle();
        await tester.pump(interaction.idleDelay);
        expect(interaction.isInteracting, isFalse);
        expectVisualProtection(false);
        expect(dataCommits, 1);
        expect(progressNotifications, 1);
        expect(progress.value.position, const Duration(seconds: 40));
        expect(geometryReports, greaterThan(0));

        expanded = true;
        await tester.pumpWidget(shell());
        await tester.pump(const Duration(milliseconds: 40));
        visible = false;
        await tester.pumpWidget(shell());
        expect(interaction.isInteracting, isFalse);
        expectVisualProtection(false);
        visible = true;
        await tester.pumpWidget(shell());
        expect(interaction.isInteracting, isTrue);
        expectVisualProtection(true);
        reduced = true;
        await tester.pumpWidget(shell());
        expect(interaction.isInteracting, isFalse);
        expectVisualProtection(false);
        expanded = false;
        await tester.pumpWidget(shell());
        expect(interaction.isInteracting, isFalse);
        expectVisualProtection(false);

        reduced = false;
        if (!desktop) {
          hasPlayback = false;
          await tester.pumpWidget(shell());
          expect(interaction.isInteracting, isTrue);
          expectVisualProtection(true);
          await tester.pumpAndSettle();
          await tester.pump(interaction.idleDelay);
          expect(interaction.isInteracting, isFalse);
          expectVisualProtection(false);
          hasPlayback = true;
          await tester.pumpWidget(shell());
          expect(interaction.isInteracting, isTrue);
          expectVisualProtection(true);
        } else {
          expanded = true;
          await tester.pumpWidget(shell());
          expect(interaction.isInteracting, isTrue);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        expect(interaction.isInteracting, isFalse);
        expectVisualProtection(false);
        debugDefaultTargetPlatformOverride = null;
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final preparationDelayMs in [96, 640]) {
    testWidgets(
      'mobile dock prepares its first card before starting entrance ($preparationDelayMs ms)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final session = PlaybackSession(
          id: 'first-entrance',
          currentTrackPath: '/first-entrance.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 1,
          createdAt: DateTime(2026),
          state: const PlayerState(false, ProcessingState.idle),
        );
        addTearDown(session.shutdown);
        final geometryKey = GlobalKey();
        var hasPlayback = false;
        var navigationLayouts = 0;
        Widget shell() => fixture.build(
          Center(
            child: SizedBox(
              width: 400,
              height: kActiveSessionCarouselDockHeight,
              child: MobileDockCapsuleContent(
                overlaySessions: hasPlayback
                    ? [PlaybackSessionSnapshot.fromRuntime(session)]
                    : const [],
                isPlaybackExpanded: false,
                i18n: fixture.languageProvider,
                mobilePlaybackGeometryKey: geometryKey,
                onShowPlayback: () {},
                onShowDestinations: () {},
                onReportPlaybackCoverRect: () {},
                buildBottomBar:
                    (
                      _, {
                      required isPlaybackExpanded,
                      required appearance,
                      required expansion,
                      required rowProgress,
                      required availableWidth,
                      required onCurrentTap,
                    }) => LayoutBuilder(
                      builder: (context, constraints) {
                        navigationLayouts++;
                        return const SizedBox.expand();
                      },
                    ),
              ),
            ),
          ),
        );
        final playback = find.byKey(
          const ValueKey<String>('mobile_dock_playback'),
        );

        await tester.pumpWidget(shell());
        await tester.pumpAndSettle();
        hasPlayback = true;
        await tester.pumpWidget(shell());
        final initialRect = tester.getRect(playback);
        final dockRect = tester.getRect(find.byType(MobileDockCapsuleContent));
        expect(initialRect.right, closeTo(dockRect.left, 0.001));

        // The card's first layout and paint may miss several display frames.
        // Its initial offscreen preparation must not spend entrance duration.
        await tester.pump(Duration(milliseconds: preparationDelayMs));
        expect(tester.getRect(playback), initialRect);
        final preparedNavigationLayouts = navigationLayouts;
        for (var frame = 0; frame < 5; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(navigationLayouts, preparedNavigationLayouts);
        }
        final movingRect = tester.getRect(playback);
        expect(movingRect.left, greaterThan(initialRect.left));
        expect(
          movingRect.left,
          lessThan(initialRect.left + kActiveSessionCarouselDockHeight),
        );
        await tester.pump(const Duration(milliseconds: 280));
        expect(tester.getRect(playback).left, closeTo(dockRect.left, 0.001));
        await tester.pumpWidget(const SizedBox.shrink());
        expect(interaction.isVisualUpdateDeferred, isFalse);
        debugDefaultTargetPlatformOverride = null;
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final (platform, presentation) in [
    (TargetPlatform.android, ActiveSessionCarouselPresentation.embedded),
    (TargetPlatform.windows, ActiveSessionCarouselPresentation.embedded),
    (TargetPlatform.android, ActiveSessionCarouselPresentation.circularCover),
    (TargetPlatform.windows, ActiveSessionCarouselPresentation.circularCover),
  ]) {
    testWidgets(
      'round dock focuses new playback without horizontal paging ($platform, $presentation)',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final sessions = [
          for (final id in ['first', 'second'])
            PlaybackSession(
              id: id,
              currentTrackPath: '/$id.mp3',
              loopMode: SessionLoopMode.single,
              nonSingleLoopMode: SessionLoopMode.single,
              volume: 1,
              createdAt: DateTime(2026),
              state: const PlayerState(true, ProcessingState.ready),
            ),
        ];
        for (final session in sessions) {
          addTearDown(session.shutdown);
        }
        var dockWidth = kActiveSessionCarouselDockHeight;
        Widget dock(
          List<PlaybackSession> shown, {
          CoverImageResolution resolution = CoverImageResolution.balanced,
        }) => fixture.build(
          Center(
            child: SizedBox(
              width: dockWidth,
              height: kActiveSessionCarouselDockHeight,
              child: ActiveSessionCarousel(
                presentation: presentation,
                viewportFraction: 1,
                sessions: shown
                    .map(PlaybackSessionSnapshot.fromRuntime)
                    .toList(),
                onOpenSession: (_, _) {},
              ),
            ),
          ),
          overrides: [
            coverImageResolutionProvider.overrideWithValue(resolution),
          ],
        );

        for (final resolution in [
          CoverImageResolution.balanced,
          CoverImageResolution.original,
        ]) {
          await tester.pumpWidget(
            dock([sessions.first], resolution: resolution),
          );
          await tester.pumpAndSettle();
          final coverFinder = find.byType(AsyncLocalCoverImage);
          expect(coverFinder, findsOneWidget);
          final cover = tester.widget<AsyncLocalCoverImage>(coverFinder);
          final dimension =
              presentation == ActiveSessionCarouselPresentation.circularCover
              ? 56.0
              : 48.0;
          expect(
            cover.cacheWidth,
            coverThumbnailCacheWidth(
              logicalWidth: dimension,
              devicePixelRatio: MediaQuery.devicePixelRatioOf(
                tester.element(coverFinder),
              ),
              resolution: resolution,
            ),
          );
        }
        await tester.pumpWidget(dock([sessions.first]));
        await tester.pumpAndSettle();
        final controller = ProviderScope.containerOf(
          tester.element(find.byType(ActiveSessionCarousel)),
        ).read(playlistUiControllerProvider);
        controller.requestCarouselSnap('second');
        await tester.pumpWidget(dock(sessions));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(PageView), findsNothing);
        final card = find.byKey(
          const ValueKey<String>('active_session_card_second'),
        );
        expect(card, findsOneWidget);
        expect(
          tester.getCenter(card),
          tester.getCenter(find.byType(ActiveSessionCarousel)),
        );
        await tester.pumpAndSettle();

        // Playback activation can also arrive after the session list is rebuilt.
        controller.requestCarouselSnap('first');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final first = find.byKey(
          const ValueKey<String>('active_session_card_first'),
        );
        expect(first, findsOneWidget);
        expect(
          tester.getCenter(first),
          tester.getCenter(find.byType(ActiveSessionCarousel)),
        );

        if (presentation == ActiveSessionCarouselPresentation.embedded) {
          // Expanding restores the same selection and enables animated paging.
          dockWidth = 320;
          await tester.pumpWidget(dock(sessions));
          await tester.pump();
          expect(find.byType(PageView), findsOneWidget);
          expect(
            tester
                .widgetList<AsyncLocalCoverImage>(
                  find.byType(AsyncLocalCoverImage),
                )
                .every((cover) => cover.deferLoadDuringInteraction),
            isTrue,
          );
          expect(
            tester.getCenter(first),
            tester.getCenter(find.byType(ActiveSessionCarousel)),
          );
          final gesture = await tester.startGesture(
            tester.getCenter(find.byType(PageView)),
          );
          await gesture.moveBy(const Offset(-90, 0));
          await tester.pump(const Duration(milliseconds: 40));
          expect(interaction.isInteracting, isTrue);
          final displayedValues = <int>[];
          for (final value in [1, 2]) {
            interaction.scheduleCommit(
              key: 'carousel_gesture_data',
              commit: () => displayedValues.add(value),
            );
          }
          await tester.pump(const Duration(milliseconds: 40));
          expect(displayedValues, isEmpty);
          await gesture.up();
          await tester.pumpAndSettle();
          await tester.pump(
            tester
                .widget<ScrollActivityGate>(find.byType(ScrollActivityGate))
                .idleDelay,
          );
          await tester.pump(interaction.idleDelay);
          expect(displayedValues, [2]);
          expect(interaction.isInteracting, isFalse);

          controller.requestCarouselSnap('first');
          await tester.pumpAndSettle();
          await tester.pump(interaction.idleDelay);
          controller.requestCarouselSnap('second');
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          final page = tester
              .widget<PageView>(find.byType(PageView))
              .controller!
              .page!;
          expect((page - page.roundToDouble()).abs(), greaterThan(0.0001));
          expect(interaction.isInteracting, isTrue);

          // Collapsing during paging removes the moving viewport immediately.
          dockWidth = kActiveSessionCarouselDockHeight;
          await tester.pumpWidget(dock(sessions));
          await tester.pump();
          expect(find.byType(PageView), findsNothing);
          expect(interaction.isInteracting, isFalse);
          expect(card, findsOneWidget);
          expect(
            tester.getCenter(card),
            tester.getCenter(find.byType(ActiveSessionCarousel)),
          );

          dockWidth = 320;
          await tester.pumpWidget(dock(sessions));
          await tester.pump();
          expect(
            tester.widget<PageView>(find.byType(PageView)).controller!.page,
            page.roundToDouble(),
          );
          controller.requestCarouselSnap('first');
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          expect(interaction.isInteracting, isTrue);
          displayedValues.clear();
          for (final value in [3, 4]) {
            interaction.scheduleCommit(
              key: 'carousel_programmatic_data',
              commit: () => displayedValues.add(value),
            );
          }
          await tester.pump();
          expect(displayedValues, isEmpty);
          await tester.pumpAndSettle();
          await tester.pump(
            tester
                .widget<ScrollActivityGate>(find.byType(ScrollActivityGate))
                .idleDelay,
          );
          await tester.pump(interaction.idleDelay);
          expect(displayedValues, [4]);
          expect(interaction.isInteracting, isFalse);
          dockWidth = kActiveSessionCarouselDockHeight;
          await tester.pumpWidget(dock(sessions));
        }

        // Removing the focused round card selects its neighbor in place.
        await tester.pumpWidget(dock([sessions.last]));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(card, findsOneWidget);
        expect(
          tester.getCenter(card),
          tester.getCenter(find.byType(ActiveSessionCarousel)),
        );
        debugDefaultTargetPlatformOverride = null;
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'mobile dock play button does not jump when toggling two-row layout',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final session = PlaybackSession(
        id: 'row-toggle-play-button',
        currentTrackPath: '/row-toggle.mp3',
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 1,
        createdAt: DateTime(2026),
        state: const PlayerState(false, ProcessingState.ready),
      );
      addTearDown(session.shutdown);
      final geometryKey = GlobalKey();
      var expanded = false;
      var raised = false;
      Widget shell() => fixture.build(
        Center(
          child: SizedBox(
            width: 374,
            height: 200,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: MobileDockCapsuleContent(
                overlaySessions: [PlaybackSessionSnapshot.fromRuntime(session)],
                isPlaybackExpanded: expanded,
                isPlaybackRaised: raised,
                i18n: fixture.languageProvider,
                mobilePlaybackGeometryKey: geometryKey,
                onShowPlayback: () {},
                onShowDestinations: () {},
                onReportPlaybackCoverRect: () {},
                buildBottomBar:
                    (
                      _, {
                      required isPlaybackExpanded,
                      required appearance,
                      required expansion,
                      required rowProgress,
                      required availableWidth,
                      required onCurrentTap,
                    }) => const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );

      final surface = find.byKey(
        const ValueKey<String>('mobile_bottom_capsule_surface'),
      );
      final playback = find.byKey(
        const ValueKey<String>('mobile_dock_playback'),
      );
      final playButton = find.descendant(
        of: playback,
        matching: find.byType(IconButton),
      );

      // Collapsed -> raised: play button lands at the final right edge in one
      // step rather than sitting at the inline width and jumping on completion.
      await tester.pumpWidget(shell());
      await tester.pumpAndSettle();
      final surfaceRight = tester.getRect(surface).right;

      raised = true;
      await tester.pumpWidget(shell());
      for (var frame = 0; frame < 30; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          tester.getRect(playButton).right,
          closeTo(surfaceRight - 6, 0.01),
          reason: 'collapsed->raised frame=$frame',
        );
      }
      await tester.pumpAndSettle();
      expect(tester.getRect(playButton).right, closeTo(surfaceRight - 6, 0.01));

      // Inline-expanded <-> raised: play button stays glued to the card's right
      // edge throughout the motion without clipping or snapping at the end.
      expanded = true;
      raised = false;
      await tester.pumpWidget(shell());
      await tester.pumpAndSettle();
      for (final nextRaised in [true, false]) {
        raised = nextRaised;
        await tester.pumpWidget(shell());
        for (var frame = 0; frame < 30; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          final cardRight = tester.getRect(playback).right;
          expect(
            tester.getRect(playButton).right,
            closeTo(cardRight - 6, 0.01),
            reason: 'inline<->raised($nextRaised) frame=$frame',
          );
        }
        await tester.pumpAndSettle();
        expect(
          tester.getRect(playButton).right,
          closeTo(tester.getRect(playback).right - 6, 0.01),
        );
      }
      expect(tester.takeException(), isNull);
    },
    variant: kAndroidPlatform,
  );
}
