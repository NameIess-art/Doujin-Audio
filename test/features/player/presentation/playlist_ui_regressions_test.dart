import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'dart:async';
import 'dart:io';

import 'package:doujin_audio/app/presentation/app_orientation_controller.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/state/subtitle_settings_provider.dart';
import 'package:doujin_audio/core/errors/native_result.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/platform/video_display_platform_gateway.dart';
import 'package:doujin_audio/core/ui/app_design_tokens.dart';
import 'package:doujin_audio/core/ui/app_styles.dart' show AppPageHeaderMetrics;
import 'package:doujin_audio/core/ui/undoable_removal_service.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart';
import 'package:doujin_audio/core/widgets/app_entry_ink_well.dart';
import 'package:doujin_audio/core/widgets/app_glass_surface.dart';
import 'package:doujin_audio/core/widgets/app_search_page.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/native_playback_repository.dart';
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/domain/audio_effects.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/presentation/bedtime_canvas_page.dart';
import 'package:doujin_audio/features/player/presentation/playback_position_ui_gate.dart';
import 'package:doujin_audio/features/player/presentation/playlist_view_models.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_audio_features.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_batch_controller.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_list_view.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_progress_widgets.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_shared_helpers.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_subtitle_panel.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_time_segments.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_transport_controls.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_video_widgets.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_page.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_route.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_scaffold.dart';
import 'package:doujin_audio/features/player/presentation/session_video_surface.dart';
import 'package:doujin_audio/features/settings/application/settings_command_controller.dart';
import 'package:doujin_audio/features/player/presentation/timer_tab.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/app_runtime_test_fixture.dart';

AppRuntimeWidgetTestFixture _fixture([NativePlaybackRepository? repository]) {
  final fixture = AppRuntimeWidgetTestFixture(providedNativePlaybackRepository: repository);
  addTearDown(fixture.dispose);
  return fixture;
}

AppOrientationController _videoOrientation() => AppOrientationController(
  setPreferredOrientations: (_) async {},
  setSystemUiMode: (_) async {},
);

MusicTrack _musicTrack(String name, String path, {String album = 'Music'}) =>
    testMusicTrack(name: name, path: path, groupKey: '/music', groupTitle: album);

void main() {
  AppRuntimeTestFixture.initialize(inMemoryDatabase: true);

  setUp(() {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
  });

  final searchPanel = find.byKey(const ValueKey('subtitle_search_panel'));
  final searchField = find.byKey(const ValueKey('app_search_field'));

  Future<void> openSearch(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byType(TimelineSubtitleView),
        matching: find.byIcon(Icons.search_rounded),
      ),
    );
    await tester.pumpAndSettle();
    expect(searchPanel, findsOneWidget);
  }

  SubtitleCue cue(int index, String text, [String? original]) => SubtitleCue(
    start: Duration(seconds: index),
    end: Duration(seconds: index + 1),
    text: text,
    originalText: original,
  );

  testWidgets(
    'subtitle search narrows both languages and refreshes on replacement',
    (tester) async {
      final seeks = <Duration>[];
      final cues = ValueNotifier([
        cue(0, 'Bee'),
        cue(1, 'Cat'),
        cue(2, 'Dog', 'BEAR'),
      ]);
      addTearDown(cues.dispose);
      await tester.pumpWidget(
        _fixture().build(
          ValueListenableBuilder<List<SubtitleCue>>(
            valueListenable: cues,
            builder: (_, value, _) => TimelineSubtitleView(
              cues: value,
              onSeek: (position) async => seeks.add(position),
            ),
          ),
        ),
      );
      await openSearch(tester);
      final results = find.descendant(
        of: searchPanel,
        matching: find.byType(ListTile),
      );
      await tester.enterText(searchField, 'Be');
      await tester.pump();
      expect(results, findsNWidgets(2));
      await tester.enterText(searchField, ' beA ');
      await tester.pump();
      expect(results, findsOneWidget);
      expect(
        find.descendant(
          of: results,
          matching: find.text('BEAR', findRichText: true),
        ),
        findsOneWidget,
      );
      cues.value = [cue(8, 'Beach')];
      await tester.pump();
      expect(results, findsOneWidget);
      expect(
        find.descendant(
          of: results,
          matching: find.text('Beach', findRichText: true),
        ),
        findsOneWidget,
      );
      await tester.tap(results);
      await tester.pumpAndSettle();
      expect(seeks, [const Duration(seconds: 8)]);
      expect(searchPanel, findsNothing);
    },
  );

  testWidgets(
    'long subtitle search debounces and cancels on clear and replacement',
    (tester) async {
      final cues = ValueNotifier(List.generate(1000, (i) => cue(i, 'Line $i')));
      addTearDown(cues.dispose);
      await tester.pumpWidget(
        _fixture().build(
          ValueListenableBuilder<List<SubtitleCue>>(
            valueListenable: cues,
            builder: (_, value, _) =>
                TimelineSubtitleView(cues: value, onSeek: (_) async {}),
          ),
        ),
      );
      await openSearch(tester);
      String? count() => tester
          .widget<Text>(
            find.byKey(const ValueKey('subtitle_search_match_count')),
          )
          .data;
      await tester.enterText(searchField, 'Line 9');
      await tester.pump(const Duration(milliseconds: 80));
      expect(count(), '1000');
      await tester.enterText(searchField, 'Line 99');
      await tester.pump(const Duration(milliseconds: 100));
      expect(count(), '1000');
      await tester.pump(const Duration(milliseconds: 60));
      expect(count(), '11');
      await tester.enterText(searchField, 'Line 999');
      await tester.enterText(searchField, '');
      await tester.pump();
      expect(count(), '1000');
      await tester.pump(const Duration(milliseconds: 200));
      expect(count(), '1000');
      await tester.enterText(searchField, 'new');
      cues.value = [cue(3, 'new')];
      await tester.pump();
      expect(count(), '1');
      await tester.enterText(searchField, 'other');
      await tester.pump(const Duration(milliseconds: 200));
      expect(count(), '0');
    },
  );

  testWidgets(
    'covered timeline stays still until search returns to the latest cue',
    (tester) async {
      final index = ValueNotifier(4);
      addTearDown(index.dispose);
      await tester.pumpWidget(
        _fixture().build(
          TimelineSubtitleView(
            cues: List.generate(300, (i) => cue(i, 'Line $i')),
            playbackSubtitleIndexListenable: index,
            onSeek: (_) async {},
          ),
        ),
      );
      await openSearch(tester);
      final dynamic state = tester.state(find.byType(TimelineSubtitleView));
      final position = tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byKey(const ValueKey('subtitle_timeline_list')),
              matching: find.byType(Scrollable),
            ),
          )
          .position;
      final offset = position.pixels;
      final measured = state.debugMeasuredCueCount;
      for (final next in [8, 100, 245]) {
        index.value = next;
        await tester.pumpAndSettle();
        expect(state.debugFocusedIndex, 4);
        expect(state.debugMeasuredCueCount, measured);
        expect(position.pixels, offset);
      }
      await tester.tap(
        find.byKey(const ValueKey('subtitle_search_close_button')),
      );
      await tester.pumpAndSettle();
      expect(state.debugFocusedIndex, 245);
      expect(
        tester
            .getCenter(find.byKey(const ValueKey('subtitle_timeline_cue_245')))
            .dy,
        closeTo(
          tester
              .getCenter(
                find.byKey(const ValueKey('subtitle_timeline_viewport')),
              )
              .dy,
          1,
        ),
      );
    },
    variant: kBothPlatforms,
  );

  for (final customRoute in [true, false]) {
    testWidgets(
      'Back and Escape dismiss search before detail (custom route $customRoute)',
      (tester) async {
        final fixture = _fixture();
        final track = _musicTrack('Track', '/music/track.mp3');
        fixture.library.addTracks([track], persist: false);
        final session = fixture.playback.createTrackSession(track)
          ..loadedPath = track.path;
        addTearDown(session.shutdown);
        fixture.playback.publishSessionState(session.id);
        final subtitles = PlaybackSubtitleService(
          trackResolver: fixture.library.trackByPath,
          subtitleLoader: (_, _) async => SubtitleTrack(
            sourcePath: '/music/track.srt',
            cues: [cue(0, 'First')],
          ),
        );
        addTearDown(subtitles.dispose);
        await tester.runAsync(() => subtitles.load(track.path));
        await tester.pumpWidget(
          fixture.build(const Text('home'), subtitleService: subtitles),
        );
        final navigator = Navigator.of(tester.element(find.text('home')));
        final route = customRoute
            ? buildSessionDetailRoute(sessionId: session.id)
            : MaterialPageRoute<void>(
                builder: (_) => SessionDetailPage(sessionId: session.id),
              );
        unawaited(navigator.push(route));
        await tester.pumpAndSettle();
        await openSearch(tester);
        final segments = tester
            .widget<SessionDetailScaffold>(find.byType(SessionDetailScaffold))
            .segmentPanelExpandedNotifier;
        segments.value = true;
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        if (defaultTargetPlatform == TargetPlatform.windows) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          await tester.binding.handlePopRoute();
        }
        await tester.pumpAndSettle();
        expect(searchPanel, findsNothing);
        expect(route.isCurrent, isTrue);
        expect(find.byType(SessionDetailPage), findsOneWidget);
        expect(route.willHandlePopInternally, isFalse);
        expect(segments.value, isTrue);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(segments.value, isFalse);
        expect(route.isCurrent, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'portrait subtitle search panel matches console panel horizontal bounds',
    (tester) async {
      setTestViewport(tester, const Size(390, 844));
      final fixture = _fixture();
      final track = _musicTrack('Track', '/music/track.mp3');
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(track)
        ..loadedPath = track.path;
      addTearDown(session.shutdown);
      fixture.playback.publishSessionState(session.id);
      final subtitles = PlaybackSubtitleService(
        trackResolver: fixture.library.trackByPath,
        subtitleLoader: (_, _) async => SubtitleTrack(
          sourcePath: '/music/track.srt',
          cues: [cue(0, 'First'), cue(1, 'Second')],
        ),
      );
      addTearDown(subtitles.dispose);
      await tester.runAsync(() => subtitles.load(track.path));
      await tester.pumpWidget(
        fixture.build(
          SessionDetailPage(sessionId: session.id),
          subtitleService: subtitles,
        ),
      );
      await tester.pumpAndSettle();

      await openSearch(tester);
      final searchRect = tester.getRect(searchPanel);
      await tester.tap(
        find.byKey(const ValueKey('subtitle_search_close_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.tune_rounded));
      await tester.pumpAndSettle();

      final consoleRect = tester.getRect(find.byType(TimeSegmentPanel));
      expect(searchRect.left, closeTo(consoleRect.left, 0.01));
      expect(searchRect.right, closeTo(consoleRect.right, 0.01));
      expect(searchRect.width, closeTo(consoleRect.width, 0.01));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'bilingual timeline shows the original once above the translation',
    (tester) async {
      const source = '一行目\n二行目';
      const translation = '第一行\n第二行';
      await tester.pumpWidget(
        _fixture().build(
          TimelineSubtitleView(
            cues: const [
              SubtitleCue(
                start: Duration.zero,
                end: Duration(seconds: 4),
                text: '$source\n$translation',
                originalText: source,
              ),
            ],
            onSeek: (_) async {},
          ),
        ),
      );
      await tester.pump();
      final primary = find.byKey(const ValueKey('subtitle_timeline_text_0'));
      expect(tester.widget<Text>(primary).data, translation);
      expect(find.text(source), findsOneWidget);
      expect(
        tester.getBottomLeft(find.text(source)).dy,
        lessThan(tester.getTopLeft(primary).dy),
      );
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'subtitle tools float over the full viewport and search reveals hidden matches',
    (tester) async {
      final fixture = _fixture();
      for (final height in [120.0, 240.0]) {
        await tester.pumpWidget(
          fixture.build(
            Center(
              child: SizedBox(
                width: 320,
                height: height,
                child: TimelineSubtitleView(
                  displayMode: SubtitleDisplayMode.translationOnly,
                  cues: const [
                    SubtitleCue(
                      start: Duration.zero,
                      end: Duration(seconds: 4),
                      text: '译文',
                      originalText: 'Original line',
                    ),
                  ],
                  onRepeat: (_) {},
                  onSeek: (_) async {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final viewport = tester.getRect(
          find.byKey(const ValueKey('subtitle_timeline_viewport')),
        );
        expect(viewport, tester.getRect(find.byType(TimelineSubtitleView)));
        const size = AppPageHeaderMetrics.buttonSize;
        expect(
          tester.getSize(find.byType(HeaderActionPill)),
          const Size(size * 2, size),
        );
        for (final icon in [Icons.search_rounded, Icons.repeat_one_rounded]) {
          final button = find.widgetWithIcon(IconButton, icon);
          final rect = tester.getRect(button);
          expect(rect.size, const Size.square(size));
          expect(viewport.contains(rect.center), isTrue);
          expect(rect.center.dx, greaterThan(viewport.center.dx));
          expect(rect.center.dy, lessThan(viewport.center.dy));
        }
      }
      await tester.tap(find.byIcon(Icons.search_rounded));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'original');
      await tester.pump();
      expect(find.text('Original line', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  group('TimelineSubtitleView empty cues (#48)', () {
    testWidgets(
      'mounts with empty cues and transitions non-empty -> empty -> non-empty cleanly',
      (tester) async {
        final fixture = _fixture();

        await tester.pumpWidget(
          fixture.build(
            TimelineSubtitleView(
              cues: const <SubtitleCue>[],
              onSeek: (_) async {},
            ),
          ),
        );
        expect(find.byKey(const ValueKey('subtitle_empty')), findsOneWidget);

        final populated = [
          const SubtitleCue(start: Duration(seconds: 1), end: Duration(seconds: 3), text: 'Line 1'),
          const SubtitleCue(start: Duration(seconds: 4), end: Duration(seconds: 6), text: 'Line 2'),
        ];
        await tester.pumpWidget(
          fixture.build(
            TimelineSubtitleView(
              cues: populated,
              playbackSubtitleIndex: 1,
              onSeek: (_) async {},
            ),
          ),
        );
        await tester.pump();
        expect(find.byKey(const ValueKey('subtitle_timeline_text_1')), findsOneWidget);

        await tester.pumpWidget(
          fixture.build(
            TimelineSubtitleView(
              cues: const <SubtitleCue>[],
              playbackSubtitleIndex: 1,
              onSeek: (_) async {},
            ),
          ),
        );
        await tester.pump();
        expect(find.byKey(const ValueKey('subtitle_empty')), findsOneWidget);
      },
    );
  });

  group('SessionSubtitlePanel unordered cues (#22)', () {
    testWidgets('displays and highlights out-of-order ASS cues in time order', (
      tester,
    ) async {
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('subtitle_panel_'),
      );
      addTearDown(() async {
        if (tempDir != null && await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final audioFile = File('${tempDir!.path}/sample.mp3');
      final assFile = File('${tempDir.path}/sample.ass');
      await tester.runAsync(() async {
        await audioFile.writeAsBytes(const <int>[0]);
        await assFile.writeAsString('''
[Script Info]
ScriptType: v4.00+

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:30.00,0:00:35.00,Title,,0,0,0,,Late sign
Dialogue: 0,0:00:02.00,0:00:05.00,Default,,0,0,0,,Early line
Dialogue: 0,0:00:10.00,0:00:14.00,Default,,0,0,0,,Middle line
''');
      });

      final fixture = _fixture();
      final track = testMusicTrack(
        name: 'Sample',
        path: audioFile.path,
        groupKey: tempDir.path,
        groupTitle: 'Folder',
      );
      fixture.library.addTracks([track], persist: false);
      final subtitleService = PlaybackSubtitleService(trackResolver: fixture.library.trackByPath);
      addTearDown(subtitleService.dispose);
      final session = fixture.playback.createTrackSession(track)
        ..lastKnownPosition = const Duration(seconds: 12);
      addTearDown(session.shutdown);
      fixture.playbackService.syncSlice(
        activeSessions: [session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );

      await tester.runAsync(() => subtitleService.load(audioFile.path));
      await tester.pumpWidget(
        fixture.build(
          SizedBox(
            width: 360,
            height: 260,
            child: SessionSubtitlePanel(session: fixture.playback.sessionSnapshotById(session.id)!),
          ),
          subtitleService: subtitleService,
        ),
      );
      await tester.pumpAndSettle();

      final timeline = tester.widget<TimelineSubtitleView>(find.byType(TimelineSubtitleView));
      expect(timeline.cues.map((cue) => cue.text).toList(), [
        'Early line',
        'Middle line',
        'Late sign',
      ]);
      expect(timeline.playbackSubtitleIndexListenable!.value, 1);
    });
  });

  group('SessionVideoFullscreenPage reactivity (#45)', () {
    testWidgets(
      'rebuilds when loadedPath, loopMode, and currentTrackPath change',
      (tester) async {
        final fixture = _fixture();

        final firstVideo = testMusicTrack(
          name: 'Video 1',
          path: '/videos-a/v1.mp4',
          groupKey: '/videos-a',
          groupTitle: 'Videos A',
        ).copyWith(isVideo: true);
        final secondVideo = testMusicTrack(
          name: 'Video 2',
          path: '/videos-b/v2.mp4',
          groupKey: '/videos-b',
          groupTitle: 'Videos B',
        ).copyWith(isVideo: true);
        fixture.library.addTracks([firstVideo, secondVideo], persist: false);

        final session = fixture.playback.createTrackSession(firstVideo)
          ..loopMode = SessionLoopMode.single
          ..loadedPath = null;
        addTearDown(session.shutdown);
        fixture.playback.publishSessionState(session.id);

        final orientation = _videoOrientation();
        final lease = await orientation.enterVideoFullscreen();
        addTearDown(lease.release);

        await tester.pumpWidget(
          fixture.build(
            SessionVideoFullscreenPage(
              sessionId: session.id,
              trackPath: firstVideo.path,
              fullscreenLease: lease,
            ),
          ),
        );
        await tester.pump();

        // Initially not loaded -> no NativeSessionVideoSurface.
        expect(find.byType(NativeSessionVideoSurface), findsNothing);

        // Once loadedPath matches firstVideo -> NativeSessionVideoSurface mounts.
        session.loadedPath = firstVideo.path;
        fixture.playback.publishSessionState(session.id);
        await tester.pump();
        expect(find.byType(NativeSessionVideoSurface), findsOneWidget);

        // Switching track path (without custom queue) updates readiness cleanly.
        session.currentTrackPath = secondVideo.path;
        fixture.playback.publishSessionState(session.id);
        await tester.pump();
        expect(find.byType(NativeSessionVideoSurface), findsNothing);

        // Switching loadedPath to secondVideo brings surface back.
        session.loadedPath = secondVideo.path;
        fixture.playback.publishSessionState(session.id);
        await tester.pump();
        expect(find.byType(NativeSessionVideoSurface), findsOneWidget);

        // Changing loopMode updates adjacent track button availability.
        final nextFinder = find.byIcon(Icons.skip_next_rounded);
        expect(nextFinder, findsOneWidget);
        final beforeButton = tester.widget<IconButton>(
          find.ancestor(of: nextFinder, matching: find.byType(IconButton)),
        );
        session.loopMode = SessionLoopMode.folderSequential;
        fixture.playback.publishSessionState(session.id);
        await tester.pump();
        final afterButton = tester.widget<IconButton>(
          find.ancestor(of: nextFinder, matching: find.byType(IconButton)),
        );
        expect(beforeButton.onPressed, isNotNull);
        expect(afterButton.onPressed, isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));
      },
      variant: kWindowsPlatform,
    );
  });

  group('VolumeBalancePage narrow sound-field pad (#70)', () {
    testWidgets(
      'large text keeps the sound-field pad usable without overflow',
      (tester) async {
        final fixture = _fixture();
        final track = _musicTrack('Balance', '/music/balance.mp3');
        fixture.library.addTracks([track], persist: false);
        final session = fixture.playback.createTrackSession(track);
        addTearDown(session.shutdown);
        fixture.playback.publishSessionState(session.id);

        await tester.pumpWidget(
          fixture.build(
            Center(
              child: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(4.6)),
                child: SizedBox(
                  width: 320,
                  height: 200,
                  child: VolumeBalancePage(
                    session: fixture.playback.sessionSnapshotById(session.id)!,
                    playback: fixture.playback,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final pad = find.byKey(const ValueKey('sound_field_pad'));
        expect(pad, findsOneWidget);
        final padSize = tester.getSize(pad);
        expect(padSize.height, greaterThan(24));
        await tester.ensureVisible(pad);
        await tester.pumpAndSettle();

        final center = tester.getCenter(pad);
        final gesture = await tester.startGesture(center);
        await tester.pump();
        await gesture.moveBy(const Offset(5, -5));
        await tester.pump();
        await gesture.up();
        await tester.pump();

        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Workstream B UX interaction regressions', () {
    testWidgets(
      'P0-6: SessionProgressBar cancels drag state on track switch / unknown duration',
      (tester) async {
        final fixture = _fixture();
        final track1 = _musicTrack('Track 1', '/music/t1.mp3', album: 'Album');
        final track2 = _musicTrack('Track 2', '/music/t2.mp3', album: 'Album');
        fixture.library.addTracks([track1, track2], persist: false);
        final session = fixture.playback.createTrackSession(track1)
          ..setOptimisticDuration(const Duration(seconds: 100));
        addTearDown(session.shutdown);
        session.applyNativeProgress(
          NativePlaybackProgressUpdate(
            sessionId: session.id,
            position: const Duration(seconds: 40),
            duration: const Duration(seconds: 100),
            bufferedPosition: const Duration(seconds: 60),
            nativeElapsedRealtimeMs: 40000,
          ),
        );

        Future<void> pumpBar() => tester.pumpWidget(
          fixture.build(
            Center(
              child: SizedBox(
                width: 360,
                child: SessionProgressBar(
                  session: PlaybackSessionSnapshot.fromRuntime(session),
                  playback: fixture.playback,
                ),
              ),
            ),
          ),
        );

        await pumpBar();
        await tester.pumpAndSettle();

        final sliderRect = tester.getRect(find.byType(Slider));
        expect(sliderRect.height, greaterThanOrEqualTo(kMinInteractiveDimension));
        final gesture = await tester.startGesture(Offset(sliderRect.center.dx, sliderRect.top + 5));
        await gesture.moveBy(const Offset(30, 0));
        await tester.pump();
        expect(SessionProgressBar.isInteracting, isTrue);

        // Track changes mid-drag with unknown duration -> drag must reset cleanly.
        session
          ..currentTrackPath = track2.path
          ..setOptimisticDuration(null);
        await pumpBar();
        await tester.pump();
        expect(SessionProgressBar.isInteracting, isFalse);

        await gesture.up();
        await tester.pump();
        expect(SessionProgressBar.isInteracting, isFalse);
      },
      variant: kAndroidPlatform,
    );

    testWidgets(
      'P0-7: SessionSubtitlePanel shows playback error even when subtitles are disabled and tappable enable when hidden',
      (tester) async {
        final fixture = _fixture();
        final remoteTrack = testMusicTrack(
          name: 'Remote Track',
          path: 'https://asmr.example/audio.mp3',
          groupKey: 'rj:123',
          groupTitle: 'RJ123',
        ).copyWith(remoteMetadataKind: MusicTrack.remoteMetadataKindAsmrOne);
        fixture.library.addTracks([remoteTrack], persist: false);
        final session = fixture.playback.createTrackSession(remoteTrack);
        addTearDown(session.shutdown);
        session.applyNativeSnapshot(
          NativePlaybackSnapshot(
            sessionId: session.id,
            path: remoteTrack.path,
            playing: false,
            playWhenReady: false,
            processingState: 'idle',
            position: Duration.zero,
            bufferedPosition: Duration.zero,
            volume: 1.0,
            boostGain: 1.0,
            channelSwapEnabled: false,
            error: 'network timeout',
          ),
        );
        fixture.playback.publishSessionState(session.id);

        await tester.pumpWidget(
          fixture.build(
            SizedBox(
              width: 360,
              height: 200,
              child: SessionSubtitlePanel(
                session: fixture.playback.sessionSnapshotById(session.id)!,
                subtitleEnabled: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('subtitle_error')), findsOneWidget);
        expect(
          find.text(fixture.languageProvider.tr('asmr_playback_network_failed_retry')),
          findsOneWidget,
        );

        // Clearing error shows tappable hidden-subtitle prompt that re-enables subtitles.
        session.applyNativeSnapshot(
          NativePlaybackSnapshot(
            sessionId: session.id,
            path: remoteTrack.path,
            playing: false,
            playWhenReady: false,
            processingState: 'ready',
            position: Duration.zero,
            bufferedPosition: Duration.zero,
            volume: 1.0,
            boostGain: 1.0,
            channelSwapEnabled: false,
          ),
        );
        fixture.playback.publishSessionState(session.id);
        final container = ProviderScope.containerOf(
          tester.element(find.byType(SessionSubtitlePanel)),
        );
        container.read(subtitleSettingsProvider.notifier).toggleShowSubtitles(session.id);
        expect(container.read(subtitleSettingsProvider).isShowEnabled(session.id), isFalse);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('subtitle_hidden')), findsOneWidget);
        expect(find.text(fixture.languageProvider.tr('subtitle_hidden_for_track')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('subtitle_hidden')));
        await tester.pump();
        expect(container.read(subtitleSettingsProvider).isShowEnabled(session.id), isTrue);
      },
    );

    testWidgets(
      'P0-7/P0-8/P1-11: SessionVideoFullscreenPage shows floating error feedback, center horizontal seek, hover-pinned controls, and subtitles',
      (tester) async {
        final fixture = _fixture();

        final video = testMusicTrack(
          name: 'Video',
          path: '/videos/demo.mp4',
          groupKey: '/videos',
          groupTitle: 'Videos',
        ).copyWith(isVideo: true);
        fixture.library.addTracks([video], persist: false);
        final subtitleService = PlaybackSubtitleService(
          trackResolver: fixture.library.trackByPath,
          subtitleLoader: (_, _) async => SubtitleTrack(
            sourcePath: '/videos/demo.srt',
            cues: const [
              SubtitleCue(
                start: Duration(seconds: 5),
                end: Duration(seconds: 25),
                text: 'Fullscreen subtitle line',
              ),
            ],
          ),
        );
        addTearDown(subtitleService.dispose);
        await tester.runAsync(() => subtitleService.load(video.path));

        final session = fixture.playback.createTrackSession(video)
          ..loadedPath = video.path
          ..setOptimisticDuration(const Duration(seconds: 120))
          ..lastKnownPosition = const Duration(seconds: 10);
        addTearDown(session.shutdown);
        session.applyNativeProgress(
          NativePlaybackProgressUpdate(
            sessionId: session.id,
            position: const Duration(seconds: 10),
            duration: const Duration(seconds: 120),
            bufferedPosition: const Duration(seconds: 60),
            nativeElapsedRealtimeMs: 10000,
          ),
        );
        fixture.playback.publishSessionState(session.id);

        final orientation = _videoOrientation();
        final lease = await orientation.enterVideoFullscreen();
        addTearDown(lease.release);

        await tester.pumpWidget(
          fixture.build(
            SessionVideoFullscreenPage(
              sessionId: session.id,
              trackPath: video.path,
              fullscreenLease: lease,
            ),
            subtitleService: subtitleService,
          ),
        );
        await tester.pumpAndSettle();

        // Synchronized subtitle overlay renders in fullscreen.
        expect(find.byKey(const ValueKey('fullscreen_video_subtitle_overlay')), findsOneWidget);
        expect(find.text('Fullscreen subtitle line'), findsOneWidget);

        // Hovering over bottom control bar keeps controls visible beyond 3s timeout.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(
          tester.getCenter(find.byKey(const ValueKey('fullscreen_video_control_bar'))),
        );
        await tester.pump(const Duration(seconds: 4));
        expect(
          tester
              .widget<AnimatedOpacity>(find.byKey(const ValueKey('fullscreen_video_controls')))
              .opacity,
          1.0,
        );

        // Center 50% horizontal swipe triggers seek.
        final gestureSurface = find.byKey(const ValueKey('fullscreen_video_gesture_surface'));
        await tester.dragFrom(tester.getCenter(gestureSurface), const Offset(120, 0));
        await tester.pump();
        expect(session.position, greaterThan(const Duration(seconds: 10)));

        // Playback error uses title-bar floating feedback with a retry action.
        session.applyNativeSnapshot(
          NativePlaybackSnapshot(
            sessionId: session.id,
            path: video.path,
            playing: false,
            playWhenReady: false,
            processingState: 'idle',
            position: session.position,
            bufferedPosition: const Duration(seconds: 60),
            duration: const Duration(seconds: 120),
            volume: 1.0,
            boostGain: 1.0,
            channelSwapEnabled: false,
            error: 'decoder error',
          ),
        );
        fixture.playback.publishSessionState(session.id);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(AppFeedbackSurface), findsOneWidget);
        expect(find.byKey(const ValueKey('fullscreen_video_error_banner')), findsNothing);
        expect(find.text(fixture.languageProvider.tr('retry')), findsOneWidget);
        expect(tester.getTopLeft(find.byType(AppFeedbackSurface)).dy, lessThan(100));

        // Keyboard shortcut F exits fullscreen cleanly.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyF);
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));
      },
      variant: kWindowsPlatform,
    );

    testWidgets(
      'fullscreen gestures accumulate double-tap skips, support drag & long-press, and show pure circular icon feedback without text on Android',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final videoDisplay = _FakeVideoDisplayGateway();
        final repo = _AcceptingPlaybackRepository();
        final fixture = _fixture(repo);

        final video = testMusicTrack(
          name: 'Video',
          path: '/videos/gestures_android.mp4',
          groupKey: '/videos',
          groupTitle: 'Videos',
        ).copyWith(isVideo: true);
        fixture.library.addTracks([video], persist: false);
        final session = fixture.playback.createTrackSession(video)
          ..loadedPath = video.path
          ..setOptimisticDuration(const Duration(seconds: 120))
          ..lastKnownPosition = const Duration(seconds: 30);
        addTearDown(session.shutdown);
        session.applyNativeProgress(
          NativePlaybackProgressUpdate(
            sessionId: session.id,
            position: const Duration(seconds: 30),
            duration: const Duration(seconds: 120),
            bufferedPosition: const Duration(seconds: 60),
            nativeElapsedRealtimeMs: 10000,
          ),
        );
        fixture.playback.publishSessionState(session.id);

        final orientation = AppOrientationController(
          setPreferredOrientations: (_) async {},
          setSystemUiMode: (_) async {},
          videoDisplay: videoDisplay,
        );
        final lease = await orientation.enterVideoFullscreen();
        addTearDown(lease.release);

        await tester.pumpWidget(
          fixture.build(
            SessionVideoFullscreenPage(
              sessionId: session.id,
              trackPath: video.path,
              fullscreenLease: lease,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final surface = find.byKey(const ValueKey('fullscreen_video_gesture_surface'));
        final surfaceRect = tester.getRect(surface);
        final feedbackCard = find.byKey(const ValueKey('fullscreen_video_feedback_card'));

        void expectFeedback(
          IconData expectedIcon, {
          required bool hasProgressRing,
          Pattern? expectedLabel,
        }) {
          expect(feedbackCard, findsOneWidget);
          final material = tester.widget<Material>(feedbackCard);
          if (expectedLabel == null) {
            expect(material.shape, const CircleBorder());
            expect(find.descendant(of: feedbackCard, matching: find.byType(Text)), findsNothing);
          } else {
            expect(
              find.descendant(of: feedbackCard, matching: find.textContaining(expectedLabel)),
              findsOneWidget,
            );
          }
          expect(
            find.descendant(of: feedbackCard, matching: find.byIcon(expectedIcon)),
            findsOneWidget,
          );
          expect(
            find.descendant(of: feedbackCard, matching: find.byType(CircularProgressIndicator)),
            hasProgressRing ? findsOneWidget : findsNothing,
          );
        }

        // Consecutive double-taps on the right side accumulate +5s -> +10s.
        final rightDoubleTap = Offset(surfaceRect.right - 40, surfaceRect.center.dy);
        await tester.tapAt(rightDoubleTap);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(rightDoubleTap);
        await tester.pump(const Duration(milliseconds: 50));
        expect(session.position, const Duration(seconds: 35));
        expectFeedback(
          Icons.forward_5_rounded,
          hasProgressRing: false,
          expectedLabel: '00:35 (+5s)',
        );
        expect(tester.getCenter(feedbackCard).dx, greaterThan(surfaceRect.center.dx));

        await tester.tapAt(rightDoubleTap);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(rightDoubleTap);
        await tester.pump(const Duration(milliseconds: 50));
        expect(session.position, const Duration(seconds: 40));

        // Double-tap on the left side skips -5s and shows left-aligned feedback.
        final leftDoubleTap = Offset(surfaceRect.left + 40, surfaceRect.center.dy);
        await tester.tapAt(leftDoubleTap);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(leftDoubleTap);
        await tester.pump(const Duration(milliseconds: 220));
        expect(session.position, const Duration(seconds: 35));
        expectFeedback(
          Icons.replay_5_rounded,
          hasProgressRing: false,
          expectedLabel: '00:35 (-5s)',
        );
        expect(tester.getCenter(feedbackCard).dx, lessThan(surfaceRect.center.dx));

        final slider = find.descendant(
          of: find.byKey(const ValueKey('fullscreen_video_progress')),
          matching: find.byType(Slider),
        );
        final sliderRect = tester.getRect(slider);
        await tester.tapAt(Offset(sliderRect.right - 50, sliderRect.center.dy));
        await tester.pump(const Duration(milliseconds: 50));
        final manuallySought = session.position;
        expect(manuallySought, greaterThan(const Duration(seconds: 70)));
        await tester.tapAt(leftDoubleTap);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(leftDoubleTap);
        await tester.pump(const Duration(milliseconds: 50));
        expect(session.position, manuallySought - const Duration(seconds: 5));

        // Double-tap center toggles play/pause with centered circular icon.
        await tester.tapAt(surfaceRect.center);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(surfaceRect.center);
        await tester.pump(const Duration(milliseconds: 220));
        expectFeedback(Icons.play_arrow_rounded, hasProgressRing: false);
        expect(tester.getCenter(feedbackCard).dx, closeTo(surfaceRect.center.dx, 0.1));

        await tester.pump(const Duration(milliseconds: 700));
        await tester.pump(const Duration(milliseconds: 220));

        // Horizontal drag shows fast-forward icon + progress ring + target timecode/delta.
        final hDrag = await tester.startGesture(surfaceRect.center);
        await hDrag.moveBy(const Offset(40, 0));
        await hDrag.moveBy(const Offset(80, 0));
        await tester.pump(const Duration(milliseconds: 50));
        expectFeedback(
          Icons.fast_forward_rounded,
          hasProgressRing: true,
          expectedLabel: RegExp(r'\d{2}:\d{2} \(\+\d+s\)'),
        );
        await hDrag.up();
        await tester.pump();
        expect(session.position, greaterThan(const Duration(seconds: 35)));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 220));

        // Left-side vertical drag adjusts brightness with ring icon + percentage.
        final bDrag = await tester.startGesture(
          Offset(surfaceRect.left + 80, surfaceRect.center.dy),
        );
        await bDrag.moveBy(const Offset(0, -24));
        await bDrag.moveBy(const Offset(0, -80));
        await tester.pump(const Duration(milliseconds: 50));
        expect(feedbackCard, findsOneWidget);
        expect(
          find.descendant(of: feedbackCard, matching: find.textContaining(RegExp(r'^\d+%$'))),
          findsOneWidget,
        );
        expect(
          find.descendant(of: feedbackCard, matching: find.byType(CircularProgressIndicator)),
          findsOneWidget,
        );
        await bDrag.up();
        await tester.pump(const Duration(milliseconds: 50));
        expect(videoDisplay.lastBrightness, greaterThan(0.5));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 220));

        // Right-side vertical drag adjusts volume with ring icon + percentage.
        final vDrag = await tester.startGesture(
          Offset(surfaceRect.right - 80, surfaceRect.center.dy),
        );
        await vDrag.moveBy(const Offset(0, 24));
        await vDrag.moveBy(const Offset(0, 100));
        await tester.pump(const Duration(milliseconds: 50));
        expect(feedbackCard, findsOneWidget);
        expect(
          find.descendant(of: feedbackCard, matching: find.textContaining(RegExp(r'^\d+%$'))),
          findsOneWidget,
        );
        expect(
          find.descendant(of: feedbackCard, matching: find.byType(CircularProgressIndicator)),
          findsOneWidget,
        );
        await vDrag.up();
        await tester.pump(const Duration(milliseconds: 50));
        expect(session.volume, lessThan(1.0));
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 220));

        // Long-press activates temporary 2.0x speed with pure circular icon and clears on release.
        final hold = await tester.startGesture(surfaceRect.center);
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
        expect(repo.temporarySpeedCalls, [2.0]);
        expectFeedback(Icons.speed_rounded, hasProgressRing: false);
        await hold.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));
        expect(repo.temporarySpeedCalls, [2.0, null]);
        expect(feedbackCard, findsNothing);

        final firstAcknowledgement = Completer<void>();
        repo.nextTemporarySpeedAcknowledgement = firstAcknowledgement.future;
        final firstHold = await tester.startGesture(surfaceRect.center);
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
        await firstHold.up();
        await tester.pump();
        final secondHold = await tester.startGesture(surfaceRect.center);
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
        expect(repo.temporarySpeedCalls, [2.0, null, 2.0]);
        firstAcknowledgement.complete();
        await tester.pump();
        expect(repo.temporarySpeedCalls, [2.0, null, 2.0, null, 2.0]);
        expect(session.temporarySpeed, 2.0);
        expectFeedback(Icons.speed_rounded, hasProgressRing: false);
        await secondHold.up();
        await tester.pump();
        expect(repo.temporarySpeedCalls, [2.0, null, 2.0, null, 2.0, null]);
        expect(session.temporarySpeed, isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));
      },
      variant: kAndroidPlatform,
    );

    testWidgets(
      'fullscreen video continues from the last rect after rotation',
      (tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final fixture = _fixture(_AcceptingPlaybackRepository());
        final video = testMusicTrack(
          name: 'Rotation',
          path: '/videos/rotation.mp4',
          groupKey: '/videos',
          groupTitle: 'Videos',
        ).copyWith(isVideo: true);
        fixture.library.addTracks([video], persist: false);
        final session = fixture.playback.createTrackSession(video)
          ..loadedPath = video.path;
        addTearDown(session.shutdown);
        fixture.playback.publishSessionState(session.id);
        final orientation = _videoOrientation();
        final lease = await orientation.enterVideoFullscreen();
        addTearDown(lease.release);
        final animation = AnimationController(vsync: tester, duration: const Duration(seconds: 1));
        final videoKey = GlobalKey();
        final videoSurface = find.byKey(videoKey);
        unawaited(animation.forward());
        await tester.pumpWidget(
          fixture.build(
            SessionVideoFullscreenPage(
              sessionId: session.id,
              trackPath: video.path,
              fullscreenLease: lease,
              routeAnimation: animation,
              videoSurfaceKey: videoKey,
              resolveInlineRect: (size) => size.width < size.height
                  ? const Rect.fromLTWH(20, 120, 200, 150)
                  : const Rect.fromLTWH(360, 64, 230, 120),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        final before = tester.getRect(videoSurface);
        tester.view.physicalSize = const Size(800, 400);
        await tester.pump();
        final after = tester.getRect(videoSurface);
        expect(after.left, closeTo(before.left * 2, 0.01));
        expect(after.top, closeTo(before.top / 2, 0.01));
        expect(after.width, closeTo(before.width * 2, 0.01));
        expect(after.height, closeTo(before.height / 2, 0.01));
        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.getRect(videoSurface), const Rect.fromLTWH(0, 0, 800, 400));
        unawaited(animation.reverse());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        final beforeExitRotation = tester.getRect(videoSurface);
        tester.view.physicalSize = const Size(400, 800);
        await tester.pump();
        final afterExitRotation = tester.getRect(videoSurface);
        expect(afterExitRotation.left, closeTo(beforeExitRotation.left / 2, 0.01));
        expect(afterExitRotation.top, closeTo(beforeExitRotation.top * 2, 0.01));
        expect(afterExitRotation.width, closeTo(beforeExitRotation.width / 2, 0.01));
        expect(afterExitRotation.height, closeTo(beforeExitRotation.height * 2, 0.01));
        await tester.pump(const Duration(milliseconds: 650));
        expect(tester.getRect(videoSurface), const Rect.fromLTWH(20, 120, 200, 150));
        await tester.pumpWidget(const SizedBox.shrink());
        animation.dispose();
      },
      variant: kAndroidPlatform,
    );

    testWidgets(
      'Windows fullscreen supports mouse wheel volume adjustment with pure circular icon feedback',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final fixture = _fixture(_AcceptingPlaybackRepository());

        final video = testMusicTrack(
          name: 'Video',
          path: '/videos/gestures_windows.mp4',
          groupKey: '/videos',
          groupTitle: 'Videos',
        ).copyWith(isVideo: true);
        fixture.library.addTracks([video], persist: false);
        final session = fixture.playback.createTrackSession(video)
          ..loadedPath = video.path
          ..setOptimisticDuration(const Duration(seconds: 120));
        addTearDown(session.shutdown);
        fixture.playback.publishSessionState(session.id);

        final orientation = _videoOrientation();
        final lease = await orientation.enterVideoFullscreen();
        addTearDown(lease.release);

        await tester.pumpWidget(
          fixture.build(
            SessionVideoFullscreenPage(
              sessionId: session.id,
              trackPath: video.path,
              fullscreenLease: lease,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final surface = find.byKey(const ValueKey('fullscreen_video_gesture_surface'));
        final center = tester.getCenter(surface);

        // Scroll up increases volume and displays ring icon with percentage.
        await tester.sendEventToBinding(
          PointerScrollEvent(position: center, scrollDelta: const Offset(0, -120)),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(session.volume, greaterThan(1.0));
        final feedbackCard = find.byKey(const ValueKey('fullscreen_video_feedback_card'));
        expect(feedbackCard, findsOneWidget);
        expect(
          find.descendant(of: feedbackCard, matching: find.textContaining(RegExp(r'^\d+%$'))),
          findsOneWidget,
        );
        expect(
          find.descendant(of: feedbackCard, matching: find.byType(CircularProgressIndicator)),
          findsOneWidget,
        );

        // Scroll down decreases volume.
        final raisedVolume = session.volume;
        await tester.sendEventToBinding(
          PointerScrollEvent(position: center, scrollDelta: const Offset(0, 240)),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(session.volume, lessThan(raisedVolume));

        await tester.pump(const Duration(milliseconds: 700));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));
      },
      variant: kWindowsPlatform,
    );

    testWidgets(
      'P0-9: BedtimeCanvasPage blocks back pop with hint and shows waiting-trigger & auto-resume timer states',
      (tester) async {
        final fixture = _fixture();
        final i18n = fixture.languageProvider;

        fixture.timer.configureTimer(TimerMode.trigger, const Duration(minutes: 20));
        await tester.pumpWidget(
          fixture.build(
            Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => BedtimeCanvasPage.open(context),
                  child: const Text('Open Bedtime'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open Bedtime'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));

        // Trigger waiting state displays instead of "No timer set".
        expect(find.text(i18n.tr('waiting_to_start_countdown')), findsOneWidget);

        // Back attempt is blocked by PopScope and shows subtle hint.
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(find.byType(BedtimeCanvasPage), findsOneWidget);
        expect(find.byKey(const ValueKey('bedtime_back_blocked_hint')), findsOneWidget);

        // Auto-resume countdown state displays cleanly.
        fixture.timerService
          ..timerActive = false
          ..timerRemaining = Duration.zero
          ..autoResumeEnabled = true
          ..autoResumeAt = DateTime.now().add(const Duration(minutes: 30));
        fixture.timer.syncPresentationState();
        await tester.pump();
        await tester.pump();
        expect(find.textContaining(i18n.tr('waiting_for_auto_resume')), findsOneWidget);

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'P1-15: TimelineSubtitleView lets tapping focused cue seek while browsing and has >=44px seek button',
      (tester) async {
        final fixture = _fixture();
        final seeks = <Duration>[];
        final cues = [
          const SubtitleCue(
            start: Duration(seconds: 1),
            end: Duration(seconds: 3),
            text: 'First cue',
          ),
          const SubtitleCue(
            start: Duration(seconds: 5),
            end: Duration(seconds: 8),
            text: 'Second cue',
          ),
          const SubtitleCue(
            start: Duration(seconds: 10),
            end: Duration(seconds: 13),
            text: 'Third cue',
          ),
        ];

        await tester.pumpWidget(
          fixture.build(
            SizedBox(
              width: 360,
              height: 220,
              child: TimelineSubtitleView(
                cues: cues,
                onSeek: (position) async => seeks.add(position),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap second cue to enter browsing mode.
        await tester.tap(find.byKey(const ValueKey('subtitle_timeline_cue_1')));
        await tester.pumpAndSettle();

        final seekButton = find.byKey(const ValueKey('subtitle_timeline_seek_button'));
        expect(seekButton, findsOneWidget);
        final buttonRect = tester.getRect(seekButton);
        expect(buttonRect.height, greaterThanOrEqualTo(44));
        expect(buttonRect.width, greaterThanOrEqualTo(44));
        final seekPill = find.byKey(const ValueKey('subtitle_timeline_seek_pill'));
        expect(seekPill, findsOneWidget);
        final pillRect = tester.getRect(seekPill);
        expect(pillRect.height, closeTo(32, 0.5));
        expect(find.ancestor(of: seekButton, matching: find.byType(InkWell)), findsNothing);

        // Seek indicator row aligns vertically with the centered focused cue
        // without overlapping the cue text in portrait.
        final focusedCue = find.byKey(const ValueKey('subtitle_timeline_text_1'));
        final dashes = find.byKey(const ValueKey('subtitle_timeline_seek_dashes'));
        expect(
          tester.widget<AnimatedScale>(
            find.ancestor(of: focusedCue, matching: find.byType(AnimatedScale)),
          ).scale,
          1.0,
        );
        final focusedCueRect = tester.getRect(focusedCue);
        final dashesRect = tester.getRect(dashes);
        expect(buttonRect.center.dy, closeTo(focusedCueRect.center.dy, 0.5));
        expect(dashesRect.center.dy, closeTo(focusedCueRect.center.dy, 0.5));
        expect(buttonRect.overlaps(focusedCueRect), isFalse);
        expect(dashesRect.overlaps(focusedCueRect), isFalse);

        // Tapping the centered focused cue while browsing seeks immediately.
        await tester.tap(find.byKey(const ValueKey('subtitle_timeline_cue_1')));
        await tester.pump();
        expect(seeks, [const Duration(seconds: 5)]);
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'TimelineSubtitleView seek control only highlights circular play button on hover and press',
      (tester) async {
        final fixture = _fixture();
        final seeks = <Duration>[];
        const cues = [
          SubtitleCue(
            start: Duration(seconds: 1),
            end: Duration(seconds: 3),
            text: 'First cue',
          ),
          SubtitleCue(
            start: Duration(seconds: 65),
            end: Duration(seconds: 68),
            text: 'Second cue',
          ),
        ];

        await tester.pumpWidget(
          fixture.build(
            SizedBox(
              width: 520,
              height: 220,
              child: TimelineSubtitleView(
                cues: cues,
                isLandscape: true,
                onSeek: (position) async => seeks.add(position),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Second cue'));
        await tester.pumpAndSettle();

        final seekButton = find.byKey(const ValueKey('subtitle_timeline_seek_button'));
        final seekPill = find.byKey(const ValueKey('subtitle_timeline_seek_pill'));
        final playButton = find.byKey(const ValueKey('subtitle_timeline_seek_play_button'));
        expect(seekButton, findsOneWidget);
        expect(seekPill, findsOneWidget);
        expect(playButton, findsOneWidget);
        expect(find.descendant(of: seekButton, matching: find.byType(InkWell)), findsNothing);
        expect(find.descendant(of: seekButton, matching: find.byType(Ink)), findsNothing);

        final cs = Theme.of(tester.element(playButton)).colorScheme;
        BoxDecoration pillDecoration() =>
            tester.widget<Container>(seekPill).decoration! as BoxDecoration;
        BoxDecoration playDecoration() =>
            tester.widget<AnimatedContainer>(playButton).decoration! as BoxDecoration;

        final restingPillDecoration = pillDecoration();
        expect(playDecoration().shape, BoxShape.circle);
        expect(playDecoration().color, cs.primary);

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await tester.pump();

        // Hovering highlights only the circular play button, leaving the pill untouched.
        await mouse.moveTo(tester.getCenter(seekButton));
        await tester.pumpAndSettle();
        expect(
          playDecoration().color,
          appSurfaceHighlight(cs, cs.primary, pressed: false, hovered: true),
        );
        expect(playDecoration().color, isNot(cs.primary));
        expect(pillDecoration(), restingPillDecoration);

        // Pressing intensifies highlight only on the circular play button.
        await mouse.down(tester.getCenter(seekButton));
        await tester.pumpAndSettle();
        expect(
          playDecoration().color,
          appSurfaceHighlight(cs, cs.primary, pressed: true, hovered: true),
        );
        expect(pillDecoration(), restingPillDecoration);

        // Moving away while released clears hover highlight back to primary.
        await mouse.moveTo(Offset.zero);
        await mouse.up();
        await tester.pumpAndSettle();
        expect(playDecoration().color, cs.primary);
        expect(seeks, isEmpty);

        // Clicking seeks to the focused subtitle cue.
        await tester.tap(seekButton);
        await tester.pumpAndSettle();
        expect(seeks, [const Duration(seconds: 65)]);
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'TimelineSubtitleView search panel uses rounded console glass surface, search capsule, and circular close button',
      (tester) async {
        final fixture = _fixture();
        final seeks = <Duration>[];
        const cues = [
          SubtitleCue(
            start: Duration(seconds: 1),
            end: Duration(seconds: 3),
            text: '欢迎来到这里',
            originalText: 'ようこそこちらへ',
          ),
          SubtitleCue(
            start: Duration(seconds: 10),
            end: Duration(seconds: 14),
            text: '我是蕾娜',
            originalText: 'わたしはレナ',
          ),
        ];

        await tester.pumpWidget(
          fixture.build(
            SizedBox(
              width: 420,
              height: 460,
              child: TimelineSubtitleView(
                cues: cues,
                isLandscape: true,
                onSeek: (position) async => seeks.add(position),
                onRepeat: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final searchTrigger = find.byTooltip(
          fixture.languageProvider.tr('subtitle_search'),
        );
        expect(searchTrigger, findsOneWidget);
        await tester.tap(searchTrigger);
        await tester.pumpAndSettle();

        final panel = find.byKey(const ValueKey('subtitle_search_panel'));
        final original = find.descendant(
          of: panel,
          matching: find.text('ようこそこちらへ'),
        );
        final translation = find.descendant(
          of: panel,
          matching: find.text('欢迎来到这里'),
        );
        expect(
          tester.getBottomLeft(original).dy,
          lessThanOrEqualTo(tester.getTopLeft(translation).dy),
        );
        final surface = find.byKey(
          const ValueKey('subtitle_search_panel_surface'),
        );
        expect(panel, findsOneWidget);
        expect(
          find.descendant(of: panel, matching: find.byType(AppGlassSurface)),
          findsOneWidget,
        );
        final decoration =
            tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
        final radius = decoration.borderRadius! as BorderRadius;
        final overlayRadius = Radius.circular(
          AppDesignTokens.of(tester.element(surface)).radiusOverlay,
        );
        expect(radius.topLeft, overlayRadius);
        expect(radius.topRight, overlayRadius);
        expect(radius.bottomLeft.x, greaterThan(0));
        expect(decoration.border, isNotNull);

        expect(
          find.descendant(of: panel, matching: find.byType(AppSearchCapsule)),
          findsOneWidget,
        );
        final closeFloating = find.descendant(
          of: panel,
          matching: find.byType(HeaderFloatingButton),
        );
        expect(closeFloating, findsOneWidget);
        final capsuleRect = tester.getRect(find.byType(AppSearchCapsule));
        final closeRect = tester.getRect(closeFloating);
        expect(closeRect.left, greaterThan(capsuleRect.right));
        expect(closeRect.center.dy, closeTo(capsuleRect.center.dy, 1.0));
        expect(
          tester.widget<HeaderFloatingButton>(closeFloating).size,
          38.0,
        );

        final resultTile = find
            .descendant(of: panel, matching: find.byType(ListTile))
            .first;
        final tileMaterial = find
            .ancestor(of: resultTile, matching: find.byType(Material))
            .first;
        final tileClip = find
            .ancestor(of: tileMaterial, matching: find.byType(ClipRect))
            .first;
        expect(
          tester.getRect(tileMaterial).top,
          greaterThanOrEqualTo(capsuleRect.bottom),
        );
        expect(
          tester.getRect(tileClip).top,
          greaterThanOrEqualTo(capsuleRect.bottom),
        );

        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('subtitle_search_match_count')),
              )
              .data,
          '2',
        );

        await tester.enterText(
          find.byKey(const ValueKey('app_search_field')),
          '蕾娜',
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('subtitle_search_match_count')),
              )
              .data,
          '1',
        );

        await tester.tap(
          find.byKey(const ValueKey('subtitle_search_close_button')),
        );
        await tester.pumpAndSettle();
        expect(panel, findsNothing);
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );

    test('P1-12: TimerFacade.extendCountdown supports positive and negative deltas safely', () {
      final fixture = _fixture();
      fixture.timer.configureTimer(TimerMode.manual, const Duration(minutes: 10));
      fixture.timer.startCountdown();
      final beforeRemaining = fixture.timer.state.remaining!;

      // Subtracting 15m from 10m is ignored instead of expiring immediately.
      fixture.timer.extendCountdown(const Duration(minutes: -15));
      expect(fixture.timer.state.active, isTrue);
      expect(fixture.timer.state.remaining!.inSeconds, closeTo(beforeRemaining.inSeconds, 2));

      // Subtracting 5m from 10m shortens remaining to ~5m.
      fixture.timer.extendCountdown(const Duration(minutes: -5));
      final afterMinus5 = fixture.timer.state.remaining!;
      expect(fixture.timer.state.active, isTrue);
      expect(afterMinus5.inSeconds, closeTo(beforeRemaining.inSeconds - 300, 3));

      // Adding 15m extends remaining by ~15m.
      fixture.timer.extendCountdown(const Duration(minutes: 15));
      final afterPlus15 = fixture.timer.state.remaining!;
      expect(fixture.timer.state.active, isTrue);
      expect(afterPlus15.inSeconds, greaterThanOrEqualTo(afterMinus5.inSeconds + 895));
      fixture.timer.cancelTimer();
    });

    testWidgets(
      'active countdown displays -15, -5, +5, +15 mini capsules in one horizontal row',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final fixture = _fixture();
        fixture.timer.configureTimer(TimerMode.manual, const Duration(minutes: 10));
        fixture.timer.startCountdown();

        await tester.pumpWidget(
          fixture.build(
            const Center(
              child: SizedBox(
                width: 320,
                height: 460,
                child: TimerTab(compactOnly: true, initialCompactDetail: true),
              ),
            ),
          ),
        );
        await tester.pump();

        const keys = [
          ValueKey('timer_extend_-15m'),
          ValueKey('timer_extend_-5m'),
          ValueKey('timer_extend_5m'),
          ValueKey('timer_extend_15m'),
        ];
        final i18n = fixture.languageProvider;
        expect(
          find.text('-${i18n.tr('minutes_duration', {'count': 15})}'),
          findsOneWidget,
        );
        expect(
          find.text('-${i18n.tr('minutes_duration', {'count': 5})}'),
          findsOneWidget,
        );
        expect(
          find.text('+${i18n.tr('minutes_duration', {'count': 5})}'),
          findsOneWidget,
        );
        expect(
          find.text('+${i18n.tr('minutes_duration', {'count': 15})}'),
          findsOneWidget,
        );

        final rects = [for (final key in keys) tester.getRect(find.byKey(key))];
        // Keep the four actions on one row with balanced compact pill height.
        for (var i = 0; i < rects.length; i++) {
          expect(rects[i].height, greaterThanOrEqualTo(32));
          if (i > 0) {
            expect(rects[i].center.dy, closeTo(rects[0].center.dy, 0.5));
            expect(rects[i].left, greaterThan(rects[i - 1].right));
          }
        }

        // At 10m remaining, -15 is disabled while -5 works; after +15, -15 becomes enabled.
        final minus15Ink = tester.widget<AppEntryInkWell>(find.byKey(keys[0]));
        final minus5Ink = tester.widget<AppEntryInkWell>(find.byKey(keys[1]));
        expect(minus15Ink.onTap, isNull);
        expect(minus5Ink.onTap, isNotNull);

        await tester.tap(find.byKey(keys[3]));
        await tester.pump();
        expect(tester.widget<AppEntryInkWell>(find.byKey(keys[0])).onTap, isNotNull);
        fixture.timer.cancelTimer();
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('Windows playback icon transitions', () {
    testWidgets(
      'playlist play/pause and detail volume mute crossfade without scale or rotation on Windows',
      (tester) async {
        final fixture = _fixture(_AcceptingPlaybackRepository());
        final track = _musicTrack('Windows Icon Track', '/music/windows_icon.mp3');
        fixture.library.addTracks([track], persist: false);
        final session = fixture.playback.createTrackSession(track)
          ..loadedPath = track.path;
        fixture.playbackService.syncSlice(
          activeSessions: [session],
          playingSessionCount: 0,
          focusedSessionId: session.id,
          coverGeneration: 0,
          isInitialized: true,
        );
        final volumePreview = ValueNotifier<double?>(null);
        addTearDown(volumePreview.dispose);

        await tester.pumpWidget(
          fixture.build(
            Theme(
              data: ThemeData(platform: TargetPlatform.windows),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SessionListCard(
                    sessionId: session.id,
                    session: fixture.playback.sessionSnapshotById(session.id),
                    track: track,
                    coverCacheWidth: 100,
                    library: fixture.library,
                    playback: fixture.playback,
                    isTemporary: false,
                    onOpen: (_) {},
                  ),
                  SizedBox(
                    width: playbackSecondaryControlsWidth,
                    child: PlaybackSecondaryControlSurface(
                      child: SessionVolumeControls(
                        session: fixture.playback.sessionSnapshotById(session.id)!,
                        playback: fixture.playback,
                        volumePreview: volumePreview,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final playButton = find.ancestor(
          of: find.byIcon(Icons.play_arrow_rounded),
          matching: find.byType(IconButton),
        );
        expect(
          find.descendant(of: playButton, matching: find.byType(AppPlaybackIconTransition)),
          findsOneWidget,
        );

        await tester.tap(playButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          find.descendant(of: find.byType(SessionListCard), matching: find.byType(ScaleTransition)),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byType(AppPlaybackIconTransition),
            matching: find.byType(Transform),
          ),
          findsNothing,
        );
        await tester.pump(kAppPlaybackIconDuration);
        expect(find.byIcon(Icons.pause_rounded), findsOneWidget);

        final muteButton = find.byKey(const ValueKey('session_volume_mute_button'));
        await tester.tap(muteButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          find.descendant(of: muteButton, matching: find.byType(ScaleTransition)),
          findsNothing,
        );
        expect(find.descendant(of: muteButton, matching: find.byType(Transform)), findsNothing);
        await tester.pump(kAppPlaybackIconDuration);
        expect(find.byIcon(Icons.volume_off_rounded), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 200));
      },
      variant: kWindowsPlatform,
    );
  });

  group('Deferred ref and lifecycle regressions', () {
    testWidgets(
      'stagePlaybackSessionRemovals commits after widget disposal without StateError',
      (tester) async {
        final fixture = _fixture(_AcceptingPlaybackRepository());
        final track1 = _musicTrack('Track 1', '/music/remove_1.mp3');
        final track2 = _musicTrack('Track 2', '/music/remove_2.mp3');
        fixture.library.addTracks([track1, track2], persist: false);
        final session1 = fixture.playback.createTrackSession(track1);
        final session2 = fixture.playback.createTrackSession(track2);
        fixture.playbackService.syncSlice(
          activeSessions: [session1, session2],
          playingSessionCount: 0,
          focusedSessionId: session1.id,
          coverGeneration: 0,
          isInitialized: true,
        );
        await tester.runAsync(
          () => fixture.settings.togglePlaylistSessionsPinned([
            session1.id,
            session2.id,
          ]),
        );

        final removalService = UndoableRemovalService();
        addTearDown(removalService.dispose);
        final showConsumer = ValueNotifier<bool>(true);
        addTearDown(showConsumer.dispose);
        late WidgetRef capturedRef;
        late BuildContext capturedContext;

        await tester.pumpWidget(
          fixture.build(
            ValueListenableBuilder<bool>(
              valueListenable: showConsumer,
              builder: (_, visible, _) => visible
                  ? Consumer(
                      builder: (context, ref, _) {
                        capturedContext = context;
                        capturedRef = ref;
                        return const SizedBox.shrink();
                      },
                    )
                  : const SizedBox.shrink(),
            ),
            overrides: [
              undoableRemovalServiceProvider.overrideWithValue(removalService),
            ],
          ),
        );
        await tester.pump();

        final staged = await stagePlaybackSessionRemovals(
          capturedContext,
          capturedRef,
          [session1.id, session2.id],
        );
        expect(staged, isTrue);

        // Dispose the widget owning WidgetRef before commit runs.
        showConsumer.value = false;
        await tester.pump();

        await tester.runAsync(
          () => removalService.commitPending().timeout(const Duration(seconds: 3)),
        );
        expect(fixture.playback.hasSession(session1.id), isFalse);
        expect(fixture.playback.hasSession(session2.id), isFalse);
        expect(fixture.settings.pinnedPlaylistSessionIds, isEmpty);
      },
    );

    testWidgets(
      'SessionProgressBar cancels an active pointer scrub without seeking',
      (tester) async {
        final fixture = _fixture(_AcceptingPlaybackRepository());
        final track = _musicTrack('Seek cancel', '/music/seek_cancel.mp3');
        fixture.library.addTracks([track], persist: false);
        final session = fixture.playback.createTrackSession(track)
          ..duration = const Duration(minutes: 5)
          ..lastKnownPosition = const Duration(minutes: 1);
        addTearDown(session.shutdown);
        fixture.playback.publishSessionState(session.id);
        var cancellations = 0;
        final manualSeeks = <Duration>[];
        await tester.pumpWidget(
          fixture.build(
            Center(
              child: SizedBox(
                width: 320,
                child: SessionProgressBar(
                  session: fixture.playback.sessionSnapshotById(session.id)!,
                  playback: fixture.playback,
                  onSeekCancel: () => cancellations++,
                  onManualSeek: manualSeeks.add,
                ),
              ),
            ),
          ),
        );
        final slider = find.byType(Slider);
        final drag = await tester.startGesture(tester.getCenter(slider));
        await drag.moveBy(const Offset(24, 0));
        await drag.moveBy(const Offset(32, 0));
        await tester.pump();
        expect(tester.widget<Slider>(slider).value, greaterThan(60000));

        await drag.cancel();
        await tester.pump();
        expect(cancellations, 1);
        expect(manualSeeks, isEmpty);
        expect(tester.widget<Slider>(slider).value, 60000);
        await tester.tapAt(tester.getCenter(slider) + const Offset(16, 0));
        await tester.pump();
        expect(manualSeeks, hasLength(1));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'SessionProgressBar invokes onSeekCancel on cancelled drag and disposal',
      (tester) async {
        final fixture = _fixture();
        final track1 = _musicTrack('Seek 1', '/music/seek_1.mp3');
        final track2 = _musicTrack('Seek 2', '/music/seek_2.mp3');
        fixture.library.addTracks([track1, track2], persist: false);
        final session = fixture.playback.createTrackSession(track1)
          ..duration = const Duration(minutes: 5)
          ..lastKnownPosition = const Duration(minutes: 1);
        addTearDown(session.shutdown);
        fixture.playback.publishSessionState(session.id);

        var seekStarts = 0;
        var seekCancels = 0;
        var manualSeeks = 0;

        Widget buildBar(PlaybackSessionSnapshot snapshot) => fixture.build(
          Center(
            child: SizedBox(
              width: 320,
              child: SessionProgressBar(
                session: snapshot,
                playback: fixture.playback,
                onSeekStart: () => seekStarts++,
                onSeekCancel: () => seekCancels++,
                onManualSeek: (_) => manualSeeks++,
              ),
            ),
          ),
        );

        await tester.pumpWidget(buildBar(fixture.playback.sessionSnapshotById(session.id)!));
        await tester.pump();

        // Start drag on slider, then switch track mid-drag to trigger _cancelActiveDrag().
        final sliderFinder = find.byType(Slider);
        final drag = await tester.startGesture(tester.getCenter(sliderFinder));
        await drag.moveBy(const Offset(24, 0));
        await tester.pump();
        expect(seekStarts, 1);
        expect(seekCancels, 0);

        session.currentTrackPath = track2.path;
        fixture.playback.publishSessionState(session.id);
        await tester.pumpWidget(buildBar(fixture.playback.sessionSnapshotById(session.id)!));
        await tester.pump();
        expect(seekCancels, 1);
        expect(manualSeeks, 0);
        await drag.up();
        await tester.pump();

        // Start a second drag and unmount mid-drag -> dispose() notifies onSeekCancel.
        final drag2 = await tester.startGesture(tester.getCenter(sliderFinder));
        await drag2.moveBy(const Offset(24, 0));
        await tester.pump();
        expect(seekStarts, 2);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(seekCancels, 2);
        await drag2.up();
      },
    );

    testWidgets(
      'EqualizerPage preset removal does not read disposed WidgetRef inside prepare',
      (tester) async {
        final fixture = _fixture(_AcceptingPlaybackRepository());
        final track = _musicTrack('EQ Track', '/music/eq.mp3');
        fixture.library.addTracks([track], persist: false);
        final customPreset = EqPreset(
          id: 'custom_1',
          labelKey: 'Warm',
          bandLevels: const <int, double>{60: 3.0},
        );
        await tester.runAsync(
          () => fixture.settings.saveCustomEqPreset(customPreset)
              .timeout(const Duration(seconds: 3)),
        );
        final session = fixture.playback.createTrackSession(track)
          ..audioEffects = AudioEffectsState.flat.copyWith(
            eqEnabled: true,
            eqPresetId: customPreset.id,
            eqBandLevels: customPreset.bandLevels,
          );
        addTearDown(session.shutdown);
        fixture.playback.publishSessionState(session.id);

        final removalService = UndoableRemovalService();
        addTearDown(removalService.dispose);
        final showPage = ValueNotifier<bool>(true);
        addTearDown(showPage.dispose);

        await tester.pumpWidget(
          fixture.build(
            ValueListenableBuilder<bool>(
              valueListenable: showPage,
              builder: (_, visible, _) => visible
                  ? SizedBox(
                      width: 400,
                      height: 600,
                      child: EqualizerPage(
                        session: fixture.playback.sessionSnapshotById(session.id)!,
                        playback: fixture.playback,
                        topInset: 0,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            overrides: [
              undoableRemovalServiceProvider.overrideWithValue(removalService),
              settingsCommandControllerProvider.overrideWithValue(
                SettingsCommandController(settings: fixture.settings, playback: fixture.playback),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        final deleteButton = find.byKey(const ValueKey<String>('delete_equalizer_preset'));
        await tester.scrollUntilVisible(
          deleteButton,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(deleteButton);
        await tester.pumpAndSettle();
        await tester.tap(deleteButton);
        await tester.pump();
        expect(removalService.state.pendingCount, 1);

        // Dispose EqualizerPage before committing removal.
        showPage.value = false;
        await tester.pump();
        await tester.runAsync(
          () => removalService.commitPending().timeout(const Duration(seconds: 3)),
        );

        expect(fixture.settings.customEqPresets, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'PlaylistBatchActions.playSelected and pauseSelected survive widget disposal mid-loop',
      (tester) async {
        final gate = _GatedPlaybackRepository();
        final fixture = _fixture(gate);
        final track1 = _musicTrack('Batch 1', '/music/batch_1.mp3');
        final track2 = _musicTrack('Batch 2', '/music/batch_2.mp3');
        fixture.library.addTracks([track1, track2], persist: false);
        final session1 = fixture.playback.createTrackSession(track1)
          ..loadedPath = track1.path
          ..setOptimisticState(playing: false, processingState: ProcessingState.ready);
        final session2 = fixture.playback.createTrackSession(track2)
          ..loadedPath = track2.path
          ..setOptimisticState(playing: false, processingState: ProcessingState.ready);
        addTearDown(session1.shutdown);
        addTearDown(session2.shutdown);
        fixture.playbackService.syncSlice(
          activeSessions: [session1, session2],
          playingSessionCount: 0,
          focusedSessionId: session1.id,
          coverGeneration: 0,
          isInitialized: true,
        );

        final showConsumer = ValueNotifier<bool>(true);
        addTearDown(showConsumer.dispose);
        late WidgetRef capturedRef;
        await tester.pumpWidget(
          fixture.build(
            ValueListenableBuilder<bool>(
              valueListenable: showConsumer,
              builder: (_, visible, _) => visible
                  ? Consumer(
                      builder: (_, ref, _) {
                        capturedRef = ref;
                        return const SizedBox.shrink();
                      },
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pump();

        final firstPlayGate = Completer<void>();
        gate.playGate = firstPlayGate;
        final playFuture = PlaylistBatchActions.playSelected(
          ref: capturedRef,
          selectedSessionIds: [session1.id, session2.id],
        );

        // Dispose widget owning WidgetRef before the first play call resolves.
        showConsumer.value = false;
        await tester.pump();
        gate.playGate = null;
        firstPlayGate.complete();
        await tester.runAsync(() => playFuture.timeout(const Duration(seconds: 5)));
        await tester.pump(const Duration(milliseconds: 500));

        expect(fixture.playback.sessionSnapshotById(session1.id)?.playbackRequested, isTrue);
        expect(fixture.playback.sessionSnapshotById(session2.id)?.playbackRequested, isTrue);

        // Verify pauseSelected also survives disposal mid-loop.
        showConsumer.value = true;
        await tester.pump();

        final firstPauseGate = Completer<void>();
        gate.pauseGate = firstPauseGate;
        final pauseFuture = PlaylistBatchActions.pauseSelected(
          ref: capturedRef,
          selectedSessionIds: [session1.id, session2.id],
        );

        showConsumer.value = false;
        await tester.pump();
        gate.pauseGate = null;
        firstPauseGate.complete();
        await tester.runAsync(() => pauseFuture.timeout(const Duration(seconds: 5)));
        await tester.pump(const Duration(milliseconds: 500));

        expect(fixture.playback.sessionSnapshotById(session1.id)?.playbackRequested, isFalse);
        expect(fixture.playback.sessionSnapshotById(session2.id)?.playbackRequested, isFalse);
      },
    );

    testWidgets(
      'PlaylistBatchActions pauseSelected ignores errored sessions and playSelected retries them',
      (tester) async {
        final repo = _GatedPlaybackRepository();
        final fixture = _fixture(repo);
        final tracks = [
          for (var i = 1; i <= 3; i++)
            _musicTrack('Batch Err $i', '/music/batch_err_$i.mp3'),
        ];
        fixture.library.addTracks(tracks, persist: false);
        final playingSession = fixture.playback.createTrackSession(tracks[0]);
        final pausedSession = fixture.playback.createTrackSession(tracks[1]);
        final erroredSession = fixture.playback.createTrackSession(tracks[2]);
        addTearDown(playingSession.shutdown);
        addTearDown(pausedSession.shutdown);
        addTearDown(erroredSession.shutdown);

        // Start playingSession cleanly, keep pausedSession paused, and mark erroredSession
        // with playbackRequested=true and a playbackError.
        playingSession
          ..loadedPath = tracks[0].path
          ..applyNativeSnapshot(
            NativePlaybackSnapshot(
              sessionId: playingSession.id,
              playing: true,
              playWhenReady: true,
              processingState: 'ready',
              position: Duration.zero,
              bufferedPosition: Duration.zero,
              volume: 1.0,
              boostGain: 1.0,
              channelSwapEnabled: false,
            ),
          );
        erroredSession.applyNativeSnapshot(
          NativePlaybackSnapshot(
            sessionId: erroredSession.id,
            playing: false,
            playWhenReady: true,
            processingState: 'idle',
            position: Duration.zero,
            bufferedPosition: Duration.zero,
            volume: 1.0,
            boostGain: 1.0,
            channelSwapEnabled: false,
            error: 'Source failed',
          ),
        );
        fixture.playback
          ..publishSessionState(playingSession.id)
          ..publishSessionState(pausedSession.id)
          ..publishSessionState(erroredSession.id);

        late WidgetRef capturedRef;
        await tester.pumpWidget(
          fixture.build(
            Consumer(
              builder: (context, ref, _) {
                capturedRef = ref;
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        await tester.pump();

        // Batch pause must pause playingSession only, never retry erroredSession.
        await tester.runAsync(
          () => PlaylistBatchActions.pauseSelected(
            ref: capturedRef,
            selectedSessionIds: [
              playingSession.id,
              pausedSession.id,
              erroredSession.id,
            ],
          ).timeout(const Duration(seconds: 5)),
        );
        await tester.pump();

        expect(repo.pausedSessionIds, [playingSession.id]);
        expect(repo.preparedSessionIds, isEmpty);
        expect(repo.playedSessionIds, isEmpty);
        expect(fixture.playback.sessionSnapshotById(playingSession.id)?.playbackRequested, isFalse);
        expect(
          fixture.playback.sessionSnapshotById(erroredSession.id)?.playbackError,
          'Source failed',
        );

        // Batch play must resume both pausedSession and erroredSession.
        await tester.runAsync(
          () => PlaylistBatchActions.playSelected(
            ref: capturedRef,
            selectedSessionIds: [pausedSession.id, erroredSession.id],
          ).timeout(const Duration(seconds: 5)),
        );
        await tester.pump();

        expect(repo.preparedSessionIds, containsAll([pausedSession.id, erroredSession.id]));
        expect(fixture.playback.sessionSnapshotById(pausedSession.id)?.playbackRequested, isTrue);
        expect(fixture.playback.sessionSnapshotById(erroredSession.id)?.playbackError, isNull);
      },
    );

    testWidgets(
      'SessionProgressBar dispose defers onSeekCancel so parent setState does not throw',
      (tester) async {
        final fixture = _fixture();
        final track = _musicTrack('Dispose Seek', '/music/dispose_seek.mp3');
        fixture.library.addTracks([track], persist: false);
        final session = fixture.playback.createTrackSession(track)
          ..duration = const Duration(minutes: 5);
        addTearDown(session.shutdown);
        fixture.playback.publishSessionState(session.id);

        final showBar = ValueNotifier<bool>(true);
        addTearDown(showBar.dispose);
        var cancelSetStates = 0;

        await tester.pumpWidget(
          fixture.build(
            StatefulBuilder(
              builder: (context, setState) => ValueListenableBuilder<bool>(
                valueListenable: showBar,
                builder: (context, visible, _) {
                  if (!visible) return Text('cancelled:$cancelSetStates');
                  return Center(
                    child: SizedBox(
                      width: 320,
                      child: SessionProgressBar(
                        session: fixture.playback.sessionSnapshotById(session.id)!,
                        playback: fixture.playback,
                        onSeekCancel: () {
                          setState(() => cancelSetStates++);
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();

        final drag = await tester.startGesture(tester.getCenter(find.byType(Slider)));
        await drag.moveBy(const Offset(24, 0));
        await tester.pump();

        showBar.value = false;
        await tester.pump();
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(cancelSetStates, 1);
        expect(find.text('cancelled:1'), findsOneWidget);
        await drag.up();
      },
    );

    testWidgets(
      'PlaybackPositionUiGate alignToFrame honors minUpdateInterval on 120Hz frames',
      (tester) async {
        final fixture = _fixture();
        final track = _musicTrack('Gate Track', '/music/gate.mp3');
        fixture.library.addTracks([track], persist: false);
        final session = fixture.playback.createTrackSession(track)
          ..duration = const Duration(minutes: 5);
        addTearDown(session.shutdown);

        final gate = PlaybackPositionUiGate(
          session: PlaybackSessionSnapshot.fromRuntime(session),
          minUpdateInterval: const Duration(milliseconds: 16),
          alignToFrame: true,
        );
        addTearDown(gate.dispose);
        var notifications = 0;
        gate.addListener(() => notifications++);

        session.setOptimisticPosition(const Duration(seconds: 1));
        await tester.pump();
        expect(notifications, 1);

        session.setOptimisticPosition(const Duration(seconds: 2));
        await tester.pump(const Duration(milliseconds: 8));
        expect(notifications, 1);

        await tester.pump(const Duration(milliseconds: 8));
        expect(notifications, 2);
        expect(gate.value.position, const Duration(seconds: 2));
      },
    );

    test(
      'MainOverlayUiState equality and hashCode are symmetric across list implementations',
      () {
        final fixture = _fixture();
        final track = _musicTrack('Overlay Track', '/music/overlay.mp3');
        fixture.library.addTracks([track], persist: false);
        final session = fixture.playback.createTrackSession(track);
        addTearDown(session.shutdown);
        final snap = PlaybackSessionSnapshot.fromRuntime(session);

        final withOverlayList = MainOverlayUiState(
          overlaySessions: PlaybackSessionOverlayList([snap]),
          playingSessionCount: 1,
          hasPlayingAudioSession: true,
          activeSessionCount: 1,
          isInitialized: true,
          startupReady: true,
        );
        final withPlainList = MainOverlayUiState(
          overlaySessions: [snap],
          playingSessionCount: 1,
          hasPlayingAudioSession: true,
          activeSessionCount: 1,
          isInitialized: true,
          startupReady: true,
        );

        expect(withOverlayList == withPlainList, isTrue);
        expect(withPlainList == withOverlayList, isTrue);
        expect(withOverlayList.hashCode, withPlainList.hashCode);
      },
    );
  });
}

class _AcceptingPlaybackRepository extends NativePlaybackRepository {
  final List<double?> temporarySpeedCalls = <double?>[];
  Future<void>? nextTemporarySpeedAcknowledgement;

  @override
  void startListening() {}

  @override
  Future<void> stopListening() async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<NativeResult<NativePlaybackBundleSnapshot>> snapshot() async =>
      NativeSuccess(NativePlaybackBundleSnapshot(sessions: const []));

  @override
  Future<NativeResult<NativePlaybackSnapshot>> play(
    String sessionId, {
    int transportCommandId = 0,
    bool exclusive = false,
  }) async => const NativeSuccess();

  @override
  Future<NativeResult<NativePlaybackSnapshot>> pause(
    String sessionId, {
    int transportCommandId = 0,
  }) async => const NativeSuccess();

  @override
  Future<NativeResult<NativePlaybackSnapshot>> seek(
    String sessionId,
    Duration position,
  ) async => const NativeSuccess();

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setTemporarySpeed(
    String sessionId,
    double? speed,
  ) async {
    temporarySpeedCalls.add(speed);
    final acknowledgement = nextTemporarySpeedAcknowledgement;
    nextTemporarySpeedAcknowledgement = null;
    if (acknowledgement != null) await acknowledgement;
    return const NativeSuccess();
  }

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
  }) async => const NativeSuccess();

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setVolume(
    String sessionId,
    double volume,
  ) async => const NativeSuccess();

  @override
  Future<NativeResult<void>> removeSession(String sessionId) async => const NativeSuccess();

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setAudioEffects(
    String sessionId,
    NativeAudioEffects effects,
  ) async => const NativeSuccess();
}

class _GatedPlaybackRepository extends NativePlaybackRepository {
  Completer<void>? playGate;
  Completer<void>? pauseGate;
  final List<String> preparedSessionIds = <String>[];
  final List<String> playedSessionIds = <String>[];
  final List<String> pausedSessionIds = <String>[];

  @override
  void startListening() {}

  @override
  Future<void> stopListening() async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<NativeResult<NativePlaybackSnapshot>> prepareSession({
    required String sessionId,
    required Uri uri,
    required String title,
    String? path,
    String? subtitle,
    Uri? artUri,
    Duration startPosition = Duration.zero,
    double volume = 1.0,
    bool repeatOne = false,
    bool autoPlay = false,
    double speed = 1.0,
    NativeAudioEffects? audioEffects,
    List<Map<String, Object?>>? queue,
    int? queueStartIndex,
    bool repeatAll = false,
    bool shuffle = false,
    List<Uri>? candidateUris,
    bool deferPlayerCreation = false,
    bool isTemporary = false,
    bool reuseExistingQueue = false,
  }) async {
    preparedSessionIds.add(sessionId);
    return const NativeSuccess();
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> play(
    String sessionId, {
    bool exclusive = false,
    int transportCommandId = 0,
  }) async {
    playedSessionIds.add(sessionId);
    final gate = playGate;
    if (gate != null) await gate.future;
    return const NativeSuccess();
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> pause(
    String sessionId, {
    int transportCommandId = 0,
  }) async {
    pausedSessionIds.add(sessionId);
    final gate = pauseGate;
    if (gate != null) await gate.future;
    return const NativeSuccess();
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setFadeMultiplier(
    String sessionId,
    double multiplier,
  ) async => const NativeSuccess();

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setStopAfterCurrentTrack(
    String sessionId,
    bool enabled,
  ) async => const NativeSuccess();

  @override
  Future<NativeResult<NativePlaybackSnapshot>> removeSession(
    String sessionId,
  ) async => const NativeSuccess();
}

class _FakeVideoDisplayGateway implements VideoDisplayPlatformGateway {
  double? lastBrightness;

  @override
  Future<NativeResult<PlatformBrightnessLease>> beginBrightnessControl() async {
    lastBrightness = 0.5;
    return const NativeSuccess<PlatformBrightnessLease>(
      PlatformBrightnessLease(token: 'brightness-token', brightness: 0.5),
    );
  }

  @override
  Future<NativeResult<void>> setBrightness(String token, double brightness) async {
    lastBrightness = brightness;
    return const NativeSuccess<void>();
  }

  @override
  Future<NativeResult<void>> endBrightnessControl(String token) async =>
      const NativeSuccess<void>();
}
