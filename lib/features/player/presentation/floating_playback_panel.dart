import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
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
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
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

TextStyle _floatingTitleStyle(ColorScheme colors, {bool compact = false}) =>
    TextStyle(
      fontSize: compact ? 13 : 12.5,
      fontWeight: FontWeight.w600,
      height: compact ? 1.2 : null,
      color: sessionDetailForeground(
        colors,
        SessionDetailForegroundLevel.strong,
      ),
    );

TextStyle _floatingSubtitleStyle(ColorScheme colors, {bool compact = false}) =>
    TextStyle(
      fontSize: compact ? 11.5 : 12,
      fontWeight: FontWeight.w500,
      height: compact ? 1.2 : null,
      color: colors.onSurfaceVariant,
    );

TextStyle _floatingTimeStyle(ColorScheme colors) => TextStyle(
  fontSize: 11,
  fontWeight: FontWeight.w500,
  color: sessionDetailForeground(
    colors,
    SessionDetailForegroundLevel.muted,
    darkFallback: colors.onSurfaceVariant.withValues(alpha: 0.86),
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
  int? _menuHeight;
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
        : Duration(milliseconds: expand ? 220 : 200);
    if (expand) {
      _motion.animateTo(1, duration: duration, curve: kAppSpringCurve);
    } else {
      _motion.animateBack(0, duration: duration, curve: kAppSpringCurve);
    }
  }

  int _targetHeight() {
    if (!_hasSession) return FloatingPlayerGeometry.collapsedHeight;
    final base =
        FloatingPlayerGeometry.collapsedHeight +
        (FloatingPlayerGeometry.travel * _motion.value).round();
    final menuHeight = _menuHeight;
    return menuHeight == null ? base : math.max(base, menuHeight);
  }

  Future<T?> _openMenuWithHeight<T>(
    int entryCount,
    Future<T?> Function() openMenu,
  ) async {
    final previousMenuHeight = _menuHeight;
    _menuHeight = (entryCount * 30 + 96).clamp(240, 300);
    await _resize();
    try {
      return await openMenu();
    } finally {
      _menuHeight = previousMenuHeight;
      if (mounted) unawaited(_resize());
    }
  }

  // At most one native resize is in flight, and intermediate animation steps
  // are quantized to reduce Win32 SetWindowPos/SetWindowRgn churn while
  // always landing on the exact collapsed, expanded, or menu target height.
  Future<void> _resize() async {
    final target = _targetHeight();
    final isEndpoint =
        target == FloatingPlayerGeometry.collapsedHeight ||
        target == FloatingPlayerGeometry.expandedHeight ||
        target == _menuHeight ||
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
    const coverSize = 36.0;
    final cover = SizedBox.square(
      dimension: coverSize,
      child: ClipOval(
        child: AsyncLocalCoverImage(
          future: coverPathFuture,
          requestKey: requestKey,
          initialPath: initialPath,
          onImageError: onImageError,
          cacheWidth: (coverSize * MediaQuery.devicePixelRatioOf(context))
              .ceil(),
          browseThumbnail: true,
          deferLoadDuringInteraction: true,
          fit: BoxFit.cover,
        ),
      ),
    );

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
          final titleStyle = _floatingTitleStyle(colors);
          final surfaceColor = tokens.pureBlack && isDark
              ? colors.surface
              : appFloatingSurfaceColor(colors);
          final picker = Builder(
            builder: (anchor) {
              final anchorColors = Theme.of(anchor).colorScheme;
              return Semantics(
                label: i18n.tr('floating_playback_sessions'),
                child: TextButton(
                  onPressed: () async {
                    _hold(_Hold.menu, true);
                    try {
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
                                      color: anchorColors.primary,
                                    )
                                  : null,
                            );
                          })
                          .toList(growable: false);
                      final picked = await _openMenuWithHeight(
                        entries.length,
                        () => _showFloatingMenu(anchor, entries),
                      );
                      if (picked != null && mounted) {
                        setState(() => _selectedSessionId = picked);
                      }
                    } finally {
                      _hold(_Hold.menu, false);
                    }
                  },
                  style: appTextButtonStyle(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: const Size(0, 30),
                      foregroundColor: anchorColors.onSurfaceVariant,
                      textStyle: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.layers_outlined, size: 15),
                        const SizedBox(width: 4),
                        Text(
                          i18n.tr('floating_playback_session_count', {
                            'count': sessions.length,
                          }),
                        ),
                        const Icon(Icons.keyboard_arrow_down_rounded, size: 15),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
          final header = Row(
            children: [
              if (sessions.length > 1)
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 60, maxWidth: 100),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    widthFactor: 1,
                    child: picker,
                  ),
                )
              else
                widget.dragArea(const SizedBox(width: 60, height: 30)),
              Expanded(
                child: widget.dragArea(
                  SizedBox(
                    height: 30,
                    child: Center(
                      child: IgnorePointer(
                        child: MarqueeText(
                          text: title,
                          style: titleStyle,
                          edgePadding: 4,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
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
                  child: ListenableBuilder(
                    listenable: subtitles,
                    builder: (context, _) {
                      final available =
                          trackPath.isNotEmpty &&
                          subtitles
                                  .overlaySubtitleAvailability(trackPath)
                                  .available ==
                              true;
                      if (session == null) {
                        return Align(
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
                                  horizontal: 10,
                                ),
                                child: Center(child: header),
                              ),
                            ),
                          ),
                        );
                      }
                      return _FloatingTrack(
                        key: ValueKey((session.id, trackPath)),
                        session: session,
                        title: title,
                        cover: cover,
                        i18n: i18n,
                        motion: _motion,
                        header: header,
                        hold: _hold,
                        openMenuWithHeight: _openMenuWithHeight,
                        subtitlesExpanded: available && _showSubtitles,
                        onToggleSubtitles: available
                            ? () => setState(
                                () => _showSubtitles = !_showSubtitles,
                              )
                            : null,
                      );
                    },
                  ),
                ),
              ],
            ),
          );
          final glowAlpha = tokens.pureBlack && isDark
              ? 0.14
              : isDark
              ? 0.24
              : 0.30;
          final showArtworkGlow = session != null && trackPath.isNotEmpty;
          final mediaQuery = MediaQuery.of(context);
          final clampedTextScaler = mediaQuery.textScaler.clamp(
            minScaleFactor: 0.85,
            maxScaleFactor: 1.15,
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
                              shaderCallback: (rect) => RadialGradient(
                                center: const Alignment(-.8, -.4),
                                radius: 1.8,
                                colors: [
                                  Colors.white.withValues(alpha: glowAlpha),
                                  Colors.transparent,
                                ],
                              ).createShader(rect),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [artwork],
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
                            position: DecorationPosition.foreground,
                            decoration: BoxDecoration(
                              borderRadius: radius,
                              border: Border.all(
                                color: appOverlayBorderColor(
                                  colors,
                                  tokens,
                                  elevated: true,
                                ),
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
    required this.hold,
    required this.openMenuWithHeight,
    required this.header,
    required this.cover,
    required this.i18n,
    required this.subtitlesExpanded,
    required this.onToggleSubtitles,
  });

  final PlaybackSessionSnapshot session;
  final String title;
  final Animation<double> motion;
  final void Function(_Hold, bool) hold;
  final Future<T?> Function<T>(int entryCount, Future<T?> Function() openMenu)
  openMenuWithHeight;
  final Widget header;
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
  late final _pastRestartThreshold = ValueNotifier<bool>(
    _progress.value.position.inSeconds > 3,
  );
  bool _openingTrackSwitcher = false;

  @override
  void initState() {
    super.initState();
    _progress.addListener(_syncRestartThreshold);
  }

  void _syncRestartThreshold() {
    final past = _progress.value.position.inSeconds > 3;
    if (_pastRestartThreshold.value != past) {
      _pastRestartThreshold.value = past;
    }
  }

  Timer? _volumeDelay;
  Timer? _hintDelay;
  bool _volumeOpen = false;
  bool _adjusting = false;
  bool _overVolume = false;
  int? _hint;

  void _volumeVisible(bool show) {
    _volumeDelay?.cancel();
    if (!show) _adjusting = false;
    if (!mounted || _volumeOpen == show) return;
    widget.hold(_Hold.volume, show);
    if (show) _hintDelay?.cancel();
    setState(() {
      _volumeOpen = show;
      if (show) _hint = null;
    });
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
    setState(() => _hint = percent);
    _hintDelay?.cancel();
    _hintDelay = Timer(
      const Duration(seconds: 1),
      () => setState(() => _hint = null),
    );
  }

  void _scrollVolume(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        event.scrollDelta.dy == 0 ||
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
    _openingTrackSwitcher = true;
    final hold = widget.hold;
    hold(_Hold.playlist, true);
    var holdForSnackBar = false;
    final paths = ref.read(audioPathCoordinatorProvider);
    final i18n = widget.i18n;
    try {
      final prepared = await paths.prepareSessionSwitcher(widget.session.id);
      if (!mounted || !anchor.mounted) return;
      if (prepared == null) {
        holdForSnackBar = true;
        showAppSnackBar(
          anchor,
          i18n.tr('no_audio_files'),
          onDismissed: (_) => hold(_Hold.playlist, false),
        );
        return;
      }
      final colors = Theme.of(anchor).colorScheme;
      final entries = [
        for (final node in _trackNodes(prepared.tree.roots))
          UnifiedMenuEntry.action(
            value: node,
            label: node.title,
            selected: node.selected,
            iconWidget: node.selected
                ? Icon(Icons.check_rounded, color: colors.primary)
                : null,
          ),
      ];
      final picked = await widget.openMenuWithHeight(
        entries.length,
        () => _showFloatingMenu(anchor, entries),
      );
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
        holdForSnackBar = true;
        showAppSnackBar(
          anchor,
          i18n.tr('operation_failed_retry'),
          onDismissed: (_) => hold(_Hold.playlist, false),
        );
      }
    } finally {
      _openingTrackSwitcher = false;
      if (!holdForSnackBar) hold(_Hold.playlist, false);
    }
  }

  @override
  void didUpdateWidget(covariant _FloatingTrack oldWidget) {
    super.didUpdateWidget(oldWidget);
    _progress.updateSession(widget.session);
    _syncRestartThreshold();
  }

  @override
  void dispose() {
    _hintDelay?.cancel();
    _volumeDelay?.cancel();
    if (_volumeOpen) widget.hold(_Hold.volume, false);
    widget.hold(_Hold.playlist, false);
    widget.hold(_Hold.focus, false);
    _progress
      ..removeListener(_syncRestartThreshold)
      ..dispose();
    _pastRestartThreshold.dispose();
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
    final transport = Row(
      mainAxisSize: MainAxisSize.min,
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
        _FloatingControl(
          main: true,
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
        DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: hasCurrentTrack
                ? [
                    BoxShadow(
                      color: colors.primary.withValues(
                        alpha: isDark ? 0.26 : 0.18,
                      ),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: SizedBox.square(
            dimension: 42,
            child: Tooltip(
              message: playLabel,
              preferBelow: false,
              verticalOffset: 16,
              margin: EdgeInsets.zero,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: IconButton.filled(
                padding: EdgeInsets.zero,
                style: appSurfaceButtonStyle(
                colorScheme: colors,
                platform: theme.platform,
                defaultBackgroundColor: colors.primary,
                style: IconButton.styleFrom(
                  backgroundColor: colors.primary,
                  foregroundColor: colors.onPrimary,
                  disabledBackgroundColor: colors.surfaceContainerHighest,
                  disabledForegroundColor: colors.onSurface.withValues(
                    alpha: 0.38,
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
                    ? () => unawaited(playback.toggleSessionPlayPause(session.id))
                    : null,
              ),
            ),
          ),
        ),
        _FloatingControl(
          main: true,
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
    final expanded = Padding(
      padding: const EdgeInsets.fromLTRB(10, 5, 10, 5),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          SizedBox(height: 30, child: widget.header),
          transport,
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
          Row(
            children: [
              SizedBox(
                width: 60,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Builder(
                    builder: (anchor) => _FloatingControl(
                      label: i18n.tr('switch_audio'),
                      icon: Icons.queue_music_rounded,
                      onPressed: canSwitch
                          ? () => unawaited(_switchAudio(anchor))
                          : null,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: IgnorePointer(child: Center(child: _subtitle())),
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
              _FloatingControl(
                label: i18n.tr(
                  widget.onToggleSubtitles == null
                      ? 'no_subtitle_for_track'
                      : widget.subtitlesExpanded
                      ? 'floating_subtitles_collapse'
                      : 'floating_subtitles_expand',
                ),
                icon: widget.subtitlesExpanded
                    ? Icons.subtitles_rounded
                    : Icons.subtitles_outlined,
                active: widget.subtitlesExpanded,
                onPressed: widget.onToggleSubtitles,
              ),
            ],
          ),
        ],
      ),
    );
    final compact = _compact(colors);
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
          if (event.logicalKey == LogicalKeyboardKey.tab) {
            widget.hold(_Hold.focus, true);
          } else if (event.logicalKey == LogicalKeyboardKey.escape) {
            widget.hold(_Hold.focus, false);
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
              child: _FloatingMotionCrossfade(
                motion: widget.motion,
                compact: compact,
                expanded: expanded,
                expandFill: true,
              ),
            ),
            if (_volumeOpen)
              Positioned(
                right: 12,
                bottom: 35,
                child: TapRegion(
                  onTapOutside: (_) => _volumeVisible(false),
                  child: MouseRegion(
                    onEnter: (_) => _hoverVolume(true),
                    onExit: (_) => _hoverVolume(false),
                    child: Focus(
                      autofocus: true,
                      child: Material(
                        color: appFloatingSurfaceColor(colors),
                        elevation: 6,
                        shadowColor: colors.shadow.withValues(
                          alpha: isDark ? 0.36 : 0.16,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            tokens.radiusSection,
                          ),
                          side: BorderSide(
                            color: appOverlayBorderColor(
                              colors,
                              tokens,
                              elevated: true,
                            ),
                          ),
                        ),
                        child: SizedBox(
                          width: 190,
                          height: 34,
                          child: Row(
                            children: [
                              _FloatingControl(
                                label: i18n.tr(volume == 0 ? 'unmute' : 'mute'),
                                icon: sessionVolumeIcon(session.volume),
                                onPressed: () => unawaited(
                                  playback.toggleSessionMute(session.id),
                                ),
                              ),
                              Expanded(
                                child: SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    trackHeight: 3,
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 5,
                                    ),
                                    overlayShape: const RoundSliderOverlayShape(
                                      overlayRadius: 10,
                                    ),
                                  ),
                                  child: Slider(
                                    value: volume.toDouble(),
                                    max: sessionVolumeDisplayMaximumPercent
                                        .toDouble(),
                                    onChangeStart: (_) {
                                      _adjusting = true;
                                      _volumeDelay?.cancel();
                                    },
                                    onChanged: (v) =>
                                        _setVolume(v.round(), showHint: false),
                                    onChangeEnd: (_) {
                                      _adjusting = false;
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
                                      '$volume%',
                                      maxLines: 1,
                                      textAlign: TextAlign.right,
                                      style: _floatingTimeStyle(
                                        colors,
                                      ).copyWith(color: colors.onSurfaceVariant),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (_hint != null)
              Positioned(
                top: 10,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: appFloatingSurfaceColor(colors),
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
                          vertical: 6,
                        ),
                        child: Text(
                          "${i18n.tr('volume')} $_hint%",
                          style: _floatingTitleStyle(colors),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _compact(ColorScheme colors) {
    final isDark = colors.brightness == Brightness.dark;
    return SizedBox(
      height: FloatingPlayerGeometry.collapsedHeight.toDouble(),
      child: IgnorePointer(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  widget.cover,
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        MarqueeText(
                          text: widget.title,
                          style: _floatingTitleStyle(colors, compact: true),
                          edgePadding: 0,
                        ),
                        _subtitle(compact: true),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  ListenableBuilder(
                    listenable: _progress,
                    builder: (context, _) {
                      final elapsed = _progress.value.position;
                      final duration = _progress.value.duration ?? Duration.zero;
                      return SizedBox(
                        width: duration.inHours > 0 || elapsed.inHours > 0
                            ? 54
                            : 34,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Text(
                            formatDurationCompact(elapsed),
                            style: _floatingTimeStyle(colors),
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
            Positioned(
              left: 28,
              right: 28,
              bottom: 3,
              child: ListenableBuilder(
                listenable: _progress,
                builder: (context, _) {
                  final total = _progress.value.duration?.inMilliseconds ?? 0;
                  return LinearProgressIndicator(
                    minHeight: 2,
                    borderRadius: BorderRadius.circular(999),
                    value: total <= 0
                        ? 0
                        : (_progress.value.position.inMilliseconds / total)
                              .clamp(0, 1),
                    color: colors.primary,
                    backgroundColor: colors.onSurface.withValues(
                      alpha: isDark ? 0.14 : 0.12,
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _subtitle({bool compact = false}) {
    return PlaybackSubtitleCueBuilder(
      session: widget.session,
      positionGate: _progress,
      builder: (context, text) {
        final colors = Theme.of(context).colorScheme;
        final line = widget.subtitlesExpanded
            ? text?.replaceAll(_subtitleWhitespace, ' ').trim() ?? ''
            : '';
        return AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 180),
          switchInCurve: kAppSpringCurve,
          switchOutCurve: kAppSpringCurve,
          layoutBuilder: (current, previous) => Stack(
            alignment: compact ? Alignment.centerLeft : Alignment.center,
            children: [...previous, ?current],
          ),
          child: line.isEmpty
              ? const SizedBox.shrink()
              : Padding(
                  key: ValueKey(line),
                  padding: EdgeInsets.only(top: compact ? 2 : 0),
                  child: MarqueeText(
                    text: line,
                    edgePadding: 0,
                    style: _floatingSubtitleStyle(colors, compact: compact),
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
    this.expandFill = false,
  });

  final Animation<double> motion;
  final Animation<double>? reverseMotion;
  final Widget compact;
  final Widget expanded;
  final bool expandFill;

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
      fit: widget.expandFill ? StackFit.loose : StackFit.expand,
      children: [
        if (_showCompact)
          FadeTransition(opacity: _reverseMotion, child: widget.compact),
        if (_showExpanded)
          widget.expandFill ? Positioned.fill(child: expandedLayer) : expandedLayer,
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
    final baseStyle = IconButton.styleFrom(
      foregroundColor: foreground,
      disabledForegroundColor: colors.onSurface.withValues(alpha: 0.38),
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
