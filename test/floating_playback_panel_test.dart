import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/widgets/app_entry_ink_well.dart';
import 'package:doujin_audio/core/widgets/async_cover_image.dart';
import 'package:doujin_audio/core/widgets/marquee_text.dart';
import 'package:doujin_audio/core/widgets/drag_only_scrollbar.dart';
import 'package:doujin_audio/features/player/application/audio_state_services.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/domain/playback_queue.dart';
import 'package:doujin_audio/features/player/presentation/floating_playback_panel.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_progress_widgets.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';

void main() {
  testWidgets(
    'capsule follows hover, drag, subtitles and the selected session',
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
      final resizeRequests = <int>[];
      final dragging = ValueNotifier(false);
      addTearDown(dragging.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 184);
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

      var windowDrags = 0;
      await tester.pumpWidget(
        buildAppRuntimeTestApp(
          runtimeGraph: graph,
          languageProvider: language,
          subtitleService: subtitles,
          child: FloatingPlaybackPanel(
            dragArea: (child) => Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (_) => windowDrags++,
              child: child,
            ),
            restore: () {},
            close: () {},
            dragging: dragging,
            resize: (expanded) async {
              resizeRequests.add(expanded);
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('rain'), findsOneWidget);
      final cover = find.byType(AsyncLocalCoverImage);
      expect(tester.getSize(cover), const Size.square(38));
      final idleProgress = find.byType(CircularProgressIndicator);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(tester.getRect(idleProgress), tester.getRect(cover).inflate(4));
      expect(
        tester.widget<CircularProgressIndicator>(idleProgress).value,
        3 / 60,
      );
      expect(
        find.ancestor(of: cover, matching: find.byType(ClipOval)),
        findsOneWidget,
      );
      expect(tester.getCenter(cover).dy, 28);
      expect(find.byType(SessionProgressBar), findsNothing);
      expect(find.text('00:03'), findsOneWidget);
      await tester.tapAt(const Offset(100, 24));
      expect(windowDrags, 1);
      final rain = service.sessions['rain']!;
      rain.setOptimisticPosition(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CircularProgressIndicator>(idleProgress).value,
        11 / 60,
      );
      expect(find.text('Subtitle cue'), findsOneWidget);
      final titleRect = tester.getRect(find.text('rain'));
      final cueRect = tester.getRect(find.text('Subtitle cue'));
      expect(titleRect.left, cueRect.left);
      expect(titleRect.bottom, lessThan(cueRect.top));
      expect(cueRect.bottom, lessThanOrEqualTo(51));
      rain.setOptimisticPosition(const Duration(seconds: 17));
      await tester.pump(const Duration(milliseconds: 64));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text(longCue), findsOneWidget);
      final cueViewport = find.ancestor(
        of: find.text(longCue),
        matching: find.byType(MarqueeText),
      );
      final elapsed = tester.getRect(find.text('00:17'));
      expect(elapsed.left - tester.getRect(cueViewport).right, closeTo(8, 0.1));
      expect(elapsed.right, closeTo(308, 0.1));
      expect(tester.getRect(find.text('rain')), titleRect);
      rain.setOptimisticPosition(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.text('rain')).dy, closeTo(28, 0.5));
      final mouse = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      const outside = Offset(350, 180);
      await mouse.addPointer(location: outside);
      await mouse.moveTo(const Offset(150, 25));
      await tester.pumpAndSettle();
      expect(resizeRequests.last, 184);
      expect(idleProgress, findsNothing);
      final progressBar = find.byType(SessionProgressBar);
      expect(progressBar, findsOneWidget);
      await mouse.moveTo(outside);
      await tester.pump(const Duration(milliseconds: 270));
      expect(progressBar, findsOneWidget);
      dragging.value = true;
      await tester.pump(const Duration(seconds: 1));
      expect(progressBar, findsOneWidget);
      dragging.value = false;
      await tester.pump(const Duration(milliseconds: 310));
      await tester.pumpAndSettle();
      expect(resizeRequests.last, 56);
      expect(progressBar, findsNothing);
      await mouse.moveTo(const Offset(150, 25));
      await tester.pumpAndSettle();
      final semantics = tester.ensureSemantics();
      final rewind = find.widgetWithIcon(IconButton, Icons.replay_5_rounded);
      final forward = find.widgetWithIcon(IconButton, Icons.forward_5_rounded);
      final collapse = find.widgetWithIcon(IconButton, Icons.subtitles_rounded);
      expect(find.bySemanticsLabel(language.tr('rewind_5s')), findsOneWidget);
      await mouse.moveTo(tester.getCenter(rewind));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(language.tr('rewind_5s')), findsOneWidget);
      expect(find.byType(Tooltip), findsWidgets);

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
      expect(tester.getCenter(playButton).dx, 160);
      expect(tester.getCenter(rewind).dx + tester.getCenter(forward).dx, 320);
      expect(find.byType(Tooltip), findsWidgets);

      final slider = find.byType(Slider);
      double? trackHeight() =>
          SliderTheme.of(tester.element(slider)).trackHeight;
      expect(trackHeight(), 3);
      await mouse.moveTo(tester.getCenter(slider));
      await tester.pumpAndSettle();
      expect(playFill(), playColors.primary);
      expect(trackHeight(), 5);
      expect(find.text('00:30'), findsOneWidget);
      expect(service.sessions['rain']?.position, const Duration(seconds: 3));
      await mouse.down(tester.getCenter(slider));
      await mouse.moveTo(outside);
      await tester.pump(const Duration(milliseconds: 600));
      expect(progressBar, findsOneWidget);
      await mouse.moveTo(tester.getCenter(slider));
      await mouse.up();
      await tester.pumpAndSettle();
      expect(windowDrags, 1);
      rain.setOptimisticPosition(const Duration(seconds: 3));
      await mouse.moveTo(const Offset(130, 8));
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

      expect(windowDrags, 1);
      final volume = find.widgetWithIcon(IconButton, Icons.volume_up_rounded);
      final panel = tester.getRect(find.byType(FloatingPlaybackPanel));
      final subtitleRect = tester.getRect(collapse);
      final volumeRect = tester.getRect(volume);
      expect(subtitleRect.right, closeTo(panel.right - 12, 0.1));
      expect(subtitleRect.bottom, closeTo(panel.bottom - 7, 0.1));
      expect(volumeRect.centerRight, subtitleRect.centerLeft);
      expect(find.text('100'), findsNothing);
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(30, 60),
          scrollDelta: Offset(0, -120),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('105%'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1100));
      expect(find.textContaining('105%'), findsNothing);
      await mouse.moveTo(tester.getCenter(volume));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsNWidgets(2));
      expect(find.text('105%'), findsOneWidget);
      await tester.tap(volume.last);
      await tester.pumpAndSettle();
      expect(rain.volume, 0);
      await tester.tap(find.byIcon(Icons.volume_off_rounded).last);
      await tester.pumpAndSettle();
      expect(find.text('105%'), findsOneWidget);
      expect(service.sessions['sea']!.volume, 1);
      await mouse.moveTo(const Offset(130, 8));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsOneWidget);
      rain.setOptimisticPosition(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      expect(find.text('Subtitle cue'), findsOneWidget);
      await tester.tap(collapse);
      await tester.pumpAndSettle();
      expect(find.text('Subtitle cue'), findsNothing);
      final expand = find.widgetWithIcon(
        IconButton,
        Icons.subtitles_off_rounded,
      );
      await mouse.moveTo(outside);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.text('rain'), findsOneWidget);
      expect(progressBar, findsNothing);
      await mouse.moveTo(const Offset(150, 25));
      await tester.pumpAndSettle();
      await tester.tap(expand);
      await tester.pumpAndSettle();
      expect(find.text('Subtitle cue'), findsOneWidget);
      rain.setOptimisticPosition(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      final sessionMenu = find.text(
        language.tr('floating_playback_session_count', {'count': 2}),
      );
      Finder menuRow(String label) => find.ancestor(
        of: find.text(label),
        matching: find.byType(AppEntryInkWell),
      );
      await tester.tap(sessionMenu);
      await tester.pumpAndSettle();
      expect(resizeRequests.last, 184);
      await mouse.moveTo(outside);
      await tester.pump(const Duration(milliseconds: 600));
      expect(progressBar, findsNothing);
      await mouse.moveTo(const Offset(130, 8));
      final unnamedWork = language.tr('my_untitled_work');
      expect(menuRow('Work'), findsOneWidget);
      expect(menuRow('rain'), findsNothing);
      expect(menuRow('sea'), findsNothing);
      expect(tester.getSize(menuRow(unnamedWork)).height, 32);
      expect(tester.widget<Text>(find.text(unnamedWork)).maxLines, 1);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      expect(find.byIcon(Icons.pause_rounded), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(menuRow(unnamedWork), findsNothing);
      expect(resizeRequests.last, 184);
      expect(find.text('rain'), findsOneWidget);

      await tester.tap(sessionMenu);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(
        tester.getCenter(menuRow('Work')).dy <
                tester.getCenter(menuRow(unnamedWork)).dy
            ? LogicalKeyboardKey.arrowDown
            : LogicalKeyboardKey.arrowUp,
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('sea'), findsOneWidget);
      expect(tester.widget<IconButton>(expand).onPressed, isNull);
      expect(
        find.bySemanticsLabel(language.tr('no_subtitle_for_track')),
        findsOneWidget,
      );
      final previous = find.widgetWithIcon(
        IconButton,
        Icons.skip_previous_rounded,
      );
      expect(tester.widget<IconButton>(previous).onPressed, isNull);
      await tester.tap(forward);
      await tester.pump();
      expect(service.sessions['sea']?.position, const Duration(seconds: 8));
      expect(tester.widget<IconButton>(previous).onPressed, isNotNull);
      expect(service.sessions['rain']?.position, const Duration(seconds: 5));

      await tester.tap(sessionMenu);
      await tester.pumpAndSettle();
      await tester.tap(menuRow('Work'));
      await tester.pumpAndSettle();
      final switchAudio = find.byIcon(Icons.queue_music_rounded);
      expect(
        tester.getCenter(switchAudio).dx,
        lessThan(tester.getCenter(rewind).dx),
      );
      await tester.tap(collapse);
      await tester.pumpAndSettle();
      await tester.tap(switchAudio);
      await tester.pumpAndSettle();
      expect(find.byType(DragOnlyScrollbar), findsOneWidget);
      expect(
        tester.getRect(find.byType(ListView)).bottom,
        lessThanOrEqualTo(184),
      );
      final longLabel = tester.widget<Text>(find.text(longTitle));
      expect(longLabel.maxLines, 1);
      expect(longLabel.overflow, TextOverflow.ellipsis);
      final firstRow = tester.getRect(menuRow(longTitle));
      expect(firstRow.left, 10);
      expect(firstRow.right, 310);
      final gain = rain.volume;
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: firstRow.center,
          scrollDelta: const Offset(0, 120),
        ),
      );
      await tester.pumpAndSettle();
      expect(rain.volume, gain);
      await tester.tapAt(tester.getCenter(find.text('rain').first));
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
      expect(tester.getSize(lastTrack).height, 32);
      expect(tester.getRect(lastTrack).width, closeTo(300, 0.01));
      await tester.tap(lastTrack);
      await tester.pumpAndSettle();
      await tester.pump(PlaybackSession.loadingIndicatorThreshold);
      expect(find.text(lastTitle), findsOneWidget);
      expect(find.byType(MarqueeText), findsWidgets);
      expect(
        service.sessions['rain']?.currentTrackPath,
        PathMatcher.normalize('/audio/chapter-9.mp3'),
      );
      expect(service.sessions['rain']?.currentQueueIndex, 9);
      await tester.tap(switchAudio);
      await tester.pumpAndSettle();
      expect(lastTrack.hitTestable(), findsOneWidget);
      await tester.tap(find.byIcon(Icons.chevron_left_rounded));
      await tester.pumpAndSettle();
      expect(progressBar, findsOneWidget);
      expect(resizeRequests, everyElement(lessThanOrEqualTo(184)));
      expect(service.sessions['rain']?.playbackRequested, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await mouse.removePointer();
      semantics.dispose();
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'floating panel follows light, dark, pure black, high contrast and app accent',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final service = PlaybackSessionService();
      final graph = createTestRuntimeGraph(playbackService: service);
      final language = AppLanguageProvider();
      final dragging = ValueNotifier(false);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 184);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(dragging.dispose);
      addTearDown(language.dispose);
      addTearDown(() => unawaited(graph.runtime.dispose()));

      service.registerSession(
        PlaybackSession(
            id: 'theme-check',
            currentTrackPath: '/audio/theme-check.mp3',
            loopMode: SessionLoopMode.single,
            nonSingleLoopMode: SessionLoopMode.single,
            volume: 1,
            createdAt: DateTime(2026),
            state: const PlayerState(false, ProcessingState.ready),
            isTemporary: true,
          )
          ..setOptimisticDuration(const Duration(minutes: 1))
          ..setOptimisticPosition(const Duration(seconds: 10)),
      );

      final themeProvider = ThemeProvider(
        loadPersistedState: false,
        preferenceWriter: (_, _) async => true,
      );
      addTearDown(themeProvider.dispose);
      await themeProvider.setAppThemeColor(ThemeAccentPreset.teal);

      Future<void> pumpWith({
        required Brightness brightness,
        bool pureBlack = false,
        bool highContrast = false,
      }) async {
        await themeProvider.setPureBlackTheme(pureBlack);
        final appTheme = themeProvider.themeFor(
          brightness,
          highContrast: highContrast,
        );
        await tester.pumpWidget(
          buildAppRuntimeTestApp(
            runtimeGraph: graph,
            languageProvider: language,
            child: Theme(
              data: appTheme,
              child: Builder(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    size: const Size(320, 184),
                    highContrast: highContrast,
                  ),
                  child: FloatingPlaybackPanel(
                    dragArea: (child) => child,
                    restore: () {},
                    close: () {},
                    dragging: dragging,
                    resize: (_) async => true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final panelMaterial = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(FloatingPlaybackPanel),
                matching: find.byType(Material),
              )
              .first,
        );
        final expectedSurface = pureBlack && brightness == Brightness.dark
            ? appTheme.colorScheme.surface
            : appFloatingSurfaceColor(appTheme.colorScheme);
        expect(panelMaterial.color, expectedSurface);

        final progress = tester.widget<CircularProgressIndicator>(
          find.byType(CircularProgressIndicator),
        );
        expect(progress.color, appTheme.colorScheme.primary);
      }

      await pumpWith(brightness: Brightness.light);
      await pumpWith(brightness: Brightness.dark);
      await pumpWith(brightness: Brightness.dark, pureBlack: true);
      await pumpWith(brightness: Brightness.light, highContrast: true);
      final mouse = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      await mouse.addPointer(location: const Offset(350, 200));
      await mouse.moveTo(const Offset(150, 24));
      await tester.pumpAndSettle();
      for (final scale in [1.0, 1.25, 1.5, 2.0]) {
        tester.view.devicePixelRatio = scale;
        tester.view.physicalSize = const Size(320, 184) * scale;
        await tester.pumpAndSettle();
        expect(
          tester.getSize(find.byType(FloatingPlaybackPanel)),
          const Size(320, 184),
        );
        expect(
          tester.getCenter(find.byIcon(Icons.play_arrow_rounded)).dx,
          closeTo(160, 1),
        );
        expect(
          tester.getBottomRight(find.byIcon(Icons.subtitles_off_rounded)).dy,
          lessThan(184),
        );
        expect(tester.takeException(), isNull);
      }
      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'idle floating panel stays compact on hover, single-session title aligns with artwork, and slider drag hides duplicate volume hint',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final service = PlaybackSessionService();
      final graph = createTestRuntimeGraph(playbackService: service);
      final language = AppLanguageProvider();
      final dragging = ValueNotifier(false);
      final resizeRequests = <int>[];
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 184);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(dragging.dispose);
      addTearDown(language.dispose);
      addTearDown(() => unawaited(graph.runtime.dispose()));

      await tester.pumpWidget(
        buildAppRuntimeTestApp(
          runtimeGraph: graph,
          languageProvider: language,
          child: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 184),
              textScaler: TextScaler.linear(1.8),
            ),
            child: FloatingPlaybackPanel(
              dragArea: (child) => child,
              restore: () {},
              close: () {},
              dragging: dragging,
              resize: (height) async {
                resizeRequests.add(height);
                return true;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final mouse = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      await mouse.addPointer(location: const Offset(350, 180));
      await mouse.moveTo(const Offset(160, 28));
      await tester.pumpAndSettle();

      // Idle hover keeps the 56px capsule and exposes restore/close inline.
      expect(resizeRequests, isEmpty);
      expect(find.byIcon(Icons.north_east_rounded), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);
      expect(
        tester.getCenter(find.byIcon(Icons.close_rounded)).dy,
        closeTo(28, 1),
      );
      expect(tester.takeException(), isNull);

      // Register a single session and verify left-aligned title and non-redundant volume slider.
      service.registerSession(
        PlaybackSession(
            id: 'solo',
            currentTrackPath: '/audio/solo.mp3',
            loopMode: SessionLoopMode.single,
            nonSingleLoopMode: SessionLoopMode.single,
            volume: 1,
            createdAt: DateTime(2026),
            state: const PlayerState(false, ProcessingState.ready),
            isTemporary: true,
          )
          ..setOptimisticDuration(const Duration(minutes: 1))
          ..setOptimisticPosition(const Duration(seconds: 5)),
      );
      await tester.pumpAndSettle();
      expect(resizeRequests.last, 184);

      final frameBorderBox = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey<String>('floating_player_frame_border')),
      );
      expect(frameBorderBox.position, DecorationPosition.foreground);
      final frameDecoration = frameBorderBox.decoration as BoxDecoration;
      final frameBorder = frameDecoration.border! as Border;
      expect(frameBorder.top.width, 1.5);
      expect(frameBorder.top.color.a, greaterThanOrEqualTo(0.4));
      expect(frameDecoration.borderRadius, BorderRadius.circular(22));

      expect(tester.getTopLeft(find.text('solo')).dx, closeTo(60, 1));

      final volumeButton = find.widgetWithIcon(
        IconButton,
        Icons.volume_up_rounded,
      );
      await tester.tap(volumeButton);
      await tester.pumpAndSettle();
      final volumeSlider = find.byType(Slider).last;
      await tester.drag(volumeSlider, const Offset(-30, 0));
      await tester.pumpAndSettle();
      // Volume popup shows the numeric readout directly without a duplicate top hint pill.
      expect(find.textContaining(language.tr('volume')), findsNothing);
      expect(tester.takeException(), isNull);

      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}
