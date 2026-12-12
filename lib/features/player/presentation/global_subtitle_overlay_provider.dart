import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/subtitle_settings_provider.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/path_display.dart';
import '../../library/presentation/library_providers.dart';
import '../application/playback_session.dart';
import '../application/playback_session_snapshot.dart';
import 'playback_providers.dart';

typedef _OverlayCandidate = ({
  PlaybackSession session,
  String trackPath,
  String title,
  String? workTitle,
  DateTime? lastPlayedAt,
});

typedef GlobalSubtitleOverlayState = ({
  bool hasEnabledSessions,
  ({PlaybackSession session, String trackPath})? selected,
  Map<String, String> names,
});

final globalSubtitleOverlayProvider =
    NotifierProvider.autoDispose<
      GlobalSubtitleOverlayNotifier,
      GlobalSubtitleOverlayState
    >(GlobalSubtitleOverlayNotifier.new);

final globalSubtitleOverlaySessionProvider = Provider.autoDispose((ref) {
  return ref.watch(
    globalSubtitleOverlayProvider.select((state) {
      final selected = state.selected;
      if (selected == null) return null;
      return (
        session: selected.session,
        trackPath: selected.trackPath,
        source: state.names.length > 1
            ? state.names[selected.session.id]
            : null,
      );
    }),
  );
});

final _sourceWhitespace = RegExp(r'\s+');

class GlobalSubtitleOverlayNotifier
    extends Notifier<GlobalSubtitleOverlayState> {
  String? _selectedId;

  @override
  GlobalSubtitleOverlayState build() {
    final (show, enabled) = ref.watch(
      subtitleSettingsProvider.select(
        (state) => (state.showSubtitlesMap, state.globalSubtitlesMap),
      ),
    );
    if (!enabled.values.contains(true)) {
      _selectedId = null;
      return (hasEnabledSessions: false, selected: null, names: const {});
    }
    final playback = ref.watch(playbackFacadeProvider);
    final catalog =
        ref.watch(
          playbackCatalogProvider.select((value) => value.value?.sessions),
        ) ??
        playback.catalogState.sessions;
    final subtitles = ref.watch(playbackSubtitleServiceProvider);
    final ready = <_OverlayCandidate>[];
    final pendingPaths = <String>{};
    _OverlayCandidate? current;
    _OverlayCandidate? mostRecent;
    Duration? nextRetry;
    var hasEnabledSessions = false;
    for (final entry in catalog) {
      final id = entry.id;
      if (show[id] == false || enabled[id] != true) continue;
      final session = playback.sessions[id];
      if (session == null) continue;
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
      hasEnabledSessions = true;
      if (!live.playing) continue;
      final (:available, :retryAfter) = subtitles.overlaySubtitleAvailability(
        trackPath,
      );
      if (retryAfter != null && (nextRetry == null || retryAfter < nextRetry)) {
        nextRetry = retryAfter;
      }
      if (available == false) continue;
      if (available == null) pendingPaths.add(trackPath);
      if (available == null && id != _selectedId) continue;
      final track =
          session.trackForPath(trackPath) ??
          ref.read(libraryFacadeProvider).trackByPath(trackPath);
      final displayName = track?.displayName.trim();
      final candidate = (
        session: session,
        trackPath: trackPath,
        title: displayName != null && displayName.isNotEmpty
            ? displayName
            : PathDisplay.fileName(trackPath, withoutExtension: true),
        workTitle: track?.groupTitle,
        lastPlayedAt: entry.lastPlayedAt,
      );
      if (id == _selectedId) current = candidate;
      if (available == null) continue;
      ready.add(candidate);
      final playedAt = candidate.lastPlayedAt;
      final previous = mostRecent?.lastPlayedAt;
      if (mostRecent == null ||
          (playedAt != null &&
              (previous == null || playedAt.isAfter(previous)))) {
        mostRecent = candidate;
      }
    }

    if (hasEnabledSessions) {
      final invalidate = ref.invalidateSelf;
      subtitles.addListener(invalidate);
      // Remote subtitles can recover during playback even with the window hidden.
      final retryTimer = nextRetry == null
          ? null
          : Timer(nextRetry, invalidate);
      var disposed = false;
      ref.onDispose(() {
        disposed = true;
        retryTimer?.cancel();
        subtitles.removeListener(invalidate);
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

    final selected = current ?? mostRecent;
    _selectedId = selected?.session.id;
    final sources = [
      ...ready,
      if (current != null && !ready.contains(current)) current,
    ];
    final titleCounts = <String, int>{};
    for (final source in sources) {
      titleCounts.update(source.title, (count) => count + 1, ifAbsent: () => 1);
    }
    final names = <String, String>{};
    final nameCounts = <String, int>{};
    for (final source in sources) {
      final workTitle = source.workTitle?.trim();
      final name =
          titleCounts[source.title]! > 1 &&
              workTitle != null &&
              workTitle.isNotEmpty &&
              workTitle != source.title
          ? '${source.title} · $workTitle'
          : source.title;
      final label = name.replaceAll(_sourceWhitespace, ' ').trim();
      final visibleLabel = label.isEmpty ? source.trackPath : label;
      names[source.session.id] = visibleLabel;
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
      hasEnabledSessions: hasEnabledSessions,
      selected: selected == null
          ? null
          : (session: selected.session, trackPath: selected.trackPath),
      names: Map.unmodifiable(names),
    );
  }

  void selectSource(String sessionId) {
    if (_selectedId == sessionId || !state.names.containsKey(sessionId)) return;
    _selectedId = sessionId;
    ref.invalidateSelf();
  }

  @override
  bool updateShouldNotify(
    GlobalSubtitleOverlayState previous,
    GlobalSubtitleOverlayState next,
  ) =>
      previous.selected != next.selected ||
      previous.hasEnabledSessions != next.hasEnabledSessions ||
      !mapEquals(previous.names, next.names);
}
