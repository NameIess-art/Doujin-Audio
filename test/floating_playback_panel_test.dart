import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/widgets/app_entry_ink_well.dart';
import 'package:doujin_audio/core/widgets/async_cover_image.dart';
import 'package:doujin_audio/core/widgets/marquee_text.dart';
import 'package:doujin_audio/features/player/application/audio_state_services.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/domain/playback_queue.dart';
import 'package:doujin_audio/features/player/presentation/floating_playback_panel.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_progress_widgets.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_background.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';

void main() {
  testWidgets(
    'compact controls target the selected session and fit with subtitles collapsed',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final service = PlaybackSessionService();
      final graph = createTestRuntimeGraph(playbackService: service);
      final language = AppLanguageProvider();
      final coverPath = (await tester.runAsync(() async {
        final directory = await createTempTestDir('floating-cover-');
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawColor(Colors.green, ui.BlendMode.src);
        final picture = recorder.endRecording();
        final image = await picture.toImage(48, 36);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        picture.dispose();
        final file = File('${directory.path}/cover.png');
        await file.writeAsBytes(png!.buffer.asUint8List());
        return file.path;
      }))!;
      const longTitle =
          'A chapter title that is much too long for the floating player menu';
      const lastTitle =
          'The final chapter has a very long audio title that needs both lines '
          'of the floating player and still cannot fit the full name';
      const longCue =
          'A long subtitle line should keep moving horizontally until the last words are visible.';
      final subtitles = PlaybackSubtitleService(
        trackResolver: (_) => null,
        subtitleLoader: (path, _) async =>
            PathMatcher.equalsNormalized(path, '/audio/rain.mp4')
            ? SubtitleTrack(
                sourcePath: 'rain.srt',
                cues: const [
                  SubtitleCue(
                    start: Duration(seconds: 10),
                    end: Duration(seconds: 15),
                    text: 'Subtitle cue',
                  ),
                  SubtitleCue(
                    start: Duration(seconds: 16),
                    end: Duration(seconds: 25),
                    text:
                        'A long subtitle line should keep moving horizontally\n'
                        'until the last words are visible.',
                  ),
                ],
              )
            : null,
      );
      final resizeRequests = <bool>[];
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 176);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(language.dispose);
      addTearDown(subtitles.dispose);
      addTearDown(() => unawaited(graph.runtime.dispose()));

      for (final id in ['rain', 'sea']) {
        final trackPath = id == 'rain' ? '/audio/rain.mp4' : '/audio/sea.mp3';
        final queue = id == 'rain'
            ? PlaybackQueueDefinition(
                name: 'Queue',
                entries: [
                  for (final (label, path) in [
                    ('rain', trackPath),
                    for (var track = 1; track <= 9; track++)
                      (
                        switch (track) {
                          1 => longTitle,
                          9 => lastTitle,
                          _ => 'chapter $track',
                        },
                        '/audio/chapter-$track.mp3',
                      ),
                  ])
                    PlaybackQueueEntry(
                      id: label,
                      kind: PlaybackQueueEntryKind.track,
                      title: label,
                      tracks: [
                        MusicTrack(
                          path: path,
                          displayName: label,
                          groupKey: '/audio',
                          groupTitle: 'Work',
                          groupSubtitle: '',
                          isSingle: true,
                          manualCoverPath: label == 'rain' ? coverPath : null,
                        ),
                      ],
                    ),
                ],
              )
            : null;
        service.registerSession(
          PlaybackSession(
              id: id,
              currentTrackPath: trackPath,
              loopMode: SessionLoopMode.single,
              nonSingleLoopMode: SessionLoopMode.single,
              volume: 1,
              createdAt: DateTime(2026),
              state: const PlayerState(false, ProcessingState.ready),
              isTemporary: id == 'rain',
              playbackQueue: queue,
            )
            ..setOptimisticDuration(const Duration(minutes: 1))
            ..setOptimisticPosition(const Duration(seconds: 3)),
        );
      }

      await tester.pumpWidget(
        buildAppRuntimeTestApp(
          runtimeGraph: graph,
          languageProvider: language,
          subtitleService: subtitles,
          child: FloatingPlaybackPanel(
            dragArea: (child) => child,
            restore: () {},
            close: () {},
            resizeForSubtitles: (expanded) async {
              resizeRequests.add(expanded);
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('rain'), findsOneWidget);
      final cover = find.byType(AsyncLocalCoverImage);
      final coverSize = tester.getSize(cover);
      expect(coverSize.aspectRatio, closeTo(4 / 3, 0.001));
      expect(tester.widget<AsyncLocalCoverImage>(cover).fit, BoxFit.cover);
      final progressBar = find.byType(SessionProgressBar);
      final background = find.byType(SessionDetailBlurredCoverSurface);
      Color primary() =>
          Theme.of(tester.element(progressBar)).colorScheme.primary;
      bool hasArtworkColor() =>
          primary().g > primary().r && primary().g > primary().b;
      for (var frame = 0; frame < 80; frame++) {
        if (background.evaluate().isNotEmpty && hasArtworkColor()) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pumpAndSettle();
      }
      expect(background, findsOneWidget);
      expect(tester.getSize(background), const Size(320, 176));
      expect(hasArtworkColor(), isTrue);
      final shortTitle = find.text('rain');
      final singleLineHeight = tester.getSize(shortTitle).height;
      expect(find.text('Work'), findsNothing);
      expect(find.byType(MarqueeText), findsNothing);
      final subtitleBackground = find.byKey(
        const ValueKey('floating_subtitle_panel'),
      );
      expect(subtitleBackground, findsOneWidget);
      expect(find.text('Subtitle cue'), findsNothing);
      resizeRequests.clear();
      final semantics = tester.ensureSemantics();
      final rewind = find.widgetWithIcon(IconButton, Icons.replay_5_rounded);
      final forward = find.widgetWithIcon(IconButton, Icons.forward_5_rounded);
      final collapse = find.widgetWithIcon(
        IconButton,
        Icons.closed_caption_rounded,
      );
      expect(find.bySemanticsLabel(language.tr('rewind_5s')), findsOneWidget);
      final mouse = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      await mouse.addPointer(location: tester.getCenter(rewind));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(language.tr('rewind_5s')), findsNothing);
      expect(find.byType(Tooltip), findsNothing);

      final playIcon = find.byIcon(Icons.play_arrow_rounded);
      final playButton = find.widgetWithIcon(
        IconButton,
        Icons.play_arrow_rounded,
      );
      final playSurface = find.descendant(
        of: playButton,
        matching: find.byType(Material),
      );
      Color? playFill() => tester.widget<Material>(playSurface).color;
      Color? playIconColor() => IconTheme.of(tester.element(playIcon)).color;
      final playColors = Theme.of(tester.element(playIcon)).colorScheme;
      expect(playFill(), playColors.primary);
      expect(playIconColor(), playColors.onPrimary);
      await mouse.moveTo(tester.getCenter(playButton));
      await tester.pumpAndSettle();
      expect(playIconColor(), playColors.onPrimary);
      expect(playFill(), isNot(playColors.primary));
      expect(find.byType(Tooltip), findsNothing);

      final slider = find.byType(Slider);
      double? trackHeight() =>
          SliderTheme.of(tester.element(slider)).trackHeight;
      expect(trackHeight(), 3);
      await mouse.moveTo(tester.getCenter(slider));
      await tester.pumpAndSettle();
      expect(playFill(), playColors.primary);
      expect(trackHeight(), greaterThan(3));
      expect(find.text('00:30'), findsOneWidget);
      expect(service.sessions['rain']?.position, const Duration(seconds: 3));
      await mouse.removePointer();
      await tester.pumpAndSettle();
      expect(find.text('00:30'), findsNothing);
      expect(trackHeight(), 3);
      expect(
        tester.getCenter(collapse).dx,
        greaterThan(tester.getCenter(forward).dx),
      );
      await tester.tap(rewind);
      expect(service.sessions['rain']?.position, Duration.zero);
      await tester.tap(forward);
      expect(service.sessions['rain']?.position, const Duration(seconds: 5));

      final rain = service.sessions['rain']!;
      final volume = find.widgetWithIcon(IconButton, Icons.volume_up_rounded);
      expect(find.text('100'), findsOneWidget);
      final volumeCenter = tester.getCenter(volume);
      Future<void> scrollVolume(double dy) async {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: volumeCenter,
            scrollDelta: Offset(0, dy),
          ),
        );
        await tester.pumpAndSettle();
      }

      await scrollVolume(-120);
      expect(find.text('105'), findsOneWidget);
      await tester.tap(find.text('105'));
      await tester.pumpAndSettle();
      expect(rain.volume, 0);
      expect(find.text('0'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.volume_off_rounded));
      await tester.pumpAndSettle();
      expect(find.text('105'), findsOneWidget);
      await scrollVolume(120);
      expect(rain.volume, 1);
      expect(service.sessions['sea']!.volume, 1);
      final subtitleHeight = tester.getSize(subtitleBackground).height;
      expect(subtitleHeight, lessThanOrEqualTo(26));
      final subtitleViewport = find.descendant(
        of: subtitleBackground,
        matching: find.byType(Scrollable),
      );
      rain.setOptimisticPosition(const Duration(seconds: 11));
      await tester.pump(const Duration(milliseconds: 64));
      expect(find.text('Subtitle cue'), findsOneWidget);
      expect(subtitleViewport, findsNothing);
      rain.setOptimisticPosition(const Duration(seconds: 17));
      await tester.pump(const Duration(milliseconds: 64));
      expect(find.text(longCue), findsOneWidget);
      expect(tester.getSize(subtitleBackground).height, subtitleHeight);
      final marquee = tester.state<ScrollableState>(subtitleViewport);
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pump(const Duration(milliseconds: 100));
      expect(marquee.position.pixels, greaterThan(0));
      rain.setOptimisticPosition(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      List<Rect> upperControlBounds() => [
        tester.getRect(
          find.widgetWithIcon(IconButton, Icons.north_east_rounded),
        ),
        tester.getRect(shortTitle),
        tester.getRect(find.byType(Slider)),
        tester.getRect(forward),
      ];
      final initialBounds = upperControlBounds();
      await tester.tap(collapse);
      await tester.pump();
      expect(upperControlBounds(), initialBounds);
      await tester.pumpAndSettle();
      expect(subtitleBackground, findsNothing);
      expect(upperControlBounds(), initialBounds);
      final expand = find.widgetWithIcon(
        IconButton,
        Icons.closed_caption_outlined,
      );
      await tester.tap(expand);
      await tester.pump();
      expect(upperControlBounds(), initialBounds);
      await tester.pumpAndSettle();
      expect(subtitleBackground, findsOneWidget);
      expect(upperControlBounds(), initialBounds);
      expect(resizeRequests, [false, true]);

      final sessionMenu = find.text(
        language.tr('floating_playback_session_count', {'count': 2}),
      );
      Finder menuRow(String label) => find.ancestor(
        of: find.text(label),
        matching: find.byType(AppEntryInkWell),
      );
      await tester.tap(sessionMenu);
      await tester.pumpAndSettle();
      final unnamedWork = language.tr('my_untitled_work');
      expect(menuRow('Work'), findsOneWidget);
      expect(menuRow('rain'), findsNothing);
      expect(menuRow('sea'), findsNothing);
      expect(tester.getSize(menuRow(unnamedWork)).height, 30);
      expect(tester.widget<Text>(find.text(unnamedWork)).maxLines, 1);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      expect(find.byIcon(Icons.pause_rounded), findsNothing);
      await tester.tapAt(
        Offset(308, tester.getCenter(menuRow(unnamedWork)).dy),
        kind: ui.PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(menuRow(unnamedWork), findsNothing);
      expect(find.text('rain'), findsOneWidget);

      await tester.tap(sessionMenu);
      await tester.pumpAndSettle();
      await tester.tap(menuRow(unnamedWork));
      await tester.pumpAndSettle();
      expect(find.text('sea'), findsOneWidget);
      expect(tester.widget<IconButton>(expand).onPressed, isNull);
      expect(
        find.bySemanticsLabel(language.tr('no_subtitle_for_track')),
        findsOneWidget,
      );
      expect(subtitleBackground, findsNothing);
      expect(background, findsNothing);
      expect(resizeRequests, [false, true, false]);
      await tester.tap(forward);
      expect(service.sessions['sea']?.position, const Duration(seconds: 8));
      expect(service.sessions['rain']?.position, const Duration(seconds: 5));

      await tester.tap(sessionMenu);
      await tester.pumpAndSettle();
      await tester.tap(menuRow('Work'));
      await tester.pumpAndSettle();
      expect(subtitleBackground, findsOneWidget);
      expect(resizeRequests, [false, true, false, true]);
      final switchAudio = find.widgetWithIcon(
        IconButton,
        Icons.queue_music_rounded,
      );
      expect(
        tester.getCenter(switchAudio).dx,
        lessThan(tester.getCenter(rewind).dx),
      );
      await tester.tap(collapse);
      await tester.pumpAndSettle();
      await tester.tap(switchAudio);
      await tester.pumpAndSettle();
      expect(find.byType(Scrollbar), findsNothing);
      expect(tester.getRect(find.byType(ListView)).bottom, lessThan(154));
      final longLabel = tester.widget<Text>(find.text(longTitle));
      expect(longLabel.maxLines, 1);
      expect(longLabel.overflow, TextOverflow.ellipsis);
      final firstRow = tester.getRect(menuRow(longTitle));
      expect(firstRow.left, 6);
      expect(firstRow.right, 296);
      await tester.tapAt(
        Offset(308, firstRow.center.dy),
        kind: ui.PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(menuRow(longTitle), findsNothing);
      expect(find.text('rain'), findsOneWidget);

      await tester.tap(switchAudio);
      await tester.pumpAndSettle();
      final lastTrack = menuRow(lastTitle);
      await tester.scrollUntilVisible(
        lastTrack,
        90,
        scrollable: find.descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(lastTrack).height, 30);
      expect(tester.getRect(lastTrack).width, closeTo(290, 0.01));
      await tester.tap(lastTrack);
      await tester.pumpAndSettle();
      await tester.pump(PlaybackSession.loadingIndicatorThreshold);
      final selectedTitle = find.text(lastTitle);
      final paragraph = tester.renderObject<RenderParagraph>(selectedTitle);
      expect(paragraph.maxLines, 2);
      expect(paragraph.overflow, TextOverflow.ellipsis);
      expect(paragraph.didExceedMaxLines, isTrue);
      expect(paragraph.size.height, greaterThan(singleLineHeight));
      expect(paragraph.size.height, lessThanOrEqualTo(coverSize.height));
      expect(find.byType(MarqueeText), findsNothing);
      expect(
        service.sessions['rain']?.currentTrackPath,
        PathMatcher.normalize('/audio/chapter-9.mp3'),
      );
      expect(service.sessions['rain']?.currentQueueIndex, 9);
      expect(find.text('10 / 10'), findsNothing);
      expect(service.sessions['rain']?.playbackRequested, isFalse);
      expect(subtitleBackground, findsNothing);
      expect(resizeRequests, [false, true, false, true, false]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      semantics.dispose();
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}
