import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:doujin_audio/app/presentation/app_orientation_controller.dart';
import 'package:doujin_audio/app/presentation/app_presentation_providers.dart';
import 'package:doujin_audio/app/presentation/windows_window_title_bar.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/cover_image_resolution.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/platform/notifications_platform_service.dart';
import 'package:doujin_audio/core/ui/cover_image_retention.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/widgets/async_cover_image.dart';
import 'package:doujin_audio/core/widgets/marquee_text.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/playback_notification_service.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/presentation/active_session_carousel.dart';
import 'package:doujin_audio/features/player/presentation/playback_providers.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_cover_transition.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_background.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_scaffold.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_theme.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_subtitle_menu_sheet.dart';
import 'package:doujin_audio/features/player/presentation/playlist/timeline_subtitle_view.dart';
import 'package:doujin_audio/features/player/domain/playback_queue.dart';
import 'package:doujin_audio/features/player/presentation/playlist_tab.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';

class _ResolvedCoverCache extends CoverArtworkCacheService {
  _ResolvedCoverCache([this.path = '/covers/detail.png'])
    : super(libraryService: LibraryService());

  String? path;

  @override
  String? resolvedForPlaybackTrack(MusicTrack? track, {String? trackPath}) =>
      path;

  @override
  Future<String?> futureForPlaybackTrack(
    MusicTrack? track, {
    String? trackPath,
  }) => SynchronousFuture<String?>(path);
}

class _SubtitlePresenceService extends PlaybackSubtitleService {
  _SubtitlePresenceService() : super(trackResolver: (_) => null);

  final Set<String> _knownPaths = {};

  @override
  bool hasKnownSubtitle(String trackPath) => _knownPaths.contains(trackPath);

  @override
  bool hasResult(String trackPath) => true;

  void publish(String trackPath, {bool present = true, bool notify = true}) {
    if (present) {
      _knownPaths.add(trackPath);
    } else {
      _knownPaths.remove(trackPath);
    }
    if (notify) notifyListeners();
  }
}

Future<void> _waitForBackgroundCover(WidgetTester tester) async {
  for (var frame = 0; frame < 50; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (find.byType(SessionDetailBlurredCoverSurface).evaluate().isNotEmpty) {
      return;
    }
  }
  fail('The decoded background did not appear');
}

class _ReturnPagePaintProbe extends CustomPainter {
  const _ReturnPagePaintProbe(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) => onPaint();

  @override
  bool shouldRepaint(_ReturnPagePaintProbe oldDelegate) => false;
}

void main() {
  testWidgets(
    'detail defers cold credits and paints the return page before fading out',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      UiInteractionCoordinator.instance.resetForTest();
      addTearDown(UiInteractionCoordinator.instance.resetForTest);

      final fixture = AppRuntimeWidgetTestFixture(
        providedNotificationService: PlaybackNotificationService(
          notificationsPlatformService: NotificationsPlatformService(
            isWindowsOverride: false,
          ),
        ),
      );
      addTearDown(fixture.dispose);
      final track = testMusicTrack(
        name: 'Cold credits',
        path: '/music/cold/track.mp3',
        groupKey: '/music/cold',
        groupTitle: 'Cold',
      );
      final remoteTrack = testMusicTrack(
        name: 'Remote audio name',
        path: 'https://example.com/media/second.mp3',
        groupKey: 'remote-work',
        groupTitle: 'Remote work title',
      ).copyWith(
        remoteMetadataKind: MusicTrack.remoteMetadataKindAsmrOne,
        remoteMetadata: const {
          'title': 'Remote work title',
          'circle': 'Remote credits',
        },
      );
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(
        track,
        customQueueTracks: [track, remoteTrack],
      );
      addTearDown(session.shutdown);
      void publishSession() => fixture.playbackService.syncSlice(
        activeSessions: [session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );
      publishSession();
      final target = fixture.library.audioDetailTargetForTrack(track);
      var creditReads = 0;
      final route = SessionDetailRoute(sessionId: session.id);
      const homeKey = ValueKey('coverless_detail_home');
      final returnPaints = <AnimationStatus>[];
      await tester.pumpWidget(
        fixture.build(
          Scaffold(
            key: homeKey,
            body: CustomPaint(
              painter: _ReturnPagePaintProbe(() {
                if (route.animation case final animation?) {
                  returnPaints.add(animation.status);
                }
              }),
              child: const SizedBox.expand(),
            ),
          ),
          overrides: [
            libraryDetailForTargetProvider(target).overrideWith((_) {
              creditReads++;
              return AudioDetail.empty(target).copyWith(
                workTitle: 'Album work title',
                circleName: 'Credits',
              );
            }),
          ],
        ),
      );
      final navigator = Navigator.of(tester.element(find.byKey(homeKey)));
      unawaited(navigator.push(route));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(route.animation!.status, AnimationStatus.forward);
      expect(creditReads, 0);
      expect(find.byType(SessionDetailBlurredCoverSurface), findsNothing);

      await tester.pumpAndSettle();
      expect(creditReads, 1);
      expect(find.text('Credits'), findsOneWidget);
      final heading = find.byKey(ValueKey('title_marquee_${session.id}'));
      expect(tester.widget<MarqueeText>(heading).text, 'Cold credits');

      session
        ..currentQueueIndex = 1
        ..currentTrackPath = remoteTrack.path;
      publishSession();
      await tester.pumpAndSettle();
      expect(tester.widget<MarqueeText>(heading).text, 'Remote audio name');
      expect(find.text('Remote credits'), findsOneWidget);
      expect(find.byType(SessionDetailBlurredCoverSurface), findsNothing);
      returnPaints.clear();
      tester
          .renderObject<RenderCustomPaint>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is CustomPaint && widget.painter is _ReturnPagePaintProbe,
              skipOffstage: false,
            ),
          )
          .markNeedsPaint();
      final closing = route.requestClose();
      await Future<void>.value();
      expect(route.animation!.status, AnimationStatus.completed);
      expect(returnPaints, isEmpty);
      for (var i = 0; i < 3 && route.animation!.isCompleted; i++) {
        await tester.pump();
      }
      expect(returnPaints, contains(AnimationStatus.completed));
      expect(route.animation!.status, AnimationStatus.reverse);
      await closing;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final detailContent = find.byKey(
        const ValueKey('session_detail_content_cache'),
      );
      expect(tester.getTopLeft(detailContent).dy, closeTo(0, 0.1));
      final exitFade = tester.widget<FadeTransition>(
        find
            .ancestor(
              of: detailContent,
              matching: find.byType(AppPreparedFadeTransition),
            )
            .first,
      );
      expect(exitFade.opacity.value, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(find.byType(SessionDetailPage), findsNothing);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'an undecoded source cover uses the sheet entrance and defers cover decoding',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = defaultTargetPlatform == TargetPlatform.android
          ? const Size(450, 900)
          : const Size(1280, 800);
      addTearDown(tester.view.reset);
      final interaction = UiInteractionCoordinator.instance;
      interaction.resetForTest();
      addTearDown(interaction.resetForTest);
      releaseRetainedCoverImages();
      addTearDown(releaseRetainedCoverImages);
      final observer = UiInteractionNavigatorObserver();
      addTearDown(observer.dispose);

      final cover = File('assets/icons/app_mark_light.png').absolute;
      final imageProvider = FileImage(cover);
      await imageProvider.evict();
      final fixture = AppRuntimeWidgetTestFixture(
        providedNotificationService: PlaybackNotificationService(
          notificationsPlatformService: NotificationsPlatformService(
            isWindowsOverride: false,
          ),
        ),
        coverArtworkCacheService: _ResolvedCoverCache(cover.path),
        configureSettingsRepository: (settings) {
          settings.coverImageResolution = CoverImageResolution.original;
          settings.syncSlice();
        },
      );
      addTearDown(fixture.dispose);
      final track = testMusicTrack(
        name: 'Cold cover',
        path: '/music/cold/track.mp3',
        groupKey: '/music/cold',
        groupTitle: 'Cold',
      );
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(track);
      addTearDown(session.shutdown);
      fixture.playbackService.syncSlice(
        activeSessions: [session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );
      const homeKey = ValueKey('detail_source_placeholder_home');
      final anchorKey = GlobalKey<SessionCoverAnchorState>();
      await tester.pumpWidget(
        fixture.build(
          Scaffold(
            key: homeKey,
            body: Center(
              child: SessionCoverAnchor(
                key: anchorKey,
                sessionId: session.id,
                radius: 8,
                child: const SizedBox.square(
                  dimension: 64,
                  child: ColoredBox(color: Colors.grey),
                ),
              ),
            ),
          ),
          navigatorObservers: [observer],
        ),
      );
      expect(anchorKey.currentState!.bounds(), isNotNull);
      expect(anchorKey.currentState!.decodedImage, isNull);
      final origin = tester.element(find.byKey(homeKey));
      final route = buildSessionDetailRoute(
        sessionId: session.id,
        coverOrigin: origin,
      );
      final imageCache = PaintingBinding.instance.imageCache;
      expect(imageCache.statusForKey(imageProvider).tracked, isFalse);
      unawaited(Navigator.of(origin).push(route));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(route.animation!.status, AnimationStatus.forward);
      expect(
        find.byKey(const ValueKey('session_detail_cover_flight')),
        findsNothing,
      );
      final slide = find.ancestor(
        of: find.byType(SessionDetailPage),
        matching: find.byType(AppSlideTransition),
      );
      expect(
        tester.widget<AppSlideTransition>(slide.first).position.value.dy,
        greaterThan(0),
      );
      expect(imageCache.statusForKey(imageProvider).tracked, isFalse);
      await tester.pumpAndSettle();
      await pumpUntilFound(
        tester,
        find.descendant(
          of: find.byKey(ValueKey('session_detail_cover_${session.id}')),
          matching: find.byWidgetPredicate(
            (widget) => widget is RawImage && widget.image != null,
          ),
        ),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'video detail keeps credits inside the cover and switches to the selected folder image',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = defaultTargetPlatform == TargetPlatform.android
          ? const Size(450, 900)
          : const Size(1280, 800);
      addTearDown(tester.view.reset);

      late final AppRuntimeWidgetTestFixture fixture;
      final cache = CoverArtworkCacheService(
        libraryService: LibraryService(),
        preferEmbeddedCover: () => fixture.settings.preferEmbeddedCover,
      );
      fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: cache,
        providedNotificationService: PlaybackNotificationService(
          notificationsPlatformService: NotificationsPlatformService(
            isWindowsOverride: false,
          ),
        ),
        configureSettingsRepository: (settings) =>
            settings.preferEmbeddedCover = true,
      );
      addTearDown(fixture.dispose);
      final ownCover = File(
        'android/app/src/main/res/mipmap-hdpi/ic_launcher.png',
      ).absolute.path;
      final folderImage = File('assets/icons/app_mark_light.png').absolute;
      final folderCover = folderImage.path;
      final track = testMusicTrack(
        name: 'Video',
        path: '${folderImage.parent.path}/video.mp4',
        groupKey: '__single_files__',
        groupTitle: 'Imported files',
        isSingle: true,
      ).copyWith(isVideo: true, coverCachePath: ownCover);
      fixture.library.addTracks([track], persist: false);
      await tester.runAsync(() async {
        await fixture.library.setFolderManualCover(
          folderImage.parent.path,
          folderCover,
        );
        expect(await cache.futureForPlaybackTrack(track), ownCover);
      });
      final session = fixture.playback.createTrackSession(track)
        ..loadedPath = track.path;
      addTearDown(session.shutdown);
      fixture.playbackService.syncSlice(
        activeSessions: [session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: cache.generation,
        isInitialized: true,
      );
      final target = fixture.library.audioDetailTargetForTrack(track);
      await tester.pumpWidget(
        fixture.build(
          SessionDetailPage(sessionId: session.id),
          overrides: [
            libraryDetailForTargetProvider(target).overrideWith(
              (_) => AudioDetail.empty(target).copyWith(
                circleName: 'Video Circle',
                voiceActors: const ['Video Voice'],
              ),
            ),
          ],
        ),
      );
      final cover = find.byKey(ValueKey('session_detail_cover_${session.id}'));
      Finder imageAt(String path) => find.descendant(
        of: cover,
        matching: find.byWidgetPredicate(
          (widget) => widget is RetryingFileImage && widget.path == path,
        ),
      );
      Finder decodedImageAt(String path) => find.descendant(
        of: imageAt(path),
        matching: find.byWidgetPredicate(
          (widget) => widget is RawImage && widget.image != null,
        ),
      );
      await pumpUntilFound(tester, decodedImageAt(ownCover));
      expect(find.byKey(const ValueKey('session_video_surface')), findsOneWidget);
      final coverRect = tester.getRect(cover);
      final filename = tester.getRect(
        find.byKey(ValueKey('title_marquee_${session.id}')),
      );
      if (defaultTargetPlatform == TargetPlatform.android) {
        expect(filename.top, greaterThan(coverRect.center.dy));
        expect(coverRect.contains(filename.topLeft), isTrue);
        for (final credit in ['Video Circle', 'Video Voice']) {
          final creditRect = tester.getRect(find.text(credit));
          expect(creditRect.top, greaterThan(filename.bottom));
          expect(coverRect.contains(creditRect.bottomRight), isTrue);
        }
      } else {
        expect(filename.left, greaterThan(coverRect.right));
        expect(coverRect.contains(filename.topLeft), isFalse);
        for (final credit in ['Video Circle', 'Video Voice']) {
          final creditRect = tester.getRect(find.text(credit));
          expect(creditRect.top, greaterThan(filename.bottom));
          expect(creditRect.left, greaterThan(coverRect.right));
        }
      }
      final settings = ProviderScope.containerOf(
        tester.element(cover),
      ).read(settingsCommandControllerProvider);
      await settings.setPreferEmbeddedCover(false);
      await pumpUntilFound(tester, decodedImageAt(folderCover));
      await pumpUntilNotFound(tester, imageAt(ownCover));
      expect(imageAt(folderCover), findsOneWidget);
      expect(imageAt(ownCover), findsNothing);
      expect(tester.getRect(cover), coverRect);
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'video detail mounts the surface after entry and retains it during exit',
    (tester) async {
      tester.view.physicalSize = defaultTargetPlatform == TargetPlatform.android
          ? const Size(450, 900)
          : const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fixture = AppRuntimeWidgetTestFixture(
        providedNotificationService: PlaybackNotificationService(
          notificationsPlatformService: NotificationsPlatformService(
            isWindowsOverride: false,
          ),
        ),
      );
      addTearDown(fixture.dispose);
      final track = testMusicTrack(
        name: 'Video',
        path: '/video/track.mp4',
        groupKey: '/video',
        groupTitle: 'Video',
      ).copyWith(isVideo: true);
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(track)
        ..loadedPath = track.path;
      addTearDown(session.shutdown);
      fixture.playbackService.syncSlice(
        activeSessions: [session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );
      const homeKey = ValueKey('video_detail_home');
      await tester.pumpWidget(fixture.build(const Scaffold(key: homeKey)));
      final route = SessionDetailRoute(sessionId: session.id);
      unawaited(Navigator.of(tester.element(find.byKey(homeKey))).push(route));
      final surface = find.byKey(
        const ValueKey('session_video_surface'),
        skipOffstage: false,
      );
      await tester.pump();
      expect(surface, findsNothing);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(route.animation!.status, AnimationStatus.forward);
      expect(surface, findsNothing);
      await tester.pumpAndSettle();
      expect(surface, findsOneWidget);
      final surfaceElement = tester.element(surface);

      final closing = route.requestClose();
      for (var i = 0; i < 3 && route.animation!.isCompleted; i++) {
        await tester.pump();
      }
      expect(route.animation!.status, AnimationStatus.reverse);
      await closing;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(route.animation!.status, AnimationStatus.reverse);
      expect(tester.element(surface), same(surfaceElement));
      await tester.pumpAndSettle();
      expect(surface, findsNothing);
    },
    variant: kBothPlatforms,
  );

  for (final (entry, exitToDock) in [
    for (final entry in ['list', 'queue', 'dock', 'routed dock']) (entry, true),
    for (final entry in ['list', 'queue', 'dock']) (entry, false),
  ]) {
    testWidgets(
      'detail cover moves from the $entry and returns to the '
      '${exitToDock ? 'matching dock' : 'matching playlist row'}',
      (tester) async {
        tester.view.physicalSize =
            defaultTargetPlatform == TargetPlatform.android
            ? const Size(390, 820)
            : const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final cover = (await tester.runAsync(() async {
          final directory = await createTempTestDir('cover-flight-');
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder).drawColor(Colors.red, ui.BlendMode.src);
          final picture = recorder.endRecording();
          final image = await picture.toImage(192, 192);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          picture.dispose();
          return File('${directory.path}/cover.png')
            ..writeAsBytesSync(bytes!.buffer.asUint8List());
        }))!;
        final cache = _ResolvedCoverCache(cover.path);
        final coldDetail =
            entry == 'list' && defaultTargetPlatform == TargetPlatform.android;
        final fixture = AppRuntimeWidgetTestFixture(
          // Cover-flight rendering does not need native taskbar image decoding.
          providedNotificationService: PlaybackNotificationService(
            notificationsPlatformService: NotificationsPlatformService(
              isWindowsOverride: false,
            ),
          ),
          coverArtworkCacheService: cache,
          configureSettingsRepository: (settings) {
            settings.coverImageResolution = CoverImageResolution.original;
            settings.syncSlice();
          },
        );
        addTearDown(fixture.dispose);
        final tracks = [
          for (final name in ['First', 'Current'])
            testMusicTrack(
              name: name,
              path: '/music/$name.mp3',
              groupKey: '/music/$name',
              groupTitle: name,
            ),
        ];
        fixture.library.addTracks(tracks, persist: false);
        final sessions = [
          for (final track in tracks)
            fixture.playback.createTrackSession(track),
        ];
        final session = sessions.last;
        for (final item in sessions) {
          addTearDown(item.shutdown);
        }
        if (entry == 'queue') {
          session.playbackQueue = PlaybackQueueDefinition(
            name: 'Two covers',
            entries: [
              for (final track in tracks)
                PlaybackQueueEntry(
                  id: track.path,
                  kind: PlaybackQueueEntryKind.track,
                  title: track.displayName,
                  tracks: [track],
                ),
            ],
          );
        }
        fixture.playbackService.syncSlice(
          activeSessions: sessions,
          playingSessionCount: 0,
          focusedSessionId: sessions.first.id,
          coverGeneration: 0,
          isInitialized: true,
        );
        final fromDock = entry.endsWith('dock');
        final showDock = ValueNotifier(exitToDock || fromDock);
        addTearDown(showDock.dispose);
        await tester.pumpWidget(
          fixture.build(
            Column(
              children: [
                const Expanded(child: PlaylistTab()),
                ValueListenableBuilder<bool>(
                  valueListenable: showDock,
                  builder: (_, visible, child) =>
                      visible ? child! : const SizedBox.shrink(),
                  child: SizedBox(
                    width: 300,
                    child: ActiveSessionCarousel(
                      sessions: [
                        for (final item in fromDock ? [session] : sessions)
                          fixture.playback.sessionSnapshotById(item.id)!,
                      ],
                      viewportFraction: 1,
                      presentation: ActiveSessionCarouselPresentation.embedded,
                      isRoutedDock: entry == 'routed dock',
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.runAsync(() async {
          final context = tester.element(find.byType(PlaylistTab));
          await precacheImage(FileImage(cover), context);
          await precacheImage(
            resizeFileImageIfNeeded(path: cover.path, cacheWidth: 64),
            context,
          );
        });
        await pumpAndSettleWithAsync(tester);
        final source = find.byWidgetPredicate(
          (widget) =>
              widget is SessionCoverAnchor &&
              widget.sessionId == session.id &&
              widget.isDock == fromDock,
        );
        expect(source, findsOneWidget);
        if (entry == 'queue') {
          expect(
            tester.widget<SessionCoverAnchor>(source).imageKey,
            const ValueKey('playback_queue_cover_cell_1'),
          );
        }
        final sourceRect = tester.getRect(source);
        // The source has a decoded image, but the detail's independent artwork
        // request has no result yet.
        if (coldDetail) cache.path = null;
        await tester.tap(source);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final flightFinder = find.byKey(
          const ValueKey('session_detail_cover_flight'),
        );
        final blurredBackground = find.byType(SessionDetailBlurredCoverSurface);
        expect(blurredBackground, findsOneWidget);
        final route = ModalRoute.of(tester.element(blurredBackground))!;
        final enter =
            tester.widget<CustomPaint>(flightFinder).painter!
                as SessionCoverFlight;
        double overlayOpacity(String name) => tester
            .widget<FadeTransition>(
              find.descendant(
                of: find.byKey(ValueKey('session_detail_${name}_fade')),
                matching: find.bySubtype<FadeTransition>(),
              ).first,
            )
            .opacity
            .value;
        for (final name in ['close', 'title', 'cover_vignette']) {
          expect(overlayOpacity(name), 0, reason: name);
        }
        expect(enter.from, sourceRect);
        expect(enter.to.width, greaterThan(enter.from.width));
        expect(enter.fromRadius, greaterThan(enter.toRadius));
        expect(enter.progress.value, inExclusiveRange(0, 1));
        expect(enter.reverse, isFalse);
        // Android can report window metrics after an orientation-policy change
        // even when the physical view and cover geometry have not changed.
        tester.binding.handleMetricsChanged();
        await tester.pump();
        expect(flightFinder, findsOneWidget);
        final detailImages = find.descendant(
          of: find.byKey(ValueKey('session_detail_cover_${session.id}')),
          matching: find.byType(RawImage),
        );
        final detailImage = detailImages.first;
        expect(enter.to, tester.getRect(detailImage));
        if (coldDetail) {
          final blurredPreview = tester.widget<RawImage>(
            find.descendant(
              of: blurredBackground,
              matching: find.byType(RawImage),
            ),
          );
          expect(blurredPreview.image!.isCloneOf(enter.image), isTrue);
          final preview = tester.widget<RawImage>(
            find.byKey(const ValueKey('session_detail_cover_preview')).first,
          );
          expect(preview.image!.isCloneOf(enter.image), isTrue);
        }
        if (entry == 'routed dock') {
          tester.view.physicalSize =
              defaultTargetPlatform == TargetPlatform.android
              ? const Size(400, 840)
              : const Size(1200, 780);
          await tester.pump();
          expect(flightFinder, findsNothing);
        }
        final remaining = route.transitionDuration - const Duration(milliseconds: 100);
        await tester.pump(remaining ~/ 2);
        await tester.pump();
        if (entry != 'routed dock') {
          expect(flightFinder, findsOneWidget);
        }
        await tester.pump(remaining - remaining ~/ 2);
        await tester.pump();
        expect(flightFinder, findsNothing);
        final verifyPrewarmedDock = entry == 'dock' && exitToDock;
        final previewFinder = find.byKey(
          const ValueKey('session_detail_cover_preview'),
        );
        final upgradeFinder = find.byKey(
          const ValueKey('session_detail_cover_upgrade'),
        );
        if (verifyPrewarmedDock) {
          expect(enter.image.width, 192);
          expect(previewFinder, findsNothing);
          expect(upgradeFinder, findsNothing);
          expect(tester.widget<RawImage>(detailImage).image!.width, 192);
        }
        for (final name in ['close', 'title', 'cover_vignette']) {
          expect(overlayOpacity(name), 0);
        }
        await tester.pump(const Duration(milliseconds: 150));
        if (verifyPrewarmedDock) {
          expect(previewFinder, findsNothing);
          expect(upgradeFinder, findsNothing);
        }
        for (final name in ['close', 'title', 'cover_vignette']) {
          expect(overlayOpacity(name), inExclusiveRange(0, 1));
        }
        await tester.pumpAndSettle();
        if (verifyPrewarmedDock) {
          expect(previewFinder, findsNothing);
          expect(tester.widget<RawImage>(detailImage).image!.width, 192);
        }
        for (final name in ['close', 'title', 'cover_vignette']) {
          expect(overlayOpacity(name), 1);
        }
        expect(flightFinder, findsNothing);
        if (entry != 'routed dock') {
          expect(tester.getRect(detailImage), enter.to);
        }
        if (coldDetail) {
          expect(
            find.byKey(const ValueKey('session_detail_cover_preview')),
            findsOneWidget,
          );
          cache.path = cover.path;
          if (exitToDock) {
            cache.invalidateFolder(tracks.last.path);
            await tester.pump();
            await tester.pump();
            expect(previewFinder, findsOneWidget);
            double upgradeOpacity() =>
                tester.widget<FadeTransition>(upgradeFinder).opacity.value;
            expect(upgradeOpacity(), 0);
            for (var frame = 0; frame < 6 && upgradeOpacity() == 0; frame++) {
              await tester.pump(const Duration(milliseconds: 16));
            }
            expect(upgradeOpacity(), inExclusiveRange(0, 1));
            await tester.pumpAndSettle();
            expect(previewFinder, findsNothing);
            expect(tester.widget<RawImage>(detailImage).image!.width, 192);
          }
        }

        if (!exitToDock) {
          showDock.value = false;
          await tester.pump();
        }
        if (defaultTargetPlatform == TargetPlatform.android) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(
            find.byKey(const ValueKey('session_detail_close_button')),
          );
        }
        await tester.pump();
        await tester.pump();
        await tester.pump();
        tester.binding.handleMetricsChanged();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final exit =
            tester.widget<CustomPaint>(flightFinder).painter!
                as SessionCoverFlight;
        final target = find.byWidgetPredicate(
          (widget) =>
              widget is SessionCoverAnchor &&
              widget.sessionId == session.id &&
              (exitToDock
                  ? widget.isDock
                  : widget.location == SessionCoverLocation.playlist),
        );
        expect(exit.to, tester.getRect(target));
        expect(exit.reverse, isTrue);
        expect(exit.progress.value, inExclusiveRange(0, 1));
        final detailContent = find.byKey(
          const ValueKey('session_detail_content_cache'),
        );
        expect(tester.getTopLeft(detailContent).dy, closeTo(0, 0.1));
        final exitFade = tester.widget<FadeTransition>(
          find
              .ancestor(
                of: detailContent,
                matching: find.byType(AppPreparedFadeTransition),
              )
              .first,
        );
        expect(exitFade.opacity.value, inExclusiveRange(0, 1));
        for (final name in ['close', 'title', 'cover_vignette']) {
          expect(overlayOpacity(name), 1);
        }
        await tester.pumpAndSettle();
        expect(flightFinder, findsNothing);
        expect(find.byType(SessionDetailPage), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 6));
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'dock prewarms detail cover during idle so opening flies sharp in one step',
    (tester) async {
      tester.view.physicalSize = defaultTargetPlatform == TargetPlatform.android
          ? const Size(390, 820)
          : const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      UiInteractionCoordinator.instance.resetForTest();
      releaseRetainedCoverImages();
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('cover-prewarm-'),
      ))!;
      addTearDown(() async {
        releaseRetainedCoverImages();
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        if (directory.existsSync()) {
          await directory.delete(recursive: true);
        }
      });
      addTearDown(UiInteractionCoordinator.instance.resetForTest);
      final cover = (await tester.runAsync<File>(() async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawColor(const Color(0xFF3366AA), ui.BlendMode.src);
        final picture = recorder.endRecording();
        final image = await picture.toImage(192, 144);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        picture.dispose();
        return File('${directory.path}/cover.png')
          ..writeAsBytesSync(bytes!.buffer.asUint8List());
      }))!;
      final cache = _ResolvedCoverCache(cover.path);
      final fixture = AppRuntimeWidgetTestFixture(
        providedNotificationService: PlaybackNotificationService(
          notificationsPlatformService: NotificationsPlatformService(
            isWindowsOverride: false,
          ),
        ),
        coverArtworkCacheService: cache,
        configureSettingsRepository: (settings) {
          settings.coverImageResolution = CoverImageResolution.original;
          settings.syncSlice();
        },
      );
      addTearDown(fixture.dispose);
      final track = testMusicTrack(
        name: 'Prewarm',
        path: '/music/prewarm.mp3',
        groupKey: '/music/prewarm',
        groupTitle: 'Prewarm',
      );
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(track);
      addTearDown(session.shutdown);
      fixture.playbackService.syncSlice(
        activeSessions: [session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );
      await tester.pumpWidget(
        fixture.build(
          Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: 300,
              child: ActiveSessionCarousel(
                sessions: [fixture.playback.sessionSnapshotById(session.id)!],
                viewportFraction: 1,
                presentation: ActiveSessionCarouselPresentation.embedded,
              ),
            ),
          ),
        ),
      );
      // Precache only the small dock thumbnail; let idle prewarm decode 192px.
      final detailProvider = detailCoverImageProvider(
        coverPath: cover.path,
        resolution: CoverImageResolution.original,
      );
      await tester.runAsync(() async {
        final context = tester.element(find.byType(ActiveSessionCarousel));
        await precacheImage(
          resizeFileImageIfNeeded(path: cover.path, cacheWidth: 64),
          context,
        );
      });
      await pumpAndSettleWithAsync(tester);
      for (var i = 0; i < 20; i++) {
        if (retainedCoverImageFor(detailProvider)?.isAdequate == true) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        retainedCoverImageFor(detailProvider)?.isAdequate,
        isTrue,
      );

      final source = find.byWidgetPredicate(
        (widget) =>
            widget is SessionCoverAnchor &&
            widget.sessionId == session.id &&
            widget.isDock,
      );
      expect(source, findsOneWidget);
      await tester.tap(source);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final flightFinder = find.byKey(
        const ValueKey('session_detail_cover_flight'),
      );
      expect(flightFinder, findsOneWidget);
      final enter =
          tester.widget<CustomPaint>(flightFinder).painter!
              as SessionCoverFlight;
      expect(enter.image.width, 192);
      expect(enter.upgradedImage, isNull);
      // Idle prewarm also warmed the cover palette so the first frame already
      // renders with the blue cover accent without waiting for landing.
      final entryPrimary = Theme.of(
        tester.element(find.byType(SessionDetailContent)),
      ).colorScheme.primary;
      expect(entryPrimary.b, greaterThan(entryPrimary.r));

      await tester.pump(const Duration(milliseconds: 360));
      await tester.pump();
      expect(flightFinder, findsNothing);
      expect(
        find.byKey(const ValueKey('session_detail_cover_preview')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('session_detail_cover_upgrade')),
        findsNothing,
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'cold playlist cover upgrades mid-flight and lands without a second fade',
    (tester) async {
      tester.view.physicalSize = defaultTargetPlatform == TargetPlatform.android
          ? const Size(390, 820)
          : const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      UiInteractionCoordinator.instance.resetForTest();
      releaseRetainedCoverImages();
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('cover-midflight-'),
      ))!;
      addTearDown(() async {
        releaseRetainedCoverImages();
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        if (directory.existsSync()) {
          await directory.delete(recursive: true);
        }
      });
      addTearDown(UiInteractionCoordinator.instance.resetForTest);
      final cover = (await tester.runAsync<File>(() async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawColor(const Color(0xFFAA5533), ui.BlendMode.src);
        final picture = recorder.endRecording();
        final image = await picture.toImage(192, 144);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        picture.dispose();
        return File('${directory.path}/cover.png')
          ..writeAsBytesSync(bytes!.buffer.asUint8List());
      }))!;
      final cache = _ResolvedCoverCache(cover.path);
      final fixture = AppRuntimeWidgetTestFixture(
        providedNotificationService: PlaybackNotificationService(
          notificationsPlatformService: NotificationsPlatformService(
            isWindowsOverride: false,
          ),
        ),
        coverArtworkCacheService: cache,
        configureSettingsRepository: (settings) {
          settings.coverImageResolution = CoverImageResolution.original;
          settings.syncSlice();
        },
      );
      addTearDown(fixture.dispose);
      final track = testMusicTrack(
        name: 'ColdEntry',
        path: '/music/cold_entry.mp3',
        groupKey: '/music/cold_entry',
        groupTitle: 'ColdEntry',
      );
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(track);
      addTearDown(session.shutdown);
      fixture.playbackService.syncSlice(
        activeSessions: [session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );
      // Render PlaylistTab without a dock so the detail cover is not prewarmed.
      await tester.pumpWidget(
        fixture.build(
          const PlaylistTab(),
          navigatorObservers: [UiInteractionNavigatorObserver()],
        ),
      );
      // Precache only the small list thumbnail; keep the 192px detail cold.
      final detailProvider = detailCoverImageProvider(
        coverPath: cover.path,
        resolution: CoverImageResolution.original,
      );
      await tester.runAsync(() async {
        final context = tester.element(find.byType(PlaylistTab));
        await precacheImage(
          resizeFileImageIfNeeded(path: cover.path, cacheWidth: 64),
          context,
        );
        await detailProvider.evict();
      });
      await pumpAndSettleWithAsync(tester);
      expect(
        retainedCoverImageFor(detailProvider)?.isAdequate,
        isNot(isTrue),
      );

      final source = find.byWidgetPredicate(
        (widget) =>
            widget is SessionCoverAnchor &&
            widget.sessionId == session.id &&
            widget.location == SessionCoverLocation.playlist,
      );
      expect(source, findsOneWidget);
      final anchor = tester.state<SessionCoverAnchorState>(source);
      expect(anchor.decodedImage, isNotNull);
      expect(anchor.decodedImage!.width, lessThan(192));
      final backgroundProvider = resizeFileImageIfNeeded(
        path: cover.path,
        cacheWidth: 200,
        useDefaultCacheWidth: false,
      );
      final imageCache = PaintingBinding.instance.imageCache;
      final backgroundKey = await backgroundProvider.obtainKey(
        ImageConfiguration.empty,
      );
      expect(imageCache.statusForKey(backgroundKey).tracked, isFalse);

      await tester.tap(source);
      await tester.pump();
      await tester.pump();
      final routeFade = tester.renderObject<RenderAnimatedOpacity>(
        find.ancestor(
          of: find.byType(SessionDetailPage, skipOffstage: false),
          matching: find.byType(AppPreparedFadeTransition, skipOffstage: false),
        ).first,
      );
      final preparedLayer = routeFade.debugLayer! as OpacityLayer;
      expect(preparedLayer.alpha, 0);
      expect(preparedLayer.firstChild, isNotNull);
      await tester.pump(const Duration(milliseconds: 50));
      expect(routeFade.debugLayer, same(preparedLayer));
      expect(preparedLayer.alpha, greaterThan(0));
      expect(imageCache.statusForKey(backgroundKey).tracked, isFalse);

      final flightFinder = find.byKey(
        const ValueKey('session_detail_cover_flight'),
      );
      expect(flightFinder, findsOneWidget);
      // Allow background codec decode to complete mid-flight.
      for (var i = 0; i < 15; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        final current =
            tester.widget<CustomPaint>(flightFinder).painter!
                as SessionCoverFlight;
        if (current.upgradedImage != null || current.image.width == 192) {
          break;
        }
      }
      final midFlight =
          tester.widget<CustomPaint>(flightFinder).painter!
              as SessionCoverFlight;
      final highResWidth =
          midFlight.upgradedImage?.width ?? midFlight.image.width;
      expect(highResWidth, 192);
      expect(imageCache.statusForKey(backgroundKey).tracked, isFalse);

      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(flightFinder, findsNothing);
      expect(
        find.byKey(const ValueKey('session_detail_cover_preview')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('session_detail_cover_upgrade')),
        findsNothing,
      );
      await tester.pumpAndSettle();
      await pumpUntilFound(
        tester,
        find.ancestor(
          of: find.byType(SessionDetailBlurredCoverSurface),
          matching: find.byType(Image),
        ),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'detail retains its cover request when another cover scope changes',
    (tester) async {
      UiInteractionCoordinator.instance.resetForTest();
      addTearDown(UiInteractionCoordinator.instance.resetForTest);
      final cache = _ResolvedCoverCache(null);
      final fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: cache,
      );
      addTearDown(fixture.dispose);
      final track = testMusicTrack(
        name: 'Current',
        path: '/library/current/audio.mp3',
        groupKey: '/library/current',
        groupTitle: 'Current',
      );
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(track);
      addTearDown(session.shutdown);
      fixture.playbackService.syncSlice(
        activeSessions: [session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: cache.generation,
        isInitialized: true,
      );
      await tester.pumpWidget(
        fixture.build(SessionDetailPage(sessionId: session.id)),
      );
      await tester.pumpAndSettle();
      final original = tester.widget<SessionDetailTheme>(
        find.byType(SessionDetailTheme),
      );
      cache.invalidateFolder('/library/unrelated');
      await tester.pumpAndSettle();
      final unchanged = tester.widget<SessionDetailTheme>(
        find.byType(SessionDetailTheme),
      );
      expect(unchanged.coverPathFuture, same(original.coverPathFuture));
      expect(unchanged.coverRevision, original.coverRevision);
      cache.invalidateFolder(track.path);
      await tester.pumpAndSettle();
      final changed = tester.widget<SessionDetailTheme>(
        find.byType(SessionDetailTheme),
      );
      expect(changed.coverPathFuture, isNot(same(original.coverPathFuture)));
      expect(changed.coverRevision.scope, original.coverRevision.scope);
      expect(
        changed.coverRevision.revision,
        greaterThan(original.coverRevision.revision),
      );
      cache.invalidateAll();
      await tester.pumpAndSettle();
      final cleared = tester.widget<SessionDetailTheme>(
        find.byType(SessionDetailTheme),
      );
      expect(cleared.coverPathFuture, isNot(same(changed.coverPathFuture)));
      expect(
        cleared.coverRevision.epoch,
        greaterThan(changed.coverRevision.epoch),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
    variant: kBothPlatforms,
  );

  for (final kind in ['normal', 'asmr', 'queue', 'fullscreen']) {
    testWidgets(
      'cover palette reaches detail background controls and menu for $kind',
      (tester) async {
        UiInteractionCoordinator.instance.resetForTest();
        addTearDown(UiInteractionCoordinator.instance.resetForTest);
        setTestViewport(tester, const Size(1280, 800));
        final cover = (await tester.runAsync(() async {
          final directory = await createTempTestDir('detail-ui-');
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder).drawColor(Colors.red, ui.BlendMode.src);
          final picture = recorder.endRecording();
          final image = await picture.toImage(16, 16);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          picture.dispose();
          return File('${directory.path}/cover.png')
            ..writeAsBytesSync(bytes!.buffer.asUint8List());
        }))!;
        final fixture = AppRuntimeWidgetTestFixture(
          coverArtworkCacheService: _ResolvedCoverCache(cover.path),
        );
        addTearDown(fixture.dispose);
        final track = MusicTrack(
          path:
              '/library/palette-${kind == 'fullscreen' ? 'video.mp4' : '$kind.mp3'}',
          displayName: 'Palette',
          groupKey: '__single_files__',
          groupTitle: 'Imported files',
          groupSubtitle: '',
          isSingle: true,
          isVideo: kind == 'fullscreen',
          remoteMetadataKind: kind == 'asmr'
              ? MusicTrack.remoteMetadataKindAsmrOne
              : null,
        );
        fixture.library.addTracks([track], persist: false);
        final session = fixture.playback.createTrackSession(track);
        addTearDown(session.shutdown);
        if (kind == 'queue') {
          session.playbackQueue = PlaybackQueueDefinition(
            name: 'Colored queue',
            colorValue: Colors.green.toARGB32(),
            entries: [
              PlaybackQueueEntry(
                id: 'track',
                kind: PlaybackQueueEntryKind.track,
                title: track.displayName,
                tracks: [track],
              ),
            ],
          );
        }
        fixture.playbackService.syncSlice(
          activeSessions: [session],
          playingSessionCount: 0,
          focusedSessionId: session.id,
          coverGeneration: 0,
          isInitialized: true,
        );
        if (kind == 'fullscreen') {
          final orientation = AppOrientationController(
            setPreferredOrientations: (_) async {},
            setSystemUiMode: (_) async {},
          );
          final lease = await orientation.enterVideoFullscreen();
          addTearDown(lease.release);
          await tester.pumpWidget(
            fixture.build(
              SessionVideoFullscreenPage(
                sessionId: session.id,
                trackPath: track.path,
                fullscreenLease: lease,
              ),
            ),
          );
        } else {
          await tester.pumpWidget(fixture.build(const PlaylistTab()));
          unawaited(
            Navigator.of(
              tester.element(find.byType(PlaylistTab)),
            ).push(buildSessionDetailRoute(sessionId: session.id)),
          );
        }
        await tester.pumpAndSettle();
        final detail = kind == 'fullscreen'
            ? find.byKey(const ValueKey('fullscreen_video_play_pause'))
            : find.byType(SessionDetailScaffold);
        final brightness = Theme.of(tester.element(detail)).brightness;
        final rawExpected = (await tester.runAsync(
          () => ColorScheme.fromImageProvider(
            provider: FileImage(cover),
            brightness: brightness,
            dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
          ),
        ))!;
        final ramp = applyAppSurfaceRamp(
          rawExpected,
          seedColor: rawExpected.primary,
        );
        final accent = appReadableAccentColor(
          ramp.primary,
          ramp.surface,
          targetContrast: 3.5,
        );
        final expected = ramp.copyWith(
          primary: accent,
          onPrimary: appReadableOnColor(accent),
          surfaceTint: accent,
        );
        for (var attempt = 0; attempt < 100; attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 50));
          if (Theme.of(tester.element(detail)).colorScheme == expected) break;
        }
        await tester.pumpAndSettle();
        expect(Theme.of(tester.element(detail)).colorScheme, expected);
        final overlay = find.byKey(
          ValueKey(
            kind == 'fullscreen'
                ? 'fullscreen_video_exit'
                : 'session_detail_close_button',
          ),
        );
        if (kind != 'fullscreen') {
          expect(
            tester.widget<IconButton>(overlay).color,
            sessionDetailForeground(
              expected,
              SessionDetailForegroundLevel.strong,
            ),
          );
        } else {
          final overlayButton = tester.widget<IconButton>(
            find.descendant(of: overlay, matching: find.byType(IconButton)),
          );
          expect(
            overlayButton.style!.foregroundColor!.resolve({
              WidgetState.focused,
            }),
            Colors.white,
          );
        }
        final slider = kind == 'fullscreen'
            ? find.byKey(const ValueKey('fullscreen_video_progress'))
            : find.descendant(
                of: find.byKey(ValueKey('progress_${session.id}')),
                matching: find.byType(Slider),
              );
        expect(
          SliderTheme.of(tester.element(slider)).activeTrackColor,
          expected.primary,
        );
        final play = kind == 'fullscreen'
            ? detail
            : find
                  .ancestor(
                    of: find.byIcon(Icons.play_arrow_rounded).last,
                    matching: find.byType(IconButton),
                  )
                  .first;
        final decoration =
            tester
                    .widget<DecoratedBox>(
                      find
                          .ancestor(
                            of: play,
                            matching: find.byType(DecoratedBox),
                          )
                          .first,
                    )
                    .decoration
                as BoxDecoration;
        expect(decoration.color, expected.primary);
        if (kind == 'fullscreen') {
          final scaffold = tester.widget<Scaffold>(
            find.descendant(
              of: find.byType(SessionVideoFullscreenPage),
              matching: find.byType(Scaffold),
            ),
          );
          expect(scaffold.backgroundColor, Colors.black);
        } else {
          final material = tester.widget<Material>(
            find.descendant(of: detail, matching: find.byType(Material)).first,
          );
          expect(material.color, expected.surface);
          await tester.tap(
            find.byKey(const ValueKey('session_subtitle_menu_button')),
          );
          await tester.pumpAndSettle();
          expect(
            Theme.of(
              tester.element(find.byType(SubtitleMenuSheet)),
            ).colorScheme,
            expected,
          );
          Navigator.of(tester.element(find.byType(SubtitleMenuSheet))).pop();
          await tester.pumpAndSettle();
          if (defaultTargetPlatform == TargetPlatform.android) {
            await tester.tap(
              find.byKey(const ValueKey('session_detail_close_button')),
            );
            await pumpUntilNotFound(tester, find.byType(SessionDetailContent));
            unawaited(
              Navigator.of(
                tester.element(find.byType(PlaylistTab)),
              ).push(buildSessionDetailRoute(sessionId: session.id)),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 48));
            final enteringContent = tester.widget<SessionDetailContent>(
              find.byType(SessionDetailContent),
            );
            final enteringTheme = Theme.of(tester.element(detail));
            for (var frame = 0; frame < 8; frame++) {
              await tester.pump(const Duration(milliseconds: 16));
              expect(
                tester.widget<SessionDetailContent>(
                  find.byType(SessionDetailContent),
                ),
                same(enteringContent),
              );
              expect(Theme.of(tester.element(detail)), same(enteringTheme));
            }
            await tester.pumpAndSettle();
            expect(Theme.of(tester.element(detail)).colorScheme, expected);
          }
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 6));
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'detail ignores unrelated subtitle notifications and defers presence changes',
    (tester) async {
      UiInteractionCoordinator.instance.resetForTest();
      addTearDown(UiInteractionCoordinator.instance.resetForTest);
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final subtitles = _SubtitlePresenceService();
      addTearDown(subtitles.dispose);
      final transitioning = ValueNotifier<bool>(true);
      addTearDown(transitioning.dispose);
      final expanded = ValueNotifier<bool>(false);
      addTearDown(expanded.dispose);
      final track = MusicTrack(
        path: '/library/detail.mp3',
        displayName: 'Detail',
        groupKey: '/library',
        groupTitle: 'Work title',
        groupSubtitle: '',
        isSingle: false,
      );
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(track);
      addTearDown(session.shutdown);
      Widget buildDetail() => fixture.build(
        SessionDetailScaffold(
          transitionActive: transitioning,
          session: fixture.playback.sessionSnapshotById(session.id)!,
          track: track,
          coverPathFuture: SynchronousFuture<String?>(null),
          onClose: () {},
          segmentPanelExpandedNotifier: expanded,
        ),
        overrides: [
          playbackSubtitleServiceProvider.overrideWithValue(subtitles),
        ],
      );
      await tester.pumpWidget(buildDetail());
      await tester.pump();
      SessionDetailContent content() => tester.widget<SessionDetailContent>(
        find.byType(SessionDetailContent),
      );
      final initialContent = content();
      expect(initialContent.hasSubtitle, isFalse);
      final heading = find.byKey(ValueKey('title_marquee_${session.id}'));
      expect(tester.widget<MarqueeText>(heading).text, 'Detail');

      for (var update = 0; update < 5; update++) {
        subtitles.publish('/library/other.mp3');
        await tester.pump(const Duration(milliseconds: 16));
        expect(identical(content(), initialContent), isTrue);
      }
      subtitles.publish(track.path);
      await tester.pump(const Duration(milliseconds: 16));
      expect(identical(content(), initialContent), isTrue);

      transitioning.value = false;
      await tester.pump();
      await tester.pump();
      expect(content().hasSubtitle, isTrue);
      final updatedContent = content();
      subtitles.publish(track.path);
      await tester.pump();
      expect(identical(content(), updatedContent), isTrue);

      subtitles.publish(track.path, present: false);
      await tester.pump();
      await tester.pump();
      expect(content().hasSubtitle, isFalse);
      subtitles.publish(track.path, notify: false);
      await tester.pumpWidget(buildDetail());
      expect(content().hasSubtitle, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
    variant: kBothPlatforms,
  );

  testWidgets('Windows detail blank space drags the window', (tester) async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final expanded = ValueNotifier<bool>(false);
    addTearDown(expanded.dispose);
    final commands = <Object?>[];
    const channel = MethodChannel('doujin_audio/windows_desktop');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'windowCommand') commands.add(call.arguments);
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final track = MusicTrack(
      path: '/library/drag.mp3',
      displayName: 'Drag',
      groupKey: '__single_files__',
      groupTitle: 'Imported files',
      groupSubtitle: '',
      isSingle: true,
    );
    fixture.library.addTracks([track], persist: false);
    final session = fixture.playback.createTrackSession(track);
    addTearDown(session.shutdown);
    await tester.pumpWidget(
      fixture.build(
        SessionDetailScaffold(
          transitionActive: ValueNotifier<bool>(false),
          session: fixture.playback.sessionSnapshotById(session.id)!,
          track: track,
          coverPathFuture: SynchronousFuture<String?>(null),
          onClose: () {},
          segmentPanelExpandedNotifier: expanded,
        ),
      ),
    );
    await tester.pump();

    final closeRect = tester.getRect(
      find.byKey(const ValueKey('session_detail_close_button')),
    );
    expect(closeRect.top, WindowsWindowTitleBar.height + 6.0);
    expect(closeRect.left, 24.0);

    await tester.drag(
      find.byKey(const ValueKey('session_detail_close_button')),
      const Offset(40, 0),
    );
    expect(commands, isEmpty);

    final detail = tester.getRect(find.byType(SessionDetailScaffold));
    await tester.dragFrom(
      Offset(detail.center.dx, detail.top + 16),
      const Offset(40, 0),
    );
    expect(commands, [
      {'command': 'drag'},
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
  }, variant: kWindowsPlatform);

  testWidgets(
    'detail renders blurred cover background and preserves original foreground size',
    (tester) async {
      const cover = 'assets/icons/app_mark_light.png';
      final fixture = AppRuntimeWidgetTestFixture(
        providedNotificationService: PlaybackNotificationService(
          notificationsPlatformService: NotificationsPlatformService(
            isWindowsOverride: false,
          ),
        ),
        coverArtworkCacheService: _ResolvedCoverCache(cover),
        configureSettingsRepository: (settings) {
          settings.coverImageResolution = CoverImageResolution.original;
          settings.syncSlice();
        },
      );
      addTearDown(fixture.dispose);
      final track = MusicTrack(
        path: '/library/detail.mp3',
        displayName: 'Detail',
        groupKey: '__single_files__',
        groupTitle: 'Imported files',
        groupSubtitle: '',
        isSingle: true,
      );
      fixture.runtimeGraph.library.addTracks(<MusicTrack>[
        track,
      ], persist: false);
      final session = fixture.runtimeGraph.playback.createTrackSession(track);
      addTearDown(session.shutdown);
      fixture.playbackService.syncSlice(
        activeSessions: <PlaybackSession>[session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );

      await tester.pumpWidget(fixture.build(const PlaylistTab()));
      final playlistContext = tester.element(find.byType(PlaylistTab));
      await tester.runAsync(
        () => precacheImage(
          resizeFileImageIfNeeded(
            path: cover,
            cacheWidth: 200,
            useDefaultCacheWidth: false,
          ),
          playlistContext,
        ),
      );
      final route = buildSessionDetailRoute(sessionId: session.id);
      unawaited(Navigator.of(playlistContext).push(route));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(route.animation!.status, AnimationStatus.forward);
      expect(find.byType(SessionDetailBlurredCoverSurface), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(SessionDetailContent), findsOneWidget);
      expect(
        find.byKey(ValueKey<String>('artwork_${session.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('session_detail_close_button')),
        findsOneWidget,
      );
      final entryContentState = tester.state<SessionDetailContentState>(
        find.byType(SessionDetailContent),
      );
      await _waitForBackgroundCover(tester);
      await tester.pumpAndSettle();
      expect(
        tester.state<SessionDetailContentState>(
          find.byType(SessionDetailContent),
        ),
        same(entryContentState),
      );

      final blurSurfaceFinder = find.byType(SessionDetailBlurredCoverSurface);
      expect(blurSurfaceFinder, findsOneWidget);
      final blurSurface = tester.widget<SessionDetailBlurredCoverSurface>(
        blurSurfaceFinder,
      );
      final isDark =
          Theme.of(tester.element(blurSurfaceFinder)).brightness ==
          Brightness.dark;
      final expectedSigma = isDark ? 30.0 : 18.0;
      expect(blurSurface.sigma, expectedSigma);
      final blurRenderObject = tester
          .renderObject<RenderSessionDetailBlurredCover>(blurSurfaceFinder);
      final textureSize = blurRenderObject.debugBlurredTextureSize;
      expect(textureSize, isNotNull);
      expect(
        textureSize!.longestSide,
        lessThanOrEqualTo(SessionDetailBlurredCoverSurface.maxTextureExtent),
      );
      final backgroundCover = tester.widget<RetryingFileImage>(
        find.ancestor(
          of: blurSurfaceFinder,
          matching: find.byType(RetryingFileImage),
        ),
      );
      expect(backgroundCover.fit, BoxFit.cover);
      expect(backgroundCover.cacheWidth, 200);
      expect(find.byType(BackdropFilter), findsNothing);
      final artwork = find.byKey(ValueKey<String>('artwork_${session.id}'));
      final foregroundImage = tester.widget<AsyncLocalCoverImage>(
        find.descendant(
          of: artwork,
          matching: find.byType(AsyncLocalCoverImage),
        ),
      );
      expect(foregroundImage.cacheWidth, isNull);

      final contentState = tester.state<SessionDetailContentState>(
        find.byType(SessionDetailContent),
      );
      final detailContext = tester.element(find.byType(SessionDetailScaffold));
      final navigator = Navigator.of(detailContext);
      for (var round = 0; round < 2; round++) {
        unawaited(
          navigator.push(
            buildAppPageRoute<void>(
              context: detailContext,
              child: const Scaffold(body: Text('Cover session detail')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        // Route visibility can rebuild immutable widgets; the page state and
        // its controllers must survive being covered and revealed.
        expect(
          tester.state<SessionDetailContentState>(
            find.byType(SessionDetailContent, skipOffstage: false),
          ),
          same(contentState),
        );
        navigator.pop();
        await tester.pumpAndSettle();
        expect(
          tester.state<SessionDetailContentState>(
            find.byType(SessionDetailContent),
          ),
          same(contentState),
        );
      }
      expect(
        tester.state<SessionDetailContentState>(
          find.byType(SessionDetailContent),
        ),
        same(contentState),
      );
      expect(
        find.byKey(ValueKey<String>('artwork_${session.id}')),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
    variant: kBothPlatforms,
  );


  testWidgets(
    'detail blurred background reduces blur sigma in light mode and uses higher sigma in dark mode',
    (tester) async {
      const cover = 'assets/icons/app_mark_light.png';
      final fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: _ResolvedCoverCache(cover),
      );
      addTearDown(fixture.dispose);
      final track = MusicTrack(
        path: '/library/detail_blur.mp3',
        displayName: 'Detail Blur',
        groupKey: '__single_files__',
        groupTitle: 'Imported files',
        groupSubtitle: '',
        isSingle: true,
      );
      fixture.runtimeGraph.library.addTracks(<MusicTrack>[track], persist: false);
      final session = fixture.runtimeGraph.playback.createTrackSession(track);
      addTearDown(session.shutdown);
      fixture.playbackService.syncSlice(
        activeSessions: <PlaybackSession>[session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );

      // Light mode verification:
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.pumpWidget(
        fixture.build(SessionDetailPage(sessionId: session.id)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 230));
      await _waitForBackgroundCover(tester);

      final lightSurface = tester.widget<SessionDetailBlurredCoverSurface>(
        find.byType(SessionDetailBlurredCoverSurface),
      );
      expect(lightSurface.sigma, 18.0);
      expect(lightSurface.scale, 1.08);

      // Dark mode verification:
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpWidget(
        fixture.build(SessionDetailPage(sessionId: session.id)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 230));

      final darkSurface = tester.widget<SessionDetailBlurredCoverSurface>(
        find.byType(SessionDetailBlurredCoverSurface),
      );
      expect(darkSurface.sigma, 30.0);
      expect(darkSurface.scale, 1.12);
      final blurBoundary = find.byKey(
        const ValueKey('session_detail_blurred_cover_layer'),
      );
      expect(blurBoundary, findsOneWidget);
      expect(tester.widget(blurBoundary), isA<RepaintBoundary>());
      expect(
        find.descendant(
          of: blurBoundary,
          matching: find.byType(SessionDetailBlurredCoverSurface),
        ),
        findsOneWidget,
      );
      final blurRenderObject = tester
          .renderObject<RenderSessionDetailBlurredCover>(
            find.byType(SessionDetailBlurredCoverSurface),
          );
      expect(
        blurRenderObject.debugBlurredTextureSize?.longestSide,
        lessThanOrEqualTo(SessionDetailBlurredCoverSurface.maxTextureExtent),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets(
    'TimelineSubtitleView reuses cue layout metrics across theme color changes',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final cues = [
        for (var i = 0; i < 40; i++)
          SubtitleCue(
            start: Duration(seconds: i * 2),
            end: Duration(seconds: i * 2 + 2),
            text: 'Subtitle line $i with enough words to measure layout height',
          ),
      ];
      final primaryColor = ValueNotifier<Color>(Colors.blue);
      addTearDown(primaryColor.dispose);

      await tester.pumpWidget(
        fixture.build(
          ValueListenableBuilder<Color>(
            valueListenable: primaryColor,
            builder: (context, color, _) => Theme(
              data: ThemeData(
                colorScheme: ColorScheme.fromSeed(seedColor: color),
              ),
              child: SizedBox(
                width: 320,
                height: 300,
                child: TimelineSubtitleView(
                  cues: cues,
                  playbackSubtitleIndex: 5,
                  onSeek: (_) async {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final state = tester.state(find.byType(TimelineSubtitleView)) as dynamic;
      final initialCount = state.debugMeasuredCueCount as int;
      expect(initialCount, greaterThan(0));

      for (final color in [Colors.red, Colors.green, Colors.purple]) {
        primaryColor.value = color;
        await tester.pump();
      }
      expect(state.debugMeasuredCueCount, initialCount);
    },
  );

  testWidgets(
    'fullscreen video volume controls have no capsule and cap blurred cover cacheWidth',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final track = testMusicTrack(
        name: 'Video',
        path: '/video/clip.mp4',
        groupKey: '/video',
        groupTitle: 'Video',
      ).copyWith(isVideo: true);
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(track)
        ..loadedPath = track.path;
      addTearDown(session.shutdown);
      fixture.playbackService.syncSlice(
        activeSessions: [session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );
      final orientation = AppOrientationController(
        setPreferredOrientations: (_) async {},
        setSystemUiMode: (_) async {},
      );
      final lease = await orientation.enterVideoFullscreen();
      addTearDown(lease.release);

      await tester.pumpWidget(
        fixture.build(
          SessionVideoFullscreenPage(
            sessionId: session.id,
            trackPath: track.path,
            fullscreenLease: lease,
          ),
        ),
      );
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(SessionVideoFullscreenPage),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
      expect(find.byType(PlaybackSecondaryControlSurface), findsNothing);
      expect(find.byType(SessionVolumeControls), findsOneWidget);
      final backdropImage = tester.widget<AsyncLocalCoverImage>(
        find.descendant(
          of: find.byKey(const ValueKey('session_video_blurred_backdrop')),
          matching: find.byType(AsyncLocalCoverImage),
        ),
      );
      expect(backdropImage.cacheWidth, 200);
      expect(backdropImage.useDefaultCacheWidth, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets(
    'PlaybackQueueCard bounds coverGeneration checks for large coverless queues',
    (tester) async {
      final cache = _CountingCoverCache();
      final fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: cache,
      );
      addTearDown(fixture.dispose);
      final tracks = List.generate(
        200,
        (index) => testMusicTrack(
          name: 'Track $index',
          path: '/coverless/$index.mp3',
          groupKey: '/coverless',
          groupTitle: 'Coverless',
          isSingle: true,
        ),
      );
      final session = fixture.playback.createPlaybackQueue('Coverless')
        ..currentTrackPath = tracks.first.path
        ..playbackQueue = PlaybackQueueDefinition(
          name: 'Coverless',
          entries: [
            for (final track in tracks)
              PlaybackQueueEntry(
                id: track.path,
                kind: PlaybackQueueEntryKind.track,
                title: track.displayName,
                tracks: [track],
              ),
          ],
        );
      addTearDown(session.shutdown);
      fixture.playbackService.syncSlice(
        activeSessions: [session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: cache.generation,
        isInitialized: true,
      );

      await tester.pumpWidget(
        fixture.build(
          Center(
            child: SizedBox(
              width: 400,
              child: PlaybackQueueCard(
                sessionId: session.id,
                library: fixture.library,
                playback: fixture.playback,
                coverCacheWidth: 96,
                onOpen: (_) {},
                onEdit: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      cache.revisionLookups = 0;
      cache.invalidateFolder('/unrelated/folder/audio.mp3');
      fixture.playbackService.syncSlice(
        activeSessions: [session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: cache.generation,
        isInitialized: true,
      );
      await tester.pump();
      // Only probed/selected entries (<= 8 tracks -> <= 17 scope lookups), not all 200 entries.
      expect(cache.revisionLookups, lessThan(20));
    },
  );

  testWidgets(
    'glass secondary controls suspend BackdropFilter during detail entrance',
    (tester) async {
      tester.view.physicalSize = defaultTargetPlatform == TargetPlatform.android
          ? const Size(390, 820)
          : const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      UiInteractionCoordinator.instance.resetForTest();
      addTearDown(UiInteractionCoordinator.instance.resetForTest);

      SharedPreferences.setMockInitialValues({});
      final themeProvider = ThemeProvider();
      await themeProvider.setBarGlassEnabled(true);
      final fixture = AppRuntimeWidgetTestFixture(
        providedNotificationService: PlaybackNotificationService(
          notificationsPlatformService: NotificationsPlatformService(
            isWindowsOverride: false,
          ),
        ),
      );
      addTearDown(fixture.dispose);
      final track = testMusicTrack(
        name: 'Glass entry',
        path: '/music/glass/track.mp3',
        groupKey: '/music/glass',
        groupTitle: 'Glass',
      );
      fixture.library.addTracks([track], persist: false);
      final session = fixture.playback.createTrackSession(track);
      addTearDown(session.shutdown);
      fixture.playbackService.syncSlice(
        activeSessions: [session],
        playingSessionCount: 0,
        focusedSessionId: session.id,
        coverGeneration: 0,
        isInitialized: true,
      );
      const homeKey = ValueKey('glass_detail_home');
      await tester.pumpWidget(
        fixture.build(
          const Scaffold(key: homeKey, body: SizedBox.expand()),
          themeProvider: themeProvider,
        ),
      );
      final route = buildSessionDetailRoute(sessionId: session.id);
      unawaited(Navigator.of(tester.element(find.byKey(homeKey))).push(route));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(route.animation!.status, AnimationStatus.forward);
      expect(
        find.descendant(
          of: find.byType(SessionDetailPage),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );

      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SessionDetailPage),
          matching: find.byType(BackdropFilter),
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'SessionDetailBlurredCoverBackground keeps blurred surface mounted across prev/next track switches',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(450, 900);
      addTearDown(tester.view.reset);
      UiInteractionCoordinator.instance.resetForTest();
      addTearDown(UiInteractionCoordinator.instance.resetForTest);
      releaseRetainedCoverImages();
      addTearDown(releaseRetainedCoverImages);

      final tempDir = Directory.systemTemp.createTempSync('cover_switch_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final coverA = File('assets/icons/app_mark_light.png').absolute.path;
      final coverB = File('${tempDir.path}/cover_b.png').path;
      File(coverA).copySync(coverB);

      Object requestKey = ('s1', '/track/1.mp3');
      Future<String?> coverFuture = SynchronousFuture<String?>(coverA);
      String? initialCoverPath = coverA;
      var imageErrors = 0;
      late StateSetter update;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    SessionDetailBlurredCoverBackground(
                      isDark: false,
                      requestKey: requestKey,
                      coverPathFuture: coverFuture,
                      initialCoverPath: initialCoverPath,
                      onImageError: (_) => imageErrors++,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await _waitForBackgroundCover(tester);
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        final render = tester.renderObject<RenderSessionDetailBlurredCover>(
          find.byType(SessionDetailBlurredCoverSurface),
        );
        if (render.debugBlurredTextureSize != null) break;
      }

      final surfaceFinder = find.byType(SessionDetailBlurredCoverSurface);
      expect(surfaceFinder, findsOneWidget);
      final initialRender = tester
          .renderObject<RenderSessionDetailBlurredCover>(surfaceFinder);
      expect(initialRender.debugBlurredTextureSize, isNotNull);

      // 1. Switch to next track in the SAME work (async path resolution, same cover).
      final sameCoverCompleter = Completer<String?>();
      update(() {
        requestKey = ('s1', '/track/2.mp3');
        initialCoverPath = null;
        coverFuture = sameCoverCompleter.future;
      });
      await tester.pump();
      expect(surfaceFinder, findsOneWidget);
      expect(
        tester.renderObject<RenderSessionDetailBlurredCover>(surfaceFinder),
        same(initialRender),
      );
      expect(initialRender.debugBlurredTextureSize, isNotNull);

      sameCoverCompleter.complete(coverA);
      await tester.pump();
      expect(
        tester.renderObject<RenderSessionDetailBlurredCover>(surfaceFinder),
        same(initialRender),
      );

      // 2. Switch to a track in a DIFFERENT work (cover B).
      final nextCoverCompleter = Completer<String?>();
      update(() {
        requestKey = ('s1', '/track/3.mp3');
        initialCoverPath = null;
        coverFuture = nextCoverCompleter.future;
      });
      await tester.pump();
      expect(surfaceFinder, findsOneWidget);
      expect(
        tester.renderObject<RenderSessionDetailBlurredCover>(surfaceFinder),
        same(initialRender),
      );
      expect(initialRender.debugBlurredTextureSize, isNotNull);

      nextCoverCompleter.complete(coverB);
      await tester.pump();
      expect(surfaceFinder, findsOneWidget);
      expect(
        tester.renderObject<RenderSessionDetailBlurredCover>(surfaceFinder),
        same(initialRender),
      );
      expect(initialRender.debugBlurredTextureSize, isNotNull);

      Future<void> waitForCachedSourceKey(Object expectedKey) async {
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (surfaceFinder.evaluate().isNotEmpty &&
              tester
                      .renderObject<RenderSessionDetailBlurredCover>(
                        surfaceFinder,
                      )
                      .debugCachedSourceKey ==
                  expectedKey) {
            return;
          }
        }
        fail('Blurred texture did not commit expected key: $expectedKey');
      }

      // Verify cover B actually commits on the same RenderSessionDetailBlurredCover.
      await waitForCachedSourceKey((coverB, coverPathRevision(coverB)));
      expect(
        tester.renderObject<RenderSessionDetailBlurredCover>(surfaceFinder),
        same(initialRender),
      );

      // 3. Rapid B -> A -> B reversal starts pending A, cancels it on return, and discards late A completion.
      Completer<ui.Image>? pendingABlur;
      addTearDown(
        () => RenderSessionDetailBlurredCover.debugToImageOverride = null,
      );
      RenderSessionDetailBlurredCover.debugToImageOverride =
          (picture, width, height) {
            final completer = Completer<ui.Image>();
            pendingABlur = completer;
            return completer.future;
          };
      update(() {
        requestKey = ('s1', '/track/3a.mp3');
        initialCoverPath = coverA;
        coverFuture = SynchronousFuture<String?>(coverA);
      });
      final expectedPendingA = (coverA, coverPathRevision(coverA));
      for (var i = 0; i < 5 && initialRender.debugPendingSourceKey == null; i++) {
        await tester.pump();
      }
      expect(initialRender.debugPendingSourceKey, expectedPendingA);
      expect(pendingABlur, isNotNull);

      update(() {
        requestKey = ('s1', '/track/3b.mp3');
        initialCoverPath = coverB;
        coverFuture = SynchronousFuture<String?>(coverB);
      });
      for (var i = 0; i < 5 && initialRender.debugPendingSourceKey != null; i++) {
        await tester.pump();
      }
      expect(initialRender.debugPendingSourceKey, isNull);
      RenderSessionDetailBlurredCover.debugToImageOverride = null;

      // Complete the stale A blur late and verify it is discarded rather than overwriting B.
      final staleImage = await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawRect(
          const Rect.fromLTWH(0, 0, 16, 16),
          Paint()..color = const Color(0xFFFF0000),
        );
        final pic = recorder.endRecording();
        final img = await pic.toImage(16, 16);
        pic.dispose();
        return img;
      });
      pendingABlur!.complete(staleImage!);
      await tester.pump();
      await tester.pump();
      expect(
        tester.renderObject<RenderSessionDetailBlurredCover>(surfaceFinder),
        same(initialRender),
      );
      expect(
        initialRender.debugCachedSourceKey,
        (coverB, coverPathRevision(coverB)),
      );

      // 4. Same-path artwork replacement refreshes pixels & texture size without unmounting.
      final previousTextureSize = initialRender.debugBlurredTextureSize;
      final previousRevision = coverPathRevision(coverB);
      final wideImageBytes = await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawRect(
          const Rect.fromLTWH(0, 0, 64, 32),
          Paint()..color = const Color(0xFF2288EE),
        );
        final image = await recorder.endRecording().toImage(64, 32);
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        return byteData!.buffer.asUint8List();
      });
      File(coverB).writeAsBytesSync(wideImageBytes!, flush: true);
      releaseRetainedCoverImagesForPath(coverB);
      final bumpedRevision = coverPathRevision(coverB);
      expect(bumpedRevision, greaterThan(previousRevision));
      update(() {
        requestKey = ('s1', '/track/3b-rev.mp3');
        initialCoverPath = coverB;
        coverFuture = SynchronousFuture<String?>(coverB);
      });
      await tester.pump();
      // Previous render object & blurred texture remain live while revised bytes decode.
      expect(surfaceFinder, findsOneWidget);
      expect(
        tester.renderObject<RenderSessionDetailBlurredCover>(surfaceFinder),
        same(initialRender),
      );
      expect(initialRender.debugBlurredTextureSize, previousTextureSize);
      await waitForCachedSourceKey((coverB, bumpedRevision));
      expect(
        tester.renderObject<RenderSessionDetailBlurredCover>(surfaceFinder),
        same(initialRender),
      );
      expect(initialRender.debugBlurredTextureSize, const Size(64, 32));

      // 5. Switch to a coverless track -> cleanly unmounts blurred surface once resolved.
      final coverlessCompleter = Completer<String?>();
      update(() {
        requestKey = ('s1', '/track/4.mp3');
        initialCoverPath = null;
        coverFuture = coverlessCompleter.future;
      });
      await tester.pump();
      expect(surfaceFinder, findsOneWidget);
      coverlessCompleter.complete(null);
      await tester.pump();
      await tester.pump();
      expect(surfaceFinder, findsNothing);

      // 6. Recovering after a retry preserves the image & blur surface on the next switch.
      final delayedCover = File('${tempDir.path}/delayed.png');
      update(() {
        requestKey = ('s1', '/track/5.mp3');
        initialCoverPath = delayedCover.path;
        coverFuture = SynchronousFuture<String?>(delayedCover.path);
      });
      for (var i = 0; i < 20 && imageErrors == 0; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(imageErrors, 1);
      // Create the file before the 2-second retry timer fires.
      File(coverA).copySync(delayedCover.path);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      await tester.pump();
      await waitForCachedSourceKey((
        delayedCover.path,
        coverPathRevision(delayedCover.path),
      ));
      final recoveredRender = tester
          .renderObject<RenderSessionDetailBlurredCover>(surfaceFinder);

      // Now switch tracks to cover B -> render object stays mounted (not destroyed by retryAttempt reset).
      update(() {
        requestKey = ('s1', '/track/6.mp3');
        initialCoverPath = coverB;
        coverFuture = SynchronousFuture<String?>(coverB);
      });
      await tester.pump();
      expect(surfaceFinder, findsOneWidget);
      expect(
        tester.renderObject<RenderSessionDetailBlurredCover>(surfaceFinder),
        same(recoveredRender),
      );
      await waitForCachedSourceKey((coverB, bumpedRevision));
      expect(
        tester.renderObject<RenderSessionDetailBlurredCover>(surfaceFinder),
        same(recoveredRender),
      );
    },
  );

  testWidgets(
    'SessionDetailBlurredCoverBackground replaces stale coverPreview when same-path revision bumps before first decoded frame',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(450, 900);
      addTearDown(tester.view.reset);
      final interaction = UiInteractionCoordinator.instance;
      interaction.resetForTest();
      addTearDown(interaction.resetForTest);
      releaseRetainedCoverImages();
      addTearDown(releaseRetainedCoverImages);

      final tempDir = Directory.systemTemp.createTempSync('cover_preview_rev_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final coverFile = File('${tempDir.path}/cover.png');
      final originalPreview = await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawRect(
          const Rect.fromLTWH(0, 0, 32, 32),
          Paint()..color = const Color(0xFF44AA44),
        );
        final pic = recorder.endRecording();
        final img = await pic.toImage(32, 32);
        pic.dispose();
        final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
        coverFile.writeAsBytesSync(bytes!.buffer.asUint8List(), flush: true);
        return img;
      });
      addTearDown(() => originalPreview?.dispose());

      // Defer cold file decode (simulating active route flight) so only the
      // stale coverPreview renders before the revision bump happens.
      final flightToken = Object();
      interaction.beginInteraction(flightToken);
      addTearDown(() => interaction.endInteraction(flightToken));

      Object requestKey = ('s1', '/track/preview.mp3');
      Future<String?> coverFuture = SynchronousFuture<String?>(coverFile.path);
      late StateSetter update;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    SessionDetailBlurredCoverBackground(
                      isDark: false,
                      requestKey: requestKey,
                      coverPathFuture: coverFuture,
                      initialCoverPath: coverFile.path,
                      coverPreview: originalPreview,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await _waitForBackgroundCover(tester);
      final surfaceFinder = find.byType(SessionDetailBlurredCoverSurface);
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (tester
                .renderObject<RenderSessionDetailBlurredCover>(surfaceFinder)
                .debugBlurredTextureSize !=
            null) {
          break;
        }
      }
      final previewRender = tester
          .renderObject<RenderSessionDetailBlurredCover>(surfaceFinder);
      expect(previewRender.debugBlurredTextureSize, const Size(32, 32));

      // Before the first decoded file frame arrives, overwrite cover.png with
      // different-dimension bytes and bump its revision while coverPreview is still passed.
      final revisedBytes = await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawRect(
          const Rect.fromLTWH(0, 0, 48, 24),
          Paint()..color = const Color(0xFFDD5522),
        );
        final pic = recorder.endRecording();
        final img = await pic.toImage(48, 24);
        pic.dispose();
        final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
        img.dispose();
        return bytes!.buffer.asUint8List();
      });
      coverFile.writeAsBytesSync(revisedBytes!, flush: true);
      releaseRetainedCoverImagesForPath(coverFile.path);
      final bumpedRevision = coverPathRevision(coverFile.path);
      update(() {
        requestKey = ('s1', '/track/preview-bumped.mp3');
        coverFuture = SynchronousFuture<String?>(coverFile.path);
      });
      await tester.pump();
      // Still showing preview while deferred; preview must NOT claim the bumped file key.
      expect(
        previewRender.debugCachedSourceKey,
        isNot((coverFile.path, bumpedRevision)),
      );

      // End route flight so the revised file decodes and replaces the preview texture.
      interaction.endInteraction(flightToken);
      await tester.pump(const Duration(milliseconds: 200));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (surfaceFinder.evaluate().isNotEmpty &&
            tester
                    .renderObject<RenderSessionDetailBlurredCover>(
                      surfaceFinder,
                    )
                    .debugCachedSourceKey ==
                (coverFile.path, bumpedRevision)) {
          break;
        }
      }
      final finalRender = tester.renderObject<RenderSessionDetailBlurredCover>(
        surfaceFinder,
      );
      expect(finalRender.debugCachedSourceKey, (
        coverFile.path,
        bumpedRevision,
      ));
      expect(finalRender.debugBlurredTextureSize, const Size(48, 24));
    },
  );
}

class _CountingCoverCache extends CoverArtworkCacheService {
  _CountingCoverCache() : super(libraryService: LibraryService());

  int revisionLookups = 0;

  @override
  ({int epoch, int revision}) revisionForScope(String scope) {
    revisionLookups++;
    return super.revisionForScope(scope);
  }

  @override
  String? resolvedForPlaybackTrack(MusicTrack? track, {String? trackPath}) =>
      null;

  @override
  Future<String?> futureForPlaybackTrack(
    MusicTrack? track, {
    String? trackPath,
  }) => SynchronousFuture<String?>(null);
}
