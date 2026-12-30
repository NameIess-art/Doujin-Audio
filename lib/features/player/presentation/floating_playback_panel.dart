import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show Shader;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyUpEvent, LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/media_file_support.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/path_display.dart';
import '../../../core/media/time_text_formatters.dart';
import '../../../core/platform/windows_floating_player_geometry.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_slider_themes.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/marquee_text.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/drag_only_scrollbar.dart';
import '../../library/application/library_organizer.dart';
import '../../library/presentation/library_providers.dart';
import '../application/audio_state_services.dart';
import '../application/playback_session_snapshot.dart';
import '../application/playback_subtitle_service.dart';
import '../application/session_switcher_tree.dart';
import 'playback_position_ui_gate.dart';
import 'playback_providers.dart';
import 'playlist/playlist_progress_widgets.dart';
import 'playlist/playlist_shared_helpers.dart';
import 'playlist/playlist_subtitle_panel.dart';
import 'playlist/session_detail_background.dart';
import 'playlist/session_detail_theme.dart';

part 'floating_playback_menu.dart';

class _FloatingPlaybackSessionsNotifier
    extends Notifier<List<PlaybackDirectoryEntry>> {
  @override
  bool updateShouldNotify(
    List<PlaybackDirectoryEntry> previous,
    List<PlaybackDirectoryEntry> next,
  ) => !listEquals(previous, next);

  @override
  List<PlaybackDirectoryEntry> build() {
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
  }
}

final floatingPlaybackSessionsProvider =
    NotifierProvider.autoDispose<
      _FloatingPlaybackSessionsNotifier,
      List<PlaybackDirectoryEntry>
    >(_FloatingPlaybackSessionsNotifier.new);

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
    required this.resize,
    required this.dragging,
  });

  final Widget Function(Widget child) dragArea;
  final VoidCallback restore;
  final VoidCallback close;
  final Future<bool> Function(int height) resize;
  final ValueListenable<bool> dragging;

  @override
  ConsumerState<FloatingPlaybackPanel> createState() =>
      _FloatingPlaybackPanelState();
}

TextStyle _floatingTitleStyle(ThemeData theme, {bool compact = false}) =>
    (theme.textTheme.titleSmall ?? const TextStyle()).copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      height: compact ? 1.2 : null,
      color: sessionDetailForeground(
        theme.colorScheme,
        SessionDetailForegroundLevel.strong,
      ),
    );

TextStyle _floatingSubtitleStyle(ThemeData theme) =>
    (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
      fontSize: 12,
      fontWeight: FontWeight.w500,
      height: 1.2,
      color: theme.colorScheme.onSurfaceVariant,
    );

TextStyle _floatingTimeStyle(ThemeData theme) =>
    (theme.textTheme.labelSmall ?? const TextStyle()).copyWith(
      fontSize: 11,
      fontWeight: FontWeight.w500,
      color: sessionDetailForeground(
        theme.colorScheme,
        SessionDetailForegroundLevel.muted,
        darkFallback: theme.colorScheme.onSurfaceVariant.withValues(
          alpha: 0.86,
        ),
      ),
      fontFeatures: const [FontFeature.tabularFigures()],
    );

enum _Hold { drag, menu, playlist, seek, volume, focus }

class _FloatingPlaybackPanelState extends ConsumerState<FloatingPlaybackPanel>
    with SingleTickerProviderStateMixin {
  Object? _coverRequest;
  Future<String?> _coverPathFuture = SynchronousFuture(null);
  String? _selectedSessionId;
  bool _showSubtitles = true;
  bool _disposed = false;
  final _holds = <_Hold>{};
  bool _inside = false;
  Timer? _collapse;
  bool _hasSession = false;
  int _requestedHeight = FloatingPlayerGeometry.collapsedHeight;
  final _appliedHeight = ValueNotifier<int>(
    FloatingPlayerGeometry.collapsedHeight,
  );
  bool _resizing = false;
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addListener(_resize);
  late final _reverseMotion = ReverseAnimation(_motion);
  double _glowAlpha = 0.24;
  double? _cachedGlowAlpha;
  Rect? _cachedGlowRect;
  ui.Shader? _cachedGlowShader;

  ui.Shader _glowShaderCallback(Rect rect) {
    final cached = _cachedGlowShader;
    if (cached != null &&
        _cachedGlowRect == rect &&
        _cachedGlowAlpha == _glowAlpha) {
      return cached;
    }
    final shader = RadialGradient(
      center: const Alignment(-.8, -.4),
      radius: 1.8,
      colors: [
        Colors.white.withValues(alpha: _glowAlpha),
        Colors.transparent,
      ],
    ).createShader(rect);
    _cachedGlowRect = rect;
    _cachedGlowAlpha = _glowAlpha;
    return _cachedGlowShader = shader;
  }

  @override
  void initState() {
    super.initState();
    widget.dragging.addListener(_dragChanged);
  }

  @override
  void didUpdateWidget(FloatingPlaybackPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.dragging != oldWidget.dragging) {
      oldWidget.dragging.removeListener(_dragChanged);
      widget.dragging.addListener(_dragChanged);
      _dragChanged();
    }
  }

  void _dragChanged() => _hold(_Hold.drag, widget.dragging.value);

  void _hold(_Hold reason, bool active) {
    if (_disposed || !mounted) return;
    if (active ? _holds.add(reason) : _holds.remove(reason)) _updateHover();
  }

  void _updateHover() {
    _collapse?.cancel();
    if (_inside || _holds.isNotEmpty) {
      if ((!_motion.isCompleted && !_motion.isAnimating) ||
          _motion.status == AnimationStatus.reverse) {
        _animate(true);
      }
    } else {
      _collapse = Timer(
        const Duration(milliseconds: 300),
        () => _animate(false),
      );
    }
  }

  void _animate(bool expand) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : Duration(milliseconds: expand ? 220 : 180);
    if (expand) {
      _motion.animateTo(1, duration: duration, curve: kAppSpringCurve);
    } else {
      _motion.animateBack(0, duration: duration, curve: kAppSpringCurve);
    }
  }

  int _targetHeight() {
    if (!_hasSession) return FloatingPlayerGeometry.collapsedHeight;
    return FloatingPlayerGeometry.collapsedHeight +
        (FloatingPlayerGeometry.travel * _motion.value).round();
  }

  // At most one native resize is in flight, and intermediate animation steps
  // are quantized to reduce Win32 SetWindowPos/SetWindowRgn churn while
  // always landing on the exact collapsed or expanded height.
  Future<void> _resize() async {
    final target = _targetHeight();
    final isEndpoint =
        target == FloatingPlayerGeometry.collapsedHeight ||
        target == FloatingPlayerGeometry.expandedHeight ||
        !_motion.isAnimating;
    if (!isEndpoint && (target - _appliedHeight.value).abs() < 8) {
      return;
    }
    _requestedHeight = target;
    if (_resizing) return;
    _resizing = true;
    try {
      while (mounted && _requestedHeight != _appliedHeight.value) {
        final height = _requestedHeight;
        if (!await widget.resize(height)) break;
        if (!mounted) break;
        _appliedHeight.value = height;
      }
    } finally {
      _resizing = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cachedGlowShader = null;
    widget.dragging.removeListener(_dragChanged);
    _collapse?.cancel();
    _motion.dispose();
    _appliedHeight.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final paths = ref.read(audioPathCoordinatorProvider);
    final playback = ref.read(playbackFacadeProvider);
    final nowPlaying =
        ref.watch(
          playbackCatalogProvider.select(
            (state) => state.value?.nowPlayingSessions,
          ),
        ) ??
        playback.catalogState.nowPlayingSessions;
    final sessions = ref.watch(floatingPlaybackSessionsProvider);
    final playingIds = {
      for (final session in nowPlaying)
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
    final hasSession = session != null;
    if (_hasSession != hasSession) {
      _hasSession = hasSession;
      final targetHeight = _targetHeight();
      if (_appliedHeight.value != targetHeight) {
        scheduleMicrotask(() {
          if (mounted) unawaited(_resize());
        });
      }
    }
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

    const coverSize = 38.0;
    final title = session == null
        ? i18n.tr('floating_player_idle')
        : trackPath.isEmpty
        ? session.playbackQueue?.name ?? i18n.tr('switch_audio')
        : track?.displayName ??
              PathDisplay.fileName(trackPath, withoutExtension: true);
    return SessionDetailTheme(
      coverPathFuture: coverPathFuture,
      initialCoverPath: initialPath,
      requestKey: requestKey,
      coverRevision: coverRevision,
      queueColorValue: session?.playbackQueue?.colorValue,
      child: Builder(
        builder: (context) {
          final theme = Theme.of(context);
          final colors = theme.colorScheme;
          final tokens = AppDesignTokens.of(context);
          final isDark = theme.brightness == Brightness.dark;
          final titleStyle = _floatingTitleStyle(theme);
          final surfaceColor = tokens.pureBlack && isDark
              ? colors.surface
              : appFloatingSurfaceColor(colors);
          final cover = SizedBox.square(
            dimension: coverSize,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: appOverlayBorderColor(colors, tokens),
                ),
              ),
              child: ClipOval(
                child: AsyncLocalCoverImage(
                  future: coverPathFuture,
                  requestKey: requestKey,
                  initialPath: initialPath,
                  onImageError: onImageError,
                  cacheWidth:
                      (coverSize * MediaQuery.devicePixelRatioOf(context))
                          .ceil(),
                  browseThumbnail: true,
                  deferLoadDuringInteraction: true,
                  fit: BoxFit.cover,
                ),
              ),
            ),
          );

          final windowActions = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _FloatingControl(
                label: i18n.tr('window_restore'),
                icon: Icons.north_east_rounded,
                onPressed: widget.restore,
              ),
              const SizedBox(width: 4),
              _FloatingControl(
                label: i18n.tr('floating_player_hide'),
                icon: Icons.close_rounded,
                onPressed: widget.close,
              ),
            ],
          );
          final header = Row(
            children: [
              const SizedBox(width: 64),
              Expanded(
                child: widget.dragArea(
                  Center(
                    child: Text(
                      title,
                      style: titleStyle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              windowActions,
            ],
          );
          final artwork = SessionDetailBlurredCoverBackground(
            isDark: isDark,
            requestKey: requestKey,
            coverPathFuture: coverPathFuture,
            initialCoverPath: initialPath,
            onImageError: onImageError,
          );
          final content = Overlay.wrap(
            child: Stack(
              fit: StackFit.expand,
              children: [
                widget.dragArea(const SizedBox.expand()),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: FloatingPlayerGeometry.expandedHeight.toDouble(),
                  child: session == null
                      ? Align(
                          alignment: Alignment.topCenter,
                          child: SizedBox(
                            height: FloatingPlayerGeometry.collapsedHeight
                                .toDouble(),
                            child: _FloatingMotionCrossfade(
                              motion: _motion,
                              reverseMotion: _reverseMotion,
                              compact: IgnorePointer(
                                child: Center(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: titleStyle,
                                  ),
                                ),
                              ),
                              expanded: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.xs,
                                ),
                                child: Center(child: header),
                              ),
                            ),
                          ),
                        )
                      : _FloatingTrack(
                          key: ValueKey((session.id, trackPath)),
                          session: session,
                          title: title,
                          cover: cover,
                          i18n: i18n,
                          motion: _motion,
                          reverseMotion: _reverseMotion,
                          windowActions: windowActions,
                          sessions: sessions,
                          playingIds: playingIds,
                          selectSession: (id) =>
                              setState(() => _selectedSessionId = id),
                          hold: _hold,
                          subtitles: subtitles,
                          showSubtitles: _showSubtitles,
                          onToggleSubtitles: () =>
                              setState(() => _showSubtitles = !_showSubtitles),
                        ),
                ),
              ],
            ),
          );
          _glowAlpha = tokens.pureBlack && isDark
              ? 0.14
              : isDark
              ? 0.24
              : 0.30;
          final showArtworkGlow = session != null && trackPath.isNotEmpty;
          final frameBorderColor = tokens.highContrast
              ? colors.outline
              : isDark
              ? colors.outline.withValues(alpha: tokens.pureBlack ? 0.58 : 0.52)
              : colors.outline.withValues(alpha: 0.42);
          final mediaQuery = MediaQuery.of(context);
          final clampedTextScaler = mediaQuery.textScaler.clamp(
            minScaleFactor: 0.85,
            maxScaleFactor: 1.25,
          );
          return MediaQuery(
            data: mediaQuery.copyWith(textScaler: clampedTextScaler),
            child: Align(
              alignment: Alignment.topCenter,
              child: MouseRegion(
                onEnter: (_) {
                  _inside = true;
                  _updateHover();
                },
                onExit: (_) {
                  _inside = false;
                  _updateHover();
                },
                child: ValueListenableBuilder<int>(
                  valueListenable: _appliedHeight,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (showArtworkGlow)
                        RepaintBoundary(
                          child: IgnorePointer(
                            child: ShaderMask(
                              blendMode: BlendMode.dstIn,
                              shaderCallback: _glowShaderCallback,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [artwork],
                              ),
                            ),
                          ),
                        ),

                      if (showArtworkGlow &&
                          !tokens.pureBlack &&
                          !MediaQuery.highContrastOf(context))
                        IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  colors.primary.withValues(alpha: 0.06),
                                  Colors.transparent,
                                  colors.primary.withValues(alpha: 0.025),
                                ],
                              ),
                            ),
                          ),
                        ),
                      content,
                    ],
                  ),
                  builder: (context, appliedHeight, child) {
                    final height = appliedHeight.toDouble();
                    final t =
                        ((height - FloatingPlayerGeometry.collapsedHeight) /
                                FloatingPlayerGeometry.travel)
                            .clamp(0.0, 1.0);
                    final radius = BorderRadius.circular(
                      FloatingPlayerGeometry.collapsedRadius * (1 - t) +
                          FloatingPlayerGeometry.expandedRadius * t,
                    );
                    return SizedBox(
                      width: FloatingPlayerGeometry.width.toDouble(),
                      height: height,
                      child: ClipRRect(
                        borderRadius: radius,
                        child: Material(
                          color: surfaceColor,
                          child: DecoratedBox(
                            key: const ValueKey<String>(
                              'floating_player_frame_border',
                            ),
                            position: DecorationPosition.foreground,
                            decoration: BoxDecoration(
                              borderRadius: radius,
                              // Use a 1.5px inside stroke so the perimeter stays
                              // continuous along the Win32 CreateRoundRectRgn curve.
                              border: Border.all(
                                color: frameBorderColor,
                                width: 1.5,
                              ),
                            ),
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final contentHeight = math.max(
                                  FloatingPlayerGeometry.expandedHeight
                                      .toDouble(),
                                  constraints.maxHeight,
                                );
                                return OverflowBox(
                                  alignment: Alignment.topCenter,
                                  minHeight: contentHeight,
                                  maxHeight: contentHeight,
                                  child: child,
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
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
    required this.title,
    required this.motion,
    required this.reverseMotion,
    required this.hold,
    required this.sessions,
    required this.playingIds,
    required this.selectSession,
    required this.windowActions,
    required this.cover,
    required this.i18n,
    required this.subtitles,
    required this.showSubtitles,
    required this.onToggleSubtitles,
  });

  final PlaybackSessionSnapshot session;
  final String title;
  final Animation<double> motion;
  final Animation<double> reverseMotion;
  final void Function(_Hold, bool) hold;
  final List<PlaybackDirectoryEntry> sessions;
  final Set<String> playingIds;
  final ValueChanged<String> selectSession;
  final Widget windowActions;
  final Widget cover;
  final AppLanguageProvider i18n;
  final PlaybackSubtitleService subtitles;
  final bool showSubtitles;
  final VoidCallback onToggleSubtitles;

  @override
  ConsumerState<_FloatingTrack> createState() => _FloatingTrackState();
}

class _FloatingTrackState extends ConsumerState<_FloatingTrack> {
  static final _subtitleWhitespace = RegExp(r'\s+');
  static const int _compactProgressSteps = 180;

  late final _progress = PlaybackPositionUiGate(
    session: widget.session,
    includeBufferedPosition: false,
    deferDuringInteraction: false,
  );
  late final _pastRestartThreshold = ValueNotifier<bool>(
    _progress.value.position.inSeconds > 3,
  );
  late final _elapsedSecond = ValueNotifier<int>(
    _progress.value.position.inSeconds,
  );
  late final _compactProgressStep = ValueNotifier<int>(
    _computeCompactProgressStep(),
  );
  late final _showCompactProgress = ValueNotifier<bool>(
    widget.motion.value < 1.0,
  );
  final _dragVolumePercent = ValueNotifier<int?>(null);
  bool _openingTrackSwitcher = false;

  int _computeCompactProgressStep() {
    final total = _progress.value.duration?.inMilliseconds ?? 0;
    if (total <= 0) return 0;
    final fraction = (_progress.value.position.inMilliseconds / total).clamp(
      0.0,
      1.0,
    );
    return (fraction * _compactProgressSteps).round();
  }

  String get _volumeCommitKey => 'floating_volume:${widget.session.id}';

  void _handleMotionChanged() {
    final showCompact = widget.motion.value < 1.0;
    if (_showCompactProgress.value != showCompact) {
      _showCompactProgress.value = showCompact;
    }
  }

  bool _sessionsOpen = false;
  List<SessionSwitcherNode>? _tracks;
  PlaybackSessionSnapshot? _trackSession;
  bool get _menuOpen => _sessionsOpen || _tracks != null;
  void _closeMenu() {
    if (!_menuOpen) return;
    setState(() {
      _sessionsOpen = false;
      _tracks = null;
      _trackSession = null;
    });
    widget.hold(_Hold.menu, false);
  }

  void _showSessions() {
    _volumeVisible(false);
    widget.hold(_Hold.menu, true);
    _hint.value = null;
    setState(() => _sessionsOpen = true);
  }

  @override
  void initState() {
    super.initState();
    _progress.addListener(_syncProgressDerivedState);
    widget.motion.addListener(_handleMotionChanged);
  }

  void _syncProgressDerivedState() {
    final past = _progress.value.position.inSeconds > 3;
    if (_pastRestartThreshold.value != past) {
      _pastRestartThreshold.value = past;
    }
    final nextElapsed = _progress.value.position.inSeconds;
    if (_elapsedSecond.value != nextElapsed) {
      _elapsedSecond.value = nextElapsed;
    }
    final nextStep = _computeCompactProgressStep();
    if (_compactProgressStep.value != nextStep) {
      _compactProgressStep.value = nextStep;
    }
  }

  Timer? _volumeDelay;
  Timer? _hintDelay;
  bool _volumeOpen = false;
  bool _adjusting = false;
  bool _overVolume = false;
  final _hint = ValueNotifier<int?>(null);

  void _volumeVisible(bool show) {
    _volumeDelay?.cancel();
    if (!show) _adjusting = false;
    if (!mounted || _volumeOpen == show) return;
    widget.hold(_Hold.volume, show);
    if (show) {
      _hintDelay?.cancel();
      _hint.value = null;
    }
    setState(() => _volumeOpen = show);
  }

  void _hoverVolume(bool inside) {
    _overVolume = inside;
    _volumeDelay?.cancel();
    if (_adjusting) return;
    _volumeDelay = Timer(
      Duration(milliseconds: inside ? 180 : 250),
      () => _volumeVisible(inside),
    );
  }

  void _setVolume(int percent, {bool showHint = true}) {
    final playback = ref.read(playbackFacadeProvider);
    unawaited(
      playback.setSessionVolume(
        widget.session.id,
        sessionVolumeGainFromDisplayValue(percent / 100),
      ),
    );
    if (!showHint || _volumeOpen) return;
    _hint.value = percent;
    _hintDelay?.cancel();
    _hintDelay = Timer(const Duration(seconds: 1), () => _hint.value = null);
  }

  void _scrollVolume(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        event.scrollDelta.dy == 0 ||
        _menuOpen ||
        _openingTrackSwitcher) {
      return;
    }
    final session = ref
        .read(playbackFacadeProvider)
        .sessionById(widget.session.id);
    if (session == null) return;
    final percent = (sessionVolumeDisplayValueFromGain(session.volume) * 100)
        .round();
    _setVolume(
      (percent + (event.scrollDelta.dy < 0 ? 5 : -5)).clamp(
        0,
        sessionVolumeDisplayMaximumPercent,
      ),
      showHint: !_volumeOpen,
    );
  }

  Future<void> _switchAudio(BuildContext anchor) async {
    if (_openingTrackSwitcher) return;
    _volumeVisible(false);
    setState(() => _openingTrackSwitcher = true);
    final hold = widget.hold;
    hold(_Hold.playlist, true);
    var holdForSnackBar = false;
    final paths = ref.read(audioPathCoordinatorProvider);
    final i18n = widget.i18n;
    void showFailure(String key) {
      if (!anchor.mounted) return;
      holdForSnackBar = true;
      showAppSnackBar(
        anchor,
        i18n.tr(key),
        onDismissed: (_) => hold(_Hold.playlist, false),
      );
    }

    try {
      final prepared = await paths.prepareSessionSwitcher(widget.session.id);
      if (!mounted || !anchor.mounted) return;
      if (prepared == null) {
        showFailure('no_audio_files');
        return;
      }

      final tracks = _trackNodes(prepared.tree.roots).toList(growable: false);
      if (tracks.isEmpty) return;
      _volumeVisible(false);
      widget.hold(_Hold.menu, true);
      _hint.value = null;
      setState(() {
        _tracks = tracks;
        _trackSession = prepared.session;
      });
    } catch (error, stackTrace) {
      AppLogService.error(
        'floating_session_switcher_failed',
        error: error,
        stackTrace: stackTrace,
      );
      showFailure('operation_failed_retry');
    } finally {
      if (mounted) setState(() => _openingTrackSwitcher = false);
      if (!holdForSnackBar) hold(_Hold.playlist, false);
    }
  }

  Future<void> _pickTrack(SessionSwitcherNode node) async {
    final session = _trackSession;
    if (session == null || node.track == null) return;
    _closeMenu();
    try {
      await ref
          .read(audioPathCoordinatorProvider)
          .switchSessionSwitcherTrack(
            session,
            path: node.track!.path,
            queueIndex: node.queueIndex,
          );
    } catch (error, stack) {
      AppLogService.error(
        'floating_session_switcher_failed',
        error: error,
        stackTrace: stack,
      );
      if (mounted) {
        showAppSnackBar(context, widget.i18n.tr('operation_failed_retry'));
      }
    }
  }

  @override
  void didUpdateWidget(covariant _FloatingTrack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.motion != widget.motion) {
      oldWidget.motion.removeListener(_handleMotionChanged);
      widget.motion.addListener(_handleMotionChanged);
      _handleMotionChanged();
    }
    if (_tracks != null &&
        (_trackSession?.queueVersion != widget.session.queueVersion ||
            _trackSession?.currentQueueIndex !=
                widget.session.currentQueueIndex)) {
      _closeMenu();
    }
    _progress.updateSession(widget.session);
    _syncProgressDerivedState();
  }

  @override
  void dispose() {
    _hintDelay?.cancel();
    _hint.dispose();
    _volumeDelay?.cancel();
    widget.motion.removeListener(_handleMotionChanged);
    final pendingDragPercent = _dragVolumePercent.value;
    if (pendingDragPercent != null) {
      UiInteractionCoordinator.instance.cancelThrottledCommit(_volumeCommitKey);
      unawaited(
        ref
            .read(playbackFacadeProvider)
            .setSessionVolume(
              widget.session.id,
              sessionVolumeGainFromDisplayValue(pendingDragPercent / 100),
            ),
      );
    }
    if (_volumeOpen) widget.hold(_Hold.volume, false);
    if (_menuOpen) widget.hold(_Hold.menu, false);
    widget.hold(_Hold.playlist, false);
    widget.hold(_Hold.focus, false);
    _progress
      ..removeListener(_syncProgressDerivedState)
      ..dispose();
    _pastRestartThreshold.dispose();
    _elapsedSecond.dispose();
    _compactProgressStep.dispose();
    _showCompactProgress.dispose();
    _dragVolumePercent.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final hasError = session.playbackError != null;
    final isLoading = session.isPlaybackLoading && !hasError;
    final volume = (sessionVolumeDisplayValueFromGain(session.volume) * 100)
        .round();
    final playLabel = i18n.tr(
      hasError
          ? 'retry_playback'
          : session.playbackRequested
          ? 'pause'
          : 'play',
    );
    Widget seekButton(String label, IconData icon, Duration offset) =>
        _FloatingControl(
          main: true,
          label: i18n.tr(label),
          icon: icon,
          onPressed: canSeek
              ? () =>
                    unawaited(playback.seekSessionByOffset(session.id, offset))
              : null,
        );
    final transport = Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: _pastRestartThreshold,
          builder: (context, pastRestartThreshold, _) => _FloatingControl(
            main: true,
            label: i18n.tr('previous_track'),
            icon: Icons.skip_previous_rounded,
            onPressed:
                playback.hasSessionAdjacentTrack(session.id, forward: false) ||
                    (!session.isPlaybackQueue && pastRestartThreshold)
                ? () => unawaited(playback.seekSessionToPrev(session.id))
                : null,
          ),
        ),
        seekButton(
          'rewind_5s',
          Icons.replay_5_rounded,
          const Duration(seconds: -5),
        ),
        DecoratedBox(
          decoration: sessionDetailPlayButtonDecoration(
            context,
            colors.primary,
            enabled: hasCurrentTrack,
            compactShadow: true,
            buttonSize: 46,
          ),
          child: SizedBox.square(
            dimension: 46,
            child: Tooltip(
              message: playLabel,
              preferBelow: false,
              verticalOffset: 16,
              margin: EdgeInsets.zero,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: IconButton.filled(
                padding: EdgeInsets.zero,
                style: appTransportIconButtonStyle(
                  playbackIconColors(
                    backgroundColor: colors.primary,
                    foregroundColor: colors.onPrimary,
                    disabledBackgroundColor: colors.surfaceContainerHighest,
                    disabledForegroundColor: colors.onSurface.withValues(
                      alpha: 0.38,
                    ),
                  ).copyWith(
                    shape: WidgetStatePropertyAll(
                      AppDesignTokens.of(context).iconButtonShapeFor(46),
                    ),
                  ),
                ),
                icon: AppPlaybackIconTransition(
                  child: isLoading
                      ? SizedBox(
                          key: const ValueKey('loading'),
                          width: 18,
                          height: 18,
                          child: RepaintBoundary(
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: hasCurrentTrack
                                  ? colors.onPrimary
                                  : colors.onSurface.withValues(alpha: 0.38),
                            ),
                          ),
                        )
                      : Icon(
                          hasError
                              ? Icons.refresh_rounded
                              : session.playbackRequested
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          key: hasError
                              ? const ValueKey('retry')
                              : ValueKey(session.playbackRequested),
                          size: 24,
                          semanticLabel: playLabel,
                        ),
                ),
                onPressed: hasCurrentTrack
                    ? () =>
                          unawaited(playback.toggleSessionPlayPause(session.id))
                    : null,
              ),
            ),
          ),
        ),
        seekButton(
          'forward_5s',
          Icons.forward_5_rounded,
          const Duration(seconds: 5),
        ),
        _FloatingControl(
          main: true,
          label: i18n.tr('next_track'),
          icon: Icons.skip_next_rounded,
          onPressed: playback.hasSessionAdjacentTrack(session.id, forward: true)
              ? () => unawaited(playback.seekSessionToNext(session.id))
              : null,
        ),
      ],
    );
    final hold = widget.hold;

    Widget toolButton(Icon icon, String label, VoidCallback? onPressed) =>
        TextButton.icon(
          style: _toolStyle(colors),
          onPressed: _openingTrackSwitcher ? null : onPressed,
          icon: icon,
          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        );

    Widget subtitleButton(BuildContext context, Widget? child) {
      final trackPath = session.currentTrackPath;
      final available =
          trackPath.isNotEmpty &&
          widget.subtitles.overlaySubtitleAvailability(trackPath).available ==
              true;
      final expanded = available && widget.showSubtitles;
      return _FloatingControl(
        label: i18n.tr(
          !available
              ? 'no_subtitle_for_track'
              : expanded
              ? 'floating_subtitles_collapse'
              : 'floating_subtitles_expand',
        ),
        icon: expanded ? Icons.subtitles_rounded : Icons.subtitles_off_rounded,
        active: expanded,
        onPressed: available ? widget.onToggleSubtitles : null,
      );
    }

    final controls = Padding(
      key: const ValueKey('transport'),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        0,
        AppSpacing.sm,
        AppSpacing.tight,
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          SessionProgressBar(
            session: session,
            playback: playback,
            inlineTimecodes: true,
            floating: true,
            compactSeekTarget: true,
            onSeekStart: () => hold(_Hold.seek, true),
            onSeekCancel: () => hold(_Hold.seek, false),
            onManualSeek: (_) => hold(_Hold.seek, false),
          ),

          transport,
          SizedBox(
            height: 32,
            child: _volumeOpen
                ? _volumeBar(volume, colors)
                : Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: toolButton(
                                const Icon(Icons.queue_music_rounded, size: 17),
                                i18n.tr('floating_tracks'),
                                canSwitch
                                    ? () => unawaited(_switchAudio(context))
                                    : null,
                              ),
                            ),
                            if (widget.sessions.length > 1)
                              Flexible(
                                child: Tooltip(
                                  message: i18n.tr(
                                    'floating_playback_sessions',
                                  ),
                                  child: toolButton(
                                    const Icon(Icons.layers_rounded, size: 16),
                                    i18n.tr('floating_playback_session_count', {
                                      'count': widget.sessions.length,
                                    }),
                                    _showSessions,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      MouseRegion(
                        onEnter: (_) => _hoverVolume(true),
                        onExit: (_) => _hoverVolume(false),
                        child: _FloatingControl(
                          label: i18n.tr('volume'),
                          icon: sessionVolumeIcon(session.volume),
                          onPressed: () => _volumeVisible(true),
                        ),
                      ),
                      ListenableBuilder(
                        listenable: widget.subtitles,
                        builder: subtitleButton,
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => widget.hold(_Hold.focus, false),
      onPointerSignal: _scrollVolume,
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (focused) {
          if (!focused) widget.hold(_Hold.focus, false);
        },
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          if (event.logicalKey == LogicalKeyboardKey.tab) {
            widget.hold(_Hold.focus, true);
          } else if (event.logicalKey == LogicalKeyboardKey.escape) {
            widget.hold(_Hold.focus, false);
          }

          if (event.logicalKey == LogicalKeyboardKey.escape && _menuOpen) {
            _closeMenu();
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.escape && _volumeOpen) {
            _volumeVisible(false);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Stack(
          children: [
            Positioned.fill(
              child: Column(
                children: [
                  _header(colors),
                  Expanded(
                    child: AnimatedBuilder(
                      animation: widget.motion,
                      child: AnimatedSwitcher(
                        duration: MediaQuery.disableAnimationsOf(context)
                            ? Duration.zero
                            : const Duration(milliseconds: 180),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (child, animation) =>
                            SlideTransition(
                              position: Tween(
                                begin: Offset(
                                  child is _FloatingMenu ? .065 : -.065,
                                  0,
                                ),
                                end: Offset.zero,
                              ).animate(animation),
                              child: AppFadeTransition(
                                opacity: animation,
                                child: child,
                              ),
                            ),
                        layoutBuilder: (current, previous) => Stack(
                          fit: StackFit.expand,
                          children: [
                            for (final old in previous)
                              ExcludeFocus(child: IgnorePointer(child: old)),
                            ?current,
                          ],
                        ),
                        child: _menuOpen ? _menu() : controls,
                      ),
                      builder: (context, child) {
                        final collapsed = widget.motion.value == 0;
                        return TickerMode(
                          enabled: !collapsed,
                          child: Offstage(
                            offstage: collapsed,
                            child: ExcludeFocus(
                              excluding: collapsed,
                              child: ExcludeSemantics(
                                excluding: collapsed,
                                child: IgnorePointer(
                                  ignoring: widget.motion.value < .95,
                                  child: AppFadeTransition(
                                    opacity: widget.motion,
                                    child: child,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              top: 10,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Center(
                  child: ValueListenableBuilder<int?>(
                    valueListenable: _hint,
                    builder: (context, percent, _) {
                      if (percent == null) return const SizedBox.shrink();
                      return DecoratedBox(
                        decoration: BoxDecoration(
                          color: tokens.pureBlack && isDark
                              ? colors.surface
                              : appFloatingSurfaceColor(colors),
                          borderRadius: BorderRadius.circular(
                            tokens.radiusCapsule,
                          ),
                          border: Border.all(
                            color: appOverlayBorderColor(
                              colors,
                              tokens,
                              elevated: true,
                            ),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: colors.shadow.withValues(
                                alpha: isDark ? 0.32 : 0.14,
                              ),
                              blurRadius: 12,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: AppSpacing.tight,
                          ),
                          child: Text(
                            "${i18n.tr('volume')} $percent%",
                            style: _floatingTitleStyle(theme).copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  ButtonStyle _toolStyle(ColorScheme colors) => appCompactTextButtonStyle(
    minHeight: 32,
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.xs,
      vertical: AppSpacing.tight,
    ),
    foregroundColor: colors.onSurfaceVariant,
    textStyle: const TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      leadingDistribution: TextLeadingDistribution.even,
    ),
  );

  Widget _volumeBar(int volume, ColorScheme colors) {
    final playback = ref.read(playbackFacadeProvider);
    final session = widget.session;
    final i18n = widget.i18n;
    return MouseRegion(
      onEnter: (_) => _hoverVolume(true),
      onExit: (_) => _hoverVolume(false),
      child: TapRegion(
        onTapOutside: (_) => _volumeVisible(false),
        child: Focus(
          autofocus: true,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: .08),
              borderRadius: BorderRadius.circular(
                AppDesignTokens.of(context).radiusSection,
              ),
            ),
            child: ValueListenableBuilder<int?>(
              valueListenable: _dragVolumePercent,
              builder: (context, dragPercent, _) {
                final displayPercent = dragPercent ?? volume;
                final displayGain = dragPercent == null
                    ? session.volume
                    : sessionVolumeGainFromDisplayValue(dragPercent / 100);
                return Row(
                  children: [
                    _FloatingControl(
                      label: i18n.tr(displayPercent == 0 ? 'unmute' : 'mute'),
                      icon: sessionVolumeIcon(displayGain),
                      onPressed: () {
                        UiInteractionCoordinator.instance.cancelThrottledCommit(
                          _volumeCommitKey,
                        );
                        _dragVolumePercent.value = null;
                        unawaited(playback.toggleSessionMute(session.id));
                      },
                    ),
                    Expanded(
                      child: SliderTheme(
                        data: appPrecisionSliderTheme(context),
                        child: Slider(
                          value: displayPercent.toDouble(),
                          max: sessionVolumeDisplayMaximumPercent.toDouble(),
                          onChangeStart: (_) {
                            _adjusting = true;
                            _volumeDelay?.cancel();
                            _dragVolumePercent.value = displayPercent;
                          },
                          onChanged: (v) {
                            final nextPercent = v.round();
                            if (_dragVolumePercent.value == nextPercent) return;
                            _dragVolumePercent.value = nextPercent;
                            final gain = sessionVolumeGainFromDisplayValue(
                              nextPercent / 100,
                            );
                            UiInteractionCoordinator.instance
                                .scheduleThrottledCommit(
                                  key: _volumeCommitKey,
                                  interval: const Duration(milliseconds: 48),
                                  commit: () => unawaited(
                                    playback.setSessionVolume(
                                      session.id,
                                      gain,
                                      persist: false,
                                      notify: false,
                                    ),
                                  ),
                                );
                          },
                          onChangeEnd: (v) {
                            _adjusting = false;
                            UiInteractionCoordinator.instance
                                .cancelThrottledCommit(_volumeCommitKey);
                            final finalPercent = v.round();
                            _dragVolumePercent.value = null;
                            unawaited(
                              playback.setSessionVolume(
                                session.id,
                                sessionVolumeGainFromDisplayValue(
                                  finalPercent / 100,
                                ),
                              ),
                            );
                            if (!_overVolume) _hoverVolume(false);
                          },
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: SizedBox(
                        width: 40,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Text(
                            '$displayPercent%',
                            maxLines: 1,
                            textAlign: TextAlign.right,
                            style: _floatingTimeStyle(
                              Theme.of(context),
                            ).copyWith(color: colors.onSurfaceVariant),
                          ),
                        ),
                      ),
                    ),
                    _FloatingControl(
                      label: i18n.tr('back'),
                      icon: Icons.keyboard_arrow_down_rounded,
                      onPressed: () => _volumeVisible(false),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(ColorScheme colors) {
    final isDark = colors.brightness == Brightness.dark;
    final info = IgnorePointer(
      child: Row(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              widget.cover,
              Positioned.fill(
                left: -4,
                right: -4,
                top: -4,
                bottom: -4,
                child: ValueListenableBuilder<bool>(
                  valueListenable: _showCompactProgress,
                  builder: (context, visible, _) {
                    if (!visible) return const SizedBox.shrink();
                    return FadeTransition(
                      opacity: widget.reverseMotion,
                      child: RepaintBoundary(
                        child: ValueListenableBuilder<int>(
                          valueListenable: _compactProgressStep,
                          builder: (context, step, _) =>
                              CircularProgressIndicator(
                                padding: EdgeInsets.zero,
                                strokeWidth: 2.5,
                                strokeCap: StrokeCap.round,
                                value: step / _compactProgressSteps,
                                color: colors.primary,
                                backgroundColor: colors.onSurface.withValues(
                                  alpha: isDark ? 0.14 : 0.12,
                                ),
                              ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MarqueeText(
                  text: widget.title,
                  style: _floatingTitleStyle(Theme.of(context), compact: true),
                  edgePadding: 0,
                ),
                _subtitle(),
              ],
            ),
          ),
        ],
      ),
    );
    return SizedBox(
      height: 56,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Expanded(
              child: _menuOpen
                  ? GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _closeMenu,
                      child: info,
                    )
                  : info,
            ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: 64,
                minHeight: 34,
                maxHeight: 34,
              ),
              child: _FloatingMotionCrossfade(
                motion: widget.motion,
                reverseMotion: widget.reverseMotion,
                compact: IgnorePointer(
                  child: Align(
                    alignment: Alignment.centerRight,
                    widthFactor: 1,
                    child: ValueListenableBuilder<int>(
                      valueListenable: _elapsedSecond,
                      builder: (context, seconds, _) => FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: Text(
                          formatDurationCompact(Duration(seconds: seconds)),
                          style: _floatingTimeStyle(Theme.of(context)),
                        ),
                      ),
                    ),
                  ),
                ),
                expanded: widget.windowActions,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _menu() {
    final paths = ref.read(audioPathCoordinatorProvider);
    final i18n = widget.i18n;
    final sessions = widget.sessions;
    final tracks = _tracks;
    final selected =
        tracks?.indexWhere((node) => node.selected) ??
        sessions.indexWhere((entry) => entry.id == widget.session.id);
    final count = tracks?.length ?? sessions.length;
    return _FloatingMenu(
      title: i18n.tr(
        tracks == null ? 'floating_playback_sessions' : 'switch_audio',
      ),
      countLabel: i18n.tr(
        tracks == null
            ? 'floating_playback_session_count'
            : 'floating_track_count',
        {'count': count},
      ),
      backLabel: i18n.tr('back'),
      count: count,
      selected: selected,
      close: _closeMenu,
      onPick: (index) {
        if (tracks != null) {
          unawaited(_pickTrack(tracks[index]));
        } else {
          final id = sessions[index].id;
          _closeMenu();
          widget.selectSession(id);
        }
      },
      row: (index) {
        if (tracks != null) {
          final node = tracks[index];
          final duration = node.track!.duration;
          return (
            label: node.title,
            playing: node.selected && widget.session.playbackRequested,
            number: (index + 1).toString().padLeft(2, '0'),
            duration: duration > Duration.zero
                ? formatDurationCompact(duration)
                : '',
          );
        }
        final option = sessions[index];
        final path = option.currentTrackPath;
        final track = path.isEmpty
            ? null
            : paths.sessionTrackForPath(option.id, path);
        final groupTitle =
            track?.groupKey == LibraryOrganizer.singleFilesGroupKey
            ? ''
            : track?.groupTitle.trim() ?? '';
        final queueName = option.queueName?.trim() ?? '';
        final fallbackTitle = groupTitle.isNotEmpty
            ? groupTitle
            : queueName.isNotEmpty
            ? queueName
            : i18n.tr('my_untitled_work');

        return (
          label: track == null
              ? fallbackTitle
              : paths.workTitleForTrack(track, fallbackTitle: fallbackTitle),
          playing: widget.playingIds.contains(option.id),
          number: '',
          duration: '',
        );
      },
    );
  }

  Widget _subtitle() {
    return PlaybackSubtitleCueBuilder(
      session: widget.session,
      positionGate: _progress,
      builder: (context, text) {
        final line = widget.showSubtitles
            ? text?.replaceAll(_subtitleWhitespace, ' ').trim() ?? ''
            : '';
        return AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 180),
          switchInCurve: kAppSpringCurve,
          switchOutCurve: kAppSpringCurve,
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.centerLeft,
            children: [...previous, ?current],
          ),
          child: line.isEmpty
              ? const SizedBox.shrink()
              : Padding(
                  key: ValueKey(line),
                  padding: const EdgeInsets.only(top: AppSpacing.micro),
                  child: MarqueeText(
                    text: line,
                    edgePadding: 0,
                    style: _floatingSubtitleStyle(Theme.of(context)),
                  ),
                ),
        );
      },
    );
  }
}

class _FloatingMotionCrossfade extends StatefulWidget {
  const _FloatingMotionCrossfade({
    required this.motion,
    this.reverseMotion,
    required this.compact,
    required this.expanded,
  });

  final Animation<double> motion;
  final Animation<double>? reverseMotion;
  final Widget compact;
  final Widget expanded;

  @override
  State<_FloatingMotionCrossfade> createState() =>
      _FloatingMotionCrossfadeState();
}

class _FloatingMotionCrossfadeState extends State<_FloatingMotionCrossfade> {
  late Animation<double> _reverseMotion;
  bool _showCompact = true;
  bool _showExpanded = false;
  bool _expandedInteractive = false;

  @override
  void initState() {
    super.initState();
    _reverseMotion = widget.reverseMotion ?? ReverseAnimation(widget.motion);
    _syncState(notify: false);
    widget.motion.addListener(_handleMotion);
  }

  @override
  void didUpdateWidget(covariant _FloatingMotionCrossfade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.motion != widget.motion ||
        oldWidget.reverseMotion != widget.reverseMotion) {
      oldWidget.motion.removeListener(_handleMotion);
      _reverseMotion = widget.reverseMotion ?? ReverseAnimation(widget.motion);
      widget.motion.addListener(_handleMotion);
      _syncState(notify: false);
    }
  }

  @override
  void dispose() {
    widget.motion.removeListener(_handleMotion);
    super.dispose();
  }

  void _handleMotion() => _syncState(notify: true);

  void _syncState({required bool notify}) {
    final t = widget.motion.value;
    final nextCompact = t < 1.0;
    final nextExpanded = t > 0.0;
    final nextInteractive = t >= 0.95;
    if (nextCompact == _showCompact &&
        nextExpanded == _showExpanded &&
        nextInteractive == _expandedInteractive) {
      return;
    }
    void apply() {
      _showCompact = nextCompact;
      _showExpanded = nextExpanded;
      _expandedInteractive = nextInteractive;
    }

    if (notify && mounted) {
      setState(apply);
    } else {
      apply();
    }
  }

  @override
  Widget build(BuildContext context) {
    final expandedLayer = IgnorePointer(
      ignoring: !_expandedInteractive,
      child: FadeTransition(opacity: widget.motion, child: widget.expanded),
    );
    return Stack(
      fit: StackFit.passthrough,
      alignment: Alignment.centerRight,
      children: [
        if (_showCompact)
          FadeTransition(opacity: _reverseMotion, child: widget.compact),
        if (_showExpanded) expandedLayer,
      ],
    );
  }
}

class _FloatingControl extends StatelessWidget {
  const _FloatingControl({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.main = false,
    this.active = false,
  });
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool main;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground = active
        ? colors.primary
        : sessionDetailForeground(
            colors,
            main
                ? SessionDetailForegroundLevel.strong
                : SessionDetailForegroundLevel.medium,
          );
    final baseStyle =
        playbackIconColors(
          foregroundColor: foreground,
          disabledForegroundColor: colors.onSurface.withValues(alpha: 0.38),
        ).copyWith(
          animationDuration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 120),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        );
    return SizedBox.square(
      dimension: main ? 36 : 30,
      child: Tooltip(
        message: label,
        preferBelow: false,
        verticalOffset: main ? 16 : 14,
        margin: EdgeInsets.zero,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: IconButton(
          padding: EdgeInsets.zero,
          style: main
              ? appTransportIconButtonStyle(baseStyle)
              : appIconButtonStyle(baseStyle),
          icon: Icon(icon, size: main ? 20 : 17, semanticLabel: label),
          onPressed: onPressed,
        ),
      ),
    );
  }
}
