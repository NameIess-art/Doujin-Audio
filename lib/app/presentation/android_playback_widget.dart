import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/library/presentation/library_providers.dart';
import '../../features/player/application/native_playback_bridge.dart';
import '../../features/player/presentation/playback_providers.dart';
import '../../features/player/presentation/playlist/session_detail_theme.dart';
import '../state/app_runtime_providers.dart';
import 'app_presentation_providers.dart';

final _widgetTarget = StreamProvider.autoDispose<PlaybackSubtitleTarget?>(
  (ref) =>
      ref.watch(playbackFacadeProvider).nativeRepository.widgetCoverTargets,
);

final androidPlaybackWidgetColors = FutureProvider.autoDispose<void>((
  ref,
) async {
  final target = ref.watch(_widgetTarget).value;
  if (target == null) return;
  final sessionInfo = ref.watch(
    playbackSessionProvider(target.sessionId).select(
      (s) => s == null
          ? null
          : (
              path: s.currentTrackPath,
              queueColorValue: s.playbackQueue?.colorValue,
            ),
    ),
  );
  final path = sessionInfo?.path;
  if (path == null) return;
  final queueColorValue = sessionInfo?.queueColorValue;
  final playback = ref.read(playbackFacadeProvider);
  if (path != target.path &&
      playback.resolveRetargetedPath(path) != target.path &&
      playback.sessionById(target.sessionId)?.loadedPath != target.path) {
    return;
  }
  ref.watch(
    libraryStateProvider.select((state) => state.value?.contentRevision),
  );
  final library = ref.read(libraryFacadeProvider);
  final track = ref.read(audioPathCoordinatorProvider).trackByPath(path);
  final cache = library.coverArtworkCacheService;
  final scope = cache.coverSearchKeyForTrack(track, trackPath: path) ?? path;
  final revision = ref.watch(
    coverGenerationProvider.select((_) => cache.revisionForScope(scope)),
  );
  final pureBlack = ref.watch(
    themeProviderInstanceProvider.select((theme) => theme.pureBlackTheme),
  );
  final highContrast = WidgetsBinding
      .instance
      .platformDispatcher
      .accessibilityFeatures
      .highContrast;
  final themeProvider = ref.read(themeProviderInstanceProvider);
  Map<String, int>? colors;
  try {
    final cover = await library.playbackCoverPathFutureForTrack(
      track,
      trackPath: path,
    );
    if (!ref.mounted) return;
    if (cover != null && cover.isNotEmpty) {
      final schemes = await Future.wait([
        for (final brightness in [Brightness.light, Brightness.dark])
          sessionDetailCoverScheme(
            path: cover,
            revision: (
              scope: scope,
              epoch: revision.epoch,
              revision: revision.revision,
            ),
            brightness: brightness,
            pureBlack: pureBlack,
            highContrast: highContrast,
          ),
      ]);
      if (!ref.mounted) return;
      colors = themeProvider.playbackWidgetColors(
        highContrast: highContrast,
        lightCover: schemes.first,
        darkCover: schemes.last,
      );
    }
  } on Exception {
    // Missing or unreadable artwork falls back to queue or app palette.
  }
  if (!ref.mounted) return;
  if (colors == null && queueColorValue != null) {
    final queueColor = Color(queueColorValue);
    final lightScheme = createPlaybackQueueSessionDetailTheme(
      themeProvider.themeFor(Brightness.light, highContrast: highContrast),
      queueColor,
    ).colorScheme;
    final darkScheme = createPlaybackQueueSessionDetailTheme(
      themeProvider.themeFor(Brightness.dark, highContrast: highContrast),
      queueColor,
    ).colorScheme;
    colors = themeProvider.playbackWidgetColors(
      highContrast: highContrast,
      lightCover: lightScheme,
      darkCover: darkScheme,
    );
  }
  await ref
      .read(appLifecyclePlatformServiceProvider)
      .syncWidgetCover(target.sessionId, target.path, colors);
});
