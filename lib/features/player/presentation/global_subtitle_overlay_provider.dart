import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/subtitle_settings_provider.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/path_display.dart';
import '../../library/presentation/library_providers.dart';
import '../application/playback_session_snapshot.dart';
import '../application/subtitle_overlay_controller.dart';
import 'playback_providers.dart';

typedef GlobalSubtitleOverlayState = ({
  bool hasEnabledSessions,
  List<SubtitleOverlayTarget> targets,
});

final globalSubtitleOverlayProvider =
    NotifierProvider.autoDispose<
      GlobalSubtitleOverlayNotifier,
      GlobalSubtitleOverlayState
    >(GlobalSubtitleOverlayNotifier.new);

final _sourceWhitespace = RegExp(r'\s+');

class GlobalSubtitleOverlayNotifier
    extends Notifier<GlobalSubtitleOverlayState> {
  @override
  GlobalSubtitleOverlayState build() {
    final (show, enabled) = ref.watch(
      subtitleSettingsProvider.select(
        (state) => (state.showSubtitlesMap, state.globalSubtitlesMap),
      ),
    );
    if (!enabled.values.contains(true)) {
      return (hasEnabledSessions: false, targets: const []);
    }
    final playback = ref.watch(playbackFacadeProvider);
    final catalog =
        ref.watch(
          playbackCatalogProvider.select((value) => value.value?.sessions),
        ) ??
        playback.catalogState.sessions;
    final subtitles = ref.watch(playbackSubtitleServiceProvider);
    final sources =
        <({SubtitleOverlayTarget target, String title, String? workTitle})>[];
    final pendingPaths = <String>{};
    Duration? nextRetry;
    var hasEnabledSessions = false;
    var playingCount = 0;
    final ordered =
        catalog
            .where(
              (entry) => show[entry.id] != false && enabled[entry.id] == true,
            )
            .toList()
          ..sort((left, right) {
            final byCreation = left.createdAt.compareTo(right.createdAt);
            return byCreation == 0 ? left.id.compareTo(right.id) : byCreation;
          });
    for (final entry in ordered) {
      final id = entry.id;
      final session = playback.sessions[id];
      if (session == null) continue;
      hasEnabledSessions = true;
      final live = ref.watch(
        playbackSessionProvider(id).select(
          (snapshot) => (
            playing:
                snapshot != null &&
                snapshot.playbackError == null &&
                (session.isAdvancingAfterCompletion ||
                    (snapshot.playbackRequested &&
                        snapshot.state.processing !=
                            PlaybackProcessingStatus.completed)),
            trackPath: snapshot?.currentTrackPath,
            queueVersion: snapshot?.queueVersion,
          ),
        ),
      );
      final trackPath = live.trackPath;
      if (trackPath == null || trackPath.isEmpty) continue;
      if (!live.playing) continue;
      playingCount++;
      final (:available, :retryAfter) = subtitles.overlaySubtitleAvailability(
        trackPath,
      );
      if (retryAfter != null && (nextRetry == null || retryAfter < nextRetry)) {
        nextRetry = retryAfter;
      }
      if (available == false) continue;
      if (available == null) pendingPaths.add(trackPath);
      final track =
          session.trackForPath(trackPath) ??
          ref.read(libraryFacadeProvider).trackByPath(trackPath);
      final displayName = track?.displayName.trim();
      final title = displayName != null && displayName.isNotEmpty
          ? displayName
          : PathDisplay.fileName(trackPath, withoutExtension: true);
      sources.add((
        target: (
          session: session,
          trackPath: trackPath,
          source: null,
          ready: available == true,
        ),
        title: title.isEmpty ? trackPath : title,
        workTitle: track?.groupTitle.trim(),
      ));
    }

    if (hasEnabledSessions) {
      final invalidate = ref.invalidateSelf;
      final lastAvailabilityRevision = subtitles.availabilityRevision;
      void onSubtitlesChanged() {
        if (subtitles.availabilityRevision != lastAvailabilityRevision ||
            pendingPaths.any(
              (path) =>
                  subtitles.overlaySubtitleAvailability(path).available != null,
            )) {
          invalidate();
        }
      }

      subtitles.addListener(onSubtitlesChanged);
      // Remote subtitles can recover during playback even with the window hidden.
      final retryTimer = nextRetry == null
          ? null
          : Timer(nextRetry, invalidate);
      var disposed = false;
      ref.onDispose(() {
        disposed = true;
        retryTimer?.cancel();
        subtitles.removeListener(onSubtitlesChanged);
      });
      if (pendingPaths.isNotEmpty) {
        unawaited(
          Future<void>.microtask(() {
            if (disposed) return;
            for (final path in pendingPaths) {
              final (:loading, text: _) = subtitles.readPlaybackSubtitle(
                path,
                Duration.zero,
              );
              if (loading != null) {
                unawaited(
                  loading.then<void>(
                    (_) {},
                    onError: (Object error, StackTrace stack) {
                      AppLogService.warning(
                        'global_subtitle_load_failed',
                        error: error,
                        stackTrace: stack,
                      );
                    },
                  ),
                );
              }
            }
          }),
        );
      }
    }

    if (playingCount < 2) {
      return (
        hasEnabledSessions: hasEnabledSessions,
        targets: List.unmodifiable(sources.map((source) => source.target)),
      );
    }
    final titleCounts = <String, int>{};
    for (final source in sources) {
      titleCounts.update(source.title, (count) => count + 1, ifAbsent: () => 1);
    }
    final names = <String, String>{};
    final nameCounts = <String, int>{};
    for (final source in sources) {
      final workTitle = source.workTitle;
      final name =
          titleCounts[source.title]! > 1 &&
              workTitle != null &&
              workTitle.isNotEmpty &&
              workTitle != source.title
          ? '${source.title} · $workTitle'
          : source.title;
      final label = name.replaceAll(_sourceWhitespace, ' ').trim();
      final visibleLabel = label.isEmpty ? source.target.trackPath : label;
      names[source.target.session.id] = visibleLabel;
      nameCounts.update(visibleLabel, (count) => count + 1, ifAbsent: () => 1);
    }
    final ordinals = <String, int>{};
    names.updateAll((_, name) {
      if (nameCounts[name] == 1) return name;
      final ordinal = ordinals.update(
        name,
        (value) => value + 1,
        ifAbsent: () => 1,
      );
      return '$name ($ordinal)';
    });
    return (
      hasEnabledSessions: true,
      targets: List.unmodifiable([
        for (final source in sources)
          (
            session: source.target.session,
            trackPath: source.target.trackPath,
            source: names[source.target.session.id],
            ready: source.target.ready,
          ),
      ]),
    );
  }

  @override
  bool updateShouldNotify(
    GlobalSubtitleOverlayState previous,
    GlobalSubtitleOverlayState next,
  ) =>
      previous.hasEnabledSessions != next.hasEnabledSessions ||
      !listEquals(previous.targets, next.targets);
}
