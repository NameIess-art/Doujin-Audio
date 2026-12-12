import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/media_file_support.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/path_display.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/marquee_text.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import '../../library/application/library_organizer.dart';
import '../../library/presentation/library_providers.dart';
import '../application/audio_state_services.dart';
import '../application/playback_session_snapshot.dart';
import '../application/session_switcher_tree.dart';
import 'playback_position_ui_gate.dart';
import 'playback_providers.dart';
import 'playlist/playlist_progress_widgets.dart';
import 'playlist/playlist_shared_helpers.dart';
import 'playlist/playlist_subtitle_panel.dart';
import 'playlist/session_detail_background.dart';
import 'playlist/session_detail_theme.dart';

final floatingPlaybackSessionsProvider =
    Provider.autoDispose<List<PlaybackDirectoryEntry>>((ref) {
      final playback = ref.watch(playbackFacadeProvider);
      final paths = ref.watch(audioPathCoordinatorProvider);
      final sessions =
          ref.watch(
            playbackCatalogProvider.select((state) => state.value?.sessions),
          ) ??
          playback.catalogState.sessions;
      return sessions
          .where((session) {
            final path = session.currentTrackPath;
            if (path.isNotEmpty &&
                (session.isTemporary ||
                    (!isVideoMediaFile(path) &&
                        paths.sessionTrackForPath(session.id, path)?.isVideo !=
                            true))) {
              return true;
            }
            final queue = ref.watch(
              playbackSessionProvider(session.id).select(
                (snapshot) => (
                  definition: snapshot?.playbackQueue,
                  tracks: snapshot?.customQueueTracks,
                  loadingRequired: snapshot?.queueLoadingRequired ?? false,
                ),
              ),
            );
            bool isAudio(MusicTrack track) =>
                !track.isVideo && !isVideoMediaFile(track.path);
            // Restored queue headers can list tracks before their entries load.
            return (queue.loadingRequired &&
                    queue.definition?.hasTracks == true) ||
                (queue.definition?.entries.any(
                      (entry) => entry.tracks.any(isAudio),
                    ) ??
                    queue.tracks?.any(isAudio) ??
                    false);
          })
          .toList(growable: false);
    });

Future<T?> _showFloatingMenu<T>(
  BuildContext anchor,
  List<UnifiedMenuEntry<T>> entries,
) async {
  if (!anchor.mounted) return null;
  final box = anchor.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return null;
  final origin = box.localToGlobal(Offset.zero);
  return showUnifiedContextMenu(
    context: anchor,
    globalPosition: origin,
    globalAnchorRect: origin & box.size,
    compact: true,
    entries: entries,
  );
}

Iterable<SessionSwitcherNode> _trackNodes(
  Iterable<SessionSwitcherNode> nodes,
) sync* {
  for (final node in nodes) {
    if (node.isFolder) {
      yield* _trackNodes(node.children);
    } else {
      yield node;
    }
  }
}

class FloatingPlaybackPanel extends ConsumerStatefulWidget {
  const FloatingPlaybackPanel({
    super.key,
    required this.dragArea,
    required this.restore,
    required this.close,
    required this.resizeForSubtitles,
  });

  final Widget Function(Widget child) dragArea;
  final VoidCallback restore;
  final VoidCallback close;
  final Future<bool> Function(bool expanded) resizeForSubtitles;

  @override
  ConsumerState<FloatingPlaybackPanel> createState() =>
      _FloatingPlaybackPanelState();
}

class _FloatingPlaybackPanelState extends ConsumerState<FloatingPlaybackPanel> {
  Object? _coverRequest;
  Future<String?> _coverPathFuture = SynchronousFuture(null);
  String? _selectedSessionId;
  bool _preferExpandedSubtitles = true;
  bool _requestedSubtitlesExpanded = true;
  bool _windowSubtitlesExpanded = true;
  bool _resizing = false;

  void _scheduleSubtitleHeight(bool expanded) {
    if (_requestedSubtitlesExpanded == expanded) return;
    _requestedSubtitlesExpanded = expanded;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_syncSubtitleHeight());
    });
  }

  Future<void> _syncSubtitleHeight() async {
    if (_resizing) return;
    _resizing = true;
    try {
      while (mounted &&
          _windowSubtitlesExpanded != _requestedSubtitlesExpanded) {
        final expanded = _requestedSubtitlesExpanded;
        if (!await widget.resizeForSubtitles(expanded)) break;
        _windowSubtitlesExpanded = expanded;
      }
    } finally {
      _resizing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final paths = ref.read(audioPathCoordinatorProvider);
    final playback = ref.read(playbackFacadeProvider);
    final catalog =
        ref.watch(playbackCatalogProvider).value ?? playback.catalogState;
    final sessions = ref.watch(floatingPlaybackSessionsProvider);
    final playingIds = {
      for (final session in catalog.nowPlayingSessions)
        if (session.playbackRequested) session.id,
    };
    final focused = ref.watch(activeVisibleSessionCardIdProvider);
    final selected =
        sessions
            .where((session) => session.id == _selectedSessionId)
            .firstOrNull ??
        sessions
            .where(
              (session) =>
                  session.id == focused &&
                  (session.isTemporary || playingIds.contains(session.id)),
            )
            .firstOrNull ??
        sessions
            .where((session) => playingIds.contains(session.id))
            .firstOrNull ??
        sessions.where((session) => session.isTemporary).firstOrNull ??
        sessions.firstOrNull;
    final session = selected == null
        ? null
        : ref.watch(playbackSessionProvider(selected.id));
    final subtitles = ref.watch(playbackSubtitleServiceProvider);
    final trackPath = session?.currentTrackPath ?? '';
    final track = session == null
        ? null
        : paths.sessionTrackForPath(session.id, trackPath);
    final library = ref.watch(libraryFacadeProvider);
    final coverCache = library.coverArtworkCacheService;
    final coverScope =
        coverCache.coverSearchKeyForTrack(track, trackPath: trackPath) ??
        trackPath;
    final revision = ref.watch(
      coverGenerationProvider.select(
        (_) => coverCache.revisionForScope(coverScope),
      ),
    );
    final coverRevision = (
      scope: coverScope,
      epoch: revision.epoch,
      revision: revision.revision,
    );
    final initialPath = library.resolvedPlaybackCoverPathForTrack(
      track,
      trackPath: trackPath,
    );
    final coverRequest = (
      library,
      trackPath,
      coverRevision,
      track?.manualCoverPath,
      track?.coverCachePath,
    );
    if (_coverRequest != coverRequest) {
      _coverRequest = coverRequest;
      _coverPathFuture = trackPath.isEmpty
          ? SynchronousFuture(null)
          : track == null
          ? library.playbackCoverPathFutureForTrack(null, trackPath: trackPath)
          : ref
                .read(libraryCoverUiControllerProvider)
                .deferredPlaybackCover(track, context: context);
    }
    final coverPathFuture = _coverPathFuture;
    final requestKey = (session?.id, trackPath);
    final onImageError = coverCache.reportArtworkReadFailure;
    const coverHeight = 44.0;
    const coverWidth = coverHeight * 4 / 3;
    final cover = SizedBox(
      width: coverWidth,
      height: coverHeight,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: AsyncLocalCoverImage(
          future: coverPathFuture,
          requestKey: requestKey,
          initialPath: initialPath,
          onImageError: onImageError,
          cacheWidth: (coverWidth * MediaQuery.devicePixelRatioOf(context))
              .ceil(),
          browseThumbnail: true,
          deferLoadDuringInteraction: true,
          fit: BoxFit.cover,
        ),
      ),
    );

    final controls = ListenableBuilder(
      listenable: subtitles,
      child: Builder(
        builder: (context) {
          final colors = Theme.of(context).colorScheme;
          return Row(
            children: [
              if (sessions.length > 1)
                Builder(
                  builder: (anchor) => Semantics(
                    label: i18n.tr('floating_playback_sessions'),
                    child: TextButton(
                      onPressed: () async {
                        final entries = sessions
                            .map((option) {
                              final path = option.currentTrackPath;
                              final track = path.isEmpty
                                  ? null
                                  : paths.sessionTrackForPath(option.id, path);
                              final groupTitle =
                                  track?.groupKey ==
                                      LibraryOrganizer.singleFilesGroupKey
                                  ? ''
                                  : track?.groupTitle.trim() ?? '';
                              final queueName = option.queueName?.trim() ?? '';
                              final fallbackTitle = groupTitle.isNotEmpty
                                  ? groupTitle
                                  : queueName.isNotEmpty
                                  ? queueName
                                  : i18n.tr('my_untitled_work');
                              return UnifiedMenuEntry.action(
                                value: option.id,
                                label: track == null
                                    ? fallbackTitle
                                    : paths.workTitleForTrack(
                                        track,
                                        fallbackTitle: fallbackTitle,
                                      ),
                                selected: option.id == selected?.id,
                                iconWidget: option.id == selected?.id
                                    ? Icon(
                                        Icons.check_rounded,
                                        color: colors.primary,
                                      )
                                    : null,
                              );
                            })
                            .toList(growable: false);
                        final picked = await _showFloatingMenu(anchor, entries);
                        if (picked != null && mounted) {
                          setState(() => _selectedSessionId = picked);
                        }
                      },
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        minimumSize: const Size(0, 30),
                        foregroundColor: colors.onSurfaceVariant,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.layers_outlined, size: 16),
                          const SizedBox(width: 4),
                          Text(
                            i18n.tr('floating_playback_session_count', {
                              'count': sessions.length,
                            }),
                          ),
                          const Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 16,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Expanded(child: widget.dragArea(const SizedBox(height: 30))),
              _FloatingControl(
                label: i18n.tr('window_restore'),
                icon: Icons.north_east_rounded,
                onPressed: widget.restore,
              ),
              _FloatingControl(
                label: i18n.tr('floating_player_hide'),
                icon: Icons.close_rounded,
                onPressed: widget.close,
              ),
            ],
          );
        },
      ),
      builder: (context, header) {
        final hasSubtitles =
            session != null &&
            session.currentTrackPath.isNotEmpty &&
            subtitles
                    .overlaySubtitleAvailability(session.currentTrackPath)
                    .available ==
                true;
        final expanded = hasSubtitles && _preferExpandedSubtitles;
        _scheduleSubtitleHeight(expanded);
        // The runner clips 22 logical pixels on collapse. Keep popup
        // placement inside the visible area of the fixed Flutter surface.
        return Padding(
          padding: EdgeInsets.only(bottom: expanded ? 0 : 22),
          child: Overlay.wrap(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header!,
                  Expanded(
                    child: session == null
                        ? Center(child: Text(i18n.tr('floating_player_idle')))
                        : _FloatingTrack(
                            key: ValueKey((
                              session.id,
                              session.currentTrackPath,
                            )),
                            session: session,
                            track: track,
                            cover: cover,
                            i18n: i18n,
                            subtitlesExpanded: expanded,
                            onToggleSubtitles: hasSubtitles
                                ? () => setState(
                                    () => _preferExpandedSubtitles =
                                        !_preferExpandedSubtitles,
                                  )
                                : null,
                          ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    return SessionDetailTheme(
      coverPathFuture: coverPathFuture,
      initialCoverPath: initialPath,
      requestKey: requestKey,
      coverRevision: coverRevision,
      queueColorValue: session?.playbackQueue?.colorValue,
      child: Builder(
        builder: (context) {
          final theme = Theme.of(context);
          return Material(
            color: theme.colorScheme.surface,
            animationDuration: Duration.zero,
            child: Stack(
              fit: StackFit.expand,
              children: [
                SessionDetailBlurredCoverBackground(
                  isDark: theme.brightness == Brightness.dark,
                  requestKey: requestKey,
                  coverPathFuture: coverPathFuture,
                  initialCoverPath: initialPath,
                  onImageError: onImageError,
                ),
                controls,
              ],
            ),
          );
        },
      ),
    );
  }
}

class _FloatingTrack extends ConsumerStatefulWidget {
  const _FloatingTrack({
    super.key,
    required this.session,
    required this.track,
    required this.cover,
    required this.i18n,
    required this.subtitlesExpanded,
    required this.onToggleSubtitles,
  });

  final PlaybackSessionSnapshot session;
  final MusicTrack? track;
  final Widget cover;
  final AppLanguageProvider i18n;
  final bool subtitlesExpanded;
  final VoidCallback? onToggleSubtitles;

  @override
  ConsumerState<_FloatingTrack> createState() => _FloatingTrackState();
}

class _FloatingTrackState extends ConsumerState<_FloatingTrack> {
  static final _subtitleWhitespace = RegExp(r'\s+');

  late final _progress = PlaybackPositionUiGate(
    session: widget.session,
    includeBufferedPosition: false,
    deferDuringInteraction: false,
  );
  bool _openingTrackSwitcher = false;

  void _scrollVolume(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
    final playback = ref.read(playbackFacadeProvider);
    final id = widget.session.id;
    final session = playback.sessionById(id);
    if (session == null) return;
    final percent = (sessionVolumeDisplayValueFromGain(session.volume) * 100)
        .round();
    final next = (percent + (event.scrollDelta.dy < 0 ? 5 : -5)).clamp(
      0,
      sessionVolumeDisplayMaximumPercent,
    );
    if (next != percent) {
      unawaited(
        playback.setSessionVolume(
          id,
          sessionVolumeGainFromDisplayValue(next / 100),
        ),
      );
    }
  }

  Future<void> _switchAudio(BuildContext anchor) async {
    if (_openingTrackSwitcher) return;
    _openingTrackSwitcher = true;
    final paths = ref.read(audioPathCoordinatorProvider);
    final i18n = widget.i18n;
    try {
      final prepared = await paths.prepareSessionSwitcher(widget.session.id);
      if (!mounted || !anchor.mounted) return;
      if (prepared == null) {
        showAppSnackBar(anchor, i18n.tr('no_audio_files'));
        return;
      }
      final colors = Theme.of(anchor).colorScheme;
      final picked = await _showFloatingMenu(anchor, [
        for (final node in _trackNodes(prepared.tree.roots))
          UnifiedMenuEntry.action(
            value: node,
            label: node.title,
            selected: node.selected,
            iconWidget: node.selected
                ? Icon(Icons.check_rounded, color: colors.primary)
                : null,
          ),
      ]);
      final track = picked?.track;
      if (!mounted || picked == null || track == null) return;
      await paths.switchSessionSwitcherTrack(
        prepared.session,
        path: track.path,
        queueIndex: picked.queueIndex,
      );
    } catch (error, stackTrace) {
      AppLogService.error(
        'floating_session_switcher_failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (anchor.mounted) {
        showAppSnackBar(anchor, i18n.tr('operation_failed_retry'));
      }
    } finally {
      _openingTrackSwitcher = false;
    }
  }

  @override
  void didUpdateWidget(covariant _FloatingTrack oldWidget) {
    super.didUpdateWidget(oldWidget);
    _progress.updateSession(widget.session);
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final track = widget.track;
    final i18n = widget.i18n;
    final hasCurrentTrack = session.currentTrackPath.isNotEmpty;
    final canSeek = (session.duration ?? Duration.zero) > Duration.zero;
    final queue = session.playbackQueue;
    final canSwitch = queue != null
        ? queue.trackCount > 0
        : session.queueLoadingRequired ||
              (session.customQueueTracks?.length ?? 0) >
                  (hasCurrentTrack ? 1 : 0) ||
              ref
                      .read(audioPathCoordinatorProvider)
                      .cachedHasOtherTracksInSameWork(
                        session.currentTrackPath,
                      ) !=
                  false;
    final playback = ref.read(playbackFacadeProvider);
    final title = hasCurrentTrack
        ? track?.displayName ??
              PathDisplay.fileName(
                session.currentTrackPath,
                withoutExtension: true,
              )
        : queue?.name ?? i18n.tr('switch_audio');
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final volume = (sessionVolumeDisplayValueFromGain(session.volume) * 100)
        .round();
    return Column(
      children: [
        Row(
          children: [
            widget.cover,
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.titleSmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        SizedBox(
          height: 28,
          child: Center(
            child: SessionProgressBar(
              session: session,
              playback: playback,
              inlineTimecodes: true,
              compactSeekTarget: true,
            ),
          ),
        ),
        Stack(
          alignment: Alignment.center,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Builder(
                    builder: (anchor) => _FloatingControl(
                      label: i18n.tr('switch_audio'),
                      icon: Icons.queue_music_rounded,
                      onPressed: canSwitch
                          ? () => unawaited(_switchAudio(anchor))
                          : null,
                    ),
                  ),
                  Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerSignal: _scrollVolume,
                    child: SizedBox(
                      width: 34,
                      height: 30,
                      child: IconButton(
                        padding: EdgeInsets.zero,
                        onPressed: () =>
                            unawaited(playback.toggleSessionMute(session.id)),
                        icon: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                sessionVolumeIcon(session.volume),
                                size: 15,
                                semanticLabel: i18n.tr(
                                  session.volume <= 0.001 ? 'unmute' : 'mute',
                                ),
                              ),
                              Text(
                                '$volume',
                                semanticsLabel: '$volume%',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontSize: 10,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _FloatingControl(
                  label: i18n.tr('previous_track'),
                  icon: Icons.skip_previous_rounded,
                  onPressed:
                      playback.hasSessionAdjacentTrack(
                            session.id,
                            forward: false,
                          ) ||
                          (!session.isPlaybackQueue &&
                              _progress.value.position.inSeconds > 3)
                      ? () => unawaited(playback.seekSessionToPrev(session.id))
                      : null,
                ),
                _FloatingControl(
                  label: i18n.tr('rewind_5s'),
                  icon: Icons.replay_5_rounded,
                  onPressed: canSeek
                      ? () => unawaited(
                          playback.seekSessionByOffset(
                            session.id,
                            const Duration(seconds: -5),
                          ),
                        )
                      : null,
                ),
                SizedBox.square(
                  dimension: 36,
                  child: IconButton.filled(
                    padding: EdgeInsets.zero,
                    style: appSurfaceButtonStyle(
                      style: IconButton.styleFrom(
                        backgroundColor: colors.primary,
                        foregroundColor: colors.onPrimary,
                      ),
                      colorScheme: colors,
                      platform: theme.platform,
                    ),
                    icon: Icon(
                      session.playbackRequested
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 22,
                      semanticLabel: i18n.tr(
                        session.playbackRequested ? 'pause' : 'play',
                      ),
                    ),
                    onPressed: hasCurrentTrack
                        ? () => unawaited(
                            playback.toggleSessionPlayPause(session.id),
                          )
                        : null,
                  ),
                ),
                _FloatingControl(
                  label: i18n.tr('forward_5s'),
                  icon: Icons.forward_5_rounded,
                  onPressed: canSeek
                      ? () => unawaited(
                          playback.seekSessionByOffset(
                            session.id,
                            const Duration(seconds: 5),
                          ),
                        )
                      : null,
                ),
                _FloatingControl(
                  label: i18n.tr('next_track'),
                  icon: Icons.skip_next_rounded,
                  onPressed:
                      playback.hasSessionAdjacentTrack(
                        session.id,
                        forward: true,
                      )
                      ? () => unawaited(playback.seekSessionToNext(session.id))
                      : null,
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerRight,
              child: _FloatingControl(
                label: i18n.tr(
                  widget.onToggleSubtitles == null
                      ? 'no_subtitle_for_track'
                      : widget.subtitlesExpanded
                      ? 'floating_subtitles_collapse'
                      : 'floating_subtitles_expand',
                ),
                icon: widget.subtitlesExpanded
                    ? Icons.closed_caption_rounded
                    : Icons.closed_caption_outlined,
                onPressed: widget.onToggleSubtitles,
              ),
            ),
          ],
        ),
        Expanded(
          child: PlaybackSubtitleCueBuilder(
            session: session,
            positionGate: _progress,
            builder: (context, text) {
              if (!widget.subtitlesExpanded) {
                return const SizedBox.shrink();
              }
              final line = text?.replaceAll(_subtitleWhitespace, ' ').trim();
              return Container(
                key: const ValueKey('floating_subtitle_panel'),
                width: double.infinity,
                margin: const EdgeInsets.only(top: 4),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: line == null || line.isEmpty
                    ? null
                    : ClipRect(
                        child: MarqueeText(
                          text: line,
                          style: theme.textTheme.bodySmall,
                          edgePadding: 0,
                        ),
                      ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _FloatingControl extends StatelessWidget {
  const _FloatingControl({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 32,
    height: 30,
    child: IconButton(
      padding: EdgeInsets.zero,
      icon: Icon(icon, size: 18, semanticLabel: label),
      onPressed: onPressed,
    ),
  );
}
